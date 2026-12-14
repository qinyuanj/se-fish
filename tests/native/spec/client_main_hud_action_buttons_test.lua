-- #297-B3b1 客户端主 HUD 右侧 ItemDiscard 与 ItemAction2 动作键 Spoke 视图黑盒契约测试。
-- 失败方式先列：
--   1. ItemDiscard / ItemAction2 未按 MainHudLayout 排版、EUIButton 误写 Color 属性或文案标签未处于更高 LocalZOrder；
--   2. 不同选中物与收线/持有/特殊态下动作键文案、颜色、可用态或显隐切换与 ScreenMain 不一致；
--   3. 点击丢弃/吃/抛竿/收竿/放下/吐息或长按飞行未发送对应上行 RE（含 ItemBarAction operate）；
--   4. 背包展开（backpack_open=true）未隐藏并禁用右侧两个动作键，或收起后未按当前快照恢复；
--   5. 重连重置或根 UI 销毁后遗留按钮/标签节点，或 OnClicked / OnTouchBegan / OnTouchEnded 连接未归零。

local spoke = require("common.packages.spoke.api")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Layout = require("client.ui.layout")
local Tokens = require("client.ui.tokens")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons")

local State = spoke.State
local ITEM_ROD = GameCfg.Items.Id.StarterRod
local ITEM_FISH = GameCfg.Items.Id.Tilapia

describe("Spoke 主 HUD 右侧动作键视图（#297-B3b1）", function()
  Host.use_globals({ extra_globals = { "REUtil" } })

  local function mount_hud(opts)
    opts = opts or {}
    local res_fn = opts.get_resolution or function() return { x = 1920, y = opts.height or 1080 } end
    return Host.mount({
      initial_now = 100,
      height = opts.height,
      get_resolution = res_fn,
      touch_default = false,
      services = opts.services,
      on_create_node = opts.on_create_node,
      hud = {
        MainHudActionButtonsView.spec({
          get_resolution = res_fn,
          layout = opts.layout,
          backpack_open = opts.backpack_open,
          reel_active = opts.reel_active,
          on_reel_click = opts.on_reel_click,
          send_operate = opts.send_operate,
          send_cast = opts.send_cast,
          send_special = opts.send_special,
        }),
      },
    })
  end

  it("按 MainHudLayout 排版、下线 ItemDiscard、EUIButton 不写 Color，并随选中物直达主动作", function()
    local env = mount_hud({})
    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = GameCfg.Items.ItemBarSlots })

    assert.is_nil(env.nodes.ItemDiscard)
    assert.is_nil(env.nodes.BtnDiscardLabel)
    local btn_action, lbl_action = env.nodes.ItemAction2, env.nodes.BtnItemActionLabel
    Host.assert_at(btn_action, layout.rects.item_action, "ItemAction2")
    Host.assert_at(lbl_action, Layout.inset(layout.rects.item_action, Tokens.SPACE.LG, 8, 2), "BtnItemActionLabel")

    assert.is_nil(btn_action.Color)
    assert.equals(Tokens.Z.HUD_CONTENT, btn_action.LocalZOrder)
    assert.equals(Tokens.Z.HUD_ACCENT, lbl_action.LocalZOrder)
    assert.equals(Tokens.FONT_SIZE.BUTTON, lbl_action.FontSize)
    assert.is_true(lbl_action.LocalZOrder > btn_action.LocalZOrder)
    assert.is_false(btn_action.Visible or lbl_action.Visible)

    local fish_name = GameCfg.Items.Definitions[ITEM_FISH].Name
    local states = {
      { ch = "ItemBarState", data = { slotCount = 4, selectedSlot = 1, slots = { [1] = { itemId = ITEM_ROD, count = 1 } } }, text = "抛竿", touch = true, color = Tokens.COLOR.HUD_SLOT },
      { ch = "ItemBarState", data = { slotCount = 4, selectedSlot = 2, slots = { [2] = { itemId = ITEM_FISH, count = 1 } } }, text = "吃" .. fish_name, touch = true },
      { ch = "ItemBarState", data = { slotCount = 4, selectedSlot = 2, held = { kind = "slot", slot = 2 }, slots = { [2] = { itemId = ITEM_FISH, count = 1 } } }, text = "吃" .. fish_name, touch = true },
      { ch = "CastState", data = { phase = "cast" }, text = "收竿", touch = true },
      { ch = "CastState", data = { phase = "hooked", reelSession = 7 }, text = "点击收线", touch = true },
      { ch = "CastState", data = { phase = "landed" }, text = "已上岸", touch = false, color = Tokens.COLOR.DISABLED },
      { ch = "CastState", data = { phase = "idle", holding = { fishId = ITEM_FISH } }, text = "放下", touch = true },
      { ch = "CastState", data = { phase = "idle" } },
      { ch = "SpecialItemState", data = { effect = "wings" }, text = "长按飞行", touch = true },
      { ch = "SpecialItemState", data = { effect = "godzilla", breathRemaining = 2.4 }, text = "吐息冷却 3秒", touch = false },
    }
    for _, step in ipairs(states) do
      env:ingest(step.ch, step.data)
      if step.text then
        assert.is_true(btn_action.Visible)
        assert.equals(step.text, lbl_action.Text)
        assert.equals(step.touch, btn_action.TouchEnabled)
        if step.color then assert.same(step.color, btn_action.ButtonNormalColor) end
      end
    end

    -- 1Hz on_second 逐秒更新吐息冷却文案，满 3 秒后恢复可用
    for _, tick in ipairs({
      { now = 101, text = "吐息冷却 2秒", touch = false },
      { now = 102, text = "吐息冷却 1秒", touch = false },
      { now = 103, text = "原子吐息", touch = true },
    }) do
      env:step(1, tick.now)
      assert.equals(tick.text, lbl_action.Text)
      assert.equals(tick.touch, btn_action.TouchEnabled)
    end
    env:dispose()
  end)

  it("上钩高亮闪烁仅在活跃窗口内原地更新按钮颜色，绝不触发 ActionButtonsProjection Effect 重跑", function()
    local custom_layout = State.new("Test.action_layout", MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 4 }))
    local visible_writes = 0
    local env = mount_hud({
      layout = custom_layout,
      on_create_node = function(node)
        if node.Name == "ItemAction2" then
          local mt = getmetatable(node)
          local orig_newindex = mt.__newindex
          mt.__newindex = function(tbl, key, val)
            if key == "Visible" then visible_writes = visible_writes + 1 end
            return orig_newindex(tbl, key, val)
          end
        end
      end,
    })

    env:ingest("CastState", { phase = "hooked", reelSession = 99 })
    local btn_action = env.nodes.ItemAction2
    local writes_before = visible_writes
    local color_t0 = btn_action.ButtonNormalColor

    local quarter = GameCfg.HookAlert.BreathPeriodSec / 4
    env:step(quarter, 100 + quarter)
    local color_t1 = btn_action.ButtonNormalColor
    assert.equals(writes_before, visible_writes, "on_frame 闪烁不得重建/重跑 ActionButtonsProjection Effect")
    assert.is_not.same(color_t0, color_t1)
    assert.same(color_t1, btn_action.ButtonPressColor)

    env:step(quarter, 100 + quarter * 2)
    assert.equals(writes_before, visible_writes)

    env:step(GameCfg.HookAlert.DurationSec + 0.5, 100 + GameCfg.HookAlert.DurationSec + 1)
    assert.equals(writes_before, visible_writes)
    assert.same(Tokens.COLOR.TINT_WHITE, btn_action.ButtonNormalColor)
    assert.same(Tokens.COLOR.GOLD_PRESS, btn_action.ButtonPressColor)
    env:dispose()
  end)

  it("点击 ItemDiscard / ItemAction2 经默认 RE 通道发送 Operate 丢弃/吃、CastAction 与 SpecialItemAction", function()
    local services, sent = Host.mock_remote_services()
    local reel_clicks = {}
    local env = mount_hud({
      services = services,
      on_reel_click = function(session_id) reel_clicks[#reel_clicks + 1] = session_id end,
    })

    -- 1. 吃鱼（未手持直达 EatSlot，已手持走 Operate eat）
    env:ingest("ItemBarState", { slotCount = 4, selectedSlot = 2, slots = { [2] = { itemId = ITEM_FISH, count = 1 } } })
    assert.is_true(Eui.click(env.nodes.ItemAction2))
    assert.same({ name = "ItemBarAction", payload = { action = "EatSlot", value = 2 } }, sent[1])

    env:ingest("ItemBarState", { slotCount = 4, selectedSlot = 2, held = { kind = "slot", slot = 2 }, slots = { [2] = { itemId = ITEM_FISH, count = 1 } } })
    assert.is_true(Eui.click(env.nodes.ItemAction2))
    assert.equals("ItemBarAction", sent[2].name)
    assert.same({ action = "Operate", op = "eat", slot = 2, seq = 1 }, {
      action = sent[2].payload.action, op = sent[2].payload.op, slot = sent[2].payload.slot, seq = sent[2].payload.seq,
    })

    -- 2..4. 抛竿 / 收竿 / 上钩点击收线 / 持有物放下
    env:ingest("ItemBarState", { slotCount = 4, selectedSlot = 1, slots = { [1] = { itemId = ITEM_ROD, count = 1 } } })
    assert.is_true(Eui.click(env.nodes.ItemAction2))
    assert.same({ name = "CastAction", payload = { action = "Cast", slot = 1, itemId = ITEM_ROD } }, sent[3])

    env:ingest("CastState", { phase = "cast" })
    assert.is_true(Eui.click(env.nodes.ItemAction2))
    assert.same({ action = "Reel" }, sent[4].payload)

    env:ingest("CastState", { phase = "hooked", reelSession = 42 })
    assert.is_true(Eui.click(env.nodes.ItemAction2))
    assert.same({ 42 }, reel_clicks)

    env:ingest("CastState", { phase = "idle", holding = { fishId = ITEM_FISH } })
    assert.is_true(Eui.click(env.nodes.ItemAction2))
    assert.same({ action = "Drop" }, sent[5].payload)

    -- 5..6. 风神之翼长按/松开飞行 & 哥斯拉原子吐息
    env:ingest("CastState", { phase = "idle" })
    env:ingest("SpecialItemState", { effect = "wings" })
    env.nodes.ItemAction2.OnTouchBegan:Fire()
    env.nodes.ItemAction2.OnTouchEnded:Fire()
    assert.same({ name = "SpecialItemAction", payload = { action = "fly", holding = true } }, sent[6])
    assert.same({ name = "SpecialItemAction", payload = { action = "fly", holding = false } }, sent[7])

    env:ingest("SpecialItemState", { effect = "godzilla", breathRemaining = 0 })
    assert.is_true(Eui.click(env.nodes.ItemAction2))
    assert.same({ name = "SpecialItemAction", payload = { action = "breath" } }, sent[8])
    env:dispose()
  end)

  it("背包展开（backpack_open=true）遮挡隐藏并禁用动作键，收起后按当前快照恢复", function()
    local backpack_open = State.new("Test.actions_backpack_open", false)
    local sent_ops = {}
    local env = mount_hud({
      backpack_open = backpack_open,
      send_operate = function(payload) sent_ops[#sent_ops + 1] = payload end,
    })
    env:ingest("ItemBarState", { slotCount = 4, selectedSlot = 1, slots = { [1] = { itemId = ITEM_FISH, count = 1 } } })
    assert.is_true(env.nodes.ItemAction2.Visible and env.nodes.BtnItemActionLabel.Visible)

    backpack_open:set(true)
    assert.is_false(env.nodes.ItemAction2.Visible or env.nodes.ItemAction2.TouchEnabled or env.nodes.BtnItemActionLabel.Visible)
    assert.is_false(Eui.click(env.nodes.ItemAction2))
    assert.equals(0, #sent_ops)

    backpack_open:set(false)
    assert.is_true(env.nodes.ItemAction2.Visible and env.nodes.ItemAction2.TouchEnabled)
    assert.is_true(Eui.click(env.nodes.ItemAction2))
    assert.equals(1, #sent_ops)
    env:dispose()
  end)

  it("重连重置与根 UI 销毁后全部节点销毁且所有事件连接归零", function()
    local sent_special = {}
    local env = mount_hud({ send_special = function(payload) sent_special[#sent_special + 1] = payload end })
    env:ingest("ItemBarState", { slotCount = 4, selectedSlot = 1, slots = { [1] = { itemId = ITEM_ROD, count = 1 } } })
    env:ingest("SpecialItemState", { effect = "wings" })
    env.nodes.ItemAction2.OnTouchBegan:Fire()

    local first_batch = env:snapshot_created()
    assert.equals(2, #first_batch)

    -- 1. 重连重置：旧节点销毁、连接归零，且飞行按住态自动发送 holding=false 兜底
    env.writer:reset_session("reconnect")
    assert.same({ action = "fly", holding = false }, sent_special[#sent_special])
    env:assert_cleaned(first_batch, true, "重连后")
    assert.is_nil(env.nodes.ItemAction2.Destroyed)
    assert.equals(1, env.nodes.ItemAction2.OnClicked:Count())

    -- 2. 宿主根 UI 销毁：全部节点销毁，全部信号连接归零
    env.root_node:Destroy()
    env:assert_cleaned(env.created, true, "根 UI 销毁后")
  end)
end)
