-- P2 + P4 道具栏、两栏背包、武器/鱼饵槽与消耗品堆叠交互黑盒契约测试。

local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local MainHudItemBarView = require("client.views.main_hud_item_bar")
local MainHudBackpackPanel = require("client.views.main_hud_backpack_panel")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")
local FishermanView = require("client.views.fisherman")

local ITEM_POTION = "item167" -- 可堆叠消耗品：加速药水
local ITEM_GRENADE = "item144" -- 爆炸物：手雷
local ITEM_RARE_FISH = "item7" -- 稀有鱼：极品罗非鱼
local ITEM_BOSS_BAIT = "item121" -- 首领饵：夜明珠
local WEAPON_KNIFE = "item135"

describe("P2 + P4 道具栏、背包与装备槽核心交互", function()
  Host.use_globals()

  local function mount_p2(opts)
    local sent = {}
    return Host.mount({
      initial_now = 100,
      touch_default = false,
      sent = sent,
      services = { send_item_bar = function(payload) sent[#sent + 1] = payload end },
      hud = opts.hud,
      modals = opts.modals,
    })
  end

  it("道具栏：长按 0.35s 弹详情浮窗（堆叠拆分/丢1/全丢/放回背包、稀有物二次确认）与爆炸物「i」按钮", function()
    local env = mount_p2({ hud = { MainHudItemBarView.spec() } })
    env:ingest("ItemBarState", {
      slotCount = 4,
      slots = { [1] = { itemId = ITEM_POTION, count = 5 }, [2] = { itemId = ITEM_RARE_FISH, count = 1 }, [3] = { itemId = ITEM_GRENADE, count = 3 } },
      backpackCount = 5, backpack = {},
    })

    -- 1. 堆叠物角标 ×5，长按 0.35s 弹详情浮窗并拆分
    assert.is_true(env.nodes.ItemBarAmount1.Visible)
    assert.equals("×5", env.nodes.ItemBarAmount1.Text)
    Host.press_hold(env.nodes.ItemBarSlot1, env.nodes.ItemBarSlot1.Position, 0.36, env.writer)
    assert.is_not_nil(env.nodes.ItemDetailPopover)
    assert.is_true(env.nodes.ItemDetailPopover.LocalZOrder > Tokens.Z.MODAL_PANEL, "ItemDetailPopover 层级必须高于统一菜单")
    for _, name in ipairs({ "BtnItemDetailToBackpack", "BtnItemDetailSplit", "BtnItemDetailDiscard", "BtnItemDetailDiscardAll" }) do
      assert.is_not_nil(env.nodes[name], name)
    end
    assert.is_true(Eui.click(env.nodes.BtnItemDetailSplit))
    assert.same({ action = "SplitStack", container = "item_bar", slot = 1, count = 2 }, env.sent[#env.sent])
    assert.is_true(env.nodes.ItemDetailPopover.Destroyed)

    -- 2. 稀有鱼长按详情 -> 丢弃需二次点击确认
    Host.press_hold(env.nodes.ItemBarSlot2, env.nodes.ItemBarSlot2.Position, 0.36, env.writer)
    local before_drop = #env.sent
    assert.is_true(Eui.click(env.nodes.BtnItemDetailDiscard))
    assert.equals(before_drop, #env.sent)
    assert.equals("再点确认", env:btn_text("BtnItemDetailDiscard"))
    assert.is_true(Eui.click(env.nodes.BtnItemDetailDiscard))
    assert.equals(before_drop + 1, #env.sent)
    assert.same({ action = "Drop", container = "item_bar", index = 2, slot = 2, count = 1 }, env.sent[#env.sent])

    -- 3. 爆炸物显示「i」按钮进入详情浮窗，不与长按瞄准冲突
    assert.is_true(env.nodes.ItemBarInfo3.Visible)
    assert.is_false(env.nodes.ItemBarInfo1.Visible)
    assert.is_true(Eui.click(env.nodes.ItemBarInfo3))
    assert.is_not_nil(env.nodes.ItemDetailPopover)
    assert.is_true(Eui.click(env.nodes.BtnItemDetailDiscardAll))
    assert.same({ action = "Drop", container = "item_bar", index = 3, slot = 3, all = true }, env.sent[#env.sent])
    env:dispose()
  end)

  it("道具栏：拖拽显示半透明跟手预览，普通物拖出直接 Drop，稀有物拖出必须走确认弹窗", function()
    local env = mount_p2({
      hud = { MainHudItemBarView.spec() },
      modals = { confirm = FishermanView.confirm_modal_spec() },
    })
    env:ingest("ItemBarState", {
      slotCount = 4,
      slots = { [1] = { itemId = ITEM_POTION, count = 3 }, [2] = { itemId = ITEM_RARE_FISH, count = 1 } },
    })

    local p1 = env.nodes.ItemBarSlot1.Position
    assert.is_false(env.nodes.ItemBarDragPreview.Visible)
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = p1.x, y = p1.y } })
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = p1.x, y = p1.y + 180 } })
    assert.is_true(env.nodes.ItemBarDragPreview.Visible)
    assert.equals(p1.y + 180, env.nodes.ItemBarDragPreview.Position.y)

    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = p1.x, y = p1.y + 220 } })
    assert.is_false(env.nodes.ItemBarDragPreview.Visible)
    assert.same({ action = "Drop", container = "item_bar", index = 1, slot = 1, count = 1 }, env.sent[#env.sent])

    local before_rare = #env.sent
    local p2 = env.nodes.ItemBarSlot2.Position
    Host.drag(env.nodes.ItemBarSlot2, p2, { x = p2.x, y = p2.y + 220 })
    assert.equals(before_rare, #env.sent)
    assert.equals("confirm", env.store.active_modal:now())
    assert.is_true(Eui.click(env.nodes.BtnYes))
    assert.equals(before_rare + 1, #env.sent)
    assert.same({ action = "Drop", container = "item_bar", index = 2, slot = 2, count = 1 }, env.sent[#env.sent])
    env:dispose()
  end)

  it("背包两栏与 MainHudBackpackPanel.mount_content 嵌入：整理、堆叠角标、拆1/拆一半、满包提示、满栏互换与稀有物二次确认", function()
    local env = mount_p2({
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
    assert.equals(1, env.nodes.BackpackGridScroll.Direction, "背包滚动列表必须配置 Direction=1")

    local full_bar = { [1] = { itemId = GameCfg.Items.Id.StarterRod, count = 1 }, [2] = { itemId = GameCfg.Items.Id.Tilapia, count = 1 } }
    local bag_items = { [1] = { itemId = ITEM_POTION, count = 4 }, [2] = { itemId = ITEM_RARE_FISH, count = 1 } }
    env:ingest("ItemBarState", { slotCount = 2, slots = full_bar, backpackCount = 6, backpack = bag_items })

    assert.is_true(Eui.click(env.nodes.BtnSortBackpack))
    assert.same({ action = "SortBackpack" }, env.sent[#env.sent])

    assert.is_true(env.nodes.BackpackAmount1.Visible)
    assert.equals("×4", env.nodes.BackpackAmount1.Text)
    assert.is_false(Layout.overlaps(Host.rect_of(env.nodes.BackpackLabel1), Host.rect_of(env.nodes.BackpackAmount1)),
      "背包格子文字与堆叠数量角标不得重叠")
    assert.is_false(env.nodes.BackpackAmount2.Visible)

    assert.is_true(Eui.click(env.nodes.BackpackSlot1))
    assert.is_true(env.nodes.BtnBackpackSplitOne.Visible and env.nodes.BtnBackpackSplit.Visible and env.nodes.BtnBackpackDropAll.Visible)
    assert.equals("互换到道具栏", env.nodes.LabelMoveToItemBar.Text)

    for _, step in ipairs({
      { btn = "BtnBackpackSplitOne", expect = { action = "SplitStack", container = "backpack", slot = 1, count = 1 } },
      { btn = "BtnBackpackSplit", expect = { action = "SplitStack", container = "backpack", slot = 1, count = 2 } },
    }) do
      assert.is_true(Eui.click(env.nodes[step.btn]))
      assert.same(step.expect, env.sent[#env.sent])
    end

    -- 满包点拆分提示且不发包
    env:ingest("ItemBarState", { slotCount = 2, slots = full_bar, backpackCount = 2, backpack = bag_items })
    local before_full = #env.sent
    assert.is_true(Eui.click(env.nodes.BtnBackpackSplit))
    assert.equals(before_full, #env.sent)
    assert.equals("背包已满，无法拆分", env.notices[#env.notices])

    assert.is_true(Eui.click(env.nodes.BtnMoveToItemBar))
    assert.same({ action = "MoveToItemBar", value = 1, swap_if_full = true }, env.sent[#env.sent])
    assert.is_true(Eui.click(env.nodes.BtnBackpackDropAll))
    assert.same({ action = "Drop", container = "backpack", index = 1, slot = 1, all = true }, env.sent[#env.sent])

    assert.is_true(Eui.click(env.nodes.BackpackSlot2))
    assert.is_false(env.nodes.BtnBackpackSplit.Visible)
    local before_rare = #env.sent
    assert.is_true(Eui.click(env.nodes.BtnBackpackDrop))
    assert.equals(before_rare, #env.sent)
    assert.equals("再点确认", env.nodes.LabelBackpackDrop.Text)
    assert.is_true(Eui.click(env.nodes.BtnBackpackDrop))
    assert.equals(before_rare + 1, #env.sent)
    assert.same({ action = "Drop", container = "backpack", index = 2, slot = 2, count = 1 }, env.sent[#env.sent])
    env:dispose()
  end)

  it("武器/鱼饵槽：「空手」卸下武器、首领饵不翻倍、长按 0.35s 弹出详情浮窗", function()
    local env = mount_p2({ hud = { MainHudEquipPopups.spec() } })
    env:ingest("ItemBarState", {
      slotCount = 4, slots = { [1] = { itemId = ITEM_BOSS_BAIT, count = 2 } },
      weapons = { [WEAPON_KNIFE] = 1 }, selectedWeapon = WEAPON_KNIFE,
      bait = { [GameCfg.Items.Id.Worm] = 5, [ITEM_BOSS_BAIT] = 2 }, selectedBait = GameCfg.Items.Id.Worm,
    })

    assert.is_true(Eui.click(env.nodes.WeaponBar))
    assert.is_not_nil(env.nodes.WeaponPopupCell_Unarmed)
    assert.is_true(Eui.click(env.nodes.WeaponPopupCell_Unarmed))
    assert.same({ action = "UnequipWeapon" }, env.sent[#env.sent])

    assert.is_true(Eui.click(env.nodes.BaitBar))
    local boss_cell, boss_lbl = env.nodes["BaitPopupCell_" .. ITEM_BOSS_BAIT], env.nodes["BaitPopupLabel_" .. ITEM_BOSS_BAIT]
    assert.is_true(boss_cell.TouchEnabled)
    assert.is_truthy(boss_lbl.Text:find("×2", 1, true), "首领饵数量应为 ×2，实际: " .. tostring(boss_lbl.Text))
    assert.is_nil(boss_lbl.Text:find("×4", 1, true), "首领饵数量不得翻倍为 ×4")
    assert.is_true(Eui.click(boss_cell))
    assert.same({ action = "SelectBait", value = ITEM_BOSS_BAIT }, env.sent[#env.sent])

    for _, step in ipairs({
      { bar = "WeaponBar", item = WEAPON_KNIFE, dismiss = true },
      { bar = "BaitBar", item = GameCfg.Items.Id.Worm, dismiss = false },
    }) do
      Host.press_hold(env.nodes[step.bar], env.nodes[step.bar].Position, 0.36, env.writer)
      assert.is_not_nil(env.nodes.ItemDetailPopover)
      assert.equals(GameCfg.Items.Definitions[step.item].Name, env.nodes.ItemDetailTitle.Text)
      if step.dismiss then
        assert.is_true(Eui.click(env.nodes.ItemDetailDismiss))
        assert.is_true(env.nodes.ItemDetailPopover.Destroyed)
      end
    end
    env:dispose()
  end)
end)
