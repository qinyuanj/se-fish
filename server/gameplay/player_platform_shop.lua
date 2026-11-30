local EngineRead = require("common.engine_read"); local GameCfg = require("common.game_cfg")
local DeepCopy = require("common.deep_copy")
local PlayerBehaviorKit = require("server.gameplay.player_behavior_kit")

local PlayerPlatformShop = {}
-- 平台商店行为表：拆分前都是 PlayerPlatformShop.mount 体内的闭包，依赖统一从树上的 platform_shop_env 读取。
local PlatformShopBehavior = {}

---@return any
local function cfg() return GameCfg.Platform end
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
  return reason == "not_open" and cfg().NotOpenText or cfg().UnavailableText
end
---@param offer table?
---@return integer?
local function coin_amount(offer)
  local value = GameCfg.platform_placeholder()
  local page = value and value.CoinPage
  local unit = page and page.CoinPerUnit
  if type(offer) ~= "table" or type(offer.price) ~= "number" or type(unit) ~= "number" or unit <= 0 then
    return nil
  end
  return math.floor(offer.price * unit + 0.5)
end
-- 意图袋与推进方法（帧活跃 / 同步树 / 令牌 / 单次写档）按存档键从共用件生成。
local box, bag = PlayerBehaviorKit.methods(PlatformShopBehavior, {
  env_field = "platform_shop_env", bag_key = "platformShop",
})
local sorted_keys = PlayerBehaviorKit.sorted_keys

-- ===== 环境与行为表 =====

-- 建平台商店环境：拆分前 mount 开头的局部变量全部收进 env，行为方法只从 platform_shop_env 取依赖。
function PlatformShopBehavior.new_env(tree, opts)
  opts = type(opts) == "table" and opts or {}
  local State = opts.state
  ---@type table<string, string?>
  local outcomes = {}
  return {
    tree = tree,
    opts = opts,
    player = tree.player,
    data = tree.data,
    save = opts.save,
    platform = opts.platform,
    remote = opts.remote,
    working = false, ---@type boolean?
    lifecycle = { disposed = false }, ---@type { disposed: boolean }
    outcomes = outcomes,
    frame_active = State.new("PlayerPlatformShop.frame_active", false),
  }
end

function PlatformShopBehavior.is_disposed(self)
  return self.platform_shop_env.lifecycle.disposed
end

-- 帧相位活跃判定：有待交付或未结清的 intent 才订阅 on_frame 推进。
PlatformShopBehavior.sync_frame_active = box.sync_frame_active

--- 结果下发：已销毁直接拒绝，失败打印并返回 ok, reason（生成器见 EngineRead.client_reply）。
PlatformShopBehavior.reply = EngineRead.client_reply("platform_shop_env", {
  tag = "PlayerPlatformShop", channel = "PlatformResult", context = "PlayerPlatformShop.reply", field = "action",
  returns = "status",
})

PlatformShopBehavior.sync_tree = box.sync_tree

PlatformShopBehavior.current_token = box.current_token

function PlatformShopBehavior.publish(self, result, key)
  local env = self.platform_shop_env
  local response = DeepCopy.copy(result)
  local pending = false
  for _, delivery in pairs(bag(env.data).deliveries) do
    if delivery.intent == key then pending = true end
  end
  local intent = bag(env.data).intents[key]
  response.requestId, response.seq = key, intent and intent.seq
  response.deliveryPending = pending or nil
  if pending then response.grounded = nil end
  if intent and intent.token ~= PlatformShopBehavior.current_token(self) then response.recovered = true end
  PlatformShopBehavior.reply(self, response)
end

PlatformShopBehavior.write = box.write

-- 购买份数：未填按一份算，填了也至少按一份算。
local function purchase_count(count)
  if count then return math.max(1, count) end
  return 1
end

-- 结算：coin 档位按占位页汇率发金币，其余按 Goods 行发道具，放不下的进待交付。
function PlatformShopBehavior.settle(self, draft, intent, key)
  local env = self.platform_shop_env
  if intent.kind == "coin" then
    local offer = GameCfg.platform_coin_offer(intent.goods)
    if not offer then return nil, "unavailable" end
    local amount = coin_amount(offer)
    if not amount then return nil, "unavailable" end
    local before = draft.data.FishCoin
    if not draft:AddCoin(amount, nil, "coinpage:" .. intent.goods) then return nil, "coin" end
    return {
      ok = true, action = "CoinGrant", goods = intent.goods, name = offer.name,
      coin = amount, coinBefore = before, coinAfter = draft.data.FishCoin,
    }
  end
  local row = cfg().Goods[intent.goods]
  if not row or not row.itemId then return nil, "unavailable" end
  local total = row.count * purchase_count(intent.count)
  local granted = 0
  local overflow = 0
  for index = 1, total do
    if draft:AddItem(row.itemId) then
      granted = granted + 1
    else
      overflow = overflow + 1
      bag(draft).deliveries[key .. ":" .. index] = {
        itemId = row.itemId, epoch = env.opts.delivery_epoch, intent = key,
      }
    end
  end
  return {
    ok = true, action = "Grant", goods = intent.goods, itemId = row.itemId,
    total = total, granted = granted, overflow = overflow,
  }
end

-- 把平台流水线的 outcome 落到 intent 状态：成功转 paid（下一步结算），否则转 cancelled。
local function apply_outcome(self, env, key, outcome)
  PlatformShopBehavior.write(self, "platform:paid", function(draft)
    local current = bag(draft).intents[key]
    if current then current.state = outcome == "success" and "paid" or "cancelled" end
    return { ok = true }
  end, function(ok)
    if ok then env.outcomes[key] = nil; PlatformShopBehavior.pump(self) end
  end)
end

-- 结清一个 paid intent：结算发货、写结果、回包，然后继续推进。
local function settle_paid_intent(self, _env, intent, key)
  PlatformShopBehavior.write(self, intent.kind == "coin" and "platform:coin" or "platform:grant", function(draft)
    local result, reason = PlatformShopBehavior.settle(self, draft, intent, key)
    if not result then return nil, reason end
    local current = bag(draft).intents[key]
    current.state, current.result = "settled", result
    return result
  end, function(ok, result)
    if not ok then PlatformShopBehavior.reply(self, { ok = false, reason = result, requestId = key, deliveryPending = true }) return end
    PlatformShopBehavior.publish(self, result, key)
    PlatformShopBehavior.pump(self)
  end)
end

-- 按稳定键序推进一个 intent：有 outcome 先落状态，其次结清 paid；返回 true 表示本轮已占用写档。
local function pump_intents(self, env, value)
  for _, key in ipairs(sorted_keys(value.intents)) do
    local intent = value.intents[key]
    if env.outcomes[key] then
      apply_outcome(self, env, key, env.outcomes[key])
      return true
    end
    if intent.state == "paid" then
      settle_paid_intent(self, env, intent, key)
      return true
    end
  end
  return false
end

-- 场景落地前提：角色坐标、世界替身与 place_delivery 三件齐全。
local function can_place(origin, world)
  return origin ~= nil and world ~= nil and type(world.place_delivery) == "function"
end

-- 落地一件待交付：放置成功即写档清账并回放结果；放置失败保留待下次。总是返回 true（本轮到此为止）。
local function place_one_delivery(self, env, delivery, key, origin, world)
  local receipt, reason = world:place_delivery(key, "fishPond", { kind = "item", itemId = delivery.itemId,
    count = 1, mult = 1, x = origin.x, y = origin.y, z = origin.z + 2 })
  if not receipt then
    print("[PlayerPlatformShop] 待交付保留", env.player.UserId, key, tostring(reason))
    return true
  end
  PlatformShopBehavior.write(self, "platform:delivery", function(draft)
    bag(draft).deliveries[key] = nil
    return { ok = true }
  end, function(ok)
    if ok then
      local intent = bag(env.data).intents[delivery.intent]
      if intent and intent.result then PlatformShopBehavior.publish(self, intent.result, delivery.intent) end
      PlatformShopBehavior.pump(self)
    end
  end)
  return true
end

-- 按稳定键序落地待交付：epoch 缺失只打日志跳过，过期跳过，命中当前 epoch 才落地。
local function pump_deliveries(self, env, value, origin, world)
  for _, key in ipairs(sorted_keys(value.deliveries)) do
    local delivery = value.deliveries[key]
    if delivery.epoch == nil then
      print("[PlayerPlatformShop] 跳过缺少 epoch 的遗留待交付", env.player.UserId, key)
    elseif delivery.epoch == env.opts.delivery_epoch then
      if place_one_delivery(self, env, delivery, key, origin, world) then return end
    end
  end
end

-- 推进机：先结清 intent，再按顺序落地待交付；每次至多推进一个写档。
function PlatformShopBehavior.pump(self)
  local env = self.platform_shop_env
  if env.lifecycle.disposed then return end
  PlatformShopBehavior.sync_frame_active(self)
  if env.working then return end
  local value = bag(env.data)
  if pump_intents(self, env, value) then return end
  local origin = env.player.Character and env.player.Character.Position
  local world = env.opts.world
  if not can_place(origin, world) then return end
  pump_deliveries(self, env, value, origin, world)
end

function PlatformShopBehavior.open_adrenaline(self)
  local rows = cfg().Goods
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

function PlatformShopBehavior.open_coin_shop(self)
  local value = GameCfg.platform_placeholder()
  local page = value and value.CoinPage
  if not value or not placeholder_allowed() or type(page) ~= "table" or type(page.Offers) ~= "table" then
    local reason = closed_reason()
    PlatformShopBehavior.reply(self, { ok = false, action = "CoinShop", reason = reason, text = closed_text(reason) })
    return false
  end
  local offers = {}
  for _, offer in ipairs(page.Offers) do
    offers[#offers + 1] = {
      key = offer.key, goodsId = offer.goodsId, name = offer.name,
      price = offer.price, coin = coin_amount(offer),
    }
  end
  PlatformShopBehavior.reply(self, {
    ok = true, action = "CoinShop", offers = offers, rate = page.CoinPerUnit,
    currency = page.Unit, notice = value.Notice,
  })
  return true
end

-- 购买类动作白名单：只有这三种动作进入 purchase 校验。
local function is_purchase_action(action)
  return action == "Purchase" or action == "BuyCoin" or action == "Query"
end

-- 请求序号必须是 1..2147483647 的整数（平台协议口径）。
local function is_valid_seq(seq)
  if type(seq) ~= "number" or seq ~= math.floor(seq) then return false end
  return seq >= 1 and seq <= 2147483647
end

-- Query 用客户端带来的 requestId，新请求用会话令牌拼序号键。
local function purchase_key(payload, token, seq)
  if payload.action == "Query" then return payload.requestId end
  return token .. ":platformShop:" .. seq
end

-- 校验动作并解出购买上下文：不合法时返回 nil，调用方直接回 false。
local function read_purchase_request(self, env, payload)
  if not is_purchase_action(payload.action) then return nil end
  local seq = payload.seq
  if not is_valid_seq(seq) or not env.save or not env.platform then return nil end
  local token = PlatformShopBehavior.current_token(self)
  if not token then return nil end
  local key = purchase_key(payload, token, seq)
  return { env = env, action = payload.action, seq = seq, goods = payload.goods, token = token, key = key }
end

-- 重复 key 的请求：有结果就回放，未结清回 cancel / pending。
local function reply_existing_intent(self, req)
  local existing = bag(req.env.data).intents[req.key]
  if not existing then return false end
  if existing.result then
    PlatformShopBehavior.publish(self, existing.result, req.key)
    PlatformShopBehavior.pump(self)
    return true
  end
  PlatformShopBehavior.reply(self, {
    ok = false, reason = existing.state == "cancelled" and "cancel" or "pending",
    requestId = req.key, seq = req.seq, deliveryPending = existing.state ~= "cancelled",
  })
  PlatformShopBehavior.pump(self)
  return true
end

-- 代币档位关闭或占位未开放：只回错误，返回 "blocked" 或 nil（可继续下单）。
local function reply_coin_blocked(self, req)
  if GameCfg.platform_coin_offer(req.goods) and placeholder_allowed() then return nil end
  local reason = closed_reason()
  PlatformShopBehavior.reply(self, { ok = false, action = "BuyCoin", goods = req.goods, reason = reason, text = closed_text(reason) })
  return "blocked"
end

-- 商品行存在但平台不可购：回 unavailable；未知商品返回 "reject" 让上层按未处理返回 false。
local function reply_goods_blocked(self, req)
  local env = req.env
  local row = cfg().Goods[req.goods]
  if not row or not row.itemId then return "reject" end
  local available, reason = env.platform:can_purchase(env.player, req.goods)
  if available then return nil end
  PlatformShopBehavior.reply(self, { ok = false, action = "Purchase", goods = req.goods, reason = reason, text = closed_text(reason) })
  return "blocked"
end

-- Query 无 intent、平台流水线忙碌、代币关闭、商品不可购：都只回错误。
-- 返回 "reject" 表示商品表没有这一行，调用方按未处理返回 false。
local function reply_purchase_blocked(self, req)
  local env = req.env
  if req.action == "Query" then
    PlatformShopBehavior.reply(self, { ok = false, reason = "expired", seq = req.seq })
    return "blocked"
  end
  if env.platform:has_flow(env.player) or env.working then
    PlatformShopBehavior.reply(self, { ok = false, reason = "busy", seq = req.seq })
    return "blocked"
  end
  if req.action == "BuyCoin" then return reply_coin_blocked(self, req) end
  return reply_goods_blocked(self, req)
end

-- 在存档草稿上落库 intent，返回写档变换要回的包。
local function seed_intent(draft, req, kind)
  local value = bag(draft)
  value.order = (value.order or 0) + 1
  value.intents[req.key] = {
    state = "awaiting", kind = kind, goods = req.goods, count = 1,
    token = req.token, seq = req.seq, order = value.order,
  }
  return { ok = true }
end

-- 平台流水线的异步结果：记下 outcome，失败回包，再推一次。
local function on_purchase_outcome(self, env, req)
  return function(outcome)
    if PlatformShopBehavior.is_disposed(self) then return end
    env.outcomes[req.key] = outcome
    if outcome ~= "success" then
      PlatformShopBehavior.reply(self, { ok = false, action = req.action, goods = req.goods, reason = outcome, requestId = req.key, seq = req.seq })
    end
    PlatformShopBehavior.pump(self)
  end
end

-- 写档成功后的开流水线：按档位选 open_coin_flow / purchase；开不起来立刻回失败。
local function open_flow(self, env, req, kind)
  local on_outcome = on_purchase_outcome(self, env, req)
  local opened, open_failure
  if kind == "coin" then
    opened, open_failure = env.platform:open_coin_flow(env.player, req.goods, on_outcome)
  else
    opened, open_failure = env.platform:purchase(env.player, req.goods, "adrenaline", on_outcome)
  end
  if not opened then
    env.outcomes[req.key] = open_failure or "unavailable"
    PlatformShopBehavior.reply(self, { ok = false, action = req.action, goods = req.goods, reason = open_failure or "unavailable", requestId = req.key, seq = req.seq })
    PlatformShopBehavior.pump(self)
  end
end

-- 落库 intent 再按 kind 打开平台流水线；写失败、打开失败与异步结果都回 reply + pump。
local function open_purchase(self, req)
  local env = req.env
  local kind = req.action == "BuyCoin" and "coin" or "goods" ---@type string
  local accepted, why = PlatformShopBehavior.write(self, "platform:intent",
    function(draft) return seed_intent(draft, req, kind) end,
    function(written, failure)
      if not written then PlatformShopBehavior.reply(self, { ok = false, reason = failure }) return end
      open_flow(self, env, req, kind)
    end)
  if not accepted then PlatformShopBehavior.reply(self, { ok = false, reason = why or "pending" }) end
end

-- 动作只受理本玩家、且会话未销毁的请求。
local function owns_request(env, actor)
  return not env.lifecycle.disposed and actor == env.player
end

function PlatformShopBehavior.on_action(self, actor, payload)
  local env = self.platform_shop_env
  if not owns_request(env, actor) or type(payload) ~= "table" then return false end
  if payload.action == "OpenAdrenaline" then return PlatformShopBehavior.open_adrenaline(self) end
  if payload.action == "OpenCoinShop" then return PlatformShopBehavior.open_coin_shop(self) end
  local req = read_purchase_request(self, env, payload)
  if not req then return false end
  if reply_existing_intent(self, req) then return true end
  local verdict = reply_purchase_blocked(self, req)
  if verdict == "blocked" then return true end
  if verdict == "reject" then return false end
  open_purchase(self, req)
  return true
end

-- ===== 装配 =====

-- 把行为表挂到玩家树上；依赖统一从 tree.platform_shop_env 读取。
function PlatformShopBehavior.install(tree, env)
  tree.platform_shop_env = env
end

-- Spoke 作用域接线：注册顺序与拆分前 mount 内的 subscribe / phase / cleanup 一致。
function PlatformShopBehavior.wire(scope, tree)
  local env = tree.platform_shop_env
  if tree.actions and tree.actions.platform_shop then
    scope:subscribe(tree.actions.platform_shop, function(event)
      event.result = PlatformShopBehavior.on_action(tree, env.player, event.payload)
    end)
  end
  scope:phase("PlatformShopActiveFrame", env.frame_active, function(frame_scope)
    frame_scope:subscribe(tree.clock.on_frame, function() PlatformShopBehavior.pump(tree) end)
  end)
  scope:on_cleanup(function()
    env.lifecycle.disposed = true
    env.outcomes = {}
  end)
  PlatformShopBehavior.pump(tree)
end

-- 挂载平台商店模块：先建环境并装配行为表，再按拆分前的顺序接线。
function PlayerPlatformShop.mount(scope, tree, opts)
  local env = PlatformShopBehavior.new_env(tree, opts)
  PlatformShopBehavior.install(tree, env)
  PlatformShopBehavior.wire(scope, tree)
  return {
    handle = function(actor, payload)
      return PlatformShopBehavior.on_action(tree, actor, payload)
    end,
    step = function()
      PlatformShopBehavior.pump(tree)
    end,
  }
end

return PlayerPlatformShop
