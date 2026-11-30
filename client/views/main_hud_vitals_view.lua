-- Spoke 主 HUD 左上状态区与金币胶囊视图（1A + 4px 栅格，归属 L2 client.views）：
-- 挂载于 RootView 常驻 HUD 槽位，订阅只读 ClientStore.vitals / coin / clock；
-- 负责左上横向胶囊血量条（HealthBar）、饥饿条（HungerBar）、金币胶囊（CoinCapsule）与 4 条饥饿闪烁红边。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.game_cfg")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")

local State = Spoke.State

local MainHudVitalsView = {}

local HEALTH_PREFIX = "血 "
local HUNGER_PREFIX = "饥饿度 "

local make_color = ViewUtil.color

local function vital_percent(value, maximum)
  return maximum > 0 and math.max(0, math.min(100, value * 100 / maximum)) or 0
end

local function build_coin_capsule_rect(icon_rect, label_rect)
  local il, _, ib, it = Layout.edges(icon_rect)
  local _, lr, lb, lt = Layout.edges(label_rect)
  return Layout.from_edges(il - Tokens.SPACE.XS, lr + Tokens.SPACE.XS, math.min(ib, lb), math.max(it, lt))
end

--- 读字段，缺失时回落到配置默认值。
local function field_or(source, key, fallback)
  return source[key] or fallback
end

--- vitals 快照投影成四条数值；缺字段一律回落到配置上限。
local function vitals_values(v, cfg)
  local source = type(v) == "table" and v or {}
  return {
    health = field_or(source, "health", cfg.MaxHealth),
    max_health = field_or(source, "max_health", cfg.MaxHealth),
    hunger = field_or(source, "hunger", cfg.MaxHunger),
    max_hunger = field_or(source, "max_hunger", cfg.MaxHunger),
  }
end

--- 官方质感血量条 + 饥饿条（30008 立体底槽 + 30007 填充 + 左侧爱心/食物图标 + 居中白字轻描边）。
local function build_bars(s, ctx, rects)
  local bars = {}
  local bar_specs = {
    { key = "Health", name = "HealthBar", rect = rects.HealthBar, rgba = Tokens.COLOR.HEALTH, icon = Tokens.ASSET.ICON_HEART },
    { key = "Hunger", name = "HungerBar", rect = rects.HungerBar, rgba = Tokens.COLOR.HUNGER, icon = Tokens.ASSET.ICON_FOOD },
  }
  for _, spec in ipairs(bar_specs) do
    local bar = Controls.progress_bar(s, ctx, {
      name = spec.name,
      parent = ctx.root_node,
      rect = spec.rect,
      fill_color = spec.rgba,
      bg_color = Tokens.COLOR.HUD_BAR_BG,
      opacity = Tokens.OPACITY.SOLID,
      icon = spec.icon,
      percent = 100,
      text = "",
      font_size = Tokens.FONT_SIZE.MICRO,
      z_order = Tokens.Z.HUD_BG,
    })
    bar.fill.Color = make_color(spec.rgba)
    bars[spec.key] = bar
  end
  return bars
end

--- 金币胶囊（底板 + 金币图标 + 金色数字，托管于当前作用域，不依赖已隐藏的旧预置画布）。
local function build_coin(s, ctx, rects)
  local capsule = Primitives.capsule(s, ctx, {
    name = "CoinCapsule",
    parent = ctx.root_node,
    rect = build_coin_capsule_rect(rects.coin_icon, rects.coin_label),
    z_order = Tokens.Z.HUD_BG,
  })
  local icon = Primitives.image(s, ctx, {
    name = "CoinIcon",
    parent = ctx.root_node,
    rect = rects.coin_icon,
    image = Tokens.ASSET.COIN,
    z_order = Tokens.Z.HUD_CONTENT,
  })
  local label = Primitives.label(s, ctx, {
    name = "CoinLabel",
    parent = ctx.root_node,
    rect = rects.coin_label,
    text = "0",
    font_size = Tokens.FONT_SIZE.BODY,
    bold = true,
    color = Tokens.COLOR.TEXT_GOLD,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    align_x = 0,
    align_y = 1,
    z_order = Tokens.Z.HUD_CONTENT,
  })
  return { capsule = capsule, icon = icon, label = label }
end

--- 4 条饥饿红边（默认隐藏；仅在饥饿 Phase 活跃期间由时钟驱动闪烁）。
local function build_flash_edges(s, ctx, resolution, cfg)
  local t, w, h = Layout.snap4(cfg.FlashThickness, 8), resolution.x, resolution.y
  local edge_specs = {
    { "FlashTop", Layout.rect(w / 2, h - t / 2, w, t) },
    { "FlashBottom", Layout.rect(w / 2, t / 2, w, t) },
    { "FlashLeft", Layout.rect(t / 2, h / 2, t, h) },
    { "FlashRight", Layout.rect(w - t / 2, h / 2, t, h) },
  }
  local flash_edges = {}
  for _, spec in ipairs(edge_specs) do
    local edge = HudWidgets.passive(Primitives.image(s, ctx, {
      name = spec[1],
      parent = ctx.root_node,
      rect = spec[2],
      image = cfg.FlashImage,
      color = Tokens.COLOR.STARVE_FLASH,
      opacity = 0.60,
      z_order = Tokens.Z.HUD_FLASH,
      visible = false,
    }))
    edge.Color = make_color(cfg.FlashColor)
    flash_edges[#flash_edges + 1] = edge
  end
  return flash_edges
end

--- 红边统一显隐。
local function set_edges_visible(edges, visible)
  for _, edge in ipairs(edges) do
    edge.Visible = visible
  end
end

--- 主 HUD 关屏显隐对齐 store.hud_visible。
local function apply_visibility(visible, coin, bars, flash_edges)
  coin.capsule.Visible = visible
  coin.icon.Visible = visible
  coin.label.Visible = visible
  for _, entry in pairs(bars) do
    entry.bg.Visible = visible
    entry.fill.Visible = visible
    entry.label.Visible = visible
    if entry.icon ~= nil then
      entry.icon.Visible = visible
    end
  end
  if not visible then
    set_edges_visible(flash_edges, false)
  end
end

--- 只有饥饿且主 HUD 未关屏才值得挂红边闪烁。
local function starving_and_visible(starving, hud_visible)
  return starving and hud_visible ~= false
end

--- 红边闪烁与节流提示：仅在饥饿 Phase 活跃期间订阅时钟，退出时隐藏红边。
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
  ps:on_cleanup(function()
    set_edges_visible(flash_edges, false)
  end)
end

--- 金币数字：非数值按 0 处理。
local function format_coin(coin)
  return tostring(math.floor(tonumber(coin) or 0))
end

--- 挂载左上横向胶囊状态条（血量、饥饿、金币）与 4 条饥饿闪烁红边。
---@param s table EffectBuilder
---@param ctx table RootView 上下文 { root_node, store, clock, create_node, own_node, connect }
---@param options table|nil { get_resolution?, notify? }
function MainHudVitalsView.mount(s, ctx, options)
  options = options or {}
  local notify = options.notify or function(text) ViewUtil.notify(ctx, text) end

  local resolution = ViewUtil.get_resolution(ctx, options); if resolution == nil then return end
  local layout = MainHudLayout.compute({
    width = resolution.x,
    height = resolution.y,
    itemBarSlots = GameCfg.Items.ItemBarSlots,
  })
  local rects = layout.rects
  local cfg = GameCfg.Vitals

  -- 1~3. 血量条 + 饥饿条、金币胶囊、4 条饥饿红边
  local bars = build_bars(s, ctx, rects)
  local coin = build_coin(s, ctx, rects)
  local flash_edges = build_flash_edges(s, ctx, resolution, cfg)

  local is_starving = State.new("MainHudVitalsView.is_starving", false)

  -- 4. 主 HUD 关屏显隐对齐 store.hud_visible
  s:effect("VitalsVisibilityProjection", function(es)
    apply_visibility(es:d(ctx.store.hud_visible) ~= false, coin, bars, flash_edges)
  end)

  -- 5. 血量与饥饿度响应式投影
  s:effect("VitalsProjection", function(es)
    local vitals = vitals_values(es:d(ctx.store.vitals), cfg)
    bars.Health.set_percent(vital_percent(vitals.health, vitals.max_health))
    bars.Hunger.set_percent(vital_percent(vitals.hunger, vitals.max_hunger))
    bars.Health.label.Text = HEALTH_PREFIX .. tostring(vitals.health)
    bars.Hunger.label.Text = HUNGER_PREFIX .. tostring(vitals.hunger)
    is_starving:set(vitals.hunger <= 0 and vitals.health > 0)
  end)

  -- 6. 饥饿红边闪烁与节流提示（仅在主 HUD 可见且饥饿时挂载，关屏或脱离饥饿立即退订并隐藏）
  local starving_fx_active = s:memo("StarvingFxActive", function(ms)
    return starving_and_visible(ms:d(is_starving), ms:d(ctx.store.hud_visible))
  end)

  s:phase("StarvingFx", starving_fx_active, function(ps)
    mount_starving_fx(ps, ctx, flash_edges, cfg, notify)
  end)

  -- 7. 金币响应式投影
  s:effect("CoinProjection", function(es)
    coin.label.Text = format_coin(es:d(ctx.store.coin))
  end)
end

--- 返回可供 RootView.mount({ hud = { ... } }) 直接注册的 HUD spec。
function MainHudVitalsView.spec(options)
  return ViewUtil.hud_spec("MainHudVitals", MainHudVitalsView.mount, options)
end

return MainHudVitalsView
