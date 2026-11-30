-- Spoke 主 HUD 底部道具栏视图（ADR-0032 / #297-B3b2，归属 L2 client.views）：
-- 挂载于 RootView 常驻 HUD 槽位，订阅只读 ClientStore.item_bar；
-- 通过 Dock 增量管理 ItemBarSlot1..N（随 slotCount 2..8 扩容重排与缩容卸载）；
-- 支持点击选槽（SelectSlot）、拖拽换格（MoveSlot）、爆炸物点按直投/长按瞄准手势（PressGesture + ThrowAimPhase）；
-- 响应 backpack_open 展开（提升层级置于背包遮罩之上以支持双向拖拽）与 hud_visible 关屏隐藏。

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

local Effect = Spoke.Effect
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

local function item_display_name(entry, def)
  if def == nil then
    return ""
  end
  local prefix = GameCfg.Items.cook_rate(entry) ~= nil and GameCfg.Grill.CookedPrefix or ""
  return prefix .. def.Name
end

local function place_slot(nodes, cell)
  local x, y, w, h = cell.x, cell.y, cell.w, cell.h
  local icon_w, icon_h = Layout.snap4(w * 0.6, 16), Layout.snap4(h * 0.6, 16)
  local label_w, label_h = Layout.snap4(w - 12, 24), Layout.snap4(h * 0.3, 16)
  local count_w, count_h = Layout.snap4(w * 0.35, 16), Layout.snap4(h * 0.3, 16)
  Layout.apply(nodes.background, cell)
  Layout.apply(nodes.icon, Layout.rect(x, y + Layout.snap4(h * 0.1), icon_w, icon_h))
  Layout.apply(nodes.label, Layout.rect(x, y - Layout.snap4(h * 0.32), label_w, label_h))
  Layout.apply(nodes.count, Layout.rect(x + Layout.snap4(w * 0.3), y + Layout.snap4(h * 0.3), count_w, count_h))
end

-- 道具栏句柄：格位 dock、拖拽 / 长按手势状态与注入回调都留在句柄上；
-- 方法名沿用拆分前的局部函数名，挂载入口只做装配并返回对外句柄。
---@class MainHudItemBarHandle: table<string, any>
---@type MainHudItemBarHandle
local SlotBehavior = {}

--- 当前时刻（秒）；读取失败返回 nil 并跳过本次手势时间结算。
---@param self MainHudItemBarHandle
---@return number|nil
function SlotBehavior.now_sec(self)
  return ViewUtil.read_now(self.clock_now, "MainHudItemBarView")
end

--- 命中本视图道具栏格位时返回 { container, index }；关屏或未命中返回 nil。
---@param self MainHudItemBarHandle
---@param pos any
---@return table|nil
function SlotBehavior.resolve_own_slot(self, pos)
  if pos == nil or self.ctx.store.hud_visible:now() == false then
    return nil
  end
  return ViewUtil.slot_hit(pos, self.slot_rects, GameCfg.Items.ContainerId.ItemBar)
end

--- 落点归属：先认本视图格位，再交给外部跨容器解析。
SlotBehavior.slot_at_position = ViewUtil.slot_at_position

--- 默认 ItemBarAction 上行。
---@param ctx table
---@param action string
---@param value any
local function emit_action(ctx, action, value)
  local services = type(ctx) == "table" and ctx.services or nil
  if type(services) == "table" and type(services.send_item_bar) == "function" then
    services.send_item_bar({ action = action, value = value })
  end
end

--- 把落点解析器交给外部（跨容器拖拽）；卸载时以 nil 收回。
SlotBehavior.register_drop_resolver = ViewUtil.register_drop_resolver

--- 建单个格位节点：底板、图标、文案、数量，层级统一走 Tokens.Z。
---@param self MainHudItemBarHandle
---@param cs table
---@param init_cell table
---@param index number
---@return table nodes { background, icon, label, count }
function SlotBehavior.create_slot_nodes(self, cs, init_cell, index)
  local ctx = self.ctx
  local background = HudWidgets.button(ctx, cs, {
    name = "ItemBarSlot" .. tostring(index),
    x = init_cell.x,
    y = init_cell.y,
    w = init_cell.w,
    h = init_cell.h,
    normal = COLORS.NORMAL,
    press = COLORS.PRESS,
    disabled = COLORS.DISABLED,
    z_order = Tokens.Z.HUD_CONTENT,
  })

  local icon = HudWidgets.passive(ctx.create_node(cs, "EUIImage", {
    Name = "ItemBarIcon" .. tostring(index),
    Position = Tokens.vec2(init_cell.x, init_cell.y),
    Size = Tokens.vec2(Layout.snap4(init_cell.w * 0.6, 16), Layout.snap4(init_cell.h * 0.6, 16)),
  }))
  icon.LocalZOrder = Tokens.Z.HUD_ACCENT
  icon.Visible = false

  local label = HudWidgets.label(ctx, cs, {
    name = "ItemBarLabel" .. tostring(index),
    x = init_cell.x,
    y = init_cell.y,
    w = Layout.snap4(init_cell.w - 12, 24),
    h = Layout.snap4(init_cell.h * 0.3, 16),
    text = "",
    font_size = Tokens.FONT_SIZE.MICRO,
    text_color = make_color(COLORS.WHITE),
    z_order = Tokens.Z.HUD_ACCENT + 2,
  })
  label.Visible = false

  local count = HudWidgets.label(ctx, cs, {
    name = "ItemBarAmount" .. tostring(index),
    x = init_cell.x,
    y = init_cell.y,
    w = Layout.snap4(init_cell.w * 0.35, 16),
    h = Layout.snap4(init_cell.h * 0.3, 16),
    text = "",
    font_size = Tokens.FONT_SIZE.CAPTION,
    text_color = make_color(COLORS.AMOUNT),
    z_order = Tokens.Z.HUD_ACCENT + 2,
  })
  count.Visible = false

  return { background = background, icon = icon, label = label, count = count }
end

--- 按下：记录拖拽起点并按长按阈值起手势。
---@param self MainHudItemBarHandle
---@param touch any
---@param slot_index number
function SlotBehavior.on_slot_touch_began(self, touch, slot_index)
  if self.ctx.store.hud_visible:now() == false then
    return
  end
  local began = ViewUtil.read_touch_xy(touch, "BeganPosition")
  self.drag_source = {
    container = GameCfg.Items.ContainerId.ItemBar,
    index = slot_index,
    began = began,
  }
  local now = self:now_sec(); if now == nil then return end
  local gesture = PressGesture.new({
    long_press_sec = GameCfg.Ability.Throw.LongPressSec,
  })
  gesture:begin(now, began)
  self.slot_press = { index = slot_index, gesture = gesture, pos = began, aiming = false }
  if self:is_explosive_slot(slot_index) then
    self.press_active:set(true)
  end
end

--- 按住拖动：未进长按前交给手势容差，进入长按瞄准后实时更新世界地面落点指示。
---@param self MainHudItemBarHandle
---@param touch any
---@param slot_index number
function SlotBehavior.on_slot_touch_moved(self, touch, slot_index)
  if self.ctx.store.hud_visible:now() == false then
    return
  end
  local moved = ViewUtil.read_touch_xy(touch, "MovedPosition") or ViewUtil.read_touch_xy(touch, "Position")
  self:handle_press_move(slot_index, moved)
end

--- 落点格是否与源格不同。
local function is_other_slot(target, source)
  if target == nil then return false end
  return target.container ~= source.container or target.index ~= source.index
end

--- 拖拽换格判定（支持道具栏内换格及跨容器拖入背包）。
---@param self MainHudItemBarHandle
---@param source table|nil
---@param slot_index number
---@param ended any
function SlotBehavior.apply_drag_drop(self, source, slot_index, ended)
  if ended == nil or source == nil or source.began == nil
    or source.container ~= GameCfg.Items.ContainerId.ItemBar or source.index ~= slot_index then
    return
  end
  if math.abs(ended.x - source.began.x) < DRAG_THRESHOLD_PX and math.abs(ended.y - source.began.y) < DRAG_THRESHOLD_PX then
    return
  end
  local target = self:slot_at_position(ended)
  if not is_other_slot(target, source) then return end
  self.send_action("MoveSlot", {
    from = source.container, index = source.index,
    target = target.container, slot = target.index,
  })
end

--- 抬起：先判拖拽换格，再判点按 / 长按投掷。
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
  if self:finish_aim_throw(slot_index, ended) then
    return
  end
  self:apply_drag_drop(source, slot_index, ended)
  self:apply_press_gesture(slot_index, ended)
end

--- 点击：直投点按只吞一次，其余情况走选槽。
---@param self MainHudItemBarHandle
---@param slot_index number
function SlotBehavior.on_slot_clicked(self, slot_index)
  if self.ctx.store.hud_visible:now() == false then
    return
  end
  if self:consume_throw_click(slot_index) then
    return
  end
  self.send_action("SelectSlot", slot_index)
end

-- 选中态底色：选中高亮，其余（含 nil）用常规色。
local function slot_background_color(selected)
  return make_color(selected and COLORS.SELECTED or COLORS.NORMAL)
end

-- 层级：背包展开期抬到内容层，其余留 HUD 层。
local function slot_z_orders(elevated)
  if elevated then
    return Tokens.Z.BACKPACK_CONTENT, Tokens.Z.BACKPACK_CONTENT + 2, Tokens.Z.BACKPACK_LABEL
  end
  return Tokens.Z.HUD_CONTENT, Tokens.Z.HUD_ACCENT, Tokens.Z.HUD_ACCENT + 2
end

-- 图标：仅在可见且有物品时画，字段缺沿用上一帧。
local function apply_icon(icon, data)
  icon.Visible = data.visible == true and data.has_item == true
  if not icon.Visible then return end
  if data.icon ~= nil then icon.Image = data.icon end
  if type(data.icon_color) == "table" then icon.Color = make_color(data.icon_color) end
end

-- 文案与数量：没有物品时一并隐藏（写空串而不是 nil，避免沿用上一帧）。
local function apply_text(nodes, data, show_item)
  nodes.label.Text = data.label or ""
  nodes.label.Visible = show_item
  nodes.count.Text = data.count_text or ""
  nodes.count.Visible = show_item
end

--- 格位渲染：图标与颜色、文案、数量、选中高亮与层级提升。
---@param nodes table
---@param rs table
---@param item_state table
local function render_slot(nodes, rs, item_state)
  local data = rs:d(item_state)
  if data.cell ~= nil then
    place_slot(nodes, data.cell)
  end
  local show = data.visible == true
  local show_item = show and data.has_item == true
  local bg_z, icon_z, text_z = slot_z_orders(data.backpack_open == true)
  nodes.background.LocalZOrder = bg_z
  nodes.icon.LocalZOrder = icon_z
  nodes.label.LocalZOrder = text_z
  nodes.count.LocalZOrder = text_z

  nodes.background.Visible = show
  nodes.background.TouchEnabled = show
  nodes.background.ButtonNormalColor = slot_background_color(data.selected)
  apply_icon(nodes.icon, data)
  apply_text(nodes, data, show_item)
end

--- 挂单个格位：建节点、三条交互连接与渲染 Effect。
---@param self MainHudItemBarHandle
---@param cs table
---@param dock_key string
---@param slot_index number
---@param item_state table
function SlotBehavior.mount_slot_node(self, cs, dock_key, slot_index, item_state)
  local ctx = self.ctx
  local init = item_state:now()
  local init_cell = init.cell or { x = 0, y = 0, w = 80, h = 80 }
  local nodes = self:create_slot_nodes(cs, init_cell, init.index)
  local background = nodes.background

  ctx.connect(cs, background.OnTouchBegan, function(touch)
    self:on_slot_touch_began(touch, slot_index)
  end)

  if background.OnTouchMoved ~= nil then
    ctx.connect(cs, background.OnTouchMoved, function(touch)
      self:on_slot_touch_moved(touch, slot_index)
    end)
  end

  ctx.connect(cs, background.OnTouchEnded, function(touch)
    self:on_slot_touch_ended(touch, slot_index)
  end)

  ctx.connect(cs, background.OnClicked, function()
    self:on_slot_clicked(slot_index)
  end)

  cs:effect("ItemBarSlotRender:" .. dock_key, function(rs)
    render_slot(nodes, rs, item_state)
  end)
end

--- 定义字段，缺省为 nil。
local function def_field(def, key) return def ~= nil and def[key] or nil end

--- 同步单个格位：已有则原地刷新，否则建 State 与 dock Effect。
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
  seen[dock_key] = true

  local cell = layout.ItemBarSlots[slot_index]
  if cell ~= nil then
    self.slot_rects[slot_index] = { x = cell.x, y = cell.y, hw = cell.w / 2, hh = cell.h / 2 }
  end

  local entry = slots[slot_index]
  local def = entry ~= nil and GameCfg.Items.Definitions[entry.itemId] or nil
  local slot_data = {
    index = slot_index, cell = cell, visible = hud_visible, backpack_open = bp_open,
    selected = selected_slot == slot_index, has_item = def ~= nil,
    icon = def_field(def, "Icon"), icon_color = def_field(def, "IconColor"),
    label = item_display_name(entry, def),
    count_text = def ~= nil and tostring(entry.count) or "",
  }

  local existing = self.slot_entries[dock_key]
  if existing ~= nil then
    existing.state:set(slot_data)
    return
  end
  local item_state = State.new("ItemBarSlotState:" .. dock_key, slot_data)
  self.slot_entries[dock_key] = { state = item_state, index = slot_index }
  self.slot_dock:call(dock_key, Effect.new("ItemBarSlotNode:" .. dock_key, function(cs)
    self:mount_slot_node(cs, dock_key, slot_index, item_state)
  end))
end

--- 格位同步体：扩容挂载、缩容卸载、关屏隐藏；展开背包时保留可见并提至遮罩之上。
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

--- 格位同步 Effect 与瞄准 Phase 的活动信号。
---@param self MainHudItemBarHandle
function SlotBehavior.bind_slots_sync(self)
  self.s:effect("ItemBarSlotsSync", function(es) self:sync_slots(es) end)
end

--- 卸载：收回落点解析器、清空格位与手势状态。
---@param self MainHudItemBarHandle
function SlotBehavior.release(self)
  ViewUtil.revoke_drop_resolver(self)
  self.slot_entries = {}
  self.slot_rects = {}
  self.drag_source = nil
  self.slot_press = nil
  self.throw_handled = nil
  self.press_active:set(false)
  self.aim_slot:set(nil)
  self.aim_target:set(nil)
end

--- 造道具栏句柄：注入回调、状态信号、布局 memo 与格位容器都挂在句柄上。
---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table
---@param resolution table|nil
---@param clock_now fun(): number
---@return MainHudItemBarHandle
local function new_view(s, ctx, options, resolution, clock_now)
  ---@type MainHudItemBarHandle
  local view = {
    s = s,
    ctx = ctx,
    options = options,
    resolution = resolution,
    clock_now = clock_now,
    weapon_seq = 0,
    on_aim_begin = options.on_aim_begin,
    resolve_drop_target = options.resolve_drop_target,
    on_drop_resolver = options.on_drop_resolver,
    resolve_aim_target = options.resolve_aim_target or MainHudItemBarAim.default_resolve_aim_target,
    backpack_open = options.backpack_open or State.new("MainHudItemBarView.backpack_open", false),
    press_active = State.new("MainHudItemBarView.press_active", false),
    aim_slot = State.new("MainHudItemBarView.aim_slot", nil),
    aim_target = State.new("MainHudItemBarView.aim_target", nil),
    slot_dock = nil,
    slot_entries = {},
    slot_rects = {},
    drag_source = nil,
    slot_press = nil,
    throw_handled = nil,
  }
  -- 行为表并入句柄：格位方法与瞄准、投掷行为共用同一套 self 约定。
  ViewUtil.merge_methods(view, SlotBehavior)
  ViewUtil.merge_methods(view, MainHudItemBarAim.Behavior)
  view.send_action = options.send_action or function(action, value)
    emit_action(ctx, action, value)
  end
  view.send_throw = options.on_throw or function(slot, target)
    view:emit_throw(slot, target)
  end
  view.notify = options.notify or function(text) ViewUtil.notify(ctx, text) end
  view.layout_sig = options.layout or s:memo("ItemBarLayout", function(ms)
    return MainHudLayout.from_resolution(resolution, clamp_slot_count(ms:d(ctx.store.item_bar)))
  end)
  view.resolve_own_slot_fn = function(pos) return view:resolve_own_slot(pos) end
  return view
end

--- 挂载底部道具栏动态格位、拖拽换格与爆炸物长按/点按手势视图。
---@param s table EffectBuilder
---@param ctx table RootView 上下文 { root_node, store, clock, create_node, own_node, connect }
---@param options table|nil { get_resolution?, send_action?, on_throw?, on_aim_begin?, resolve_drop_target?, resolve_aim_target?, notify?, now_sec?, backpack_open?, layout? }
function MainHudItemBarView.mount(s, ctx, options)
  options = options or {}; local clock_now = ViewUtil.resolve_clock(ctx, "MainHudItemBarView", options.now_sec)
  local resolution = ViewUtil.get_resolution(ctx, options); if resolution == nil and options.layout == nil then return end

  local view = new_view(s, ctx, options, resolution, clock_now)
  view.slot_dock = s:dock("ItemBarSlots")
  view:register_drop_resolver()

  s:on_cleanup(function()
    view:release()
  end)

  view:bind_slots_sync()
  view:bind_press_phase()
  view:bind_aim_phase()

  return {
    aim_slot = view.aim_slot,
    backpack_open = view.backpack_open,
    resolve_slot_at = view.resolve_own_slot_fn,
  }
end

--- 返回可供 RootView.mount({ hud = { ... } }) 直接注册的 HUD spec。
function MainHudItemBarView.spec(options)
  return ViewUtil.hud_spec("MainHudItemBar", MainHudItemBarView.mount, options)
end

return MainHudItemBarView
