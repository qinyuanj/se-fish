local GameCfg = require("common.rules.game_cfg")
local DeepCopy = require("common.rules.deep_copy")
local BlindboxDraw = require("common.rules.blindbox_draw")
local InventoryStack = require("common.rules.inventory_stack")
local Protocol = require("common.rules.protocol")
local PlayerBehaviorKit = require("server.gameplay.player_tree.behavior_kit")
local RemoteSend = require("server.host.remote_send")

local PlayerBlindbox = {}
local BlindboxBehavior = {}

-- 仅对具备独立个体倍率的鱼类附带 mult=1；消耗品与普通物品不得打 m=1，避免破坏堆叠。
local function blindbox_item_mult(item_id)
  if InventoryStack.is_stackable(item_id) then return nil end
  if GameCfg.Fish and GameCfg.Fish[item_id] ~= nil then return 1 end
  return nil
end

local box, bucket = PlayerBehaviorKit.methods(BlindboxBehavior, { env_field = "blindbox_env", bucket_key = "lottery" })
local sorted_keys = PlayerBehaviorKit.sorted_keys

local function prune(value)
  local keep = {}
  for key, intent in pairs(value.intents) do
    local pending = false
    for _, delivery in pairs(value.deliveries) do
      if delivery.intent == key then pending = true end
    end
    if not pending and (intent.state == "settled" or intent.state == "cancelled") then
      keep[#keep + 1] = { key = key, order = intent.order or 0 }
    end
  end
  table.sort(keep, function(a, b) return a.order < b.order end)
  for index = 1, #keep - 32 do value.intents[keep[index].key] = nil end
end

function BlindboxBehavior.is_disposed(self) return self.blindbox_env.lifecycle.disposed end
BlindboxBehavior.sync_frame_active = box.sync_frame_active
BlindboxBehavior.reply = RemoteSend.client_reply("blindbox_env", {
  tag = "PlayerBlindbox", channel = Protocol.S2C.BlindboxResult, context = "PlayerBlindbox.reply", field = "action", returns = "status",
})
BlindboxBehavior.sync_tree = box.sync_tree
BlindboxBehavior.current_token = box.current_token
BlindboxBehavior.write = box.write

function BlindboxBehavior.publish(self, result, key)
  local env = self.blindbox_env
  local response, pending = DeepCopy.copy(result), false
  for _, delivery in pairs(bucket(env.data).deliveries) do
    if delivery.intent == key then pending = true; break end
  end
  local intent = bucket(env.data).intents[key]
  response.deliveryPending = pending
  response.seq, response.requestId = intent and intent.seq, key
  if intent and intent.token ~= BlindboxBehavior.current_token(self) then response.recovered = true end
  if pending then response.grounded = 0 end
  BlindboxBehavior.reply(self, response)
end

function BlindboxBehavior.settle(self, draft, count, key)
  local env = self.blindbox_env
  local value = bucket(draft)
  local before = value.pity or 0
  local draws, after = BlindboxDraw.draw_many(count, before, env.random)
  if not draws then return nil, "roll" end
  local grounded = 0
  for index, draw in ipairs(draws) do
    for fishId, fish in pairs(GameCfg.Fish) do
      for _, drop in ipairs(fish.Drops or {}) do
        if drop.ItemId == draw.itemKey then draft.extra.compendium.unlocked[fishId] = true end
      end
    end
    draw.landed = not draft:add_item(draw.itemKey, blindbox_item_mult(draw.itemKey), nil, 1)
    if draw.landed then
      grounded = grounded + 1
      value.deliveries[key .. ":" .. index] = { itemId = draw.itemKey, epoch = env.opts.delivery_epoch, intent = key }
    end
    draw.pityBefore, draw.index = nil, nil
  end
  value.pity = after
  return {
    ok = true, action = "Draw", count = count, draws = draws,
    pityBefore = before, pityAfter = after, grounded = grounded, operation = { id = key },
  }
end

function BlindboxBehavior.pump(self)
  local env = self.blindbox_env
  if env.lifecycle.disposed then return end
  BlindboxBehavior.sync_frame_active(self)
  if env.working then return end
  local value = bucket(env.data)
  for _, key in ipairs(sorted_keys(value.intents)) do
    local intent = value.intents[key]
    if env.outcomes[key] then
      local outcome = env.outcomes[key]
      BlindboxBehavior.write(self, "blindbox:paid", function(draft)
        local intent_draft = bucket(draft).intents[key]
        if intent_draft then intent_draft.state = outcome == "success" and "paid" or "cancelled" end
        prune(bucket(draft))
        return { ok = true }
      end, function(ok) if ok then env.outcomes[key] = nil; BlindboxBehavior.pump(self) end end)
      return
    end
    if intent.state == "paid" then
      BlindboxBehavior.write(self, "blindbox", function(draft)
        local result, reason = BlindboxBehavior.settle(self, draft, intent.count, key)
        if not result then return nil, reason end
        local intent_draft = bucket(draft).intents[key]
        intent_draft.state, intent_draft.result = "settled", result
        prune(bucket(draft))
        return result
      end, function(ok, result)
        if not ok then BlindboxBehavior.reply(self, { ok = false, reason = result, deliveryPending = true }); return end
        BlindboxBehavior.publish(self, result, key)
        BlindboxBehavior.pump(self)
      end)
      return
    end
  end
  local origin, world = env.player.Character and env.player.Character.Position, env.opts.world
  if origin == nil or world == nil or type(world.place_delivery) ~= "function" then return end
  for _, key in ipairs(sorted_keys(value.deliveries)) do
    local delivery = value.deliveries[key]
    if delivery.epoch == nil then
      print("[PlayerBlindbox] 跳过缺少 epoch 的遗留待交付", env.player.UserId, key)
    elseif delivery.epoch == env.opts.delivery_epoch then
      local receipt, reason = world:place_delivery(key, "fishPond", {
        kind = "item", itemId = delivery.itemId, count = 1, mult = blindbox_item_mult(delivery.itemId),
        x = origin.x, y = origin.y, z = origin.z + 2,
      })
      if not receipt then
        print("[PlayerBlindbox] 待交付保留", env.player.UserId, key, tostring(reason))
        return
      end
      BlindboxBehavior.write(self, "blindbox:delivery", function(draft)
        bucket(draft).deliveries[key] = nil
        return { ok = true }
      end, function(ok)
        if ok then
          local intent = bucket(env.data).intents[delivery.intent]
          if intent and intent.result then BlindboxBehavior.publish(self, intent.result, delivery.intent) end
          BlindboxBehavior.pump(self)
        end
      end)
      return
    end
  end
end

function BlindboxBehavior.push_state(self)
  local env = self.blindbox_env
  local data = env.data
  local recovery
  for _, key in ipairs(sorted_keys(bucket(data).intents)) do
    local intent = bucket(data).intents[key]
    if intent.state == "awaiting" or intent.state == "paid" then
      recovery = {
        requestId = key, seq = intent.seq,
        reason = intent.state == "awaiting" and not env.outcomes[key]
          and not env.platform:has_flow(env.player) and "unknown" or "pending",
      }
      break
    end
  end
  BlindboxBehavior.reply(self, {
    ok = true, action = "State", recovery = recovery,
    pity = bucket(data).pity or 0, guaranteeAt = GameCfg.Blindbox.Pity.afterMisses + 1,
  })
end

function BlindboxBehavior.on_action(self, actor, payload)
  local env = self.blindbox_env
  if env.lifecycle.disposed or actor ~= env.player or type(payload) ~= "table" then return false end
  if payload.action ~= "Draw" and payload.action ~= "Query" then return false end
  local count, seq = payload.count, payload.seq
  if (count ~= 1 and count ~= 10) or type(seq) ~= "number" or seq ~= math.floor(seq) or seq < 1 or seq > 2147483647
      or not env.save or not env.platform then
    return false
  end
  local token = BlindboxBehavior.current_token(self)
  if not token then return false end
  local key = payload.action == "Query" and payload.requestId or (token .. ":blindbox:" .. seq)
  if payload.action == "Query" and not key then key = token .. ":blindbox:" .. seq end

  local existing = bucket(env.data).intents[key]
  if existing then
    if existing.result then
      BlindboxBehavior.publish(self, existing.result, key)
    else
      local reason = existing.state == "cancelled" and "cancel"
        or (existing.token ~= token and existing.state == "awaiting" and not env.outcomes[key] and "unknown")
        or "pending"
      BlindboxBehavior.reply(self, { ok = false, reason = reason, requestId = key, seq = seq, deliveryPending = reason ~= "cancel" })
    end
    BlindboxBehavior.pump(self)
    return true
  end

  if payload.action == "Query" then
    BlindboxBehavior.reply(self, { ok = false, reason = "expired", seq = seq }); return true
  end
  local goods = count == 10 and "blindboxTen" or "blindboxSingle"
  local available, unavailable = env.platform:can_purchase(env.player, goods)
  if not available then BlindboxBehavior.reply(self, { ok = false, reason = unavailable }); return true end

  local value = bucket(env.data)
  for pending_key, intent in pairs(value.intents) do
    if intent.state == "awaiting" or intent.state == "paid" then
      BlindboxBehavior.reply(self, {
        ok = false,
        reason = intent.token ~= token and intent.state == "awaiting" and not env.outcomes[pending_key] and "unknown" or "busy",
        requestId = pending_key, originalSeq = intent.seq, seq = seq, deliveryPending = true,
      })
      return true
    end
  end
  if value.seqToken == token and seq <= (value.highSeq or 0) then
    BlindboxBehavior.reply(self, { ok = false, reason = "expired" }); return true
  end
  if env.platform:has_flow(env.player) or env.working then
    BlindboxBehavior.reply(self, { ok = false, reason = "busy" }); return true
  end
  if env.last_seq and seq <= env.last_seq then return false end
  env.last_seq = seq

  local accepted, why = BlindboxBehavior.write(self, "blindbox:intent", function(draft)
    local draft_bucket = bucket(draft)
    draft_bucket.order = (draft_bucket.order or 0) + 1
    draft_bucket.seqToken, draft_bucket.highSeq = token, seq
    draft_bucket.intents[key] = { state = "awaiting", count = count, token = token, seq = seq, order = draft_bucket.order }
    return { ok = true }
  end, function(written, reason)
    if not written then BlindboxBehavior.reply(self, { ok = false, reason = reason }); return end
    local opened, failure = env.platform:purchase(env.player, goods, "blindbox", function(outcome)
      if BlindboxBehavior.is_disposed(self) then return end
      env.outcomes[key] = outcome
      if outcome ~= "success" then
        BlindboxBehavior.reply(self, { ok = false, reason = outcome, seq = seq, requestId = key })
      end
      BlindboxBehavior.pump(self)
    end)
    if not opened then
      env.outcomes[key] = failure or "unavailable"
      BlindboxBehavior.reply(self, { ok = false, reason = failure or "unavailable", seq = seq, requestId = key })
      BlindboxBehavior.pump(self)
    end
  end)
  if not accepted then BlindboxBehavior.reply(self, { ok = false, reason = why or "pending" }) end
  return true
end

function PlayerBlindbox.mount(scope, tree, opts)
  opts = type(opts) == "table" and opts or {}
  ---@type table<string, string?>
  local outcomes = {}
  local env = {
    tree = tree, opts = opts, player = tree.player, data = tree.data, save = opts.save,
    platform = opts.platform, remote = opts.remote, random = opts.random or math.random,
    working = false, ---@type boolean?
    lifecycle = { disposed = false }, ---@type { disposed: boolean }
    outcomes = outcomes, last_seq = nil, ---@type number?
    frame_active = opts.state.new("PlayerBlindbox.frame_active", false),
  }
  tree.blindbox_env = env
  if tree.actions and tree.actions.blindbox then
    scope:subscribe(tree.actions.blindbox, function(event)
      event.result = BlindboxBehavior.on_action(tree, env.player, event.payload)
    end)
    scope:subscribe(tree.actions.blindbox_state, function(event)
      BlindboxBehavior.push_state(tree)
      event.result = true
    end)
  end
  scope:phase("BlindboxActiveFrame", env.frame_active, function(frame_scope)
    frame_scope:subscribe(tree.clock.on_frame, function() BlindboxBehavior.pump(tree) end)
  end)
  scope:on_cleanup(function() env.lifecycle.disposed = true; env.outcomes = {} end)
  BlindboxBehavior.push_state(tree)
  BlindboxBehavior.pump(tree)
  return {
    handle = function(actor, payload) return BlindboxBehavior.on_action(tree, actor, payload) end,
    step = function() BlindboxBehavior.pump(tree) end,
    push_state = function() BlindboxBehavior.push_state(tree) end,
  }
end

return PlayerBlindbox