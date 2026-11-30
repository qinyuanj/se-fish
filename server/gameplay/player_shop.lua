local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local InteractionPoints = require("server.host.interaction_points")
local PlayerBehaviorKit = require("server.gameplay.player_behavior_kit")

local PlayerShop = {}
local ShopBehavior = {}

local function item_count(data, item_id) return data.data.Bait[item_id] or data:item_count(item_id) end
local function purchase_limited(data, goods)
  local limit = goods.PurchaseLimit or 0
  return limit > 0 and data:purchase_count(goods.Number) >= limit
end

local function stand_for(player)
  for _, stand in ipairs(GameCfg.Shop.Stands) do
    if InteractionPoints:in_range(player, {
      AnchorName = stand.AnchorName, Radius = GameCfg.Shop.Radius, Slack = GameCfg.Shop.Slack,
    }) then
      return stand
    end
  end
  return nil
end

local function backpack_row(data, stand_level)
  local spec = GameCfg.Shop.UpgradeKinds.backpack
  local next_level = data:shop_upgrade_level("backpack") + 1
  if not spec or next_level > spec.MaxLevel then return nil, "max" end
  local row
  for _, goods in ipairs(GameCfg.Shop.Goods) do
    local u = goods.Upgrade
    if u and u.kind == "backpack" and u.level == next_level and goods.MinShopLevel <= stand_level then
      row = goods; break
    end
  end
  if not row then return nil, "level" end
  if purchase_limited(data, row) then return nil, "limit" end
  return row
end

local function settle_purchase(draft, goods)
  if purchase_limited(draft, goods) then return nil, "limit" end
  if goods.Upgrade then
    local allowed, failure = draft:can_shop_upgrade(goods.Upgrade)
    if not allowed then return nil, failure end
    local before_coin = draft.data.FishCoin
    if not draft:spend_coin(goods.Price, function() draft:apply_shop_upgrade(goods.Upgrade) end, "shop:" .. goods.Number) then
      return nil, "coin"
    end
    draft:note_purchase(goods.Number)
    return {
      ok = true, action = "Upgrade", number = goods.Number, name = goods.Name, price = goods.Price,
      kind = goods.Upgrade.kind, level = goods.Upgrade.level, coinBefore = before_coin, coinAfter = draft.data.FishCoin,
    }
  end
  local item_id = goods.ItemId
  local allowed, failure = draft:can_grant(item_id, 1)
  if not allowed then return nil, failure == "full" and "full" or "item" end
  local before_coin, before_item = draft.data.FishCoin, item_count(draft, item_id)
  if not draft:spend_coin(goods.Price, function() draft:grant_item(item_id, 1) end, "shop:" .. item_id) then
    return nil, "coin"
  end
  draft:note_purchase(goods.Number)
  return {
    ok = true, itemId = item_id, number = goods.Number, name = goods.Name, price = goods.Price,
    coinBefore = before_coin, coinAfter = draft.data.FishCoin,
    itemBefore = before_item, itemAfter = item_count(draft, item_id),
  }
end

ShopBehavior.reply = EngineRead.client_reply("shop_env", {
  tag = "PlayerShop", channel = "ShopResult", context = "PlayerShop.reply", field = "action",
})

function ShopBehavior.fail(self, item_id, reason, number)
  self:reply({ ok = false, itemId = item_id, number = number, reason = reason })
  return false
end

ShopBehavior.resolve = PlayerBehaviorKit.resolve_fn(ShopBehavior, { env_field = "shop_env", kind = "shop" })

function ShopBehavior.upgrade_storage(self, operation)
  local env = self.shop_env
  local player, data, save = env.player, env.data, env.save
  local stand = stand_for(player)
  if not stand then return self:fail(nil, "range") end
  local row, reason = backpack_row(data, stand.Level)
  if not row then return self:fail(nil, reason) end
  local result_value = nil
  local accepted = save:execute(player, data, operation, function(draft)
    local draft_row, failure = backpack_row(draft, stand.Level)
    if not draft_row then return nil, failure end
    local before_coin, before_level = draft.data.FishCoin, draft.data.upgrade_level
    local upgraded, cost = draft:upgrade_storage()
    if not upgraded then return nil, cost end
    draft:note_purchase(draft_row.Number)
    return {
      ok = true, action = "UpgradeStorage", price = cost, level = draft.data.upgrade_level,
      coinBefore = before_coin, coinAfter = draft.data.FishCoin, levelBefore = before_level,
    }
  end, function(written, result)
    if env.cleaned then return end
    if not written then self:fail(nil, result); return end
    result.operation = operation
    result_value = result
    SpokeRuntime.batch(function() env.tree:sync_from_data(data) end)
    self:reply(result)
  end)
  if accepted ~= true then return false end
  return result_value ~= nil or true
end

local function valid_int_seq(n)
  return type(n) == "number" and n == math.floor(n) and n >= 1 and n <= 2147483647
end

function ShopBehavior.handle(self, actor, payload)
  local env = self.shop_env
  if env.cleaned or actor ~= env.player or type(payload) ~= "table" then return false end
  if payload.action ~= "Buy" and payload.action ~= "UpgradeStorage" then return false end
  local seq = payload.seq
  if payload.operation == nil and not valid_int_seq(seq) then return false end
  if payload.action == "Buy" and payload.operation == nil then
    if payload.number == nil then
      if type(payload.itemId) ~= "string" then return false end
    elseif not valid_int_seq(payload.number) then
      return false
    end
  end

  local operation, replayed = self:resolve(payload)
  if not operation then return replayed == true end
  if payload.operation == nil then
    if seq <= env.last_seq then return false end
    env.last_seq = seq
  end
  if payload.action == "UpgradeStorage" then return self:upgrade_storage(operation) end

  local stand = stand_for(env.player)
  if not stand then return self:fail(payload.itemId, "range", payload.number) end
  local goods
  if payload.number ~= nil then
    if Number.is_finite_number(payload.number) and payload.number == math.floor(payload.number) and payload.number >= 1 then
      for _, g in ipairs(GameCfg.Shop.Goods) do
        if g.Number == payload.number and g.MinShopLevel <= stand.Level then goods = g; break end
      end
    end
  else
    for _, g in ipairs(GameCfg.Shop.Goods) do
      if g.ItemId == payload.itemId and g.MinShopLevel <= stand.Level then goods = g; break end
    end
  end
  if not goods then return self:fail(payload.itemId, "item", payload.number) end
  if purchase_limited(env.data, goods) then return self:fail(payload.itemId, "limit", payload.number) end

  local opts, player, data, result_value = env.opts, env.player, env.data, nil
  local accepted = env.save:execute(player, data, operation, function(draft)
    local result, failure = settle_purchase(draft, goods)
    if not result then return nil, failure end
    if opts.quest and opts.quest.record_fact then
      opts.quest:record_fact(draft, "Buy", { itemId = result.itemId, eventId = operation.id })
    end
    return result
  end, function(written, result)
    if env.cleaned then return end
    if not written then self:fail(payload.itemId, result, payload.number); return end
    result_value = result
    result.operation = operation
    SpokeRuntime.batch(function() env.tree:sync_from_data(data) end)
    self:reply(result)
    if opts.quest and opts.quest.record_fact then
      if opts.quest.refresh_committed then opts.quest:refresh_committed(player, data) end
    elseif opts.quest and opts.quest.notify then
      opts.quest:notify("Buy", player, { itemId = result.itemId, number = result.number, eventId = operation.id })
    end
  end)
  if accepted ~= true then return false end
  return result_value ~= nil or true
end

PlayerShop.mount = PlayerBehaviorKit.mounter({
  env_field = "shop_env", behavior = ShopBehavior, action_key = "shop",
})

return PlayerShop