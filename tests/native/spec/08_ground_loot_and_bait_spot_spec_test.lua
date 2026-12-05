-- §08 地面掉落、拾取预算、回收预警与固定鱼饵刷新点验收条款黑盒行为测试（8-18 ~ 8-25, 8-34）
local GameCfg = require("common.rules.game_cfg")
local ServerRuntime = require("server.runtime.server_runtime")
local SpokeClock = require("common.rules.spoke_clock")
local PlayerData = require("server.rules.player_data")
local ZoneFixtures = require("tests.support.zone_fixtures")
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local GroundLootView = require("client.views.ground_loot")

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function() end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs(handlers) do fn(...) end
    end,
  }
end

local function make_player(id, x, z, y)
  local p = {
    UserId = id,
    Name = "p" .. tostring(id),
    attrs = {},
    Character = { Position = { x = x or 0, y = y or 0, z = z or 0 }, Size = { y = 2 } },
  }
  function p:SetAttribute(k, v) self.attrs[k] = v end
  function p:GetAttribute(k) return self.attrs[k] end
  return p
end

local function create_world_host(opts)
  opts = opts or {}
  local saved_loot = GameCfg.Loot
  if opts.cap then
    local loot = {}
    for k, v in pairs(saved_loot) do loot[k] = v end
    loot.PerZoneCap = opts.cap
    GameCfg.Loot = loot
  end

  local created, events, data_of, players = {}, {}, {}, {}
  local function event(name)
    events[name] = events[name] or {
      clients = {},
      OnServerEvent = signal(),
      FireAllClients = function(self, payload) self.clients[#self.clients + 1] = payload end,
      FireClient = function(self, target, payload)
        self.clients[#self.clients + 1] = { userId = target.UserId, payload = payload }
      end,
    }
    return events[name]
  end

  local clock = SpokeClock.new(opts.now or 1000)
  local runtime = ServerRuntime.new({
    clock = clock,
    initial_now = opts.now or 1000,
    remote = { get_re = function(_, name) return event(name) end, check_recd = function() return false end },
    player_data = { get_data_inst = function(_, p) return data_of[p.UserId] end },
    players = function() return players end,
    create_unit = function(_, props)
      local unit = { Destroyed = false, Name = props and props.Name or "" }
      function unit:Destroy() self.Destroyed = true end
      created[#created + 1] = unit
      return unit
    end,
    bait_spots = opts.bait_spots or { RespawnSec = 15, Spots = {} },
  })
  runtime:start()
  runtime:mark_started()

  return {
    saved_loot = saved_loot,
    runtime = runtime,
    events = events,
    created = created,
    clock = clock,
    add = function(_, p)
      local data = PlayerData.new(p)
      data:init()
      data.load_state = "ready"
      data.Player = p
      data_of[p.UserId] = data
      players[#players + 1] = p
      runtime:on_player_added(p)
      runtime:on_save_ready(p, data)
      return data
    end,
    rows = function()
      local sent = events.LootState and events.LootState.clients
      if not sent or #sent == 0 then return {} end
      local last = sent[#sent]
      return last.list or (last.payload and last.payload.list) or {}
    end,
    alive_units = function()
      local n = 0
      for _, unit in ipairs(created) do
        if not unit.Destroyed then n = n + 1 end
      end
      return n
    end,
    shutdown = function(self)
      self.runtime:shutdown()
      GameCfg.Loot = self.saved_loot
    end,
  }
end

describe("§08 地面掉落、预算回收与固定鱼饵刷新点", function()
  local env

  before_each(function()
    GameCfg.Debug = { Enabled = false, InitialGrants = GameCfg.Debug and GameCfg.Debug.InitialGrants }
  end)

  after_each(function()
    if env then
      env:shutdown()
      env = nil
    end
  end)

  it("条款 8-18：击杀掉落与主动丢弃的物品可被任何玩家立即拾取，没有击杀者保护期", function()
    env = create_world_host()
    local p1 = make_player(1, 0, 0)
    local p2 = make_player(2, 0.5, 0)
    env:add(p1)
    env:add(p2)

    local world = env.runtime:get_world()
    -- 1. 模拟击杀掉落（无 owner 保护期），p2 立即拾取成功
    assert.is_true(world:place_ground_item("fishPond", {
      kind = "item", itemId = "carp", count = 1, x = 0.5, y = 0, z = 0,
    }))
    local drop_id = env.rows()[1].id
    env.events.ItemBarAction.OnServerEvent:Fire(p2, { action = "Pickup", value = drop_id })
    local p2_snap = env.runtime:get_player_tree(2):get_item_bar_snapshot()
    assert.equals("carp", p2_snap.slots[1] and p2_snap.slots[1].itemId)
    assert.equals(0, #env.rows())

    -- 2. p1 主动丢弃道具栏物品，p2 站在 2 米内立即拾取成功
    local p1_tree = env.runtime:get_player_tree(1)
    p1_tree:set_item_bar({ [1] = { itemId = "bass", count = 1, containerId = "itemBar" } })
    p1_tree:set_selected_slot(1)
    env.events.ItemBarAction.OnServerEvent:Fire(p1, {
      action = "Drop", container = GameCfg.Items.ContainerId.ItemBar, index = 1,
    })
    assert.equals(1, #env.rows())
    local dropped = env.rows()[1]
    p2.Character.Position = { x = dropped.x, y = dropped.y, z = dropped.z }
    env.events.ItemBarAction.OnServerEvent:Fire(p2, { action = "Pickup", value = dropped.id })
    p2_snap = env.runtime:get_player_tree(2):get_item_bar_snapshot()
    assert.equals("bass", p2_snap.slots[2] and p2_snap.slots[2].itemId)
    assert.equals(0, #env.rows())
  end)

  it("条款 8-19：玩家进入掉落物 2 米范围内显示拾取交互，离开 2 米范围隐藏", function()
    assert.equals(2, GameCfg.Loot.PickupRadius)
    local clock = SpokeClock.new(10)
    local store, writer = ClientStore.new({ clock = clock })
    local root = Eui.node({ Name = "UIRoot" })
    local created = {}
    local view = RootView.mount(root, store, {
      create_node = function(kind, props)
        local node = Eui.node(props or {})
        node.UnitType = kind
        created[#created + 1] = node
        return node
      end,
      docks = {
        ground_loot = GroundLootView.bubble_spec({
          send = function() end,
          radius = GameCfg.Loot.PickupRadius,
        }),
      },
    })

    local function has_pickup_button()
      for _, node in ipairs(created) do
        if not node.Destroyed and node.Name == "BtnPickupCluster" then return true end
      end
      return false
    end

    assert.is_true(writer:ingest_event("LootState", {
      list = { { id = "loot-1", kind = "item", itemId = "tilapia", x = 10, y = 0, z = 10 } },
    }))
    -- 距离 2.5 米：不显示拾取交互
    writer:update_spatial({ x = 12.5, y = 0, z = 10 }, {})
    assert.is_false(has_pickup_button())

    -- 进入 2 米内（1.8 米）：显示拾取交互
    writer:update_spatial({ x = 11.8, y = 0, z = 10 }, {})
    assert.is_true(has_pickup_button())

    -- 再次离开 2 米外：隐藏
    writer:update_spatial({ x = 13.0, y = 0, z = 10 }, {})
    assert.is_false(has_pickup_button())
    view:dispose()
  end)

  it("条款 8-20：格子全满时拒绝拾取，物品留在原地", function()
    env = create_world_host()
    local p = make_player(1, 1, 0)
    local data = env:add(p)
    local tree = env.runtime:get_player_tree(1)

    -- 填满道具栏与背包全部格位
    local bar, pack = {}, {}
    for i = 1, data:item_bar_capacity() do
      bar[i] = { itemId = "tilapia", count = 1, containerId = "itemBar" }
    end
    for i = 1, data:backpack_capacity() do
      pack[i] = { itemId = "tilapia", count = 1, containerId = "backpack" }
    end
    tree:set_item_bar(bar)
    tree:set_backpack(pack)

    local world = env.runtime:get_world()
    assert.is_true(world:place_ground_item("fishPond", {
      kind = "item", itemId = "carp", count = 1, x = 1, y = 0, z = 0,
    }))
    local loot_id = env.rows()[1].id
    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "Pickup", value = loot_id })

    -- 拾取被拒，物品仍留在地面
    assert.equals(1, #env.rows())
    assert.equals(loot_id, env.rows()[1].id)
    assert.equals(1, env.alive_units())
  end)

  it("条款 8-21、8-22 与 8-23：每完整钓鱼区共享 200 件预算，超预算按最旧顺序先给 30 秒闪烁预警再回收", function()
    assert.equals(200, GameCfg.Loot.PerZoneCap)
    assert.equals(30, GameCfg.Loot.FlashBeforeRecycleSec)

    env = create_world_host()
    local world = env.runtime:get_world()
    -- 在 fishPond 两个不同水域坐标合计放入 200 件，均未超预算、无预警
    for i = 1, 100 do
      assert.is_true(world:place_ground_item("fishPond", {
        kind = "item", itemId = i == 1 and "goldfish" or "tilapia", count = 1, x = i, y = 0, z = 0,
      }))
    end
    for i = 101, 200 do
      assert.is_true(world:place_ground_item("fishPond", {
        kind = "item", itemId = "carp", count = 1, x = 1000 + i, y = 0, z = 500,
      }))
    end
    local warned_at_cap = 0
    for _, row in ipairs(env.rows()) do
      if row.warn then warned_at_cap = warned_at_cap + 1 end
    end
    assert.equals(0, warned_at_cap)
    assert.equals(200, env.alive_units())

    -- 第 201 件（落在另一块坐标）触发整区超预算：最旧的第 1 件（goldfish）进入 30 秒预警，尚未销毁
    assert.is_true(world:place_ground_item("fishPond", {
      kind = "item", itemId = "bass", count = 1, x = 2000, y = 0, z = 800,
    }))
    local warned_rows = {}
    for _, row in ipairs(env.rows()) do
      if row.warn then warned_rows[#warned_rows + 1] = row end
    end
    assert.equals(1, #warned_rows)
    assert.equals("goldfish", warned_rows[1].itemId)
    assert.equals(201, env.alive_units())

    -- 预警 29 秒时仍存活
    env.clock:advance(29)
    assert.equals(201, env.alive_units())

    -- 满 30 秒后最旧的 goldfish 被回收，最新放入的 bass 保留
    env.clock:advance(1)
    assert.equals(200, env.alive_units())
    local has_goldfish, has_bass = false, false
    for _, row in ipairs(env.rows()) do
      if row.itemId == "goldfish" then has_goldfish = true end
      if row.itemId == "bass" then has_bass = true end
    end
    assert.is_false(has_goldfish)
    assert.is_true(has_bass)
  end)

  it("条款 8-24 与 8-25：每区设有当地普通鱼饵固定刷新点（拾取后 15 秒刷新），首领饵没有固定刷新点", function()
    local snap = ZoneFixtures.snapshot(GameCfg)
    assert.equals(15, GameCfg.BaitSpots.RespawnSec)
    assert.is_table(snap.BaitSpots)
    assert.is_true(#snap.BaitSpots >= 7)

    -- 核对全部 7 个钓鱼区均有当地普通鱼饵刷新点，且没有任何首领饵刷新点
    local zone_bait = {}
    for _, z in ipairs(GameCfg.Zones) do zone_bait[z.Id] = z.BaitItemId end
    local covered = {}
    for _, spot in ipairs(snap.BaitSpots) do
      assert.is_nil(GameCfg.Casting.BossBaitCatalog[spot.ItemId], "首领饵不得有固定刷新点")
      assert.equals(zone_bait[spot.ZoneId], spot.ItemId)
      covered[spot.ZoneId] = true
    end
    for _, z in ipairs(GameCfg.Zones) do
      assert.is_true(covered[z.Id], "缺少钓鱼区鱼饵刷新点: " .. z.Id)
    end

    -- 运行时验证：拾取固定点鱼饵后 14 秒不刷新，满 15 秒准时刷新
    local first_spot = snap.BaitSpots[1]
    env = create_world_host({
      bait_spots = { RespawnSec = 15, Mesh = "mesh", Scale = 0.3, Spots = { first_spot } },
    })
    local p = make_player(1, first_spot.Position.x, first_spot.Position.z, first_spot.Position.y)
    env:add(p)
    assert.equals(1, #env.rows())
    local spot_loot_id = env.rows()[1].id

    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "Pickup", value = spot_loot_id })
    assert.equals(0, #env.rows())

    env.clock:advance(14)
    assert.equals(0, #env.rows())

    env.clock:advance(1)
    assert.equals(1, #env.rows())
    assert.equals(first_spot.ItemId, env.rows()[1].itemId)
  end)

  it("条款 8-34：掉落物计数与待回收状态有界，长期持续投放与回收后队列不无限增长", function()
    env = create_world_host({ cap = 5 })
    local world = env.runtime:get_world()

    -- 连续 20 轮每轮投放 3 件并推进 30 秒回收（总计投放 60 件 >> 上限 5 件）
    for round = 1, 20 do
      for j = 1, 3 do
        assert.is_true(world:place_ground_item("fishPond", {
          kind = "item", itemId = "carp", count = 1, x = round * 10 + j, y = 0, z = 0,
        }))
      end
      env.clock:advance(30)
    end

    -- 最终残留地面物品与存活单位严格收敛在预算上限 5 以内，待回收预警数归零
    local rows = env.rows()
    assert.is_true(#rows <= 5)
    assert.is_true(env.alive_units() <= 5)
    local warned = 0
    for _, row in ipairs(rows) do
      if row.warn then warned = warned + 1 end
    end
    assert.equals(0, warned)
  end)
end)
