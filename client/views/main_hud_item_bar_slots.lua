-- 主 HUD 底部道具栏槽位排版、节点创建与拖拽预览辅助（归属 L2 client.views）：
-- 将省出的「背包 N 格」按钮宽度回收给道具栏 1:1 正方形格位，并管理右下角堆叠角标、爆炸物「i」按钮与拖拽跟手预览。

local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")

local MainHudItemBarSlots = {}

local DRAG_PREVIEW_SIZE = 68
local DRAG_PREVIEW_OPACITY = 0.72
local INFO_BTN_SIZE = 28
local SLOT_GAP = 8
local MAX_EXPANDED_CELL = 96

local COLORS = {
  WHITE = Tokens.COLOR.WHITE,
  AMOUNT = Tokens.COLOR.TEXT_GOLD,
  NORMAL = Tokens.COLOR.HUD_SLOT,
  PRESS = Tokens.COLOR.HUD_SLOT_PRESS,
  SELECTED = Tokens.COLOR.SELECTED,
  DISABLED = Tokens.COLOR.DISABLED,
  INFO_BG = Tokens.COLOR.HUD_PANEL,
}
MainHudItemBarSlots.COLORS = COLORS

local make_color = ViewUtil.color

---@param state any
---@return integer
function MainHudItemBarSlots.clamp_slot_count(state)
  local items = GameCfg.Items
  local raw = (type(state) == "table" and Number.is_finite_number(state.slotCount))
    and math.floor(state.slotCount) or items.InitialItemBarSlots
  return math.max(items.InitialItemBarSlots, math.min(items.ItemBarSlots, raw))
end

---@param layout table|nil
---@param slot_count number
---@return table, table|nil
function MainHudItemBarSlots.compute_slot_rects(layout, slot_count)
  local n = math.max(1, math.floor(tonumber(slot_count) or 1))
  local base_slots = type(layout) == "table" and layout.ItemBarSlots or {}
  local rects = type(layout) == "table" and layout.rects or nil
  local weapon = rects and rects.WeaponBar or nil
  local bait = rects and rects.BaitBar or nil
  local first = base_slots[1]
  if weapon == nil or bait == nil or first == nil then
    local l, r, b, t
    for i = 1, n do
      local c = base_slots[i]
      if c ~= nil then
        l = math.min(l or (c.x - c.w / 2), c.x - c.w / 2)
        r = math.max(r or (c.x + c.w / 2), c.x + c.w / 2)
        b = math.min(b or (c.y - c.h / 2), c.y - c.h / 2)
        t = math.max(t or (c.y + c.h / 2), c.y + c.h / 2)
      end
    end
    return base_slots, l and { left = l, right = r, bottom = b, top = t } or nil
  end
  local left_bound = weapon.x + weapon.w / 2 + Tokens.SPACE.MD
  local right_bound = bait.x - bait.w / 2 - Tokens.SPACE.MD
  local avail_w = right_bound - left_bound
  local base_cell = first.w
  local fit = math.floor((avail_w - SLOT_GAP * (n - 1)) / n / 4) * 4
  local cell_size = math.max(base_cell, math.min(MAX_EXPANDED_CELL, fit))
  local group_w = cell_size * n + SLOT_GAP * (n - 1)
  local start_x = Layout.snap4((left_bound + right_bound - group_w) / 2)
  local cy = first.y + (cell_size - base_cell) / 2
  local cells = {}
  for i = 1, n do
    local cx = start_x + cell_size / 2 + (i - 1) * (cell_size + SLOT_GAP)
    cells[i] = Layout.rect(cx, cy, cell_size, cell_size)
  end
  return cells, { left = start_x, right = start_x + group_w, bottom = cy - cell_size / 2, top = cy + cell_size / 2 }
end

---@param pos any
---@param bounds table|nil
---@return boolean
function MainHudItemBarSlots.point_in_bounds(pos, bounds)
  if type(pos) ~= "table" or type(bounds) ~= "table" then return false end
  return pos.x >= bounds.left and pos.x <= bounds.right and pos.y >= bounds.bottom and pos.y <= bounds.top
end

---@param state any
---@return integer|nil
function MainHudItemBarSlots.first_empty_backpack_slot(state)
  if type(state) ~= "table" or not Number.is_finite_number(state.backpackCount) then return nil end
  local cap = math.max(0, math.min(GameCfg.Items.MaxBackpackSlots, math.floor(state.backpackCount)))
  local backpack = type(state.backpack) == "table" and state.backpack or {}
  for i = 1, cap do
    if backpack[i] == nil then return i end
  end
  return nil
end

---@param nodes table
---@param cell table
function MainHudItemBarSlots.place_slot(nodes, cell)
  local x, y, w, h = cell.x, cell.y, cell.w, cell.h
  Layout.apply(nodes.background, cell)
  Layout.apply(nodes.icon, Layout.rect(x, y + Layout.snap4(h * 0.1), Layout.snap4(w * 0.56, 16), Layout.snap4(h * 0.56, 16)))
  Layout.apply(nodes.label, Layout.rect(x, y - Layout.snap4(h * 0.3), Layout.snap4(w - 12, 24), Layout.snap4(h * 0.28, 16)))
  local count_w = Layout.snap4(w * 0.44, 24)
  local count_h = 20
  Layout.apply(nodes.count, Layout.rect(
    x - w / 2 + 4 + count_w / 2,
    y + h / 2 - 4 - count_h / 2,
    count_w,
    count_h
  ))
  local info_rect = Layout.rect(
    x + w / 2 - INFO_BTN_SIZE / 2 - 4,
    y + h / 2 - INFO_BTN_SIZE / 2 - 4,
    INFO_BTN_SIZE,
    INFO_BTN_SIZE
  )
  Layout.apply(nodes.info_btn, info_rect)
  Layout.apply(nodes.info_label, info_rect)
end

---@param ctx table
---@param cs table
---@param init_cell table
---@param index number
---@return table<string, any>
function MainHudItemBarSlots.create_slot_nodes(ctx, cs, init_cell, index)
  local background = HudWidgets.button(ctx, cs, {
    name = "ItemBarSlot" .. tostring(index),
    x = init_cell.x, y = init_cell.y, w = init_cell.w, h = init_cell.h,
    normal = COLORS.NORMAL, press = COLORS.PRESS, disabled = COLORS.DISABLED, z_order = Tokens.Z.HUD_CONTENT,
  })
  local icon = HudWidgets.passive(ctx.create_node(cs, "EUIImage", {
    Name = "ItemBarIcon" .. tostring(index),
    Position = Tokens.vec2(init_cell.x, init_cell.y),
    Size = Tokens.vec2(Layout.snap4(init_cell.w * 0.56, 16), Layout.snap4(init_cell.h * 0.56, 16)),
  }))
  icon.LocalZOrder, icon.Visible = Tokens.Z.HUD_ACCENT, false
  local label = HudWidgets.label(ctx, cs, {
    name = "ItemBarLabel" .. tostring(index),
    x = init_cell.x, y = init_cell.y, w = Layout.snap4(init_cell.w - 12, 24), h = Layout.snap4(init_cell.h * 0.28, 16),
    text = "", font_size = Tokens.FONT_SIZE.MICRO, text_color = make_color(COLORS.WHITE), z_order = Tokens.Z.HUD_ACCENT + 2,
  })
  label.Visible = false
  local count = HudWidgets.label(ctx, cs, {
    name = "ItemBarAmount" .. tostring(index),
    x = init_cell.x, y = init_cell.y, w = Layout.snap4(init_cell.w * 0.44, 24), h = 20,
    text = "", font_size = Tokens.FONT_SIZE.MICRO, text_color = make_color(COLORS.AMOUNT),
    align_x = 0, align_y = 1, z_order = Tokens.Z.HUD_ACCENT + 3,
  })
  count.Visible = false
  local info_btn = HudWidgets.button(ctx, cs, {
    name = "ItemBarInfo" .. tostring(index),
    x = init_cell.x, y = init_cell.y, w = INFO_BTN_SIZE, h = INFO_BTN_SIZE,
    image = Tokens.ASSET.CIRCLE, normal = COLORS.INFO_BG, press = COLORS.PRESS, disabled = COLORS.DISABLED,
    stretch = false, visible = false, touch = false, z_order = Tokens.Z.HUD_ACCENT + 4,
  })
  local info_label = HudWidgets.label(ctx, cs, {
    name = "ItemBarInfoLabel" .. tostring(index),
    x = init_cell.x, y = init_cell.y, w = INFO_BTN_SIZE, h = INFO_BTN_SIZE,
    text = "i", font_size = Tokens.FONT_SIZE.MICRO, text_color = make_color(COLORS.AMOUNT),
    z_order = Tokens.Z.HUD_ACCENT + 5, visible = false,
  })
  return {
    background = background, icon = icon, label = label, count = count,
    info_btn = info_btn, info_label = info_label,
  }
end

---@param nodes table
---@param rs table
---@param item_state table
function MainHudItemBarSlots.render_slot(nodes, rs, item_state)
  local data = rs:d(item_state)
  if data.cell ~= nil then MainHudItemBarSlots.place_slot(nodes, data.cell) end
  local show = data.visible == true
  local show_item = show and data.has_item == true
  local show_count = show_item and type(data.count_text) == "string" and data.count_text ~= ""
  local show_info = show_item and data.is_explosive == true and not (data.backpack_open == true)
  local elevated = data.backpack_open == true
  local bg_z = elevated and Tokens.Z.BACKPACK_CONTENT or Tokens.Z.HUD_CONTENT
  local icon_z = elevated and (Tokens.Z.BACKPACK_CONTENT + 2) or Tokens.Z.HUD_ACCENT
  local text_z = elevated and Tokens.Z.BACKPACK_LABEL or (Tokens.Z.HUD_ACCENT + 2)
  nodes.background.LocalZOrder, nodes.icon.LocalZOrder = bg_z, icon_z
  nodes.label.LocalZOrder, nodes.count.LocalZOrder = text_z, text_z + 1
  nodes.info_btn.LocalZOrder, nodes.info_label.LocalZOrder = text_z + 2, text_z + 3
  nodes.background.Visible, nodes.background.TouchEnabled = show, show
  nodes.background.ButtonNormalColor = make_color(data.selected and COLORS.SELECTED or COLORS.NORMAL)
  nodes.icon.Visible = show_item
  if show_item then
    if data.icon ~= nil then nodes.icon.Image = data.icon end
    if type(data.icon_color) == "table" then nodes.icon.Color = make_color(data.icon_color) end
  end
  nodes.label.Text, nodes.label.Visible = data.label or "", show_item
  nodes.count.Text, nodes.count.Visible = data.count_text or "", show_count
  nodes.info_btn.Visible, nodes.info_btn.TouchEnabled = show_info, show_info
  nodes.info_label.Visible = show_info
end

---@param ctx table
---@param s table
---@return any
function MainHudItemBarSlots.create_drag_preview(ctx, s)
  local node = HudWidgets.passive(ctx.create_node(s, "EUIImage", {
    Name = "ItemBarDragPreview",
    Position = Tokens.vec2(0, 0),
    Size = Tokens.vec2(DRAG_PREVIEW_SIZE, DRAG_PREVIEW_SIZE),
    Image = Tokens.ASSET.SLOT_WOOD_BG,
    Opacity = DRAG_PREVIEW_OPACITY,
    Visible = false,
    LocalZOrder = Tokens.Z.OVERLAY_CONTENT,
  }))
  node.Opacity = DRAG_PREVIEW_OPACITY
  node.Visible = false
  node.LocalZOrder = Tokens.Z.OVERLAY_CONTENT
  return node
end

return MainHudItemBarSlots
