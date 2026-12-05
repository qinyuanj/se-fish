-- Spoke 主 HUD 左上状态区与金币胶囊视图（1A + 4px 栅格，归属 L2 client.views）：
-- 负责左上横向胶囊血量条（HealthBar）、饥饿条（HungerBar）、金币胶囊（CoinCapsule）与 4 条饥饿闪烁红边。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")

local State = Spoke.State

local MainHudVitalsView = {}

local HEALTH_PREFIX, HUNGER_PREFIX = "血 ", "饥饿度 "
local make_color = ViewUtil.color

local function vital_percent(value, maximum)
  return maximum > 0 and math.max(0, math.min(100, value * 100 / maximum)) or 0
end

local function build_bars(s, ctx, rects)
  local bars = {}
  for _, spec in ipairs({
    { key = "Health", name = "HealthBar", rect = rects.HealthBar, rgba = Tokens.COLOR.HEALTH, icon = Tokens.ASSET.ICON_HEART },
    { key = "Hunger", name = "HungerBar", rect = rects.HungerBar, rgba = Tokens.COLOR.HUNGER, icon = Tokens.ASSET.ICON_FOOD },
  }) do
    local bar = Controls.progress_bar(s, ctx, {
      name = spec.name, parent = ctx.root_node, rect = spec.rect, fill_color = spec.rgba,
      bg_color = Tokens.COLOR.HUD_BAR_BG, opacity = Tokens.OPACITY.SOLID, icon = spec.icon,
      percent = 100, text = "", font_size = Tokens.FONT_SIZE.MICRO, z_order = Tokens.Z.HUD_BG,
    })
    bar.fill.Color = make_color(spec.rgba)
    bars[spec.key] = bar
  end
  return bars
end

local function build_coin(s, ctx, rects)
  local il, _, ib, it = Layout.edges(rects.coin_icon)
  local _, lr, lb, lt = Layout.edges(rects.coin_label)
  local cap_rect = Layout.from_edges(il - Tokens.SPACE.XS, lr + Tokens.SPACE.XS, math.min(ib, lb), math.max(it, lt))
  return {
    capsule = Primitives.capsule(s, ctx, { name = "CoinCapsule", parent = ctx.root_node, rect = cap_rect, z_order = Tokens.Z.HUD_BG }),
    icon = Primitives.image(s, ctx, { name = "CoinIcon", parent = ctx.root_node, rect = rects.coin_icon, image = Tokens.ASSET.COIN, z_order = Tokens.Z.HUD_CONTENT }),
    label = Primitives.label(s, ctx, {
      name = "CoinLabel", parent = ctx.root_node, rect = rects.coin_label, text = "0",
      font_size = Tokens.FONT_SIZE.BODY, bold = true, color = Tokens.COLOR.TEXT_GOLD,
      outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, align_x = 0, align_y = 1, z_order = Tokens.Z.HUD_CONTENT,
    }),
  }
end

local function build_flash_edges(s, ctx, resolution, cfg)
  local t, w, h = Layout.snap4(cfg.FlashThickness, 8), resolution.x, resolution.y
  local flash_edges = {}
  for _, spec in ipairs({
    { "FlashTop", Layout.rect(w / 2, h - t / 2, w, t) },
    { "FlashBottom", Layout.rect(w / 2, t / 2, w, t) },
    { "FlashLeft", Layout.rect(t / 2, h / 2, t, h) },
    { "FlashRight", Layout.rect(w - t / 2, h / 2, t, h) },
  }) do
    local edge = HudWidgets.passive(Primitives.image(s, ctx, {
      name = spec[1], parent = ctx.root_node, rect = spec[2], image = cfg.FlashImage,
      color = Tokens.COLOR.STARVE_FLASH, opacity = 0.60, z_order = Tokens.Z.HUD_FLASH, visible = false,
    }))
    edge.Color = make_color(cfg.FlashColor)
    flash_edges[#flash_edges + 1] = edge
  end
  return flash_edges
end

local function set_edges_visible(edges, visible)
  for _, edge in ipairs(edges) do edge.Visible = visible end
end

local function build_sync_banner(s, ctx, rects, resolution)
  local anchor = rects.hint_transient or Layout.top_center(resolution.x, resolution.y, 140, 440, 48)
  local rect = Layout.rect(anchor.x, anchor.y, 440, 48)
  local bg = Primitives.capsule(s, ctx, {
    name = "SyncingBannerBg", parent = ctx.root_node, rect = rect,
    z_order = Tokens.Z.HUD_ACCENT, visible = true,
  })
  local label = Primitives.label(s, ctx, {
    name = "LabelSyncingBanner", parent = bg,
    rect = Layout.rect(rect.w / 2, rect.h / 2, rect.w - Tokens.SPACE.PANEL_PAD, rect.h - Tokens.SPACE.SM),
    text = "正在同步玩家数据…", font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK,
    z_order = 1, visible = true,
  })
  return { bg = bg, label = label }
end

local function apply_visibility(visible, coin, bars, flash_edges)
  coin.capsule.Visible, coin.icon.Visible, coin.label.Visible = visible, visible, visible
  for _, entry in pairs(bars) do
    entry.bg.Visible, entry.fill.Visible, entry.label.Visible = visible, visible, visible
    if entry.icon ~= nil then entry.icon.Visible = visible end
  end
  if not visible then set_edges_visible(flash_edges, false) end
end

local function mount_starving_fx(ps, ctx, flash_edges, cfg, notify)
  local next_warn_at = nil
  local function update_fx()
    local now = ctx.clock.now()
    set_edges_visible(flash_edges, math.floor(now / cfg.FlashPeriodSec) % 2 == 0)
    if next_warn_at == nil or now >= next_warn_at then
      next_warn_at = now + cfg.WarnIntervalSec
      notify(cfg.WarnText)
      print("[MainHudVitalsView] 饥饿提示", cfg.WarnText)
    end
  end
  update_fx()
  ps:subscribe(ctx.clock.on_frame, update_fx)
  ps:on_cleanup(function() set_edges_visible(flash_edges, false) end)
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table|nil { get_resolution?, notify? }
function MainHudVitalsView.mount(s, ctx, options)
  options = options or {}
  local notify = options.notify or function(text) ViewUtil.notify(ctx, text) end
  local resolution = ViewUtil.get_resolution(ctx, options); if resolution == nil then return end
  local rects = MainHudLayout.compute({
    width = resolution.x, height = resolution.y, itemBarSlots = GameCfg.Items.ItemBarSlots,
  }).rects
  local cfg = GameCfg.Vitals
  local bars, coin, flash_edges = build_bars(s, ctx, rects), build_coin(s, ctx, rects), build_flash_edges(s, ctx, resolution, cfg)
  local sync_banner = build_sync_banner(s, ctx, rects, resolution)
  local is_starving = State.new("MainHudVitalsView.is_starving", false)

  s:effect("SyncingBannerProjection", function(es)
    local is_connected = ctx.store.connected == nil or es:d(ctx.store.connected) == true
    local show_syncing = not is_connected
    sync_banner.bg.Visible = show_syncing
    sync_banner.label.Visible = show_syncing
  end)
  s:effect("VitalsVisibilityProjection", function(es)
    apply_visibility(es:d(ctx.store.hud_visible) ~= false, coin, bars, flash_edges)
  end)
  s:effect("VitalsProjection", function(es)
    local v = es:d(ctx.store.vitals)
    local survival = es:d(ctx.store.survival)
    local src = type(v) == "table" and v or {}
    local health, max_health = src.health or cfg.MaxHealth, src.max_health or cfg.MaxHealth
    local hunger, max_hunger = src.hunger or cfg.MaxHunger, src.max_hunger or cfg.MaxHunger
    bars.Health.set_percent(vital_percent(health, max_health))
    bars.Hunger.set_percent(vital_percent(hunger, max_hunger))
    bars.Health.label.Text = HEALTH_PREFIX .. tostring(health)
    bars.Hunger.label.Text = HUNGER_PREFIX .. tostring(hunger)
    -- 濒死与死亡相位不判饥饿：红边与提醒只在存活态生效。
    local phase = type(survival) == "table" and survival.phase or nil
    local can_starve = phase == nil or phase == "alive"
    is_starving:set(can_starve and hunger <= 0 and health > 0)
  end)

  local starving_fx_active = s:memo("StarvingFxActive", function(ms)
    return ms:d(is_starving) and ms:d(ctx.store.hud_visible) ~= false
  end)
  s:phase("StarvingFx", starving_fx_active, function(ps)
    mount_starving_fx(ps, ctx, flash_edges, cfg, notify)
  end)
  s:effect("CoinProjection", function(es)
    coin.label.Text = tostring(math.floor(tonumber(es:d(ctx.store.coin)) or 0))
  end)
end

function MainHudVitalsView.spec(options)
  return ViewUtil.hud_spec("MainHudVitals", MainHudVitalsView.mount, options)
end

return MainHudVitalsView
