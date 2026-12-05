-- §03 道具栏/背包容量、进出流转、独立库存、鱼饵/首领饵/肾上腺素规则与共享丢弃拾取（3-05 ~ 3-16, 3-19 ~ 3-21）
local GameCfg = require("common.rules.game_cfg")
local PlayerData = require("server.rules.player_data")
local ServerRuntime = require("server.runtime.server_runtime")
local SpokeClock = require("common.rules.spoke_clock")
local PlayerInventoryActions = require("server.gameplay.player_tree.inventory.actions")
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function() end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

local function make_player(id, x, z)
  local p = {
    UserId = id,
    Name = "p" .. tostring(id),
    attrs = {},
    CharacterAdded = signal(),
    CharacterRemoving = signal(),
    Character = {
      Position = { x = x or 0, y = 0, z = z or 0 },
      Size = { y = 2 },
      Controller = { Health = GameCfg.Vitals.MaxHealth, MaxHealth = GameCfg.Vitals.MaxHealth },
    },
  }
  function p:SetAttribute(k, v) self.attrs[k] = v end
  function p:GetAttribute(k) return self.attrs[k] end
  return p
end

local function create_host(opts)
  opts = opts or {}
  local clock = SpokeClock.new(1000)
  local events, data_of, players = {}, {}, {}
  local function event(name)
    events[name] = events[name] or {
      clients = {},
      OnServerEvent = signal(),
      FireClient = function(self, target, payload)
        self.clients[#self.clients + 1] = { userId = target.UserId, value = payload }
      end,
      FireAllClients = function(self, payload)
        self.clients[#self.clients + 1] = { userId = "all", value = payload }
      end,
    }
    return events[name]
  end

  local runtime = ServerRuntime.new({
    clock = clock,
    initial_now = 1000,
    remote = { get_re = function(_, name) return event(name) end, check_recd = function() return false end },
    player_data = { get_data_inst = function(_, p) return data_of[p.UserId] end },
    players = function() return players end,
    players_service = { GetPlayers = function() return players end },
    create_unit = function()
      local u = { Destroyed = false }
      function u:Destroy() self.Destroyed = true end
      return u
    end,
    bait_spots = { RespawnSec = 15, Spots = {} },
    save = opts.save,
  })
  runtime:start()
  runtime:mark_started()

  return {
    runtime = runtime,
    clock = clock,
    events = events,
    add = function(_, p, before_ready)
      local data = PlayerData.new(p)
      data:init()
      data.load_state = "ready"
      data.Player = p
      if before_ready then before_ready(data) end
      data_of[p.UserId] = data
      players[#players + 1] = p
      runtime:on_player_added(p)
      runtime:on_save_ready(p, data)
      return data
    end,
    loot_rows = function()
      local list = events.LootState and events.LootState.clients
      if not list or #list == 0 then return {} end
      local last = list[#list].value
      return last and last.list or {}
    end,
    shutdown = function(self)
      self.runtime:shutdown()
    end,
  }
end

describe("§03 库存容量、进出流转、独立库存与共享丢弃", function()
  local env
  local saved_globals

  before_each(function()
    saved_globals = {
      Vector2 = rawget(_G, "Vector2"),
      Vector3 = rawget(_G, "Vector3"),
      Color = rawget(_G, "Color"),
      debug_enabled = GameCfg.Debug and GameCfg.Debug.Enabled,
    }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Color = { New = function(...) return { ... } end }
    if GameCfg.Debug then GameCfg.Debug.Enabled = false end
  end)

  after_each(function()
    if env then env:shutdown(); env = nil end
    _G.Vector2 = saved_globals.Vector2
    _G.Vector3 = saved_globals.Vector3
    _G.Color = saved_globals.Color
    if GameCfg.Debug then GameCfg.Debug.Enabled = saved_globals.debug_enabled end
  end)

  it("条款 3-05 与 3-06：道具栏从 2 格经 6 次升级至 8 格，背包容量依次为 5、10、15、20、25、30、40 格", function()
    local p = make_player(1, 0, 0)
    local data = PlayerData.new(p)
    data:init()
    data.data.coin = 100000

    local expected_bar = { 2, 3, 4, 5, 6, 7, 8 }
    local expected_pack = { 5, 10, 15, 20, 25, 30, 40 }

    assert.equals(expected_bar[1], data:item_bar_capacity())
    assert.equals(expected_pack[1], data:backpack_capacity())

    for lv = 1, 6 do
      local ok = data:upgrade_storage()
      assert.is_true(ok, "第 " .. lv .. " 次升级应成功")
      assert.equals(expected_bar[lv + 1], data:item_bar_capacity())
      assert.equals(expected_pack[lv + 1], data:backpack_capacity())
    end

    -- 第 7 次升级被拒绝，保持上限 8 / 40
    local ok7 = data:upgrade_storage()
    assert.is_false(ok7)
    assert.equals(8, data:item_bar_capacity())
    assert.equals(40, data:backpack_capacity())
  end)

  it("条款 3-07 与 3-08：拾取物品先填道具栏再进背包，且格内不叠加（一格一件）", function()
    env = create_host()
    local p = make_player(1, 0, 0)
    env:add(p)
    local world = env.runtime:get_world()
    local tree = env.runtime:get_player_tree(1)

    -- 地面放 3 条同名鱼（tilapia）
    for i = 1, 3 do
      assert.is_true(world:place_ground_item("fishPond", {
        kind = "item", itemId = "tilapia", count = 1, x = 0.2 * i, y = 0, z = 0,
      }))
    end
    local ids = {}
    for _, row in ipairs(env.loot_rows()) do ids[#ids + 1] = row.id end
    assert.equals(3, #ids)

    -- 依次拾取：前 2 条占满道具栏 1/2 格（各 count=1 不叠加），第 3 条进背包第 1 格
    for _, id in ipairs(ids) do
      env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "Pickup", value = id })
    end
    local snap = tree:get_item_bar_snapshot()
    assert.equals("tilapia", snap.slots[1] and snap.slots[1].itemId)
    assert.equals(1, snap.slots[1] and snap.slots[1].count)
    assert.equals("tilapia", snap.slots[2] and snap.slots[2].itemId)
    assert.equals(1, snap.slots[2] and snap.slots[2].count)
    assert.equals("tilapia", snap.backpack[1] and snap.backpack[1].itemId)
    assert.equals(1, snap.backpack[1] and snap.backpack[1].count)
  end)

  it("条款 3-09 与 3-10：背包物品必须先移入道具栏才能使用，支持道具栏与背包双向移动及同区域换位", function()
    env = create_host()
    local p = make_player(1, 0, 0)
    env:add(p)
    local tree = env.runtime:get_player_tree(1)
    local BAR = GameCfg.Items.ContainerId.ItemBar
    local BAG = GameCfg.Items.ContainerId.Backpack

    tree:set_item_bar({
      [1] = { itemId = "carp", count = 1, containerId = BAR },
      [2] = { itemId = "bass", count = 1, containerId = BAR },
    })
    tree:set_backpack({
      [1] = { itemId = "tilapia", count = 1, containerId = BAG },
      [2] = { itemId = "goldfish", count = 1, containerId = BAG },
    })

    -- 3-09：背包里的 tilapia 无法通过 Operate 直接使用（道具栏只有 1..2 格且无 tilapia）
    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "Operate", op = "eat", slot = 3 })
    local snap = tree:get_item_bar_snapshot()
    assert.equals("tilapia", snap.backpack[1] and snap.backpack[1].itemId)

    -- 3-10：同区域换位（道具栏 1 <-> 2，背包 1 <-> 2）
    env.events.ItemBarAction.OnServerEvent:Fire(p, {
      action = "MoveSlot", from = BAR, index = 1, target = BAR, slot = 2,
    })
    snap = tree:get_item_bar_snapshot()
    assert.equals("bass", snap.slots[1].itemId)
    assert.equals("carp", snap.slots[2].itemId)

    env.events.ItemBarAction.OnServerEvent:Fire(p, {
      action = "MoveSlot", from = BAG, index = 1, target = BAG, slot = 2,
    })
    snap = tree:get_item_bar_snapshot()
    assert.equals("goldfish", snap.backpack[1].itemId)
    assert.equals("tilapia", snap.backpack[2].itemId)

    -- 双向移动：道具栏 -> 背包（空位 3）与 背包 -> 道具栏（将 tilapia 移入道具栏槽 1）
    env.events.ItemBarAction.OnServerEvent:Fire(p, {
      action = "MoveSlot", from = BAR, index = 1, target = BAG, slot = 3,
    })
    snap = tree:get_item_bar_snapshot()
    assert.is_nil(snap.slots[1])
    assert.equals("bass", snap.backpack[3].itemId)

    env.events.ItemBarAction.OnServerEvent:Fire(p, {
      action = "MoveToItemBar", value = 2, target_slot = 1,
    })
    snap = tree:get_item_bar_snapshot()
    assert.equals("tilapia", snap.slots[1] and snap.slots[1].itemId)
    assert.is_nil(snap.backpack[2])

    -- 移入道具栏后可正常使用（两次 Operate：先切手持再吃掉）
    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "Operate", op = "eat", slot = 1 })
    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "Operate", op = "eat", slot = 1 })
    assert.is_nil(tree:get_item_bar_snapshot().slots[1])
  end)

  it("条款 3-11、3-12 与 3-13：武器与普通鱼饵走独立库存且武器单装备，首领饵/信物/船票/药水/特殊道具/自救道具各占一格", function()
    local p = make_player(1, 0, 0)
    local data = PlayerData.new(p)
    data:init()
    data.data.coin = 100000
    data:upgrade_storage() -- 3 格道具栏 + 10 格背包

    -- 3-11：两把武器进入独立库存，不占道具栏与背包，且同时只装备一件
    assert.is_true(data:grant_item("item134", 1))
    assert.is_true(data:grant_item("item137", 1))
    assert.equals(1, data:weapon_count("item134"))
    assert.equals(1, data:weapon_count("item137"))
    assert.equals(0, data:item_count("item134"))
    assert.equals(0, data:item_count("item137"))
    assert.is_true(data:equip_weapon("item134"))
    assert.equals("item134", data.data.selected_weapon)
    assert.is_true(data:equip_weapon("item137"))
    assert.equals("item137", data.data.selected_weapon)

    -- 3-13：首领饵、信物、船票、药水、特殊道具、自救道具各占道具栏或背包一格
    local slotted_items = {
      "duck",         -- 首领饵
      "eelHead",      -- 信物
      "shrimpTicket", -- 船票
      "item167",      -- 加速药水
      "item169",      -- 特殊道具（风神之翼）
      GameCfg.Survival.AdrenalineItemId, -- 自救道具（肾上腺素）
    }
    for _, item_id in ipairs(slotted_items) do
      assert.is_true(data:grant_item(item_id, 1), "应能发放占格物品: " .. item_id)
    end
    local occupied = 0
    for _, container in pairs(data.data.containers) do
      for _, entry in pairs(container) do
        if entry and (entry.count or 0) > 0 then occupied = occupied + 1 end
      end
    end
    assert.equals(#slotted_items, occupied)

    -- 3-12：填满全部道具栏与背包后，普通鱼饵仍能独立计数入库且不占格
    while data:add_item("tilapia") do end
    assert.is_false(data:add_item("tilapia"))
    local worm_before = data.data.Bait.worm or 0
    assert.is_true(data:grant_item("worm", 5))
    assert.equals(worm_before + 5, data.data.Bait.worm)
  end)

  it("条款 3-14：吃饵与钓鱼共用同一份鱼饵库存，任一处消耗都扣同一份计数", function()
    env = create_host()
    local p = make_player(1, 0, 0)
    env:add(p)
    local tree = env.runtime:get_player_tree(1)
    tree:set_bait({ worm = 3 })
    tree:set_selected_bait("worm")

    -- 1. 吃饵消耗 1 只
    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "EatBait", value = "worm" })
    assert.equals(2, tree:get_item_bar_snapshot().bait.worm)

    -- 2. 钓鱼消耗同一份库存 1 只
    local ok, consumed = PlayerInventoryActions.consume_selected_bait(tree)
    assert.is_true(ok)
    assert.equals("worm", consumed)
    assert.equals(1, tree:get_item_bar_snapshot().bait.worm)
  end)

  it("条款 3-15：首领饵只有放在道具栏才能挂饵，存在背包里时界面可见但不可挂饵且提示先转入道具栏", function()
    -- 1. 服务端校验：首领饵 duck 仅在背包时 SelectBait 失败，移入道具栏后成功
    env = create_host()
    local p = make_player(1, 0, 0)
    env:add(p)
    local tree = env.runtime:get_player_tree(1)
    local BAR = GameCfg.Items.ContainerId.ItemBar
    local BAG = GameCfg.Items.ContainerId.Backpack

    tree:set_item_bar({})
    tree:set_backpack({ [1] = { itemId = "duck", count = 1, containerId = BAG } })
    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "SelectBait", value = "duck" })
    assert.is_nil(tree:get_item_bar_snapshot().selectedBait)

    -- 移入道具栏后可以挂饵
    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "MoveToItemBar", value = 1, target_slot = 1 })
    assert.equals("duck", tree:get_item_bar_snapshot().slots[1].itemId)
    env.events.ItemBarAction.OnServerEvent:Fire(p, { action = "SelectBait", value = "duck" })
    assert.equals("duck", tree:get_item_bar_snapshot().selectedBait)

    -- 2. 客户端鱼饵浮层：首领饵仅在背包时可见、不可点挂且文案提示「背包」/先转入道具栏
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot" })
    local nodes = {}
    local view = RootView.mount(root, store, {
      create_node = function(kind, props)
        props = props or {}
        local node = Eui.node({
          Name = props.Name, Kind = kind, Parent = props.Parent,
          Visible = props.Visible ~= false, Text = props.Text or props.ButtonText or "",
          TouchEnabled = props.TouchEnabled,
        })
        for k, v in pairs(props) do
          if k ~= "Parent" and k ~= "Name" then node[k] = v end
        end
        if node.Name then nodes[node.Name] = node end
        return node
      end,
      hud = {
        MainHudEquipPopups.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
        }),
      },
    })
    writer:ingest_event("ItemBarState", {
      capacity = 2,
      bait = { worm = 1 },
      slots = {},
      backpack = { [1] = { itemId = "duck", count = 1, containerId = BAG } },
    })
    assert.is_true(Eui.click(nodes.BaitBar))
    local found_bag_hint = false
    for _, node in pairs(nodes) do
      if not node.Destroyed and type(node.Text) == "string"
        and (node.Text:find("烤鸭", 1, true) or node.Text:find("道具栏", 1, true) or node.Text:find("背包", 1, true)) then
        if node.Text:find("道具栏", 1, true) or node.Text:find("背包", 1, true) then
          found_bag_hint = true
        end
      end
    end
    assert.is_true(found_bag_hint, "首领饵在背包时鱼饵浮层应显示并提示先转入道具栏")
    view:dispose()
  end)

  it("条款 3-16：濒死自救是唯一例外，可从背包直接查找并消耗肾上腺素救回存活相位", function()
    local save_stub = {
      is_paused = function() return false end,
      resolve_request = function(_, player, _, kind, seq)
        return { id = tostring(player.UserId) .. ":" .. tostring(seq), kind = kind }, "new"
      end,
      execute = function(_, _player, data, _op, transform, done)
        local ok, result = transform(data)
        if not ok then
          if done then done(false, result) end
          return true
        end
        if done then done(true, ok) end
        return true
      end,
      next_operation = function(_, player, kind)
        return { id = tostring(player.UserId) .. ":1", kind = kind }
      end,
    }
    env = create_host({ save = save_stub })
    local p = make_player(1, 0, 0)
    local adrenaline_id = GameCfg.Survival.AdrenalineItemId
    local data = env:add(p, function(d)
      -- 道具栏为空，肾上腺素仅放在背包第 1 格
      d.data.containers[GameCfg.Items.ContainerId.ItemBar] = {}
      d.data.containers[GameCfg.Items.ContainerId.Backpack] = {
        [1] = { itemId = adrenaline_id, count = 1, containerId = GameCfg.Items.ContainerId.Backpack },
      }
    end)

    -- 玩家进入濒死相位
    local tree = env.runtime:get_player_tree(1)
    local hit = tree:new_hit(nil, "fishAttack")
    assert.is_true(tree:apply_hit(hit, p, GameCfg.Vitals.MaxHealth + 10))
    assert.equals("downed", tree.states.life_phase:now())

    -- 直接发 UseAdrenaline，从背包消耗肾上腺素并复活回 alive
    env.events.SurvivalAction.OnServerEvent:Fire(p, { action = "UseAdrenaline", seq = 1 })
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(0, data:item_count(adrenaline_id))
  end)

  it("条款 3-19、3-20 与 3-21：丢弃在共享世界生成可拾取物并保留个体倍率与烤制状态；武器与普通鱼饵也可按件丢弃并重新拾取回收", function()
    env = create_host()
    local p1 = make_player(1, 0, 0)
    local p2 = make_player(2, 1.5, 0)
    env:add(p1)
    env:add(p2)
    local t1 = env.runtime:get_player_tree(1)
    local t2 = env.runtime:get_player_tree(2)
    local BAR = GameCfg.Items.ContainerId.ItemBar
    local BAIT = GameCfg.Items.ContainerId.Bait

    -- 3-19 & 3-20：p1 丢弃一条带个体倍率 1.75 且已烤制（cooked=1.5）的鲈鱼
    t1:set_item_bar({
      [1] = { itemId = "bass", count = 1, mult = 1.75, cooked = 1.5, saved = { k = 1.5 }, containerId = BAR },
    })
    env.events.ItemBarAction.OnServerEvent:Fire(p1, { action = "Drop", container = BAR, index = 1 })
    assert.is_nil(t1:get_item_bar_snapshot().slots[1])
    local rows = env.loot_rows()
    assert.equals(1, #rows)
    assert.equals("bass", rows[1].itemId)
    assert.equals(1.75, rows[1].mult)
    assert.equals(1.5, rows[1].cooked)

    -- 其他玩家 p2 在共享世界看到并拾取，保留个体倍率与烤制状态
    p2.Character.Position = { x = rows[1].x, y = rows[1].y, z = rows[1].z }
    env.events.ItemBarAction.OnServerEvent:Fire(p2, { action = "Pickup", value = rows[1].id })
    local p2_slot = t2:get_item_bar_snapshot().slots[1]
    assert.is_not_nil(p2_slot)
    assert.equals("bass", p2_slot.itemId)
    assert.equals(1.75, p2_slot.mult)
    assert.equals(1.5, p2_slot.cooked)

    -- 3-21：武器与普通鱼饵按件丢弃并在地面生成可拾取物，重新拾取后回到独立库存
    t1:set_weapons({ item134 = 2 })
    t1:set_bait({ worm = 3 })
    env.events.ItemBarAction.OnServerEvent:Fire(p1, { action = "Drop", container = "weapon", item_id = "item134" })
    env.events.ItemBarAction.OnServerEvent:Fire(p1, { action = "Drop", container = BAIT, item_id = "worm" })
    assert.equals(1, t1:get_item_bar_snapshot().weapons.item134)
    assert.equals(2, t1:get_item_bar_snapshot().bait.worm)
    rows = env.loot_rows()
    assert.equals(2, #rows)

    -- p1 走近重新拾取回收
    p1.Character.Position = { x = rows[1].x, y = rows[1].y, z = rows[1].z }
    for _, r in ipairs(rows) do
      env.events.ItemBarAction.OnServerEvent:Fire(p1, { action = "Pickup", value = r.id })
    end
    assert.equals(2, t1:get_item_bar_snapshot().weapons.item134)
    assert.equals(3, t1:get_item_bar_snapshot().bait.worm)
    assert.equals(0, #env.loot_rows())
  end)
end)
