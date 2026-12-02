-- 钓场商店面板节点构建、滚动列表与行节点原地复用（归属 L2 client.views）。

local GameCfg = require("common.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")

local ShopPanelNodes = {}

local PANEL_W, PANEL_H, PAD = 1080, 680, Tokens.SPACE.PANEL_PAD
local LIST_W, BODY_H, DETAIL_W, ROW_W, ROW_H = 660, 504, 340, 324, 36

local SHOP_DETAIL_LAYOUT = {
  { "LabelShopDetailName", 96, 20, 224, 36, Tokens.FONT_SIZE.BODY, true, Tokens.COLOR.TEXT_DARK, 0, 1 },
  { "LabelShopDetailPrice", 128, 60, 192, 28, Tokens.FONT_SIZE.BODY, true, Tokens.COLOR.TEXT_GOLD_DARK, 0, 1 },
  { "LabelShopDetailDesc", 20, 96, 300, 128, Tokens.FONT_SIZE.CAPTION, false, Tokens.COLOR.TEXT_DARK, 0, 0 },
  { "LabelShopDetailLimit", 20, 232, 300, 28, Tokens.FONT_SIZE.CAPTION, false, Tokens.COLOR.TEXT_MUTED, 0, 1 },
  { "LabelShopDetailUpgrade", 20, 268, 300, 28, Tokens.FONT_SIZE.CAPTION, true, Tokens.COLOR.TEXT_GOLD_DARK, 0, 1 },
}

--- 建面板静态节点：PanelShop 壳、页签栏、金币余额、可滚动商品列表、金币页卡片、详情卡片与数量步进器。
---@param self table ShopPanelHandle
---@param shop_text table 文案表
function ShopPanelNodes.create_nodes(self, shop_text)
  local scope, ctx = self.scope, self.ctx
  local panel = Modal.panel(scope, ctx, "PanelShop", GameCfg.Shop.HintText, {
    width = PANEL_W, height = PANEL_H,
    title_name = "LabelShopTitle", close_name = "BtnShopClose", modal_id = "shop",
  })
  self.panel = panel

  self.tab_buttons, self.tab_indicators = {}, {}
  for index, name in ipairs(self.pages) do
    local left = PAD + (index - 1) * 148
    self.tab_buttons[index] = Controls.button(scope, ctx, {
      name = "BtnShopPage" .. index, parent = panel, rect = Layout.from_top_left(PANEL_H, left, 84, 136, 40),
      text = name, label_name = "LabelShopPage" .. index,
      variant = index == 1 and "tab_active" or "tab", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
      on_click = function() self:select_page(name) end,
    })
    self.tab_indicators[index] = Primitives.image(scope, ctx, {
      name = "ImageShopTabIndicator" .. index, parent = panel, rect = Layout.from_top_left(PANEL_H, left, 128, 136, 4),
      image = Tokens.ASSET.BLOCK, color = Tokens.COLOR.GOLD, visible = index == 1, z_order = 2,
    })
  end

  Primitives.image(scope, ctx, {
    name = "ImageCurCoin", parent = panel, rect = Layout.from_top_left(PANEL_H, 808, 88, 28, 28),
    image = Tokens.ASSET.COIN, z_order = 2,
  })
  self.coin_label = Primitives.label(scope, ctx, {
    name = "LabelCurCoin", parent = panel, rect = Layout.from_top_left(PANEL_H, 844, 84, 204, 40),
    text = "0", font_size = Tokens.FONT_SIZE.BUTTON, bold = true, color = Tokens.COLOR.TEXT_GOLD_DARK,
    align_x = 0, align_y = 1, z_order = 2,
  })

  self.list_panel = Primitives.container(scope, ctx, {
    name = "ShopListPanel", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 144, LIST_W, BODY_H), z_order = 1,
  })
  local list_rect = Layout.center_in(LIST_W, BODY_H, LIST_W, BODY_H)
  self.list = ctx.create_node(scope, "EUIListView", {
    Name = "ShopList",
    Parent = self.list_panel,
    Position = Tokens.vec2(list_rect.x, list_rect.y),
    Size = Tokens.vec2(list_rect.w, list_rect.h),
    BackgroundImage = Tokens.ASSET.BLOCK,
    BackgroundOpacity = 0,
    Visible = true,
    TouchEnabled = true,
    SwallowTouchEnabled = false,
    LocalZOrder = 1,
  })
  Primitives.safe_write(self.list, "Direction", 1)
  Primitives.safe_write(self.list, "BackgroundImage", Tokens.ASSET.BLOCK)
  Primitives.safe_write(self.list, "BackgroundOpacity", 0)

  local coin_w = PANEL_W - PAD * 2
  self.coin_panel = Modal.surface(scope, ctx, panel, "ShopCoinPanel",
    Layout.from_top_left(PANEL_H, PAD, 144, coin_w, BODY_H), { z_order = 1 })
  self.hint_label = Primitives.label(scope, ctx, {
    name = "LabelCoinPageHint", parent = self.coin_panel, rect = Layout.from_top_left(BODY_H, 64, 140, coin_w - 128, 64),
    text = shop_text.coin_page_hint, font_size = Tokens.FONT_SIZE.BUTTON, color = Tokens.COLOR.TEXT_DARK,
    align_x = 1, align_y = 1, z_order = 2,
  })
  self.platform = Controls.button(scope, ctx, {
    name = "BtnOpenPlatformShop", parent = self.coin_panel, rect = Layout.from_top_left(BODY_H, (coin_w - 280) / 2, 252, 280, 64),
    text = shop_text.open_platform_shop, label_name = "LabelOpenPlatformShop", variant = "gold",
    font_size = Tokens.FONT_SIZE.BUTTON, z_order = 2,
  })

  self.detail_panel = Modal.surface(scope, ctx, panel, "ShopDetailPanel",
    Layout.from_top_left(PANEL_H, PAD + LIST_W + 16, 144, DETAIL_W, BODY_H), { z_order = 1 })
  local detail = {}
  for _, spec in ipairs(SHOP_DETAIL_LAYOUT) do
    detail[spec[1]] = Primitives.label(scope, ctx, {
      name = spec[1], parent = self.detail_panel, rect = Layout.from_top_left(BODY_H, spec[2], spec[3], spec[4], spec[5]),
      text = "", font_size = spec[6], bold = spec[7], color = spec[8], align_x = spec[9], align_y = spec[10], z_order = 2,
    })
  end
  self.detail = detail
  self.detail_icon = Primitives.image(scope, ctx, {
    name = "ImageShopDetailIcon", parent = self.detail_panel, rect = Layout.from_top_left(BODY_H, 20, 20, 64, 64),
    image = Tokens.ASSET.SLOT_WOOD_BG, visible = false, z_order = 2,
  })
  self.detail_coin = Primitives.image(scope, ctx, {
    name = "ImageShopDetailCoin", parent = self.detail_panel, rect = Layout.from_top_left(BODY_H, 96, 62, 24, 24),
    image = Tokens.ASSET.COIN, visible = false, z_order = 2,
  })

  local step_top, step_h = 308, 44
  self.qty_reset_btn = Controls.button(scope, ctx, {
    name = "BtnShopQtyReset", parent = self.detail_panel,
    rect = Layout.from_top_left(BODY_H, 24, step_top, 52, step_h),
    text = "1", label_name = "LabelShopQtyReset", variant = "surface", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function() self:set_quantity(1) end,
  })
  self.qty_minus_btn = Controls.button(scope, ctx, {
    name = "BtnShopQtyMinus", parent = self.detail_panel,
    rect = Layout.from_top_left(BODY_H, 84, step_top, 64, step_h),
    text = "-1", label_name = "LabelShopQtyMinus", variant = "surface", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function() self:step_quantity(-1) end,
  })
  self.qty_label = Primitives.label(scope, ctx, {
    name = "LabelShopQtyValue", parent = self.detail_panel,
    rect = Layout.from_top_left(BODY_H, 156, step_top, 68, step_h),
    text = "1", font_size = Tokens.FONT_SIZE.BODY, bold = true, color = Tokens.COLOR.TEXT_DARK,
    align_x = 1, align_y = 1, z_order = 2,
  })
  self.qty_plus_btn = Controls.button(scope, ctx, {
    name = "BtnShopQtyPlus", parent = self.detail_panel,
    rect = Layout.from_top_left(BODY_H, 232, step_top, 64, step_h),
    text = "+1", label_name = "LabelShopQtyPlus", variant = "surface", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function() self:step_quantity(1) end,
  })

  self.buy, self.buy_label = Controls.button(scope, ctx, {
    name = "BtnShopBuyDetail", parent = self.detail_panel, rect = Layout.from_top_left(BODY_H, 40, 368, 260, 56),
    text = shop_text.Buy, label_name = "LabelShopBuyDetail", variant = "gold",
    font_size = Tokens.FONT_SIZE.BUTTON, touch = false, z_order = 2,
  })
  self.shortfall_btn, self.shortfall_label = Controls.button(scope, ctx, {
    name = "BtnShopCoinShortfall", parent = self.detail_panel,
    rect = Layout.from_top_left(BODY_H, 20, 436, 300, 44),
    text = "", label_name = "LabelShopCoinShortfall", variant = "surface",
    font_size = Tokens.FONT_SIZE.MICRO, text_color = Tokens.COLOR.TEXT_GOLD_DARK,
    visible = false, touch = false, z_order = 2,
    on_click = function() self:on_shortfall_clicked() end,
  })
end

--- 原地更新既有商品行节点的状态（选中态、文本、图标与可点击性），严禁重建节点。
---@param handle table
---@param row table
---@param is_selected boolean
function ShopPanelNodes.update_row(handle, row, is_selected)
  handle.row_ref = row
  Controls.set_button_style(handle.button, is_selected and "selected" or "card")
  handle.button.TouchEnabled = row.selectable == true
  handle.bg.Color = Tokens.color(is_selected and Tokens.COLOR.MODAL_CARD_ACTIVE or Tokens.COLOR.MODAL_CARD)

  local icon_visible = row.icon ~= nil and row.icon ~= ""
  handle.icon.Visible = icon_visible
  if icon_visible then handle.icon.Image = row.icon end

  handle.name_lbl.Text = row.name or ""
  handle.price_lbl.Text = row.priceText or ""

  local has_new = row.newText ~= nil and row.newText ~= ""
  handle.new_lbl.Text = has_new and row.newText or ""
  handle.new_lbl.Visible = has_new

  local has_state = row.stateText ~= nil and row.stateText ~= ""
  handle.state_lbl.Text = has_state and row.stateText or ""
  handle.state_lbl.Visible = has_state
end

--- 建一行可复用的商品卡片句柄（324×36）：单层纯色平铺底板、4px 栅格横向无重叠。
---@param self table ShopPanelHandle
---@param row_scope table 切页级作用域
---@param row table
---@param index number
---@param is_selected boolean
---@return table handle
function ShopPanelNodes.create_row_handle(self, row_scope, row, index, is_selected)
  local ctx = self.ctx
  local icon_visible = row.icon ~= nil and row.icon ~= ""
  local handle = { row_ref = row, index = index }
  handle.button = Controls.button(row_scope, ctx, {
    name = "ShopRow" .. index, parent = self.list,
    rect = Layout.grid_cell(BODY_H, 0, 0, 2, index, ROW_W, ROW_H, 12, 4),
    variant = is_selected and "selected" or "card",
    icon_only = true, touch = row.selectable, z_order = 2,
    on_click = function()
      local latest = handle.row_ref
      if latest ~= nil and latest.selectable then self:select_row(index) end
    end,
  })
  handle.bg = Primitives.image(row_scope, ctx, {
    name = "ShopRowBackground" .. index, parent = handle.button, rect = Layout.center_in(ROW_W, ROW_H, ROW_W, ROW_H),
    image = Tokens.ASSET.BLOCK,
    color = is_selected and Tokens.COLOR.MODAL_CARD_ACTIVE or Tokens.COLOR.MODAL_CARD, z_order = 0,
  })
  handle.icon = Primitives.image(row_scope, ctx, {
    name = "ShopRowIcon" .. index, parent = handle.button, rect = Layout.from_top_left(ROW_H, 4, 4, 28, 28),
    image = icon_visible and row.icon or Tokens.ASSET.SLOT_WOOD_BG, visible = icon_visible, z_order = 1,
  })
  if icon_visible then handle.icon.Image = row.icon end
  Primitives.image(row_scope, ctx, {
    name = "ShopRowCoin" .. index, parent = handle.button, rect = Layout.from_top_left(ROW_H, 164, 8, 20, 20),
    image = Tokens.ASSET.COIN, z_order = 1,
  })

  handle.name_lbl = Primitives.label(row_scope, ctx, {
    name = "ShopRowName" .. index, parent = handle.button, rect = Layout.from_top_left(ROW_H, 36, 4, 124, 24),
    text = row.name, font_size = Tokens.FONT_SIZE.MICRO, bold = true, color = Tokens.COLOR.TEXT_DARK,
    align_x = 0, align_y = 1, visible = true, z_order = 1,
  })
  handle.price_lbl = Primitives.label(row_scope, ctx, {
    name = "ShopRowPrice" .. index, parent = handle.button, rect = Layout.from_top_left(ROW_H, 188, 4, 48, 24),
    text = row.priceText, font_size = Tokens.FONT_SIZE.MICRO, bold = true, color = Tokens.COLOR.TEXT_GOLD_DARK,
    align_x = 0, align_y = 1, visible = true, z_order = 1,
  })
  handle.new_lbl = Primitives.label(row_scope, ctx, {
    name = "ShopRowNew" .. index, parent = handle.button, rect = Layout.from_top_left(ROW_H, 236, 4, 32, 24),
    text = row.newText, font_size = Tokens.FONT_SIZE.MICRO, bold = true, color = Tokens.COLOR.DANGER,
    align_x = 2, align_y = 1, visible = row.newText ~= nil and row.newText ~= "", z_order = 1,
  })
  handle.state_lbl = Primitives.label(row_scope, ctx, {
    name = "ShopRowState" .. index, parent = handle.button, rect = Layout.from_top_left(ROW_H, 272, 4, 48, 24),
    text = row.stateText, font_size = Tokens.FONT_SIZE.MICRO, bold = false, color = Tokens.COLOR.TEXT_MUTED,
    align_x = 2, align_y = 1, visible = row.stateText ~= nil and row.stateText ~= "", z_order = 1,
  })
  return handle
end

return ShopPanelNodes
