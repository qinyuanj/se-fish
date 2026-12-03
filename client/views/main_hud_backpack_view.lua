-- Spoke 主 HUD 背包面板视图（ADR-0032 / #297-B3c，归属 L2 client.views）：
-- 底部快捷栏的「背包 N 格」常驻入口已下线（省出宽度给快捷栏格子，入口统一归右上角菜单）；
-- 保留 backpack_open Phase、跨容器 drop_resolvers 协调与独立两栏背包弹窗挂载。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.game_cfg")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local MainHudBackpackPanel = require("client.views.main_hud_backpack_panel")

local State = Spoke.State

local MainHudBackpackView = {}

local PANEL_PAD = Tokens.SPACE.LG
local HEADER_H, CLOSE_W, CLOSE_H = 48, 68, 64
local COLORS = MainHudBackpackPanel.COLORS
local make_color = ViewUtil.color

---@class MainHudBackpackHandle: table<string, any>
---@type MainHudBackpackHandle
local BackpackBehavior = {}

---@param self MainHudBackpackHandle
---@param pos any
---@return table|nil
function BackpackBehavior.resolve_own_slot(self, pos)
  if pos == nil or self.ctx.store.hud_visible:now() == false or self.backpack_open:now() ~= true then
    return nil
  end
  return ViewUtil.slot_hit(pos, self.active_slot_rects, GameCfg.Items.ContainerId.Backpack)
end

BackpackBehavior.slot_at_position = ViewUtil.slot_at_position
BackpackBehavior.register_drop_resolver = ViewUtil.register_drop_resolver

---@param self MainHudBackpackHandle
---@param flag boolean
function BackpackBehavior.set_backpack_open(self, flag)
  local next_open = flag == true
  self.selected_slot:set(nil)
  if next_open and self.open_popup ~= nil and type(self.open_popup.set) == "function" then
    self.open_popup:set(nil)
  end
  self.backpack_open:set(next_open)
end

---@param self MainHudBackpackHandle
function BackpackBehavior.release(self)
  ViewUtil.revoke_drop_resolver(self)
  self.active_slot_rects = {}
  if self.external_open then self.backpack_open:set(false) end
end

---@param self MainHudBackpackHandle
---@param es table
function BackpackBehavior.sync_occlusion(self, es)
  local is_open = es:d(self.backpack_open) == true
  if is_open and self.open_popup ~= nil and type(self.open_popup.set) == "function" then
    self.open_popup:set(nil)
  end
  if type(self.on_open_changed) == "function" then self.on_open_changed(is_open) end
end

---@param self MainHudBackpackHandle
---@param ms table
---@return boolean
function BackpackBehavior.panel_visible(self, ms)
  return ms:d(self.ctx.store.hud_visible) ~= false and ms:d(self.backpack_open) == true
end

---@param self MainHudBackpackHandle
---@param ps table
function BackpackBehavior.mount_panel(self, ps)
  local ctx = self.ctx
  local cur_layout = self.layout_sig:now()
    or MainHudLayout.from_resolution(self.resolution, ViewUtil.item_bar_slots(ctx.store.item_bar:now(), true))
  local p_rect = cur_layout.panels.BackpackPanel
  local res = self.resolution or Primitives.resolution(ctx) or { x = 1920, y = 1080 }
  Primitives.modal_backdrop(ps, ctx, {
    name = "BackpackBackdrop", width = res.x, height = res.y, z_order = Tokens.Z.BACKPACK_MASK,
    on_dismiss = function() self:set_backpack_open(false) end,
  })
  local panel = Primitives.image(ps, ctx, {
    name = "BackpackPanel", parent = ctx.root_node, rect = p_rect,
    image = Tokens.ASSET.MODAL_MEDIUM, color = COLORS.PANEL_BG, opacity = Tokens.OPACITY.SOLID,
    z_order = Tokens.Z.BACKPACK_PANEL, touch = true, swallow = true,
  })
  panel.Color = make_color(COLORS.PANEL_BG)
  Primitives.tween_fade_in(panel, Tokens.OPACITY.SOLID, Tokens.ANIM.NORMAL)
  local close_r = Layout.from_top_right(p_rect.w, p_rect.h, PANEL_PAD, 8, CLOSE_W, CLOSE_H)
  local title_w = Layout.snap4(p_rect.w - PANEL_PAD * 2 - CLOSE_W - PANEL_PAD, 160)
  Primitives.label(ps, ctx, {
    name = "BackpackTitle", parent = panel, rect = Layout.from_top_left(p_rect.h, PANEL_PAD, 16, title_w, HEADER_H),
    text = "背包", font_size = Tokens.FONT_SIZE.SUBTITLE, bold = true,
    color = COLORS.TEXT_DARK, outline = false, align_x = 0, align_y = 1, z_order = 2,
  })
  Controls.button(ps, ctx, {
    name = "BtnBackpackClose", parent = panel, rect = close_r, variant = "close", z_order = 3,
    on_click = function() self:set_backpack_open(false) end,
  })
  local content_top = 76
  local content_rect = Layout.from_top_left(p_rect.h, PANEL_PAD, content_top, p_rect.w - PANEL_PAD * 2, math.max(240.0, p_rect.h - content_top - PANEL_PAD))
  MainHudBackpackPanel.mount_content(ps, ctx, panel, content_rect, {
    send_action = self.options and self.options.send_action or nil, send_item_bar = self.send_item_bar,
    resolve_drop_target = self.resolve_drop_target, selected_slot = self.selected_slot,
    active_slot_rects = self.active_slot_rects, z_base = 2,
    screen_origin = { left = p_rect.x - p_rect.w / 2, bottom = p_rect.y - p_rect.h / 2 },
  })
end

---@param self MainHudBackpackHandle
function BackpackBehavior.bind_effects(self)
  local s = self.s
  s:effect("BackpackOcclusionSync", function(es) self:sync_occlusion(es) end)
  local panel_active = s:memo("BackpackPanelActive", function(ms) return self:panel_visible(ms) end)
  s:phase("BackpackPanelPhase", panel_active, function(ps) self:mount_panel(ps) end)
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table
---@param resolution table|nil
---@return MainHudBackpackHandle
local function new_view(s, ctx, options, resolution)
  ---@type MainHudBackpackHandle
  local view = {
    s = s, ctx = ctx, options = options, resolution = resolution,
    backpack_open = options.backpack_open or State.new("MainHudBackpackView.backpack_open", false),
    external_open = options.backpack_open ~= nil,
    open_popup = options.open_popup, on_open_changed = options.on_open_changed,
    resolve_drop_target = options.resolve_drop_target, on_drop_resolver = options.on_drop_resolver,
    selected_slot = State.new("MainHudBackpackView.selected_slot", nil),
    active_slot_rects = {},
  }
  ViewUtil.merge_methods(view, BackpackBehavior)
  view.send_item_bar = options.send_item_bar or function(payload)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) == "table" and type(services.send_item_bar) == "function" then
      services.send_item_bar(payload)
      return
    end
    if type(options.send_action) == "function" then
      options.send_action(payload.action, payload.value ~= nil and payload.value or payload)
    end
  end
  view.send_action = options.send_action or function(action, value)
    if action == "MoveSlot" and type(value) == "table" then
      view.send_item_bar({
        action = "MoveSlot",
        from = value.from,
        index = value.index,
        target = value.target,
        slot = value.slot,
      })
      return
    end
    view.send_item_bar({ action = action, value = value })
  end
  view.layout_sig = options.layout or s:memo("BackpackLayout", function(ms)
    return MainHudLayout.from_resolution(resolution, ViewUtil.item_bar_slots(ms:d(ctx.store.item_bar), true))
  end)
  view.resolve_own_slot_fn = function(pos) return view:resolve_own_slot(pos) end
  return view
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table|nil
function MainHudBackpackView.mount(s, ctx, options)
  options = options or {}
  local resolution = ViewUtil.get_resolution(ctx, options); if resolution == nil and options.layout == nil then return end
  local view = new_view(s, ctx, options, resolution)
  view:register_drop_resolver()
  s:on_cleanup(function() view:release() end)
  view:bind_effects()
  return {
    backpack_open = view.backpack_open,
    selected_slot = view.selected_slot,
    resolve_slot_at = view.resolve_own_slot_fn,
  }
end

function MainHudBackpackView.spec(options)
  return ViewUtil.hud_spec("MainHudBackpack", MainHudBackpackView.mount, options)
end

return MainHudBackpackView
