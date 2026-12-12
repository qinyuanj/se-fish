local GameCfg = require("common.rules.game_cfg")
local FishCatch = require("common.rules.fish_catch")
local Protocol = require("common.rules.protocol")
local RateLimit = require("common.rules.rate_limit")
local ReelProgress = require("common.rules.reel_progress")
local State = require("common.packages.spoke.api").State
local FishingPhaseRead = require("server.gameplay.player.fishing_phase_read")
local Inventory = require("server.gameplay.player.inventory")
local RemoteSend = require("server.host.remote_send")

local FishingPhase = {}
local FishingBehavior = {}

local now_of = FishingPhaseRead.now_of
local character_of = FishingPhaseRead.character_of
local selected_rod = FishingPhaseRead.selected_rod
local cast_landing = FishingPhaseRead.cast_landing
local hook_position = FishingPhaseRead.hook_position
local copy_holding = FishingPhaseRead.copy_holding
local line_start_pos = FishingPhaseRead.line_start_pos
local attach_line_start = FishingPhaseRead.attach_line_start
local play_fishing_animation = FishingPhaseRead.play_fishing_animation
local stop_animation = FishingPhaseRead.stop_animation
local play_landed_animation = FishingPhaseRead.play_landed_animation

function FishingBehavior.set_fishing_state(self, active)
  local tree = self.fishing_env.tree
  local sig = tree and tree.states and tree.states.is_fishing
  if sig and sig:now() ~= active then sig:set(active) end
end

function FishingBehavior.stop_fishing_anim(self)
  local track = self.fishing_track
  self.fishing_track = nil
  if track then stop_animation(self.fishing_env.player, track) end
end

function FishingBehavior.start_fishing_anim(self, character)
  self:stop_fishing_anim()
  self.fishing_track = play_fishing_animation(self.fishing_env.player, character)
end

function FishingBehavior.create_line(self, cast_id, landing)
  local env = self.fishing_env
  local maker = env.create_unit
  if type(maker) ~= "function" and env.world and type(env.world.CreateUnit) == "function" then
    maker = function(kind, props) return env.world:CreateUnit(kind, props) end
  end
  if self.line_unit or type(maker) ~= "function" or not landing then return end
  local ok, unit = pcall(maker, "LinkEffectUnit", {
    Name = "CastLine_" .. tostring(cast_id),
    EffectId = GameCfg.Casting.LineEffect,
    Position = line_start_pos(env.tree, landing),
    EndPosition = Vector3.New(landing.x, landing.y, landing.z),
  })
  if ok and unit then
    self.line_unit = unit
    attach_line_start(env.player, unit, env.tree)
  else
    print("[FishingPhase] 创建钓线失败", env.player.UserId, tostring(unit))
  end
end

function FishingBehavior.destroy_line(self)
  local unit = self.line_unit
  self.line_unit = nil
  if unit and type(unit.Destroy) == "function" then
    local ok, err = pcall(unit.Destroy, unit)
    if not ok then print("[FishingPhase] 销毁钓线失败", self.fishing_env.player.UserId, tostring(err)) end
  end
end

local function fire_on(channel, tag)
  return function(self, payload)
    local env = self.fishing_env
    RemoteSend.fire_client(env.remote, channel, env.player, payload, tag)
  end
end

function FishingBehavior.fire_cast(self, payload)
  local env = self.fishing_env
  if type(payload) == "table" and payload.seq == nil then
    env.cast_state_seq = (env.cast_state_seq or 0) + 1
    payload.seq = env.cast_state_seq
  end
  RemoteSend.fire_client(env.remote, Protocol.S2C.CastState, env.player, payload, "FishingBehavior.fire_cast")
end

FishingBehavior.fire_reel = fire_on(Protocol.S2C.ReelState, "FishingBehavior.fire_reel")

function FishingBehavior.holding_info(self)
  local env = self.fishing_env
  local fish_unit = env.fish_unit
  if fish_unit and type(fish_unit.held_info) == "function" then
    local ok, info = pcall(fish_unit.held_info, fish_unit, env.player)
    if ok then return copy_holding(info) end
    print("[FishingPhase] 读取持鱼信息失败", tostring(info))
  end
  return nil
end

function FishingBehavior.publish(self, reason)
  if self.cleaned then return end
  local session = self.session
  local result = reason and { reason = reason } or nil
  if not session then
    self:fire_cast({ phase = "idle", holding = self:holding_info(), result = result })
    return
  end
  local species = session.fishId and GameCfg.Fish[session.fishId]
  self:fire_cast({
    phase = session.phase, castId = session.castId, landing = session.landing, zoneId = session.zoneId,
    fishId = session.fishId, catchSource = species and species.CatchSource or "water",
    hookPosition = hook_position(session), mult = session.mult, reelSession = session.reelSession,
    holding = self:holding_info(), result = result,
  })
end

function FishingBehavior.clear_session(self, reason, notify)
  self.session = nil
  self.active_reel = nil
  self.active_frame:set(false)
  self:destroy_line()
  self:stop_fishing_anim()
  self:set_fishing_state(false)
  if notify ~= false then self:publish(reason) end
end

function FishingBehavior.consume_bait(self)
  local env = self.fishing_env
  local tree = env.tree
  ---@type boolean, any, string?
  local ok, res, bait_id = pcall(Inventory.consume_selected_bait, tree)
  if not ok then
    print("[FishingPhase] 消耗鱼饵失败", env.player.UserId, tostring(res))
    return false, nil
  end
  return res == true, bait_id
end

function FishingBehavior.can_cast(self)
  local env = self.fishing_env
  local tree, fish_unit = env.tree, env.fish_unit
  if tree.memos and tree.memos.can_act and tree.memos.can_act:now() ~= true then return false, "cannotAct" end
  if fish_unit and type(fish_unit.can_cast) == "function" and fish_unit:can_cast(env.player) ~= true then
    return false, "holding"
  end
  return true
end

function FishingBehavior.begin_cast(self, payload)
  local env = self.fishing_env
  local tree = env.tree
  if self.session then
    self:publish()
    self:fire_cast({ phase = self.session.phase, castId = self.session.castId, result = { reason = "alreadyCasting" } })
    return false
  end
  local allowed, deny = self:can_cast()
  if not allowed then self:publish(deny); return false end
  if tree.refresh_character then tree:refresh_character() end

  local slot, entry, definition = selected_rod(tree, payload)
  if not entry then self:publish("invalidRod"); return false end
  local character = character_of(tree)
  if not character then self:publish("unavailable"); return false end

  ---@type boolean, any
  local ok_l, landing, zone = pcall(cast_landing, character, env.zone_snapshot)
  if not (ok_l and landing and zone) then
    if ok_l then
      self:fire_cast({ phase = "idle", result = { reason = landing and "invalidLanding" or "unavailable", landing = landing }, holding = self:holding_info() })
    else
      print("[FishingPhase] 计算落点失败", env.player.UserId, tostring(landing))
      self:publish("unavailable")
    end
    return false
  end

  if env.remote and type(env.remote.check_recd) == "function"
    and env.remote:check_recd(env.player, Protocol.C2S.CastAction, GameCfg.Casting.ActionCooldownSec) then
    self:publish("cooldown")
    return false
  end

  local bait_ok, bait_id = self:consume_bait()
  if not bait_ok then self:publish("baitUnavailable"); return false end
  if type(tree.set_held) == "function" then
    local held = tree.states and tree.states.held and tree.states.held:now() or nil
    if type(held) ~= "table" or held.kind ~= "slot" or held.slot ~= slot then
      tree:set_held({ kind = "slot", id = entry.itemId, slot = slot })
    end
  end

  self.next_cast_id = self.next_cast_id + 1
  self.session = {
    castId = self.next_cast_id, phase = "cast", landing = landing, zoneId = zone.Id,
    baitId = bait_id, slot = slot, rodLevel = definition.Level or 1,
    hookAt = now_of(tree) + GameCfg.Casting.HookDelaySec,
  }
  self.active_frame:set(true)
  self:set_fishing_state(true)
  self:create_line(self.session.castId, landing)
  self:start_fishing_anim(character)
  self:publish()
  if env.quest and type(env.quest.notify) == "function" then
    env.quest:notify("CastWater", env.player, {
      itemId = bait_id,
      eventId = "cast:" .. tostring(env.player.UserId) .. ":" .. tostring(self.session.castId),
    })
  end
  return true
end

function FishingBehavior.hook_now(self)
  local env = self.fishing_env
  local tree, session = env.tree, self.session
  if not session or session.phase ~= "cast" or now_of(tree) < session.hookAt then return end
  local boss = session.baitId and GameCfg.Casting.BossBait and GameCfg.Casting.BossBait[session.baitId] or nil
  local forced = (GameCfg.Debug and GameCfg.Debug.Enabled == true) and self.next_fish or nil
  local pool = (env.zone_snapshot and env.zone_snapshot.Casting and env.zone_snapshot.Casting[session.zoneId])
    or GameCfg.Casting.Zones[session.zoneId]
  local fish_id = forced and (forced.fishId or boss) or boss
    or FishCatch.select(pool, session.rodLevel, session.baitId, env.random_fn)
  if not fish_id then self:clear_session("noFish"); return end

  self.next_reel_id = self.next_reel_id + 1
  session.phase, session.fishId = "hooked", fish_id
  session.forcedFishSerial = forced and forced.serial or nil
  session.mult = FishCatch.multiplier(env.random_fn)
  session.reelSerial = self.next_reel_id
  session.reelSession = tostring(self.next_reel_id) .. ":" .. tostring(env.player.UserId)
  local receiver = RateLimit.new_receiver({
    WindowSec = GameCfg.HighFreqInput.WindowSec, MaxCount = GameCfg.HighFreqInput.MaxCount,
  })
  receiver:set_session(session.reelSession)
  local t_now = now_of(tree)
  local reel_cfg = GameCfg.reel_cfg_for_fish(fish_id)
  self.active_reel = {
    id = session.reelSession, receiver = receiver,
    progress = ReelProgress.new(t_now, reel_cfg), lastReport = t_now,
  }
  self:fire_reel({
    action = "started", session = self.active_reel.id,
    progress = self.active_reel.progress.Progress, clickGain = reel_cfg.ClickGain,
  })
  self:publish()
end

function FishingBehavior.finish_reel(self, outcome, notify)
  local tree = self.fishing_env.tree
  if not self.session or not self.active_reel or self.session.phase ~= "hooked" then return end
  local current, current_reel = self.session, self.active_reel
  current_reel.receiver:end_session()
  self.active_reel = nil
  if outcome == "landed" then
    current.phase = "landed"
    current.idleAt = now_of(tree) + GameCfg.Casting.LandedHoldSec
    self:destroy_line()
    self:stop_fishing_anim()
    self:set_fishing_state(false)
    self:land_fish(current)
    if notify ~= false then
      self:publish()
      self:fire_reel({ action = outcome, session = current_reel.id, progress = current_reel.progress.Progress })
    end
    return
  end
  current.phase = "unhooked"
  if notify ~= false then
    self:publish()
    self:fire_reel({ action = outcome or "unhooked", session = current_reel.id, progress = current_reel.progress.Progress })
  end
  self:clear_session()
end

function FishingBehavior.land_fish(self, current)
  local env = self.fishing_env
  local player = env.player
  local ch = character_of(env.tree)
  play_landed_animation(player, ch)
  if env.compendium and type(env.compendium.record_landing) == "function" then
    local ok, recorded, reason = pcall(env.compendium.record_landing, env.compendium, player, {
      fishId = current.fishId, mult = current.mult, reelSerial = current.reelSerial,
    })
    if not ok then print("[FishingPhase] 图鉴入账失败", player.UserId, tostring(recorded))
    elseif not recorded and reason ~= "replay" then print("[FishingPhase] 图鉴未入账", player.UserId, current.fishId, tostring(reason)) end
  end
  if env.fish_unit and type(env.fish_unit.spawn_landed) == "function" then
    local origin, rot = ch and ch.Position, ch and ch.Rotation
    if origin and rot and type(rot.GetForward) == "function" then
      local fwd = rot:GetForward()
      local len = fwd and math.sqrt(fwd.x * fwd.x + fwd.z * fwd.z) or 0
      local dx = len >= 0.01 and (GameCfg.Casting.LandingOffset * fwd.x / len) or 0
      local dz = len >= 0.01 and (GameCfg.Casting.LandingOffset * fwd.z / len) or 0
      local pos = { x = origin.x + dx, y = origin.y + GameCfg.Casting.LandingHeight, z = origin.z + dz }
      local ok, fish, err = pcall(env.fish_unit.spawn_landed, env.fish_unit, player, {
        fishId = current.fishId, mult = current.mult,
      }, pos)
      if not ok then print("[FishingPhase] 上岸生成活鱼失败", player.UserId, tostring(fish))
      elseif not fish then print("[FishingPhase] 上岸生成活鱼失败", player.UserId, current.fishId, tostring(err)) end
    end
  end
  if env.quest and type(env.quest.notify) == "function" then
    env.quest:notify("Land", player, { itemId = current.fishId, eventId = "reel:" .. tostring(current.reelSession) })
  end
end

function FishingBehavior.advance_whole_second_decay(self, active_reel, now)
  local whole = math.floor(now)
  if (active_reel.decayedAt or math.floor(active_reel.progress.Time)) >= whole then return false, nil end
  active_reel.decayedAt = whole
  local decay_outcome = active_reel.progress:advance(whole)
  if decay_outcome then
    self:finish_reel(decay_outcome, true)
    return true, decay_outcome
  end
  return true, nil
end

local function grace_expired(self, reel, now)
  local zero_at = reel.progress.zero_at
  if not zero_at or now <= zero_at + GameCfg.Reel.GraceSec then return false end
  local outcome = reel.progress:advance(now)
  if not outcome then return false end
  self:finish_reel(outcome, true)
  return true
end

function FishingBehavior.accept_clicks(self, payload)
  local reel = self.active_reel
  if not reel or not self.session or self.session.phase ~= "hooked" or type(payload) ~= "table" or payload.s ~= reel.id then
    return false
  end
  local tree = self.fishing_env.tree
  if type(tree.request_action) == "function" and tree:request_action("reel") ~= true then return false end
  local states = tree.states
  if states and ((states.is_paralyzed and states.is_paralyzed:now() == true)
      or (states.life_phase and states.life_phase:now() ~= "alive")) then
    return false
  end
  local now = now_of(tree)
  local result = reel.receiver:accept(now, payload)
  if result.Status ~= RateLimit.Result.Ok then return false end
  if grace_expired(self, reel, now) then return true end
  local _, decayed = self:advance_whole_second_decay(reel, now)
  if decayed then return true end
  local outcome = reel.progress:advance(now, result.accepted, 0)
  if outcome then
    self:finish_reel(outcome, true)
  else
    self:fire_reel({
      action = "progress", session = reel.id, progress = reel.progress.Progress,
      accepted = result.accepted, q = payload.q,
    })
  end
  return true
end

function FishingBehavior.close_reel(self, payload)
  local reel = self.active_reel
  if not reel or type(payload) ~= "table" or payload.session ~= reel.id then return false end
  reel.progress:advance(now_of(self.fishing_env.tree))
  self:finish_reel(reel and reel.progress and reel.progress.Result or "unhooked", true)
  return true
end

function FishingBehavior.reel_back(self)
  local env, session = self.fishing_env, self.session
  if not session or (session.phase ~= "cast" and session.phase ~= "unhooked") then return false end
  if env.remote and type(env.remote.check_recd) == "function"
    and env.remote:check_recd(env.player, Protocol.C2S.CastAction, GameCfg.Casting.ActionCooldownSec) then
    return false
  end
  self:clear_session()
  return true
end

function FishingBehavior.drop_held(self)
  local env = self.fishing_env
  local fish_unit = env.fish_unit
  if not fish_unit or type(fish_unit.drop) ~= "function" then return false end
  if env.remote and type(env.remote.check_recd) == "function"
    and env.remote:check_recd(env.player, Protocol.C2S.CastAction, GameCfg.Casting.ActionCooldownSec) then
    return false
  end
  fish_unit:drop(env.player)
  return true
end

function FishingBehavior.tick(self)
  local tree = self.fishing_env.tree
  if self.cleaned or not self.session then return end
  if self.session.phase ~= "hooked" then
    if self.session.phase == "cast" then
      self:hook_now()
    elseif self.session.phase == "landed" and self.session.idleAt and now_of(tree) >= self.session.idleAt then
      self:clear_session()
    end
    return
  end
  local reel = self.active_reel
  if not reel then return end
  local now = now_of(tree)
  local stepped, decay_outcome = self:advance_whole_second_decay(reel, now)
  if decay_outcome then return end
  if stepped then
    reel.lastReport = now
    self:fire_reel({ action = "progress", session = reel.id, progress = reel.progress.Progress, accepted = 0 })
  end
  grace_expired(self, reel, now)
end

function FishingBehavior.on_life_phase(self)
  local phase_name = self.fishing_env.tree.states.life_phase:now()
  if phase_name == "alive" then return end
  if self.session and (self.session.phase == "hooked" or self.session.phase == "cast") then
    if self.active_reel then
      self:finish_reel("unhooked", true)
    else
      self.session.phase = "unhooked"
      self:destroy_line()
      self:stop_fishing_anim()
      self:set_fishing_state(false)
      self:publish()
    end
    return
  end
  self:destroy_line()
  self:stop_fishing_anim()
  self:set_fishing_state(false)
end

function FishingBehavior.cleanup(self)
  if self.active_reel then self.active_reel.receiver:end_session(); self.active_reel = nil end
  local had = self.session
  self.session, self.next_fish = nil, nil
  self.active_frame:set(false)
  self:destroy_line()
  self:stop_fishing_anim()
  self:set_fishing_state(false)
  if had then self:publish() end
  self.cleaned = true
end

function FishingBehavior.push_state(self) if not self.cleaned then self:publish() end end

function FishingBehavior.abort(self)
  if self.cleaned or not self.session then return false end
  self:clear_session()
  return true
end

function FishingBehavior.set_next_fish(self, fish_id)
  if self.cleaned then return false end
  self.next_fish_serial = self.next_fish_serial + 1
  self.next_fish = { fishId = fish_id, serial = self.next_fish_serial }
  if self.session and self.session.phase == "hooked" then
    self.session.fishId = fish_id
    self.session.forcedFishSerial = self.next_fish.serial
    self:publish()
  end
  return true
end

function FishingBehavior.cast(self, payload)
  if self.cleaned or type(payload) ~= "table" then return false end
  if payload.action == "Reel" then return self:reel_back() end
  if payload.action == "Drop" then return self:drop_held() end
  if payload.action == "Request" then self:publish(); return true end
  if payload.action == "Cast" then return self:begin_cast(payload) end
  return false
end

function FishingBehavior.reel(self, kind, payload)
  if self.cleaned then return false end
  return kind == "close" and self:close_reel(payload) or self:accept_clicks(payload)
end

function FishingPhase.mount(scope, tree, opts)
  opts = type(opts) == "table" and opts or {}
  ---@type table<string, any>
  local handle = {
    line_unit = nil, fishing_track = nil, session = nil, active_reel = nil, next_cast_id = 0, next_reel_id = 0,
    next_fish = nil, next_fish_serial = 0, cleaned = false,
    active_frame = State.new("FishingPhase.active_frame", false),
  }
  handle.fishing_env = {
    scope = scope, tree = tree, player = tree.player, remote = opts.remote,
    fish_unit = opts.fish_unit, compendium = opts.compendium, quest = opts.quest,
    random_fn = opts.random or math.random, world = opts.world, create_unit = opts.create_unit,
    zone_snapshot = opts.zone_snapshot,
  }
  for name, method in pairs(FishingBehavior) do handle[name] = method end

  scope:subscribe(tree.clock.on_second, function() handle:tick() end)
  scope:phase("FishingActiveFrame", handle.active_frame, function(fs)
    fs:subscribe(tree.clock.on_frame, function() handle:tick() end)
  end)
  if tree.states and tree.states.life_phase and type(tree.states.life_phase.subscribe) == "function" then
    scope:subscribe(tree.states.life_phase, function() handle:on_life_phase() end)
  end
  scope:on_cleanup(function() handle:cleanup() end)
  return handle
end

return FishingPhase