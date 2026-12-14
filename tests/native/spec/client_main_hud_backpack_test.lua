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
local Host = require("tests.support.client_hud_host")
local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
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
  Host.use_globals()

  local function mount_hud(opts)
    opts = opts or {}
    local res_fn = opts.get_resolution or function() return { x = 1920, y = opts.height or 1080 } end
    local backpack_open = opts.backpack_open or State.new("Test.mount_backpack_open", false)
    local open_popup = opts.open_popup or State.new("Test.mount_open_popup", nil)
    local hud_specs = {}
    if opts.with_equip_popups then
      hud_specs[#hud_specs + 1] = MainHudEquipPopups.spec({
        get_resolution = res_fn, open_popup = open_popup, backpack_open = backpack_open,
      })
    end
    for _, spec in ipairs(opts.hud or {}) do hud_specs[#hud_specs + 1] = spec end

    local env = Host.mount({
      initial_now = 100,
      height = opts.height,
      get_resolution = res_fn,
      touch_default = false,
      root = opts.root,
      nodes = opts.nodes,
      services = opts.services,
      ui_coord = opts.ui_coord,
      hud = hud_specs,
      modals = {
        menu = UnifiedMenuView.modal_spec({
          get_resolution = res_fn,
          send_action = opts.send_action,
          send_item_bar = opts.send_item_bar,
          backpack_open = not opts.backpack_open_nil and backpack_open or nil,
          open_popup = not opts.backpack_open_nil and open_popup or nil,
          on_open_changed = opts.on_open_changed,
        }),
      },
    })
    env.backpack_open = backpack_open
    env.open_popup = open_popup
    return env
  end

  it("底部道具栏已下线 BtnBackpack，通过统一菜单背包页展开并随扩容增量增删格位", function()
    local env = mount_hud({})
    assert.is_nil(env.nodes.BtnBackpack)
    assert.is_nil(env.nodes.LabelBackpack)
    assert.is_nil(env.nodes.PanelUnifiedMenu)

    env:ingest("ItemBarState", { slotCount = 2, slots = {}, backpackCount = 5, backpack = {} })
    env.writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(env.backpack_open:now())
    assert.equals(1, env.nodes.BackpackGridScroll.Direction)
    local slot1, slot5 = env.nodes.BackpackSlot1, env.nodes.BackpackSlot5
    assert.is_not_nil(slot1)
    assert.is_not_nil(slot5)
    assert.is_nil(env.nodes.BackpackSlot6)
    assert.is_nil(slot1.Color)
    assert.is_true(env.nodes.BackpackLabel1.LocalZOrder > slot1.LocalZOrder)

    env:ingest("ItemBarState", { slotCount = 5, slots = {}, backpackCount = 10, backpack = {} })
    assert.equals(slot1, env.nodes.BackpackSlot1)
    assert.is_not_nil(env.nodes.BackpackSlot10)
    assert.is_nil(env.nodes.BackpackSlot11)

    local slot10 = env.nodes.BackpackSlot10
    env:ingest("ItemBarState", { slotCount = 5, slots = {}, backpackCount = 5, backpack = {} })
    assert.is_true(slot10.Destroyed)
    assert.equals(0, slot10.OnClicked:Count())
    env:dispose()
  end)

  it("展开/关闭统一菜单背包页、格位文案（含烤熟前缀）与选格高亮按 Phase+Dock 干净运行", function()
    local env = mount_hud({})
    local fish_name, rod_name = GameCfg.Items.Definitions[ITEM_FISH].Name, GameCfg.Items.Definitions[ITEM_ROD].Name
    env:ingest("ItemBarState", {
      slotCount = 4, slots = {}, backpackCount = 5,
      backpack = {
        [1] = { itemId = ITEM_FISH, count = 1, cooked = GameCfg.Items.CookedPriceScale },
        [2] = { itemId = ITEM_ROD, count = 1 },
      },
    })

    env.writer:open_modal("menu", { tab = "backpack" })
    local panel, btn_close = env.nodes.PanelUnifiedMenu, env.nodes.BtnUnifiedMenuClose
    local slot1, slot2, slot3 = env.nodes.BackpackSlot1, env.nodes.BackpackSlot2, env.nodes.BackpackSlot3
    assert.is_not_nil(panel)
    assert.is_not_nil(btn_close)
    assert.equals(GameCfg.Grill.CookedPrefix .. fish_name, env.nodes.BackpackLabel1.Text)
    assert.equals(rod_name, env.nodes.BackpackLabel2.Text)
    assert.equals("空", env.nodes.BackpackLabel3.Text)
    assert.is_true(env.nodes.BackpackLabel1.OutlineEnabled)
    assert.equals(Tokens.font(true), env.nodes.BackpackLabel1.Font)
    assert.same(Tokens.COLOR.WHITE, env.nodes.BackpackLabel1.TextColor)
    assert.same(Tokens.COLOR.DISABLED, env.nodes.BackpackLabel3.TextColor)
    assert.is_true(slot1.TouchEnabled and slot2.TouchEnabled)
    assert.is_false(slot3.TouchEnabled)
    assert.same(Tokens.COLOR.SELECTED, slot1.ButtonNormalColor)
    assert.is_true(env.nodes.BtnMoveToItemBar.Visible and env.nodes.BtnMoveToItemBar.TouchEnabled)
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
    assert.is_false(Layout.overlaps(Host.rect_of(env.nodes.LabelUnifiedMenuTitle), Host.rect_of(btn_close)),
      "LabelUnifiedMenuTitle 与 BtnUnifiedMenuClose 不得重叠")

    local normal_color = slot2.ButtonNormalColor
    assert.is_true(Eui.click(slot2))
    assert.same(Tokens.COLOR.SELECTED, slot2.ButtonNormalColor)
    assert.same(normal_color, slot1.ButtonNormalColor)
    assert.is_true(Eui.click(slot1))
    assert.same(Tokens.COLOR.SELECTED, slot1.ButtonNormalColor)
    assert.same(normal_color, slot2.ButtonNormalColor)
    assert.is_true(env.nodes.BtnMoveToItemBar.Visible and env.nodes.BtnMoveToItemBar.TouchEnabled)
    assert.equals("放进道具栏", env.nodes.LabelMoveToItemBar.Text)

    assert.is_true(Eui.click(btn_close))
    assert.is_false(env.backpack_open:now())
    env:assert_cleaned({ backdrop, panel, slot1, slot2, btn_close }, false, "关闭统一菜单")

    env.writer:open_modal("menu", { tab = "backpack" })
    local backdrop_dismiss = env.nodes.PanelUnifiedMenu_backdrop
    assert.is_true(Eui.click(backdrop_dismiss))
    assert.is_true(backdrop_dismiss.Destroyed)
    assert.is_false(env.backpack_open:now())
    env:dispose()
  end)

  it("BtnMoveToItemBar 上行 MoveToItemBar，BtnBackpackUse 接真实 MoveToItemBar -> SelectSlot -> Operate(eat) 使用链", function()
    local services, sent = Host.mock_remote_services()
    local env = mount_hud({ services = services })
    env:ingest("ItemBarState", {
      slotCount = 2, slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
      backpackCount = 5, backpack = { [2] = { itemId = ITEM_FISH, count = 1 } },
    })

    env.writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(Eui.click(env.nodes.BackpackSlot2))
    assert.is_true(Eui.click(env.nodes.BtnMoveToItemBar))
    assert.same({ name = "ItemBarAction", payload = { action = "MoveToItemBar", value = 2, swap_if_full = true } }, sent[1])

    -- ADR-0050：背包内点击「吃」(BtnBackpackUse) 单步直发 Operate(eat, container="backpack")
    assert.is_true(Eui.click(env.nodes.BtnBackpackUse))
    assert.equals(2, #sent)
    assert.equals("ItemBarAction", sent[2].name)
    assert.equals("Operate", sent[2].payload.action)
    assert.equals("eat", sent[2].payload.op)
    assert.equals("backpack", sent[2].payload.container)
    assert.equals(2, sent[2].payload.slot)
    env:dispose()
  end)

  it("统一菜单背包页与 MainHudEquipPopups 协同控制遮挡：关闭装备浮层并隐藏武器/鱼饵栏", function()
    local backpack_open = State.new("Test.backpack_open", false)
    local open_popup = State.new("Test.open_popup", nil)
    local occlusion_log = {}
    local env = mount_hud({
      with_equip_popups = true,
      backpack_open = backpack_open,
      open_popup = open_popup,
      on_open_changed = function(is_open) occlusion_log[#occlusion_log + 1] = is_open end,
    })
    env:ingest("ItemBarState", {
      slotCount = 4, slots = {}, backpackCount = 5, backpack = {},
      weapons = { [WEAPON_KNIFE] = 1 }, selectedWeapon = WEAPON_KNIFE,
      bait = { [GameCfg.Items.Id.Worm] = 3 }, selectedBait = GameCfg.Items.Id.Worm,
    })

    assert.is_true(Eui.click(env.nodes.WeaponBar))
    local dismiss = env.nodes.PopupDismiss
    assert.is_not_nil(dismiss)
    assert.equals("Weapon", open_popup:now())

    env.writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(backpack_open:now())
    assert.is_nil(open_popup:now())
    assert.is_true(dismiss.Destroyed)
    assert.is_false(env.nodes.WeaponBar.Visible or env.nodes.WeaponBar.TouchEnabled)
    assert.is_false(env.nodes.BaitBar.Visible or env.nodes.BaitBar.TouchEnabled)
    assert.is_true(occlusion_log[#occlusion_log])

    assert.is_true(Eui.click(env.nodes.BtnUnifiedMenuClose))
    assert.is_false(backpack_open:now())
    assert.is_true(env.nodes.WeaponBar.Visible and env.nodes.WeaponBar.TouchEnabled)
    assert.is_true(env.nodes.BaitBar.Visible and env.nodes.BaitBar.TouchEnabled)
    assert.is_false(occlusion_log[#occlusion_log])
    env:dispose()
  end)

  it("支持统一菜单内背包换格与道具栏↔统一菜单背包双向跨容器拖拽（绝不误判 Drop 丢弃）", function()
    local actions, resolvers = {}, {}
    local backpack_open = State.new("Test.drag_backpack_open", false)
    local open_popup = State.new("Test.drag_open_popup", nil)
    local hud_bridge = { backpack_open = backpack_open, open_popup = open_popup, drop_resolvers = resolvers }
    local function send_action(action, value) actions[#actions + 1] = { action = action, value = value } end

    local env = mount_hud({
      ui_coord = { hud_bridge = hud_bridge },
      send_action = send_action,
      backpack_open_nil = true,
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
    })
    env:ingest("ItemBarState", {
      slotCount = 4, slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
      backpackCount = 5, backpack = { [1] = { itemId = ITEM_FISH, count = 1 } },
    })

    env.writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(backpack_open:now() and env.nodes.ItemBarSlot1.Visible and env.nodes.BackpackSlot1.Visible)

    local bp1, bp3 = Host.to_screen(env.nodes.BackpackSlot1, env.root_node), Host.to_screen(env.nodes.BackpackSlot3, env.root_node)
    local ib1, ib2 = env.nodes.ItemBarSlot1.Position, env.nodes.ItemBarSlot2.Position
    local cid = GameCfg.Items.ContainerId

    Host.drag(env.nodes.BackpackSlot1, bp1, bp3)
    assert.same({ action = "MoveSlot", value = { from = cid.Backpack, index = 1, target = cid.Backpack, slot = 3 } }, actions[1])

    Host.drag(env.nodes.BackpackSlot1, bp1, ib2)
    assert.same({ action = "MoveSlot", value = { from = cid.Backpack, index = 1, target = cid.ItemBar, slot = 2 } }, actions[2])

    Host.drag(env.nodes.ItemBarSlot1, ib1, bp3)
    assert.same({ action = "MoveSlot", value = { from = cid.ItemBar, index = 1, target = cid.Backpack, slot = 3 } }, actions[3])

    local panel = env.nodes.PanelUnifiedMenu
    Host.drag(env.nodes.ItemBarSlot1, ib1, { x = panel.Position.x + panel.Size.x * 0.4, y = panel.Position.y })
    assert.equals(3, #actions)

    env:dispose()
    assert.is_nil(resolvers.item_bar)
    assert.is_nil(resolvers.backpack)
  end)

  it("重连重置与根 UI 销毁后全部节点及信号连接归零，关屏 hud_visible=false 隐藏常驻 HUD", function()
    local root_node = Eui.node({ Name = "UIRoot" })
    local screen_main = Eui.node({ Name = "ScreenMain", Parent = root_node })
    local pre_nodes = {
      ImageCoin = Eui.node({ Name = "ImageCoin", Parent = screen_main }),
      LabelCoin = Eui.node({ Name = "LabelCoin", Parent = screen_main }),
    }
    local res_fn = function() return { x = 1920, y = 1080 } end
    local backpack_open = State.new("Test.hide_backpack_open", false)
    local open_popup = State.new("Test.hide_open_popup", nil)
    local env = mount_hud({
      root = root_node,
      nodes = pre_nodes,
      backpack_open = backpack_open,
      open_popup = open_popup,
      with_equip_popups = true,
      hud = {
        MainHudVitalsView.spec({ get_resolution = res_fn, notify = function() end }),
        MainHudItemBarView.spec({ get_resolution = res_fn, backpack_open = backpack_open }),
        MainHudActionButtonsView.spec({ get_resolution = res_fn, backpack_open = backpack_open }),
      },
    })

    env.writer:update_vitals({ health = 100, max_health = 100, hunger = 0, max_hunger = 100 })
    local state = {
      slotCount = 3, selectedSlot = 1, slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
      backpackCount = 5, backpack = { [1] = { itemId = ITEM_FISH, count = 1 } },
      weapons = { [WEAPON_KNIFE] = 1 }, selectedWeapon = WEAPON_KNIFE,
    }
    env:ingest("ItemBarState", state)
    env.writer:open_modal("menu", { tab = "backpack" })
    local panel = env.nodes.PanelUnifiedMenu
    assert.is_not_nil(panel)
    assert.is_true(backpack_open:now())

    env.writer:reset_session("reconnect")
    assert.is_true(panel.Destroyed)
    assert.is_false(backpack_open:now())

    env:ingest("ItemBarState", state)
    env.writer:set_hud_visible(false)
    for _, name in ipairs({
      "CoinCapsule", "CoinIcon", "CoinLabel", "HealthBar_bg", "HealthBar", "HealthBar_label",
      "HungerBar_bg", "HungerBar", "HungerBar_label", "WeaponBar", "WeaponBarLabel", "BaitBar", "BaitBarLabel",
      "ItemBarSlot1", "ItemBarIcon1", "ItemBarLabel1", "ItemBarAmount1", "ItemAction2", "BtnItemActionLabel",
    }) do
      assert.is_false(env.nodes[name].Visible, "关屏后节点不得残留可见: " .. name)
    end

    env.writer:set_hud_visible(true)
    assert.is_true(env.nodes.ItemBarSlot1.Visible and env.nodes.ItemAction2.Visible)

    root_node:Destroy()
    assert.is_false(backpack_open:now())
    env:assert_cleaned(env.created, false, "根 UI 销毁后")
  end)
end)
