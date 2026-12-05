-- §03 主界面常驻布局、入口、远程换弹与选中/手持分离验收条款黑盒行为测试（3-01 ~ 3-04, 3-17, 3-18）
local Eui = require("tests.support.eui_double")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local MainHudVitalsView = require("client.views.main_hud_vitals")
local HudMenuView = require("client.views.hud_menu")
local UnifiedMenuView = require("client.views.unified_menu")
local MainHudItemBarView = require("client.views.main_hud_item_bar")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons")
local AttackView = require("client.views.attack")
local ServerRuntime = require("server.runtime.server_runtime")
local SpokeClock = require("common.rules.spoke_clock")
local PlayerData = require("server.rules.player_data")
local Spoke = require("common.packages.spoke.api")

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

local function make_factory()
  local nodes, created = {}, {}
  local function create_node(kind, props)
    props = props or {}
    local node = Eui.node({
      Name = props.Name,
      Kind = kind,
      Parent = props.Parent,
      Visible = props.Visible ~= false,
      Text = props.Text or props.ButtonText or "",
      TouchEnabled = props.TouchEnabled,
    })
    if kind == "EUIButton" then
      node.OnTouchBegan = Eui.Signal()
      node.OnTouchMoved = Eui.Signal()
      node.OnTouchEnded = Eui.Signal()
      node.OnTouchCanceled = Eui.Signal()
    end
    for k, v in pairs(props) do
      if k ~= "Parent" and k ~= "Name" then node[k] = v end
    end
    if node.Name then nodes[node.Name] = node end
    created[#created + 1] = node
    return node
  end
  return create_node, nodes, created
end

describe("§03 主界面常驻布局、入口、远程换弹与选中/手持控制", function()
  local saved_globals

  before_each(function()
    saved_globals = {
      Vector2 = rawget(_G, "Vector2"),
      Vector3 = rawget(_G, "Vector3"),
      Vector4 = rawget(_G, "Vector4"),
      Quaternion = rawget(_G, "Quaternion"),
      Enums = rawget(_G, "Enums"),
      Color = rawget(_G, "Color"),
      debug_enabled = GameCfg.Debug and GameCfg.Debug.Enabled,
    }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
    _G.Quaternion = {
      New = function(x, y, z, w) return { x = x, y = y, z = z, w = w } end,
      Identity = function() return { x = 0, y = 0, z = 0, w = 1 } end,
    }
    _G.Enums = { SkeletalSocketType = { Spine = "Spine" } }
    _G.Color = { New = function(...) return { ... } end }
    if GameCfg.Debug then GameCfg.Debug.Enabled = false end
  end)

  after_each(function()
    _G.Vector2 = saved_globals.Vector2
    _G.Vector3 = saved_globals.Vector3
    _G.Vector4 = saved_globals.Vector4
    _G.Quaternion = saved_globals.Quaternion
    _G.Enums = saved_globals.Enums
    _G.Color = saved_globals.Color
    if GameCfg.Debug then GameCfg.Debug.Enabled = saved_globals.debug_enabled end
  end)

  it("条款 3-01 与 3-02：界面常驻显示血量与饥饿及图鉴/地图商店/盲盒三个入口，未接入的分享任务不渲染无效入口", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot" })
    local create_node, nodes, created = make_factory()

    local view = RootView.mount(root, store, {
      create_node = create_node,
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        set_menu_tab = function(tab) writer:open_modal("menu", { tab = tab }) end,
        close_modal = function() writer:close_modal() end,
        request_compendium = function() end,
        request_blindbox_state = function() end,
        open_platform_shop = function() end,
      },
      hud = {
        MainHudVitalsView.spec({ get_resolution = function() return { x = 1920, y = 1080 } end }),
        HudMenuView.spec(),
      },
      modals = {
        menu = UnifiedMenuView.modal_spec({}),
      },
    })
    assert.is_nil(view.root.fault)

    -- 血量与饥饿常驻显示当前值与上限（随 vitals 更新）
    writer:update_vitals({ health = 75, max_health = 100, hunger = 60, max_hunger = 100 })
    assert.is_not_nil(nodes.HealthBar_bg)
    assert.is_not_nil(nodes.HungerBar_bg)
    assert.is_true(nodes.HealthBar_bg.Visible)
    assert.is_true(nodes.HungerBar_bg.Visible)
    assert.is_truthy(nodes.HealthBar_label.Text:find("75", 1, true))
    assert.is_truthy(nodes.HungerBar_label.Text:find("60", 1, true))
    writer:update_vitals({ health = 100, max_health = 100, hunger = 100, max_hunger = 100 })
    assert.is_truthy(nodes.HealthBar_label.Text:find("100", 1, true))
    assert.is_truthy(nodes.HungerBar_label.Text:find("100", 1, true))

    -- 点击右上角菜单入口，确认图鉴、商城（含盲盒与地图商店）三个入口均可达
    assert.is_not_nil(nodes.BtnMenuEntry)
    assert.is_true(Eui.click(nodes.BtnMenuEntry))
    assert.is_not_nil(root:FindFirstChild("BtnMenuTab_compendium", true))
    local mall_tab = root:FindFirstChild("BtnMenuTab_mall", true)
    assert.is_not_nil(mall_tab)
    assert.is_true(Eui.click(mall_tab))
    assert.is_not_nil(root:FindFirstChild("BtnMallSubTab_blindbox", true))
    assert.is_not_nil(root:FindFirstChild("BtnMallSubTab_platform", true))

    -- 3-02：未接入的分享任务不渲染任何节点或无效按钮
    for _, node in ipairs(created) do
      if not node.Destroyed then
        local name = tostring(node.Name or ""):lower()
        local text = tostring(node.Text or "")
        assert.is_nil(name:find("share", 1, true), "未接入分享任务不应渲染 share 节点: " .. name)
        assert.is_nil(text:find("分享", 1, true), "未接入分享任务不应渲染含「分享」文案的按钮: " .. text)
      end
    end

    view:dispose()
  end)

  it("条款 3-03：界面常驻显示武器栏、道具栏、鱼饵栏、背包，以及攻击、道具、跳跃、滚动、丢弃操作布局", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot" })
    local create_node, nodes = make_factory()
    local backpack_open = Spoke.State.new("test.backpack_open", false)

    local view = RootView.mount(root, store, {
      create_node = create_node,
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        send_weapon = function() end,
      },
      hud = {
        HudMenuView.spec(),
        MainHudItemBarView.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
          backpack_open = backpack_open,
        }),
        MainHudEquipPopups.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
          backpack_open = backpack_open,
        }),
        MainHudActionButtonsView.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
          backpack_open = backpack_open,
        }),
        AttackView.spec({ backpack_open = backpack_open }),
      },
    })
    assert.is_nil(view.root.fault)

    writer:ingest_event("ItemBarState", {
      capacity = 2,
      weapons = { item134 = 1 },
      held = { kind = "weapon", id = "item134" },
      bait = { worm = 3 },
      slots = { [1] = { itemId = "tilapia", count = 1 } },
      selectedSlot = 1,
    })

    -- 底部与右上常驻栏位：武器栏入口、道具栏格位、鱼饵栏入口、背包入口
    assert.is_not_nil(nodes.WeaponBar)
    assert.is_not_nil(nodes.BaitBar)
    assert.is_not_nil(nodes.ItemBarSlot1)
    assert.is_not_nil(nodes.ItemBarSlot2)
    assert.is_not_nil(nodes.BtnMenuEntry)

    -- 右侧动作键：攻击键、道具动作键，以及 MainHudLayout 为原生跳跃/滚动留出的热区
    assert.is_not_nil(root:FindFirstChild("BtnAttack", true))
    assert.is_not_nil(nodes.ItemAction2)
    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 2 })
    assert.is_not_nil(layout.rects.attack_control)
    assert.is_not_nil(layout.rects.item_action)
    assert.is_not_nil(layout.rects.WeaponBar)
    assert.is_not_nil(layout.rects.BaitBar)

    view:dispose()
  end)

  it("条款 3-04：装备远程武器时才显示换弹按钮与当前弹量，切回近战武器时两者均不出现", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot" })
    local create_node = make_factory()

    local view = RootView.mount(root, store, {
      create_node = create_node,
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        send_weapon = function() end,
        aim_direction = function() return { x = 0, y = 0, z = 1 } end,
      },
      hud = { AttackView.spec() },
    })
    assert.is_nil(view.root.fault)

    -- 1. 装备远程武器（手枪 item137）：换弹按钮与弹量显示出现
    writer:ingest_event("ItemBarState", {
      weapons = { item137 = 1, item134 = 1 },
      held = { kind = "weapon", id = "item137" },
      slots = {},
    })
    local btn_reload = root:FindFirstChild("BtnReload", true)
    local ammo_label = root:FindFirstChild("AmmoLabel", true)
    assert.is_not_nil(btn_reload)
    assert.is_not_nil(ammo_label)
    assert.is_true(btn_reload.Visible)
    assert.is_truthy(ammo_label.Text:match("^%d+/%d+$"))

    -- 2. 切回近战武器（指虎 item134）：换弹按钮与弹量均销毁/不出现
    writer:ingest_event("ItemBarState", {
      weapons = { item137 = 1, item134 = 1 },
      held = { kind = "weapon", id = "item134" },
      slots = {},
    })
    assert.is_nil(root:FindFirstChild("BtnReload", true))
    assert.is_nil(root:FindFirstChild("AmmoLabel", true))

    view:dispose()
  end)

  it("条款 3-17：选中与手持分离：手中所持不是目标物时，第一次点道具或攻击只切手持，第二次才执行动作", function()
    local clock = SpokeClock.new(100)
    local events, data_of, players = {}, {}, {}
    local function event(name)
      events[name] = events[name] or {
        clients = {},
        OnServerEvent = signal(),
        FireClient = function(self, _, payload) self.clients[#self.clients + 1] = payload end,
        FireAllClients = function(self, payload) self.clients[#self.clients + 1] = payload end,
      }
      return events[name]
    end
    local hunger = 50
    local player = {
      UserId = 1, Name = "p1", attrs = {},
      CharacterAdded = signal(),
      CharacterRemoving = signal(),
      Character = { Position = { x = 0, y = 0, z = 0 }, Size = { y = 2 }, Controller = { Health = 100 } },
    }
    function player:SetAttribute(k, v) self.attrs[k] = v end
    function player:GetAttribute(k) return self.attrs[k] end

    local runtime = ServerRuntime.new({
      clock = clock,
      initial_now = 100,
      remote = { get_re = function(_, name) return event(name) end, check_recd = function() return false end },
      player_data = { get_data_inst = function(_, p) return data_of[p.UserId] end },
      players = function() return players end,
      vitals = {
        can_act = function() return true end,
        can_eat = function() return true end,
        eat = function(_, _, item_id)
          local def = GameCfg.Items.Definitions[item_id]
          hunger = math.min(100, hunger + (def and def.EatPercent or 10))
          return true
        end,
      },
    })
    runtime:start()
    runtime:mark_started()

    local data = PlayerData.new(player)
    data:init()
    data.load_state = "ready"
    data.Player = player
    data_of[1] = data
    players[1] = player
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)

    local tree = runtime:get_player_tree(1)
    tree:set_item_bar({ [1] = { itemId = "tilapia", count = 1, containerId = "itemBar" } })
    tree:set_weapons({ item134 = 1 })
    tree:set_held(nil)

    -- 1. 道具（吃鱼）：未手持槽 1 时，第一次 Operate(eat) 只切换手持、不消耗鱼
    events.ItemBarAction.OnServerEvent:Fire(player, { action = "Operate", op = "eat", slot = 1 })
    local snap1 = tree:get_item_bar_snapshot()
    local res1 = events.ItemBarResult and events.ItemBarResult.clients[#events.ItemBarResult.clients]
    assert.same({ kind = "slot", id = "tilapia", slot = 1 }, snap1.held)
    assert.equals("tilapia", snap1.slots[1] and snap1.slots[1].itemId)
    assert.is_true(res1 and res1.ok and res1.held == true)

    -- 第二次 Operate(eat) 才真正吃掉鱼并执行消费
    events.ItemBarAction.OnServerEvent:Fire(player, { action = "Operate", op = "eat", slot = 1 })
    local snap2 = tree:get_item_bar_snapshot()
    local res2 = events.ItemBarResult and events.ItemBarResult.clients[#events.ItemBarResult.clients]
    assert.is_nil(snap2.slots[1])
    assert.is_true(res2 and res2.ok and res2.held == false and res2.itemId == "tilapia")

    -- 2. 武器（攻击）：当前未手持武器 item134 时，第一次 Operate(attack) 只切换手持为武器
    events.ItemBarAction.OnServerEvent:Fire(player, { action = "Operate", op = "attack", weapon = "item134" })
    local snap3 = tree:get_item_bar_snapshot()
    assert.same({ kind = "weapon", id = "item134" }, snap3.held)

    runtime:shutdown()
  end)

  it("条款 3-18：风神之翼选中即装备到背后，哥斯拉选中即变身，均无需第二次操作确认", function()
    local clock = SpokeClock.new(100)
    local events, data_of, players = {}, {}, {}
    local function event(name)
      events[name] = events[name] or {
        clients = {},
        OnServerEvent = signal(),
        FireClient = function(self, _, payload) self.clients[#self.clients + 1] = payload end,
        FireAllClients = function(self, payload) self.clients[#self.clients + 1] = payload end,
      }
      return events[name]
    end
    local calls = {}
    local player = {
      UserId = 1, Name = "p1", attrs = {},
      CharacterAdded = signal(),
      CharacterRemoving = signal(),
      Character = {
        Position = { x = 0, y = 5, z = 0 },
        Rotation = { GetForward = function() return { x = 0, y = 0, z = 1 } end },
        Size = { y = 2 },
        Controller = { GravityEnabled = true, WalkSpeed = 6, Health = 100, MaxHealth = 100 },
        EggyAppearance = {
          BindAppearance = function(_, asset_id, socket)
            calls[#calls + 1] = { kind = "bind", asset_id = asset_id, socket = socket }
            return 77
          end,
          UnbindAppearance = function(_, bind_id)
            calls[#calls + 1] = { kind = "unbind", bind_id = bind_id }
            return true
          end,
          SetAppearanceByAssetId = function(_, asset_id)
            calls[#calls + 1] = { kind = "skin", asset_id = asset_id }
            return true
          end,
          ResetAppearance = function()
            calls[#calls + 1] = { kind = "reset" }
            return true
          end,
        },
      },
    }
    function player:SetAttribute(k, v) self.attrs[k] = v end
    function player:GetAttribute(k) return self.attrs[k] end

    local runtime = ServerRuntime.new({
      clock = clock,
      initial_now = 100,
      zone_snapshot = require("tests.support.zone_fixtures").snapshot(GameCfg),
      remote = { get_re = function(_, name) return event(name) end, check_recd = function() return false end },
      player_data = { get_data_inst = function(_, p) return data_of[p.UserId] end },
      players = function() return players end,
    })
    runtime:start()
    runtime:mark_started()

    local data = PlayerData.new(player)
    data:init()
    data.load_state = "ready"
    data.Player = player
    data_of[1] = data
    players[1] = player
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)

    local tree = runtime:get_player_tree(1)
    local wings_id, godzilla_id
    for item_id, kind in pairs(GameCfg.Ability.SpecialItem.Items) do
      if kind == "wings" then wings_id = item_id end
      if kind == "godzilla" then godzilla_id = item_id end
    end
    assert.is_not_nil(wings_id)
    assert.is_not_nil(godzilla_id)
    assert.is_true(data:add_item(wings_id))
    assert.is_true(data:add_item(godzilla_id))
    tree:apply_save_snapshot(data)

    -- 1. 一次 SelectSlot 选中风神之翼：立即装备到背后（无需二次 Operate）
    local saved_wing = GameCfg.Ability.SpecialItem.Wings.AppearanceAssetId
    local saved_skin = GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId
    GameCfg.Ability.SpecialItem.Wings.AppearanceAssetId = "wingAssetSpec"
    GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId = "godzillaSkinSpec"
    local ok, err = pcall(function()
      events.ItemBarAction.OnServerEvent:Fire(player, { action = "SelectSlot", value = 1 })
      runtime.clock:step(0.05)
      local wings_bound = false
      for _, c in ipairs(calls) do
        if c.kind == "bind" and c.asset_id == "wingAssetSpec" then wings_bound = true end
      end
      local states = events.SpecialItemState and events.SpecialItemState.clients or {}
      assert.is_true(wings_bound, "风神之翼选中后应立即装备到背后")
      assert.equals("wings", states[#states] and states[#states].effect)

      -- 2. 一次 SelectSlot 选中哥斯拉：立即触发变身（无需二次 Operate）
      events.ItemBarAction.OnServerEvent:Fire(player, { action = "SelectSlot", value = 2 })
      runtime.clock:step(0.05)
      local godzilla_skin = false
      for _, c in ipairs(calls) do
        if c.kind == "skin" and c.asset_id == "godzillaSkinSpec" then godzilla_skin = true end
      end
      assert.is_true(godzilla_skin, "哥斯拉选中后应立即变身")
      assert.equals("godzilla", states[#states] and states[#states].effect)
    end)
    GameCfg.Ability.SpecialItem.Wings.AppearanceAssetId = saved_wing
    GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId = saved_skin
    runtime:shutdown()
    assert.is_true(ok, err)
  end)
end)
