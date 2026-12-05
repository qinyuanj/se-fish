-- Spoke 主 HUD 底部道具栏视图（ADR-0032 / #297-B3b2，归属 L2 client.views）：
-- 挂载于 RootView 常驻 HUD 槽位，订阅只读 ClientStore.item_bar；
-- 通过 Dock 增量管理 ItemBarSlot1..N，支持选中即手持/再点收起、长按详情浮窗、
-- 爆炸物长按瞄准与「i」详情、拖拽跟手预览与拖出丢弃、以及消耗品堆叠角标。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local InventoryStack = require("common.rules.inventory_stack")
local MainHudLayout = require("client.rules.main_hud_layout")
local ClientHostAdapter = require("client.host.host_adapter")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local PressGesture = require("client.rules.press_gesture")
local ViewUtil = require("client.views.view_util")
local ItemDetailPopover = require("client.views.item_detail_popover")
local MainHudItemBarSlots = require("client.views.main_hud_item_bar_slots")
local MainHudItemBarAim = require("client.views.main_hud_item_bar_aim")

local State = Spoke.State

local MainHudItemBarView = {}
MainHudItemBarView.compute_slot_rects = MainHudItemBarSlots.compute_slot_rects

local DRAG_THRESHOLD_PX = 10
local DETAIL_LONG_PRESS_SEC = 0.35
local COLORS = MainHudItemBarSlots.COLORS
local make_color = ViewUtil.color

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
---@param index number
---@return table|nil, table|nil
function SlotBehavior.slot_entry_def(self, index)
  local state = self.ctx.store.item_bar:now()
  local slots = type(state) == "table" and type(state.slots) == "table" and state.slots or nil
  local entry = slots and slots[index] or nil
  local def = entry and GameCfg.Items.Definitions[entry.itemId] or nil
  return entry, def
end

---@param self MainHudItemBarHandle
function SlotBehavior.hide_drag_preview(self)
  if self.drag_preview ~= nil then self.drag_preview.Visible = false end
end

---@param self MainHudItemBarHandle
---@param slot_index number
---@param pos table
function SlotBehavior.update_drag_preview(self, slot_index, pos)
  if self.drag_preview == nil or pos == nil then return end
  local _, def = self:slot_entry_def(slot_index)
  if def == nil then self:hide_drag_preview(); return end
  self.drag_preview.Image = def.Icon or Tokens.ASSET.SLOT_WOOD_BG
  self.drag_preview.Color = make_color(type(def.IconColor) == "table" and def.IconColor or COLORS.WHITE)
  self.drag_preview.Position = Tokens.vec2(pos.x, pos.y)
  self.drag_preview.Visible = true
end

---@param self MainHudItemBarHandle
---@param slot_index number
---@param suppress_click? boolean
function SlotBehavior.open_slot_detail(self, slot_index, suppress_click)
  if self:slot_entry_def(slot_index) == nil then return end
  self.drag_source = nil
  self:hide_drag_preview()
  if suppress_click then self.press_handled = { index = slot_index, valid = true } end
  self.detail_slot:set(slot_index)
end

---@param self MainHudItemBarHandle
---@param press table
---@param now number
function SlotBehavior.tick_detail_press(self, press, now)
  if press.gesture:update(now) then
    local idx = press.index
    self.slot_press = nil
    self.press_active:set(false)
    self:open_slot_detail(idx, true)
  end
end

---@param self MainHudItemBarHandle
---@param touch any
---@param slot_index number
function SlotBehavior.on_slot_touch_began(self, touch, slot_index)
  if self.ctx.store.hud_visible:now() == false then return end
  local began = ViewUtil.read_touch_xy(touch, "BeganPosition")
  local entry = self:slot_entry_def(slot_index)
  self.drag_source = {
    container = GameCfg.Items.ContainerId.ItemBar, index = slot_index,
    began = began, has_item = entry ~= nil, dragging = false,
  }
  local now = self:now_sec(); if now == nil then return end
  local is_explosive = self:is_explosive_slot(slot_index)
  local long_sec = is_explosive and GameCfg.Ability.Throw.LongPressSec or DETAIL_LONG_PRESS_SEC
  local gesture = PressGesture.new({ long_press_sec = long_sec })
  gesture:begin(now, began)
  self.slot_press = {
    index = slot_index, gesture = gesture, pos = began, moved_pos = nil,
    aiming = false, is_explosive = is_explosive,
  }
  if is_explosive or entry ~= nil then self.press_active:set(true) end
end

---@param self MainHudItemBarHandle
---@param touch any
---@param slot_index number
function SlotBehavior.on_slot_touch_moved(self, touch, slot_index)
  if self.ctx.store.hud_visible:now() == false then return end
  local moved = ViewUtil.read_touch_xy(touch, "MovedPosition") or ViewUtil.read_touch_xy(touch, "Position")
  self:handle_press_move(slot_index, moved)
  local src, press = self.drag_source, self.slot_press
  if moved ~= nil and src ~= nil and src.index == slot_index and src.has_item and src.began ~= nil
      and not (press ~= nil and press.aiming) then
    if math.abs(moved.x - src.began.x) >= DRAG_THRESHOLD_PX
        or math.abs(moved.y - src.began.y) >= DRAG_THRESHOLD_PX then
      src.dragging = true
      self:update_drag_preview(slot_index, moved)
    end
  end
end

---@param self MainHudItemBarHandle
---@param source table|nil
---@param slot_index number
---@param ended any
---@return boolean handled
function SlotBehavior.apply_drag_drop(self, source, slot_index, ended)
  if ended == nil or source == nil or source.began == nil
      or source.container ~= GameCfg.Items.ContainerId.ItemBar or source.index ~= slot_index then
    return false
  end
  if math.abs(ended.x - source.began.x) < DRAG_THRESHOLD_PX
      and math.abs(ended.y - source.began.y) < DRAG_THRESHOLD_PX then
    return false
  end
  local target = self:slot_at_position(ended)
  if target ~= nil then
    if target.container == source.container and target.index == source.index then return false end
    self.press_handled = { index = slot_index, valid = true }
    self.send_action("MoveSlot", {
      from = source.container, index = source.index, target = target.container, slot = target.index,
    })
    return true
  end
  if source.has_item and self.bar_bounds ~= nil and not MainHudItemBarSlots.point_in_bounds(ended, self.bar_bounds) then
    if type(self.is_in_drop_panel) == "function" and self.is_in_drop_panel(ended) then
      self.press_handled = { index = slot_index, valid = true }
      return true
    end
    self.press_handled = { index = slot_index, valid = true }
    local entry, def = self:slot_entry_def(slot_index)
    local is_protected = entry ~= nil and (InventoryStack.is_token(entry.itemId) or InventoryStack.is_rare_fish(entry.itemId))
    if is_protected then
      local open_modal = type(self.ctx) == "table" and type(self.ctx.services) == "table" and self.ctx.services.open_modal or nil
      if type(open_modal) == "function" then
        local name = (type(def) == "table" and type(def.Name) == "string" and def.Name ~= "") and def.Name or tostring(entry.itemId)
        open_modal("confirm", {
          title = "确认丢弃稀有物品",
          msg = string.format("确定要丢弃 %s 吗？", name),
          yes_text = "确认丢弃",
          no_text = "取消",
          backdrop_dismiss = false,
          call_back = function(yes)
            if yes == true then
              self.send_item_bar({ action = "Drop", container = "item_bar", index = slot_index, slot = slot_index, count = 1 })
            end
          end,
        })
      else
        self:open_slot_detail(slot_index, true)
      end
      return true
    end
    self.send_item_bar({ action = "Drop", container = "item_bar", index = slot_index, slot = slot_index, count = 1 })
    return true
  end
  return false
end

---@param self MainHudItemBarHandle
---@param touch any
---@param slot_index number
function SlotBehavior.on_slot_touch_ended(self, touch, slot_index)
  local ended = ViewUtil.read_touch_xy(touch, "EndedPosition")
  local source = self.drag_source
  self.drag_source = nil
  self:hide_drag_preview()
  self.press_active:set(false)
  if self.ctx.store.hud_visible:now() == false then
    self.slot_press = nil
    self.aim_slot:set(nil)
    self.aim_target:set(nil)
    return
  end
  if self:finish_aim_throw(slot_index, ended) then return end
  if self:apply_drag_drop(source, slot_index, ended) then
    self.slot_press = nil
    return
  end
  self:apply_press_gesture(slot_index, ended)
end

---@param self MainHudItemBarHandle
---@param slot_index number
function SlotBehavior.on_slot_touch_canceled(self, slot_index)
  if self.drag_source ~= nil and self.drag_source.index == slot_index then
    self.drag_source = nil
    self:hide_drag_preview()
  end
  if self.slot_press ~= nil and self.slot_press.index == slot_index then self.slot_press = nil end
  if self.press_active:now() then self.press_active:set(false) end
  if self.aim_slot:now() ~= nil then self.aim_slot:set(nil) end
  if self.aim_target:now() ~= nil then self.aim_target:set(nil) end
end

---@param self MainHudItemBarHandle
---@param slot_index number
function SlotBehavior.on_slot_clicked(self, slot_index)
  if self.ctx.store.hud_visible:now() == false or self:consume_throw_click(slot_index) then return end
  local handled = self.press_handled
  if handled ~= nil and handled.index == slot_index and handled.valid then
    handled.valid = false
    return
  end
  self.detail_slot:set(nil)
  self.send_action("SelectSlot", slot_index)
end

---@param self MainHudItemBarHandle
---@param cs table
---@param dock_key string
---@param slot_index number
---@param item_state table
function SlotBehavior.mount_slot_node(self, cs, dock_key, slot_index, item_state)
  local ctx = self.ctx
  local init = item_state:now()
  local nodes = MainHudItemBarSlots.create_slot_nodes(ctx, cs, init.cell or { x = 0, y = 0, w = 80, h = 80 }, init.index)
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
  ctx.connect(cs, nodes.info_btn.OnClicked, function()
    if self.ctx.store.hud_visible:now() == false then return end
    self:open_slot_detail(slot_index, false)
  end)
  cs:effect("ItemBarSlotRender:" .. dock_key, function(rs) MainHudItemBarSlots.render_slot(nodes, rs, item_state) end)
end

---@param self MainHudItemBarHandle
---@param slot_index number
---@param cell table|nil
---@param slots table
---@param hud_visible boolean
---@param bp_open boolean
---@param selected_slot number|nil
---@param held_slot number|nil
---@param seen table
function SlotBehavior.sync_slot(self, slot_index, cell, slots, hud_visible, bp_open, selected_slot, held_slot, seen)
  local dock_key = tostring(slot_index)
  if cell ~= nil then
    self.slot_rects[slot_index] = { x = cell.x, y = cell.y, hw = cell.w / 2, hh = cell.h / 2 }
  end
  local entry = slots[slot_index]
  ---@type table<string, any>|nil
  local def = entry ~= nil and GameCfg.Items.Definitions[entry.itemId] or nil
  local label = def ~= nil and ((GameCfg.Items.cook_rate(entry) ~= nil and GameCfg.Grill.CookedPrefix or "") .. def.Name) or ""
  local count = entry ~= nil and (InventoryStack.normalize_count(entry.count) or 1) or 0
  local slot_data = {
    index = slot_index, cell = cell, visible = hud_visible, backpack_open = bp_open,
    selected = selected_slot == slot_index or held_slot == slot_index,
    has_item = def ~= nil, is_explosive = def ~= nil and def.Type == "爆炸物",
    icon = def and def.Icon or nil, icon_color = def and def.IconColor or nil,
    label = label, count_text = (def ~= nil and count > 1) and ("×" .. tostring(count)) or "",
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
  local capacity = MainHudItemBarSlots.clamp_slot_count(state)
  local layout = es:d(self.layout_sig) or MainHudLayout.from_resolution(self.resolution, capacity)
  local cells, bounds = MainHudItemBarSlots.compute_slot_rects(layout, capacity)
  self.bar_bounds = bounds
  local bp_open = es:d(self.backpack_open) == true
  local slots = type(state) == "table" and type(state.slots) == "table" and state.slots or {}
  local selected_slot = type(state) == "table" and state.selectedSlot or nil
  local held = type(state) == "table" and type(state.held) == "table" and state.held or nil
  local held_slot = held ~= nil and held.kind == "slot" and held.slot or nil
  self:refresh_aim_state(hud_visible, bp_open)
  if not hud_visible then self:hide_drag_preview(); self.detail_slot:set(nil) end
  local seen = {}
  for index = 1, capacity do
    self:sync_slot(index, cells[index], slots, hud_visible, bp_open, selected_slot, held_slot, seen)
  end
  ViewUtil.drop_stale_slots(self, seen, self.slot_rects)
end

---@param self MainHudItemBarHandle
function SlotBehavior.bind_detail_phase(self)
  local detail_active = self.s:memo("ItemBarDetailActive", function(ms)
    return ms:d(self.ctx.store.hud_visible) ~= false and ms:d(self.detail_slot) ~= nil
  end)
  self.s:phase("ItemBarDetailPhase", detail_active, function(ps)
    local slot_index = self.detail_slot:now()
    local entry = self:slot_entry_def(slot_index)
    if entry == nil then self.detail_slot:set(nil); return end
    local r = self.slot_rects[slot_index]
    local empty_backpack = MainHudItemBarSlots.first_empty_backpack_slot(self.ctx.store.item_bar:now())
    ItemDetailPopover.mount(ps, self.ctx, {
      anchor_rect = r ~= nil and Layout.rect(r.x, r.y, r.hw * 2, r.hh * 2) or nil,
      resolution = self.resolution, item_id = entry.itemId, entry = entry,
      container = "item_bar", slot = slot_index,
      can_move_to_backpack = empty_backpack ~= nil, backpack_empty_slot = empty_backpack,
      send_item_bar = self.send_item_bar, on_close = function() self.detail_slot:set(nil) end,
    })
  end)
end

---@param self MainHudItemBarHandle
function SlotBehavior.release(self)
  ViewUtil.revoke_drop_resolver(self)
  self:hide_drag_preview()
  self.slot_entries, self.slot_rects, self.bar_bounds = {}, {}, nil
  self.drag_source, self.slot_press, self.throw_handled, self.press_handled = nil, nil, nil, nil
  self.press_active:set(false); self.aim_slot:set(nil); self.aim_target:set(nil); self.detail_slot:set(nil)
end

local function new_view(s, ctx, options, resolution, clock_now)
  local services = type(ctx) == "table" and ctx.services or nil
  ---@type MainHudItemBarHandle
  local view = {
    s = s, ctx = ctx, options = options, resolution = resolution, clock_now = clock_now,
    weapon_seq = 0, on_aim_begin = options.on_aim_begin,
    resolve_drop_target = options.resolve_drop_target, on_drop_resolver = options.on_drop_resolver,
    is_in_drop_panel = options.is_in_drop_panel,
    resolve_aim_target = options.resolve_aim_target
      or (services and services.resolve_aim_target)
      or ClientHostAdapter.resolve_aim_target,
    resolve_fallback_throw_target = options.resolve_fallback_throw_target
      or (services and services.resolve_fallback_throw_target)
      or ClientHostAdapter.resolve_fallback_throw_target,
    backpack_open = options.backpack_open or State.new("MainHudItemBarView.backpack_open", false),
    press_active = State.new("MainHudItemBarView.press_active", false),
    aim_slot = State.new("MainHudItemBarView.aim_slot", nil),
    aim_target = State.new("MainHudItemBarView.aim_target", nil),
    detail_slot = State.new("MainHudItemBarView.detail_slot", nil),
    slot_dock = nil, slot_entries = {}, slot_rects = {}, bar_bounds = nil,
    drag_source = nil, slot_press = nil, throw_handled = nil, press_handled = nil, drag_preview = nil,
  }
  ViewUtil.merge_methods(view, SlotBehavior)
  ViewUtil.merge_methods(view, MainHudItemBarAim.Behavior)
  view.send_item_bar = options.send_item_bar or function(payload)
    if type(services) == "table" and type(services.send_item_bar) == "function" then
      services.send_item_bar(payload); return
    end
    if type(options.send_action) == "function" then options.send_action(payload.action, payload) end
  end
  view.send_action = options.send_action or function(action, value)
    if action == "MoveSlot" and type(value) == "table" then
      view.send_item_bar({ action = "MoveSlot", from = value.from, index = value.index, target = value.target, slot = value.slot })
      return
    end
    view.send_item_bar({ action = action, value = value })
  end
  view.send_throw = options.on_throw or function(slot, target) view:emit_throw(slot, target) end
  view.notify = options.notify or function(text) ViewUtil.notify(ctx, text) end
  view.layout_sig = options.layout or s:memo("ItemBarLayout", function(ms)
    return MainHudLayout.from_resolution(resolution, MainHudItemBarSlots.clamp_slot_count(ms:d(ctx.store.item_bar)))
  end)
  view.resolve_own_slot_fn = function(pos) return view:resolve_own_slot(pos) end
  return view
end

function MainHudItemBarView.mount(s, ctx, options)
  options = options or {}
  local clock_now = ViewUtil.resolve_clock(ctx, "MainHudItemBarView", options.now_sec)
  local resolution = ViewUtil.get_resolution(ctx, options); if resolution == nil and options.layout == nil then return end
  local view = new_view(s, ctx, options, resolution, clock_now)
  view.drag_preview = MainHudItemBarSlots.create_drag_preview(ctx, s)
  view.slot_dock = s:dock("ItemBarSlots")
  view:register_drop_resolver()
  s:on_cleanup(function() view:release() end)
  s:effect("ItemBarSlotsSync", function(es) view:sync_slots(es) end)
  view:bind_press_phase()
  view:bind_aim_phase()
  view:bind_detail_phase()
  return {
    aim_slot = view.aim_slot, backpack_open = view.backpack_open,
    detail_slot = view.detail_slot, resolve_slot_at = view.resolve_own_slot_fn,
  }
end

function MainHudItemBarView.spec(options)
  return ViewUtil.hud_spec("MainHudItemBar", MainHudItemBarView.mount, options)
end

return MainHudItemBarView
