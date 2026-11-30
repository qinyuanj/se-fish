-- 主 HUD 背包展开面板行为（3A 明亮奶白底板 + 14588 半透遮罩 + 4px 栅格零重叠，归属 L2 client.views）：
-- 面板节点、格位 dock、拖拽与选中同步；入口按钮投影与开关信号仍留在视图模块。

local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")

local MainHudBackpackPanel = {}

local DRAG_THRESHOLD_PX = 10
local PANEL_PAD = Tokens.SPACE.PANEL_PAD
local HEADER_TOP, HEADER_H = 20, 48
local CLOSE_W, CLOSE_H = 60, 48
local GRID_ORIGIN_LEFT, GRID_ORIGIN_TOP = 52, 88
local SLOT_COLUMNS, SLOT_W, SLOT_H, SLOT_GAP_X, SLOT_GAP_Y = 8, 88, 88, 8, 8
local SLOT_LABEL_PAD = 8
local MOVE_BTN_W, MOVE_BTN_H, MOVE_BTN_BOTTOM = 320, 64, 32

local COLORS = {
  WHITE = Tokens.COLOR.WHITE,
  TEXT_DARK = Tokens.COLOR.TEXT_DARK,
  TEXT_MUTED = Tokens.COLOR.TEXT_MUTED,
  NORMAL = Tokens.COLOR.HUD_SLOT,
  PRESS = Tokens.COLOR.HUD_SLOT_PRESS,
  SELECTED = Tokens.COLOR.SELECTED,
  DISABLED = Tokens.COLOR.DISABLED,
  SLOT_NORMAL = Tokens.COLOR.HUD_SLOT_EMPTY,
  SLOT_ITEM = Tokens.COLOR.HUD_SLOT,
  SLOT_PRESS = Tokens.COLOR.HUD_SLOT_PRESS,
  PANEL_BG = Tokens.COLOR.MODAL_BG,
}
MainHudBackpackPanel.COLORS = COLORS

local make_color = ViewUtil.color

local function clamp_backpack_count(state)
  if type(state) ~= "table" or not Number.is_finite_number(state.backpackCount) then return 0 end
  return math.max(0, math.min(GameCfg.Items.MaxBackpackSlots, math.floor(state.backpackCount)))
end

local function item_display_name(entry)
  if type(entry) ~= "table" or entry.itemId == nil then return nil end
  local def = GameCfg.Items.Definitions[entry.itemId]
  if def == nil then return nil end
  return (GameCfg.Items.cook_rate(entry) ~= nil and GameCfg.Grill.CookedPrefix or "") .. def.Name
end

local function has_free_item_bar_slot(state)
  if type(state) ~= "table" then return false end
  local capacity = Number.is_finite_number(state.slotCount) and math.floor(state.slotCount) or GameCfg.Items.ItemBarSlots
  local slots = type(state.slots) == "table" and state.slots or {}
  for i = 1, capacity do
    if slots[i] == nil then return true end
  end
  return false
end

local function to_screen_rect(p_rect, local_r)
  local panel_left, _, panel_bottom = Layout.edges(p_rect)
  return Layout.rect(panel_left + local_r.x, panel_bottom + local_r.y, local_r.w, local_r.h)
end

local function header_rects(p_rect)
  local close_local = Layout.from_top_right(p_rect.w, p_rect.h, PANEL_PAD, HEADER_TOP, CLOSE_W, CLOSE_H)
  local title_w = Layout.snap4(p_rect.w - PANEL_PAD * 2 - CLOSE_W - Tokens.SPACE.LG, 160)
  local title_local = Layout.from_top_left(p_rect.h, PANEL_PAD, HEADER_TOP, title_w, HEADER_H)
  local move_local = Layout.bottom_center(p_rect.w, MOVE_BTN_BOTTOM, MOVE_BTN_W, MOVE_BTN_H)
  return to_screen_rect(p_rect, title_local), to_screen_rect(p_rect, close_local), to_screen_rect(p_rect, move_local)
end

---@class MainHudBackpackPanelHandle: table<string, any>
---@type MainHudBackpackPanelHandle
local PanelBehavior = {}

---@param self MainHudBackpackPanelHandle
function PanelBehavior.create_nodes(self)
  local view = self.view
  local ctx, ps = view.ctx, self.ps
  local cur_layout = view.layout_sig:now()
    or MainHudLayout.from_resolution(view.resolution, ViewUtil.item_bar_slots(ctx.store.item_bar:now(), true))
  local panel_rect = cur_layout.panels.BackpackPanel
  local res = view.resolution or Primitives.resolution(ctx) or { x = 1920, y = 1080 }

  self.backdrop = Primitives.modal_backdrop(ps, ctx, {
    name = "BackpackBackdrop", width = res.x, height = res.y, z_order = Tokens.Z.BACKPACK_MASK,
    on_dismiss = function() view:set_backpack_open(false) end,
  })
  self.panel = Primitives.image(ps, ctx, {
    name = "BackpackPanel", parent = ctx.root_node, rect = panel_rect,
    image = Tokens.ASSET.MODAL_MEDIUM, color = COLORS.PANEL_BG, opacity = Tokens.OPACITY.SOLID,
    z_order = Tokens.Z.BACKPACK_PANEL, touch = true, swallow = true,
  })
  self.panel.Color = make_color(COLORS.PANEL_BG)
  Primitives.tween_fade_in(self.panel, Tokens.OPACITY.SOLID, Tokens.ANIM.NORMAL)

  local title_r, close_r, move_r = header_rects(panel_rect)
  self.title = Primitives.label(ps, ctx, {
    name = "BackpackTitle", parent = ctx.root_node, rect = title_r,
    text = "选择背包物品，再转入道具栏", font_size = Tokens.FONT_SIZE.BUTTON, bold = true,
    color = COLORS.TEXT_DARK, outline = false, align_x = 0, align_y = 1, z_order = Tokens.Z.BACKPACK_CONTENT,
  })
  self.btn_close, self.label_close = Controls.button(ps, ctx, {
    name = "BtnBackpackClose", parent = ctx.root_node, rect = close_r,
    variant = "close", z_order = Tokens.Z.BACKPACK_CONTENT,
    on_click = function() view:set_backpack_open(false) end,
  })
  self.btn_move, self.label_move = Controls.button(ps, ctx, {
    name = "BtnMoveToItemBar", parent = ctx.root_node, rect = move_r,
    text = "转入道具栏", variant = "gold", font_size = Tokens.FONT_SIZE.BUTTON,
    z_order = Tokens.Z.BACKPACK_CONTENT, visible = false, touch = false, label_name = "LabelMoveToItemBar",
    on_click = function() self:on_move_clicked() end,
  })
  if self.label_move ~= nil then self.label_move.Visible = false end
  self.slot_dock = ps:dock("BackpackSlots")
end

---@param self MainHudBackpackPanelHandle
function PanelBehavior.on_move_clicked(self)
  local view = self.view
  local idx = view.selected_slot:now()
  local state = view.ctx.store.item_bar:now()
  if idx == nil or type(state) ~= "table" then return end
  local entry = type(state.backpack) == "table" and state.backpack[idx] or nil
  if item_display_name(entry) == nil or not has_free_item_bar_slot(state) then return end
  view.send_action("MoveToItemBar", idx)
end

---@param self MainHudBackpackPanelHandle
function PanelBehavior.release(self)
  self.slot_entries = {}
  self.view.active_slot_rects = {}
  self.drag_source, self.drag_handled = nil, nil
  self.view.selected_slot:set(nil)
end

---@param self MainHudBackpackPanelHandle
---@param p_rect table
function PanelBehavior.place_nodes(self, p_rect)
  local title_r, close_r, move_r = header_rects(p_rect)
  Layout.apply(self.panel, p_rect)
  Layout.apply(self.title, title_r)
  Layout.apply(self.btn_close, close_r)
  Layout.apply(self.btn_move, move_r)
end

---@param self MainHudBackpackPanelHandle
---@param cur_selected number|nil
---@param count number
---@param backpack table
---@return number|nil
function PanelBehavior.reset_selection(self, cur_selected, count, backpack)
  if cur_selected == nil then return nil end
  local sel_entry = cur_selected <= count and backpack[cur_selected] or nil
  if item_display_name(sel_entry) == nil then
    self.view.selected_slot:set(nil)
    return nil
  end
  return cur_selected
end

---@param self MainHudBackpackPanelHandle
---@param slot_index number
---@param p_rect table
---@param backpack table
---@param cur_selected number|nil
---@param seen table
function PanelBehavior.sync_slot(self, slot_index, p_rect, backpack, cur_selected, seen)
  local dock_key = tostring(slot_index)
  local r = to_screen_rect(p_rect, Layout.grid_cell(
    p_rect.h, GRID_ORIGIN_LEFT, GRID_ORIGIN_TOP, SLOT_COLUMNS, slot_index, SLOT_W, SLOT_H, SLOT_GAP_X, SLOT_GAP_Y
  ))
  self.view.active_slot_rects[slot_index] = { x = r.x, y = r.y, hw = r.w / 2, hh = r.h / 2 }
  local display = item_display_name(backpack[slot_index])
  local slot_data = {
    index = slot_index, x = r.x, y = r.y,
    text = display or "空", has_item = display ~= nil, selected = cur_selected == slot_index,
  }
  ViewUtil.sync_dock_entry(
    self.spoke, self.slot_dock, self.slot_entries, seen, dock_key,
    "BackpackSlotState:" .. dock_key, "BackpackSlotNode:" .. dock_key, slot_data,
    function(cs, item_state) self:mount_slot_node(cs, dock_key, item_state) end,
    { index = slot_index }
  )
end

---@param self MainHudBackpackPanelHandle
---@param touch any
---@param item_state table
function PanelBehavior.on_slot_touch_began(self, touch, item_state)
  if self.view.ctx.store.hud_visible:now() == false then return end
  local latest = item_state:now()
  if not latest.has_item then return end
  self.drag_source = {
    container = GameCfg.Items.ContainerId.Backpack,
    index = latest.index,
    began = ViewUtil.read_touch_xy(touch, "BeganPosition"),
  }
end

---@param self MainHudBackpackPanelHandle
---@param touch any
---@param item_state table
function PanelBehavior.on_slot_touch_ended(self, touch, item_state)
  local source = self.drag_source
  self.drag_source = nil
  if self.view.ctx.store.hud_visible:now() == false then return end
  local latest = item_state:now()
  if source == nil or source.container ~= GameCfg.Items.ContainerId.Backpack or source.index ~= latest.index then return end
  local ended = ViewUtil.read_touch_xy(touch, "EndedPosition")
  if ended == nil or source.began == nil then return end
  if math.abs(ended.x - source.began.x) < DRAG_THRESHOLD_PX and math.abs(ended.y - source.began.y) < DRAG_THRESHOLD_PX then
    return
  end
  local target = self.view:slot_at_position(ended)
  if target == nil or (target.container == source.container and target.index == source.index) then return end
  self.drag_handled = { index = latest.index, valid = true }
  self.view.send_action("MoveSlot", {
    from = source.container, index = source.index, target = target.container, slot = target.index,
  })
end

---@param self MainHudBackpackPanelHandle
---@param item_state table
function PanelBehavior.on_slot_clicked(self, item_state)
  local latest = item_state:now()
  local handled = self.drag_handled
  if handled ~= nil and handled.index == latest.index and handled.valid then
    handled.valid = false
    return
  end
  if not latest.has_item then return end
  self.view.selected_slot:set(latest.index)
end

local function render_slot(btn, lbl, rs, item_state)
  local data = rs:d(item_state)
  btn.Position, lbl.Position = Tokens.vec2(data.x, data.y), Tokens.vec2(data.x, data.y)
  btn.Visible, btn.TouchEnabled = true, (data.has_item == true)
  btn.ButtonNormalColor = make_color(
    data.selected and COLORS.SELECTED or data.has_item and COLORS.SLOT_ITEM or COLORS.SLOT_NORMAL
  )
  lbl.Visible, lbl.Text = true, data.text
  lbl.TextColor = make_color(
    data.selected and COLORS.WHITE or data.has_item and COLORS.TEXT_DARK or COLORS.TEXT_MUTED
  )
end

---@param self MainHudBackpackPanelHandle
---@param cs table
---@param dock_key string
---@param item_state table
function PanelBehavior.mount_slot_node(self, cs, dock_key, item_state)
  local ctx = self.view.ctx
  local init = item_state:now()
  local btn = HudWidgets.button(ctx, cs, {
    name = "BackpackSlot" .. tostring(init.index),
    x = init.x, y = init.y, w = SLOT_W, h = SLOT_H,
    normal = COLORS.SLOT_NORMAL, press = COLORS.SLOT_PRESS, disabled = COLORS.DISABLED,
    z_order = Tokens.Z.BACKPACK_CONTENT,
  })
  local lbl = HudWidgets.label(ctx, cs, {
    name = "BackpackLabel" .. tostring(init.index),
    x = init.x, y = init.y, w = SLOT_W - SLOT_LABEL_PAD * 2, h = SLOT_H - SLOT_LABEL_PAD * 2,
    text = init.text, font_size = Tokens.FONT_SIZE.CAPTION, bold = false, outline = false,
    text_color = make_color(COLORS.TEXT_DARK), z_order = Tokens.Z.BACKPACK_LABEL,
  })
  if btn.OnTouchBegan ~= nil and btn.OnTouchEnded ~= nil then
    ctx.connect(cs, btn.OnTouchBegan, function(touch) self:on_slot_touch_began(touch, item_state) end)
    ctx.connect(cs, btn.OnTouchEnded, function(touch) self:on_slot_touch_ended(touch, item_state) end)
  end
  ctx.connect(cs, btn.OnClicked, function() self:on_slot_clicked(item_state) end)
  cs:effect("BackpackSlotRender:" .. dock_key, function(rs) render_slot(btn, lbl, rs, item_state) end)
end

---@param self MainHudBackpackPanelHandle
---@param cur_selected number|nil
---@param state any
function PanelBehavior.apply_move_projection(self, cur_selected, state)
  local has_selected = cur_selected ~= nil
  self.btn_move.Visible = has_selected
  if self.label_move ~= nil then self.label_move.Visible = has_selected end
  if not has_selected then
    self.btn_move.TouchEnabled = false
    if self.label_move ~= nil then self.label_move.Text = "转入道具栏" end
  else
    local free = has_free_item_bar_slot(state)
    Controls.set_button_enabled(self.btn_move, free, "gold")
    if self.label_move ~= nil then self.label_move.Text = free and "转入道具栏" or "道具栏已满" end
  end
end

---@param self MainHudBackpackPanelHandle
---@param es table
function PanelBehavior.sync(self, es)
  local view = self.view
  local state = es:d(view.ctx.store.item_bar)
  local layout = es:d(view.layout_sig) or MainHudLayout.from_resolution(view.resolution, ViewUtil.item_bar_slots(state, true))
  local p_rect = layout.panels.BackpackPanel
  local count = clamp_backpack_count(state)
  local backpack = type(state) == "table" and type(state.backpack) == "table" and state.backpack or {}
  local cur_selected = es:d(view.selected_slot)

  self:place_nodes(p_rect)
  cur_selected = self:reset_selection(cur_selected, count, backpack)

  local seen = {}
  for index = 1, count do
    self:sync_slot(index, p_rect, backpack, cur_selected, seen)
  end
  ViewUtil.drop_stale_slots(self, seen, self.view.active_slot_rects)
  self:apply_move_projection(cur_selected, state)
end

---@param view table
---@param ps table
---@param spoke table
---@return MainHudBackpackPanelHandle
function MainHudBackpackPanel.new(view, ps, spoke)
  ---@type MainHudBackpackPanelHandle
  local panel = {
    view = view, ps = ps, spoke = spoke,
    slot_dock = nil, slot_entries = {}, drag_source = nil, drag_handled = nil,
  }
  ViewUtil.merge_methods(panel, PanelBehavior)
  return panel
end

return MainHudBackpackPanel
