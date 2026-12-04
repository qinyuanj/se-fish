-- Spoke 主 HUD 武器栏/鱼饵栏及其展开浮层视图（ADR-0032 / #297-B3a，归属 L2 client.views）：
-- 武器栏与鱼饵栏常驻底部栏位，展开浮层由 Phase + Dock 管理候选格生命周期；
-- 全屏点击收起层严格使用 Primitives.dismiss_mask（纯 EUILayout）。

local Spoke = require("common.packages.spoke.api")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local PressGesture = require("client.rules.press_gesture")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")
local ItemDetailPopover = require("client.views.item_detail_popover")
local MainHudEquipCandidates = require("client.views.main_hud_equip_candidates")

local State = Spoke.State

local MainHudEquipPopups = {}

local CELL_FONT = Tokens.FONT_SIZE.MICRO
local CELL_PAD = 8
local LONG_PRESS_SEC = 0.35

local COLORS = {
  WHITE = Tokens.COLOR.WHITE,
  NORMAL = Tokens.COLOR.HUD_SLOT,
  PRESS = Tokens.COLOR.HUD_SLOT_PRESS,
  SELECTED = Tokens.COLOR.SELECTED,
  DISABLED = Tokens.COLOR.DISABLED,
}
local make_color = ViewUtil.color

local function cell_label_rect(rect)
  return Layout.inset(rect, CELL_PAD, CELL_PAD, 0)
end

local function cell_text(name, count, width)
  local usable_w = math.max(CELL_FONT, width - CELL_PAD * 2)
  local text = ViewUtil.wrap_text(name, math.max(1, math.floor(usable_w / CELL_FONT)))
  return count ~= nil and (text .. "\n×" .. tostring(count)) or text
end

local function render_cell(btn, lbl, rs, item_state)
  local data = rs:d(item_state)
  if data.rect ~= nil then
    HudWidgets.place(btn, data.rect)
    HudWidgets.place(lbl, cell_label_rect(data.rect))
    lbl.Text = cell_text(data.name, data.count, data.rect.w)
  end
  btn.Visible, btn.TouchEnabled = true, (data.enabled == true)
  btn.ButtonNormalColor = make_color(
    not data.enabled and COLORS.DISABLED or data.selected and COLORS.SELECTED or COLORS.NORMAL
  )
  lbl.Visible = true
end

---@class MainHudEquipPopupsHandle: table<string, any>
---@type MainHudEquipPopupsHandle
local PopupBehavior = {}

---@param self MainHudEquipPopupsHandle
---@param payload table|nil
function PopupBehavior.emit_operate(self, payload)
  local services = type(self.ctx) == "table" and self.ctx.services or nil
  if type(services) ~= "table" then return end
  if type(services.send_hud_operate) == "function" then
    services.send_hud_operate(payload)
    return
  end
  if type(services.send_item_bar) ~= "function" then return end
  self.op_seq = self.op_seq + 1
  local body = { action = "Operate", seq = self.op_seq }
  if type(payload) == "table" then
    for k, v in pairs(payload) do body[k] = v end
  end
  services.send_item_bar(body)
end

---@param self MainHudEquipPopupsHandle
function PopupBehavior.watch_external_popup(self)
  if not self.external_popup then return end
  local open_popup = self.open_popup
  self.s:on_cleanup(function() open_popup:set(nil) end)
end

---@param self MainHudEquipPopupsHandle
---@return number|nil
function PopupBehavior.now_sec(self)
  if type(self.clock_now) ~= "function" then return nil end
  return ViewUtil.read_now(self.clock_now, "MainHudEquipPopups")
end

---@param self MainHudEquipPopupsHandle
---@param kind string
---@return string|nil, number|nil
function PopupBehavior.resolve_bar_detail_item(self, kind)
  return MainHudEquipCandidates.resolve_bar_detail_item(self.ctx.store.item_bar:now(), kind)
end

---@param self MainHudEquipPopupsHandle
---@param kind string
---@param touch any
function PopupBehavior.on_bar_touch_began(self, kind, touch)
  if self.ctx.store.hud_visible:now() == false or self.backpack_open:now() then return end
  if self:resolve_bar_detail_item(kind) == nil then return end
  local now = self:now_sec()
  if now == nil then return end
  local began = ViewUtil.read_touch_xy(touch, "BeganPosition")
  local gesture = PressGesture.new({ long_press_sec = LONG_PRESS_SEC })
  gesture:begin(now, began)
  self.bar_press = { kind = kind, gesture = gesture }
  self.press_active:set(true)
end

---@param self MainHudEquipPopupsHandle
---@param kind string
---@param touch any
function PopupBehavior.on_bar_touch_moved(self, kind, touch)
  local press = self.bar_press
  if press == nil or press.kind ~= kind then return end
  local moved = ViewUtil.read_touch_xy(touch, "MovedPosition") or ViewUtil.read_touch_xy(touch, "Position")
  if moved ~= nil then
    press.gesture:move(moved)
    if press.gesture.canceled then
      self.bar_press = nil
      self.press_active:set(false)
    end
  end
end

---@param self MainHudEquipPopupsHandle
---@param kind string
---@param touch any
function PopupBehavior.on_bar_touch_ended(self, kind, touch)
  local press = self.bar_press
  self.bar_press = nil
  self.press_active:set(false)
  if press == nil or press.kind ~= kind then return end
  if self.ctx.store.hud_visible:now() == false or self.backpack_open:now() then return end
  local now = self:now_sec()
  if now == nil then return end
  local ended = ViewUtil.read_touch_xy(touch, "EndedPosition")
  local result = press.gesture:finish(now, ended)
  if result == "long" and self.detail_kind:now() ~= kind then
    self.long_handled = { kind = kind, valid = true }
    self.open_popup:set(nil)
    self.detail_kind:set(kind)
  end
end

---@param self MainHudEquipPopupsHandle
---@param kind string
function PopupBehavior.on_bar_touch_canceled(self, kind)
  if self.bar_press ~= nil and self.bar_press.kind == kind then
    self.bar_press = nil
    self.press_active:set(false)
  end
end

---@param self MainHudEquipPopupsHandle
function PopupBehavior.tick_bar_press(self)
  local press = self.bar_press
  if press == nil or self.ctx.store.hud_visible:now() == false or self.backpack_open:now() then
    self.bar_press = nil
    self.press_active:set(false)
    return
  end
  local now = self:now_sec()
  if now == nil then return end
  if press.gesture:update(now) then
    local kind = press.kind
    self.bar_press = nil
    self.press_active:set(false)
    self.long_handled = { kind = kind, valid = true }
    self.open_popup:set(nil)
    self.detail_kind:set(kind)
  end
end

---@param self MainHudEquipPopupsHandle
function PopupBehavior.create_equip_bars(self)
  local ctx, s = self.ctx, self.s
  local open_popup, backpack_open = self.open_popup, self.backpack_open
  for _, kind in ipairs({ "Weapon", "Bait" }) do
    local bar_kind = kind
    local r = self.initial_layout.rects[bar_kind .. "Bar"]
    local btn = HudWidgets.button(ctx, s, {
      name = bar_kind .. "Bar", x = r.x, y = r.y, w = r.w, h = r.h,
      normal = COLORS.NORMAL, press = COLORS.PRESS, disabled = COLORS.DISABLED, z_order = Tokens.Z.HUD_CONTENT,
    })
    local lr = cell_label_rect(r)
    local label = HudWidgets.label(ctx, s, {
      name = bar_kind .. "BarLabel", x = lr.x, y = lr.y, w = lr.w, h = lr.h,
      text = "", font_size = CELL_FONT, text_color = make_color(COLORS.WHITE), z_order = Tokens.Z.HUD_ACCENT,
    })
    self.equip_bars[bar_kind] = { button = btn, label = label }
    if btn.OnTouchBegan ~= nil then
      ctx.connect(s, btn.OnTouchBegan, function(touch) self:on_bar_touch_began(bar_kind, touch) end)
    end
    if btn.OnTouchMoved ~= nil then
      ctx.connect(s, btn.OnTouchMoved, function(touch) self:on_bar_touch_moved(bar_kind, touch) end)
    end
    if btn.OnTouchEnded ~= nil then
      ctx.connect(s, btn.OnTouchEnded, function(touch) self:on_bar_touch_ended(bar_kind, touch) end)
    end
    local ok_cancel, cancel_sig = pcall(function() return btn.OnTouchCanceled end) -- 宿主引擎可能未暴露 OnTouchCanceled
    if ok_cancel and cancel_sig ~= nil then
      ctx.connect(s, cancel_sig, function() self:on_bar_touch_canceled(bar_kind) end)
    end
    ctx.connect(s, btn.OnClicked, function()
      local handled = self.long_handled
      if handled ~= nil and handled.kind == bar_kind and handled.valid then
        handled.valid = false
        return
      end
      if ctx.store.hud_visible:now() == false or backpack_open:now() then return end
      self.detail_kind:set(nil)
      open_popup:set(open_popup:now() ~= bar_kind and bar_kind or nil)
    end)
  end
end

---@param self MainHudEquipPopupsHandle
function PopupBehavior.bind_bars_projection(self)
  self.s:effect("EquipBarsProjection", function(es) self:project_bars(es) end)
end

---@param self MainHudEquipPopupsHandle
---@param es table
function PopupBehavior.project_bars(self, es)
  local ctx = self.ctx
  local state = es:d(ctx.store.item_bar)
  local hud_visible = es:d(ctx.store.hud_visible) ~= false
  local layout = es:d(self.layout_sig) or MainHudLayout.from_resolution(self.resolution, ViewUtil.item_bar_slots(state, false))
  local open_kind = es:d(self.open_popup)
  local show_bars = hud_visible and not es:d(self.backpack_open)

  local weapon_bar, bait_bar = self.equip_bars.Weapon, self.equip_bars.Bait
  HudWidgets.place(weapon_bar.button, layout.rects.WeaponBar)
  HudWidgets.place(weapon_bar.label, cell_label_rect(layout.rects.WeaponBar))
  HudWidgets.place(bait_bar.button, layout.rects.BaitBar)
  HudWidgets.place(bait_bar.label, cell_label_rect(layout.rects.BaitBar))

  local weapon = ViewUtil.equipped_weapon(state)
  weapon_bar.label.Text = weapon and cell_text(MainHudEquipCandidates.item_name(weapon), nil, layout.rects.WeaponBar.w) or ""
  local bait_id = type(state) == "table" and state.selectedBait or nil
  bait_bar.label.Text = bait_id
    and cell_text(MainHudEquipCandidates.item_name(bait_id), MainHudEquipCandidates.bait_stock(state, bait_id), layout.rects.BaitBar.w)
    or cell_text("不挂鱼饵", nil, layout.rects.BaitBar.w)

  local elevated = show_bars and open_kind ~= nil
  local btn_z = elevated and Tokens.Z.HUD_POPUP_CONTENT or Tokens.Z.HUD_CONTENT
  local lbl_z = elevated and Tokens.Z.HUD_POPUP_LABEL or Tokens.Z.HUD_ACCENT
  for kind, bar in pairs(self.equip_bars) do
    bar.button.Visible, bar.button.TouchEnabled, bar.button.LocalZOrder = show_bars, show_bars, btn_z
    bar.label.Visible, bar.label.LocalZOrder = show_bars, lbl_z
    bar.button.ButtonNormalColor = make_color((show_bars and open_kind == kind) and COLORS.SELECTED or COLORS.NORMAL)
  end
end

---@param self MainHudEquipPopupsHandle
function PopupBehavior.bind_popup_phase(self)
  local s = self.s
  local popup_active = s:memo("EquipPopupActive", function(ms)
    return ViewUtil.overlay_active(ms, self.ctx.store, self.open_popup, self.backpack_open)
  end)
  s:phase("EquipPopupPhase", popup_active, function(ps) self:mount_popup(ps) end)
  s:phase("EquipPressPhase", self.press_active, function(ps)
    local clock = self.ctx.clock
    if clock and clock.on_frame then
      ps:subscribe(clock.on_frame, function() self:tick_bar_press() end)
    end
  end)
  local detail_active = s:memo("EquipDetailActive", function(ms)
    return ViewUtil.overlay_active(ms, self.ctx.store, self.detail_kind, self.backpack_open)
  end)
  s:phase("EquipDetailPhase", detail_active, function(ps) self:mount_detail_popover(ps) end)
  s:on_cleanup(function()
    self.bar_press, self.long_handled = nil, nil
    self.press_active:set(false)
    self.detail_kind:set(nil)
  end)
end

---@param self MainHudEquipPopupsHandle
---@param ps table
function PopupBehavior.mount_detail_popover(self, ps)
  local kind = self.detail_kind:now()
  local item_id, count = self:resolve_bar_detail_item(kind)
  if item_id == nil then
    self.detail_kind:set(nil)
    return
  end
  local cur_layout = self.layout_sig:now()
    or MainHudLayout.from_resolution(self.resolution, ViewUtil.item_bar_slots(self.ctx.store.item_bar:now(), false))
  local anchor = cur_layout and cur_layout.rects and cur_layout.rects[kind .. "Bar"] or nil
  ItemDetailPopover.mount(ps, self.ctx, {
    anchor_rect = anchor,
    resolution = self.resolution,
    item_id = item_id,
    count = count,
    on_close = function() self.detail_kind:set(nil) end,
  })
end

---@param self MainHudEquipPopupsHandle
---@param ps table
function PopupBehavior.mount_popup(self, ps)
  local ctx = self.ctx
  Primitives.dismiss_mask(ps, ctx, {
    name = "PopupDismiss", width = self.resolution.x, height = self.resolution.y,
    z_order = Tokens.Z.HUD_POPUP_MASK, on_click = function() self.open_popup:set(nil) end,
  })
  local plates = self:create_plates(ps)
  local cell_dock = ps:dock("PopupCells")
  local entries = {}
  ps:on_cleanup(function() entries = {} end)
  ps:effect("PopupCellsSync", function(es) self:sync_popup_cells(es, cell_dock, entries, plates) end)
end

---@param self MainHudEquipPopupsHandle
---@param ps table
---@return table
function PopupBehavior.create_plates(self, ps)
  local plates = {}
  local cur_layout = self.layout_sig:now()
    or MainHudLayout.from_resolution(self.resolution, ViewUtil.item_bar_slots(self.ctx.store.item_bar:now(), false))
  for _, kind in ipairs({ "Weapon", "Bait" }) do
    plates[kind] = Primitives.capsule(ps, self.ctx, {
      name = kind .. "Popup", parent = self.ctx.root_node, rect = cur_layout.rects[kind .. "Bar"],
      opacity = Tokens.OPACITY.HUD_SURFACE, z_order = Tokens.Z.HUD_POPUP_BG, visible = false,
    })
  end
  return plates
end

---@param self MainHudEquipPopupsHandle
---@param es table
---@param cell_dock table
---@param entries table
---@param plates table
function PopupBehavior.sync_popup_cells(self, es, cell_dock, entries, plates)
  local ctx = self.ctx
  local kind = es:d(self.open_popup)
  local state = es:d(ctx.store.item_bar)
  local layout = es:d(self.layout_sig) or MainHudLayout.from_resolution(self.resolution, ViewUtil.item_bar_slots(state, false))
  for _, plate in pairs(plates) do plate.Visible = false end
  if kind == nil then return end
  local list = self:popup_candidates(kind, state)
  local rects = MainHudLayout.popup_cells(layout, kind, #list)
  local seen = self:sync_popup_cells_of_kind(kind, list, rects, cell_dock, entries)
  ViewUtil.drop_stale_keys(entries, seen, cell_dock)
  local plate_rect = MainHudLayout.bounds(rects, Tokens.SPACE.SM)
  if plate_rect ~= nil and plates[kind] ~= nil then
    HudWidgets.place(plates[kind], plate_rect)
    plates[kind].Visible = true
  end
end

---@param self MainHudEquipPopupsHandle
---@param kind string
---@param state any
---@return table
function PopupBehavior.popup_candidates(self, kind, state)
  if state == nil then return {} end
  if kind == "Weapon" then
    return MainHudEquipCandidates.build_weapon_candidates(state, self.send_operate, self.send_action)
  end
  if kind == "Bait" then return MainHudEquipCandidates.build_bait_candidates(state, self.send_action) end
  return {}
end

---@param self MainHudEquipPopupsHandle
---@param kind string
---@param list table
---@param rects table
---@param cell_dock table
---@param entries table
---@return table
function PopupBehavior.sync_popup_cells_of_kind(self, kind, list, rects, cell_dock, entries)
  local seen = {}
  for i, candidate in ipairs(list) do
    local dock_key = kind .. ":" .. tostring(candidate.key)
    local item_data = {
      kind = kind, key = candidate.key, name = candidate.name, count = candidate.count,
      enabled = candidate.enabled, selected = candidate.selected, choose = candidate.choose, rect = rects[i],
    }
    ViewUtil.sync_dock_entry(
      Spoke, cell_dock, entries, seen, dock_key,
      "PopupCell:" .. dock_key, "PopupCellNode:" .. dock_key, item_data,
      function(cs, item_state) self:mount_cell(cs, dock_key, item_state) end
    )
  end
  return seen
end

---@param self MainHudEquipPopupsHandle
---@param cs table
---@param dock_key string
---@param item_state table
function PopupBehavior.mount_cell(self, cs, dock_key, item_state)
  local ctx = self.ctx
  local init_data = item_state:now()
  local btn = HudWidgets.button(ctx, cs, {
    name = init_data.kind .. "PopupCell_" .. tostring(init_data.key),
    x = 0, y = 0, w = 80, h = 80,
    normal = COLORS.NORMAL, press = COLORS.PRESS, disabled = COLORS.DISABLED, z_order = Tokens.Z.HUD_POPUP_CONTENT,
  })
  local lbl = HudWidgets.label(ctx, cs, {
    name = init_data.kind .. "PopupLabel_" .. tostring(init_data.key),
    x = 0, y = 0, w = 80 - CELL_PAD * 2, h = 80 - CELL_PAD * 2,
    text = "", font_size = CELL_FONT, text_color = make_color(COLORS.WHITE), z_order = Tokens.Z.HUD_POPUP_LABEL,
  })
  ctx.connect(cs, btn.OnClicked, function() self:choose_cell(item_state) end)
  cs:effect("PopupCellRender:" .. dock_key, function(rs) render_cell(btn, lbl, rs, item_state) end)
end

---@param self MainHudEquipPopupsHandle
---@param item_state table
function PopupBehavior.choose_cell(self, item_state)
  local latest = item_state:now()
  if self.open_popup:now() ~= latest.kind or not latest.enabled then return end
  if type(latest.choose) == "function" then latest.choose() end
  self.open_popup:set(nil)
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table
---@param resolution table|nil
---@return MainHudEquipPopupsHandle
local function new_view(s, ctx, options, resolution)
  local clock_now = nil
  if type(options.now_sec) == "function" then
    clock_now = options.now_sec
  elseif type(ctx) == "table" then
    if type(ctx.services) == "table" and type(ctx.services.now) == "function" then
      clock_now = ctx.services.now
    elseif type(ctx.clock) == "table" and type(ctx.clock.now) == "function" then
      clock_now = ctx.clock.now
    end
  end
  ---@type MainHudEquipPopupsHandle
  local view = {
    s = s, ctx = ctx, options = options, resolution = resolution, op_seq = 0, clock_now = clock_now,
    open_popup = options.open_popup or State.new("MainHudEquipPopups.open_popup", nil),
    external_popup = options.open_popup ~= nil,
    backpack_open = options.backpack_open or State.new("MainHudEquipPopups.backpack_open", false),
    detail_kind = State.new("MainHudEquipPopups.detail_kind", nil),
    press_active = State.new("MainHudEquipPopups.press_active", false),
    bar_press = nil, long_handled = nil,
    equip_bars = {},
  }
  ViewUtil.merge_methods(view, PopupBehavior)
  view.send_action = options.send_action or function(action, value)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) == "table" and type(services.send_item_bar) == "function" then
      if action == "EquipWeapon" then
        services.send_item_bar({ action = "EquipWeapon", weapon = value })
      else
        services.send_item_bar({ action = action, value = value })
      end
    end
  end
  view.send_operate = options.send_operate or function(payload) view:emit_operate(payload) end
  view.layout_sig = options.layout or s:memo("EquipPopupsLayout", function(ms)
    return MainHudLayout.from_resolution(resolution, ViewUtil.item_bar_slots(ms:d(ctx.store.item_bar), false))
  end)
  view:watch_external_popup()
  view.initial_layout = (options.layout ~= nil and options.layout:now())
    or MainHudLayout.from_resolution(resolution, ViewUtil.item_bar_slots(ctx.store.item_bar:now(), false))
  return view
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table|nil
function MainHudEquipPopups.mount(s, ctx, options)
  options = options or {}
  local resolution = ViewUtil.get_resolution(ctx, options); if resolution == nil and options.layout == nil then return end
  local view = new_view(s, ctx, options, resolution)
  view:create_equip_bars()
  view:bind_bars_projection()
  view:bind_popup_phase()
end

function MainHudEquipPopups.spec(options)
  return ViewUtil.hud_spec("MainHudEquipPopups", MainHudEquipPopups.mount, options)
end

return MainHudEquipPopups
