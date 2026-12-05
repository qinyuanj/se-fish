local GameCfg = require("common.rules.game_cfg")
local DeepCopy = require("common.rules.deep_copy")
local Protocol = require("common.rules.protocol")
local PlayerBehaviorKit = require("server.gameplay.player_tree.behavior_kit")
local RemoteSend = require("server.host.remote_send")

local PlayerPlatformShop = {}
local PlatformShopBehavior = {}

---@return boolean
local function debug_enabled() return GameCfg.Debug and GameCfg.Debug.Enabled == true end
---@return boolean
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

---@param offer table?
---@return integer?
local function coin_amount(offer)
  local value = GameCfg.platform_placeholder()
  local unit = value and value.CoinPage and value.CoinPage.CoinPerUnit
  if type(offer) ~= "table" or type(offer.price) ~= "number" or type(unit) ~= "number" or unit <= 0 then return nil end
  return math.floor(offer.price * unit + 0.5)
end

local box, bucket = PlayerBehaviorKit.methods(PlatformShopBehavior, {
  env_field = "platform_shop_env", bucket_key = "platformShop",
})
local sorted_keys = PlayerBehaviorKit.sorted_keys

function PlatformShopBehavior.is_disposed(self) return self.platform_shop_env.lifecycle.disposed end
PlatformShopBehavior.sync_frame_active = box.sync_frame_active
local reply = RemoteSend.client_reply("platform_shop_env", {
  tag = "PlayerPlatformShop", channel = Protocol.S2C.PlatformResult, context = "PlayerPlatformShop.reply", field = "action", returns = "status",
})
PlatformShopBehavior.reply = reply
PlatformShopBehavior.sync_tree = box.sync_tree
PlatformShopBehavior.current_token = box.current_token
PlatformShopBehavior.write = box.write

function PlatformShopBehavior.publish(self, result, key)
  local env = self.platform_shop_env
  local response, pending = DeepCopy.copy(result), false
  for _, delivery in pairs(bucket(env.data).deliveries) do
    if delivery.intent == key then pending = true end
  end
  local intent = bucket(env.data).intents[key]
  response.requestId, response.seq = key, intent and intent.seq
  response.deliveryPending = pending or nil
  if pending then response.grounded = nil end
  if intent and intent.token ~= PlatformShopBehavior.current_token(self) then response.recovered = true end
  PlatformShopBehavior.reply(self, response)
end

function PlatformShopBehavior.settle(self, draft, intent, key)
  local env = self.platform_shop_env
  if intent.kind == "coin" then
    local offer = GameCfg.platform_coin_offer(intent.goods)
    if not offer then return nil, "unavailable" end
    local amount = coin_amount(offer)
    if not amount then return nil, "unavailable" end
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

function PlatformShopBehavior.pump(self)
  local env = self.platform_shop_env
  if env.lifecycle.disposed then return end
  PlatformShopBehavior.sync_frame_active(self)
  if env.working then return end
  local value = bucket(env.data)
  for _, key in ipairs(sorted_keys(value.intents)) do
    local intent = value.intents[key]
    if env.outcomes[key] then
      local outcome = env.outcomes[key]
      PlatformShopBehavior.write(self, "platform:paid", function(draft)
        local current = bucket(draft).intents[key]
        if current then current.state = outcome == "success" and "paid" or "cancelled" end
        return { ok = true }
      end, function(ok) if ok then env.outcomes[key] = nil; PlatformShopBehavior.pump(self) end end)
      return
    end
    if intent.state == "paid" then
      PlatformShopBehavior.write(self, intent.kind == "coin" and "platform:coin" or "platform:grant", function(draft)
        local result, reason = PlatformShopBehavior.settle(self, draft, intent, key)
        if not result then return nil, reason end
        local current = bucket(draft).intents[key]
        current.state, current.result = "settled", result
        return result
      end, function(ok, result)
        if not ok then PlatformShopBehavior.reply(self, { ok = false, reason = result, requestId = key, deliveryPending = true }); return end
        PlatformShopBehavior.publish(self, result, key)
        PlatformShopBehavior.pump(self)
      end)
      return
    end
  end
  local origin, world = env.player.Character and env.player.Character.Position, env.opts.world
  if origin == nil or world == nil or type(world.place_delivery) ~= "function" then return end
  for _, key in ipairs(sorted_keys(value.deliveries)) do
    local delivery = value.deliveries[key]
    if delivery.epoch == nil then
      print("[PlayerPlatformShop] 跳过缺少 epoch 的遗留待交付", env.player.UserId, key)
    elseif delivery.epoch == env.opts.delivery_epoch then
      local receipt, reason = world:place_delivery(key, "fishPond", {
        kind = "item", itemId = delivery.itemId, count = 1, mult = 1, x = origin.x, y = origin.y, z = origin.z + 2,
      })
      if not receipt then
        print("[PlayerPlatformShop] 待交付保留", env.player.UserId, key, tostring(reason))
        return
      end
      PlatformShopBehavior.write(self, "platform:delivery", function(draft)
        bucket(draft).deliveries[key] = nil
        return { ok = true }
      end, function(ok)
        if ok then
          local intent = bucket(env.data).intents[delivery.intent]
          if intent and intent.result then PlatformShopBehavior.publish(self, intent.result, delivery.intent) end
          PlatformShopBehavior.pump(self)
        end
      end)
      return
    end
  end
end

function PlatformShopBehavior.on_action(self, actor, payload)
  local env = self.platform_shop_env
  if env.lifecycle.disposed or actor ~= env.player or type(payload) ~= "table" then return false end
  if payload.action == "OpenAdrenaline" then
    local rows = GameCfg.Platform.Goods
    ---@cast rows table<string, any>
    if not (debug_enabled() or placeholder_allowed()) then
      local reason = closed_reason()
      reply(self, { ok = false, action = "AdrenalineShop", reason = reason, text = closed_text(reason) })
      return false
    end
    reply(self, { ok = true, action = "AdrenalineShop", offers = {
      { key = "adrenaline1", beans = rows.adrenaline1.beans, count = rows.adrenaline1.count, name = rows.adrenaline1.name },
      { key = "adrenaline5", beans = rows.adrenaline5.beans, count = rows.adrenaline5.count, name = rows.adrenaline5.name },
    } })
    return true
  elseif payload.action == "OpenCoinShop" then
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

  if payload.action ~= "Purchase" and payload.action ~= "BuyCoin" and payload.action ~= "Query" then return false end
  local seq = payload.seq
  if type(seq) ~= "number" or seq ~= math.floor(seq) or seq < 1 or seq > 2147483647 or not env.save or not env.platform then
    return false
  end
  local token = PlatformShopBehavior.current_token(self)
  if not token then return false end
  local key = payload.action == "Query" and payload.requestId or (token .. ":platformShop:" .. seq)
  local goods = payload.goods
  local existing = bucket(env.data).intents[key]
  if existing then
    if existing.result then
      PlatformShopBehavior.publish(self, existing.result, key)
    else
      PlatformShopBehavior.reply(self, {
        ok = false, reason = existing.state == "cancelled" and "cancel" or "pending",
        requestId = key, seq = seq, deliveryPending = existing.state ~= "cancelled",
      })
    end
    PlatformShopBehavior.pump(self)
    return true
  end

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
  local accepted, why = PlatformShopBehavior.write(self, "platform:intent", function(draft)
    local value = bucket(draft)
    value.order = (value.order or 0) + 1
    value.intents[key] = { state = "awaiting", kind = kind, goods = goods, count = 1, token = token, seq = seq, order = value.order }
    return { ok = true }
  end, function(written, failure)
    if not written then PlatformShopBehavior.reply(self, { ok = false, reason = failure }); return end
    local function on_outcome(outcome)
      if PlatformShopBehavior.is_disposed(self) then return end
      env.outcomes[key] = outcome
      if outcome ~= "success" then
        PlatformShopBehavior.reply(self, { ok = false, action = payload.action, goods = goods, reason = outcome, requestId = key, seq = seq })
      end
      PlatformShopBehavior.pump(self)
    end
    local opened, open_failure
    if kind == "coin" then
      opened, open_failure = env.platform:open_coin_flow(env.player, goods, on_outcome)
    else
      opened, open_failure = env.platform:purchase(env.player, goods, "adrenaline", on_outcome)
    end
    if not opened then
      env.outcomes[key] = open_failure or "unavailable"
      PlatformShopBehavior.reply(self, { ok = false, action = payload.action, goods = goods, reason = open_failure or "unavailable", requestId = key, seq = seq })
      PlatformShopBehavior.pump(self)
    end
  end)
  if not accepted then PlatformShopBehavior.reply(self, { ok = false, reason = why or "pending" }) end
  return true
end

function PlayerPlatformShop.mount(scope, tree, opts)
  opts = type(opts) == "table" and opts or {}
  ---@type table<string, string?>
  local outcomes = {}
  local env = {
    tree = tree, opts = opts, player = tree.player, data = tree.data, save = opts.save,
    platform = opts.platform, remote = opts.remote, working = false, ---@type boolean?
    lifecycle = { disposed = false }, ---@type { disposed: boolean }
    outcomes = outcomes, frame_active = opts.state.new("PlayerPlatformShop.frame_active", false),
  }
  tree.platform_shop_env = env
  if tree.actions and tree.actions.platform_shop then
    scope:subscribe(tree.actions.platform_shop, function(event)
      event.result = PlatformShopBehavior.on_action(tree, env.player, event.payload)
    end)
  end
  scope:phase("PlatformShopActiveFrame", env.frame_active, function(frame_scope)
    frame_scope:subscribe(tree.clock.on_frame, function() PlatformShopBehavior.pump(tree) end)
  end)
  scope:on_cleanup(function() env.lifecycle.disposed = true; env.outcomes = {} end)
  PlatformShopBehavior.pump(tree)
  return {
    handle = function(actor, payload) return PlatformShopBehavior.on_action(tree, actor, payload) end,
    step = function() PlatformShopBehavior.pump(tree) end,
  }
end

return PlayerPlatformShop