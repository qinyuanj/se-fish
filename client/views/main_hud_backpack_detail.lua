-- 背包两栏界面的右栏详情与上下文操作区（归属 L2 client.views）：
-- 复用 ItemDetailPopover.build_info 展示物品信息，提供使用、放进道具栏（满栏互换）、拆分与丢弃（含保护物二次确认）。

local GameCfg = require("common.rules.game_cfg")
local InventoryStack = require("common.rules.inventory_stack")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local ItemDetailPopover = require("client.views.item_detail_popover")

local MainHudBackpackDetail = {}

local BTN_H, BTN_GAP = 44, 8
local USE_STEP_COOLDOWN_SEC = (GameCfg.Items.ActionCooldownSec or 0.12) + 0.02
local USE_TIMEOUT_SEC = 3.0

local SPLIT_ERROR_HINTS = {
  full = "背包已满，无法拆分",
  ["cannot-act"] = "当前无法操作",
  ["save-busy"] = "存档同步中，请稍后再试",
  save_paused = "存档同步中，请稍后再试",
  cooldown = "操作太快，请稍后再试",
}

local function has_free_item_bar_slot(state)
  if type(state) ~= "table" then return false end
  local capacity = Number.is_finite_number(state.slotCount) and math.floor(state.slotCount) or GameCfg.Items.ItemBarSlots
  local slots = type(state.slots) == "table" and state.slots or {}
  for i = 1, capacity do
    if slots[i] == nil then return true end
  end
  return false
end

local function has_free_backpack_slot(state)
  if type(state) ~= "table" or not Number.is_finite_number(state.backpackCount) then return true end
  local capacity = math.max(0, math.min(GameCfg.Items.MaxBackpackSlots, math.floor(state.backpackCount)))
  local backpack = type(state.backpack) == "table" and state.backpack or {}
  for i = 1, capacity do
    if backpack[i] == nil then return true end
  end
  return false
end

local function read_now(handle)
  local clk = type(handle.ctx) == "table" and handle.ctx.clock or nil
  if type(clk) == "table" and type(clk.now) == "function" then
    local val = clk.now()
    if type(val) == "number" then return val end
  end
  return nil
end

local function emit_eat_operate(handle, slot)
  local services = type(handle.ctx) == "table" and handle.ctx.services or nil
  if type(services) == "table" and type(services.send_hud_operate) == "function" then
    services.send_hud_operate({ op = "eat", slot = slot })
    return
  end
  handle.use_op_seq = (handle.use_op_seq or 0) + 1
  handle.send_item_bar({ action = "Operate", op = "eat", slot = slot, seq = handle.use_op_seq })
end

local function is_usable_item(def)
  return type(def) == "table" and (type(def.EatPercent) == "number" or GameCfg.Items.is_potion(def))
end

local function set_btn_vis(btn, lbl, visible, text, variant)
  if btn == nil then return end
  btn.Visible = visible == true
  btn.TouchEnabled = visible == true
  if lbl ~= nil then lbl.Visible = visible == true end
  if visible then
    if text ~= nil then
      Controls.set_button_text(btn, text)
      if lbl ~= nil then lbl.Text = text end
    end
    if variant ~= nil then Controls.set_button_enabled(btn, true, variant) end
  end
end

local function selected_backpack_entry(handle)
  local idx = handle.selected_slot:now()
  local state = handle.ctx.store.item_bar:now()
  local backpack = type(state) == "table" and type(state.backpack) == "table" and state.backpack or nil
  local entry = (idx ~= nil and backpack ~= nil) and backpack[idx] or nil
  return idx, entry
end

local Behavior = {}

function Behavior.on_drop_clicked(self, mode)
  local idx, entry = selected_backpack_entry(self)
  local info = entry ~= nil and ItemDetailPopover.build_info(entry.itemId, entry) or nil
  if info == nil then return end
  if info.protected and self.armed_drop ~= mode then
    self.armed_drop = mode
    local target_btn = mode == "all" and self.btn_drop_all or self.btn_drop
    local target_lbl = mode == "all" and self.label_drop_all or self.label_drop
    Controls.set_button_text(target_btn, "再点确认")
    if target_lbl ~= nil then target_lbl.Text = "再点确认" end
    return
  end
  self.armed_drop = nil
  local payload = { action = "Drop", container = "backpack", index = idx, slot = idx }
  if mode == "all" then payload.all = true else payload.count = 1 end
  self.send_item_bar(payload)
end

function Behavior.on_move_clicked(self)
  local idx, entry = selected_backpack_entry(self)
  if entry == nil or entry.itemId == nil then return end
  self.armed_drop = nil
  if self.custom_send_action then
    self.send_action("MoveToItemBar", idx)
  else
    self.send_item_bar({ action = "MoveToItemBar", value = idx, swap_if_full = true })
  end
end

function Behavior.on_use_clicked(self)
  local idx, entry = selected_backpack_entry(self)
  if entry == nil or entry.itemId == nil then return end
  if type(self.on_use) == "function" then
    self.on_use(idx, entry)
    return
  end
  self.armed_drop = nil
  local now = read_now(self)
  self.pending_use = {
    stage = "move",
    from_slot = idx,
    item_id = entry.itemId,
    target_slot = nil,
    started_at = now,
    last_sent_at = now,
  }
  self.send_item_bar({ action = "MoveToItemBar", value = idx, swap_if_full = true })
end

function Behavior.advance_pending_use(self)
  local p = self.pending_use
  if p == nil then return end
  local now = read_now(self)
  if now ~= nil and p.started_at ~= nil and (now - p.started_at) > USE_TIMEOUT_SEC then
    self.pending_use = nil
    return
  end
  if now ~= nil and p.last_sent_at ~= nil and (now - p.last_sent_at) < USE_STEP_COOLDOWN_SEC then
    return
  end
  if p.stage == "select" and type(p.target_slot) == "number" then
    local state = self.ctx.store.item_bar:now()
    local held = type(state) == "table" and type(state.held) == "table" and state.held or nil
    if held ~= nil and held.kind == "slot" and held.slot == p.target_slot then
      p.stage = "eat"
    else
      p.last_sent_at = now
      p.stage = "eat"
      self.send_item_bar({ action = "SelectSlot", value = p.target_slot })
      return
    end
  end
  if p.stage == "eat" and type(p.target_slot) == "number" then
    local target_slot = p.target_slot
    self.pending_use = nil
    emit_eat_operate(self, target_slot)
  end
end

function Behavior.tick_pending_use(self)
  if self.pending_use ~= nil then
    self:advance_pending_use()
  end
end

function Behavior.on_server_event(self, event)
  if type(event) ~= "table" or event.channel ~= Protocol.S2C.ItemBarResult or type(event.payload) ~= "table" then
    return
  end
  local result = event.payload
  if result.action == "SplitStack" and result.ok == false then
    ViewUtil.notify(self.ctx, SPLIT_ERROR_HINTS[result.reason] or "拆分失败")
    return
  end
  local p = self.pending_use
  if p ~= nil and result.action == "MoveToItemBar" and p.stage == "move" then
    if result.ok ~= true or type(result.to_slot) ~= "number" then
      self.pending_use = nil
      ViewUtil.notify(self.ctx, result.reason == "full" and "道具栏已满，无法使用" or "当前无法使用该物品")
      return
    end
    p.target_slot = result.to_slot
    p.stage = "select"
    self:advance_pending_use()
  end
end

function Behavior.on_split_clicked(self, amount_override)
  local idx, entry = selected_backpack_entry(self)
  if entry == nil then return end
  local count = InventoryStack.normalize_count(entry.count) or 1
  if count <= 1 or not InventoryStack.is_stackable(entry.itemId, entry) then return end
  local state = self.ctx.store.item_bar:now()
  if not has_free_backpack_slot(state) then
    ViewUtil.notify(self.ctx, "背包已满，无法拆分")
    return
  end
  self.armed_drop = nil
  local split_count = amount_override ~= nil
    and math.max(1, math.min(count - 1, math.floor(amount_override)))
    or math.max(1, math.floor(count / 2))
  self.send_item_bar({
    action = "SplitStack", container = "backpack", slot = idx,
    count = split_count,
  })
end

function Behavior.create_right_column(self)
  local scope, ctx, parent = self.scope, self.ctx, self.parent
  local rpad = Tokens.SPACE.MD
  local rw, rh = self.right_rect.w, self.right_rect.h
  local inner_rw = math.max(120.0, rw - rpad * 2)
  self.right_box = Primitives.image(scope, ctx, {
    name = "BackpackRightColumn", parent = parent, rect = self.right_rect,
    image = Tokens.ASSET.BLOCK, color = Tokens.COLOR.MODAL_SURFACE, opacity = Tokens.OPACITY.SOLID,
    z_order = self.z_base, touch = true, swallow = true,
  })
  self.detail_title = Primitives.label(scope, ctx, {
    name = "BackpackDetailTitle", parent = self.right_box,
    rect = Layout.from_top_left(rh, rpad, 12, inner_rw, 36),
    text = "未选择物品", font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.TEXT_DARK, outline = false, align_x = 0, align_y = 1, z_order = 2,
  })
  self.detail_meta = Primitives.label(scope, ctx, {
    name = "BackpackDetailMeta", parent = self.right_box,
    rect = Layout.from_top_left(rh, rpad, 52, inner_rw, 28),
    text = "", font_size = Tokens.FONT_SIZE.MICRO, bold = false,
    color = Tokens.COLOR.TEXT_MUTED, outline = false, align_x = 0, align_y = 1, z_order = 2,
  })
  self.detail_desc = Primitives.label(scope, ctx, {
    name = "BackpackDetailDesc", parent = self.right_box,
    rect = Layout.from_top_left(rh, rpad, 84, inner_rw, 72),
    text = "点击左侧物品查看详情与操作", font_size = Tokens.FONT_SIZE.MICRO, bold = false,
    color = Tokens.COLOR.TEXT_DARK, outline = false, align_x = 0, align_y = 0, z_order = 2,
  })
  local function make_btn(name, label_name, text, variant, row_idx, on_click, rect_override)
    local bottom_y = rpad + (row_idx - 1) * (BTN_H + BTN_GAP)
    return Controls.button(scope, ctx, {
      name = name, label_name = label_name, parent = self.right_box,
      rect = rect_override or Layout.rect(rpad + inner_rw / 2, bottom_y + BTN_H / 2, inner_rw, BTN_H),
      text = text, variant = variant, font_size = Tokens.FONT_SIZE.CAPTION,
      z_order = 3, visible = false, touch = false, on_click = on_click,
    })
  end
  self.detail_inner_rw = inner_rw
  self.detail_rpad = rpad
  local split_row_y = rpad + 2 * (BTN_H + BTN_GAP) + BTN_H / 2
  local half_w = Layout.snap4((inner_rw - BTN_GAP) / 2, 72)
  self.split_full_rect = Layout.rect(rpad + inner_rw / 2, split_row_y, inner_rw, BTN_H)
  self.split_one_rect = Layout.rect(rpad + half_w / 2, split_row_y, half_w, BTN_H)
  self.split_half_rect = Layout.rect(rpad + inner_rw - half_w / 2, split_row_y, half_w, BTN_H)

  self.btn_drop_all, self.label_drop_all = make_btn("BtnBackpackDropAll", "LabelBackpackDropAll", "全部丢弃", "danger", 1, function() self:on_drop_clicked("all") end)
  self.btn_drop, self.label_drop = make_btn("BtnBackpackDrop", "LabelBackpackDrop", "丢弃", "danger", 2, function() self:on_drop_clicked("one") end)
  self.btn_split_one, self.label_split_one = make_btn("BtnBackpackSplitOne", "LabelBackpackSplitOne", "拆 1 个", "secondary", 3, function() self:on_split_clicked(1) end, self.split_one_rect)
  self.btn_split, self.label_split = make_btn("BtnBackpackSplit", "LabelBackpackSplit", "拆分", "secondary", 3, function() self:on_split_clicked() end, self.split_full_rect)
  self.btn_move, self.label_move = make_btn("BtnMoveToItemBar", "LabelMoveToItemBar", "放进道具栏", "gold", 4, function() self:on_move_clicked() end)
  self.btn_use, self.label_use = make_btn("BtnBackpackUse", "LabelBackpackUse", "使用", "blue", 5, function() self:on_use_clicked() end)
end

function Behavior.project_detail(self, cur_selected, backpack, state)
  local entry = cur_selected ~= nil and backpack[cur_selected] or nil
  local info = entry ~= nil and ItemDetailPopover.build_info(entry.itemId, entry) or nil
  if info == nil then
    self.armed_drop = nil
    self.detail_title.Text = "未选择物品"
    self.detail_meta.Text = ""
    self.detail_desc.Text = "点击左侧物品查看详情与操作"
    set_btn_vis(self.btn_use, self.label_use, false)
    set_btn_vis(self.btn_move, self.label_move, false)
    set_btn_vis(self.btn_split_one, self.label_split_one, false)
    set_btn_vis(self.btn_split, self.label_split, false)
    set_btn_vis(self.btn_drop, self.label_drop, false)
    set_btn_vis(self.btn_drop_all, self.label_drop_all, false)
    return
  end
  self.detail_title.Text = info.name
  self.detail_meta.Text = info.meta_text
  self.detail_desc.Text = info.desc_text
  local usable = is_usable_item(info.def)
  local use_text = (info.def ~= nil and GameCfg.Items.is_potion(info.def)) and "使用" or "吃"
  set_btn_vis(self.btn_use, self.label_use, usable, use_text, "blue")
  set_btn_vis(self.btn_move, self.label_move, true, has_free_item_bar_slot(state) and "放进道具栏" or "互换到道具栏", "gold")
  local is_multi = info.count > 1 and info.stackable
  local show_split_one = is_multi and info.count > 2
  local split_rect = show_split_one and self.split_half_rect or self.split_full_rect
  Layout.apply(self.btn_split, split_rect)
  if self.label_split ~= nil then
    local sub_r = Layout.button_label_rect(split_rect.w, split_rect.h, 16, 6, 2)
    Layout.apply(self.label_split, sub_r)
  end
  if show_split_one then
    set_btn_vis(self.btn_split_one, self.label_split_one, true, "拆 1 个", "secondary")
    set_btn_vis(self.btn_split, self.label_split, true, "拆一半", "secondary")
  else
    set_btn_vis(self.btn_split_one, self.label_split_one, false)
    set_btn_vis(self.btn_split, self.label_split, is_multi, "拆分", "secondary")
  end
  local drop_text = (self.armed_drop == "one") and "再点确认" or (is_multi and "丢 1 件" or "丢弃")
  local drop_all_text = (self.armed_drop == "all") and "再点确认" or "全部丢弃"
  set_btn_vis(self.btn_drop, self.label_drop, true, drop_text, "danger")
  set_btn_vis(self.btn_drop_all, self.label_drop_all, is_multi, drop_all_text, "danger")
end

MainHudBackpackDetail.Behavior = Behavior

return MainHudBackpackDetail
