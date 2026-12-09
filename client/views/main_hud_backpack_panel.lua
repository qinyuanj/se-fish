-- 主 HUD 背包两栏内容与独立弹窗面板（归属 L2 client.views）：
-- 左栏：容量头 + 一键「整理」+ 可滚动格子网格（堆叠物右下角角标 + 跨容器拖拽跟手预览）；
-- 右栏：委托 MainHudBackpackDetail 渲染详情与上下文动作；
-- 导出 MainHudBackpackPanel.mount_content(scope, ctx, parent, rect, opts) 供统一菜单直接嵌入。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")
local ItemDetailPopover = require("client.views.item_detail_popover")
local MainHudBackpackDetail = require("client.views.main_hud_backpack_detail")

local State = Spoke.State

local MainHudBackpackPanel = {}

local DRAG_THRESHOLD_PX = 10
local PANEL_PAD = Tokens.SPACE.LG
local HEADER_H = 48
local SLOT_W, SLOT_H, SLOT_GAP = 76, 76, 8
local SLOT_LABEL_PAD = 6
local BTN_H = 44
local DRAG_PREVIEW_SIZE = 68
local DRAG_PREVIEW_OPACITY = 0.72

local COLORS = {
  WHITE = Tokens.COLOR.WHITE,
  TEXT_DARK = Tokens.COLOR.TEXT_DARK,
  AMOUNT = Tokens.COLOR.TEXT_GOLD,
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

local function count_used_slots(backpack, capacity)
  local used = 0
  for i = 1, capacity do
    if type(backpack[i]) == "table" and backpack[i].itemId ~= nil then used = used + 1 end
  end
  return used
end

local function compute_columns(rect)
  local pad = Tokens.SPACE.MD
  local gap = PANEL_PAD
  local inner_w = math.max(360.0, rect.w - pad * 2)
  local left_w = Layout.snap4(inner_w * 0.62, 220)
  local right_w = Layout.snap4(inner_w - left_w - gap, 180)
  local left_origin_x = rect.x - rect.w / 2 + pad
  local right_origin_x = left_origin_x + left_w + gap
  local bottom_y = rect.y - rect.h / 2 + pad
  local inner_h = math.max(200.0, rect.h - pad * 2)
  return {
    left = Layout.rect(left_origin_x + left_w / 2, bottom_y + inner_h / 2, left_w, inner_h),
    right = Layout.rect(right_origin_x + right_w / 2, bottom_y + inner_h / 2, right_w, inner_h),
  }
end

local function resolve_screen_offset(parent, ctx, opts)
  if type(opts) == "table" and type(opts.screen_origin) == "table" then
    return opts.screen_origin.left or 0, opts.screen_origin.bottom or 0
  end
  ---@type number, number
  local ox, oy = 0.0, 0.0
  local cur = parent
  local root = type(ctx) == "table" and ctx.root_node or nil
  local guard = 0
  while cur ~= nil and cur ~= root and guard < 16 do
    local pos, sz = ViewUtil.read_xy(cur.Position), ViewUtil.read_xy(cur.Size)
    if pos ~= nil and sz ~= nil then
      ox = ox + (pos.x - sz.x / 2)
      oy = oy + (pos.y - sz.y / 2)
    end
    local ok_p, next_parent = pcall(function() return cur.Parent end) -- 离线替身可能无 Parent
    if not ok_p then break end
    cur = next_parent
    guard = guard + 1
  end
  return ox, oy
end

local function create_senders(ctx, opts)
  local send_item_bar = opts.send_item_bar or function(payload)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) == "table" and type(services.send_item_bar) == "function" then
      services.send_item_bar(payload); return
    end
    if type(opts.send_action) == "function" then
      opts.send_action(payload.action, payload.value ~= nil and payload.value or payload)
    end
  end
  local send_action = opts.send_action or function(action, value)
    if action == "MoveSlot" and type(value) == "table" then
      send_item_bar({ action = "MoveSlot", from = value.from, index = value.index, target = value.target, slot = value.slot })
      return
    end
    send_item_bar({ action = action, value = value })
  end
  return send_item_bar, send_action
end

---@class BackpackContentHandle: table<string, any>
---@type BackpackContentHandle
local ContentBehavior = {}

function ContentBehavior.hide_drag_preview(self)
  if self.drag_preview ~= nil then self.drag_preview.Visible = false end
end

function ContentBehavior.update_drag_preview(self, item_data, pos)
  if self.drag_preview == nil or pos == nil then return end
  self.drag_preview.Image = item_data.icon or Tokens.ASSET.SLOT_WOOD_BG
  self.drag_preview.Color = make_color(type(item_data.icon_color) == "table" and item_data.icon_color or COLORS.WHITE)
  self.drag_preview.Position = Tokens.vec2(pos.x, pos.y)
  self.drag_preview.Visible = true
end

function ContentBehavior.resolve_own_slot(self, pos)
  if pos == nil or self.ctx.store.hud_visible:now() == false then return nil end
  return ViewUtil.slot_hit(pos, self.active_slot_rects, GameCfg.Items.ContainerId.Backpack)
end

function ContentBehavior.slot_at_position(self, pos)
  if pos == nil or self.ctx.store.hud_visible:now() == false then return nil end
  local own = self:resolve_own_slot(pos)
  if own ~= nil then return own end
  if type(self.resolve_drop_target) == "function" then return self.resolve_drop_target(pos) end
  return nil
end

function ContentBehavior.on_slot_touch_began(self, touch, item_state)
  if self.ctx.store.hud_visible:now() == false then return end
  local latest = item_state:now()
  if not latest.has_item then return end
  self.drag_source = {
    container = GameCfg.Items.ContainerId.Backpack, index = latest.index,
    began = ViewUtil.read_touch_xy(touch, "BeganPosition"),
  }
end

function ContentBehavior.on_slot_touch_moved(self, touch, item_state)
  local src, latest = self.drag_source, item_state:now()
  if src == nil or src.index ~= latest.index or src.began == nil then return end
  local moved = ViewUtil.read_touch_xy(touch, "MovedPosition") or ViewUtil.read_touch_xy(touch, "Position")
  if moved ~= nil and (math.abs(moved.x - src.began.x) >= DRAG_THRESHOLD_PX
      or math.abs(moved.y - src.began.y) >= DRAG_THRESHOLD_PX) then
    self:update_drag_preview(latest, moved)
  end
end

function ContentBehavior.on_slot_touch_ended(self, touch, item_state)
  local source = self.drag_source
  self.drag_source = nil
  self:hide_drag_preview()
  if self.ctx.store.hud_visible:now() == false then return end
  local latest = item_state:now()
  if source == nil or source.container ~= GameCfg.Items.ContainerId.Backpack or source.index ~= latest.index then return end
  local ended = ViewUtil.read_touch_xy(touch, "EndedPosition")
  if ended == nil or source.began == nil then return end
  if math.abs(ended.x - source.began.x) < DRAG_THRESHOLD_PX
      and math.abs(ended.y - source.began.y) < DRAG_THRESHOLD_PX then return end
  local target = self:slot_at_position(ended)
  if target == nil or (target.container == source.container and target.index == source.index) then return end
  self.drag_handled = { index = latest.index, valid = true }
  self.send_action("MoveSlot", {
    from = source.container, index = source.index, target = target.container, slot = target.index,
  })
end

function ContentBehavior.on_slot_clicked(self, item_state)
  local latest = item_state:now()
  local handled = self.drag_handled
  if handled ~= nil and handled.index == latest.index and handled.valid then
    handled.valid = false; return
  end
  if not latest.has_item then return end
  self.armed_drop = nil
  self.selected_slot:set(latest.index)
end

local function render_slot(nodes, rs, item_state)
  local data = rs:d(item_state)
  local show_count = data.has_item and type(data.count_text) == "string" and data.count_text ~= ""
  nodes.btn.Position = Tokens.vec2(data.x, data.y)
  if show_count then
    -- 堆叠物品名称上移至上半区，右下数量角标置于下半区，保证两者 AABB 零重叠
    nodes.lbl.Position = Tokens.vec2(data.x, data.y + 10)
    nodes.lbl.Size = Tokens.vec2(SLOT_W - SLOT_LABEL_PAD * 2, 44)
  else
    nodes.lbl.Position = Tokens.vec2(data.x, data.y)
    nodes.lbl.Size = Tokens.vec2(SLOT_W - SLOT_LABEL_PAD * 2, SLOT_H - SLOT_LABEL_PAD * 2)
  end
  nodes.count.Position = Tokens.vec2(data.x, data.y - 24)
  nodes.btn.Visible, nodes.btn.TouchEnabled = true, (data.has_item == true)
  nodes.btn.ButtonNormalColor = make_color(
    data.selected and COLORS.SELECTED or data.has_item and COLORS.SLOT_ITEM or COLORS.SLOT_NORMAL
  )
  nodes.lbl.Visible, nodes.lbl.Text = true, data.text
  nodes.lbl.TextColor = make_color((data.selected or data.has_item) and COLORS.WHITE or COLORS.DISABLED)
  nodes.count.Visible, nodes.count.Text = show_count, data.count_text or ""
end

function ContentBehavior.mount_slot_node(self, cs, dock_key, item_state)
  local ctx, init = self.ctx, item_state:now()
  local btn = HudWidgets.button(ctx, cs, {
    name = "BackpackSlot" .. tostring(init.index), parent = self.grid_content,
    x = init.x, y = init.y, w = SLOT_W, h = SLOT_H,
    normal = COLORS.SLOT_NORMAL, press = COLORS.SLOT_PRESS, disabled = COLORS.DISABLED, z_order = self.z_base + 1,
  })
  local lbl = HudWidgets.label(ctx, cs, {
    name = "BackpackLabel" .. tostring(init.index), parent = self.grid_content,
    x = init.x, y = init.y, w = SLOT_W - SLOT_LABEL_PAD * 2, h = SLOT_H - SLOT_LABEL_PAD * 2,
    text = init.text, font_size = Tokens.FONT_SIZE.MICRO, text_color = make_color(COLORS.WHITE), z_order = self.z_base + 2,
  })
  local count_lbl = HudWidgets.label(ctx, cs, {
    name = "BackpackAmount" .. tostring(init.index), parent = self.grid_content,
    x = init.x, y = init.y - 24, w = SLOT_W - SLOT_LABEL_PAD * 2, h = 20,
    text = "", font_size = Tokens.FONT_SIZE.MICRO, text_color = make_color(COLORS.AMOUNT),
    align_x = 2, align_y = 1, z_order = self.z_base + 3, visible = false,
  })
  if btn.OnTouchBegan ~= nil and btn.OnTouchEnded ~= nil then
    ctx.connect(cs, btn.OnTouchBegan, function(touch) self:on_slot_touch_began(touch, item_state) end)
    if btn.OnTouchMoved ~= nil then
      ctx.connect(cs, btn.OnTouchMoved, function(touch) self:on_slot_touch_moved(touch, item_state) end)
    end
    ctx.connect(cs, btn.OnTouchEnded, function(touch) self:on_slot_touch_ended(touch, item_state) end)
  end
  ctx.connect(cs, btn.OnClicked, function() self:on_slot_clicked(item_state) end)
  cs:effect("BackpackSlotRender:" .. dock_key, function(rs)
    render_slot({ btn = btn, lbl = lbl, count = count_lbl }, rs, item_state)
  end)
end

function ContentBehavior.create_content_nodes(self)
  local scope, ctx, parent = self.scope, self.ctx, self.parent
  local cols = compute_columns(self.content_rect)
  self.left_rect, self.right_rect = cols.left, cols.right
  self.left_box = Primitives.container(scope, ctx, {
    name = "BackpackLeftColumn", parent = parent, rect = self.left_rect,
    z_order = self.z_base, visible = true, touch = false, swallow = false,
  })
  local lw, lh = self.left_rect.w, self.left_rect.h
  local sort_w = 104
  self.grid_header = Primitives.label(scope, ctx, {
    name = "BackpackGridHeader", parent = self.left_box,
    rect = Layout.from_top_left(lh, 4, 4, lw - sort_w - PANEL_PAD, HEADER_H),
    text = "背包", font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = COLORS.TEXT_DARK, outline = false, align_x = 0, align_y = 1, z_order = 1,
  })
  self.btn_sort = Controls.button(scope, ctx, {
    name = "BtnSortBackpack", parent = self.left_box,
    rect = Layout.from_top_right(lw, lh, 4, 4, sort_w, BTN_H),
    text = "整理", variant = "secondary", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function() self.send_item_bar({ action = "SortBackpack" }) end,
  })
  local scroll_h = math.max(120, lh - HEADER_H - 12)
  self.scroll_rect = Layout.from_top_left(lh, 0, HEADER_H + 8, lw, scroll_h)
  self.grid_scroll = ctx.create_node(scope, "EUIListView", {
    Name = "BackpackGridScroll", Parent = self.left_box,
    Position = Tokens.vec2(self.scroll_rect.x, self.scroll_rect.y),
    Size = Tokens.vec2(self.scroll_rect.w, self.scroll_rect.h),
    Direction = 1,
    BackgroundImage = Tokens.ASSET.BLOCK, BackgroundOpacity = 0,
    TouchEnabled = true, SwallowTouchEnabled = false, LocalZOrder = 1,
  })
  self.grid_content = Primitives.container(scope, ctx, {
    name = "BackpackGridContent", parent = self.grid_scroll,
    rect = Layout.rect(self.scroll_rect.w / 2, scroll_h / 2, self.scroll_rect.w, scroll_h),
    z_order = 1, visible = true, touch = false, swallow = false,
  })
  self:create_right_column()
  self.drag_preview = HudWidgets.passive(ctx.create_node(scope, "EUIImage", {
    Name = "BackpackDragPreview", Parent = ctx.root_node,
    Position = Tokens.vec2(0, 0), Size = Tokens.vec2(DRAG_PREVIEW_SIZE, DRAG_PREVIEW_SIZE),
    Image = Tokens.ASSET.SLOT_WOOD_BG, Opacity = DRAG_PREVIEW_OPACITY,
    Visible = false, LocalZOrder = Tokens.Z.OVERLAY_CONTENT,
  }))
  self.drag_preview.Opacity, self.drag_preview.Visible = DRAG_PREVIEW_OPACITY, false
  self.slot_dock = scope:dock("BackpackSlots")
end

function ContentBehavior.sync(self, es)
  local state = es:d(self.ctx.store.item_bar)
  local count = clamp_backpack_count(state)
  local backpack = type(state) == "table" and type(state.backpack) == "table" and state.backpack or {}
  local cur_selected = es:d(self.selected_slot)
  if cur_selected ~= nil and (cur_selected > count or type(backpack[cur_selected]) ~= "table" or backpack[cur_selected].itemId == nil) then
    cur_selected = nil
  end
  if cur_selected == nil then
    for i = 1, count do
      if type(backpack[i]) == "table" and backpack[i].itemId ~= nil then
        cur_selected = i
        break
      end
    end
  end
  if cur_selected ~= self.selected_slot:now() then
    self.selected_slot:set(cur_selected)
  end
  self.grid_header.Text = string.format("背包 %d/%d", count_used_slots(backpack, count), count)
  local sw = self.scroll_rect.w
  local cols = math.max(1, math.floor((sw + SLOT_GAP) / (SLOT_W + SLOT_GAP)))
  local rows = math.max(1, math.ceil(math.max(1, count) / cols))
  local content_h = math.max(self.scroll_rect.h, rows * SLOT_H + math.max(0, rows - 1) * SLOT_GAP + 8)
  Layout.apply(self.grid_content, Layout.rect(sw / 2, content_h / 2, sw, content_h))

  local p_off_x, p_off_y = resolve_screen_offset(self.parent, self.ctx, self.opts)
  local left_origin_x = p_off_x + (self.left_rect.x - self.left_rect.w / 2)
  local scroll_bottom_y = p_off_y + (self.left_rect.y - self.left_rect.h / 2) + (self.scroll_rect.y - self.scroll_rect.h / 2)
  local seen = {}
  for index = 1, count do
    local dock_key = tostring(index)
    local cell = Layout.grid_cell(content_h, 4, 4, cols, index, SLOT_W, SLOT_H, SLOT_GAP, SLOT_GAP)
    self.active_slot_rects[index] = {
      x = left_origin_x + cell.x, y = scroll_bottom_y + (cell.y - (content_h - self.scroll_rect.h)),
      hw = SLOT_W / 2, hh = SLOT_H / 2,
    }
    local entry = backpack[index]
    local info = entry ~= nil and ItemDetailPopover.build_info(entry.itemId, entry) or nil
    local item_count = info ~= nil and info.count or 0
    local slot_data = {
      index = index, x = cell.x, y = cell.y, text = info ~= nil and info.name or "空",
      has_item = info ~= nil, selected = cur_selected == index,
      count_text = (info ~= nil and item_count > 1) and ("×" .. tostring(item_count)) or "",
      icon = info and info.icon or nil, icon_color = info and info.icon_color or nil,
    }
    ViewUtil.sync_dock_entry(
      Spoke, self.slot_dock, self.slot_entries, seen, dock_key,
      "BackpackSlotState:" .. dock_key, "BackpackSlotNode:" .. dock_key, slot_data,
      function(cs, item_state) self:mount_slot_node(cs, dock_key, item_state) end,
      { index = index }
    )
  end
  ViewUtil.drop_stale_slots(self, seen, self.active_slot_rects)
  self:project_detail(cur_selected, backpack, state)
end

function ContentBehavior.release(self)
  self:hide_drag_preview()
  if type(self.on_drop_resolver) == "function" then self.on_drop_resolver(nil) end
  self.slot_entries = {}
  for k in pairs(self.active_slot_rects) do self.active_slot_rects[k] = nil end
  self.drag_source, self.drag_handled, self.armed_drop, self.pending_use = nil, nil, nil, nil
  self.selected_slot:set(nil)
end

--- 供统一菜单（UnifiedMenuView）或独立背包弹窗嵌入两栏背包内容。
---@param scope table EffectBuilder
---@param ctx table RootView 上下文
---@param parent any 父节点（统一菜单内容区或 root_node）
---@param rect table { x, y, w, h }（parent 局部坐标系下的矩形）
---@param opts table|nil
---@return BackpackContentHandle
function MainHudBackpackPanel.mount_content(scope, ctx, parent, rect, opts)
  opts = type(opts) == "table" and opts or {}
  local send_item_bar, send_action = create_senders(ctx, opts)
  ---@type BackpackContentHandle
  local handle = {
    scope = scope, ctx = ctx, parent = parent or ctx.root_node, content_rect = rect, opts = opts,
    selected_slot = opts.selected_slot or State.new("MainHudBackpackPanel.selected_slot", nil),
    active_slot_rects = opts.active_slot_rects or {},
    resolve_drop_target = opts.resolve_drop_target, on_drop_resolver = opts.on_drop_resolver, on_use = opts.on_use,
    send_item_bar = send_item_bar, send_action = send_action, custom_send_action = type(opts.send_action) == "function",
    z_base = opts.z_base or Tokens.Z.BACKPACK_CONTENT,
    slot_dock = nil, slot_entries = {}, drag_source = nil, drag_handled = nil, armed_drop = nil,
    pending_use = nil, use_op_seq = 0,
  }
  ViewUtil.merge_methods(handle, ContentBehavior)
  ViewUtil.merge_methods(handle, MainHudBackpackDetail.Behavior)
  handle.resolve_own_slot_fn = function(pos) return handle:resolve_own_slot(pos) end
  handle:create_content_nodes()
  if type(handle.on_drop_resolver) == "function" then handle.on_drop_resolver(handle.resolve_own_slot_fn) end
  if type(ctx.store) == "table" and ctx.store.on_server_event ~= nil then
    scope:subscribe(ctx.store.on_server_event, function(event) handle:on_server_event(event) end)
  end
  if type(ctx.clock) == "table" and ctx.clock.on_frame ~= nil then
    scope:subscribe(ctx.clock.on_frame, function() handle:tick_pending_use() end)
  end
  scope:on_cleanup(function() handle:release() end)
  scope:effect("BackpackContentSync", function(es) handle:sync(es) end)
  return handle
end

return MainHudBackpackPanel
