-- P2 + P4 快捷栏、两栏背包、武器/鱼饵槽与消耗品堆叠交互黑盒契约测试。

local Eui = require("tests.support.eui_double")
local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MainHudItemBarView = require("client.views.main_hud_item_bar_view")
local MainHudBackpackPanel = require("client.views.main_hud_backpack_panel")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")
local FishermanView = require("client.views.fisherman_view")

local ITEM_POTION = "item167" -- 可堆叠消耗品：加速药水
local ITEM_GRENADE = "item144" -- 爆炸物：手雷
local ITEM_RARE_FISH = "item7" -- 稀有鱼：极品罗非鱼
local ITEM_BOSS_BAIT = "item121" -- 首领饵：夜明珠
local WEAPON_KNIFE = "item135"

describe("P2 + P4 快捷栏、背包与装备槽核心交互", function()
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

  local function make_env()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local nodes, sent = {}, {}
    local function create_node(kind, props)
      local node = Eui.node({
        Name = props.Name, Kind = kind, Parent = props.Parent,
        Visible = props.Visible, Text = props.Text, TouchEnabled = props.TouchEnabled,
      })
      node.OnTouchBegan = Eui.Signal()
      node.OnTouchMoved = Eui.Signal()
      node.OnTouchEnded = Eui.Signal()
      node.OnTouchCanceled = Eui.Signal()
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" then node[k] = v end
      end
      nodes[node.Name] = node
      return node
    end
    local notices = {}
    local services = {
      send_item_bar = function(payload) sent[#sent + 1] = payload end,
      open_modal = function(id, payload) writer:open_modal(id, payload) end,
      close_modal = function(id) writer:close_modal(id) end,
      notify = function(msg) notices[#notices + 1] = msg end,
      get_device_resolution = function() return { x = 1920, y = 1080 } end,
    }
    return store, writer, root_node, nodes, sent, create_node, services, notices
  end

  it("快捷栏：长按 0.35s 弹详情浮窗（堆叠拆分/丢1/全丢/放回背包、稀有物二次确认）与爆炸物「i」按钮", function()
    local store, writer, root_node, nodes, sent, create_node, services = make_env()
    local view = RootView.mount(root_node, store, {
      create_node = create_node, services = services,
      hud = { MainHudItemBarView.spec() },
    })
    assert.is_nil(view.root.fault)

    writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = {
        [1] = { itemId = ITEM_POTION, count = 5 },
        [2] = { itemId = ITEM_RARE_FISH, count = 1 },
        [3] = { itemId = ITEM_GRENADE, count = 3 },
      },
      backpackCount = 5,
      backpack = {},
    })

    -- 1. 堆叠物角标 ×5，长按 0.35s 弹详情浮窗
    assert.is_true(nodes.ItemBarAmount1.Visible)
    assert.equals("×5", nodes.ItemBarAmount1.Text)
    local p1 = nodes.ItemBarSlot1.Position
    nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = p1.x, y = p1.y } })
    writer:advance_clock(0.36)
    assert.is_not_nil(nodes.ItemDetailPopover)
    assert.is_true(nodes.ItemDetailPopover.LocalZOrder > Tokens.Z.MODAL_PANEL, "ItemDetailPopover 层级必须高于统一菜单")
    assert.is_not_nil(nodes.BtnItemDetailToBackpack)
    assert.is_not_nil(nodes.BtnItemDetailSplit)
    assert.is_not_nil(nodes.BtnItemDetailDiscard)
    assert.is_not_nil(nodes.BtnItemDetailDiscardAll)

    -- 点「拆分」发 SplitStack（拆一半 2 个）
    assert.is_true(Eui.click(nodes.BtnItemDetailSplit))
    assert.same({ action = "SplitStack", container = "hotbar", slot = 1, count = 2 }, sent[#sent])
    assert.is_true(nodes.ItemDetailPopover.Destroyed)

    -- 2. 稀有鱼长按详情 -> 丢弃需二次点击确认（不另弹模态）
    local p2 = nodes.ItemBarSlot2.Position
    nodes.ItemBarSlot2.OnTouchBegan:Fire({ BeganPosition = { x = p2.x, y = p2.y } })
    writer:advance_clock(0.36)
    local before_drop = #sent
    assert.is_true(Eui.click(nodes.BtnItemDetailDiscard))
    assert.equals(before_drop, #sent)
    assert.equals("再点确认", nodes.BtnItemDetailDiscard:FindFirstChild("LabelButtonText", false).Text)
    assert.is_true(Eui.click(nodes.BtnItemDetailDiscard))
    assert.equals(before_drop + 1, #sent)
    assert.same({ action = "Drop", container = "hotbar", index = 2, slot = 2, count = 1 }, sent[#sent])

    -- 3. 爆炸物显示「i」按钮进入详情浮窗，不与长按瞄准冲突
    assert.is_true(nodes.ItemBarInfo3.Visible)
    assert.is_false(nodes.ItemBarInfo1.Visible)
    assert.is_true(Eui.click(nodes.ItemBarInfo3))
    assert.is_not_nil(nodes.ItemDetailPopover)
    assert.is_true(Eui.click(nodes.BtnItemDetailDiscardAll))
    assert.same({ action = "Drop", container = "hotbar", index = 3, slot = 3, all = true }, sent[#sent])

    view:dispose()
  end)

  it("快捷栏：拖拽显示半透明跟手预览，普通物拖出直接 Drop，稀有物拖出必须走确认弹窗", function()
    local store, writer, root_node, nodes, sent, create_node, services = make_env()
    local view = RootView.mount(root_node, store, {
      create_node = create_node, services = services,
      hud = { MainHudItemBarView.spec() },
      modals = { confirm = FishermanView.confirm_modal_spec() },
    })
    writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = {
        [1] = { itemId = ITEM_POTION, count = 3 },
        [2] = { itemId = ITEM_RARE_FISH, count = 1 },
      },
    })

    local p1 = nodes.ItemBarSlot1.Position
    assert.is_false(nodes.ItemBarDragPreview.Visible)
    nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = p1.x, y = p1.y } })
    nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = p1.x, y = p1.y + 180 } })
    assert.is_true(nodes.ItemBarDragPreview.Visible)
    assert.equals(p1.y + 180, nodes.ItemBarDragPreview.Position.y)

    -- 拖出快捷栏边界松手 -> 隐藏预览并发送 Drop
    nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = p1.x, y = p1.y + 220 } })
    assert.is_false(nodes.ItemBarDragPreview.Visible)
    assert.same({ action = "Drop", container = "hotbar", index = 1, slot = 1, count = 1 }, sent[#sent])

    -- 稀有鱼拖出快捷栏边界松手 -> 弹出确认弹窗而非直接 Drop，点确认后才发 Drop
    local before_rare = #sent
    local p2 = nodes.ItemBarSlot2.Position
    nodes.ItemBarSlot2.OnTouchBegan:Fire({ BeganPosition = { x = p2.x, y = p2.y } })
    nodes.ItemBarSlot2.OnTouchEnded:Fire({ EndedPosition = { x = p2.x, y = p2.y + 220 } })
    assert.equals(before_rare, #sent)
    assert.equals("confirm", store.active_modal:now())
    assert.is_true(Eui.click(nodes.BtnYes))
    assert.equals(before_rare + 1, #sent)
    assert.same({ action = "Drop", container = "hotbar", index = 2, slot = 2, count = 1 }, sent[#sent])

    view:dispose()
  end)

  it("背包两栏与 MainHudBackpackPanel.mount_content 嵌入：整理、堆叠角标、拆1/拆一半、满包提示、满栏互换与稀有物二次确认", function()
    local store, writer, root_node, nodes, sent, create_node, services, notices = make_env()
    local view = RootView.mount(root_node, store, {
      create_node = create_node, services = services,
      hud = {
        {
          name = "EmbeddedBackpackHost",
          mount = function(scope, ctx)
            local host = ctx.create_node(scope, "EUILayout", {
              Name = "MenuContentHost", Position = Vector2.New(960, 560), Size = Vector2.New(840, 560),
            })
            MainHudBackpackPanel.mount_content(scope, ctx, host, Layout.rect(420, 280, 840, 560))
          end,
        },
      },
    })
    assert.is_nil(view.root.fault)
    assert.equals(1, nodes.BackpackGridScroll.Direction, "背包滚动列表必须配置 Direction=1")

    writer:ingest_event("ItemBarState", {
      slotCount = 2,
      slots = {
        [1] = { itemId = GameCfg.Items.Id.StarterRod, count = 1 },
        [2] = { itemId = GameCfg.Items.Id.Tilapia, count = 1 },
      },
      backpackCount = 6,
      backpack = {
        [1] = { itemId = ITEM_POTION, count = 4 },
        [2] = { itemId = ITEM_RARE_FISH, count = 1 },
      },
    })

    -- 一键整理
    assert.is_true(Eui.click(nodes.BtnSortBackpack))
    assert.same({ action = "SortBackpack" }, sent[#sent])

    -- 堆叠角标 ×4，且与格子名称零重叠
    assert.is_true(nodes.BackpackAmount1.Visible)
    assert.equals("×4", nodes.BackpackAmount1.Text)
    local lbl_r = Layout.rect(nodes.BackpackLabel1.Position.x, nodes.BackpackLabel1.Position.y, nodes.BackpackLabel1.Size.x, nodes.BackpackLabel1.Size.y)
    local amt_r = Layout.rect(nodes.BackpackAmount1.Position.x, nodes.BackpackAmount1.Position.y, nodes.BackpackAmount1.Size.x, nodes.BackpackAmount1.Size.y)
    assert.is_false(Layout.overlaps(lbl_r, amt_r), "背包格子文字与堆叠数量角标不得重叠")
    assert.is_false(nodes.BackpackAmount2.Visible)

    -- 选中堆叠药水：可拆 1 个 / 拆一半、可满栏互换、可丢 1 / 全部丢弃
    assert.is_true(Eui.click(nodes.BackpackSlot1))
    assert.is_true(nodes.BtnBackpackSplitOne.Visible)
    assert.is_true(nodes.BtnBackpackSplit.Visible)
    assert.is_true(nodes.BtnBackpackDropAll.Visible)
    assert.equals("互换到快捷栏", nodes.LabelMoveToItemBar.Text)

    assert.is_true(Eui.click(nodes.BtnBackpackSplitOne))
    assert.same({ action = "SplitStack", container = "backpack", slot = 1, count = 1 }, sent[#sent])

    assert.is_true(Eui.click(nodes.BtnBackpackSplit))
    assert.same({ action = "SplitStack", container = "backpack", slot = 1, count = 2 }, sent[#sent])

    -- 满包点拆分给出明确提示且不发包
    writer:ingest_event("ItemBarState", {
      slotCount = 2,
      slots = { [1] = { itemId = GameCfg.Items.Id.StarterRod, count = 1 }, [2] = { itemId = GameCfg.Items.Id.Tilapia, count = 1 } },
      backpackCount = 2,
      backpack = { [1] = { itemId = ITEM_POTION, count = 4 }, [2] = { itemId = ITEM_RARE_FISH, count = 1 } },
    })
    local before_full_split = #sent
    assert.is_true(Eui.click(nodes.BtnBackpackSplit))
    assert.equals(before_full_split, #sent)
    assert.equals("背包已满，无法拆分", notices[#notices])

    assert.is_true(Eui.click(nodes.BtnMoveToItemBar))
    assert.same({ action = "MoveToItemBar", value = 1, swap_if_full = true }, sent[#sent])

    assert.is_true(Eui.click(nodes.BtnBackpackDropAll))
    assert.same({ action = "Drop", container = "backpack", index = 1, slot = 1, all = true }, sent[#sent])

    -- 选中稀有鱼：丢弃需二次点击确认
    assert.is_true(Eui.click(nodes.BackpackSlot2))
    assert.is_false(nodes.BtnBackpackSplit.Visible)
    local before_rare = #sent
    assert.is_true(Eui.click(nodes.BtnBackpackDrop))
    assert.equals(before_rare, #sent)
    assert.equals("再点确认", nodes.LabelBackpackDrop.Text)
    assert.is_true(Eui.click(nodes.BtnBackpackDrop))
    assert.equals(before_rare + 1, #sent)
    assert.same({ action = "Drop", container = "backpack", index = 2, slot = 2, count = 1 }, sent[#sent])

    view:dispose()
  end)

  it("武器/鱼饵槽：「空手」卸下武器、首领饵不翻倍、长按 0.35s 弹出详情浮窗", function()
    local store, writer, root_node, nodes, sent, create_node, services = make_env()
    local view = RootView.mount(root_node, store, {
      create_node = create_node, services = services,
      hud = { MainHudEquipPopups.spec() },
    })
    assert.is_nil(view.root.fault)

    -- 真实服务端快照：首领饵已由 PlayerData:get_item_bar_snapshot() 并入 bait[ITEM_BOSS_BAIT] = 2
    writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = { [1] = { itemId = ITEM_BOSS_BAIT, count = 2 } },
      weapons = { [WEAPON_KNIFE] = 1 },
      selectedWeapon = WEAPON_KNIFE,
      bait = { [GameCfg.Items.Id.Worm] = 5, [ITEM_BOSS_BAIT] = 2 },
      selectedBait = GameCfg.Items.Id.Worm,
    })

    -- 1. 武器浮层含「空手」选项，点击发 UnequipWeapon
    assert.is_true(Eui.click(nodes.WeaponBar))
    local unarmed = nodes.WeaponPopupCell_Unarmed
    assert.is_not_nil(unarmed)
    assert.is_true(Eui.click(unarmed))
    assert.same({ action = "UnequipWeapon" }, sent[#sent])

    -- 2. 鱼饵浮层中的首领饵数量严格为 ×2（不得重复累加 slots 与 bait 导致 ×4）
    assert.is_true(Eui.click(nodes.BaitBar))
    local boss_cell = nodes["BaitPopupCell_" .. ITEM_BOSS_BAIT]
    local boss_lbl = nodes["BaitPopupLabel_" .. ITEM_BOSS_BAIT]
    assert.is_not_nil(boss_cell)
    assert.is_true(boss_cell.TouchEnabled)
    assert.is_truthy(boss_lbl.Text:find("×2", 1, true), "首领饵数量应为 ×2，实际: " .. tostring(boss_lbl.Text))
    assert.is_nil(boss_lbl.Text:find("×4", 1, true), "首领饵数量不得翻倍为 ×4")
    assert.is_true(Eui.click(boss_cell))
    assert.same({ action = "SelectBait", value = ITEM_BOSS_BAIT }, sent[#sent])

    -- 3. 长按武器槽 0.35s 弹出详情浮窗
    local wp = nodes.WeaponBar.Position
    nodes.WeaponBar.OnTouchBegan:Fire({ BeganPosition = { x = wp.x, y = wp.y } })
    writer:advance_clock(0.36)
    assert.is_not_nil(nodes.ItemDetailPopover)
    assert.equals(GameCfg.Items.Definitions[WEAPON_KNIFE].Name, nodes.ItemDetailTitle.Text)
    assert.is_true(Eui.click(nodes.ItemDetailDismiss))
    assert.is_true(nodes.ItemDetailPopover.Destroyed)

    -- 4. 长按鱼饵槽 0.35s 弹出详情浮窗
    local bp = nodes.BaitBar.Position
    nodes.BaitBar.OnTouchBegan:Fire({ BeganPosition = { x = bp.x, y = bp.y } })
    writer:advance_clock(0.36)
    assert.is_not_nil(nodes.ItemDetailPopover)
    assert.equals(GameCfg.Items.Definitions[GameCfg.Items.Id.Worm].Name, nodes.ItemDetailTitle.Text)

    view:dispose()
  end)
end)
