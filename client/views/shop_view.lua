local GameCfg = require("common.game_cfg")
local BodyScale = require("common.body_scale")
local Spoke = require("common.packages.spoke.api")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ShopPanelNodes = require("client.views.shop_panel_nodes")
local ViewUtil = require("client.views.view_util")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local DialogueBoxView = require("client.views.dialogue_box_view")

local State = Spoke.State
local ShopView = {}

ShopView.fail_text = {
  coin = "金币不足，可在金币页打开地图商店购买金币",
  full = "背包已满", max = "已升至上限", range = "离钓场老板太远了",
  item = "这件商品暂不出售", limit = "该商品已达购买次数上限",
  level = "请先完成前一级升级", stand = "需要更高等级摊位",
}

ShopView.shop_text = {
  close = "关闭", Buy = "购买",
  go_platform_shop = "去地图商店", open_platform_shop = "打开地图商店",
  coin_page_hint = "金币可在地图商店购买",
  platform_unavailable = "地图商店暂不可用，可返回其他分页",
  platform_open_failed = "打开地图商店失败，可稍后重试或返回其他分页",
  platform_opened = "已请求打开地图商店，请在地图商店内完成操作",
  New = "新品", owned = "已购", no_limit = "不限购",
  stand_locked = "需 %d 级摊位", limit_text = "已购 %d / %d 次",
  upgrade_target = "当前 %d 级，买完升到 %d 级", upgrade_owned = "当前 %d 级，本行已购买",
}

local function shop_anchor_name(entry)
  return entry.name or (entry.stand and entry.stand.AnchorName)
end

local function shop_key(entry)
  return "shop:" .. tostring(shop_anchor_name(entry))
end

function ShopView.bubble_spec(options)
  options = type(options) == "table" and options or {}
  return {
    items = function(es, store)
      InteractPromptArbiter.watch(es)
      local position, character = es:d(store.position), es:d(store.local_character)
      local radius = BodyScale.interaction_radius(character, GameCfg.Shop.Radius)
      local radius_sq = radius * radius
      local list = {}
      for _, entry in ipairs(options.anchors or {}) do
        local dist_sq = entry.stand and ViewUtil.distance_sq_xz(position, entry.position) or nil
        if dist_sq ~= nil and dist_sq <= radius_sq
          and InteractPromptArbiter.is_exclusive(position, character, shop_anchor_name(entry)) then
          list[#list + 1] = entry
        end
      end
      return list
    end,
    key_of = shop_key,
    mount = function(scope, ctx, item_signal)
      local entry = item_signal:now()
      local key = shop_key(entry)
      local anchor_name = tostring(shop_anchor_name(entry))
      local node = ViewUtil.create_anchor_scene_node(scope, ctx, entry, GameCfg.Shop.BubbleHeight, "shop",
        "SceneNodeShop_" .. anchor_name)
      Controls.button(scope, ctx, {
        name = "BtnShopEnter_" .. anchor_name, parent = node, rect = Layout.rect(84, 28, 168, 52),
        text = InteractPromptArbiter.facility_prompt("shop"), variant = "hud_gold", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
        on_click = function() Modal.open_modal(ctx, "shop", { stand = entry.stand, bubbleKey = key }) end,
      })
      scope:on_cleanup(function()
        local payload = ctx.store.modal_payload:now()
        if ctx.store.active_modal:now() == "shop" and type(payload) == "table" and payload.bubbleKey == key then
          Modal.close_modal(ctx, "shop")
        end
      end)
    end,
  }
end

local function shop_state(ctx)
  return ctx.store.shop and ctx.store.shop:now() or nil
end

local function row_state(goods, level, current, purchases)
  if goods.MinShopLevel > level then
    return "locked", "stand", string.format(ShopView.shop_text.stand_locked, goods.MinShopLevel)
  end
  if goods.Upgrade then
    local cur = current or 0
    if goods.Upgrade.level <= cur then return "owned", "level", ShopView.shop_text.owned end
    if goods.Upgrade.level > cur + 1 then return "locked", "level", ShopView.fail_text.level end
  end
  local limit = goods.PurchaseLimit or 0
  if limit > 0 and ((purchases and purchases[goods.Number]) or 0) >= limit then
    return "owned", "limit", ShopView.shop_text.owned
  end
  return "buy", nil, ""
end

local function build_rows(ctx, page, level)
  local rows = {}
  local shop = shop_state(ctx) or {}
  for index, goods in ipairs(GameCfg.Shop.list_for_page(level, page, true)) do
    local current = nil
    if goods.Upgrade then
      local kind = goods.Upgrade.kind
      if kind == "backpack" then
        local item_bar = ctx.store.item_bar:now() or {}
        current = math.max(shop.upgrade_level or 0, item_bar.upgrade_level or 0)
      else
        current = shop.upgrade_levels and shop.upgrade_levels[kind] or 0
      end
    end
    local state, reason, state_text = row_state(goods, level, current, shop.purchases)
    local def = goods.ItemId and GameCfg.Items.Definitions[goods.ItemId]
    rows[index] = {
      index = index, number = goods.Number, goods = goods, name = goods.Name,
      priceText = tostring(goods.Price), state = state, reason = reason, stateText = state_text,
      upgrade_level = current, isNew = goods.MinShopLevel == level,
      newText = goods.MinShopLevel == level and ShopView.shop_text.New or "",
      icon = def and def.Icon or nil, selectable = state ~= "owned", purchasable = state == "buy",
    }
  end
  return rows
end

local MAX_STEPPER_QTY = 99

local function max_qty_for_row(ctx, row)
  if not row or not row.purchasable then return 1 end
  local goods = row.goods
  if goods.Upgrade ~= nil then return 1 end
  local limit = goods.PurchaseLimit or 0
  if limit > 0 then
    local shop = shop_state(ctx) or {}
    local bought = (shop.purchases and shop.purchases[row.number]) or 0
    return math.max(1, limit - bought)
  end
  return MAX_STEPPER_QTY
end

local function detail_of(ctx, row, qty)
  if not row then
    return {
      name = "", desc = "", priceText = "", limitText = "", upgradeText = "",
      buyText = ShopView.shop_text.Buy, buyEnabled = false, shortfall = 0, qty = 1, max_qty = 1,
    }
  end
  local goods = row.goods
  local shop = shop_state(ctx) or {}
  local max_qty = max_qty_for_row(ctx, row)
  local clamped_qty = math.max(1, math.min(max_qty, math.floor(tonumber(qty) or 1)))
  local total_price = (goods.Price or 0) * clamped_qty
  local coin = ctx.store.coin:now()
  ---@type number
  local shortfall = 0
  local action = nil
  if row.purchasable then
    if coin < total_price then
      action = "coin"
      shortfall = total_price - coin
    else
      action = "buy"
    end
  end
  local limit = goods.PurchaseLimit or 0
  local bought = (shop.purchases and shop.purchases[row.number]) or 0
  local upgrade_text = ""
  if goods.Upgrade then
    local cur = row.upgrade_level or 0
    upgrade_text = cur >= goods.Upgrade.level
      and string.format(ShopView.shop_text.upgrade_owned, cur)
      or string.format(ShopView.shop_text.upgrade_target, cur, goods.Upgrade.level)
  end
  local buy_text = action == "buy" and ShopView.shop_text.Buy
    or (action == "coin" and ShopView.shop_text.Buy or row.stateText)
  return {
    number = row.number, name = row.name, desc = goods.Desc or "", icon = row.icon,
    priceText = tostring(total_price),
    limitText = limit <= 0 and ShopView.shop_text.no_limit or string.format(ShopView.shop_text.limit_text, bought, limit),
    upgradeText = upgrade_text,
    buyText = buy_text,
    buyAction = action,
    buyEnabled = action == "buy",
    shortfall = shortfall,
    qty = clamped_qty,
    max_qty = max_qty,
  }
end

---@class ShopPanelHandle: table<string, any>
---@type ShopPanelHandle
local ShopBehavior = {}

---@param self ShopPanelHandle
---@return table[]
function ShopBehavior.current_rows(self)
  if self.page:now() == self.coin_page then return {} end
  return build_rows(self.ctx, self.page:now(), self.level)
end

---@param self ShopPanelHandle
---@param name string
function ShopBehavior.select_page(self, name)
  local page, selected, hint, quantity = self.page, self.selected, self.hint, self.quantity
  SpokeRuntime.batch(function()
    page:set(name)
    selected:set(nil)
    quantity:set(1)
    if name == self.coin_page then hint:set(ShopView.shop_text.coin_page_hint) end
  end)
end

---@param self ShopPanelHandle
---@param index number
function ShopBehavior.select_row(self, index)
  SpokeRuntime.batch(function()
    self.selected:set(index)
    self.quantity:set(1)
  end)
end

---@param self ShopPanelHandle
---@param value number
function ShopBehavior.set_quantity(self, value)
  local row = self:current_rows()[self.selected:now() or 0]
  local max_qty = max_qty_for_row(self.ctx, row)
  local next_qty = math.max(1, math.min(max_qty, math.floor(tonumber(value) or 1)))
  self.quantity:set(next_qty)
end

---@param self ShopPanelHandle
---@param delta number
function ShopBehavior.step_quantity(self, delta)
  self:set_quantity((self.quantity:now() or 1) + delta)
end

---@param self ShopPanelHandle
function ShopBehavior.create_nodes(self)
  ShopPanelNodes.create_nodes(self, ShopView.shop_text)
end

--- 切页时构建本页商品行节点（只依赖 self.page，同页选中/余额变化不重建行）。
---@param self ShopPanelHandle
---@param es table EffectScope
function ShopBehavior.on_page_rows(self, es)
  local current_page = es:d(self.page)
  self.row_handles = {}
  es:on_cleanup(function() self.row_handles = {} end)
  if current_page == self.coin_page then return end
  local rows = build_rows(self.ctx, current_page, self.level)
  local sel = self.selected:now()
  for index, row in ipairs(rows) do
    self.row_handles[index] = ShopPanelNodes.create_row_handle(self, es, row, index, index == sel)
  end
end

--- 商品行与详情投影：原地刷新既有行状态、页签高亮、步进器与详情文案，严禁重建行节点。
---@param es table EffectScope
function ShopBehavior.on_rows_and_detail(self, es)
  local ctx = self.ctx
  local current_page = es:d(self.page)
  local current_selected = es:d(self.selected)
  local current_qty = es:d(self.quantity)
  local coin = es:d(ctx.store.coin)
  es:d(ctx.store.item_bar)
  if ctx.store.shop then es:d(ctx.store.shop) end
  self.coin_label.Text = tostring(coin)

  local on_coin = current_page == self.coin_page
  self.list_panel.Visible = not on_coin
  self.coin_panel.Visible = on_coin
  self.detail_panel.Visible = not on_coin
  self.hint_label.Text = es:d(self.hint) or ""

  for index, name in ipairs(self.pages) do
    local is_active = name == current_page
    if self.tab_buttons[index] then Controls.set_button_style(self.tab_buttons[index], is_active and "tab_active" or "tab") end
    if self.tab_indicators[index] then self.tab_indicators[index].Visible = is_active end
  end

  local rows = self:current_rows()
  for index, row in ipairs(rows) do
    local handle = self.row_handles[index]
    if handle ~= nil then
      ShopPanelNodes.update_row(handle, row, index == current_selected)
    end
  end

  local row = rows[current_selected or 0]
  local model = detail_of(ctx, row, current_qty)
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

--- 详情购买按钮：不可买提示原因，金币不足不自动跳页，余额足够按步进数量发 Buy。
function ShopBehavior.on_buy_clicked(self)
  local ctx = self.ctx
  local row = self:current_rows()[self.selected:now() or 0]
  if not row then return end
  if not row.purchasable then ViewUtil.notify(ctx, ShopView.fail_text[row.reason]) return end
  local max_qty = max_qty_for_row(ctx, row)
  local qty = math.max(1, math.min(max_qty, math.floor(tonumber(self.quantity:now()) or 1)))
  local total_price = (row.goods.Price or 0) * qty
  if ctx.store.coin:now() < total_price then return end
  local services = ctx.services or {}
  if type(services.send_shop) ~= "function" then return end
  for _ = 1, qty do
    local seq = type(services.next_seq) == "function" and services.next_seq() or 1
    services.send_shop({ action = "Buy", number = row.number, seq = seq })
  end
end

--- 金币不足小字点击：跳转商城充值（优先调用 open_platform_shop，否则切金币页）。
---@param self ShopPanelHandle
function ShopBehavior.on_shortfall_clicked(self)
  local open = self.ctx.services and self.ctx.services.open_platform_shop
  if type(open) == "function" then
    self:on_platform_clicked()
  else
    self:select_page(self.coin_page)
  end
end

--- 打开地图商店：按 pcall 结果写提示，失败时打日志。
---@param self ShopPanelHandle
function ShopBehavior.on_platform_clicked(self)
  local open = self.ctx.services and self.ctx.services.open_platform_shop
  if type(open) ~= "function" then self.hint:set(ShopView.shop_text.platform_unavailable); return end
  local ok, opened = pcall(open)
  if not ok then
    self.hint:set(ShopView.shop_text.platform_open_failed)
    print("[ShopView] 打开地图商店失败", tostring(opened))
  else
    self.hint:set(opened == false and ShopView.shop_text.platform_unavailable or ShopView.shop_text.platform_opened)
  end
end

local function mount(scope, ctx)
  local payload = ctx.store.modal_payload:now() or {}
  local pages = GameCfg.Shop.Pages
  local coin_page = pages[#pages]
  ---@type ShopPanelHandle
  local self = ViewUtil.merge_methods({
    scope = scope, ctx = ctx,
    level = payload.stand and payload.stand.Level or GameCfg.Shop.Stands[1].Level,
    pages = pages, coin_page = coin_page,
    page = State.new("ShopView.page", pages[1]),
    selected = State.new("ShopView.selected", nil),
    quantity = State.new("ShopView.quantity", 1),
    hint = State.new("ShopView.hint", ShopView.shop_text.coin_page_hint),
    tab_buttons = {}, tab_indicators = {}, detail = {}, row_handles = {},
  }, ShopBehavior)
  self:create_nodes()

  scope:effect("ShopPageRows", function(es) self:on_page_rows(es) end)
  scope:effect("ShopRowsAndDetail", function(es) self:on_rows_and_detail(es) end)
  ctx.connect(scope, self.buy.OnClicked, function() self:on_buy_clicked() end)
  ctx.connect(scope, self.platform.OnClicked, function() self:on_platform_clicked() end)
end

function ShopView.modal_spec()
  return mount
end

--- 店主类 NPC 底部对话框（提供「看看商品」选项进入商店）。
function ShopView.keeper_dialogue_spec()
  return function(scope, ctx)
    local payload = ctx.store.modal_payload:now() or {}
    local speaker = tostring(payload.speaker or "钓场老板")
    local lines = payload.lines or { "欢迎光临！鱼竿、武器、饵料和背包扩容这里都有，要看看商品吗？" }
    DialogueBoxView.mount(scope, ctx, {
      name = "PanelShopKeeper",
      title_name = "LabelShopKeeperTitle",
      body_name = "LabelShopKeeperBody",
      speaker = speaker,
      portrait_text = "店",
      portrait_color = Tokens.COLOR.GOLD,
      lines = lines,
      backdrop_dismiss = true,
      on_close = function() Modal.close_modal(ctx, "shop_keeper") end,
      choices = {
        {
          name = "BtnShopKeeperBrowse",
          text = "看看商品",
          variant = "gold",
          on_click = function()
            Modal.open_modal(ctx, "shop", { stand = payload.stand, bubbleKey = payload.bubbleKey })
          end,
        },
        {
          name = "BtnShopKeeperLeave",
          text = "离开",
          variant = "surface",
          on_click = function() Modal.close_modal(ctx, "shop_keeper") end,
        },
      },
    })
  end
end

local function shop_result_text(result)
  if not result.ok then return ShopView.fail_text[result.reason] or "购买失败" end
  if result.action == "UpgradeStorage" then
    local lvl = result.level
    local bp = lvl == #GameCfg.Items.UpgradePrices and GameCfg.Items.MaxBackpackSlots
      or (GameCfg.Items.InitialBackpackSlots + lvl * GameCfg.Items.BackpackSlotsPerUpgrade)
    return "扩容成功：道具栏 " .. tostring(GameCfg.Items.InitialItemBarSlots + lvl) .. " 格，背包 " .. tostring(bp) .. " 格"
  end
  local def = result.itemId and GameCfg.Items.Definitions[result.itemId] or nil
  return "购买成功：" .. tostring(result.name or def and def.Name or result.itemId) .. "，花费 " .. tostring(result.price) .. " 金币"
end

function ShopView.presentation_spec()
  return {
    name = "ShopPresentation",
    mount = function(scope, ctx)
      scope:subscribe(ctx.store.on_server_event, function(event)
        if event.channel == "ShopResult" and type(event.payload) == "table" then
          ViewUtil.notify(ctx, shop_result_text(event.payload))
        end
      end)
    end,
  }
end

return ShopView
