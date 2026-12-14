local GameCfg = require("common.rules.game_cfg")
local Spoke = require("common.packages.spoke.api")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Widgets = require("client.ui.widgets")
local ViewUtil = require("client.views.view_util")
local FerryView = require("client.views.ferry")

local State = Spoke.State
local SurvivalOverlayView = {}

local PANEL_W, PANEL_H, BTN_W, BTN_H, BTN_GAP, BTN_Y = 1088, 240, 312, 68, 24, 72

local function mount_banner(scope, ctx, survival, seq, noticed_dead, clock_now)
  local res = ViewUtil.get_resolution(ctx)
  if res == nil then return end
  local shell = Controls.modal_shell(scope, ctx, {
    name = "SurvivalBanner", title = "", title_name = "SurvivalTitle",
    width = PANEL_W, height = PANEL_H, show_close = false, show_divider = false, backdrop_dismiss = false,
    z_mask = Tokens.Z.OVERLAY_MASK, z_panel = Tokens.Z.OVERLAY_PANEL,
    get_resolution = function() return res end,
  })
  local panel, title = shell.panel, shell.title_label
  pcall(function() title.TextHorizontalAlignment = 1 end)

  local downed_slots = Layout.centered_row(PANEL_W, BTN_Y, 3, BTN_W, BTN_H, BTN_GAP)
  local dead_slots = Layout.centered_row(PANEL_W, BTN_Y, 2, BTN_W, BTN_H, BTN_GAP)
  local buttons = Widgets.button_grid(scope, ctx, {
    parent = panel, font_size = Tokens.FONT_SIZE.BUTTON, z_order = 2, visible = false,
    items = {
      { key = "adrenaline", name = "SurvivalAdrenaline", text = GameCfg.Survival.AdrenalineText, variant = "gold", action = "UseAdrenaline" },
      { key = "ad", name = "SurvivalAdRevive", label_name = "SurvivalAdReviveText", text = GameCfg.Survival.AdReviveText, variant = "blue", action = "FullRevive", mode = "ad" },
      { key = "paid", name = "SurvivalPaidRevive", label_name = "SurvivalPaidReviveText", text = GameCfg.Survival.PaidReviveText, variant = "gold", action = "FullRevive", mode = "goods" },
    },
    key_of = function(d) return d.key end,
    rect_fn = function(i) return downed_slots[i] end,
    on_click = function(d)
      seq:set(seq:now() + 1)
      local services = ctx.services or {}
      if type(services.send_survival) == "function" then
        services.send_survival({ action = d.action, mode = d.mode, seq = seq:now() })
      end
    end,
  })

  scope:effect("SurvivalBannerRefresh", function(es)
    es:d(survival); es:d(ctx.clock.second)
    local state = survival:now() or {}
    local pending = state.platformPending == true or type(state.platformPending) == "string"
    local phase = state.phase
    if pending then
      title.Text = GameCfg.Survival.PlatformWaitText
      title.TextColor = ViewUtil.color(Tokens.COLOR.TEXT_DARK)
    else
      local now = ViewUtil.read_now(clock_now, "SurvivalOverlayView")
      if now ~= nil then
        local title_prefix = phase == "rescuing" and GameCfg.Rescue.RescuingTitle
          or (phase == "dead" and GameCfg.Survival.DeadTitle or GameCfg.Survival.DownedTitle)
        title.Text = title_prefix .. "（" .. tostring(math.max(0, math.ceil((state.endsAt or 0) - now))) .. " 秒）"
        title.TextColor = ViewUtil.color(phase == "rescuing" and Tokens.COLOR.TEXT_DARK or Tokens.COLOR.DANGER)
      end
    end

    local downed = phase == "downed"
    local show_full = (downed or phase == "dead") and not pending
    buttons.adrenaline.Visible, buttons.ad.Visible, buttons.paid.Visible = downed and not pending, show_full, show_full
    Layout.apply(buttons.adrenaline, downed_slots[1])
    Layout.apply(buttons.ad, downed and downed_slots[2] or dead_slots[1])
    Layout.apply(buttons.paid, downed and downed_slots[3] or dead_slots[2])

    local dead = phase == "dead"
    if dead and not noticed_dead:now() then
      noticed_dead:set(true)
      ViewUtil.notify(ctx, GameCfg.Survival.CallHelpText)
    elseif not dead then
      noticed_dead:set(false)
    end
  end)
end

local function mount_weak(scope, ctx, survival, clock_now)
  local res = ViewUtil.get_resolution(ctx)
  if res == nil then return end
  local layout = MainHudLayout.compute({ width = res.x, height = res.y })
  local pill_rect = layout.rects.hint_secondary or Layout.top_center(res.x, res.y, 84, 520, 48)
  local bg = Primitives.capsule(scope, ctx, {
    name = "SurvivalWeakBg", rect = pill_rect, z_order = Tokens.Z.HUD_ACCENT, visible = false,
  })
  local label = Primitives.label(scope, ctx, {
    name = "SurvivalWeak", parent = bg,
    rect = Layout.rect(pill_rect.w / 2, pill_rect.h / 2, pill_rect.w - 32, pill_rect.h - 8),
    text = "", font_size = Tokens.FONT_SIZE.BODY, bold = true, color = Tokens.COLOR.TEXT_SOFT_WHITE,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1, visible = false,
  })

  local stacked_rect = Layout.rect(pill_rect.x, pill_rect.y - pill_rect.h - 8, pill_rect.w, pill_rect.h)

  scope:effect("SurvivalWeakRefresh", function(es)
    local state = es:d(survival) or {}
    local ferry_active = FerryView.is_countdown_active(es, ctx)
    es:d(ctx.clock.second)
    local now = ViewUtil.read_now(clock_now, "SurvivalOverlayView")
    if now == nil then return end
    local left = math.max(0, math.ceil((state.weakUntil or 0) - now))
    local active = left > 0
    Layout.apply(bg, ferry_active and stacked_rect or pill_rect)
    bg.Visible, label.Visible = active, active
    label.Text = GameCfg.Survival.WeakText .. "（" .. tostring(left) .. " 秒）"
  end)
end

function SurvivalOverlayView.spec()
  return {
    name = "SurvivalOverlay",
    when = function(ms, store)
      local state = ms:d(store.survival)
      if type(state) ~= "table" then return false end
      if state.phase == "downed" or state.phase == "rescuing" or state.phase == "dead" then return true end
      return type(state.weakUntil) == "number" and state.weakUntil > ms:d(store.clock.second)
    end,
    mount = function(scope, ctx)
      local clock_now = ViewUtil.resolve_clock(ctx, "SurvivalOverlayView")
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
