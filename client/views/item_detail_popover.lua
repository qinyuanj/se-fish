-- 物品长按详情浮窗与纯详情信息构建（归属 L2 client.views）：
-- 供道具栏长按/爆炸物「i」按钮、武器槽长按、鱼饵槽长按复用；
-- 背包右栏详情复用 ItemDetailPopover.build_info，确保名称/倍率/售价/数量/描述与保护规则单一真源。

local GameCfg = require("common.rules.game_cfg")
local InventoryStack = require("common.rules.inventory_stack")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")

local ItemDetailPopover = {}

local POPOVER_W = 336
local PAD = Tokens.SPACE.LG
local BTN_H = 44
local BTN_GAP = 8
local INNER_W = POPOVER_W - PAD * 2

local function default_desc(def)
  if type(def.SourceDescription) == "string" and def.SourceDescription ~= "" then
    return def.SourceDescription
  end
  if type(def.Description) == "string" and def.Description ~= "" then
    return def.Description
  end
  if type(def.EatPercent) == "number" then
    local sign = def.EatPercent >= 0 and "+" or ""
    return string.format("食用后饱食度 %s%d%%", sign, def.EatPercent)
  end
  if type(def.Level) == "number" then
    return string.format("Lv.%d 钓鱼竿，抛竿即可垂钓", def.Level)
  end
  if def.BossBait == true then
    return "首领鱼饵，可在鱼饵槽挂载使用"
  end
  if def.Type == "鱼饵" then
    return "钓鱼消耗鱼饵"
  end
  return def.Type or "物品"
end

--- 构建物品详情投影数据（纯函数，无引擎副作用）。
---@param item_id string|nil
---@param entry table|nil
---@param count_override number|nil
---@return table|nil
function ItemDetailPopover.build_info(item_id, entry, count_override)
  local id = item_id or (type(entry) == "table" and entry.itemId or nil)
  if type(id) ~= "string" then return nil end
  local def = GameCfg.Items.Definitions[id]
  if type(def) ~= "table" then return nil end
  ---@cast def table<string, any>

  local cook_rate = type(entry) == "table" and GameCfg.Items.cook_rate(entry) or nil
  local name = (cook_rate ~= nil and GameCfg.Grill.CookedPrefix or "") .. (def.Name or id)
  local raw_count = count_override ~= nil and count_override or (type(entry) == "table" and entry.count or 1)
  local count = InventoryStack.normalize_count(raw_count) or (type(raw_count) == "number" and math.max(0, math.floor(raw_count)) or 1)
  local mult = type(entry) == "table" and type(entry.mult) == "number" and entry.mult or nil
  local price = GameCfg.Items.sale_price(id, mult, cook_rate)
  local stackable = InventoryStack.is_stackable(id, entry)
  local protected = InventoryStack.is_token(id) or InventoryStack.is_rare_fish(id)

  local meta = {}
  if type(def.Type) == "string" and def.Type ~= "" then
    meta[#meta + 1] = def.Type
  end
  if mult ~= nil then
    meta[#meta + 1] = string.format("倍率 %.2gx", mult)
  end
  if count > 1 then
    meta[#meta + 1] = "×" .. tostring(count)
  end
  if type(price) == "number" and price > 0 then
    meta[#meta + 1] = string.format("售价 %d 金币", price)
  end

  return {
    item_id = id,
    name = name,
    type_text = def.Type or "",
    meta_text = table.concat(meta, " · "),
    desc_text = default_desc(def),
    price = price,
    count = count,
    mult = mult,
    stackable = stackable,
    protected = protected,
    icon = def.Icon,
    icon_color = def.IconColor,
    def = def,
  }
end

local function compute_popover_rect(anchor, resolution, panel_h)
  local res_w = type(resolution) == "table" and resolution.x or 1920
  local res_h = type(resolution) == "table" and resolution.y or 1080
  local ax = type(anchor) == "table" and anchor.x or (res_w / 2)
  local ay = type(anchor) == "table" and anchor.y or (res_h / 2)
  local ah = type(anchor) == "table" and anchor.h or 80
  local margin = Tokens.SPACE.SAFE_EDGE
  local cx = math.max(margin + POPOVER_W / 2, math.min(res_w - margin - POPOVER_W / 2, ax))
  local cy = ay + ah / 2 + 12 + panel_h / 2
  if cy + panel_h / 2 > res_h - margin then
    cy = math.max(margin + panel_h / 2, ay - ah / 2 - 12 - panel_h / 2)
  end
  return Layout.rect(Layout.snap4(cx), Layout.snap4(cy), POPOVER_W, Layout.snap4(panel_h))
end

local function build_action_rows(info, spec)
  local rows = {}
  if spec.container == nil or spec.slot == nil then return rows end
  local is_stack_multi = info.count > 1 and info.stackable

  local row1 = {}
  if spec.container == "item_bar" and spec.can_move_to_backpack then
    row1[#row1 + 1] = { id = "to_backpack", name = "BtnItemDetailToBackpack", text = "放回背包", variant = "hud" }
  end
  if is_stack_multi then
    row1[#row1 + 1] = { id = "split", name = "BtnItemDetailSplit", text = "拆分", variant = "hud_gold" }
  end
  if #row1 > 0 then rows[#rows + 1] = row1 end

  local row2 = {
    {
      id = "discard_one",
      name = "BtnItemDetailDiscard",
      text = is_stack_multi and "丢 1 件" or "丢弃",
      variant = "danger",
      protected = info.protected,
    },
  }
  if is_stack_multi then
    row2[#row2 + 1] = {
      id = "discard_all",
      name = "BtnItemDetailDiscardAll",
      text = "全部丢弃",
      variant = "danger",
      protected = info.protected,
    }
  end
  rows[#rows + 1] = row2
  return rows
end

local function dispatch_action(action_id, info, spec, close_fn)
  local send = spec.send_item_bar
  if type(send) ~= "function" then
    close_fn()
    return
  end
  if action_id == "to_backpack" then
    if type(spec.backpack_empty_slot) == "number" then
      send({
        action = "MoveSlot",
        from = GameCfg.Items.ContainerId.ItemBar,
        index = spec.slot,
        target = GameCfg.Items.ContainerId.Backpack,
        slot = spec.backpack_empty_slot,
      })
    end
  elseif action_id == "split" then
    send({
      action = "SplitStack",
      container = spec.container,
      slot = spec.slot,
      count = math.max(1, math.floor(info.count / 2)),
    })
  elseif action_id == "discard_one" then
    send({
      action = "Drop",
      container = spec.container,
      index = spec.slot,
      slot = spec.slot,
      count = 1,
    })
  elseif action_id == "discard_all" then
    send({
      action = "Drop",
      container = spec.container,
      index = spec.slot,
      slot = spec.slot,
      all = true,
    })
  end
  close_fn()
end

--- 挂载长按详情浮窗（应在 Spoke Phase 作用域内调用，退出 Phase 自动销毁）。
---@param ps table EffectBuilder
---@param ctx table RootView 上下文
---@param spec table { anchor_rect?, resolution?, item_id?, entry?, count?, container?, slot?, can_move_to_backpack?, backpack_empty_slot?, send_item_bar?, on_close? }
---@return table|nil
function ItemDetailPopover.mount(ps, ctx, spec)
  if type(spec) ~= "table" then return nil end
  local info = ItemDetailPopover.build_info(spec.item_id, spec.entry, spec.count)
  if info == nil then return nil end

  local close_fn = type(spec.on_close) == "function" and spec.on_close or function() end
  local res = spec.resolution or Primitives.resolution(ctx) or { x = 1920, y = 1080 }
  local rows = build_action_rows(info, spec)
  local actions_h = #rows > 0 and (#rows * BTN_H + (#rows - 1) * BTN_GAP + 12) or 0
  local panel_h = Layout.snap4(148 + actions_h, 148)
  local rect = compute_popover_rect(spec.anchor_rect, res, panel_h)

  Primitives.dismiss_mask(ps, ctx, {
    name = "ItemDetailDismiss",
    width = res.x,
    height = res.y,
    z_order = spec.z_mask or Tokens.Z.POPOVER_MASK,
    on_click = close_fn,
  })
  local panel = Primitives.hud_panel(ps, ctx, {
    name = "ItemDetailPopover",
    parent = ctx.root_node,
    rect = rect,
    opacity = Tokens.OPACITY.HUD_SURFACE,
    z_order = spec.z_panel or Tokens.Z.POPOVER_PANEL,
    touch = true,
    swallow = true,
  })
  Primitives.tween_fade_in(panel, Tokens.OPACITY.HUD_SURFACE, Tokens.ANIM.FAST)

  Primitives.label(ps, ctx, {
    name = "ItemDetailTitle",
    parent = panel,
    rect = Layout.from_top_left(panel_h, PAD, 12, INNER_W, 32),
    text = info.name,
    font_size = Tokens.FONT_SIZE.BODY,
    bold = true,
    color = Tokens.COLOR.TEXT_GOLD,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    align_x = 0,
    align_y = 1,
    z_order = 2,
  })
  Primitives.label(ps, ctx, {
    name = "ItemDetailMeta",
    parent = panel,
    rect = Layout.from_top_left(panel_h, PAD, 48, INNER_W, 24),
    text = info.meta_text,
    font_size = Tokens.FONT_SIZE.MICRO,
    bold = false,
    color = Tokens.COLOR.TEXT_SOFT_WHITE,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    align_x = 0,
    align_y = 1,
    z_order = 2,
  })
  Primitives.label(ps, ctx, {
    name = "ItemDetailDesc",
    parent = panel,
    rect = Layout.from_top_left(panel_h, PAD, 76, INNER_W, 56),
    text = info.desc_text,
    font_size = Tokens.FONT_SIZE.MICRO,
    bold = false,
    color = Tokens.COLOR.WHITE,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    align_x = 0,
    align_y = 0,
    z_order = 2,
  })

  local armed_id = nil
  local buttons = {}
  for row_i, row in ipairs(rows) do
    local col_count = #row
    local btn_w = Layout.snap4((INNER_W - (col_count - 1) * BTN_GAP) / col_count, 88)
    local top_y = 140 + (row_i - 1) * (BTN_H + BTN_GAP)
    for col_i, btn_spec in ipairs(row) do
      local left_x = PAD + (col_i - 1) * (btn_w + BTN_GAP)
      local btn_node = nil
      btn_node = Controls.button(ps, ctx, {
        name = btn_spec.name,
        parent = panel,
        rect = Layout.from_top_left(panel_h, left_x, top_y, btn_w, BTN_H),
        text = btn_spec.text,
        variant = btn_spec.variant,
        font_size = Tokens.FONT_SIZE.CAPTION,
        z_order = 3,
        on_click = function()
          if btn_spec.protected and armed_id ~= btn_spec.id then
            armed_id = btn_spec.id
            Controls.set_button_text(btn_node, "再点确认")
            return
          end
          dispatch_action(btn_spec.id, info, spec, close_fn)
        end,
      })
      buttons[btn_spec.id] = btn_node
    end
  end

  return { panel = panel, info = info, buttons = buttons }
end

return ItemDetailPopover
