-- 开发试玩左侧可折叠悬浮 GM 抽屉宿主壳（归属 L2 client.views）：
-- 参考 Dota 2 Demo Hero：无全屏阻塞黑幕、边试玩边操作，通过 Spoke Phase 控抽屉显隐、子 Dock 动态挂载当前 Tab。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local GmDrawerTabs = require("client.views.gm_drawer_tabs")

local Effect = Spoke.Effect
local State = Spoke.State

local GmDrawerView = {}

local TOGGLE_W, TOGGLE_H = 112, 40
local DRAWER_W, DRAWER_H = 416, 600
local DRAWER_LEFT = 16
local DRAWER_Z = 40
local TOGGLE_Z = 42
local DRAWER_OPACITY = 0.92
local PAD = 12
local FS_MICRO = Tokens.FONT_SIZE.MICRO

local function ceil4(v) return math.ceil(v / 4) * 4 end
local function floor4(v) return math.floor(v / 4) * 4 end

local function is_debug_enabled(options)
  if type(options) == "table" and options.debug_enabled ~= nil then
    return options.debug_enabled == true
  end
  return GameCfg.Debug ~= nil and GameCfg.Debug.Enabled == true
end

local function make_initial_gm_state()
  return {
    locks = GmFramework.default_locks(),
    attack_bonus = 0,
    vitals = nil,
    status = nil,
    last_text = "就绪（点击刷新同步状态）",
  }
end

local function format_result_text(result, locks)
  if type(result) ~= "table" then return "就绪（点击刷新同步状态）" end
  local text
  if result.ok then
    local spec = GmFramework.get_command(result.action)
    local label = spec and spec.label or tostring(result.action or "操作")
    text = "成功：" .. label
    if type(result.damage) == "number" then
      text = text .. " 伤=" .. tostring(result.damage)
    end
  else
    text = "失败：" .. tostring(result.reason or "请求未通过")
  end
  local lock_n = GmFramework.active_lock_count(locks)
  if lock_n > 0 then
    text = text .. string.format(" | 锁%d项", lock_n)
  end
  return text
end

local function merge_gm_result(prev, result)
  if type(result) ~= "table" then return prev end
  local locks = type(result.locks) == "table" and GmFramework.normalize_locks(result.locks) or prev.locks
  local attack_bonus = type(result.attackBonus) == "number" and result.attackBonus or prev.attack_bonus
  local vitals = type(result.vitals) == "table" and result.vitals or prev.vitals
  local status = type(result.status) == "table" and result.status or prev.status
  return {
    locks = locks,
    attack_bonus = attack_bonus,
    vitals = vitals,
    status = status,
    last_text = format_result_text(result, locks),
  }
end

local function format_toggle_label(open_now, locks)
  if open_now then return "GM ◀" end
  local n = GmFramework.active_lock_count(locks)
  if n > 0 then return "GM(" .. tostring(n) .. ") ▶" end
  return "GM ▶"
end

local function compute_geometry(res)
  local layout = MainHudLayout.from_resolution(res, GameCfg.Items.ItemBarSlots)
  local status_region = layout.regions and layout.regions.StatusTopLeft
  local health_bar = layout.rects and layout.rects.HealthBar
  if not status_region or not status_region.bounds or not health_bar then return nil end
  local _, status_right = Layout.edges(status_region.bounds)
  local toggle_left = ceil4(status_right + 12)
  local toggle_rect = Layout.rect(toggle_left + TOGGLE_W / 2, health_bar.y, TOGGLE_W, TOGGLE_H)
  local drawer_top = floor4(health_bar.y - 20 - 12)
  local drawer_rect = Layout.rect(DRAWER_LEFT + DRAWER_W / 2, drawer_top - DRAWER_H / 2, DRAWER_W, DRAWER_H)
  return { toggle_rect = toggle_rect, drawer_rect = drawer_rect }
end

--- 挂载开发试玩左侧悬浮 GM 抽屉与常驻折叠按钮。
---@param scope table EffectBuilder
---@param ctx table RootView 上下文
---@param options table|nil { get_resolution?, debug_enabled? }
function GmDrawerView.mount(scope, ctx, options)
  if not is_debug_enabled(options) then return end
  local res = ViewUtil.get_resolution(ctx, options)
  if res == nil then return end
  local geo = compute_geometry(res)
  if geo == nil then return end

  local is_open = State.new("GMDrawer.is_open", false)
  local active_tab = State.new("GMDrawer.active_tab", "attr")
  local gm_state = State.new("GMDrawer.gm_state", make_initial_gm_state())
  local synced_once = false

  local function send_gm(payload)
    if type(ctx.services) ~= "table" or type(ctx.services.send_gm) ~= "function" then return end
    ctx.services.send_gm(payload)
  end

  local function open_drawer()
    is_open:set(true)
    if not synced_once then
      synced_once = true
      send_gm({ action = "GetState" })
    end
  end

  local function collapse_drawer()
    is_open:set(false)
  end

  local toggle_btn, toggle_label = Controls.button(scope, ctx, {
    name = "BtnGMDrawerToggle", parent = ctx.root_node, rect = geo.toggle_rect,
    text = "GM ▶", variant = "hud", font_size = FS_MICRO, bold = true, z_order = TOGGLE_Z,
    on_click = function()
      if ctx.store.hud_visible:now() == false or ctx.store.active_modal:now() ~= nil then return end
      if is_open:now() then collapse_drawer() else open_drawer() end
    end,
  })

  scope:effect("GMDrawerResultSync", function(es)
    local result = es:d(ctx.store.gm_result)
    if type(result) ~= "table" then return end
    gm_state:set(merge_gm_result(gm_state:now(), result))
  end)

  scope:effect("GMDrawerToggleSync", function(es)
    local hud_visible = es:d(ctx.store.hud_visible) ~= false
    local active_modal = es:d(ctx.store.active_modal)
    local open_now = es:d(is_open) == true
    local st = es:d(gm_state)
    toggle_btn.Visible = hud_visible
    toggle_btn.TouchEnabled = hud_visible and active_modal == nil
    if toggle_label ~= nil then toggle_label.Visible = hud_visible end
    if (not hud_visible or active_modal ~= nil) and open_now then
      is_open:set(false)
      return
    end
    local locks = type(st) == "table" and st.locks or nil
    local has_locks = GmFramework.active_lock_count(locks) > 0
    Controls.set_button_style(toggle_btn, (open_now or has_locks) and "hud_gold" or "hud")
    Controls.set_button_text(toggle_btn, format_toggle_label(open_now, locks))
  end)

  local drawer_active = scope:memo("GMDrawerActive", function(ms)
    return ms:d(ctx.store.hud_visible) ~= false
      and ms:d(ctx.store.active_modal) == nil
      and ms:d(is_open) == true
  end)

  scope:phase("GMDrawerPanelPhase", drawer_active, function(ps)
    local panel = Primitives.hud_panel(ps, ctx, {
      name = "PanelGMDrawer", parent = ctx.root_node, rect = geo.drawer_rect,
      opacity = DRAWER_OPACITY, z_order = DRAWER_Z, touch = true, swallow = true,
    })

    Primitives.label(ps, ctx, {
      name = "LabelGMDrawerTitle", parent = panel, rect = Layout.from_top_left(DRAWER_H, PAD, 12, 224, 36),
      text = "开发试玩 GM", font_size = Tokens.FONT_SIZE.CAPTION, bold = true,
      color = Tokens.COLOR.TEXT_GOLD, align_x = 0, align_y = 1, z_order = 2,
    })
    Controls.button(ps, ctx, {
      name = "BtnGMDrawerRefresh", parent = panel, rect = Layout.from_top_left(DRAWER_H, 244, 12, 76, 36),
      text = "刷新", variant = "surface", font_size = FS_MICRO, z_order = 2,
      on_click = function() send_gm({ action = "GetState" }) end,
    })
    Controls.button(ps, ctx, {
      name = "BtnGMDrawerCollapse", parent = panel, rect = Layout.from_top_left(DRAWER_H, 328, 12, 76, 36),
      text = "收起", variant = "surface", font_size = FS_MICRO, z_order = 2,
      on_click = collapse_drawer,
    })

    local status_label = Primitives.label(ps, ctx, {
      name = "LabelGMDrawerStatus", parent = panel, rect = Layout.from_top_left(DRAWER_H, PAD, 56, 392, 36),
      text = gm_state:now().last_text, font_size = FS_MICRO, bold = false,
      color = Tokens.COLOR.TEXT_SOFT_WHITE, align_x = 0, align_y = 1, z_order = 2,
    })

    local tab_buttons = {}
    local tab_mounts = {}
    for idx, tab in ipairs(GmDrawerTabs.TAB_SPECS) do
      tab_mounts[tab.id] = tab.mount
      tab_buttons[tab.id] = Controls.button(ps, ctx, {
        name = tab.name, parent = panel,
        rect = Layout.grid_cell(DRAWER_H, PAD, 100, 4, idx, 92, 36, 8, 8),
        text = tab.label, variant = tab.id == active_tab:now() and "tab_active" or "tab",
        font_size = FS_MICRO, z_order = 2,
        on_click = function() active_tab:set(tab.id) end,
      })
    end

    ps:effect("GMDrawerStatusSync", function(es)
      local st = es:d(gm_state)
      status_label.Text = type(st) == "table" and st.last_text or ""
    end)

    local tab_dock = ps:dock("GMDrawerTabDock")
    local mounted_tab = nil
    local host = {
      panel = panel,
      gm_state = gm_state,
      send_gm = send_gm,
      collapse = collapse_drawer,
    }

    ps:effect("GMDrawerTabSwitch", function(es)
      local tab_id = es:d(active_tab)
      for id, btn in pairs(tab_buttons) do
        Controls.set_button_style(btn, id == tab_id and "tab_active" or "tab")
      end
      if mounted_tab == tab_id then return end
      if mounted_tab ~= nil then
        tab_dock:drop(mounted_tab)
        mounted_tab = nil
      end
      local mount_fn = tab_mounts[tab_id]
      if type(mount_fn) == "function" then
        mounted_tab = tab_id
        tab_dock:call(tab_id, Effect.new("GMDrawerTab:" .. tab_id, function(ts)
          mount_fn(ts, ctx, host)
        end))
      end
    end)
  end)
end

--- 返回可供 RootView.mount({ hud = { ... } }) 注册的 HUD spec。
---@param options table|nil { get_resolution?, debug_enabled? }
---@return table spec
function GmDrawerView.spec(options)
  return ViewUtil.hud_spec("GMDrawer", GmDrawerView.mount, options)
end

return GmDrawerView
