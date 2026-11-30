-- Spoke 主 HUD 右上角 2A 单一紧凑菜单入口与浮层视图（归属 L2 client.views）：
-- 挂载于 RootView 常驻 HUD 槽位，在 MainHudLayout rects.MenuEntry 放单个「菜单」按钮 BtnMenuEntry；
-- 点击切换展开浮层（由 Spoke.State + Phase 驱动）：全屏纯 EUILayout 收起层 + MainHudLayout.menu_items 排布紧凑胶囊浮层；
-- 收纳图鉴、盲盒、地图商店，GameCfg.Debug.Enabled == true 时追加 GM 调试；
-- 点击任一项立即收起菜单再打开目标弹窗；hud_visible == false 或有 modal 打开时自动收起浮层。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.game_cfg")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State

local HudMenuView = {}

local function call_service(ctx, name, ...)
  local services = type(ctx) == "table" and ctx.services or nil
  local fn = type(services) == "table" and services[name] or nil
  if type(fn) == "function" then
    fn(...)
  end
end

local function build_menu_entries(ctx, debug_enabled)
  local entries = {
    {
      name = "BtnMenuCompendium",
      text = "图鉴",
      action = function()
        call_service(ctx, "open_modal", "compendium")
        call_service(ctx, "request_compendium")
      end,
    },
    {
      name = "BtnMenuBlindbox",
      text = "盲盒",
      action = function()
        call_service(ctx, "open_modal", "blindbox")
        call_service(ctx, "request_blindbox_state")
      end,
    },
    {
      name = "BtnMenuPlatformShop",
      text = "地图商店",
      action = function()
        call_service(ctx, "open_platform_shop")
      end,
    },
  }
  if debug_enabled then
    entries[#entries + 1] = {
      name = "BtnMenuGM",
      text = "GM 调试",
      action = function()
        call_service(ctx, "open_modal", "gm")
      end,
    }
  end
  return entries
end

--- 点击「菜单」入口：主 HUD 隐藏或已有模态弹窗时不展开，否则切换展开态。
---@param ctx table
---@param menu_open table Spoke.State
local function toggle_menu_open(ctx, menu_open)
  if ctx.store.hud_visible:now() == false or ctx.store.active_modal:now() ~= nil then
    return
  end
  menu_open:set(not menu_open:now())
end

--- 入口按钮的显示 / 可点状态跟随主 HUD 与模态弹窗。
---@param entry_btn table
---@param entry_label table|nil
---@param hud_visible boolean
---@param active_modal any
local function sync_entry_state(entry_btn, entry_label, hud_visible, active_modal)
  entry_btn.Visible = hud_visible
  entry_btn.TouchEnabled = hud_visible and active_modal == nil
  if entry_label ~= nil then
    entry_label.Visible = hud_visible
  end
end

--- 主 HUD 隐藏或任意模态弹窗打开且菜单正展开时，需要自动收起。
---@param hud_visible boolean
---@param active_modal any
---@param open_now boolean
---@return boolean
local function should_auto_close(hud_visible, active_modal, open_now)
  return (not hud_visible or active_modal ~= nil) and open_now == true
end

--- 展开态的入口按钮压过 HUD 内容层，收起态回到内容层。
---@param hud_visible boolean
---@param open_now boolean
---@return number
local function popup_z_order(hud_visible, open_now)
  if hud_visible and open_now then
    return Tokens.Z.HUD_POPUP_CONTENT
  end
  return Tokens.Z.HUD_CONTENT
end

--- GM 项开关：注入值优先，未注入时跟随 GameCfg.Debug.Enabled。
---@param options table
---@return boolean
local function resolve_debug_enabled(options)
  if options.debug_enabled ~= nil then
    return options.debug_enabled == true
  end
  return GameCfg.Debug ~= nil and GameCfg.Debug.Enabled == true
end

--- 活跃判据：主 HUD 可见、无模态弹窗且菜单展开。
---@param ctx table
---@param ms table MemoScope
---@param menu_open table Spoke.State
---@return boolean
local function drawer_active_now(ctx, ms, menu_open)
  if ms:d(ctx.store.hud_visible) == false then
    return false
  end
  if ms:d(ctx.store.active_modal) ~= nil then
    return false
  end
  return ms:d(menu_open) == true
end

--- 逐个摆入口按钮：没有排布位（菜单项多于可用格）的项跳过。
---@param ps table PhaseScope
---@param ctx table
---@param items table 菜单项列表
---@param item_rects table 每项屏幕中心矩形
---@param menu_open table Spoke.State
local function mount_menu_items(ps, ctx, items, item_rects, menu_open)
  for index, item in ipairs(items) do
    local item_rect = item_rects[index]
    if item_rect ~= nil then
      local action = item.action
      Controls.button(ps, ctx, {
        name = item.name,
        parent = ctx.root_node,
        rect = item_rect,
        text = item.text,
        variant = "hud",
        font_size = Tokens.FONT_SIZE.BODY,
        bold = true,
        z_order = Tokens.Z.HUD_POPUP_CONTENT,
        on_click = function()
          menu_open:set(false)
          action()
        end,
      })
    end
  end
end

--- 展开态浮层：收起层 + 面板 + 入口按钮，全部由 phase 作用域托管。
---@param ps table PhaseScope
---@param ctx table
---@param layout table MainHudLayout.compute 结果
---@param resolution table { x, y }
---@param options table
---@param menu_open table Spoke.State
local function mount_drawer(ps, ctx, layout, resolution, options, menu_open)
  local items = build_menu_entries(ctx, resolve_debug_enabled(options))
  local drawer_rect, item_rects = MainHudLayout.menu_items(layout, #items)
  if drawer_rect == nil then
    return
  end

  Primitives.dismiss_mask(ps, ctx, {
    name = "HudMenuDismiss",
    width = resolution.x,
    height = resolution.y,
    z_order = Tokens.Z.HUD_POPUP_MASK,
    on_click = function()
      menu_open:set(false)
    end,
  })

  local drawer = Primitives.hud_panel(ps, ctx, {
    name = "MenuDrawerPanel",
    parent = ctx.root_node,
    rect = drawer_rect,
    opacity = Tokens.OPACITY.HUD_SURFACE,
    z_order = Tokens.Z.HUD_POPUP_BG,
    touch = true,
    swallow = true,
  })
  Primitives.tween_fade_in(drawer, Tokens.OPACITY.HUD_SURFACE, Tokens.ANIM.FAST)

  mount_menu_items(ps, ctx, items, item_rects, menu_open)
end

--- 挂载右上角单一「菜单」入口按钮与展开态浮层（Spoke.State + Phase）。
---@param s table EffectBuilder
---@param ctx table RootView 上下文 { root_node, store, services, create_node, connect }
---@param options table|nil { get_resolution?, debug_enabled? }
function HudMenuView.mount(s, ctx, options)
  options = options or {}
  local resolution = ViewUtil.get_resolution(ctx, options)
  if resolution == nil then
    return
  end
  local layout = MainHudLayout.compute({
    width = resolution.x,
    height = resolution.y,
    itemBarSlots = GameCfg.Items.ItemBarSlots,
  })
  local entry_rect = layout.rects.MenuEntry
  if entry_rect == nil then
    return
  end

  local menu_open = State.new("HudMenuView.menu_open", false)

  local entry_btn, entry_label = Controls.button(s, ctx, {
    name = "BtnMenuEntry",
    parent = ctx.root_node,
    rect = entry_rect,
    text = "菜单",
    variant = "hud",
    font_size = Tokens.FONT_SIZE.BODY,
    bold = true,
    z_order = Tokens.Z.HUD_CONTENT,
    on_click = function()
      toggle_menu_open(ctx, menu_open)
    end,
  })
  entry_btn.Opacity = Tokens.OPACITY.HUD_SURFACE

  -- 主 HUD 隐藏或任意模态弹窗打开时自动收起菜单，避免关窗后残留弹开。
  s:effect("HudMenuAutoClose", function(es)
    local hud_visible = es:d(ctx.store.hud_visible) ~= false
    local active_modal = es:d(ctx.store.active_modal)
    local open_now = es:d(menu_open) == true

    sync_entry_state(entry_btn, entry_label, hud_visible, active_modal)
    if should_auto_close(hud_visible, active_modal, open_now) then
      menu_open:set(false)
      return
    end
    entry_btn.LocalZOrder = popup_z_order(hud_visible, open_now)
  end)

  local drawer_active = s:memo("HudMenuDrawerActive", function(ms)
    return drawer_active_now(ctx, ms, menu_open)
  end)

  s:phase("HudMenuDrawerPhase", drawer_active, function(ps)
    mount_drawer(ps, ctx, layout, resolution, options, menu_open)
  end)
end

--- 返回可供 RootView.mount({ hud = { ... } }) 直接注册的 HUD spec。
---@param options table|nil { get_resolution?, debug_enabled? }
---@return table spec
function HudMenuView.spec(options)
  return ViewUtil.hud_spec("HudMenu", HudMenuView.mount, options)
end

return HudMenuView
