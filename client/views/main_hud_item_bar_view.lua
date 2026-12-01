-- Spoke 主 HUD 底部道具栏视图（ADR-0032 / #297-B3b2，归属 L2 client.views）：
-- 挂载于 RootView 常驻 HUD 槽位，订阅只读 ClientStore.item_bar；
-- 通过 Dock 增量管理 ItemBarSlot1..N，支持点击选槽、拖拽换格与爆炸物点按/长按投掷手势。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local PressGesture = require("client.press_gesture")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")
local MainHudItemBarAim = require("client.views.main_hud_item_bar_aim")

local State = Spoke.State

local MainHudItemBarView = {}

local DRAG_THRESHOLD_PX = 10

local COLORS = {
  WHITE = Tokens.COLOR.WHITE,
  AMOUNT = Tokens.COLOR.TEXT_GOLD,
  NORMAL = Tokens.COLOR.HUD_SLOT,
  PRESS = Tokens.COLOR.HUD_SLOT_PRESS,
  SELECTED = Tokens.COLOR.SELECTED,
  DISABLED = Tokens.COLOR.DISABLED,
}
local make_color = ViewUtil.color

local function clamp_slot_count(state)
  local items = GameCfg.Items
  local raw = (type(state) == "table" and Number.is_finite_number(state.slotCount))
    and math.floor(state.slotCount) or items.InitialItemBarSlots
  return math.max(items.InitialItemBarSlots, math.min(items.ItemBarSlots, raw))
end

local function place_slot(nodes, cell)
  local x, y, w, h = cell.x, cell.y, cell.w, cell.h
  Layout.apply(nodes.background, cell)
  Layout.apply(nodes.icon, Layout.rect(x, y + Layout.snap4(h * 0.1), Layout.snap4(w * 0.6, 16), Layout.snap4(h * 0.6, 16)))
  Layout.apply(nodes.label, Layout.rect(x, y - Layout.snap4(h * 0.32), Layout.snap4(w - 12, 24), Layout.snap4(h * 0.3, 16)))
  Layout.apply(nodes.count, Layout.rect(x + Layout.snap4(w * 0.3), y + Layout.snap4(h * 0.3), Layout.snap4(w * 0.35, 16), Layout.snap4(h * 0.3, 16)))
end

---@class MainHudItemBarHandle: table<string, any>
---@type MainHudItemBarHandle
local SlotBehavior = {}

---@param self MainHudItemBarHandle
---@return number|nil
function SlotBehavior.now_sec(self)
  return ViewUtil.read_now(self.clock_now, "MainHudItemBarView")
end

---@param self MainHudItemBarHandle
---@param pos any
---@return table|nil
function SlotBehavior.resolve_own_slot(self, pos)
  if pos == nil or self.ctx.store.hud_visible:now() == false then return nil end
  return ViewUtil.slot_hit(pos, self.slot_rects, GameCfg.Items.ContainerId.ItemBar)
end

SlotBehavior.slot_at_position = ViewUtil.slot_at_position
SlotBehavior.register_drop_resolver = ViewUtil.register_drop_resolver

---@param self MainHudItemBarHandle
---@param cs table
---@param init_cell table
---@param index number
---@return table nodes { background, icon, label, count }
function SlotBehavior.create_slot_nodes(self, cs, init_cell, index)
  local ctx = self.ctx
  local background = HudWidgets.button(ctx, cs, {
    name = "ItemBarSlot" .. tostring(index),
    x = init_cell.x, y = init_cell.y, w = init_cell.w, h = init_cell.h,
    normal = COLORS.NORMAL, press = COLORS.PRESS, disabled = COLORS.DISABLED, z_order = Tokens.Z.HUD_CONTENT,
  })
  local icon = HudWidgets.passive(ctx.create_node(cs, "EUIImage", {
    Name = "ItemBarIcon" .. tostring(index),
    Position = Tokens.vec2(init_cell.x, init_cell.y),
    Size = Tokens.vec2(Layout.snap4(init_cell.w * 0.6, 16), Layout.snap4(init_cell.h * 0.6, 16)),
  }))
  icon.LocalZOrder, icon.Visible = Tokens.Z.HUD_ACCENT, false
  local label = HudWidgets.label(ctx, cs, {
    name = "ItemBarLabel" .. tostring(index),
    x = init_cell.x, y = init_cell.y, w = Layout.snap4(init_cell.w - 12, 24), h = Layout.snap4(init_cell.h * 0.3, 16),
    text = "", font_size = Tokens.FONT_SIZE.MICRO, text_color = make_color(COLORS.WHITE), z_order = Tokens.Z.HUD_ACCENT + 2,
  })
  label.Visible = false
  local count = HudWidgets.label(ctx, cs, {
    name = "ItemBarAmount" .. tostring(index),
    x = init_cell.x, y = init_cell.y, w = Layout.snap4(init_cell.w * 0.35, 16), h = Layout.snap4(init_cell.h * 0.3, 16),
    text = "", font_size = Tokens.FONT_SIZE.CAPTION, text_color = make_color(COLORS.AMOUNT), z_order = Tokens.Z.HUD_ACCENT + 2,
  })
  count.Visible = false
  return { background = background, icon = icon, label = label, count = count }
end

---@param self MainHudItemBarHandle
---@param touch any
---@param slot_index number
function SlotBehavior.on_slot_touch_began(self, touch, slot_index)
  if self.ctx.store.hud_visible:now() == false then return end
  local began = ViewUtil.read_touch_xy(touch, "BeganPosition")
  self.drag_source = { container = GameCfg.Items.ContainerId.ItemBar, index = slot_index, began = began }
  local now = self:now_sec(); if now == nil then return end
  local gesture = PressGesture.new({ long_press_sec = GameCfg.Ability.Throw.LongPressSec })
  gesture:begin(now, began)
  self.slot_press = { index = slot_index, gesture = gesture, pos = began, moved_pos = nil, aiming = false }
  if self:is_explosive_slot(slot_index) then self.press_active:set(true) end
end

---@param self MainHudItemBarHandle
---@param touch any
---@param slot_index number
function SlotBehavior.on_slot_touch_moved(self, touch, slot_index)
  if self.ctx.store.hud_visible:now() == false then return end
  local moved = ViewUtil.read_touch_xy(touch, "MovedPosition") or ViewUtil.read_touch_xy(touch, "Position")
  self:handle_press_move(slot_index, moved)
end

---@param self MainHudItemBarHandle
---@param source table|nil
---@param slot_index number
---@param ended any
function SlotBehavior.apply_drag_drop(self, source, slot_index, ended)
  if ended == nil or source == nil or source.began == nil
      or source.container ~= GameCfg.Items.ContainerId.ItemBar or source.index ~= slot_index then
    return
  end
  if math.abs(ended.x - source.began.x) < DRAG_THRESHOLD_PX
      and math.abs(ended.y - source.began.y) < DRAG_THRESHOLD_PX then
    return
  end
  local target = self:slot_at_position(ended)
  if target == nil or (target.container == source.container and target.index == source.index) then return end
  self.send_action("MoveSlot", {
    from = source.container, index = source.index, target = target.container, slot = target.index,
  })
end

---@param self MainHudItemBarHandle
---@param touch any
---@param slot_index number
function SlotBehavior.on_slot_touch_ended(self, touch, slot_index)
  local ended = ViewUtil.read_touch_xy(touch, "EndedPosition")
  local source = self.drag_source
  self.drag_source = nil
  self.press_active:set(false)
  if self.ctx.store.hud_visible:now() == false then
    self.slot_press = nil
    self.aim_slot:set(nil)
    self.aim_target:set(nil)
    return
  end
  if self:finish_aim_throw(slot_index, ended) then return end
  self:apply_drag_drop(source, slot_index, ended)
  self:apply_press_gesture(slot_index, ended)
end

---@param self MainHudItemBarHandle
---@param slot_index number
function SlotBehavior.on_slot_touch_canceled(self, slot_index)
  if self.drag_source ~= nil and self.drag_source.index == slot_index then
    self.drag_source = nil
  end
  if self.slot_press ~= nil and self.slot_press.index == slot_index then
    self.slot_press = nil
  end
  if self.press_active:now() then self.press_active:set(false) end
  if self.aim_slot:now() ~= nil then self.aim_slot:set(nil) end
  if self.aim_target:now() ~= nil then self.aim_target:set(nil) end
end

---@param self MainHudItemBarHandle
---@param slot_index number
function SlotBehavior.on_slot_clicked(self, slot_index)
  if self.ctx.store.hud_visible:now() == false or self:consume_throw_click(slot_index) then return end
  self.send_action("SelectSlot", slot_index)
end

local function render_slot(nodes, rs, item_state)
  local data = rs:d(item_state)
  if data.cell ~= nil then place_slot(nodes, data.cell) end
  local show = data.visible == true
  local show_item = show and data.has_item == true
  local elevated = data.backpack_open == true
  local bg_z = elevated and Tokens.Z.BACKPACK_CONTENT or Tokens.Z.HUD_CONTENT
  local icon_z = elevated and (Tokens.Z.BACKPACK_CONTENT + 2) or Tokens.Z.HUD_ACCENT
  local text_z = elevated and Tokens.Z.BACKPACK_LABEL or (Tokens.Z.HUD_ACCENT + 2)
  nodes.background.LocalZOrder, nodes.icon.LocalZOrder = bg_z, icon_z
  nodes.label.LocalZOrder, nodes.count.LocalZOrder = text_z, text_z
  nodes.background.Visible, nodes.background.TouchEnabled = show, show
  nodes.background.ButtonNormalColor = make_color(data.selected and COLORS.SELECTED or COLORS.NORMAL)
  nodes.icon.Visible = show_item
  if show_item then
    if data.icon ~= nil then nodes.icon.Image = data.icon end
    if type(data.icon_color) == "table" then nodes.icon.Color = make_color(data.icon_color) end
  end
  nodes.label.Text, nodes.label.Visible = data.label or "", show_item
  nodes.count.Text, nodes.count.Visible = data.count_text or "", show_item
end

---@param self MainHudItemBarHandle
---@param cs table
---@param dock_key string
---@param slot_index number
---@param item_state table
function SlotBehavior.mount_slot_node(self, cs, dock_key, slot_index, item_state)
  local ctx = self.ctx
  local init = item_state:now()
  local nodes = self:create_slot_nodes(cs, init.cell or { x = 0, y = 0, w = 80, h = 80 }, init.index)
  local background = nodes.background
  ctx.connect(cs, background.OnTouchBegan, function(touch) self:on_slot_touch_began(touch, slot_index) end)
  if background.OnTouchMoved ~= nil then
    ctx.connect(cs, background.OnTouchMoved, function(touch) self:on_slot_touch_moved(touch, slot_index) end)
  end
  ctx.connect(cs, background.OnTouchEnded, function(touch) self:on_slot_touch_ended(touch, slot_index) end)
  local ok_cancel, cancel_sig = pcall(function() return background.OnTouchCanceled end) -- 宿主引擎可能未暴露 OnTouchCanceled
  if ok_cancel and cancel_sig ~= nil then
    ctx.connect(cs, cancel_sig, function() self:on_slot_touch_canceled(slot_index) end)
  end
  ctx.connect(cs, background.OnClicked, function() self:on_slot_clicked(slot_index) end)
  cs:effect("ItemBarSlotRender:" .. dock_key, function(rs) render_slot(nodes, rs, item_state) end)
end

---@param self MainHudItemBarHandle
---@param slot_index number
---@param layout table
---@param slots table
---@param hud_visible boolean
---@param bp_open boolean
---@param selected_slot number|nil
---@param seen table
function SlotBehavior.sync_slot(self, slot_index, layout, slots, hud_visible, bp_open, selected_slot, seen)
  local dock_key = tostring(slot_index)
  local cell = layout.ItemBarSlots[slot_index]
  if cell ~= nil then
    self.slot_rects[slot_index] = { x = cell.x, y = cell.y, hw = cell.w / 2, hh = cell.h / 2 }
  end
  local entry = slots[slot_index]
  ---@type table<string, any>|nil
  local def = entry ~= nil and GameCfg.Items.Definitions[entry.itemId] or nil
  local label = ""
  if def ~= nil then
    label = (GameCfg.Items.cook_rate(entry) ~= nil and GameCfg.Grill.CookedPrefix or "") .. def.Name
  end
  local slot_data = {
    index = slot_index, cell = cell, visible = hud_visible, backpack_open = bp_open,
    selected = selected_slot == slot_index, has_item = def ~= nil,
    icon = def and def.Icon or nil, icon_color = def and def.IconColor or nil,
    label = label, count_text = def ~= nil and tostring(entry.count) or "",
  }
  ViewUtil.sync_dock_entry(
    Spoke, self.slot_dock, self.slot_entries, seen, dock_key,
    "ItemBarSlotState:" .. dock_key, "ItemBarSlotNode:" .. dock_key, slot_data,
    function(cs, item_state) self:mount_slot_node(cs, dock_key, slot_index, item_state) end,
    { index = slot_index }
  )
end

---@param self MainHudItemBarHandle
---@param es table
function SlotBehavior.sync_slots(self, es)
  local store = self.ctx.store
  local state = es:d(store.item_bar)
  local hud_visible = es:d(store.hud_visible) ~= false
  local layout = es:d(self.layout_sig) or MainHudLayout.from_resolution(self.resolution, clamp_slot_count(state))
  local bp_open = es:d(self.backpack_open) == true
  local capacity = clamp_slot_count(state)
  local slots = type(state) == "table" and type(state.slots) == "table" and state.slots or {}
  local selected_slot = type(state) == "table" and state.selectedSlot or nil

  self:refresh_aim_state(hud_visible, bp_open)
  local seen = {}
  for index = 1, capacity do
    self:sync_slot(index, layout, slots, hud_visible, bp_open, selected_slot, seen)
  end
  ViewUtil.drop_stale_slots(self, seen, self.slot_rects)
end

---@param self MainHudItemBarHandle
function SlotBehavior.bind_slots_sync(self)
  self.s:effect("ItemBarSlotsSync", function(es) self:sync_slots(es) end)
end

---@param self MainHudItemBarHandle
function SlotBehavior.release(self)
  ViewUtil.revoke_drop_resolver(self)
  self.slot_entries, self.slot_rects = {}, {}
  self.drag_source, self.slot_press, self.throw_handled = nil, nil, nil
  self.press_active:set(false)
  self.aim_slot:set(nil)
  self.aim_target:set(nil)
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table
---@param resolution table|nil
---@param clock_now fun(): number
---@return MainHudItemBarHandle
local function new_view(s, ctx, options, resolution, clock_now)
  ---@type MainHudItemBarHandle
  local view = {
    s = s, ctx = ctx, options = options, resolution = resolution, clock_now = clock_now,
    weapon_seq = 0, on_aim_begin = options.on_aim_begin,
    resolve_drop_target = options.resolve_drop_target, on_drop_resolver = options.on_drop_resolver,
    resolve_aim_target = options.resolve_aim_target or MainHudItemBarAim.default_resolve_aim_target,
    backpack_open = options.backpack_open or State.new("MainHudItemBarView.backpack_open", false),
    press_active = State.new("MainHudItemBarView.press_active", false),
    aim_slot = State.new("MainHudItemBarView.aim_slot", nil),
    aim_target = State.new("MainHudItemBarView.aim_target", nil),
    slot_dock = nil, slot_entries = {}, slot_rects = {},
    drag_source = nil, slot_press = nil, throw_handled = nil,
  }
  ViewUtil.merge_methods(view, SlotBehavior)
  ViewUtil.merge_methods(view, MainHudItemBarAim.Behavior)
  view.send_action = options.send_action or function(action, value)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) == "table" and type(services.send_item_bar) == "function" then
      services.send_item_bar({ action = action, value = value })
    end
  end
  view.send_throw = options.on_throw or function(slot, target) view:emit_throw(slot, target) end
  view.notify = options.notify or function(text) ViewUtil.notify(ctx, text) end
  view.layout_sig = options.layout or s:memo("ItemBarLayout", function(ms)
    return MainHudLayout.from_resolution(resolution, clamp_slot_count(ms:d(ctx.store.item_bar)))
  end)
  view.resolve_own_slot_fn = function(pos) return view:resolve_own_slot(pos) end
  return view
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table|nil
function MainHudItemBarView.mount(s, ctx, options)
  options = options or {}
  local clock_now = ViewUtil.resolve_clock(ctx, "MainHudItemBarView", options.now_sec)
  local resolution = ViewUtil.get_resolution(ctx, options); if resolution == nil and options.layout == nil then return end
  local view = new_view(s, ctx, options, resolution, clock_now)
  view.slot_dock = s:dock("ItemBarSlots")
  view:register_drop_resolver()
  s:on_cleanup(function() view:release() end)
  view:bind_slots_sync()
  view:bind_press_phase()
  view:bind_aim_phase()
  return { aim_slot = view.aim_slot, backpack_open = view.backpack_open, resolve_slot_at = view.resolve_own_slot_fn }
end

function MainHudItemBarView.spec(options)
  return ViewUtil.hud_spec("MainHudItemBar", MainHudItemBarView.mount, options)
end

return MainHudItemBarView
