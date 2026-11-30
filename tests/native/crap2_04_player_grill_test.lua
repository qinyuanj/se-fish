-- 切片 04：server.gameplay.player_grill 拆分后的行为回归（CRAP 清零）。
-- 夹具沿用 tests/native/grill_test.lua 的整机装配：真 PlayerData / SaveHost / PlayerTree / SpokeClock，
-- 只注入场景锚点坐标与创建单位的桩，保证拆分前后走的是同一条真实链路。
local GameCfg = require("common.game_cfg")
local PlayerData = require("server.data.player_data")
local PlayerTree = require("server.gameplay.player_tree")
local SpokeClock = require("common.spoke_clock")
local ZoneMarkers = require("common.zone_markers")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar
local ANCHOR_NAME = GameCfg.Grill.Points[1].AnchorName

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function() for i, cb in ipairs(handlers) do if cb == fn then handlers[i] = nil end end end }
    end,
    Fire = function(_, ...) for _, cb in ipairs(handlers) do cb(...) end end,
  }
end

describe("切片 04 烧烤会话拆分", function()
  local ctx

  local function drain()
    while #ctx.queue > 0 do table.remove(ctx.queue, 1)() end
  end

  local function act(payload)
    local ok = ctx.tree:dispatch_action("grill", payload)
    drain()
    return ok
  end

  local function last_result() return ctx.results[#ctx.results] end
  local function last_state() return ctx.states[#ctx.states] end

  local function slot_of(item_id)
    local items = ctx.data.data.containers[ITEM_BAR]
    for index = 1, ctx.data:ItemBarCapacity() do
      local entry = items[index]
      if entry and entry.itemId == item_id and (entry.count or 0) > 0 then return index end
    end
    return nil
  end

  local function select_fish()
    assert.is_true(ctx.data:AddItem("carp", 1))
    local slot = slot_of("carp")
    assert.is_not_nil(slot)
    assert.is_true(ctx.data:SelectSlot(slot))
    drain()
    assert.are.equal(slot, ctx.data.data.selected_slot)
  end

  local function start()
    select_fish()
    act({ action = "Start", seq = 1 })
    drain()
    assert.same("cooking", ctx.tree.grill_env.session.state)
  end

  local function spawn()
    local anchor = { Name = ANCHOR_NAME, Position = { x = 0, y = 0, z = 0 } }
    ZoneMarkers.anchor_positions = { [ANCHOR_NAME] = anchor.Position }
    ctx.tree = PlayerTree.spawn({
      player = ctx.player,
      data = ctx.data,
      clock = SpokeClock.new(1000),
      remote = ctx.remote,
      save = ctx.save,
      world_service = {
        FindFirstChild = function(_, name) if name == ANCHOR_NAME then return anchor end end,
      },
      create_unit = function(_, props)
        local unit = { Name = props.Name, Destroyed = false }
        function unit:Destroy() self.Destroyed = true end
        ctx.units[#ctx.units + 1] = unit
        return unit
      end,
    })
    drain()
  end

  before_each(function()
    ctx = { queue = {}, values = {}, events = {}, results = {}, states = {}, units = {} }
    ctx.old_anchor_positions = ZoneMarkers.anchor_positions
    local store = {
      GetAsync = function(_, key) return ctx.values[key] end,
      UpdateAsync = function(_, key, transform)
        local value = transform(ctx.values[key])
        if value then ctx.values[key] = value end
        return value
      end,
      SetAsync = function(_, key, value) ctx.values[key] = value end,
    }
    ctx.old_game = _G.game
    _G.game = { GetService = function(_, name)
      if name == "Task" then
        return { Spawn = function(_, fn) ctx.queue[#ctx.queue + 1] = fn end, Wait = function() end }
      end
      if name == "DataStoreService" then
        return { GetDataStore = function() return store end }
      end
    end }
    ctx.player = {
      UserId = 9204,
      Character = {
        Name = "Eggy",
        Position = { x = 0, y = 0, z = 0 },
        Size = { y = 2 },
        Controller = { Health = GameCfg.Vitals.MaxHealth, WalkSpeed = 7 },
      },
      SetAttribute = function() end,
    }
    ctx.save = assert(loadfile("server/host/save_host.lua"))()
    ctx.data = PlayerData.new(ctx.player)
    ctx.data:Init(true)
    ctx.save:load_into(ctx.player, ctx.data)
    drain()
    ctx.remote = {
      check_recd = function() return false end,
      get_re = function(_, name)
        ctx.events[name] = ctx.events[name] or {
          OnServerEvent = signal(),
          FireClient = function(_, _, payload)
            if name == "GrillResult" then ctx.results[#ctx.results + 1] = payload end
            if name == "GrillState" then ctx.states[#ctx.states + 1] = payload end
          end,
          FireAllClients = function() end,
        }
        return ctx.events[name]
      end,
    }
    spawn()
  end)

  after_each(function()
    if ctx.tree and not ctx.tree:is_disposed() then
      ctx.tree:begin_leave()
      ctx.tree:dispose()
    end
    drain()
    _G.game = ctx.old_game
    ZoneMarkers.anchor_positions = ctx.old_anchor_positions
  end)

  it("挂载后 Query 回推当前状态", function()
    assert.is_true(act({ action = "Query", seq = 1 }))
    assert.are.equal("idle", last_state().state)
  end)

  it("非法请求一律拒绝", function()
    assert.is_false(act("Start"))
    assert.is_false(act({ action = "Query" }))
    assert.is_false(act({ action = "Query", seq = 0 }))
    assert.is_false(act({ action = "Query", seq = 1.5 }))
    assert.is_false(act({ action = "Query", seq = 2147483648 }))
    assert.is_false(act({ action = "Bogus", seq = 1 }))
  end)

  it("没选可烤的鱼开不了烤", function()
    act({ action = "Start", seq = 1 })
    assert.is_false(last_result().ok)
    assert.are.equal("no-fish", last_result().reason)
  end)

  it("离烤架太远开不了烤", function()
    select_fish()
    ctx.player.Character.Position = { x = 500, y = 0, z = 500 }
    act({ action = "Start", seq = 1 })
    assert.are.equal("out-of-range", last_result().reason)
  end)

  it("开烤成功进入 cooking 并写下待取回", function()
    select_fish()
    act({ action = "Start", seq = 1 })
    drain()
    assert.is_true(last_result().ok)
    assert.are.equal("Start", last_result().action)
    assert.are.equal("cooking", last_state().state)
    assert.is_nil(slot_of("carp"))
    assert.are.equal("carp", ctx.data.extra.recovery.grill.itemId)
    assert.are.equal(1, #ctx.units)
  end)

  it("重复序号按 replay 放行不带会话", function()
    select_fish()
    ctx.save.resolve_request = function() return nil, "replay" end
    act({ action = "Start", seq = 9 })
    assert.are.equal("idle", ctx.tree.grill_env.session.state)
    assert.are.equal(0, #ctx.units)
  end)

  it("开烤落账失败回错误码", function()
    select_fish()
    ctx.save.execute = function(_, _, _, _, _, done)
      done(false, "write-failed")
      return true
    end
    act({ action = "Start", seq = 1 })
    assert.are.equal("write-failed", last_result().reason)
    assert.are.equal("idle", ctx.tree.grill_env.session.state)
  end)

  it("没在烤的时候取不出东西", function()
    act({ action = "Takeout", seq = 2 })
    assert.are.equal("no-session", last_result().reason)
  end)

  it("过了火候取出按糊锅结算", function()
    start()
    ctx.tree.grill_env.session.startedAt = ctx.tree.clock:now() - 30
    act({ action = "Takeout", seq = 2 })
    assert.are.equal("burnt", last_result().reason)
    assert.are.equal("burnt", last_state().state)
    assert.is_nil(ctx.data.extra.recovery.grill)
    assert.is_nil(slot_of("carp"))
  end)

  it("取出成功按当时倍率放回背篓", function()
    start()
    ctx.tree.clock:advance(1)
    drain()
    act({ action = "Takeout", seq = 2 })
    assert.is_true(last_result().ok)
    assert.are.equal("Takeout", last_result().action)
    assert.near(1.25, last_result().rate, 1e-6)
    assert.are.equal("idle", last_state().state)
    local entry = ctx.data.data.containers[ITEM_BAR][slot_of("carp")]
    assert.are.equal("carp", entry.itemId)
    assert.near(1.25, entry.cooked, 1e-6)
    assert.is_nil(ctx.data.extra.recovery.grill)
  end)

  it("背篓满时退回 ready 并回 full", function()
    start()
    ctx.tree.clock:advance(1)
    drain()
    for _ = 1, 64 do if not ctx.data:AddItem("carp", 1) then break end end
    act({ action = "Takeout", seq = 2 })
    assert.are.equal("full", last_result().reason)
    assert.are.equal("ready", last_state().state)
    assert.is_true(ctx.tree.grill_env.is_cooking:now() == false)
  end)

  it("重进后把待取回的烤鱼放回背篓", function()
    ctx.data.extra.recovery = { grill = { itemId = "carp", mult = 1, cooked = 1.25 } }
    spawn()
    local entry = ctx.data.data.containers[ITEM_BAR][slot_of("carp")]
    assert.are.equal("carp", entry.itemId)
    assert.near(1.25, entry.cooked, 1e-6)
    assert.is_nil(ctx.data.extra.recovery.grill)
  end)

  it("重进时糊掉的待取回直接清槽", function()
    ctx.data.extra.recovery = { grill = { itemId = "carp", mult = 1, cooked = 0 } }
    ctx.tree:begin_leave()
    ctx.tree:dispose()
    drain()
    spawn()
    assert.is_nil(ctx.data.extra.recovery.grill)
    assert.is_nil(slot_of("carp"))
  end)

  it("重进时背包放不下就不恢复", function()
    ctx.data.extra.recovery = { grill = { itemId = "carp", mult = 1, cooked = 1 } }
    ctx.data.CanGrant = function() return false end
    spawn()
    assert.are.equal("carp", ctx.data.extra.recovery.grill.itemId)
  end)

  it("每帧推进：倒地就地结算", function()
    start()
    ctx.tree.clock:advance(1)
    drain()
    ctx.tree.states.life_phase:set("downed")
    ctx.tree.clock:advance(1)
    drain()
    assert.are.equal("idle", ctx.tree.grill_env.session.state)
    assert.are.equal("carp", ctx.data.data.containers[ITEM_BAR][slot_of("carp")].itemId)
  end)

  it("每帧推进：到点烤糊结算", function()
    start()
    ctx.tree.clock:advance(5)
    drain()
    assert.are.equal("burnt", last_state().state)
    assert.is_nil(ctx.data.extra.recovery.grill)
  end)

  it("离场清理把进行中的烤制结算掉", function()
    start()
    ctx.tree.clock:advance(1)
    drain()
    ctx.tree:begin_leave()
    ctx.tree:dispose()
    drain()
    local entry = ctx.data.data.containers[ITEM_BAR][slot_of("carp")]
    assert.are.equal("carp", entry.itemId)
    assert.near(1.25, entry.cooked, 1e-6)
    assert.is_true(ctx.units[1].Destroyed)
  end)
end)
