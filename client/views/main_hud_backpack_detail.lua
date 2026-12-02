-- 背包两栏界面的右栏详情与上下文操作区（归属 L2 client.views）：
-- 复用 ItemDetailPopover.build_info 展示物品信息，提供使用、放进快捷栏（满栏互换）、拆分与丢弃（含保护物二次确认）。

local GameCfg = require("common.game_cfg")
local InventoryStack = require("common.inventory_stack")
local Number = require("common.number")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local ItemDetailPopover = require("client.views.item_detail_popover")

local MainHudBackpackDetail = {}

local BTN_H, BTN_GAP = 44, 8

local function has_free_item_bar_slot(state)
  if type(state) ~= "table" then return false end
  local capacity = Number.is_finite_number(state.slotCount) and math.floor(state.slotCount) or GameCfg.Items.ItemBarSlots
  local slots = type(state.slots) == "table" and state.slots or {}
  for i = 1, capacity do
    if slots[i] == nil then return true end
  end
  return false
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
  local bag = type(state) == "table" and type(state.backpack) == "table" and state.backpack or nil
  local entry = (idx ~= nil and bag ~= nil) and bag[idx] or nil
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
  self.send_item_bar({ action = "MoveToItemBar", value = idx, swap_if_full = true })
  ViewUtil.notify(self.ctx, "已放入快捷栏，点击主动作键使用")
end

function Behavior.on_split_clicked(self)
  local idx, entry = selected_backpack_entry(self)
  if entry == nil then return end
  local count = InventoryStack.normalize_count(entry.count) or 1
  if count <= 1 or not InventoryStack.is_stackable(entry.itemId, entry) then return end
  self.armed_drop = nil
  self.send_item_bar({
    action = "SplitStack", container = "backpack", slot = idx,
    count = math.max(1, math.floor(count / 2)),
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
  local function make_btn(name, label_name, text, variant, row_idx, on_click)
    local bottom_y = rpad + (row_idx - 1) * (BTN_H + BTN_GAP)
    return Controls.button(scope, ctx, {
      name = name, label_name = label_name, parent = self.right_box,
      rect = Layout.rect(rpad + inner_rw / 2, bottom_y + BTN_H / 2, inner_rw, BTN_H),
      text = text, variant = variant, font_size = Tokens.FONT_SIZE.CAPTION,
      z_order = 3, visible = false, touch = false, on_click = on_click,
    })
  end
  self.btn_drop_all, self.label_drop_all = make_btn("BtnBackpackDropAll", "LabelBackpackDropAll", "全部丢弃", "danger", 1, function() self:on_drop_clicked("all") end)
  self.btn_drop, self.label_drop = make_btn("BtnBackpackDrop", "LabelBackpackDrop", "丢弃", "danger", 2, function() self:on_drop_clicked("one") end)
  self.btn_split, self.label_split = make_btn("BtnBackpackSplit", "LabelBackpackSplit", "拆分", "secondary", 3, function() self:on_split_clicked() end)
  self.btn_move, self.label_move = make_btn("BtnMoveToItemBar", "LabelMoveToItemBar", "放进快捷栏", "gold", 4, function() self:on_move_clicked() end)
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
  set_btn_vis(self.btn_move, self.label_move, true, has_free_item_bar_slot(state) and "放进快捷栏" or "互换到快捷栏", "gold")
  local is_multi = info.count > 1 and info.stackable
  set_btn_vis(self.btn_split, self.label_split, is_multi, "拆分", "secondary")
  local drop_text = (self.armed_drop == "one") and "再点确认" or (is_multi and "丢 1 件" or "丢弃")
  local drop_all_text = (self.armed_drop == "all") and "再点确认" or "全部丢弃"
  set_btn_vis(self.btn_drop, self.label_drop, true, drop_text, "danger")
  set_btn_vis(self.btn_drop_all, self.label_drop_all, is_multi, drop_all_text, "danger")
end

MainHudBackpackDetail.Behavior = Behavior

return MainHudBackpackDetail
