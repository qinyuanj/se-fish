local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ViewUtil = require("client.views.view_util")

local PlatformShopView = {}

local PANEL_W, PANEL_H, PAD = 928, 640, Tokens.SPACE.PANEL_PAD

---@class PlatformShopPanelHandle: table<string, any>
---@type PlatformShopPanelHandle
local PlatformShopBehavior = {}

local function goods_display_name(goods_key)
  local goods = GameCfg.Platform.Goods and GameCfg.Platform.Goods[goods_key]
  if type(goods) == "table" and type(goods.name) == "string" and goods.name ~= "" then
    return goods.name
  end
  local page = GameCfg.Platform.Placeholder and GameCfg.Platform.Placeholder.CoinPage
  for _, offer in ipairs(page and page.Offers or {}) do
    if offer.key == goods_key and type(offer.name) == "string" and offer.name ~= "" then
      return offer.name
    end
  end
  return tostring(goods_key or "")
end

local function set_result_text(self, text)
  local value = type(text) == "string" and text or ""
  self.result_label.Text = value
  self.result_label.Visible = value ~= ""
end

--- 建内容区节点：状态提示文字 + 2 列商品卡片网格。
---@param self PlatformShopPanelHandle
function PlatformShopBehavior.create_nodes(self)
  local scope, ctx = self.scope, self.ctx
  local parent = self.parent
  local area_w, area_h = self.area_w or PANEL_W, self.area_h or PANEL_H
  local pad = self.pad ~= nil and self.pad or PAD
  local top_y = self.top_offset ~= nil and self.top_offset or 84
  if parent == nil then
    parent = Modal.panel(scope, ctx, "ScreenPlatform", "地图商店", {
      width = PANEL_W, height = PANEL_H, close_name = "BtnPlatformClose", modal_id = "platform",
    })
    self.panel = parent
  end

  local content_w = area_w - pad * 2
  self.result_label = Primitives.label(scope, ctx, {
    name = "LabelPlatformResult", parent = parent, rect = Layout.from_top_left(area_h, pad, top_y, content_w, 40),
    text = "", font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.TEXT_DARK, align_x = 1, align_y = 1, z_order = 2,
  })
  self.result_label.Visible = false

  local definitions = {}
  local page = GameCfg.Platform.Placeholder and GameCfg.Platform.Placeholder.CoinPage
  for _, offer in ipairs(page and page.Offers or {}) do definitions[#definitions + 1] = offer end
  for _, key in ipairs({ "adrenaline1", "adrenaline5" }) do
    local row = GameCfg.Platform.Goods[key]
    definitions[#definitions + 1] = { key = key, name = row.name, beans = row.beans }
  end

  local col_gap = 24
  local cell_w = Layout.snap4(math.floor((content_w - col_gap) / 2), 240)
  for index, offer in ipairs(definitions) do
    self.buttons[offer.key] = Controls.button(scope, ctx, {
      name = "BtnPlatformOffer_" .. offer.key, parent = parent,
      rect = Layout.grid_cell(area_h, pad, top_y + 56, 2, index, cell_w, 72, col_gap, 20),
      text = offer.name or offer.key, variant = "gold", font_size = Tokens.FONT_SIZE.BODY, z_order = 2,
      on_click = function() self:send_action(offer.key) end,
    })
  end
  self:refresh_buttons()
end

PlatformShopBehavior.notify = ViewUtil.notify

---@param self PlatformShopPanelHandle
function PlatformShopBehavior.refresh_buttons(self)
  local actions, awaiting = self.actions, self.awaiting
  for key, button in pairs(self.buttons) do
    local active = actions[key] ~= nil and not awaiting
    button.Visible = active
    Controls.set_button_enabled(button, active, "gold")
  end
end

---@param self PlatformShopPanelHandle
---@param offer_key string
function PlatformShopBehavior.send_action(self, offer_key)
  local action = self.actions[offer_key]
  if not action or self.awaiting then return end
  self.seq = self.seq + 1
  self.request_seq, self.awaiting = self.seq, true
  self:refresh_buttons()
  if type(self.services.send_platform) == "function" then
    self.services.send_platform({ action = action, goods = offer_key, seq = self.seq })
  end
end

local function apply_shop_offers(self, result)
  self.awaiting = false
  for key in pairs(self.buttons) do self.actions[key] = nil end
  local next_action = result.action == "CoinShop" and "BuyCoin" or "Purchase"
  for _, offer in ipairs(result.offers or {}) do
    ---@type table|userdata|nil
    local button = self.buttons[offer.key]
    if button then
      self.actions[offer.key] = next_action
      Controls.set_button_text(button, string.format("%s（%s）", offer.name or offer.key, tostring(offer.price or offer.beans or 0)))
    end
  end
  set_result_text(self, result.notice or "")
end

local OK_HANDLERS = {
  CoinShop = apply_shop_offers,
  AdrenalineShop = apply_shop_offers,
  CoinGrant = function(self, result)
    self.awaiting = false
    set_result_text(self, string.format("金币 +%d", result.coin or 0))
  end,
  Grant = function(self, result)
    self.awaiting = false
    local text = string.format("购买成功：%s", goods_display_name(result.goods))
    if (result.overflow or 0) > 0 then
      text = text .. string.format("；%d 件落在面前地上", result.overflow)
      self:notify(result.deliveryPending and "商品稍后发放，请稍候" or "背包已满，多出的物品掉在面前地上了")
    end
    set_result_text(self, text)
  end,
}

---@param self PlatformShopPanelHandle
---@param es table EffectScope
function PlatformShopBehavior.on_result_projection(self, es)
  local result = es:d(self.ctx.store.platform_result)
  if type(result) ~= "table" then return end
  if self.awaiting and result.seq and self.request_seq and result.seq ~= self.request_seq then return end
  if result.ok then
    local handler = OK_HANDLERS[result.action]
    if handler then handler(self, result) end
  else
    self.awaiting = result.deliveryPending == true or result.reason == "unknown"
    local text = result.text or GameCfg.Platform.ReasonText[result.reason]
      or GameCfg.Platform.UnavailableText
    set_result_text(self, text)
    self:notify(text)
  end
  self:refresh_buttons()
end

--- 挂载地图商店内容区（供统一菜单商城页与独立弹窗复用）。
---@param scope table
---@param ctx table
---@param parent any
---@param opts table|nil { width?, height?, pad?, top_offset? }
---@return PlatformShopPanelHandle
function PlatformShopView.mount_content(scope, ctx, parent, opts)
  opts = opts or {}
  ---@type PlatformShopPanelHandle
  return ViewUtil.mount_panel(scope, ctx, PlatformShopBehavior, {
    parent = parent,
    area_w = opts.width or PANEL_W,
    area_h = opts.height or PANEL_H,
    pad = opts.pad ~= nil and opts.pad or PAD,
    top_offset = opts.top_offset ~= nil and opts.top_offset or 8,
    seq = 0, awaiting = false, buttons = {}, actions = {},
  }, { name = "PlatformResultProjection", method = "on_result_projection" })
end

local function mount(scope, ctx)
  ---@type PlatformShopPanelHandle
  return ViewUtil.mount_panel(scope, ctx, PlatformShopBehavior, {
    seq = 0, awaiting = false, buttons = {}, actions = {},
  }, { name = "PlatformResultProjection", method = "on_result_projection" })
end

function PlatformShopView.entry_spec()
  return {
    name = "PlatformShopEntry",
    mount = function(scope, ctx)
      local services = ctx.services or {}
      local rect = type(services.hud_entry_rect) == "function" and services.hud_entry_rect("ShopEntry") or nil
      local btn = Controls.button(scope, ctx, {
        name = "BtnMapShopEntry", parent = ctx.root_node, rect = rect or Layout.rect(100, 220, 112, 48),
        text = "地图商店", variant = "hud", font_size = Tokens.FONT_SIZE.BODY, z_order = Tokens.Z.HUD_CONTENT,
        on_click = function()
          if type(services.open_modal) == "function" then services.open_modal("platform") end
          if type(services.send_platform) == "function" then services.send_platform({ action = "OpenCoinShop" }) end
        end,
      })
      if rect then Layout.apply(btn, rect) end
    end,
  }
end

function PlatformShopView.modal_spec()
  return mount
end

return PlatformShopView
