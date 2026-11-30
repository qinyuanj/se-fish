local GameCfg = require("common.game_cfg")
local Spoke = require("common.packages.spoke.api")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State

local SurvivalOverlayView = {}

local PANEL_W = 1088
local PANEL_H = 240
local BTN_W = 312
local BTN_H = 68
local BTN_GAP = 24
local BTN_Y = 72

local function services_of(ctx)
  return ctx.services or {}
end

local function now_of_fn(ctx)
  return ViewUtil.resolve_clock(ctx, "SurvivalOverlayView")
end

local function read_now(clock_now)
  return ViewUtil.read_now(clock_now, "SurvivalOverlayView")
end

local function send(ctx, seq, action, mode)
  local services = services_of(ctx)
  if type(services.send_survival) == "function" then
    services.send_survival({ action = action, mode = mode, seq = seq:now() })
  end
end

-- 平台挂起：状态里 platformPending 为 true 或非空字符串时，等平台回包而不显示复活按钮。
local function is_platform_pending(state)
  return state.platformPending == true or type(state.platformPending) == "string"
end

-- 剩余秒数：endsAt 缺失按 0 起算，向上取整后不低于 0。
local function remaining_seconds(state, now)
  return math.max(0, math.ceil((state.endsAt or 0) - now))
end

-- 标题正文：抢救中用救援文案，倒地 / 死亡各用自己的标题。
local function phase_title_text(phase)
  if phase == "rescuing" then
    return GameCfg.Rescue.RescuingTitle
  end
  if phase == "dead" then
    return GameCfg.Survival.DeadTitle
  end
  return GameCfg.Survival.DownedTitle
end

-- 标题配色：抢救中用深色（遮罩底色浅），倒地 / 死亡用危险色。
local function phase_title_color(phase)
  if phase == "rescuing" then
    return ViewUtil.color(Tokens.COLOR.TEXT_DARK)
  end
  return ViewUtil.color(Tokens.COLOR.DANGER)
end

-- 顶部标题：平台挂起显示等待文案；否则按相位显示倒计时，读不到时钟时保持原样。
local function refresh_title(state, title, clock_now, pending)
  if pending then
    title.Text = GameCfg.Survival.PlatformWaitText
    title.TextColor = ViewUtil.color(Tokens.COLOR.TEXT_DARK)
    return
  end
  local now = read_now(clock_now)
  if now == nil then
    return
  end
  local phase = state.phase
  title.Text = phase_title_text(phase) .. "（" .. tostring(remaining_seconds(state, now)) .. " 秒）"
  title.TextColor = phase_title_color(phase)
end

-- 按钮槽位：倒地三连排（肾上腺素 / 广告复活 / 付费复活），死亡两连排（广告复活 / 付费复活）。
local function button_slots(phase, slots)
  if phase == "downed" then
    return slots.downed_left, slots.downed_mid, slots.downed_right
  end
  -- 非倒地相位：肾上腺素保持倒地槽位不动（此时不可见），两个复活入口改落死亡两连排。
  return slots.downed_left, slots.dead_left, slots.dead_right
end

-- 按钮显隐与落位：平台挂起时全隐藏，倒地显示三个，死亡只显示两个复活按钮。
local function refresh_buttons(buttons, state, slots, pending)
  local phase = state.phase
  local downed = phase == "downed"
  local show_full = (downed or phase == "dead") and not pending
  buttons.adrenaline.Visible = downed and not pending
  buttons.ad.Visible = show_full
  buttons.paid.Visible = show_full
  local adrenaline_slot, ad_slot, paid_slot = button_slots(phase, slots)
  Layout.apply(buttons.adrenaline, adrenaline_slot)
  Layout.apply(buttons.ad, ad_slot)
  Layout.apply(buttons.paid, paid_slot)
end

-- 死亡提示：首次进入死亡通知一次「呼叫队友」，离开死亡相位时重置标记。
local function refresh_dead_notice(state, ctx, noticed_dead)
  local dead = state.phase == "dead"
  if dead and not noticed_dead:now() then
    noticed_dead:set(true)
    ViewUtil.notify(ctx, GameCfg.Survival.CallHelpText)
    return
  end
  if not dead then
    noticed_dead:set(false)
  end
end

-- 点击回调：一律先顺延 seq 再上报动作，避免同一帧内连点撞序。
local function action_callback(ctx, seq, action, mode)
  return function()
    seq:set(seq:now() + 1)
    send(ctx, seq, action, mode)
  end
end

-- 三个复活按钮：共用同一个倒地三连排槽位，初始隐藏，由 refresh_buttons 决定显隐与落位。
local function create_banner_buttons(scope, ctx, panel, slots, seq)
  local adrenaline = Controls.button(scope, ctx, {
    name = "SurvivalAdrenaline",
    parent = panel,
    rect = slots.downed_left,
    text = GameCfg.Survival.AdrenalineText,
    variant = "gold",
    font_size = Tokens.FONT_SIZE.BUTTON,
    z_order = 2,
    visible = false,
    on_click = action_callback(ctx, seq, "UseAdrenaline", nil),
  })

  local ad = Controls.button(scope, ctx, {
    name = "SurvivalAdRevive",
    label_name = "SurvivalAdReviveText",
    parent = panel,
    rect = slots.downed_mid,
    text = GameCfg.Survival.AdReviveText,
    variant = "blue",
    font_size = Tokens.FONT_SIZE.BUTTON,
    z_order = 2,
    visible = false,
    on_click = action_callback(ctx, seq, "FullRevive", "ad"),
  })

  local paid = Controls.button(scope, ctx, {
    name = "SurvivalPaidRevive",
    label_name = "SurvivalPaidReviveText",
    parent = panel,
    rect = slots.downed_right,
    text = GameCfg.Survival.PaidReviveText,
    variant = "gold",
    font_size = Tokens.FONT_SIZE.BUTTON,
    z_order = 2,
    visible = false,
    on_click = action_callback(ctx, seq, "FullRevive", "goods"),
  })

  return { adrenaline = adrenaline, ad = ad, paid = paid }
end

-- 一次刷新：标题倒计时、按钮显隐落位、死亡提示。
local function refresh_banner(state, ctx, ui, clock_now, noticed_dead)
  local pending = is_platform_pending(state)
  refresh_title(state, ui.title, clock_now, pending)
  refresh_buttons(ui.buttons, state, ui.slots, pending)
  refresh_dead_notice(state, ctx, noticed_dead)
end

-- 倒地 / 抢救中 / 死亡覆盖蒙版：14588 半透遮罩 + 3A 奶白卡片 + 顶部倒计时标题 + 底部并排双按钮。
local function mount_banner(scope, ctx, survival, seq, noticed_dead, clock_now)
  local res = ViewUtil.get_resolution(ctx)
  if res == nil then
    return
  end
  local shell = Controls.modal_shell(scope, ctx, {
    name = "SurvivalBanner",
    title = "",
    title_name = "SurvivalTitle",
    width = PANEL_W,
    height = PANEL_H,
    show_close = false,
    backdrop_dismiss = false,
    z_mask = Tokens.Z.OVERLAY_MASK,
    z_panel = Tokens.Z.OVERLAY_PANEL,
    get_resolution = function()
      return res
    end,
  })
  local panel = shell.panel
  local title = shell.title_label
  pcall(function()
    title.TextHorizontalAlignment = 1
  end) -- 兼容离线测试替身无对齐字段

  local downed_slots = Layout.centered_row(PANEL_W, BTN_Y, 3, BTN_W, BTN_H, BTN_GAP)
  local dead_slots = Layout.centered_row(PANEL_W, BTN_Y, 2, BTN_W, BTN_H, BTN_GAP)
  local slots = {
    downed_left = downed_slots[1],
    downed_mid = downed_slots[2],
    downed_right = downed_slots[3],
    dead_left = dead_slots[1],
    dead_right = dead_slots[2],
  }
  local ui = {
    title = title,
    slots = slots,
    buttons = create_banner_buttons(scope, ctx, panel, slots, seq),
  }

  scope:effect("SurvivalBannerRefresh", function(es)
    es:d(survival)
    es:d(ctx.clock.second)
    refresh_banner(survival:now() or {}, ctx, ui, clock_now, noticed_dead)
  end)
end

-- 虚弱状态提示：放在顶部安全区 MainHudLayout hint_secondary 的深海蓝半透明胶囊条。
local function mount_weak(scope, ctx, survival, clock_now)
  local res = ViewUtil.get_resolution(ctx)
  if res == nil then
    return
  end
  local layout = MainHudLayout.compute({ width = res.x, height = res.y })
  local pill_rect = layout.rects.hint_secondary or Layout.top_center(res.x, res.y, 84, 520, 48)
  local bg = Primitives.capsule(scope, ctx, {
    name = "SurvivalWeakBg",
    rect = pill_rect,
    z_order = Tokens.Z.HUD_ACCENT,
    visible = false,
  })
  local label = Primitives.label(scope, ctx, {
    name = "SurvivalWeak",
    parent = bg,
    rect = Layout.rect(pill_rect.w / 2, pill_rect.h / 2, pill_rect.w - 32, pill_rect.h - 8),
    text = "",
    font_size = Tokens.FONT_SIZE.BODY,
    bold = true,
    color = Tokens.COLOR.TEXT_SOFT_WHITE,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    z_order = 1,
    visible = false,
  })

  scope:effect("SurvivalWeakRefresh", function(es)
    local state = es:d(survival) or {}
    es:d(ctx.clock.second)
    local now = read_now(clock_now)
    if now == nil then
      return
    end
    local left = math.max(0, math.ceil((state.weakUntil or 0) - now))
    local active = left > 0
    bg.Visible = active
    label.Visible = active
    label.Text = GameCfg.Survival.WeakText .. "（" .. tostring(left) .. " 秒）"
  end)
end

function SurvivalOverlayView.spec()
  return {
    name = "SurvivalOverlay",
    when = function(ms, store)
      local state = ms:d(store.survival)
      if type(state) ~= "table" then
        return false
      end
      if state.phase == "downed" or state.phase == "rescuing" or state.phase == "dead" then
        return true
      end
      local weak_until = state.weakUntil
      return type(weak_until) == "number" and weak_until > ms:d(store.clock.second)
    end,
    mount = function(scope, ctx)
      local clock_now = now_of_fn(ctx)
      local survival = ctx.store.survival
      local seq = State.new("SurvivalOverlay.seq", 0)
      local noticed_dead = State.new("SurvivalOverlay.noticed_dead", false)
      local banner_when = scope:memo("SurvivalBannerWhen", function(ms)
        local state = ms:d(survival)
        local phase = type(state) == "table" and state.phase
        return phase == "downed" or phase == "rescuing" or phase == "dead"
      end)
      scope:phase("SurvivalBannerPhase", banner_when, function(ps)
        mount_banner(ps, ctx, survival, seq, noticed_dead, clock_now)
      end)
      mount_weak(scope, ctx, survival, clock_now)
    end,
  }
end

return SurvivalOverlayView
