local BodyRead = require("server.host.body_read")
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local GrillCurve = require("common.rules.grill_curve")
local Spoke = require("common.packages.spoke.api")
local State = Spoke.State
local GrillRules = require("server.gameplay.player_tree.grill_rules")

local PlayerGrill = {}
local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar
local cfg = GrillRules.cfg
local flat_distance = GrillRules.flat_distance
local is_token = GrillRules.is_token
local grillable = GrillRules.grillable
local selected_entry = GrillRules.selected_entry
local place = GrillRules.place
local ensure_recovery = GrillRules.ensure_recovery
local reply = GrillRules.reply
local push_state = GrillRules.push_state
local fail = GrillRules.fail
local anchor_in_range = GrillRules.anchor_in_range
local rate_of = GrillRules.rate_of
local pending_rate = GrillRules.pending_rate

local function is_servable(state) return state == "cooking" or state == "ready" end

local function set_cooking(env, active)
  if not env.cleaned and env.is_cooking:now() ~= active then env.is_cooking:set(active) end
end

local function apply_tree_snapshot(env)
  if type(env.tree.apply_save_snapshot) == "function" then env.tree:apply_save_snapshot(env.data) end
end

local function sync_done(env)
  return function(written) if written then apply_tree_snapshot(env) end end
end

local function publish(env)
  local s = env.session
  push_state(env.remote, env.player, s.state == "idle" and { state = "idle" } or {
    state = s.state, itemId = s.itemId, mult = s.mult, startedAt = s.startedAt, rate = s.rate,
  }, env)
end

local function destroy_visual(env)
  local unit = env.session.visual
  env.session.visual = nil
  if unit then
    local ok_d, _, reason_d = EngineRead.destroy_unit(unit, "PlayerGrill.destroy_visual")
    if not ok_d and reason_d ~= "destroyed" then
      print("[PlayerGrill] 烤制单位销毁失败", env.player and env.player.UserId, tostring(reason_d))
    end
  end
end

local function clear_memory(env)
  local s = env.session
  s.state, s.itemId, s.mult, s.startedAt, s.rate, s.anchorName, s.anchor = "idle", nil, nil, nil, nil, nil, nil
  set_cooking(env, false)
  destroy_visual(env)
end

local function execute(env, kind, seq, transform, done)
  local save, data, player = env.save, env.data, env.player
  if not save or not data then return false, "unavailable" end
  local operation, mode
  if seq == nil then
    operation = save:next_operation(player, kind)
    mode = operation and "new" or "pending"
  else
    operation, mode = save:resolve_request(player, data, kind, seq)
  end
  if not operation then
    if mode == "replay" then return true, "replay" end
    return false, tostring(mode or "invalid")
  end
  local accepted
  if env.tree and type(env.tree.execute_tx) == "function" then
    accepted = env.tree:execute_tx(save, operation, transform, function(written, result)
      if done then done(written == true, result) end
    end)
  else
    accepted = save:execute(player, data, operation, transform, function(written, result)
      if done then done(written == true, result) end
    end)
  end
  return accepted == true, accepted == true and "accepted" or "rejected"
end

local function settle_burn(env)
  local s = env.session
  if not is_servable(s.state) then return false end
  local item_id = s.itemId
  s.state = "burnt"
  if not s.exploded then
    s.exploded = true
    local center, opts = s.anchor and s.anchor.Position, env.opts
    if center and type(opts.new_hit) == "function" and type(opts.apply_hit) == "function" then
      local list = {}
      if type(opts.players) == "function" then
        local ok, got = pcall(opts.players)
        if ok and type(got) == "table" then list = got
        else print("[PlayerGrill] 读取爆炸范围内玩家失败", env.player and env.player.UserId, ok and ("invalid=" .. type(got)) or tostring(got)) end
      end
      local hit, grill = opts.new_hit(nil, "grillBurn"), cfg()
      for _, other in pairs(list) do
        local pos = other and other.Character and other.Character.Position
        if pos and flat_distance(pos, center) <= grill.BurnRadius then opts.apply_hit(hit, other, grill.BurnDamage) end
      end
    end
  end
  destroy_visual(env)
  execute(env, "grill:burn", nil, function(draft)
    ensure_recovery(draft).grill = nil
    return { ok = true, action = "Burn", itemId = item_id }
  end, sync_done(env))
  clear_memory(env)
  push_state(env.remote, env.player, { state = "burnt" }, env)
  print("[PlayerGrill] 烤糊", env.player.UserId, item_id)
  return true
end

local function settle_current(env, now, reason)
  local s = env.session
  if not is_servable(s.state) then return false end
  local rate = rate_of(s, now)
  if not rate or rate <= 0 then return settle_burn(env) end
  local item_id, mult = s.itemId, s.mult
  local accepted = execute(env, "grill:settle", nil, function(draft)
    ensure_recovery(draft).grill = nil
    local placed = place(draft, item_id, mult, rate, false)
    if not placed then ensure_recovery(draft).grill = { itemId = item_id, mult = mult, cooked = rate } end
    return { ok = true, action = "Settle", itemId = item_id, rate = rate, pending = not placed }
  end, sync_done(env))
  if not accepted then return false end
  destroy_visual(env)
  clear_memory(env)
  publish(env)
  print("[PlayerGrill] 自动结算", env.player.UserId, item_id, reason, "rate=" .. tostring(rate))
  return true
end

local function try_recover(env, now)
  local s, data = env.session, env.data
  if s.state ~= "idle" then return false end
  local recovery = data and data.extra and data.extra.recovery
  local pending = recovery and recovery.grill
  if type(pending) ~= "table" or type(pending.itemId) ~= "string" then return false end
  local rate = pending_rate(pending, now)
  if not rate or rate <= 0 then
    execute(env, "grill:recover", nil, function(draft)
      ensure_recovery(draft).grill = nil
      return { ok = true, action = "Recover", itemId = pending.itemId, rate = 0 }
    end, sync_done(env))
    return true
  end
  if type(data.can_grant) == "function" and not data:can_grant(pending.itemId, 1) then return false end
  local accepted = execute(env, "grill:recover", nil, function(draft)
    ensure_recovery(draft).grill = nil
    if not place(draft, pending.itemId, pending.mult, rate, false) then
      ensure_recovery(draft).grill = { itemId = pending.itemId, mult = pending.mult, cooked = rate }
      return nil, "full"
    end
    return { ok = true, action = "Recover", itemId = pending.itemId, rate = rate }
  end, sync_done(env))
  if accepted then
    publish(env)
    print("[PlayerGrill] 重进恢复", env.player.UserId, pending.itemId, "rate=" .. tostring(rate))
  end
  return accepted
end

local function request_start(env, payload)
  local s, data, remote, player, seq = env.session, env.data, env.remote, env.player, payload.seq
  if is_servable(s.state) then return fail(remote, player, "busy", seq) end
  if env.tree.memos.can_act:now() ~= true then return fail(remote, player, "not-alive", seq) end
  local anchor_name, anchor = anchor_in_range(player, s.anchors, s.zone_snapshot)
  if not anchor_name then return fail(remote, player, "out-of-range", seq) end
  local slot, entry = selected_entry(data)
  if not grillable(entry) then return fail(remote, player, "no-fish", seq) end
  if is_token(entry.itemId) and payload.confirm ~= true then return fail(remote, player, "token-warn", seq) end

  local item_id, mult = entry.itemId, entry.mult
  local started_at, box = env.clock.now(), {}
  local accepted, mode = execute(env, "grill:start", seq, function(draft)
    local draft_slot, draft_entry = selected_entry(draft)
    if draft_slot ~= slot or not grillable(draft_entry) or draft_entry.itemId ~= item_id then return nil, "no-fish" end
    draft.data.containers[ITEM_BAR][slot] = nil
    if draft.data.selected_slot == slot then draft.data.selected_slot = nil end
    local rec = draft.extra and draft.extra.recovery
    local pending = rec and rec.grill
    if type(pending) == "table" then
      local recovered = pending_rate(pending, started_at)
      ensure_recovery(draft).grill = nil
      if recovered and recovered > 0 and not place(draft, pending.itemId, pending.mult, recovered, false) then
        ensure_recovery(draft).grill = { itemId = pending.itemId, mult = pending.mult, cooked = recovered }
        return nil, "full"
      end
    end
    ensure_recovery(draft).grill = { itemId = item_id, mult = mult, at = started_at, anchor = anchor_name }
    return { ok = true, action = "Start", seq = seq, itemId = item_id, mult = mult, startedAt = started_at }
  end, function(written, value)
    if not written then return fail(remote, player, tostring(value or "rejected"), seq) end
    if env.cleaned then return end
    box.result = value
    Spoke.batch(function()
      apply_tree_snapshot(env)
      s.state, s.itemId, s.mult, s.startedAt, s.rate, s.anchorName, s.anchor, s.exploded =
        "cooking", item_id, mult, started_at, nil, anchor_name, anchor, nil
      set_cooking(env, true)
    end)
    if not s.visual and type(s.create_unit) == "function" then
      local visual_props = GrillRules.visual_props(player.UserId, item_id, mult, anchor and anchor.Position, BodyRead.make_vec3)
      local ok, unit = pcall(s.create_unit, "WorldUnit", visual_props)
      if ok and unit then s.visual = unit else print("[PlayerGrill] 烤制单位创建失败", tostring(unit)) end
    end
    reply(remote, player, value)
    publish(env)
    print("[PlayerGrill] 开烤", player.UserId, item_id, mult)
  end)
  if mode == "replay" then return true end
  if not accepted then return fail(remote, player, mode, seq) end
  return box.result or true
end

local function request_takeout(env, payload)
  local s, player, remote, seq = env.session, env.player, env.remote, payload.seq
  if not is_servable(s.state) then return fail(remote, player, "no-session", seq) end
  if env.tree.memos.can_act:now() ~= true then return fail(remote, player, "not-alive", seq) end
  if not anchor_in_range(player, s.anchors, s.zone_snapshot) then return fail(remote, player, "out-of-range", seq) end
  local now = env.clock.now()
  local rate
  if not (s.state == "cooking" and GrillCurve.is_burnt(now - (s.startedAt or now), cfg())) then
    rate = s.rate or GrillCurve.rate(now - s.startedAt, cfg())
  end
  if not rate then settle_burn(env); return fail(remote, player, "burnt", seq) end

  local item_id, mult, box = s.itemId, s.mult, {}
  local accepted, mode = execute(env, "grill:takeout", seq, function(draft)
    ensure_recovery(draft).grill = nil
    if not place(draft, item_id, mult, rate, true) then
      ensure_recovery(draft).grill = { itemId = item_id, mult = mult, cooked = rate }
      box.frozen = true
      return nil, "full"
    end
    return { ok = true, action = "Takeout", seq = seq, itemId = item_id, mult = mult, rate = rate }
  end, function(written, value)
    if env.cleaned then return end
    if not written then
      if tostring(value) == "full" then
        s.state, s.rate = "ready", rate
        set_cooking(env, false); publish(env)
      end
      fail(remote, player, tostring(value or "rejected"), seq)
      return
    end
    Spoke.batch(function() apply_tree_snapshot(env); clear_memory(env) end)
    reply(remote, player, value); publish(env)
    print("[PlayerGrill] 取出", player.UserId, item_id, "rate=" .. tostring(rate))
  end)
  if mode == "replay" then return true end
  if not accepted then return fail(remote, player, mode, seq) end
  if box.frozen then return fail(remote, player, "full", seq) end
  return true
end

local function on_action(env, actor, payload)
  if actor ~= env.player or type(payload) ~= "table" then return false end
  local seq = payload.seq
  if type(seq) ~= "number" or seq ~= math.floor(seq) or seq < 1 or seq > 2147483647 then return false end
  if payload.action == "Start" then return request_start(env, payload) end
  if payload.action == "Takeout" then return request_takeout(env, payload) end
  if payload.action == "Query" then publish(env); return true end
  return false
end

function PlayerGrill.mount(scope, tree, opts)
  opts = type(opts) == "table" and opts or {}
  local player, clock = tree.player, tree.clock
  ---@type table<string, any>
  local session = { player = player, state = "idle", anchors = {}, create_unit = opts.create_unit, zone_snapshot = opts.zone_snapshot }
  local env = {
    tree = tree, opts = opts, player = player, data = tree.data, remote = opts.remote, save = opts.save,
    clock = clock, session = session, cleaned = false, is_cooking = State.new("PlayerGrill.is_cooking", false),
  }
  tree.grill_env = env

  if tree.actions and tree.actions.grill then
    scope:subscribe(tree.actions.grill, function(event) event.result = on_action(env, player, event.payload) end)
  end
  try_recover(env, clock.now())
  if session.state == "idle" then publish(env) end
  scope:subscribe(clock.on_second, function()
    if session.state == "idle" then try_recover(env, clock.now()) end
  end)
  scope:phase("GrillCooking", env.is_cooking, function(ps)
    ps:subscribe(clock.on_frame, function(frame)
      if session.state ~= "cooking" then return end
      local now = (frame and frame.now) and frame.now or clock.now()
      if tree.memos.is_alive:now() ~= true then settle_current(env, now, "downed"); return end
      if GrillCurve.is_burnt(now - (session.startedAt or now), cfg()) then settle_burn(env) end
    end)
  end)
  scope:on_cleanup(function()
    env.cleaned = true
    if is_servable(session.state) then settle_current(env, clock.now(), "leave") end
    destroy_visual(env)
  end)
  return { handle = function(actor, payload) return on_action(env, actor, payload) end }
end

return PlayerGrill