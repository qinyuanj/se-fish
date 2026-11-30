local GameCfg = require("common.game_cfg")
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

--- 建面板节点：浅奶白底板 + 顶部提示卡片 + 2 列商品卡片网格。
---@param self PlatformShopPanelHandle
function PlatformShopBehavior.create_nodes(self)
  local scope, ctx = self.scope, self.ctx
  local panel = Modal.panel(scope, ctx, "ScreenPlatform", "地图商店", {
    width = PANEL_W, height = PANEL_H, close_name = "BtnPlatformClose", modal_id = "platform",
  })
  self.panel = panel

  local content_w = PANEL_W - PAD * 2
  local result_card = Modal.surface(scope, ctx, panel, "PlatformResultCard",
    Layout.from_top_left(PANEL_H, PAD, 84, content_w, 72), { z_order = 1 })
  self.result_label = Primitives.label(scope, ctx, {
    name = "LabelPlatformResult", parent = result_card, rect = Layout.from_top_left(72, 20, 12, content_w - 40, 48),
    text = "请选择商品", font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.TEXT_DARK, align_x = 1, align_y = 1, z_order = 2,
  })

  local definitions = {}
  local page = GameCfg.Platform.Placeholder and GameCfg.Platform.Placeholder.CoinPage
  for _, offer in ipairs(page and page.Offers or {}) do definitions[#definitions + 1] = offer end
  for _, key in ipairs({ "adrenaline1", "adrenaline5" }) do
    local row = GameCfg.Platform.Goods[key]
    definitions[#definitions + 1] = { key = key, name = row.name, beans = row.beans }
  end

  for index, offer in ipairs(definitions) do
    self.buttons[offer.key] = Controls.button(scope, ctx, {
      name = "BtnPlatformOffer_" .. offer.key, parent = panel,
      rect = Layout.grid_cell(PANEL_H, PAD, 176, 2, index, 420, 72, 24, 20),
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
  self.result_label.Text = result.notice or "请选择商品"
end

local OK_HANDLERS = {
  CoinShop = apply_shop_offers,
  AdrenalineShop = apply_shop_offers,
  CoinGrant = function(self, result)
    self.awaiting = false
    self.result_label.Text = string.format("金币 +%d", result.coin or 0)
  end,
  Grant = function(self, result)
    self.awaiting = false
    self.result_label.Text = string.format("购买成功：%s", tostring(result.goods))
    if (result.overflow or 0) > 0 then
      self.result_label.Text = self.result_label.Text .. string.format("；%d 件落在面前地上", result.overflow)
      self:notify(result.deliveryPending and "商品已记录，落地交付待恢复" or "背包已满，溢出商品落在面前地上")
    end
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
    self.result_label.Text = result.text or GameCfg.Platform.ReasonText[result.reason]
      or GameCfg.Platform.UnavailableText
    self:notify(self.result_label.Text)
  end
  self:refresh_buttons()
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
