-- 钓场商店面板节点构建、滚动列表与行节点原地复用（归属 L2 client.views）。

local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Widgets = require("client.ui.widgets")
local Modal = require("client.views.economy_modal")
local DialogueBoxView = require("client.views.dialogue_box")

local ShopPanelNodes = {}

local PANEL_W, PANEL_H, PAD = 1080, 680, Tokens.SPACE.PANEL_PAD
local LIST_W, VIEWPORT_H, DETAIL_W, ROW_W, ROW_H = 660, 504, 340, 324, 36
local ROW_GAP_X, ROW_GAP_Y = 12, 4

--- 根据当前页商品数量计算可滚动列表内容区高度（超过 24 项自动增高，避免负坐标越界）。
---@param item_count number|nil
---@return number
function ShopPanelNodes.compute_list_height(item_count)
  local rows = math.max(1, math.ceil(math.max(0, tonumber(item_count) or 0) / 2))
  return math.max(VIEWPORT_H, rows * ROW_H + math.max(0, rows - 1) * ROW_GAP_Y)
end

--- 同步商店列表滚动内容区高度并返回最新内容高度。
---@param self table ShopPanelHandle
---@param item_count number|nil
---@return number
function ShopPanelNodes.sync_list_height(self, item_count)
  local content_h = ShopPanelNodes.compute_list_height(item_count)
  self.list_content_h = content_h
  if self.list_scroll ~= nil then
    self.list_scroll.set_content_height(content_h)
  elseif self.list_content ~= nil then
    Layout.apply(self.list_content, Layout.rect(LIST_W / 2, content_h / 2, LIST_W, content_h))
  end
  return content_h
end

local SHOP_DETAIL_SPECS = {
  { name = "LabelShopDetailName", left = 96, top = 20, w = 224, h = 36, font_size = Tokens.FONT_SIZE.BODY, bold = true, color = Tokens.COLOR.TEXT_DARK, align_x = 0, align_y = 1 },
  { name = "LabelShopDetailPrice", left = 128, top = 60, w = 192, h = 28, font_size = Tokens.FONT_SIZE.BODY, bold = true, color = Tokens.COLOR.TEXT_GOLD_DARK, align_x = 0, align_y = 1 },
  { name = "LabelShopDetailDesc", left = 20, top = 96, w = 300, h = 128, font_size = Tokens.FONT_SIZE.CAPTION, bold = false, color = Tokens.COLOR.TEXT_DARK, align_x = 0, align_y = 0 },
  { name = "LabelShopDetailLimit", left = 20, top = 232, w = 300, h = 28, font_size = Tokens.FONT_SIZE.CAPTION, bold = false, color = Tokens.COLOR.TEXT_MUTED, align_x = 0, align_y = 1 },
  { name = "LabelShopDetailUpgrade", left = 20, top = 268, w = 300, h = 28, font_size = Tokens.FONT_SIZE.CAPTION, bold = true, color = Tokens.COLOR.TEXT_GOLD_DARK, align_x = 0, align_y = 1 },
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

  local page_items = {}
  for index, name in ipairs(self.pages) do
    page_items[index] = { id = name, name = "BtnShopPage" .. index, label_name = "LabelShopPage" .. index, text = name }
  end
  self.tabs = Widgets.tab_bar(scope, ctx, {
    parent = panel, items = page_items, active_id = self.pages[1],
    rect_fn = function(i) return Layout.from_top_left(PANEL_H, PAD + (i - 1) * 148, 84, 136, 40) end,
    on_select = function(name) self:select_page(name) end,
    indicator = {
      name_prefix = "ImageShopTabIndicator",
      rect_fn = function(i) return Layout.from_top_left(PANEL_H, PAD + (i - 1) * 148, 128, 136, 4) end,
    },
  })
  self.tab_buttons, self.tab_indicators = self.tabs.by_index, self.tabs.indicators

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
    name = "ShopListPanel", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 144, LIST_W, VIEWPORT_H), z_order = 1,
  })
  self.list_scroll = Widgets.scroll_list(scope, ctx, {
    name = "ShopList", parent = self.list_panel,
    rect = Layout.center_in(LIST_W, VIEWPORT_H, LIST_W, VIEWPORT_H),
    content_name = "ShopListContent", content_h = VIEWPORT_H,
  })
  self.list, self.list_content, self.list_content_h = self.list_scroll.list, self.list_scroll.content, VIEWPORT_H

  local coin_w = PANEL_W - PAD * 2
  self.coin_panel = Modal.surface(scope, ctx, panel, "ShopCoinPanel",
    Layout.from_top_left(PANEL_H, PAD, 144, coin_w, VIEWPORT_H), { z_order = 1 })
  self.hint_label = Primitives.label(scope, ctx, {
    name = "LabelCoinPageHint", parent = self.coin_panel, rect = Layout.from_top_left(VIEWPORT_H, 64, 140, coin_w - 128, 64),
    text = "", font_size = Tokens.FONT_SIZE.BUTTON, color = Tokens.COLOR.TEXT_DARK,
    align_x = 1, align_y = 1, visible = false, z_order = 2,
  })
  self.platform = Controls.button(scope, ctx, {
    name = "BtnOpenPlatformShop", parent = self.coin_panel, rect = Layout.from_top_left(VIEWPORT_H, (coin_w - 280) / 2, 252, 280, 64),
    text = shop_text.open_platform_shop, label_name = "LabelOpenPlatformShop", variant = "gold",
    font_size = Tokens.FONT_SIZE.BUTTON, z_order = 2,
  })

  self.detail_panel = Modal.surface(scope, ctx, panel, "ShopDetailPanel",
    Layout.from_top_left(PANEL_H, PAD + LIST_W + 16, 144, DETAIL_W, VIEWPORT_H), { z_order = 1 })
  self.detail = Widgets.labels(scope, ctx, self.detail_panel, VIEWPORT_H, SHOP_DETAIL_SPECS)
  self.detail_icon = Primitives.image(scope, ctx, {
    name = "ImageShopDetailIcon", parent = self.detail_panel, rect = Layout.from_top_left(VIEWPORT_H, 20, 20, 64, 64),
    image = Tokens.ASSET.SLOT_WOOD_BG, visible = false, z_order = 2,
  })
  self.detail_coin = Primitives.image(scope, ctx, {
    name = "ImageShopDetailCoin", parent = self.detail_panel, rect = Layout.from_top_left(VIEWPORT_H, 96, 62, 24, 24),
    image = Tokens.ASSET.COIN, visible = false, z_order = 2,
  })

  local step_top, step_h = 308, 44
  local step_btns = Widgets.button_grid(scope, ctx, {
    parent = self.detail_panel, variant = "surface", font_size = Tokens.FONT_SIZE.CAPTION,
    items = {
      { key = "reset", name = "BtnShopQtyReset", label_name = "LabelShopQtyReset", text = "1", left = 24, w = 52, on_click = function() self:set_quantity(1) end },
      { key = "minus", name = "BtnShopQtyMinus", label_name = "LabelShopQtyMinus", text = "-1", left = 84, w = 64, on_click = function() self:step_quantity(-1) end },
      { key = "plus", name = "BtnShopQtyPlus", label_name = "LabelShopQtyPlus", text = "+1", left = 232, w = 64, on_click = function() self:step_quantity(1) end },
    },
    key_of = function(it) return it.key end,
    rect_fn = function(_, it) return Layout.from_top_left(VIEWPORT_H, it.left, step_top, it.w, step_h) end,
  })
  self.qty_reset_btn, self.qty_minus_btn, self.qty_plus_btn = step_btns.reset, step_btns.minus, step_btns.plus
  self.qty_label = Primitives.label(scope, ctx, {
    name = "LabelShopQtyValue", parent = self.detail_panel,
    rect = Layout.from_top_left(VIEWPORT_H, 156, step_top, 68, step_h),
    text = "1", font_size = Tokens.FONT_SIZE.BODY, bold = true, color = Tokens.COLOR.TEXT_DARK,
    align_x = 1, align_y = 1, z_order = 2,
  })

  self.buy, self.buy_label = Controls.button(scope, ctx, {
    name = "BtnShopBuyDetail", parent = self.detail_panel, rect = Layout.from_top_left(VIEWPORT_H, 40, 368, 260, 56),
    text = shop_text.Buy, label_name = "LabelShopBuyDetail", variant = "gold",
    font_size = Tokens.FONT_SIZE.BUTTON, touch = false, z_order = 2,
  })
  self.shortfall_btn, self.shortfall_label = Controls.button(scope, ctx, {
    name = "BtnShopCoinShortfall", parent = self.detail_panel,
    rect = Layout.from_top_left(VIEWPORT_H, 20, 436, 300, 44),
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
---@param content_h number|nil 内容区自适应高度
---@return table handle
function ShopPanelNodes.create_row_handle(self, row_scope, row, index, is_selected, content_h)
  local ctx = self.ctx
  local icon_visible = row.icon ~= nil and row.icon ~= ""
  local handle = { row_ref = row, index = index }
  local list_h = content_h or self.list_content_h or VIEWPORT_H
  handle.button = Controls.button(row_scope, ctx, {
    name = "ShopRow" .. index, parent = self.list_content or self.list,
    rect = Layout.grid_cell(list_h, 0, 0, 2, index, ROW_W, ROW_H, ROW_GAP_X, ROW_GAP_Y),
    variant = is_selected and "selected" or "card",
    icon_only = true, touch = row.selectable, z_order = 2,
    on_click = function()
      local latest = handle.row_ref
      if latest ~= nil and latest.selectable then self:select_row(index) end
    end,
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

  local row_labels = Widgets.labels(row_scope, ctx, handle.button, ROW_H, {
    { key = "name_lbl", name = "ShopRowName" .. index, left = 36, top = 4, w = 124, h = 24, text = row.name, bold = true, color = Tokens.COLOR.TEXT_DARK, align_x = 0 },
    { key = "price_lbl", name = "ShopRowPrice" .. index, left = 188, top = 4, w = 48, h = 24, text = row.priceText, bold = true, color = Tokens.COLOR.TEXT_GOLD_DARK, align_x = 0 },
    { key = "new_lbl", name = "ShopRowNew" .. index, left = 236, top = 4, w = 32, h = 24, text = row.newText, bold = true, color = Tokens.COLOR.DANGER, align_x = 2, visible = row.newText ~= nil and row.newText ~= "" },
    { key = "state_lbl", name = "ShopRowState" .. index, left = 272, top = 4, w = 48, h = 24, text = row.stateText, bold = false, color = Tokens.COLOR.TEXT_MUTED, align_x = 2, visible = row.stateText ~= nil and row.stateText ~= "" },
  }, { font_size = Tokens.FONT_SIZE.MICRO, align_y = 1, z_order = 1 })
  handle.name_lbl, handle.price_lbl, handle.new_lbl, handle.state_lbl =
    row_labels.name_lbl, row_labels.price_lbl, row_labels.new_lbl, row_labels.state_lbl
  return handle
end

--- 原地刷新右侧商品详情卡片、步进器、购买按钮与金币缺口引导。
---@param self table ShopPanelHandle
---@param row table|nil
---@param model table
function ShopPanelNodes.update_detail(self, row, model)
  local detail = self.detail
  detail.LabelShopDetailName.Text = model.name
  detail.LabelShopDetailDesc.Text = model.desc
  detail.LabelShopDetailPrice.Text = model.priceText
  detail.LabelShopDetailLimit.Text = model.limitText
  detail.LabelShopDetailUpgrade.Text = model.upgradeText

  local can_step = row ~= nil and row.purchasable == true
  self.qty_label.Text = tostring(model.qty)
  Controls.set_button_enabled(self.qty_reset_btn, can_step and model.qty > 1, "surface")
  Controls.set_button_enabled(self.qty_minus_btn, can_step and model.qty > 1, "surface")
  Controls.set_button_enabled(self.qty_plus_btn, can_step and model.qty < model.max_qty, "surface")

  self.buy_label.Text = model.buyText
  Controls.set_button_style(self.buy, model.buyAction == "buy" and "gold" or "disabled")
  -- #235：Disabled=true 会关闭 TouchEnabled；锁定行保留点击以弹出原因提示，金币不足时保持禁用不自动跳页。
  self.buy.Disabled = not model.buyEnabled
  self.buy.TouchEnabled = row ~= nil and (model.buyEnabled or not row.purchasable)

  local show_shortfall = model.shortfall > 0
  self.shortfall_btn.Visible = show_shortfall
  self.shortfall_btn.TouchEnabled = show_shortfall
  if self.shortfall_label ~= nil then
    self.shortfall_label.Visible = show_shortfall
    self.shortfall_label.Text = show_shortfall and string.format("还差 %d 金币 · 去充值", model.shortfall) or ""
  end

  local icon = model.icon ~= nil and model.icon ~= ""
  self.detail_icon.Visible = row ~= nil and icon
  if icon then self.detail_icon.Image = model.icon end
  self.detail_coin.Visible = row ~= nil
end

--- 挂载店主类 NPC 底部对话框（提供「看看商品」与「离开」选项）。
---@param scope table
---@param ctx table
---@param payload table
---@param on_browse fun()
---@param on_close fun()
function ShopPanelNodes.mount_keeper_dialogue(scope, ctx, payload, on_browse, on_close)
  local speaker = tostring(payload.speaker or "钓场老板")
  local lines = payload.lines or { "欢迎光临！鱼竿、武器、饵料和背包扩容这里都有，要看看商品吗？" }
  return DialogueBoxView.mount(scope, ctx, {
    name = "PanelShopKeeper",
    title_name = "LabelShopKeeperTitle",
    body_name = "LabelShopKeeperBody",
    speaker = speaker,
    portrait_color = Tokens.COLOR.GOLD,
    lines = lines,
    backdrop_dismiss = true,
    on_close = on_close,
    choices = {
      { name = "BtnShopKeeperBrowse", text = "看看商品", variant = "gold", on_click = on_browse },
      { name = "BtnShopKeeperLeave", text = "离开", variant = "surface", on_click = on_close },
    },
  })
end

return ShopPanelNodes
