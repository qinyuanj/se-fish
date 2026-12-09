-- 客户端统一菜单背包页（UnifiedMenuView + UnifiedMenuBackpack + MainHudBackpackPanel）Spoke 视图黑盒契约测试。
-- 失败方式先列：
--   1. 打开统一菜单背包页未按扩容增量增删格位，或 EUIListView 缺 Direction=1，或 EUIButton 误写 Color 属性；
--   2. 展开/关闭统一菜单未由 Phase+Dock 干净销毁节点，或选格高亮/空格禁点/烤熟前缀显示错误；
--   3. 点击 BtnMoveToItemBar 未经 ItemBarAction 发送 MoveToItemBar，或点击 BtnBackpackUse 未接真实使用协议；
--   4. 统一菜单背包页展开未与 MainHudEquipPopups 及外部遮挡状态联动（关闭装备浮层并隐藏武器/鱼饵栏）；
--   5. 道具栏↔统一菜单背包页双向跨容器拖拽未发 MoveSlot 或误判为 Drop 丢弃；
--   6. 重连重置或根 UI 销毁后遗留面板/格位节点，或 OnClicked 连接未归零。

local spoke = require("common.packages.spoke.api")
local Eui = require("tests.support.eui_double")
local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local UnifiedMenuView = require("client.views.unified_menu")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")
local MainHudItemBarView = require("client.views.main_hud_item_bar")
local MainHudVitalsView = require("client.views.main_hud_vitals")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons")

local State = spoke.State

local ITEM_ROD = GameCfg.Items.Id.StarterRod
local ITEM_FISH = GameCfg.Items.Id.Tilapia
local WEAPON_KNIFE = "item135"

describe("Spoke 统一菜单背包页视图（已下线旧 MainHudBackpackView）", function()
  local saved_globals

  before_each(function()
    saved_globals = {
      Vector2 = rawget(_G, "Vector2"),
      Color = rawget(_G, "Color"),
    }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_globals.Vector2
    _G.Color = saved_globals.Color
  end)

  local function mount_hud(opts)
    opts = opts or {}
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local nodes = {}
    local created = {}

    local function create_node(kind, props)
      local node = Eui.node({
        Name = props.Name,
        Kind = kind,
        Parent = props.Parent,
        Visible = props.Visible,
        Text = props.Text,
        TouchEnabled = props.TouchEnabled,
      })
      if kind == "EUIButton" then
        node.OnTouchBegan = Eui.Signal()
        node.OnTouchEnded = Eui.Signal()
      end
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" then
          node[k] = v
        end
      end
      nodes[node.Name] = node
      created[#created + 1] = node
      return node
    end

    local resolution_fn = opts.get_resolution or function()
      return { x = 1920, y = opts.height or 1080 }
    end

    local backpack_open = opts.backpack_open or State.new("Test.mount_backpack_open", false)
    local open_popup = opts.open_popup or State.new("Test.mount_open_popup", nil)
    local services = {}
    if type(opts.services) == "table" then
      for k, v in pairs(opts.services) do services[k] = v end
    end
    if services.open_modal == nil then services.open_modal = function(id, payload) writer:open_modal(id, payload) end end
    if services.close_modal == nil then services.close_modal = function(id) writer:close_modal(id) end end
    if services.set_menu_tab == nil then services.set_menu_tab = function(tab) writer:set_menu_tab(tab) end end
    if services.clear_red_dot == nil then services.clear_red_dot = function(key) writer:clear_red_dot(key) end end
    if services.get_device_resolution == nil then services.get_device_resolution = resolution_fn end

    local hud_specs = {}
    if opts.with_equip_popups then
      hud_specs[#hud_specs + 1] = MainHudEquipPopups.spec({
        get_resolution = resolution_fn,
        open_popup = open_popup,
        backpack_open = backpack_open,
      })
    end

    local view = RootView.mount(root_node, store, {
      create_node = create_node,
      services = services,
      hud = hud_specs,
      modals = {
        menu = UnifiedMenuView.modal_spec({
          get_resolution = resolution_fn,
          send_action = opts.send_action,
          send_item_bar = opts.send_item_bar,
          backpack_open = backpack_open,
          open_popup = open_popup,
          on_open_changed = opts.on_open_changed,
        }),
      },
    })
    assert.is_nil(view.root.fault)
    return {
      store = store,
      writer = writer,
      root_node = root_node,
      view = view,
      nodes = nodes,
      created = created,
      backpack_open = backpack_open,
      open_popup = open_popup,
    }
  end

  it("底部道具栏已下线 BtnBackpack，通过统一菜单背包页展开并随扩容增量增删格位", function()
    local env = mount_hud({ height = 1080 })

    assert.is_nil(env.nodes.BtnBackpack)
    assert.is_nil(env.nodes.LabelBackpack)
    assert.is_nil(env.nodes.PanelUnifiedMenu)

    env.writer:ingest_event("ItemBarState", {
      slotCount = 2,
      slots = {},
      backpackCount = 5,
      backpack = {},
    })

    -- 打开统一菜单背包页：挂载 BackpackSlot1..5
    env.writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(env.backpack_open:now())
    assert.equals(1, env.nodes.BackpackGridScroll.Direction)
    local slot1 = env.nodes.BackpackSlot1
    local slot5 = env.nodes.BackpackSlot5
    assert.is_not_nil(slot1)
    assert.is_not_nil(slot5)
    assert.is_nil(env.nodes.BackpackSlot6)
    assert.is_nil(slot1.Color)
    assert.is_true(env.nodes.BackpackLabel1.LocalZOrder > slot1.LocalZOrder)

    -- 升级扩容到 10 格背包：原有 1..5 格复用、新增 6..10 格
    env.writer:ingest_event("ItemBarState", {
      slotCount = 5,
      slots = {},
      backpackCount = 10,
      backpack = {},
    })
    assert.equals(slot1, env.nodes.BackpackSlot1)
    assert.is_not_nil(env.nodes.BackpackSlot10)
    assert.is_nil(env.nodes.BackpackSlot11)

    -- 快照格数减少：超出格位立即销毁并断开连接
    local slot10 = env.nodes.BackpackSlot10
    env.writer:ingest_event("ItemBarState", {
      slotCount = 5,
      slots = {},
      backpackCount = 5,
      backpack = {},
    })
    assert.is_true(slot10.Destroyed)
    assert.equals(0, slot10.OnClicked:Count())

    env.view:dispose()
  end)

  it("展开/关闭统一菜单背包页、格位文案（含烤熟前缀）与选格高亮按 Phase+Dock 干净运行", function()
    local env = mount_hud({ height = 1080 })
    local fish_name = GameCfg.Items.Definitions[ITEM_FISH].Name
    local rod_name = GameCfg.Items.Definitions[ITEM_ROD].Name

    env.writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = {},
      backpackCount = 5,
      backpack = {
        [1] = { itemId = ITEM_FISH, count = 1, cooked = GameCfg.Items.CookedPriceScale },
        [2] = { itemId = ITEM_ROD, count = 1 },
      },
    })

    env.writer:open_modal("menu", { tab = "backpack" })
    local panel = env.nodes.PanelUnifiedMenu
    local btn_close = env.nodes.BtnUnifiedMenuClose
    local slot1 = env.nodes.BackpackSlot1
    local slot2 = env.nodes.BackpackSlot2
    local slot3 = env.nodes.BackpackSlot3
    assert.is_not_nil(panel)
    assert.is_not_nil(btn_close)
    assert.equals(GameCfg.Grill.CookedPrefix .. fish_name, env.nodes.BackpackLabel1.Text)
    assert.equals(rod_name, env.nodes.BackpackLabel2.Text)
    assert.equals("空", env.nodes.BackpackLabel3.Text)
    assert.is_true(env.nodes.BackpackLabel1.OutlineEnabled)
    assert.equals(Tokens.font(true), env.nodes.BackpackLabel1.Font)
    assert.same(Tokens.COLOR.WHITE, env.nodes.BackpackLabel1.TextColor)
    assert.same(Tokens.COLOR.DISABLED, env.nodes.BackpackLabel3.TextColor)
    assert.is_true(slot1.TouchEnabled)
    assert.is_true(slot2.TouchEnabled)
    assert.is_false(slot3.TouchEnabled)
    -- 非空背包打开后自动选中第一个非空槽位，右栏直接展示动作按钮
    assert.same(Tokens.COLOR.SELECTED, slot1.ButtonNormalColor)
    assert.is_true(env.nodes.BtnMoveToItemBar.Visible)
    assert.is_true(env.nodes.BtnMoveToItemBar.TouchEnabled)
    assert.equals("放进道具栏", env.nodes.LabelMoveToItemBar.Text)

    assert.is_false(Eui.click(slot3))
    assert.is_true(env.nodes.BtnMoveToItemBar.Visible)

    local backdrop = env.nodes.PanelUnifiedMenu_backdrop
    assert.is_not_nil(backdrop)
    assert.equals(Tokens.ASSET.MODAL_MASK, backdrop.Image)
    assert.equals(Tokens.Z.MODAL_MASK, backdrop.LocalZOrder)
    assert.equals(Tokens.Z.MODAL_PANEL, panel.LocalZOrder)
    assert.equals("", btn_close.ButtonText)
    assert.equals("", env.nodes.BtnMoveToItemBar.ButtonText)

    local title_node = env.nodes.LabelUnifiedMenuTitle
    local title_r = Layout.rect(title_node.Position.x, title_node.Position.y, title_node.Size.x, title_node.Size.y)
    local close_r = Layout.rect(btn_close.Position.x, btn_close.Position.y, btn_close.Size.x, btn_close.Size.y)
    assert.is_false(Layout.overlaps(title_r, close_r), "LabelUnifiedMenuTitle 与 BtnUnifiedMenuClose 不得重叠")

    -- 点击第 2 格再点回第 1 格：高亮切换并保留右栏动作按钮
    local normal_color = slot2.ButtonNormalColor
    assert.is_true(Eui.click(slot2))
    assert.same(Tokens.COLOR.SELECTED, slot2.ButtonNormalColor)
    assert.same(normal_color, slot1.ButtonNormalColor)
    assert.is_true(Eui.click(slot1))
    assert.same(Tokens.COLOR.SELECTED, slot1.ButtonNormalColor)
    assert.same(normal_color, slot2.ButtonNormalColor)
    assert.is_true(env.nodes.BtnMoveToItemBar.Visible)
    assert.is_true(env.nodes.BtnMoveToItemBar.TouchEnabled)
    assert.equals("放进道具栏", env.nodes.LabelMoveToItemBar.Text)

    -- 点击关闭按钮：Phase 卸载，遮罩/面板/全部格位销毁且连接归零
    assert.is_true(Eui.click(btn_close))
    assert.is_false(env.backpack_open:now())
    assert.is_true(backdrop.Destroyed)
    assert.is_true(panel.Destroyed)
    assert.is_true(slot1.Destroyed)
    assert.is_true(slot2.Destroyed)
    assert.equals(0, btn_close.OnClicked:Count())
    assert.equals(0, slot1.OnClicked:Count())

    -- 再次展开后点遮罩也可收起
    env.writer:open_modal("menu", { tab = "backpack" })
    local backdrop_dismiss = env.nodes.PanelUnifiedMenu_backdrop
    assert.is_true(Eui.click(backdrop_dismiss))
    assert.is_true(backdrop_dismiss.Destroyed)
    assert.is_false(env.backpack_open:now())

    env.view:dispose()
  end)

  it("BtnMoveToItemBar 上行 MoveToItemBar，BtnBackpackUse 接真实 MoveToItemBar -> SelectSlot -> Operate(eat) 使用链", function()
    local ClientHostAdapter = require("client.host.host_adapter")
    local sent = {}
    local services = ClientHostAdapter.new({
      remote = {
        get_re = function(_, name)
          return {
            FireServer = function(_, payload)
              sent[#sent + 1] = { name = name, payload = payload }
            end,
          }
        end,
      },
    })

    local env = mount_hud({ height = 1080, services = services })

    env.writer:ingest_event("ItemBarState", {
      slotCount = 2,
      slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
      backpackCount = 5,
      backpack = { [2] = { itemId = ITEM_FISH, count = 1 } },
    })

    env.writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(Eui.click(env.nodes.BackpackSlot2))
    assert.is_true(Eui.click(env.nodes.BtnMoveToItemBar))
    assert.equals(1, #sent)
    assert.equals("ItemBarAction", sent[1].name)
    assert.same({ action = "MoveToItemBar", value = 2, swap_if_full = true }, sent[1].payload)

    -- 背包内点击「吃」(BtnBackpackUse)：先 MoveToItemBar，收到回执并跨冷却后发 SelectSlot，再发 Operate(eat)
    assert.is_true(Eui.click(env.nodes.BtnBackpackUse))
    assert.equals(2, #sent)
    assert.same({ action = "MoveToItemBar", value = 2, swap_if_full = true }, sent[2].payload)

    env.writer:ingest_event("ItemBarResult", { ok = true, action = "MoveToItemBar", from_slot = 2, to_slot = 2 })
    env.writer:advance_clock(0.15)
    assert.equals(3, #sent)
    assert.same({ action = "SelectSlot", value = 2 }, sent[3].payload)

    env.writer:advance_clock(0.15)
    assert.equals(4, #sent)
    assert.equals("ItemBarAction", sent[4].name)
    assert.equals("Operate", sent[4].payload.action)
    assert.equals("eat", sent[4].payload.op)
    assert.equals(2, sent[4].payload.slot)

    env.view:dispose()
  end)

  it("统一菜单背包页与 MainHudEquipPopups 协同控制遮挡：关闭装备浮层并隐藏武器/鱼饵栏", function()
    local backpack_open = State.new("Test.backpack_open", false)
    local open_popup = State.new("Test.open_popup", nil)
    local occlusion_log = {}

    local env = mount_hud({
      height = 1080,
      with_equip_popups = true,
      backpack_open = backpack_open,
      open_popup = open_popup,
      on_open_changed = function(is_open)
        occlusion_log[#occlusion_log + 1] = is_open
      end,
    })

    env.writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = {},
      backpackCount = 5,
      backpack = {},
      weapons = { [WEAPON_KNIFE] = 1 },
      selectedWeapon = WEAPON_KNIFE,
      bait = { [GameCfg.Items.Id.Worm] = 3 },
      selectedBait = GameCfg.Items.Id.Worm,
    })

    assert.is_true(Eui.click(env.nodes.WeaponBar))
    local dismiss = env.nodes.PopupDismiss
    assert.is_not_nil(dismiss)
    assert.equals("Weapon", open_popup:now())

    -- 打开统一菜单背包页：装备浮层销毁，武器栏/鱼饵栏隐藏且不可点
    env.writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(backpack_open:now())
    assert.is_nil(open_popup:now())
    assert.is_true(dismiss.Destroyed)
    assert.is_false(env.nodes.WeaponBar.Visible)
    assert.is_false(env.nodes.WeaponBar.TouchEnabled)
    assert.is_false(env.nodes.BaitBar.Visible)
    assert.is_false(env.nodes.BaitBar.TouchEnabled)
    assert.is_true(occlusion_log[#occlusion_log])

    -- 关闭统一菜单：武器栏与鱼饵栏恢复可见可点
    assert.is_true(Eui.click(env.nodes.BtnUnifiedMenuClose))
    assert.is_false(backpack_open:now())
    assert.is_true(env.nodes.WeaponBar.Visible)
    assert.is_true(env.nodes.WeaponBar.TouchEnabled)
    assert.is_true(env.nodes.BaitBar.Visible)
    assert.is_true(env.nodes.BaitBar.TouchEnabled)
    assert.is_false(occlusion_log[#occlusion_log])

    env.view:dispose()
  end)

  it("支持统一菜单内背包换格与道具栏↔统一菜单背包双向跨容器拖拽（绝不误判 Drop 丢弃）", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local nodes = {}
    local actions = {}
    local backpack_open = State.new("Test.drag_backpack_open", false)
    local open_popup = State.new("Test.drag_open_popup", nil)
    local resolvers = {}
    local hud_bridge = {
      backpack_open = backpack_open,
      open_popup = open_popup,
      drop_resolvers = resolvers,
      menu_panel_bounds = nil,
    }

    local function create_node(kind, props)
      local node = Eui.node({
        Name = props.Name, Kind = kind, Parent = props.Parent,
        Visible = props.Visible, Text = props.Text, TouchEnabled = props.TouchEnabled,
      })
      if kind == "EUIButton" then
        node.OnTouchBegan = Eui.Signal()
        node.OnTouchEnded = Eui.Signal()
      end
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" then node[k] = v end
      end
      nodes[node.Name] = node
      return node
    end

    local function send_action(action, value)
      actions[#actions + 1] = { action = action, value = value }
    end

    local view = RootView.mount(root_node, store, {
      create_node = create_node,
      ui_coord = { hud_bridge = hud_bridge },
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        set_menu_tab = function(tab) writer:set_menu_tab(tab) end,
        clear_red_dot = function(key) writer:clear_red_dot(key) end,
      },
      hud = {
        MainHudItemBarView.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
          backpack_open = backpack_open,
          send_action = send_action,
          resolve_drop_target = function(pos) return resolvers.backpack and resolvers.backpack(pos) or nil end,
          on_drop_resolver = function(fn) resolvers.item_bar = fn end,
          is_in_drop_panel = function(pos)
            local b = hud_bridge.menu_panel_bounds
            return type(pos) == "table" and type(b) == "table"
              and pos.x >= b.left and pos.x <= b.right and pos.y >= b.bottom and pos.y <= b.top
          end,
        }),
      },
      modals = {
        menu = UnifiedMenuView.modal_spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
          send_action = send_action,
        }),
      },
    })
    assert.is_nil(view.root.fault)

    writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
      backpackCount = 5,
      backpack = { [1] = { itemId = ITEM_FISH, count = 1 } },
    })

    -- 打开统一菜单背包页：底部道具栏保持可见
    writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(backpack_open:now())
    assert.is_true(nodes.ItemBarSlot1.Visible)
    assert.is_true(nodes.BackpackSlot1.Visible)

    local function to_screen(node)
      local x, y = node.Position.x, node.Position.y
      local cur = node.Parent
      while cur ~= nil and cur ~= root_node do
        if cur.Position ~= nil and cur.Size ~= nil then
          x = x + (cur.Position.x - cur.Size.x / 2)
          y = y + (cur.Position.y - cur.Size.y / 2)
        end
        cur = cur.Parent
      end
      return { x = x, y = y }
    end
    local bp1 = to_screen(nodes.BackpackSlot1)
    local bp3 = to_screen(nodes.BackpackSlot3)
    local ib1 = nodes.ItemBarSlot1.Position
    local ib2 = nodes.ItemBarSlot2.Position

    -- 1. 背包内互换格位：背包 1 -> 背包 3
    nodes.BackpackSlot1.OnTouchBegan:Fire({ BeganPosition = { x = bp1.x, y = bp1.y } })
    nodes.BackpackSlot1.OnTouchEnded:Fire({ EndedPosition = { x = bp3.x, y = bp3.y } })
    assert.same({
      action = "MoveSlot",
      value = {
        from = GameCfg.Items.ContainerId.Backpack, index = 1,
        target = GameCfg.Items.ContainerId.Backpack, slot = 3,
      },
    }, actions[1])

    -- 2. 背包 -> 道具栏：背包 1 -> 道具栏 2
    nodes.BackpackSlot1.OnTouchBegan:Fire({ BeganPosition = { x = bp1.x, y = bp1.y } })
    nodes.BackpackSlot1.OnTouchEnded:Fire({ EndedPosition = { x = ib2.x, y = ib2.y } })
    assert.same({
      action = "MoveSlot",
      value = {
        from = GameCfg.Items.ContainerId.Backpack, index = 1,
        target = GameCfg.Items.ContainerId.ItemBar, slot = 2,
      },
    }, actions[2])

    -- 3. 道具栏 -> 统一菜单背包：道具栏 1 -> 背包 3（必须发 MoveSlot，绝不误判为 Drop！）
    nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = ib1.x, y = ib1.y } })
    nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = bp3.x, y = bp3.y } })
    assert.same({
      action = "MoveSlot",
      value = {
        from = GameCfg.Items.ContainerId.ItemBar, index = 1,
        target = GameCfg.Items.ContainerId.Backpack, slot = 3,
      },
    }, actions[3])

    -- 4. 道具栏拖到统一菜单面板内空白处松手：不误发 Drop
    local panel = nodes.PanelUnifiedMenu
    nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = ib1.x, y = ib1.y } })
    nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = panel.Position.x + panel.Size.x * 0.4, y = panel.Position.y } })
    assert.equals(3, #actions)

    view:dispose()
    assert.is_nil(resolvers.item_bar)
    assert.is_nil(resolvers.backpack)
  end)

  it("重连重置与根 UI 销毁后全部节点及信号连接归零，关屏 hud_visible=false 隐藏常驻 HUD", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local screen_main = Eui.node({ Name = "ScreenMain", Parent = root_node })
    local nodes = {
      ImageCoin = Eui.node({ Name = "ImageCoin", Parent = screen_main }),
      LabelCoin = Eui.node({ Name = "LabelCoin", Parent = screen_main }),
    }
    local created = {}
    local backpack_open = State.new("Test.hide_backpack_open", false)
    local open_popup = State.new("Test.hide_open_popup", nil)

    local function create_node(kind, props)
      local node = Eui.node({
        Name = props.Name, Kind = kind, Parent = props.Parent,
        Visible = props.Visible, Text = props.Text, TouchEnabled = props.TouchEnabled,
      })
      if kind == "EUIButton" then
        node.OnTouchBegan = Eui.Signal()
        node.OnTouchEnded = Eui.Signal()
      end
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" then node[k] = v end
      end
      nodes[node.Name] = node
      created[#created + 1] = node
      return node
    end

    local view = RootView.mount(root_node, store, {
      create_node = create_node,
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        set_menu_tab = function(tab) writer:set_menu_tab(tab) end,
        clear_red_dot = function(key) writer:clear_red_dot(key) end,
      },
      hud = {
        MainHudVitalsView.spec({ get_resolution = function() return { x = 1920, y = 1080 } end, notify = function() end }),
        MainHudEquipPopups.spec({ get_resolution = function() return { x = 1920, y = 1080 } end, open_popup = open_popup, backpack_open = backpack_open }),
        MainHudItemBarView.spec({ get_resolution = function() return { x = 1920, y = 1080 } end, backpack_open = backpack_open }),
        MainHudActionButtonsView.spec({ get_resolution = function() return { x = 1920, y = 1080 } end, backpack_open = backpack_open }),
      },
      modals = {
        menu = UnifiedMenuView.modal_spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
          backpack_open = backpack_open,
          open_popup = open_popup,
        }),
      },
    })
    assert.is_nil(view.root.fault)

    writer:update_vitals({ health = 100, max_health = 100, hunger = 0, max_hunger = 100 })
    writer:ingest_event("ItemBarState", {
      slotCount = 3, selectedSlot = 1,
      slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
      backpackCount = 5,
      backpack = { [1] = { itemId = ITEM_FISH, count = 1 } },
      weapons = { [WEAPON_KNIFE] = 1 },
      selectedWeapon = WEAPON_KNIFE,
    })

    writer:open_modal("menu", { tab = "backpack" })
    local panel = nodes.PanelUnifiedMenu
    assert.is_not_nil(panel)
    assert.is_true(backpack_open:now())

    -- 1. 重连重置：旧面板销毁，backpack_open 复位
    writer:reset_session("reconnect")
    assert.is_true(panel.Destroyed)
    assert.is_false(backpack_open:now())

    -- 2. 关屏 hud_visible=false：常驻主 HUD 全部隐藏，重开恢复
    writer:ingest_event("ItemBarState", {
      slotCount = 3, selectedSlot = 1,
      slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
      backpackCount = 5, backpack = {},
      weapons = { [WEAPON_KNIFE] = 1 }, selectedWeapon = WEAPON_KNIFE,
    })
    writer:set_hud_visible(false)
    for _, name in ipairs({
      "CoinCapsule", "CoinIcon", "CoinLabel",
      "HealthBar_bg", "HealthBar", "HealthBar_label",
      "HungerBar_bg", "HungerBar", "HungerBar_label",
      "WeaponBar", "WeaponBarLabel", "BaitBar", "BaitBarLabel",
      "ItemBarSlot1", "ItemBarIcon1", "ItemBarLabel1", "ItemBarAmount1",
      "ItemAction2", "BtnItemActionLabel",
    }) do
      assert.is_false(nodes[name].Visible, "关屏后节点不得残留可见: " .. name)
    end

    writer:set_hud_visible(true)
    assert.is_true(nodes.ItemBarSlot1.Visible)
    assert.is_true(nodes.ItemAction2.Visible)

    -- 3. 根 UI 销毁：全部节点销毁，连接归零
    root_node:Destroy()
    assert.is_false(backpack_open:now())
    for _, node in ipairs(created) do
      assert.is_true(node.Destroyed, "根 UI 销毁后节点不得残留: " .. tostring(node.Name))
      assert.equals(0, node.OnClicked:Count(), "根 UI 销毁后信号连接必须归零: " .. tostring(node.Name))
    end
  end)
end)
