-- 统一菜单模态弹窗视图（归属 L2 client.views）：
-- 整合 背包 / 图鉴 / 商城（盲盒+地图商店） / 组队 / 帮助 5 个顶栏页签与红点徽章；
-- 面板底边自动避让底部道具栏（EquipBottom），打开背包页时不遮挡道具栏交互。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local MainHudBackpackPanel = require("client.views.main_hud_backpack_panel")
local CompendiumView = require("client.views.compendium")
local BlindboxView = require("client.views.blindbox")
local PlatformShopView = require("client.views.platform_shop")
local SquadView = require("client.views.squad")
local GuideView = require("client.views.guide")

---@param scope table
---@param ctx table
---@param parent any
---@param opts table|nil { width?, height?, pad?, top_offset?, bottom_pad?, screen_origin?, resolve_drop_target?, on_drop_resolver? }
local function mount_backpack_content(scope, ctx, parent, opts)
  opts = opts or {}
  local area_w = opts.width or 960
  local area_h = opts.height or 520
  local pad = opts.pad or 24
  local top_y = opts.top_offset or 8
  local bottom_pad = opts.bottom_pad or 16
  local content_w = Layout.snap4(math.max(320, area_w - pad * 2), 320)
  local content_h = Layout.snap4(math.max(180, area_h - top_y - bottom_pad), 180)
  local rect = Layout.from_top_left(area_h, pad, top_y, content_w, content_h)
  return MainHudBackpackPanel.mount_content(scope, ctx, parent, rect, opts)
end

local State = Spoke.State
local UnifiedMenuView = {}

local PANEL_W = 1040
local MAX_PANEL_H = 680
local PAD = Tokens.SPACE.PANEL_PAD
local TAB_BAR_TOP = 84
local TAB_BAR_H = 44
local CONTENT_TOP = 136
local RED_DOT_SIZE = 12

local TABS = {
  { id = "backpack", label = "背包", title = "背包", red_dot = true },
  { id = "compendium", label = "图鉴", title = "图鉴与全服纪录", red_dot = true },
  { id = "mall", label = "商城", title = "商城", red_dot = false },
  { id = "squad", label = "组队", title = "组队", red_dot = false },
  { id = "settings", label = "帮助", title = "帮助", red_dot = false },
}

local TAB_TITLES = {}
for _, tab in ipairs(TABS) do
  TAB_TITLES[tab.id] = tab.title
end

local function call_service(ctx, name, ...)
  local services = type(ctx) == "table" and ctx.services or nil
  local fn = type(services) == "table" and services[name] or nil
  if type(fn) == "function" then fn(...) end
end

local function compute_panel_geometry(res)
  local hud = MainHudLayout.compute({
    width = res.x, height = res.y, itemBarSlots = GameCfg.Items.ItemBarSlots,
  })
  local equip = hud.regions and hud.regions.EquipBottom and hud.regions.EquipBottom.bounds or nil
  local equip_top = equip ~= nil and (equip.y + equip.h / 2) or 160.0
  local bottom_safe = Layout.snap4(equip_top + 12, 16)
  local avail_h = math.max(480.0, res.y - bottom_safe - 16)
  local panel_w = Layout.snap4(math.min(PANEL_W, res.x - 48), 720)
  local panel_h = Layout.snap4(math.min(MAX_PANEL_H, avail_h), 480)
  local max_y = res.y - 12 - panel_h / 2
  local panel_y = Layout.snap4(math.min(max_y, bottom_safe + panel_h / 2))
  return panel_w, panel_h, panel_y, bottom_safe
end

local function mount_mall_tab(scope, ctx, parent, area_w, area_h, initial_sub)
  local sub_tab = State.new("UnifiedMenuView.mall_sub_tab", initial_sub == "platform" and "platform" or "blindbox")
  local sub_h = 40
  local sub_btn_w = 160
  local btn_blindbox = Controls.button(scope, ctx, {
    name = "BtnMallSubTab_blindbox", parent = parent,
    rect = Layout.from_top_left(area_h, PAD, 8, sub_btn_w, sub_h),
    text = "盲盒", variant = "tab_active", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function()
      sub_tab:set("blindbox")
      call_service(ctx, "request_blindbox_state")
    end,
  })
  local btn_platform = Controls.button(scope, ctx, {
    name = "BtnMallSubTab_platform", parent = parent,
    rect = Layout.from_top_left(area_h, PAD + sub_btn_w + 12, 8, sub_btn_w, sub_h),
    text = "地图商店", variant = "tab", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function()
      sub_tab:set("platform")
      call_service(ctx, "send_platform", { action = "OpenCoinShop" })
    end,
  })

  local sub_top = 56
  local sub_area_h = Layout.snap4(math.max(240, area_h - sub_top), 240)
  local sub_container = Primitives.container(scope, ctx, {
    name = "UnifiedMallSubContent", parent = parent,
    rect = Layout.from_top_left(area_h, 0, sub_top, area_w, sub_area_h), z_order = 1,
  })

  scope:effect("UnifiedMallPayloadSync", function(es)
    local payload = es:d(ctx.store.modal_payload)
    local wanted = type(payload) == "table" and payload.mall_sub_tab or nil
    if (wanted == "blindbox" or wanted == "platform") and sub_tab:now() ~= wanted then
      sub_tab:set(wanted)
    end
  end)

  scope:effect("UnifiedMallSubTabStyle", function(es)
    local cur = es:d(sub_tab)
    Controls.set_button_style(btn_blindbox, cur == "blindbox" and "tab_active" or "tab")
    Controls.set_button_style(btn_platform, cur == "platform" and "tab_active" or "tab")
  end)

  local is_blindbox = scope:memo("MallIsBlindbox", function(ms) return ms:d(sub_tab) == "blindbox" end)
  local is_platform = scope:memo("MallIsPlatform", function(ms) return ms:d(sub_tab) == "platform" end)
  scope:phase("MallBlindboxPhase", is_blindbox, function(ps)
    BlindboxView.mount_content(ps, ctx, sub_container, {
      width = area_w, height = sub_area_h, pad = PAD, top_offset = 4, bottom_pad = 16,
    })
  end)
  scope:phase("MallPlatformPhase", is_platform, function(ps)
    PlatformShopView.mount_content(ps, ctx, sub_container, {
      width = area_w, height = sub_area_h, pad = PAD, top_offset = 4,
    })
  end)
end

local function select_tab(ctx, tab_id)
  if type(ctx.services) == "table" and type(ctx.services.set_menu_tab) == "function" then
    ctx.services.set_menu_tab(tab_id)
  end
  if tab_id == "compendium" then
    call_service(ctx, "request_compendium")
  elseif tab_id == "mall" then
    call_service(ctx, "request_blindbox_state")
  end
end

--- 返回统一菜单模态弹窗 spec。
---@param options table|nil { invite_state?, debug_enabled?, get_resolution?, backpack_open?, open_popup?, resolve_drop_target?, on_drop_resolver?, on_panel_bounds?, on_open_changed?, send_action?, send_item_bar?, on_use? }
---@return fun(scope: table, ctx: table)
function UnifiedMenuView.modal_spec(options)
  options = type(options) == "table" and options or {}
  return function(scope, ctx)
    local bridge = type(ctx) == "table" and type(ctx.ui_coord) == "table" and ctx.ui_coord.hud_bridge or nil
    local backpack_open = options.backpack_open or (type(bridge) == "table" and bridge.backpack_open or nil)
    local open_popup = options.open_popup or (type(bridge) == "table" and bridge.open_popup or nil)
    local resolve_drop_target = options.resolve_drop_target
      or (type(bridge) == "table" and function(pos)
        local resolvers = bridge.drop_resolvers
        return type(resolvers) == "table" and type(resolvers.item_bar) == "function" and resolvers.item_bar(pos) or nil
      end or nil)
    local on_drop_resolver = options.on_drop_resolver
      or (type(bridge) == "table" and function(fn)
        if type(bridge.drop_resolvers) == "table" then bridge.drop_resolvers.backpack = fn end
      end or nil)
    local on_panel_bounds = options.on_panel_bounds
      or (type(bridge) == "table" and function(bounds)
        bridge.menu_panel_bounds = bounds
      end or nil)

    if open_popup ~= nil and type(open_popup.set) == "function" then
      open_popup:set(nil)
    end

    local res = Primitives.resolution_or_default(ctx, options)
    local panel_w, panel_h, panel_y, bottom_safe = compute_panel_geometry(res)
    local shell = Modal.shell(scope, ctx, {
      name = "PanelUnifiedMenu",
      title = "背包",
      title_name = "LabelUnifiedMenuTitle",
      close_name = "BtnUnifiedMenuClose",
      modal_id = "menu",
      width = panel_w,
      height = panel_h,
      get_resolution = function() return res end,
    })
    Layout.apply(shell.panel, Layout.rect(res.x / 2, panel_y, panel_w, panel_h))
    if type(on_panel_bounds) == "function" then
      on_panel_bounds({
        left = res.x / 2 - panel_w / 2,
        right = res.x / 2 + panel_w / 2,
        bottom = panel_y - panel_h / 2,
        top = panel_y + panel_h / 2,
      })
      scope:on_cleanup(function() on_panel_bounds(nil) end)
    end
    if shell.backdrop ~= nil and bottom_safe > 0 and bottom_safe < res.y then
      local mask_h = Layout.snap4(res.y - bottom_safe, 64)
      Layout.apply(shell.backdrop, Layout.rect(res.x / 2, bottom_safe + mask_h / 2, res.x, mask_h))
    end

    local tab_gap = 12
    local tab_w = Layout.snap4(math.floor((panel_w - PAD * 2 - tab_gap * (#TABS - 1)) / #TABS), 120)
    local tab_buttons, tab_dots = {}, {}
    for index, tab in ipairs(TABS) do
      local left = PAD + (index - 1) * (tab_w + tab_gap)
      local btn = Controls.button(scope, ctx, {
        name = "BtnMenuTab_" .. tab.id,
        parent = shell.panel,
        rect = Layout.from_top_left(panel_h, left, TAB_BAR_TOP, tab_w, TAB_BAR_H),
        text = tab.label,
        variant = "tab",
        font_size = Tokens.FONT_SIZE.CAPTION,
        z_order = 2,
        on_click = function() select_tab(ctx, tab.id) end,
      })
      tab_buttons[tab.id] = btn
      if tab.red_dot then
        tab_dots[tab.id] = Primitives.image(scope, ctx, {
          name = "MenuTabRedDot_" .. tab.id,
          parent = btn,
          rect = Layout.from_top_right(tab_w, TAB_BAR_H, 4, 4, RED_DOT_SIZE, RED_DOT_SIZE),
          image = Tokens.ASSET.CIRCLE,
          color = Tokens.COLOR.DANGER,
          opacity = Tokens.OPACITY.SOLID,
          z_order = 3,
          visible = false,
          touch = false,
          swallow = false,
        })
      end
    end

    local content_h = Layout.snap4(math.max(240, panel_h - CONTENT_TOP - 8), 240)
    local content_rect = Layout.from_top_left(panel_h, 0, CONTENT_TOP, panel_w, content_h)
    local content = Primitives.container(scope, ctx, {
      name = "UnifiedMenuContent",
      parent = shell.panel,
      rect = content_rect,
      z_order = 1,
    })
    local content_screen_origin = {
      left = (res.x / 2 - panel_w / 2) + (content_rect.x - content_rect.w / 2),
      bottom = (panel_y - panel_h / 2) + (content_rect.y - content_rect.h / 2),
    }

    local active_tab = scope:memo("UnifiedMenuActiveTab", function(ms)
      local tab = ctx.store.menu_tab ~= nil and ms:d(ctx.store.menu_tab) or "backpack"
      return TAB_TITLES[tab] ~= nil and tab or "backpack"
    end)

    scope:effect("UnifiedMenuHeaderSync", function(es)
      local cur = es:d(active_tab)
      local dots = ctx.store.red_dots ~= nil and es:d(ctx.store.red_dots) or nil
      shell.title_label.Text = TAB_TITLES[cur] or "菜单"
      for _, tab in ipairs(TABS) do
        local btn = tab_buttons[tab.id]
        if btn ~= nil then
          Controls.set_button_style(btn, tab.id == cur and "tab_active" or "tab")
        end
        local dot = tab_dots[tab.id]
        if dot ~= nil then
          dot.Visible = type(dots) == "table" and dots[tab.id] == true
        end
      end
    end)

    local function tab_cond(id)
      return scope:memo("UnifiedMenuTabIs:" .. id, function(ms) return ms:d(active_tab) == id end)
    end

    scope:phase("UnifiedTabBackpack", tab_cond("backpack"), function(ps)
      call_service(ctx, "clear_red_dot", "backpack")
      if open_popup ~= nil and type(open_popup.set) == "function" then open_popup:set(nil) end
      if backpack_open ~= nil and type(backpack_open.set) == "function" then backpack_open:set(true) end
      if type(options.on_open_changed) == "function" then options.on_open_changed(true) end
      ps:on_cleanup(function()
        if backpack_open ~= nil and type(backpack_open.set) == "function" then backpack_open:set(false) end
        if type(options.on_open_changed) == "function" then options.on_open_changed(false) end
      end)
      mount_backpack_content(ps, ctx, content, {
        width = panel_w, height = content_h, pad = PAD, top_offset = 8, bottom_pad = 16,
        screen_origin = content_screen_origin,
        resolve_drop_target = resolve_drop_target,
        on_drop_resolver = on_drop_resolver,
        send_action = options.send_action,
        send_item_bar = options.send_item_bar,
        on_use = options.on_use,
      })
    end)

    scope:phase("UnifiedTabCompendium", tab_cond("compendium"), function(ps)
      call_service(ctx, "clear_red_dot", "compendium")
      CompendiumView.mount_content(ps, ctx, content, {
        width = panel_w, height = content_h, pad = PAD, top_offset = 8, bottom_pad = 16,
      })
    end)

    scope:phase("UnifiedTabMall", tab_cond("mall"), function(ps)
      local payload = ctx.store.modal_payload:now()
      local init_sub = type(payload) == "table" and payload.mall_sub_tab or "blindbox"
      mount_mall_tab(ps, ctx, content, panel_w, content_h, init_sub)
    end)

    scope:phase("UnifiedTabSquad", tab_cond("squad"), function(ps)
      SquadView.mount_content(ps, ctx, content, {
        width = panel_w, height = content_h, pad = PAD, top_offset = 8,
        invite_state = options.invite_state,
      })
    end)

    scope:phase("UnifiedTabSettings", tab_cond("settings"), function(ps)
      GuideView.mount_help_content(ps, ctx, content, {
        width = panel_w, height = content_h, pad = PAD, top_offset = 8,
        debug_enabled = options.debug_enabled,
      })
    end)
  end
end

UnifiedMenuView.TABS = TABS
UnifiedMenuView.compute_panel_geometry = compute_panel_geometry

return UnifiedMenuView
