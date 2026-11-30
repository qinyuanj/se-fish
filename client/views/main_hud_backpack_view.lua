-- Spoke 主 HUD 背包入口与背包面板视图（ADR-0032 / #297-B3c，归属 L2 client.views）：
-- 常驻入口 BtnBackpack 实时显示「背包 N 格」，展开态 BackpackPanel 由 Phase + Dock 管理生命周期。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")
local MainHudBackpackPanel = require("client.views.main_hud_backpack_panel")

local State = Spoke.State

local MainHudBackpackView = {}

local COLORS = MainHudBackpackPanel.COLORS
local make_color = ViewUtil.color
local LABEL_INSET_X, LABEL_INSET_Y = 12, 8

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
function BackpackBehavior.create_entry_nodes(self)
  local ctx, s = self.ctx, self.s
  local entry_rect = self.initial_layout.rects.backpack_button
  local label_rect = Layout.inset(entry_rect, LABEL_INSET_X, LABEL_INSET_Y, 2)
  self.btn_backpack = HudWidgets.button(ctx, s, {
    name = "BtnBackpack", x = entry_rect.x, y = entry_rect.y, w = entry_rect.w, h = entry_rect.h,
    image = Tokens.ASSET.BTN_PILL_BLUE, press_image = Tokens.ASSET.BTN_PILL_BLUE_PRESS,
    disable_image = Tokens.ASSET.BTN_DISABLED, normal = Tokens.COLOR.TINT_WHITE,
    press = Tokens.COLOR.BLUE_PRESS, disabled = COLORS.DISABLED, z_order = Tokens.Z.HUD_CONTENT,
  })
  self.label_backpack = HudWidgets.label(ctx, s, {
    name = "LabelBackpack", x = label_rect.x, y = label_rect.y, w = label_rect.w, h = label_rect.h,
    text = "背包", font_size = Tokens.FONT_SIZE.CAPTION, bold = true, outline = true,
    text_color = make_color(COLORS.WHITE), z_order = Tokens.Z.HUD_ACCENT,
  })
end

---@param self MainHudBackpackHandle
function BackpackBehavior.bind_entry_click(self)
  self.ctx.connect(self.s, self.btn_backpack.OnClicked, function()
    if self.ctx.store.hud_visible:now() == false then return end
    self:set_backpack_open(not self.backpack_open:now())
  end)
end

---@param self MainHudBackpackHandle
---@param es table
function BackpackBehavior.project_entry(self, es)
  local store = self.ctx.store
  local state = es:d(store.item_bar)
  local hud_visible = es:d(store.hud_visible) ~= false
  local layout = es:d(self.layout_sig) or MainHudLayout.from_resolution(self.resolution, ViewUtil.item_bar_slots(state, true))
  local is_open = es:d(self.backpack_open) == true
  local highlighted = hud_visible and is_open
  local button_z = highlighted and Tokens.Z.BACKPACK_CONTENT or Tokens.Z.HUD_CONTENT
  local label_z = highlighted and Tokens.Z.BACKPACK_LABEL or Tokens.Z.HUD_ACCENT

  HudWidgets.place(self.btn_backpack, layout.rects.backpack_button)
  HudWidgets.place(self.label_backpack, Layout.inset(layout.rects.backpack_button, LABEL_INSET_X, LABEL_INSET_Y, 2))
  self.btn_backpack.Visible, self.btn_backpack.TouchEnabled = hud_visible, hud_visible
  self.label_backpack.Visible = hud_visible
  self.btn_backpack.LocalZOrder, self.label_backpack.LocalZOrder = button_z, label_z
  self.btn_backpack.ButtonNormalColor = make_color(highlighted and COLORS.SELECTED or Tokens.COLOR.TINT_WHITE)
  self.label_backpack.Text = (type(state) == "table" and Number.is_finite_number(state.backpackCount))
    and ("背包 " .. tostring(math.floor(state.backpackCount)) .. " 格") or "背包"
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
  local panel_handle = MainHudBackpackPanel.new(self, ps, Spoke)
  panel_handle:create_nodes()
  ps:on_cleanup(function() panel_handle:release() end)
  ps:effect("BackpackPanelSync", function(es) panel_handle:sync(es) end)
end

---@param self MainHudBackpackHandle
function BackpackBehavior.bind_effects(self)
  local s = self.s
  s:effect("BackpackEntryProjection", function(es) self:project_entry(es) end)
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
  view.send_action = options.send_action or function(action, value)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) == "table" and type(services.send_item_bar) == "function" then
      services.send_item_bar({ action = action, value = value })
    end
  end
  view.layout_sig = options.layout or s:memo("BackpackLayout", function(ms)
    return MainHudLayout.from_resolution(resolution, ViewUtil.item_bar_slots(ms:d(ctx.store.item_bar), true))
  end)
  view.initial_layout = (options.layout ~= nil and options.layout:now())
    or MainHudLayout.from_resolution(resolution, ViewUtil.item_bar_slots(ctx.store.item_bar:now(), true))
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
  view:create_entry_nodes()
  view:bind_entry_click()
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
