-- 玩家行为表共用件（L2 server.gameplay）：集中盲盒 / 平台商店 / 渔夫 / 商店的意图推进、
-- 交付排空、幂等重放与实例装配样板；不反向 require 任何玩家模块。
local DeepCopy = require("common.rules.deep_copy")
local Number = require("common.rules.number")
local RemoteSend = require("server.host.remote_send")

local PlayerBehaviorKit = {}

function PlayerBehaviorKit.valid_int_seq(seq)
  return Number.is_finite_number(seq) and seq == math.floor(seq) and seq >= 1 and seq <= 2147483647
end

function PlayerBehaviorKit.bucket(data, key)
  local extra = data.extra
  if type(extra) ~= "table" then extra = {}; data.extra = extra end
  local value = extra[key]
  if type(value) ~= "table" then value = {}; extra[key] = value end
  value.intents, value.deliveries = value.intents or {}, value.deliveries or {}
  return value
end

function PlayerBehaviorKit.sorted_keys(map)
  local keys = {}
  for key in pairs(map or {}) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

local function frame_active_value(value)
  if next(value.deliveries) ~= nil then return true end
  for _, intent in pairs(value.intents) do
    if intent.state == "awaiting" or intent.state == "paid" then return true end
  end
  return false
end

function PlayerBehaviorKit.methods(behavior, spec)
  local methods = {}
  local function bucket(data) return PlayerBehaviorKit.bucket(data, spec.bucket_key) end

  function methods.sync_frame_active(self)
    local env = self[spec.env_field]
    if not env.lifecycle.disposed then env.frame_active:set(frame_active_value(bucket(env.data))) end
  end

  function methods.sync_tree(self)
    local env = self[spec.env_field]
    if not env.lifecycle.disposed then env.tree:apply_save_snapshot(env.data) end
  end

  function methods.current_token(self)
    local env = self[spec.env_field]
    local session = env.save and env.save.sessions[env.player.UserId]
    return session and session.token or nil
  end

  function methods.write(self, kind, transform, done)
    local env = self[spec.env_field]
    if env.lifecycle.disposed or env.working then return false, "pending" end
    local operation, reason = env.save:next_operation(env.player, kind)
    if not operation then return false, reason or "pending" end
    env.working = true
    local use_tx = env.tree and type(env.tree.execute_tx) == "function"
    local function on_done(ok, result)
      env.working = nil
      if ok and not use_tx then methods.sync_tree(self) end
      methods.sync_frame_active(self)
      done(ok, result, operation)
    end
    local accepted, failure
    if use_tx then
      accepted, failure = env.tree:execute_tx(env.save, operation, transform, on_done)
    else
      accepted, failure = env.save:execute(env.player, env.data, operation, transform, on_done)
    end
    if not accepted then
      env.working = nil
      behavior.reply(self, { ok = false, reason = failure, deliveryPending = true })
    end
    return accepted == true, failure
  end

  return methods, bucket
end

local function drain_intents(behavior, spec, bucket, self, env, value)
  for _, key in ipairs(PlayerBehaviorKit.sorted_keys(value.intents)) do
    local intent = value.intents[key]
    if env.outcomes[key] then
      local outcome = env.outcomes[key]
      behavior.write(self, spec.paid_kind, function(draft)
        local current = bucket(draft).intents[key]
        if current then current.state = outcome == "success" and "paid" or "cancelled" end
        if spec.prune then spec.prune(bucket(draft)) end
        return { ok = true }
      end, function(ok)
        if ok then env.outcomes[key] = nil; behavior.pump(self) end
      end)
      return true
    end
    if intent.state == "paid" then
      local kind = type(spec.settle_kind) == "function" and spec.settle_kind(intent) or spec.settle_kind
      behavior.write(self, kind, function(draft)
        local result, reason = spec.settle(self, draft, intent, key)
        if not result then return nil, reason end
        local current = bucket(draft).intents[key]
        current.state, current.result = "settled", result
        if spec.prune then spec.prune(bucket(draft)) end
        return result
      end, function(ok, result)
        if not ok then
          behavior.reply(self, {
            ok = false, reason = result,
            requestId = spec.settle_fail_has_request_id and key or nil,
            deliveryPending = true,
          })
          return
        end
        behavior.publish(self, result, key)
        behavior.pump(self)
      end)
      return true
    end
  end
  return false
end

local function drain_deliveries(behavior, spec, bucket, self, env, value)
  local origin, world = env.player.Character and env.player.Character.Position, env.opts.world
  if origin == nil or world == nil or type(world.place_delivery) ~= "function" then return end
  local log_tag = "[" .. spec.tag .. "]"
  for _, key in ipairs(PlayerBehaviorKit.sorted_keys(value.deliveries)) do
    local delivery = value.deliveries[key]
    if delivery.epoch == nil then
      print(log_tag .. " 跳过缺少 epoch 的遗留待交付", env.player.UserId, key)
    elseif delivery.epoch == env.opts.delivery_epoch then
      local mult = 1
      if spec.delivery_mult then mult = spec.delivery_mult(delivery.itemId) end
      local receipt, reason = world:place_delivery(key, "fishPond", {
        kind = "item", itemId = delivery.itemId, count = 1, mult = mult,
        x = origin.x, y = origin.y, z = origin.z + 2,
      })
      if not receipt then
        print(log_tag .. " 待交付保留", env.player.UserId, key, tostring(reason))
        return
      end
      behavior.write(self, spec.delivery_kind, function(draft)
        bucket(draft).deliveries[key] = nil
        return { ok = true }
      end, function(ok)
        if ok then
          local intent = bucket(env.data).intents[delivery.intent]
          if intent and intent.result then behavior.publish(self, intent.result, delivery.intent) end
          behavior.pump(self)
        end
      end)
      return
    end
  end
end

---@return fun(data: table): table<string, any>
---@return fun(scope: table, tree: table, opts: table|nil): table
function PlayerBehaviorKit.install_intent_flow(behavior, spec)
  local box, bucket = PlayerBehaviorKit.methods(behavior, spec)
  behavior.is_disposed = function(self) return self[spec.env_field].lifecycle.disposed end
  behavior.sync_frame_active, behavior.sync_tree = box.sync_frame_active, box.sync_tree
  behavior.current_token, behavior.write = box.current_token, box.write
  behavior.reply = RemoteSend.client_reply(spec.env_field, {
    tag = spec.tag, channel = spec.channel, context = spec.tag .. ".reply", field = "action", returns = "status",
  })

  function behavior.publish(self, result, key)
    local env = self[spec.env_field]
    local response, pending = DeepCopy.copy(result), false
    for _, delivery in pairs(bucket(env.data).deliveries) do
      if delivery.intent == key then pending = true; break end
    end
    local intent = bucket(env.data).intents[key]
    response.requestId, response.seq = key, intent and intent.seq
    if spec.delivery_pending_boolean then
      response.deliveryPending = pending
      if pending then response.grounded = 0 end
    else
      response.deliveryPending = pending or nil
      if pending then response.grounded = nil end
    end
    if intent and intent.token ~= behavior.current_token(self) then response.recovered = true end
    behavior.reply(self, response)
  end

  function behavior.pump(self)
    local env = self[spec.env_field]
    if env.lifecycle.disposed then return end
    behavior.sync_frame_active(self)
    if env.working then return end
    local value = bucket(env.data)
    if drain_intents(behavior, spec, bucket, self, env, value) then return end
    drain_deliveries(behavior, spec, bucket, self, env, value)
  end

  function behavior.replay_intent(self, key, seq, token)
    local env = self[spec.env_field]
    local existing = bucket(env.data).intents[key]
    if not existing then return false end
    if existing.result then
      behavior.publish(self, existing.result, key)
    else
      local reason = existing.state == "cancelled" and "cancel"
        or (spec.replay_check_recovered and existing.token ~= token and existing.state == "awaiting"
          and not env.outcomes[key] and "unknown")
        or "pending"
      behavior.reply(self, {
        ok = false, reason = reason, requestId = key, seq = seq, deliveryPending = reason ~= "cancel",
      })
    end
    behavior.pump(self)
    return true
  end

  function behavior.submit_intent(self, key, seq, build_intent, open_flow, extra_fail_fields)
    local env = self[spec.env_field]
    local function fail_payload(reason)
      local payload = { ok = false, reason = reason, seq = seq, requestId = key }
      if extra_fail_fields then
        for k, v in pairs(extra_fail_fields) do payload[k] = v end
      end
      return payload
    end
    local accepted, why = behavior.write(self, spec.intent_kind, function(draft)
      local value = bucket(draft)
      value.order = (value.order or 0) + 1
      build_intent(value, value.order)
      return { ok = true }
    end, function(written, reason)
      if not written then behavior.reply(self, { ok = false, reason = reason }); return end
      local function on_outcome(outcome)
        if env.lifecycle.disposed then return end
        env.outcomes[key] = outcome
        if outcome ~= "success" then behavior.reply(self, fail_payload(outcome)) end
        behavior.pump(self)
      end
      local opened, failure = open_flow(on_outcome)
      if not opened then
        env.outcomes[key] = failure or "unavailable"
        behavior.reply(self, fail_payload(failure or "unavailable"))
        behavior.pump(self)
      end
    end)
    if not accepted then behavior.reply(self, { ok = false, reason = why or "pending" }) end
    return true
  end

  local function mount(scope, tree, opts)
    opts = type(opts) == "table" and opts or {}
    ---@type table<string, string?>
    local outcomes = {}
    local env = {
      tree = tree, opts = opts, player = tree.player, data = tree.data, save = opts.save,
      platform = opts.platform, remote = opts.remote, random = opts.random or math.random,
      working = false, ---@type boolean?
      lifecycle = { disposed = false }, ---@type { disposed: boolean }
      outcomes = outcomes, last_seq = nil, ---@type number?
      frame_active = opts.state.new(spec.tag .. ".frame_active", false),
    }
    tree[spec.env_field] = env
    if tree.actions and tree.actions[spec.action_key] then
      scope:subscribe(tree.actions[spec.action_key], function(event)
        event.result = behavior.on_action(tree, env.player, event.payload)
      end)
      if spec.state_action_key and behavior.push_state then
        scope:subscribe(tree.actions[spec.state_action_key], function(event)
          behavior.push_state(tree)
          event.result = true
        end)
      end
    end
    scope:phase(spec.phase_name, env.frame_active, function(frame_scope)
      frame_scope:subscribe(tree.clock.on_frame, function() behavior.pump(tree) end)
    end)
    scope:on_cleanup(function() env.lifecycle.disposed = true; env.outcomes = {} end)
    if behavior.push_state then behavior.push_state(tree) end
    behavior.pump(tree)
    local handle = {
      handle = function(actor, payload) return behavior.on_action(tree, actor, payload) end,
      step = function() behavior.pump(tree) end,
    }
    if behavior.push_state then handle.push_state = function() behavior.push_state(tree) end end
    return handle
  end

  return bucket, mount
end

function PlayerBehaviorKit.resolve_fn(behavior, spec)
  return function(self, payload)
    local env = self[spec.env_field]
    local request_id = payload.operation
    if request_id ~= nil and type(request_id) ~= "table" then return nil, false end
    if request_id == nil then request_id = payload.seq end
    local operation, mode = env.save:resolve_request(env.player, env.data, spec.kind, request_id)
    if not operation then return nil, false end
    if mode ~= "replay" then return operation end
    local accepted = env.save:execute(env.player, env.data, operation, function() return nil, "expired" end,
      function(ok, result)
        if ok then result.operation = operation; behavior.reply(self, result) end
      end)
    return nil, accepted
  end
end

function PlayerBehaviorKit.mounter(spec)
  return function(scope, tree, opts)
    opts = type(opts) == "table" and opts or {}
    ---@type table<string, any>
    local handle = {
      [spec.env_field] = {
        player = tree.player, data = tree.data, save = opts.save, remote = opts.remote,
        tree = tree, opts = opts, cleaned = false, last_seq = 0,
      },
    }
    for name, method in pairs(spec.behavior) do handle[name] = method end
    local function handle_action(actor, payload) return handle:handle(actor, payload) end
    local actions = tree.actions
    if actions and actions[spec.action_key] then
      scope:subscribe(actions[spec.action_key], function(event)
        event.result = handle_action(tree.player, event.payload)
      end)
    end
    scope:on_cleanup(function() handle[spec.env_field].cleaned = true end)
    return { handle = handle_action }
  end
end

return PlayerBehaviorKit
