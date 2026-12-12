-- PlayerLife 抢救、重登恢复、生存动作与秒/帧驱动（从 player_life.lua 拆出，L2）。
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local Vitals = require("common.rules.vitals")
local RemoteSend = require("server.host.remote_send")
local LifeVitals = require("server.gameplay.player.life.vitals")
local LifeCombat = require("server.gameplay.player.life.combat")

local LifeActions = {}

local is_finite = Number.is_finite_number
local read_health = LifeVitals.read_health
local reached = LifeVitals.reached

local function position_of(player)
  local ok, pos = EngineRead.read_player_position(player, "PlayerLife.position_of")
  return ok and pos or nil
end

local function horizontal_distance(a, b)
  if not a or not b or not is_finite(a.x) or not is_finite(b.x) then return math.huge end
  local dx, dz = a.x - b.x, (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dz * dz)
end

-- ===== 抢救 =====

function LifeActions._accept_rescue(self, rescuer)
  local env = self.life_env
  if env.states.life_phase:now() ~= "downed" then return false, "not-downed" end
  if env.rescue:now() or env.platform:now() then return false, "busy" end
  local ok_ruid, ruid = EngineRead.read_user_id(rescuer, "PlayerLife._accept_rescue")
  local rescuer_tree = env.opts.lookup_tree and ok_ruid and env.opts.lookup_tree(ruid)
  if not rescuer_tree then return false, "no-rescuer" end
  if rescuer_tree.states.life_phase:now() ~= "alive" then return false, "rescuer-downed" end
  if rescuer_tree.memos and rescuer_tree.memos.can_act and rescuer_tree.memos.can_act:now() ~= true then
    return false, "rescuer-cannot-act"
  end
  local from, to = position_of(rescuer), position_of(env.player)
  if not from or not to then return false, "no-position" end
  if horizontal_distance(from, to) > env.rescue_cfg.Range then return false, "too-far" end
  local now = env.clock.now()
  env.rescue:set({
    by = rescuer,
    startedAt = now,
    endAt = now + env.rescue_cfg.DurationSec,
    startPos = { x = from.x, y = from.y, z = from.z },
    health = read_health(rescuer),
  })
  env.states.life_phase:set("rescuing")
  LifeVitals.publish(self)
  return true
end

function LifeActions.begin_rescue(self, target)
  local env = self.life_env
  local ok_tuid, tuid = EngineRead.read_user_id(target, "PlayerLife.begin_rescue")
  local target_tree = env.opts.lookup_tree and ok_tuid and env.opts.lookup_tree(tuid)
  if not target_tree or type(target_tree._accept_rescue) ~= "function" then return false, "not-downed" end
  return target_tree:_accept_rescue(env.player)
end

function LifeActions.cancel_rescue(self)
  local env = self.life_env
  if not env.rescue:now() then return false end
  env.rescue:set(nil)
  if env.states.life_phase:now() == "rescuing" then
    env.states.life_phase:set("downed")
    LifeVitals.publish(self)
  end
  return true
end

-- ===== 重登恢复 =====

local function write_recover_mark(mark, weak_sec)
  mark.downed, mark.dead = false, false
  mark.downedRemaining, mark.deadRemaining = 0, 0
  mark.weakRemaining = weak_sec
end

function LifeActions.try_recover(self)
  local env = self.life_env
  local player, save_api = env.player, env.save_api
  if env.recover_flying or not env.recovering:now() then return end
  local inst = LifeVitals.live_data(self)
  if not inst or not save_api or type(save_api.resolve_request) ~= "function" then return end
  local operation, mode = save_api:resolve_request(player, inst, "survival:recover", env.episode:now() + 1)
  if mode == "replay" then
    env.recovering:set(false)
    return
  end
  if not operation or type(save_api.execute) ~= "function" then return end
  env.recover_flying = true
  local accepted = save_api:execute(player, inst, operation, function(draft)
    local mark = draft.extra and draft.extra.survival
    if type(mark) ~= "table" then return nil, "no-mark" end
    write_recover_mark(mark, env.survival_cfg.WeakSec)
    return { ok = true }
  end, function(written)
    env.recover_flying = false
    if env.tree:is_disposed() or not written then return end
    env.recovering:set(false)
    local live = LifeVitals.mark_table(self)
    if live and inst.extra and inst.extra.survival and live ~= inst.extra.survival then
      write_recover_mark(live, env.survival_cfg.WeakSec)
    end
    self:_weak_revive(false)
  end)
  if not accepted then env.recover_flying = false end
end

-- ===== 生存动作分发 =====

local function valid_action_seq(seq)
  return is_finite(seq) and seq == math.floor(seq) and seq >= 1
end

function LifeActions.on_use_adrenaline(self, _payload, seq, fail)
  local env = self.life_env
  if not valid_action_seq(seq) then return fail("invalid") end
  local inst = LifeVitals.live_data(self)
  if env.states.life_phase:now() ~= "downed" or env.platform:now() or env.adrenaline_flying then
    return fail("not-downed")
  end
  if not inst or not env.save_api then return fail("unavailable") end
  local item_id = env.survival_cfg.AdrenalineItemId
  local count = type(inst.item_count) == "function" and (inst:item_count(item_id) or 0) or 0
  if count < 1 then
    local platform_api = env.platform_api
    if platform_api and type(platform_api.shop_action) == "function" then
      local ok_shop, err_shop = pcall(platform_api.shop_action, env.player, { action = "OpenAdrenaline" })
      if not ok_shop then print("[PlayerLife] OpenAdrenaline 回调失败", env.player and env.player.UserId, tostring(err_shop)) end
    end
    return fail("no-adrenaline")
  end
  local operation, mode = env.save_api:resolve_request(env.player, inst, "survival:adrenaline", seq)
  if mode == "replay" then return fail("replay") end
  if not operation then return fail(tostring(mode)) end
  local token = env.episode:now()
  env.adrenaline_flying = true
  local accepted, why = env.save_api:execute(env.player, inst, operation, function(draft)
    if type(draft.consume_item) ~= "function" or not draft:consume_item(item_id) then return nil, "no-adrenaline" end
    return { ok = true, seq = seq }
  end, function(written)
    env.adrenaline_flying = false
    if env.tree:is_disposed() then return end
    if not written or env.states.life_phase:now() ~= "downed" or env.episode:now() ~= token then
      return fail("not-downed")
    end
    LifeVitals.rescue_success(self)
    LifeVitals.reply(self, { seq = seq, ok = true, action = "UseAdrenaline" })
  end)
  if not accepted then
    env.adrenaline_flying = false
    fail(why or "pending")
  end
end

local function full_revive_result(self, pending, outcome)
  local env = self.life_env
  if env.tree:is_disposed() or pending.settled then return end
  local current = env.platform:now()
  if current == pending then
    env.platform:set(nil)
    env.states.platform_pending:set(false)
    if outcome == "success" and env.episode:now() == pending.episode and LifeVitals.full_revive(self) then
      pending.settled = true
      LifeVitals.reply(self, { seq = pending.seq, ok = true, action = "FullRevive", mode = pending.mode })
      return
    end
    if outcome == "timeout" then pending.timed_out = true end
    LifeVitals.resume_platform(self, pending)
    LifeVitals.reply(self, {
      seq = pending.seq,
      ok = false,
      action = "FullRevive",
      mode = pending.mode,
      reason = outcome == "success" and "not-revivable" or tostring(outcome),
    })
    return
  end
  -- 支付成功但回调迟到（11-33）：超时解除阻塞后仍在同轮濒死/死亡（含濒死滑入死亡）即补发满血复活。
  local cur_ep, cur_ph = env.episode:now(), env.states.life_phase:now()
  local same_round = cur_ep == pending.episode
    or (pending.phase == "downed" and cur_ph == "dead" and cur_ep == pending.episode + 1)
  if current == nil and pending.timed_out and outcome == "success" and same_round and LifeVitals.full_revive(self) then
    pending.settled = true
    LifeVitals.reply(self, { seq = pending.seq, ok = true, action = "FullRevive", mode = pending.mode, late = true })
  end
end

function LifeActions.on_full_revive(self, payload, seq, fail)
  local env = self.life_env
  local mode = payload.mode
  if not valid_action_seq(seq) or (mode ~= "ad" and mode ~= "goods") then return fail("invalid") end
  local phase = env.states.life_phase:now()
  local blocked = (phase ~= "downed" and phase ~= "dead") and "not-revivable"
    or env.recovering:now() and "recovering"
    or env.platform:now() and "busy"
    or (not env.platform_api) and "unavailable"
  if blocked then return fail(blocked) end

  local pending = { mode = mode, seq = seq, startedAt = env.clock.now(), episode = env.episode:now(), phase = phase }
  env.platform:set(pending)
  env.states.platform_pending:set(true)
  local platform_api = env.platform_api
  local on_result = function(outcome) full_revive_result(self, pending, outcome) end
  local accepted, reason
  if mode == "ad" and type(platform_api.show_ad) == "function" then
    accepted, reason = platform_api:show_ad(env.player, "revive", "revive", on_result)
  elseif mode == "goods" and type(platform_api.purchase) == "function" then
    accepted, reason = platform_api:purchase(env.player, "reviveFull", "revive", on_result)
  end
  if not accepted then
    if env.platform:now() == pending then
      env.platform:set(nil)
      env.states.platform_pending:set(false)
    end
    local why = reason or "unavailable"
    local platform_cfg = GameCfg.Platform or {}
    local text = why == "not_open" and platform_cfg.NotOpenText
      or why == "unavailable" and platform_cfg.UnavailableText or nil
    LifeVitals.reply(self, { seq = payload.seq, ok = false, action = payload.action, mode = payload.mode, reason = why, text = text })
    return
  end
  LifeVitals.publish(self)
end

function LifeActions.on_call_help(self, _payload)
  local env = self.life_env
  local states, clock, survival_cfg, player = env.states, env.clock, env.survival_cfg, env.player
  if states.life_phase:now() ~= "downed" then return end
  local now = clock.now()
  if env.last_help_at and now - env.last_help_at < survival_cfg.HelpCooldownSec then return end
  env.last_help_at = now
  env.help_index = (env.help_index % #survival_cfg.HelpCries) + 1
  if type(env.opts.players) ~= "function" then return end
  local origin = position_of(player)
  if not env.remote then
    print("[PlayerLife] SurvivalHelp 通道获取失败", player and player.UserId, "missing")
    return
  end
  if not origin then return end
  local _, uid = EngineRead.read_user_id(player, "PlayerLife.CallHelp")
  local _, pname = EngineRead.read_field(player, "Name", "PlayerLife.CallHelp")
  for _, other in ipairs(env.opts.players()) do
    if other ~= player then
      local pos = position_of(other)
      if pos then
        local dx, dy, dz = origin.x - (pos.x or 0), origin.y - (pos.y or 0), origin.z - (pos.z or 0)
        if math.sqrt(dx * dx + dy * dy + dz * dz) <= survival_cfg.HelpRadius then
          local ok_send, _, reason_send = RemoteSend.fire_client(env.remote, Protocol.S2C.SurvivalHelp, other, {
            userId = uid, name = pname, text = survival_cfg.HelpCries[env.help_index],
          }, "PlayerLife.CallHelp")
          if not ok_send then print("[PlayerLife] SurvivalHelp 下发失败", uid, other and other.UserId, tostring(reason_send)) end
        end
      end
    end
  end
end

function LifeActions.on_action(self, payload)
  if type(payload) ~= "table" then return end
  local seq = payload.seq
  local function fail(reason)
    LifeVitals.reply(self, { seq = seq, ok = false, action = payload.action, mode = payload.mode, reason = reason })
  end
  if payload.action == "UseAdrenaline" then
    return LifeActions.on_use_adrenaline(self, payload, seq, fail)
  elseif payload.action == "FullRevive" then
    return LifeActions.on_full_revive(self, payload, seq, fail)
  elseif payload.action == "CallHelp" then
    return LifeActions.on_call_help(self, payload)
  end
end

function LifeActions.handle_survival_action(self, payload, skip_cd)
  local env = self.life_env
  if env.tree:is_disposed() or type(payload) ~= "table" then return false end
  if not skip_cd and env.remote and type(env.remote.check_recd) == "function"
      and env.remote:check_recd(env.player, Protocol.C2S.SurvivalAction, GameCfg.Items.ActionCooldownSec) then
    return false
  end
  LifeActions.on_action(self, payload)
  return true
end

-- ===== 秒与帧驱动 =====

function LifeActions.advance_alive_second(self, now)
  local env = self.life_env
  local states, vitals_cfg, tree = env.states, env.vitals_cfg, env.tree
  local locks = states.gm_locks and states.gm_locks:now() or nil
  local god_mode = type(locks) == "table" and locks.god_mode == true
  local lock_hunger = type(locks) == "table" and type(locks.lock_hunger) == "number" and locks.lock_hunger or nil
  local sec = math.floor(now)
  if sec > env.last_hunger_sec then
    local elapsed = math.min(sec - env.last_hunger_sec, vitals_cfg.MaxCatchUpSec)
    env.last_hunger_sec = sec
    local story_state = tree.story and tree.story.States and env.player and tree.story.States[env.player.UserId] or nil
    local reading_story = type(story_state) == "table" and story_state.phase == "started"
    local damage = 0
    if lock_hunger ~= nil then
      if states.hunger:now() ~= lock_hunger then states.hunger:set(lock_hunger) end
    elseif not reading_story then
      local hunger
      hunger, damage = Vitals.advance(states.hunger:now(), elapsed, vitals_cfg)
      if hunger ~= states.hunger:now() then states.hunger:set(hunger) end
    end
    if not god_mode and LifeVitals.carrying_barrel(self, LifeVitals.live_data(self)) then
      LifeCombat.apply_damage(self, vitals_cfg.HeldDamage.DamagePerSec * elapsed, tree:new_hit(nil, "heldItem"))
    end
    if not god_mode and damage > 0 and states.life_phase:now() == "alive" then
      LifeCombat.apply_damage(self, damage, tree:new_hit(nil, "hunger"))
    end
    LifeVitals.write_vitals(self)
  end
  LifeVitals.apply_walk(self)
  if not god_mode then
    local health = read_health(env.player)
    if health and health <= 0 then LifeVitals.enter_dead(self, true) end
  end
end

function LifeActions.on_second(self)
  local env = self.life_env
  if env.tree:is_disposed() or env.tree.session_alive:now() == false then return end
  local now = env.clock.now()
  local phase = env.states.life_phase:now()
  if phase ~= "alive" then env.last_hunger_sec = math.floor(now) end
  if env.platform:now() and phase ~= "alive" then return end
  if phase == "alive" then
    if not env.recovering:now() then LifeActions.advance_alive_second(self, now) end
    return
  end
  if phase == "rescuing" or phase == "downed" then
    if (phase == "downed" and env.adrenaline_flying) then return end
    if reached(now, env.downed_until:now()) then LifeVitals.enter_dead(self, false) end
  elseif phase == "dead" then
    if env.recovering:now() then
      LifeActions.try_recover(self)
    elseif reached(now, env.dead_until:now()) then
      self:_weak_revive()
    end
  end
end

function LifeActions.on_second_tick(self, sec)
  local env = self.life_env
  if sec <= env.rescue_sec then return end
  if env.platform:now() and env.states.life_phase:now() ~= "alive" then
    env.rescue_sec = sec - 1
    return
  end
  env.rescue_sec = sec
  LifeActions.on_second(self)
end

function LifeActions.need_frame_watch(self, ms)
  local env = self.life_env
  local phase = ms:d(env.states.life_phase)
  local paused = ms:d(env.platform)
  return phase ~= "alive" and (phase == "rescuing" or not paused)
end

function LifeActions.frame_rescue(self, now)
  local env = self.life_env
  local current = env.rescue:now()
  if not current then return end
  local rescuer = current.by
  local ok_ruid, ruid = EngineRead.read_user_id(rescuer, "PlayerLife.LifeCountdownFrame")
  local rescuer_tree = env.opts.lookup_tree and ok_ruid and env.opts.lookup_tree(ruid)
  local from = position_of(rescuer)
  local moved = from and current.startPos
    and horizontal_distance(from, current.startPos) > (env.rescue_cfg.InterruptMoveMeters or 1)
  local health = read_health(rescuer)
  local hurt = env.rescue_cfg.InterruptOnDamage and health and current.health and health < current.health
  local rescuer_down = not rescuer_tree or rescuer_tree.states.life_phase:now() ~= "alive"
  if moved or hurt or rescuer_down or not from or position_of(env.player) == nil then
    LifeActions.cancel_rescue(self)
    return
  end
  if reached(now, current.endAt) then
    if reached(now, env.downed_until:now()) and not env.platform:now() then
      LifeVitals.enter_dead(self, false)
      return
    end
    env.rescue:set(nil)
    LifeVitals.rescue_success(self)
  end
end

function LifeActions.on_life_frame(self, frame)
  local env = self.life_env
  if env.tree:is_disposed() or env.tree.session_alive:now() == false then return end
  local now = frame and frame.now or env.clock.now()
  local phase = env.states.life_phase:now()
  if not env.platform:now() then
    if phase == "downed" and not env.adrenaline_flying and reached(now, env.downed_until:now()) then
      LifeVitals.enter_dead(self, false)
      return
    elseif phase == "dead" and not env.recovering:now() and reached(now, env.dead_until:now()) then
      self:_weak_revive()
      return
    end
  end
  if phase == "rescuing" then LifeActions.frame_rescue(self, now) end
end

return LifeActions
