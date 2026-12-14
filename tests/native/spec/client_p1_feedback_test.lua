local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local MessageView = require("client.views.message")
local FerryView = require("client.views.ferry")
local LootFeedView = require("client.views.loot_feed")
local EconomyModal = require("client.views.economy_modal")
local Controls = require("client.ui.controls")
local Layout = require("client.ui.layout")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")

describe("P1 反馈系统：消息队列、渡船挪位、获得提示流与模态规则", function()
  Host.use_globals({ color_mode = "rgba" })

  it("MessageToast 队列连续播放、3 秒自动消失，并与 FerryCountdown 零重叠", function()
    local env = Host.mount({ initial_now = 10, hud = { MessageView.spec(), FerryView.spec() } })
    env.writer:show_notice("第一条消息")
    env.writer:show_notice("第二条消息")
    env:ingest("FerryState", { phase = "countdown", route_id = "fishPond>shrimpPond", seconds = 5 })

    local toast, msg_lbl, ferry_bg = env:child("MessageToast"), env:child("LabelMessage"), env:child("FerryCountdownBg")
    assert.is_true(toast.Visible)
    assert.same("第一条消息", msg_lbl.Text)
    assert.is_not_nil(ferry_bg)
    assert.is_false(Layout.overlaps(Host.rect_of(toast), Host.rect_of(ferry_bg)))

    env:advance(2.5)
    assert.is_true(toast.Visible)
    assert.same("第一条消息", msg_lbl.Text)

    env:advance(0.5)
    assert.is_true(toast.Visible)
    assert.same("第二条消息", msg_lbl.Text)

    env:advance(3.0)
    assert.is_false(toast.Visible)
    assert.same("", msg_lbl.Text)
    env:dispose()
  end)

  it("LootFeedView 对齐真实服务端协议：合并、真实图标、盲盒 draws、钓鱼 landed、批量拾取与丢弃撤销全路径", function()
    local undone_calls = {}
    local env = Host.mount({
      initial_now = 100,
      services = { undo_discard = function(entry) undone_calls[#undone_calls + 1] = entry end },
      hud = { LootFeedView.spec() },
    })

    assert.equals(Tokens.Z.HUD_CONTENT, env:child("LootFeedContainer").LocalZOrder)
    env.writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(env:child("LootFeedContainer").LocalZOrder > Tokens.Z.MODAL_PANEL)
    env.writer:close_modal("menu")
    assert.equals(Tokens.Z.HUD_CONTENT, env:child("LootFeedContainer").LocalZOrder)

    -- 1. 真实 LootResult 单次拾取 + 2 秒内同种物品自动合并 + 真实图标
    env:ingest("LootResult", { ok = true, action = "Pickup", id = "10", itemId = "bass", count = 1 })
    env:advance(1.0)
    env:ingest("LootResult", { ok = true, action = "PickupAll", items = { { itemId = "bass", count = 2 } } })
    local row1 = env:child("LootFeedRow_1")
    assert.is_true(row1.Visible)
    assert.is_false(row1.TouchEnabled == true or row1.SwallowTouchEnabled == true)
    assert.same("鲈鱼 ×3", env:child("LootFeedLabel_1").Text)
    assert.equals(GameCfg.Items.Definitions.bass.Icon, env:child("LootFeedIcon_1").Image)
    assert.is_false(env:child("BtnLootFeedUndo_1").Visible)

    -- 2. ShopResult / BlindboxResult / CastState(landed) 去重
    env:ingest("ShopResult", { ok = true, itemId = "worm", name = "蚯蚓", count = 5 })
    env:ingest("BlindboxResult", { ok = true, action = "State", pity = 2 })
    env:ingest("BlindboxResult", {
      ok = true, action = "Draw", count = 2,
      draws = { { itemKey = "carp", itemName = "鲤鱼", landed = false }, { itemKey = "tilapia", itemName = "罗非鱼", landed = true } },
    })
    env:ingest("CastState", { phase = "landed", castId = 7, fishId = "catfish", mult = 1.1 })
    env:ingest("CastState", { phase = "landed", castId = 7, fishId = "catfish", mult = 1.1 })
    for i = 1, 3 do assert.is_true(env:child("LootFeedRow_" .. i).Visible) end
    assert.same("鲶鱼 ×1", env:child("LootFeedLabel_3").Text)

    env:advance(2.6)
    assert.is_false(env:child("LootFeedRow_1").Visible)

    -- 3. 丢弃撤销行 + 从地面消失后变灰「已被拾取」
    env:ingest("LootState", { list = { { id = "drop_1", itemId = "bass" }, { id = "drop_2", itemId = "carp" } } })
    env:ingest("LootResult", { ok = true, action = "Drop", drop_id = "drop_1", item_id = "bass", item_name = "鲈鱼", count = 1, undo_sec = 5 })
    env:ingest("LootResult", { ok = true, action = "Drop", drop_id = "drop_2", item_id = "carp", item_name = "鲤鱼", count = 1, undo_sec = 5 })
    local undo1, undo2 = env:child("BtnLootFeedUndo_1"), env:child("BtnLootFeedUndo_2")
    assert.is_true(undo1.Visible and undo1.TouchEnabled)
    assert.matches("已丢弃 鲈鱼", env:child("LootFeedLabel_1").Text, 1, true)
    assert.same("撤销", env:btn_text(undo1))

    env:ingest("LootState", { list = { { id = "drop_1", itemId = "bass" } } })
    assert.is_false(undo2.TouchEnabled)
    assert.same("已被拾取", env:btn_text(undo2))

    -- 4. 撤销失败回执复位按钮
    assert.is_true(Eui.click(undo1))
    assert.same(1, #undone_calls)
    assert.is_false(undo1.TouchEnabled)
    assert.same("撤销中", env:btn_text(undo1))
    env:ingest("ItemBarResult", { ok = false, action = "UndoDiscard", drop_id = "drop_1", reason = "cooldown" })
    assert.is_true(undo1.TouchEnabled)
    assert.same("撤销", env:btn_text(undo1))
    assert.equals("操作太快，请稍后再试", env.notices[#env.notices])

    -- 5. 撤销成功回执 + 快照增加物品绝不误弹「获得」提示
    env:ingest("ItemBarState", { slotCount = 4, slots = {}, backpackCount = 5, backpack = {} })
    assert.is_true(Eui.click(undo1))
    assert.same(2, #undone_calls)
    env:ingest("ItemBarResult", { ok = true, action = "UndoDiscard", drop_id = "drop_1", item_id = "bass", count = 1 })
    env:ingest("ItemBarState", { slotCount = 4, slots = { [1] = { itemId = "bass", count = 1 } }, backpackCount = 5, backpack = {} })
    assert.matches("已丢弃 鲤鱼", env:child("LootFeedLabel_1").Text, 1, true)
    assert.is_false(env:child("LootFeedRow_2").Visible)

    env:advance(5.1)
    assert.is_false(env:child("LootFeedRow_1").Visible)
    env:dispose()
  end)

  it("LootFeedView 矮屏 1920x886 容下 3 行、累加去重不重复计数且快照增量读 bait 不翻倍首领饵", function()
    local env = Host.mount({ initial_now = 200, height = 886, hud = { LootFeedView.spec() } })
    env:ingest("ItemBarState", { slotCount = 4, slots = {}, backpackCount = 5, backpack = {}, bait = { worm = 1 } })
    env:ingest("LootResult", { ok = true, action = "Pickup", id = "p1", itemId = "item167", count = 1 })
    env:ingest("LootResult", { ok = true, action = "Pickup", id = "p2", itemId = "item167", count = 1 })
    env:ingest("ItemBarState", { slotCount = 4, slots = { [1] = { itemId = "item167", count = 2 } }, backpackCount = 5, backpack = {}, bait = { worm = 4 } })
    env:ingest("ItemBarState", {
      slotCount = 4, slots = { [1] = { itemId = "item167", count = 2 }, [2] = { itemId = "item121", count = 1 } },
      backpackCount = 5, backpack = {}, bait = { worm = 4, item121 = 1 },
    })

    assert.is_not_nil(env:child("LootFeedRow_3"), "1920x886 矮屏必须容下至少 3 行提示流")
    for i = 1, 3 do assert.is_true(env:child("LootFeedRow_" .. i).Visible) end
    assert.same(GameCfg.Items.Definitions.item167.Name .. " ×2", env:child("LootFeedLabel_1").Text)
    assert.same("蚯蚓 ×3", env:child("LootFeedLabel_2").Text)
    assert.same(GameCfg.Items.Definitions.item121.Name .. " ×1", env:child("LootFeedLabel_3").Text)
    env:dispose()
  end)

  it("模态默认允许点击背景遮罩关闭、显式 false 禁止、右上关闭热区 >= 64x64 且不遮标题", function()
    local env
    env = Host.mount({
      modals = {
        normal = function(scope, ctx)
          EconomyModal.shell(scope, ctx, { name = "PanelNormal", title = "商店", modal_id = "normal" })
        end,
        locked = function(scope, ctx)
          local shell = Controls.modal_shell(scope, ctx, {
            name = "PanelLocked", title = "关键确认", backdrop_dismiss = false, show_divider = false,
            on_close = function() env.writer:close_modal("locked") end,
          })
          assert.is_nil(shell.divider)
        end,
      },
    })

    env.writer:open_modal("normal")
    local close_btn, title_lbl, backdrop = env:child("btn_close"), env:child("LabelNormalTitle"), env:child("PanelNormal_backdrop")
    assert.is_not_nil(close_btn)
    assert.is_not_nil(env:child("PanelNormal_divider"))
    assert.is_true(close_btn.Size.x >= 64 and close_btn.Size.y >= 64)
    assert.same(0, close_btn.Size.x % 4)
    assert.same(0, close_btn.Size.y % 4)
    assert.is_false(Layout.overlaps(Host.rect_of(close_btn), Host.rect_of(title_lbl)))
    assert.is_true(Eui.click(backdrop))
    assert.is_nil(env.store.active_modal:now())

    env.writer:open_modal("locked")
    assert.is_nil(env:child("PanelLocked_divider"))
    Eui.click(env:child("PanelLocked_backdrop"))
    assert.same("locked", env.store.active_modal:now())
    assert.is_true(env:click("btn_close"))
    assert.is_nil(env.store.active_modal:now())
    env:dispose()
  end)
end)
