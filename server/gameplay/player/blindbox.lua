local GameCfg = require("common.rules.game_cfg")
local BlindboxDraw = require("common.rules.blindbox_draw")
local InventoryStack = require("common.rules.inventory_stack")
local Protocol = require("common.rules.protocol")
local PlayerBehaviorKit = require("server.gameplay.player.behavior_kit")

local PlayerBlindbox = {}
local BlindboxBehavior = {}

-- 仅对具备独立个体倍率的鱼类附带 mult=1；消耗品与普通物品不得打 m=1，避免破坏堆叠。
local function blindbox_item_mult(item_id)
  if InventoryStack.is_stackable(item_id) then return nil end
  if GameCfg.Fish and GameCfg.Fish[item_id] ~= nil then return 1 end
  return nil
end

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

local bucket, mount = PlayerBehaviorKit.install_intent_flow(BlindboxBehavior, {
  env_field = "blindbox_env",
  bucket_key = "lottery",
  tag = "PlayerBlindbox",
  channel = Protocol.S2C.BlindboxResult,
  paid_kind = "blindbox:paid",
  settle_kind = "blindbox",
  delivery_kind = "blindbox:delivery",
  intent_kind = "blindbox:intent",
  prune = prune,
  delivery_mult = blindbox_item_mult,
  delivery_pending_boolean = true,
  replay_check_recovered = true,
  phase_name = "BlindboxActiveFrame",
  action_key = "blindbox",
  state_action_key = "blindbox_state",
  settle = function(self, draft, intent, key)
    return BlindboxBehavior.settle(self, draft, intent.count, key)
  end,
})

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

function BlindboxBehavior.push_state(self)
  local env = self.blindbox_env
  local data = env.data
  local recovery
  for _, key in ipairs(PlayerBehaviorKit.sorted_keys(bucket(data).intents)) do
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
  if (count ~= 1 and count ~= 10) or not PlayerBehaviorKit.valid_int_seq(seq) or not env.save or not env.platform then
    return false
  end
  local token = BlindboxBehavior.current_token(self)
  if not token then return false end
  local key = (payload.action == "Query" and payload.requestId) or (token .. ":blindbox:" .. seq)
  if BlindboxBehavior.replay_intent(self, key, seq, token) then return true end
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

  return BlindboxBehavior.submit_intent(self, key, seq, function(draft_bucket, order)
    draft_bucket.seqToken, draft_bucket.highSeq = token, seq
    draft_bucket.intents[key] = { state = "awaiting", count = count, token = token, seq = seq, order = order }
  end, function(on_outcome)
    return env.platform:purchase(env.player, goods, "blindbox", on_outcome)
  end)
end

PlayerBlindbox.mount = mount

return PlayerBlindbox
