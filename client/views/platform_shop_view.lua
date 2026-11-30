local GameCfg = require("common.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ViewUtil = require("client.views.view_util")

local PlatformShopView = {}

local PANEL_W = 928
local PANEL_H = 640
local PAD = Tokens.SPACE.PANEL_PAD

--- 商品清单：占位页 CoinPage 的 Offer 加两种肾上腺素商品。
---@return table[]
local function platform_definitions()
  local definitions = {}
  local page = GameCfg.Platform.Placeholder and GameCfg.Platform.Placeholder.CoinPage
  for _, offer in ipairs(page and page.Offers or {}) do definitions[#definitions + 1] = offer end
  for _, key in ipairs({ "adrenaline1", "adrenaline5" }) do
    local row = GameCfg.Platform.Goods[key]
    definitions[#definitions + 1] = { key = key, name = row.name, beans = row.beans }
  end
  return definitions
end

-- 地图商店面板句柄：面板节点、请求序号与可买动作表都留在句柄上。
---@class PlatformShopPanelHandle: table<string, any>
---@type PlatformShopPanelHandle
local PlatformShopBehavior = {}

--- 建面板节点：浅奶白底板 + 顶部提示卡片 + 2 列商品卡片网格。
---@param self PlatformShopPanelHandle
function PlatformShopBehavior.create_nodes(self)
  local scope, ctx = self.scope, self.ctx
  local panel = Modal.panel(scope, ctx, "ScreenPlatform", "地图商店", {
    width = PANEL_W,
    height = PANEL_H,
    close_name = "BtnPlatformClose",
    modal_id = "platform",
  })
  self.panel = panel

  local content_w = PANEL_W - PAD * 2
  local result_card = Modal.surface(scope, ctx, panel, "PlatformResultCard",
    Layout.from_top_left(PANEL_H, PAD, 84, content_w, 72), { z_order = 1 })
  self.result_label = Primitives.label(scope, ctx, {
    name = "LabelPlatformResult",
    parent = result_card,
    rect = Layout.from_top_left(72, 20, 12, content_w - 40, 48),
    text = "请选择商品",
    font_size = Tokens.FONT_SIZE.BODY,
    bold = true,
    color = Tokens.COLOR.TEXT_DARK,
    align_x = 1,
    align_y = 1,
    z_order = 2,
  })

  for index, offer in ipairs(platform_definitions()) do
    local rect = Layout.grid_cell(PANEL_H, PAD, 176, 2, index, 420, 72, 24, 20)
    self.buttons[offer.key] = Controls.button(scope, ctx, {
      name = "BtnPlatformOffer_" .. offer.key,
      parent = panel,
      rect = rect,
      text = offer.name or offer.key,
      variant = "gold",
      font_size = Tokens.FONT_SIZE.BODY,
      z_order = 2,
      on_click = function()
        self:send_action(offer.key)
      end,
    })
  end
  self:refresh_buttons()
end

--- 面板提示统一走 ViewUtil.notify（services.notify 缺失或文本为空时忽略）。
PlatformShopBehavior.notify = ViewUtil.notify

--- 按当前可买动作刷新商品按钮的可见与可用状态。
---@param self PlatformShopPanelHandle
function PlatformShopBehavior.refresh_buttons(self)
  local actions = self.actions
  local awaiting = self.awaiting
  for key, button in pairs(self.buttons) do
    local active = actions[key] ~= nil and not awaiting
    button.Visible = active
    Controls.set_button_enabled(button, active, "gold")
  end
end

--- 商品按钮：按该商品当前的 action 发一次上行。
---@param self PlatformShopPanelHandle
---@param offer_key string
function PlatformShopBehavior.send_action(self, offer_key)
  local action = self.actions[offer_key]
  if not action or self.awaiting then return end
  self.seq = self.seq + 1
  self.request_seq = self.seq
  self.awaiting = true
  self:refresh_buttons()
  local services = self.services
  if type(services.send_platform) == "function" then
    services.send_platform({ action = action, goods = offer_key, seq = self.seq })
  end
end

--- 判断回包是不是上一轮的旧请求：只在等待态且两侧序号都齐时比较。
---@param self PlatformShopPanelHandle
---@param result table 商店回包
---@return boolean
local function is_stale_result(self, result)
  if not self.awaiting or not result.seq or not self.request_seq then return false end
  return result.seq ~= self.request_seq
end

--- 清空上一轮的可买动作表。
---@param self PlatformShopPanelHandle
local function clear_actions(self)
  for key in pairs(self.buttons) do self.actions[key] = nil end
end

--- 商店条目的购买动作名。
---@param action string 回包动作
---@return string
local function offer_action(action)
  return action == "CoinShop" and "BuyCoin" or "Purchase"
end

--- 商店条目的按钮文案：名称（价格）。
---@param offer table 可买条目
---@return string
local function offer_button_text(offer)
  return string.format("%s（%s）", offer.name or offer.key, tostring(offer.price or offer.beans or 0))
end

--- 商店可买：按回包的可买清单重建动作表与结果行。
---@param self PlatformShopPanelHandle
---@param result table 商店回包
local function apply_shop_offers(self, result)
  self.awaiting = false
  clear_actions(self)
  for _, offer in ipairs(result.offers or {}) do
    ---@type table|userdata|nil
    local button = self.buttons[offer.key]
    if button then
      self.actions[offer.key] = offer_action(result.action)
      Controls.set_button_text(button, offer_button_text(offer))
    end
  end
  self.result_label.Text = result.notice or "请选择商品"
end

--- 金币兑换回包：结果行。
---@param self PlatformShopPanelHandle
---@param result table 商店回包
local function apply_coin_grant(self, result)
  self.awaiting = false
  self.result_label.Text = string.format("金币 +%d", result.coin or 0)
end

--- 购买成功：结果行与溢出提示。
---@param self PlatformShopPanelHandle
---@param result table 商店回包
local function apply_grant_result(self, result)
  self.awaiting = false
  self.result_label.Text = string.format("购买成功：%s", tostring(result.goods))
  if (result.overflow or 0) > 0 then
    self.result_label.Text = self.result_label.Text .. string.format("；%d 件落在面前地上", result.overflow)
    self:notify(result.deliveryPending and "商品已记录，落地交付待恢复" or "背包已满，溢出商品落在面前地上")
  end
end

--- 商店失败：等待态与原因文本。
---@param self PlatformShopPanelHandle
---@param result table 商店回包
local function apply_failed_result(self, result)
  self.awaiting = result.deliveryPending == true or result.reason == "unknown"
  self.result_label.Text = result.text or GameCfg.Platform.ReasonText[result.reason]
    or GameCfg.Platform.UnavailableText
  self:notify(self.result_label.Text)
end

--- 成功回包按 action 分派到的结果行处理。
local OK_HANDLERS = {
  CoinShop = apply_shop_offers,
  AdrenalineShop = apply_shop_offers,
  CoinGrant = apply_coin_grant,
  Grant = apply_grant_result,
}

--- 成功回包分派到对应的结果行处理；未知 action 不动结果行。
---@param self PlatformShopPanelHandle
---@param result table 商店回包
local function dispatch_ok_result(self, result)
  local handler = OK_HANDLERS[result.action]
  if handler then handler(self, result) end
end

--- 商店回包投影：序号去重、按 action 更新可买表与结果行。
---@param self PlatformShopPanelHandle
---@param es table EffectScope
function PlatformShopBehavior.on_result_projection(self, es)
  local result = es:d(self.ctx.store.platform_result)
  if type(result) ~= "table" then return end
  if is_stale_result(self, result) then return end
  if result.ok then
    dispatch_ok_result(self, result)
  else
    apply_failed_result(self, result)
  end
  self:refresh_buttons()
end

--- 挂载地图商店：造句柄、建节点、接回包投影。
---@param scope table
---@param ctx table
local function mount(scope, ctx)
  ---@type PlatformShopPanelHandle
  return ViewUtil.mount_panel(scope, ctx, PlatformShopBehavior, {
    seq = 0, request_seq = nil, awaiting = false, buttons = {}, actions = {},
    panel = nil, result_label = nil,
  }, { name = "PlatformResultProjection", method = "on_result_projection" })
end

function PlatformShopView.entry_spec()
  return {
    name = "PlatformShopEntry",
    mount = function(scope, ctx)
      local services = ctx.services or {}
      local rect = type(services.hud_entry_rect) == "function" and services.hud_entry_rect("ShopEntry") or nil
      local btn = Controls.button(scope, ctx, {
        name = "BtnMapShopEntry",
        parent = ctx.root_node,
        rect = rect or Layout.rect(100, 220, 112, 48),
        text = "地图商店",
        variant = "hud",
        font_size = Tokens.FONT_SIZE.BODY,
        z_order = Tokens.Z.HUD_CONTENT,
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
