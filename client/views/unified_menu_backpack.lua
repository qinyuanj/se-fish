-- 统一菜单「背包」页内嵌适配层（归属 L2 client.views）：
-- 优先调用 MainHudBackpackPanel.mount_content（待 Wave 2 背包切片合并后自动生效）；
-- 未提供 mount_content 时提供轻量兼容内嵌背包视图（格位展示、选中转入道具栏、一键整理）。

local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local Spoke = require("common.packages.spoke.api")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local MainHudBackpackPanel = require("client.views.main_hud_backpack_panel")

local State = Spoke.State
local UnifiedMenuBackpack = {}

local SLOT_COLS = 8
local SLOT_GAP = 8
local MAX_VISIBLE_SLOTS = 24

local function item_label(entry)
  if type(entry) ~= "table" or entry.itemId == nil then return nil end
  local def = GameCfg.Items.Definitions[entry.itemId]
  if def == nil then return tostring(entry.itemId) end
  local prefix = GameCfg.Items.cook_rate(entry) ~= nil and GameCfg.Grill.CookedPrefix or ""
  local count = Number.is_finite_number(entry.count) and math.floor(entry.count) or 1
  if count > 1 then
    return prefix .. def.Name .. "×" .. tostring(count)
  end
  return prefix .. def.Name
end

local function has_free_hotbar_slot(state)
  if type(state) ~= "table" then return false end
  local cap = Number.is_finite_number(state.slotCount) and math.floor(state.slotCount) or GameCfg.Items.ItemBarSlots
  local slots = type(state.slots) == "table" and state.slots or {}
  for i = 1, cap do
    if slots[i] == nil then return true end
  end
  return false
end

local function send_item_bar(ctx, payload)
  local fn = type(ctx) == "table" and ctx.services and ctx.services.send_item_bar
  if type(fn) == "function" then fn(payload) end
end

--- 挂载统一菜单背包页内容区。
---@param scope table
---@param ctx table
---@param parent any
---@param opts table|nil { width?, height?, pad?, top_offset?, bottom_pad? }
function UnifiedMenuBackpack.mount_content(scope, ctx, parent, opts)
  opts = opts or {}
  local backpack_panel = MainHudBackpackPanel ---@type table<string, any>
  local mount_fn = backpack_panel.mount_content
  if type(mount_fn) == "function" then
    return mount_fn(scope, ctx, parent, opts)
  end

  local area_w, area_h = opts.width or 960, opts.height or 520
  local pad, top_y = opts.pad or 24, opts.top_offset or 8
  local bottom_pad = opts.bottom_pad or 16
  local content_w = area_w - pad * 2

  local summary = Primitives.label(scope, ctx, {
    name = "LabelUnifiedBackpackSummary", parent = parent,
    rect = Layout.from_top_left(area_h, pad, top_y, content_w - 160, 36),
    text = "选择背包物品可转入底部快捷栏", font_size = Tokens.FONT_SIZE.CAPTION,
    color = Tokens.COLOR.TEXT_MUTED, align_x = 0, align_y = 1, z_order = 2,
  })
  local sort_btn = Controls.button(scope, ctx, {
    name = "BtnUnifiedBackpackSort", parent = parent,
    rect = Layout.from_top_right(area_w, area_h, pad, top_y, 144, 44),
    text = "一键整理", variant = "blue", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function()
      send_item_bar(ctx, { action = "Sort", container = GameCfg.Items.ContainerId.Backpack })
    end,
  })

  local footer_h = 52
  local footer_top = area_h - bottom_pad - footer_h
  local grid_top = top_y + 52
  local grid_h = Layout.snap4(math.max(120, footer_top - grid_top - 12), 120)
  local slot_w = Layout.snap4(math.min(88, math.floor((content_w - SLOT_GAP * (SLOT_COLS - 1)) / SLOT_COLS)), 64)
  local slot_h = Layout.snap4(math.min(slot_w, math.floor((grid_h - SLOT_GAP * 2) / 3)), 56)

  local selected = State.new("UnifiedMenuBackpack.selected", nil)
  local cells = {}
  for idx = 1, MAX_VISIBLE_SLOTS do
    local r = Layout.grid_cell(area_h, pad, grid_top, SLOT_COLS, idx, slot_w, slot_h, SLOT_GAP, SLOT_GAP)
    if r.y - r.h / 2 >= (area_h - footer_top + 8) then
      local btn = Controls.button(scope, ctx, {
        name = "UnifiedBackpackSlot_" .. tostring(idx), parent = parent, rect = r,
        text = "空", variant = "surface", font_size = Tokens.FONT_SIZE.MICRO,
        visible = false, touch = false, z_order = 2,
        on_click = function() selected:set(idx) end,
      })
      cells[idx] = btn
    end
  end

  local move_btn = Controls.button(scope, ctx, {
    name = "BtnUnifiedMoveToItemBar", parent = parent,
    rect = Layout.from_top_left(area_h, pad, footer_top, 224, footer_h),
    text = "转入道具栏", variant = "gold", font_size = Tokens.FONT_SIZE.BODY,
    visible = true, touch = false, z_order = 2,
    on_click = function()
      local idx = selected:now()
      local state = ctx.store.item_bar:now()
      if idx ~= nil and has_free_hotbar_slot(state) then
        send_item_bar(ctx, { action = "MoveToItemBar", value = idx })
      end
    end,
  })

  scope:effect("UnifiedBackpackProjection", function(es)
    local state = es:d(ctx.store.item_bar)
    local sel = es:d(selected)
    local count = (type(state) == "table" and Number.is_finite_number(state.backpackCount))
      and math.max(0, math.min(#cells, math.floor(state.backpackCount))) or 0
    local backpack = type(state) == "table" and type(state.backpack) == "table" and state.backpack or {}
    if sel ~= nil and (sel > count or item_label(backpack[sel]) == nil) then
      sel = nil
      selected:set(nil)
    end
    summary.Text = string.format("背包容量：%d 格（不遮挡底部快捷栏）", count)
    Controls.set_button_enabled(sort_btn, count > 0, "blue")
    for idx, btn in ipairs(cells) do
      local visible = idx <= count
      btn.Visible = visible
      if visible then
        local text = item_label(backpack[idx])
        Controls.set_button_text(btn, text or "空")
        btn.TouchEnabled = text ~= nil
        Controls.set_button_style(btn, sel == idx and "selected" or (text ~= nil and "card" or "surface"))
      else
        btn.TouchEnabled = false
      end
    end
    local can_move = sel ~= nil and has_free_hotbar_slot(state)
    Controls.set_button_enabled(move_btn, can_move, "gold")
    Controls.set_button_text(move_btn, sel == nil and "选择物品转入" or (can_move and "转入道具栏" or "道具栏已满"))
  end)
end

return UnifiedMenuBackpack
