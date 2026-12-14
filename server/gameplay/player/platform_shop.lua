local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local PlayerBehaviorKit = require("server.gameplay.player.behavior_kit")

local PlayerPlatformShop = {}
local PlatformShopBehavior = {}

local function debug_enabled() return GameCfg.Debug and GameCfg.Debug.Enabled == true end

local function placeholder_allowed()
  local value = GameCfg.platform_placeholder()
  return value and value.Enabled == true and (debug_enabled() or value.AllowInPublish == true) or false
end

local function closed_reason()
  local value = GameCfg.platform_placeholder()
  return value and value.Enabled == true and "not_open" or "unavailable"
end

local function closed_text(reason)
  return reason == "not_open" and GameCfg.Platform.NotOpenText or GameCfg.Platform.UnavailableText
end

local function coin_amount(offer)
  local value = GameCfg.platform_placeholder()
  local unit = value and value.CoinPage and value.CoinPage.CoinPerUnit
  if type(offer) ~= "table" or type(offer.price) ~= "number" or type(unit) ~= "number" or unit <= 0 then return nil end
  return math.floor(offer.price * unit + 0.5)
end

local bucket, mount = PlayerBehaviorKit.install_intent_flow(PlatformShopBehavior, {
  env_field = "platform_shop_env",
  bucket_key = "platformShop",
  tag = "PlayerPlatformShop",
  channel = Protocol.S2C.PlatformResult,
  paid_kind = "platform:paid",
  settle_kind = function(intent) return intent.kind == "coin" and "platform:coin" or "platform:grant" end,
  delivery_kind = "platform:delivery",
  intent_kind = "platform:intent",
  settle_fail_has_request_id = true,
  phase_name = "PlatformShopActiveFrame",
  action_key = "platform_shop",
  settle = function(self, draft, intent, key)
    return PlatformShopBehavior.settle(self, draft, intent, key)
  end,
})

function PlatformShopBehavior.settle(self, draft, intent, key)
  local env = self.platform_shop_env
  if intent.kind == "coin" then
    local offer = GameCfg.platform_coin_offer(intent.goods)
    local amount = offer and coin_amount(offer) or nil
    if not offer or not amount then return nil, "unavailable" end
    local before = draft.data.coin
    if not draft:add_coin(amount, nil, "coinpage:" .. intent.goods) then return nil, "coin" end
    return {
      ok = true, action = "CoinGrant", goods = intent.goods, name = offer.name,
      coin = amount, coinBefore = before, coinAfter = draft.data.coin,
    }
  end
  local row = GameCfg.Platform.Goods[intent.goods]
  if not row or not row.itemId then return nil, "unavailable" end
  local total, granted, overflow = row.count * (intent.count and math.max(1, intent.count) or 1), 0, 0
  for index = 1, total do
    if draft:add_item(row.itemId) then
      granted = granted + 1
    else
      overflow = overflow + 1
      bucket(draft).deliveries[key .. ":" .. index] = { itemId = row.itemId, epoch = env.opts.delivery_epoch, intent = key }
    end
  end
  return { ok = true, action = "Grant", goods = intent.goods, itemId = row.itemId, total = total, granted = granted, overflow = overflow }
end

local function handle_open_shop(self, action)
  if action == "OpenAdrenaline" then
    local rows = GameCfg.Platform.Goods
    ---@cast rows table<string, any>
    if not (debug_enabled() or placeholder_allowed()) then
      local reason = closed_reason()
      PlatformShopBehavior.reply(self, { ok = false, action = "AdrenalineShop", reason = reason, text = closed_text(reason) })
      return false
    end
    PlatformShopBehavior.reply(self, { ok = true, action = "AdrenalineShop", offers = {
      { key = "adrenaline1", beans = rows.adrenaline1.beans, count = rows.adrenaline1.count, name = rows.adrenaline1.name },
      { key = "adrenaline5", beans = rows.adrenaline5.beans, count = rows.adrenaline5.count, name = rows.adrenaline5.name },
    } })
    return true
  end
  local value = GameCfg.platform_placeholder()
  local page = value and value.CoinPage
  if not value or not placeholder_allowed() or type(page) ~= "table" or type(page.Offers) ~= "table" then
    local reason = closed_reason()
    PlatformShopBehavior.reply(self, { ok = false, action = "CoinShop", reason = reason, text = closed_text(reason) })
    return false
  end
  local offers = {}
  for _, offer in ipairs(page.Offers) do
    offers[#offers + 1] = { key = offer.key, goodsId = offer.goodsId, name = offer.name, price = offer.price, coin = coin_amount(offer) }
  end
  PlatformShopBehavior.reply(self, { ok = true, action = "CoinShop", offers = offers, rate = page.CoinPerUnit, currency = page.Unit, notice = value.Notice })
  return true
end

function PlatformShopBehavior.on_action(self, actor, payload)
  local env = self.platform_shop_env
  if env.lifecycle.disposed or actor ~= env.player or type(payload) ~= "table" then return false end
  if payload.action == "OpenAdrenaline" or payload.action == "OpenCoinShop" then
    return handle_open_shop(self, payload.action)
  end
  if payload.action ~= "Purchase" and payload.action ~= "BuyCoin" and payload.action ~= "Query" then return false end
  local seq = payload.seq
  if not PlayerBehaviorKit.valid_int_seq(seq) or not env.save or not env.platform then return false end
  local token = PlatformShopBehavior.current_token(self)
  if not token then return false end
  local key = payload.action == "Query" and payload.requestId or (token .. ":platformShop:" .. seq)
  local goods = payload.goods
  if PlatformShopBehavior.replay_intent(self, key, seq, token) then return true end
  if payload.action == "Query" then
    PlatformShopBehavior.reply(self, { ok = false, reason = "expired", seq = seq }); return true
  end
  if env.platform:has_flow(env.player) or env.working then
    PlatformShopBehavior.reply(self, { ok = false, reason = "busy", seq = seq }); return true
  end
  if payload.action == "BuyCoin" then
    if not (GameCfg.platform_coin_offer(goods) and placeholder_allowed()) then
      local reason = closed_reason()
      PlatformShopBehavior.reply(self, { ok = false, action = "BuyCoin", goods = goods, reason = reason, text = closed_text(reason) })
      return true
    end
  else
    local row = GameCfg.Platform.Goods[goods]
    if not row or not row.itemId then return false end
    local available, reason = env.platform:can_purchase(env.player, goods)
    if not available then
      PlatformShopBehavior.reply(self, { ok = false, action = "Purchase", goods = goods, reason = reason, text = closed_text(reason) })
      return true
    end
  end

  local kind = payload.action == "BuyCoin" and "coin" or "goods" ---@type string
  return PlatformShopBehavior.submit_intent(self, key, seq, function(value, order)
    value.intents[key] = { state = "awaiting", kind = kind, goods = goods, count = 1, token = token, seq = seq, order = order }
  end, function(on_outcome)
    if kind == "coin" then
      return env.platform:open_coin_flow(env.player, goods, on_outcome)
    end
    return env.platform:purchase(env.player, goods, "adrenaline", on_outcome)
  end, { action = payload.action, goods = goods })
end

PlayerPlatformShop.mount = mount

return PlayerPlatformShop
