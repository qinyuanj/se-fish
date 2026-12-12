local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local Spoke = require("common.packages.spoke.api")
local InteractionPoints = require("server.host.interaction_points")
local PlayerBehaviorKit = require("server.gameplay.player.behavior_kit")
local RemoteSend = require("server.host.remote_send")

local PlayerShop = {}
local ShopBehavior = {}

local MAX_BUY_COUNT = 99

local function item_count(data, item_id)
  if data.data.Bait[item_id] ~= nil then return data.data.Bait[item_id] end
  if type(data.weapon_count) == "function" then
    local w = data:weapon_count(item_id)
    if w > 0 then return w end
  end
  return data:item_count(item_id)
end

---@return integer?
local function resolve_buy_count(raw)
  if raw == nil then return 1 end
  if not Number.is_finite_number(raw) or raw ~= math.floor(raw) or raw < 1 or raw > MAX_BUY_COUNT then
    return nil
  end
  return math.floor(raw)
end

local function purchase_limited(data, goods, count)
  local limit = goods.PurchaseLimit or 0
  local amount = count == nil and 1 or count
  return limit > 0 and (data:purchase_count(goods.Number) + amount) > limit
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
    if u and u.kind == "backpack" and u.level == next_level and goods.MinStandLevel <= stand_level then
      row = goods; break
    end
  end
  if not row then return nil, "level" end
  if purchase_limited(data, row) then return nil, "limit" end
  return row
end

local function settle_purchase(draft, goods, count)
  local amount = count == nil and 1 or count
  if goods.Upgrade and amount ~= 1 then return nil, "count" end
  if purchase_limited(draft, goods, amount) then return nil, "limit" end
  if goods.Upgrade then
    local allowed, failure = draft:can_shop_upgrade(goods.Upgrade)
    if not allowed then return nil, failure end
    local before_coin = draft.data.coin
    if not draft:spend_coin(goods.Price, function() draft:apply_shop_upgrade(goods.Upgrade) end, "shop:" .. goods.Number) then
      return nil, "coin"
    end
    draft:note_purchase(goods.Number, 1)
    return {
      ok = true, action = "Upgrade", number = goods.Number, name = goods.Name, price = goods.Price, count = 1,
      kind = goods.Upgrade.kind, level = goods.Upgrade.level, coinBefore = before_coin, coinAfter = draft.data.coin,
      purchaseTotal = draft:purchase_count(goods.Number),
    }
  end
  local item_id = goods.ItemId
  local allowed, failure = draft:can_grant(item_id, amount)
  if not allowed then return nil, failure == "full" and "full" or "item" end
  local total_price = goods.Price * amount
  local before_coin, before_item = draft.data.coin, item_count(draft, item_id)
  if not draft:spend_coin(total_price, function() draft:grant_item(item_id, amount) end, "shop:" .. item_id) then
    return nil, "coin"
  end
  local def = GameCfg.Items.Definitions[item_id]
  if type(def) == "table" then
    if def.Type == "鱼竿" and type(def.Level) == "number" and draft.data.selected_slot == nil then
      local bar = draft.data.containers[GameCfg.Items.ContainerId.ItemBar] or {}
      for slot = 1, draft:item_bar_capacity() do
        local entry = bar[slot]
        if type(entry) == "table" and entry.itemId == item_id and (entry.count or 0) > 0 then
          draft:select_slot(slot)
          break
        end
      end
    elseif (def.Type == "近战武器" or def.Type == "远程武器") and draft.data.selected_weapon == nil then
      draft.data.selected_weapon = item_id
      local held = draft.extra and draft.extra.inventory and draft.extra.inventory.selection and draft.extra.inventory.selection.held
      if type(held) == "table" and held.kind == nil and draft.data.selected_slot == nil then
        held.kind, held.id, held.slot = "weapon", item_id, nil
      end
    end
  end
  draft:note_purchase(goods.Number, amount)
  return {
    ok = true, itemId = item_id, number = goods.Number, name = goods.Name,
    price = total_price, unitPrice = goods.Price, count = amount,
    coinBefore = before_coin, coinAfter = draft.data.coin,
    itemBefore = before_item, itemAfter = item_count(draft, item_id),
    purchaseTotal = draft:purchase_count(goods.Number),
  }
end

ShopBehavior.reply = RemoteSend.client_reply("shop_env", {
  tag = "PlayerShop", channel = Protocol.S2C.ShopResult, context = "PlayerShop.reply", field = "action",
})

function ShopBehavior.fail(self, item_id, reason, number)
  self:reply({ ok = false, itemId = item_id, number = number, reason = reason })
  return false
end

ShopBehavior.resolve = PlayerBehaviorKit.resolve_fn(ShopBehavior, { env_field = "shop_env", kind = "shop" })

local function current_item_bar_seq(tree)
  if type(tree) ~= "table" then return nil end
  local seq
  if type(tree.get_item_bar_seq) == "function" then
    seq = tree:get_item_bar_seq()
  elseif type(tree.tree_env) == "table" then
    seq = tree.tree_env.item_bar_seq
  else
    seq = tree.item_bar_seq
  end
  if Number.is_finite_number(seq) and seq > 0 then
    return math.floor(seq)
  end
  return nil
end

local function reply_payload(result, operation, tree)
  local payload = {}
  for k, v in pairs(result) do
    payload[k] = v
  end
  payload.operation = operation
  payload.itemBarSeq = current_item_bar_seq(tree)
  return payload
end

local function commit_tx(env, operation, transform, on_done)
  if env.tree and type(env.tree.execute_tx) == "function" then
    return env.tree:execute_tx(env.save, operation, transform, on_done)
  end
  return env.save:execute(env.player, env.data, operation, transform, function(written, result)
    if written and env.tree and type(env.tree.apply_save_snapshot) == "function" then
      Spoke.batch(function() env.tree:apply_save_snapshot(env.data) end)
    end
    on_done(written, result)
  end)
end

function ShopBehavior.upgrade_storage(self, operation)
  local env = self.shop_env
  local data = env.data
  local stand = stand_for(env.player)
  if not stand then return self:fail(nil, "range") end
  local row, reason = backpack_row(data, stand.Level)
  if not row then return self:fail(nil, reason) end
  local accepted = commit_tx(env, operation, function(draft)
    local draft_row, failure = backpack_row(draft, stand.Level)
    if not draft_row then return nil, failure end
    local before_coin, before_level = draft.data.coin, draft.data.upgrade_level
    local upgraded, cost = draft:upgrade_storage()
    if not upgraded then return nil, cost end
    draft:note_purchase(draft_row.Number)
    return {
      ok = true, action = "UpgradeStorage", price = cost, level = draft.data.upgrade_level,
      coinBefore = before_coin, coinAfter = draft.data.coin, levelBefore = before_level,
      number = draft_row.Number, purchaseTotal = draft:purchase_count(draft_row.Number),
    }
  end, function(written, result)
    if env.cleaned then return end
    if not written then self:fail(nil, result); return end
    self:reply(reply_payload(result, operation, env.tree))
  end)
  return accepted == true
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
  local buy_count = 1
  if payload.action == "Buy" and payload.operation == nil then
    if payload.number == nil then
      if type(payload.itemId) ~= "string" then return false end
    elseif not valid_int_seq(payload.number) then
      return false
    end
    local resolved_count = resolve_buy_count(payload.count)
    if resolved_count == nil then return false end
    buy_count = resolved_count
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
        if g.Number == payload.number and g.MinStandLevel <= stand.Level then goods = g; break end
      end
    end
  else
    for _, g in ipairs(GameCfg.Shop.Goods) do
      if g.ItemId == payload.itemId and g.MinStandLevel <= stand.Level then goods = g; break end
    end
  end
  if not goods then return self:fail(payload.itemId, "item", payload.number) end
  if goods.Upgrade and buy_count ~= 1 then return self:fail(payload.itemId, "count", payload.number) end
  if purchase_limited(env.data, goods, buy_count) then return self:fail(payload.itemId, "limit", payload.number) end

  local opts, player, data = env.opts, env.player, env.data
  local accepted = commit_tx(env, operation, function(draft)
    local result, failure = settle_purchase(draft, goods, buy_count)
    if not result then return nil, failure end
    if opts.quest and opts.quest.record_fact then
      opts.quest:record_fact(draft, "Buy", { itemId = result.itemId, count = result.count, eventId = operation.id })
    end
    return result
  end, function(written, result)
    if env.cleaned then return end
    if not written then self:fail(payload.itemId, result, payload.number); return end
    self:reply(reply_payload(result, operation, env.tree))
    if opts.quest and opts.quest.record_fact then
      if opts.quest.refresh_committed then opts.quest:refresh_committed(player, data) end
    elseif opts.quest and opts.quest.notify then
      opts.quest:notify("Buy", player, { itemId = result.itemId, number = result.number, count = result.count, eventId = operation.id })
    end
  end)
  return accepted == true
end

PlayerShop.mount = PlayerBehaviorKit.mounter({
  env_field = "shop_env", behavior = ShopBehavior, action_key = "shop",
})

return PlayerShop