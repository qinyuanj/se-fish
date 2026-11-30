local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local GrillCurve = require("common.grill_curve")
local Spoke = require("common.packages.spoke.api")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local GrillRules = require("server.gameplay.grill_rules")

local State = Spoke.State
local PlayerGrill = {}
local GrillBehavior = {}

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

-- cooking 与 ready 都占锅。
local function is_servable(state) return state == "cooking" or state == "ready" end

-- 环境与行为表

function GrillBehavior.new_env(tree, opts)
  opts = type(opts) == "table" and opts or {}
  local player = tree.player
  ---@type table<string, any>
  local session = {
    player = player,
    state = "idle",
    anchors = {},
    create_unit = opts.create_unit,
  }
  return {
    tree = tree,
    opts = opts,
    player = player,
    data = tree.data,
    remote = opts.remote,
    save = opts.save,
    clock = tree.clock,
    session = session,
    cleaned = false,
    is_cooking = State.new("PlayerGrill.is_cooking", false),
  }
end

function GrillBehavior.set_cooking(self, active)
  local env = self.grill_env
  if not env.cleaned and env.is_cooking:now() ~= active then
    env.is_cooking:set(active)
  end
end

function GrillBehavior.sync_tree(self)
  local env = self.grill_env
  if type(env.tree.sync_from_data) == "function" then
    env.tree:sync_from_data(env.data)
  end
end

-- 写成功才同步玩家树。
local function sync_done(self) return function(written) if written then GrillBehavior.sync_tree(self) end end end

function GrillBehavior.public_state(self)
  local session = self.grill_env.session
  if session.state == "idle" then return { state = "idle" } end
  return {
    state = session.state,
    itemId = session.itemId,
    mult = session.mult,
    startedAt = session.startedAt,
    rate = session.rate,
  }
end

function GrillBehavior.publish(self)
  local env = self.grill_env
  push_state(env.remote, env.player, GrillBehavior.public_state(self))
end

function GrillBehavior.destroy_visual(self)
  local env = self.grill_env
  local session = env.session
  local unit = session.visual
  session.visual = nil
  if unit then
    local ok_d, _, reason_d = EngineRead.destroy_unit(unit, "PlayerGrill.destroy_visual")
    if not ok_d and reason_d ~= "destroyed" then
      print("[PlayerGrill] 烤制单位销毁失败", env.player and env.player.UserId, tostring(reason_d))
    end
  end
end

function GrillBehavior.clear_memory(self)
  local session = self.grill_env.session
  session.state = "idle"
  session.itemId = nil
  session.mult = nil
  session.startedAt = nil
  session.rate = nil
  session.anchorName = nil
  session.anchor = nil
  GrillBehavior.set_cooking(self, false)
  GrillBehavior.destroy_visual(self)
end

function GrillBehavior.spawn_visual(self)
  local env = self.grill_env
  local session = env.session
  if session.visual or type(session.create_unit) ~= "function" then return end
  local center = session.anchor and session.anchor.Position
  local ok, unit = pcall(session.create_unit, "WorldUnit", {
    Name = "GrillFish" .. tostring(env.player.UserId),
    Position = center,
  })
  if ok and unit then
    session.visual = unit
    return
  end
  print("[PlayerGrill] 烤制单位创建失败", tostring(unit))
end

-- 爆炸

-- 读爆炸范围内的玩家。
local function blast_players(opts, player)
  if type(opts.players) ~= "function" then return {} end
  local ok, list = pcall(opts.players)
  if ok and type(list) == "table" then return list end
  print("[PlayerGrill] 读取爆炸范围内玩家失败", player and player.UserId,
    ok and ("invalid=" .. type(list)) or tostring(list))
  return {}
end

-- 逐个结算爆炸伤害。
local function apply_blast(opts, hit, players, center)
  local grill = cfg()
  for _, other in pairs(players) do
    local pos = other and other.Character and other.Character.Position
    if pos and flat_distance(pos, center) <= grill.BurnRadius then
      opts.apply_hit(hit, other, grill.BurnDamage)
    end
  end
end

function GrillBehavior.explode(self)
  local env = self.grill_env
  local session, opts, player = env.session, env.opts, env.player
  if session.exploded then return end
  session.exploded = true
  local center = session.anchor and session.anchor.Position
  if not center then return end
  if type(opts.new_hit) ~= "function" then return end
  if type(opts.apply_hit) ~= "function" then return end
  apply_blast(opts, opts.new_hit(nil, "grillBurn"), blast_players(opts, player), center)
end

-- 存档执行

-- 带 seq 走去重，不带走排队。
local function resolve_operation(save, player, data, kind, seq)
  if seq == nil then
    local operation = save:next_operation(player, kind)
    if operation then return operation, "new" end
    return nil, "pending"
  end
  return save:resolve_request(player, data, kind, seq)
end

-- 严格 true 才算落账。
local function execute_result(ok) return ok == true, ok == true and "accepted" or "rejected" end

function GrillBehavior.execute(self, kind, seq, transform, done)
  local env = self.grill_env
  local save, data, player = env.save, env.data, env.player
  if not save or not data then return false, "unavailable" end
  local operation, mode = resolve_operation(save, player, data, kind, seq)
  if not operation then
    if mode == "replay" then return true, "replay" end
    return false, tostring(mode or "invalid")
  end
  local accepted = save:execute(player, data, operation, transform, function(written, result)
    if done then done(written == true, result) end
  end)
  return execute_result(accepted)
end

-- 结算

function GrillBehavior.settle_burn(self)
  local env = self.grill_env
  local session = env.session
  if not is_servable(session.state) then return false end
  local item_id = session.itemId
  session.state = "burnt"
  GrillBehavior.explode(self)
  GrillBehavior.destroy_visual(self)
  GrillBehavior.execute(self, "grill:burn", nil, function(draft)
    ensure_recovery(draft).grill = nil
    return { ok = true, action = "Burn", itemId = item_id }
  end, sync_done(self))
  GrillBehavior.clear_memory(self)
  push_state(env.remote, env.player, { state = "burnt" })
  print("[PlayerGrill] 烤糊", env.player.UserId, item_id)
  return true
end

function GrillBehavior.settle_current(self, now, reason)
  local env = self.grill_env
  local session = env.session
  if not is_servable(session.state) then return false end
  local rate = rate_of(session, now)
  if not rate or rate <= 0 then return GrillBehavior.settle_burn(self) end
  local item_id, mult = session.itemId, session.mult
  local placed = false
  local accepted = GrillBehavior.execute(self, "grill:settle", nil, function(draft)
    ensure_recovery(draft).grill = nil
    placed = place(draft, item_id, mult, rate, false)
    if not placed then
      ensure_recovery(draft).grill = { itemId = item_id, mult = mult, cooked = rate }
    end
    return { ok = true, action = "Settle", itemId = item_id, rate = rate, pending = not placed }
  end, sync_done(self))
  if not accepted then return false end
  GrillBehavior.destroy_visual(self)
  GrillBehavior.clear_memory(self)
  GrillBehavior.publish(self)
  print("[PlayerGrill] 自动结算", env.player.UserId, item_id, reason, "rate=" .. tostring(rate))
  return true
end

-- 重进恢复

-- 读待取回烤鱼。
local function saved_grill(data)
  local recovery = data and data.extra and data.extra.recovery
  local pending = recovery and recovery.grill
  if type(pending) ~= "table" or type(pending.itemId) ~= "string" then return nil end
  return pending
end

-- 糊掉的不能再放回背篓。
local function recover_expired(rate) if not rate then return true end return rate <= 0 end

-- 清槽位并回 Recover(0)。
local function recover_discard(self, pending)
  GrillBehavior.execute(self, "grill:recover", nil, function(draft)
    ensure_recovery(draft).grill = nil
    return { ok = true, action = "Recover", itemId = pending.itemId, rate = 0 }
  end, sync_done(self))
  return true
end

-- 放回背篓，放不回回 full。
local function recover_place(pending, rate)
  return function(draft)
    ensure_recovery(draft).grill = nil
    if not place(draft, pending.itemId, pending.mult, rate, false) then
      ensure_recovery(draft).grill = { itemId = pending.itemId, mult = pending.mult, cooked = rate }
      return nil, "full"
    end
    return { ok = true, action = "Recover", itemId = pending.itemId, rate = rate }
  end
end

-- 背包放不下就不恢复。
local function grant_blocked(data, item_id)
  if type(data.CanGrant) ~= "function" then return false end
  return not data:CanGrant(item_id, 1)
end

function GrillBehavior.try_recover(self, now)
  local env = self.grill_env
  local session, data = env.session, env.data
  if session.state ~= "idle" then return false end
  local pending = saved_grill(data)
  if not pending then return false end
  local rate = pending_rate(pending, now)
  if recover_expired(rate) then return recover_discard(self, pending) end
  if grant_blocked(data, pending.itemId) then return false end
  local accepted = GrillBehavior.execute(self, "grill:recover", nil,
    recover_place(pending, rate), sync_done(self))
  if accepted then
    GrillBehavior.publish(self)
    print("[PlayerGrill] 重进恢复", env.player.UserId, pending.itemId, "rate=" .. tostring(rate))
  end
  return accepted
end

-- 开烤

-- 前置校验，返回失败原因与上下文。
---@return string? reason, table? target
local function start_context(env, payload)
  local session, data = env.session, env.data
  if is_servable(session.state) then return "busy" end
  if env.tree.memos.can_act:now() ~= true then return "not-alive" end
  local anchor_name, anchor = anchor_in_range(env.player, session.anchors)
  if not anchor_name then return "out-of-range" end
  local slot, entry = selected_entry(data)
  if not grillable(entry) then return "no-fish" end
  if is_token(entry.itemId) and payload.confirm ~= true then return "token-warn" end
  return nil, {
    slot = slot, anchorName = anchor_name, anchor = anchor, itemId = entry.itemId, mult = entry.mult,
  }
end

-- 放不下就重新冻结成待落账。
local function restore_freeze(draft, pending, recovered)
  ensure_recovery(draft).grill = { itemId = pending.itemId, mult = pending.mult, cooked = recovered }
  return "full"
end

-- 先放回上次没取回的烤鱼。
local function restore_pending(draft, now)
  local recovery = draft.extra and draft.extra.recovery
  local pending = recovery and recovery.grill
  if type(pending) ~= "table" then return nil end
  local recovered = pending_rate(pending, now)
  ensure_recovery(draft).grill = nil
  if not recovered or recovered <= 0 then return nil end
  if place(draft, pending.itemId, pending.mult, recovered, false) then return nil end
  return restore_freeze(draft, pending, recovered)
end

-- 开烤事务：摘鱼并写下待落账结果。
local function start_draft(target, started_at)
  return function(draft)
    local draft_slot, draft_entry = selected_entry(draft)
    if draft_slot ~= target.slot or not grillable(draft_entry) or draft_entry.itemId ~= target.itemId then
      return nil, "no-fish"
    end
    draft.data.containers[ITEM_BAR][target.slot] = nil
    if draft.data.selected_slot == target.slot then draft.data.selected_slot = nil end
    local reason = restore_pending(draft, started_at)
    if reason then return nil, reason end
    ensure_recovery(draft).grill = {
      itemId = target.itemId, mult = target.mult, at = started_at, anchor = target.anchorName,
    }
    return {
      ok = true, action = "Start", seq = target.seq, itemId = target.itemId, mult = target.mult,
      startedAt = started_at,
    }
  end
end

-- 落账后推进到 cooking。
local function start_done(self, target, started_at, box)
  local env = self.grill_env
  local session, player, remote = env.session, env.player, env.remote
  return function(written, value)
    if not written then return fail(remote, player, tostring(value or "rejected"), target.seq) end
    if env.cleaned then return end
    box.result = value
    SpokeRuntime.batch(function()
      GrillBehavior.sync_tree(self)
      session.state = "cooking"
      session.itemId = target.itemId
      session.mult = target.mult
      session.startedAt = started_at
      session.rate = nil
      session.anchorName = target.anchorName
      session.anchor = target.anchor
      session.exploded = nil
      GrillBehavior.set_cooking(self, true)
    end)
    GrillBehavior.spawn_visual(self)
    reply(remote, player, value)
    GrillBehavior.publish(self)
    print("[PlayerGrill] 开烤", player.UserId, target.itemId, target.mult)
  end
end

function GrillBehavior.request_start(self, payload)
  local env = self.grill_env
  local remote, player, clock = env.remote, env.player, env.clock
  local seq = payload.seq
  local reason, target = start_context(env, payload)
  if not target then return fail(remote, player, reason, seq) end
  target.seq = seq
  local started_at = clock.now()
  local box = {}
  local accepted, mode = GrillBehavior.execute(self, "grill:start", seq,
    start_draft(target, started_at), start_done(self, target, started_at, box))
  if mode == "replay" then return true end
  if not accepted then return fail(remote, player, mode, seq) end
  return box.result or true
end

-- 取出

-- 取出前置校验。
local function takeout_reason(env)
  local session = env.session
  if not is_servable(session.state) then return "no-session" end
  if env.tree.memos.can_act:now() ~= true then return "not-alive" end
  if not anchor_in_range(env.player, session.anchors) then return "out-of-range" end
  return nil
end

-- 糊了返回 nil，改走糊锅结算。
local function takeout_rate(session, now)
  if session.state == "cooking" and GrillCurve.is_burnt(now - (session.startedAt or now), cfg()) then
    return nil
  end
  return session.rate or GrillCurve.rate(now - session.startedAt, cfg())
end

-- 放回背篓，放不下就冻结。
local function takeout_draft(target, box)
  return function(draft)
    ensure_recovery(draft).grill = nil
    if not place(draft, target.itemId, target.mult, target.rate, true) then
      ensure_recovery(draft).grill = { itemId = target.itemId, mult = target.mult, cooked = target.rate }
      box.frozen = true
      return nil, "full"
    end
    return {
      ok = true, action = "Takeout", seq = target.seq, itemId = target.itemId,
      mult = target.mult, rate = target.rate,
    }
  end
end

-- 落账失败退回 ready，成功才清内存。
local function takeout_done(self, target)
  local env = self.grill_env
  local session, player, remote = env.session, env.player, env.remote
  return function(written, value)
    if env.cleaned then return end
    if not written then
      if tostring(value) == "full" then
        session.state = "ready"
        session.rate = target.rate
        GrillBehavior.set_cooking(self, false)
        GrillBehavior.publish(self)
      end
      fail(remote, player, tostring(value or "rejected"), target.seq)
      return
    end
    SpokeRuntime.batch(function()
      GrillBehavior.sync_tree(self)
      GrillBehavior.clear_memory(self)
    end)
    reply(remote, player, value)
    GrillBehavior.publish(self)
    print("[PlayerGrill] 取出", player.UserId, target.itemId, "rate=" .. tostring(target.rate))
  end
end

function GrillBehavior.request_takeout(self, payload)
  local env = self.grill_env
  local session, player, remote = env.session, env.player, env.remote
  local seq = payload.seq
  local reason = takeout_reason(env)
  if reason then return fail(remote, player, reason, seq) end
  local rate = takeout_rate(session, env.clock.now())
  if not rate then
    GrillBehavior.settle_burn(self)
    return fail(remote, player, "burnt", seq)
  end
  local box = {}
  local target = { seq = seq, itemId = session.itemId, mult = session.mult, rate = rate }
  local accepted, mode = GrillBehavior.execute(self, "grill:takeout", seq,
    takeout_draft(target, box), takeout_done(self, target))
  if mode == "replay" then return true end
  if not accepted then return fail(remote, player, mode, seq) end
  if box.frozen then return fail(remote, player, "full", seq) end
  return true
end

-- 客户端请求

-- 请求序号，用作幂等键。
local function valid_seq(seq)
  return type(seq) == "number" and seq == math.floor(seq) and seq >= 1 and seq <= 2147483647
end

function GrillBehavior.on_action(self, actor, payload)
  local player = self.grill_env.player
  if actor ~= player or type(payload) ~= "table" then return false end
  if not valid_seq(payload.seq) then return false end
  if payload.action == "Start" then return GrillBehavior.request_start(self, payload) end
  if payload.action == "Takeout" then return GrillBehavior.request_takeout(self, payload) end
  if payload.action == "Query" then
    GrillBehavior.publish(self)
    return true
  end
  return false
end

-- 装配

-- 把行为表挂到玩家树上。
function GrillBehavior.install(tree, env)
  tree.grill_env = env
end

-- 动作事件，结果写回事件对象。
local function wire_action(scope, tree, env)
  if not (tree.actions and tree.actions.grill) then return end
  scope:subscribe(tree.actions.grill, function(event)
    event.result = GrillBehavior.on_action(tree, env.player, event.payload)
  end)
end

-- 重进与秒心跳的恢复尝试。
local function wire_recover(scope, tree, env)
  local session, clock = env.session, env.clock
  GrillBehavior.try_recover(tree, clock.now())
  if session.state == "idle" then GrillBehavior.publish(tree) end
  scope:subscribe(clock.on_second, function()
    if session.state == "idle" then
      GrillBehavior.try_recover(tree, clock.now())
    end
  end)
end

-- 优先用帧时间。
local function frame_now(frame, clock) if frame and frame.now then return frame.now end return clock.now() end

-- 每帧推进：死了就地结算，糊了糊锅。
local function tick_cooking(tree, now)
  local session = tree.grill_env.session
  if session.state ~= "cooking" then return end
  if tree.memos.is_alive:now() ~= true then
    return GrillBehavior.settle_current(tree, now, "downed")
  end
  if GrillCurve.is_burnt(now - (session.startedAt or now), cfg()) then
    GrillBehavior.settle_burn(tree)
  end
end

-- 帧回调驱动结算。
local function wire_cooking(scope, tree, env)
  local clock = env.clock
  scope:phase("GrillCooking", env.is_cooking, function(ps)
    ps:subscribe(clock.on_frame, function(frame)
      tick_cooking(tree, frame_now(frame, clock))
    end)
  end)
end

-- 离开时把进行中的烤制结算掉。
local function wire_cleanup(scope, tree, env)
  local session, clock = env.session, env.clock
  scope:on_cleanup(function()
    env.cleaned = true
    if is_servable(session.state) then
      GrillBehavior.settle_current(tree, clock.now(), "leave")
    end
    GrillBehavior.destroy_visual(tree)
  end)
end

-- 注册顺序与拆分前一致。
function GrillBehavior.wire(scope, tree)
  local env = tree.grill_env
  wire_action(scope, tree, env)
  wire_recover(scope, tree, env)
  wire_cooking(scope, tree, env)
  wire_cleanup(scope, tree, env)
end

function PlayerGrill.mount(scope, tree, opts)
  local env = GrillBehavior.new_env(tree, opts)
  GrillBehavior.install(tree, env)
  GrillBehavior.wire(scope, tree)
  return {
    handle = function(actor, payload)
      return GrillBehavior.on_action(tree, actor, payload)
    end,
  }
end

return PlayerGrill
