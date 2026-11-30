-- 切片 47：player_grill 的爆炸读人与开烤前恢复（CRAP 清零）。
-- 夹具沿用 tests/native/crap2_04_player_grill_test.lua：真 PlayerData / SaveHost / PlayerTree / SpokeClock，
-- 只注入场景锚点坐标、创建单位与爆炸三件套（players / new_hit / apply_hit）桩。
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

describe("切片 47 爆炸读人与开烤恢复", function()
  local ctx

  local function drain()
    while #ctx.queue > 0 do table.remove(ctx.queue, 1)() end
  end

  local function act(payload)
    local ok = ctx.tree:dispatch_action("grill", payload)
    drain()
    return ok
  end

  local function last_state() return ctx.states[#ctx.states] end
  local function bar() return ctx.data.data.containers[ITEM_BAR] end

  local function slot_of(item_id)
    for index = 1, ctx.data:ItemBarCapacity() do
      local entry = bar()[index]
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
  end

  -- 爆炸失败分支只能从日志观察，这里换掉全局 print 收集一行行文本。
  local function capture_prints(fn)
    local lines = {}
    local saved = _G.print
    _G.print = function(...)
      local parts = {}
      for index = 1, select("#", ...) do parts[#parts + 1] = tostring((select(index, ...))) end
      lines[#lines + 1] = table.concat(parts, "\t")
    end
    local ok, err = pcall(fn)
    _G.print = saved
    if not ok then error(err, 0) end
    return lines
  end

  local function spawn(opts)
    opts = opts or {}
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
      players = opts.players,
      new_hit = opts.new_hit,
      apply_hit = opts.apply_hit,
    })
    drain()
  end

  -- 爆炸三件套桩：new_hit 记录命中种类，apply_hit 记录结算对象。
  local function blast_opts(players)
    return {
      players = players,
      new_hit = function(_, kind) return { kind = kind } end,
      apply_hit = function(hit, other, damage)
        ctx.applied[#ctx.applied + 1] = { kind = hit.kind, userId = other.UserId, damage = damage }
      end,
    }
  end

  -- 选鱼、开烤、烧到糊：爆炸只在这条路径上触发。
  local function burn_all()
    select_fish()
    act({ action = "Start", seq = 1 })
    ctx.tree.clock:advance(5)
    drain()
  end

  before_each(function()
    ctx = { queue = {}, values = {}, events = {}, results = {}, states = {}, units = {}, applied = {} }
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
      UserId = 9247,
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

  it("爆炸只结算范围内的玩家", function()
    local near = { UserId = 2, Character = { Position = { x = 0, y = 0, z = 1 } } }
    local far = { UserId = 3, Character = { Position = { x = 20, y = 0, z = 0 } } }
    local ghost = { UserId = 4 }
    local lines = capture_prints(function()
      spawn(blast_opts(function() return { near, far, ghost } end))
      burn_all()
    end)
    assert.are.equal("grillBurn", ctx.applied[1].kind)
    assert.are.equal(1, #ctx.applied)
    assert.are.equal(2, ctx.applied[1].userId)
    assert.are.equal(GameCfg.Grill.BurnDamage, ctx.applied[1].damage)
    assert.are.equal("burnt", last_state().state)
    assert.is_nil(table.concat(lines, "\n"):find("读取爆炸范围内玩家失败", 1, true))
  end)

  it("读玩家列表抛错时记日志并当没读到", function()
    local lines = capture_prints(function()
      spawn(blast_opts(function() error("boom") end))
      burn_all()
    end)
    local text = table.concat(lines, "\n")
    assert.is_not_nil(text:find("读取爆炸范围内玩家失败", 1, true))
    assert.is_not_nil(text:find("boom", 1, true))
    assert.are.equal(0, #ctx.applied)
    assert.are.equal("burnt", last_state().state)
  end)

  it("读到的不是列表时记日志并当没读到", function()
    local lines = capture_prints(function()
      spawn(blast_opts(function() return "not-a-list" end))
      burn_all()
    end)
    assert.is_not_nil(table.concat(lines, "\n"):find("invalid=string", 1, true))
    assert.are.equal(0, #ctx.applied)
    assert.are.equal("burnt", last_state().state)
  end)

  it("没给读人桩时不打任何人也不记日志", function()
    local lines = capture_prints(function()
      spawn({ new_hit = function() return {} end, apply_hit = function() error("不该结算伤害") end })
      burn_all()
    end)
    assert.are.equal(0, #ctx.applied)
    assert.is_nil(table.concat(lines, "\n"):find("读取爆炸范围内玩家失败", 1, true))
    assert.are.equal("burnt", last_state().state)
  end)

  it("开烤前先把待落账的烤鱼放回背篓", function()
    spawn({})
    ctx.data.extra.recovery = { grill = { itemId = "carp", mult = 1, cooked = 1.25 } }
    select_fish()
    assert.is_true(act({ action = "Start", seq = 1 }))
    assert.are.equal("cooking", ctx.tree.grill_env.session.state)
    local slot = slot_of("carp")
    assert.is_not_nil(slot)
    local entry = bar()[slot]
    assert.are.equal("carp", entry.itemId)
    assert.near(1.25, entry.cooked, 1e-6)
    local grill = ctx.data.extra.recovery.grill
    assert.are.equal("carp", grill.itemId)
    assert.is_nil(grill.cooked)
    assert.are.equal("number", type(grill.at))
  end)

  it("待落账火候为 0 时直接丢弃", function()
    spawn({})
    ctx.data.extra.recovery = { grill = { itemId = "carp", mult = 1, cooked = 0 } }
    select_fish()
    assert.is_true(act({ action = "Start", seq = 1 }))
    assert.is_nil(slot_of("carp"))
    assert.are.equal("carp", ctx.data.extra.recovery.grill.itemId)
  end)

  it("待落账缺火候字段时算不出火候就丢弃", function()
    spawn({})
    ctx.data.extra.recovery = { grill = { itemId = "carp", mult = 1 } }
    select_fish()
    assert.is_true(act({ action = "Start", seq = 1 }))
    assert.is_nil(slot_of("carp"))
    assert.are.equal("carp", ctx.data.extra.recovery.grill.itemId)
  end)

  it("待落账不是表时当没有待落账", function()
    spawn({})
    ctx.data.extra.recovery = { grill = "nope" }
    select_fish()
    assert.is_true(act({ action = "Start", seq = 1 }))
    assert.is_nil(slot_of("carp"))
    assert.are.equal("carp", ctx.data.extra.recovery.grill.itemId)
  end)
end)
