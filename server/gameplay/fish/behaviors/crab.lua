local GameCfg = require('common.rules.game_cfg')
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

local CrabBehaviors = {}

local function reset_rhythm(fish, now, params)
    if params.ActiveSec then fish.ActiveUntil = now + params.ActiveSec end
    fish.JabAt, fish.PinchAt = -1, -1
    fish.SpecialAt = now + (params.SpinSec or 0)
    fish.ChargeAt = now + (params.ChargeSec or 0)
end

local function step_jab_move(mgr, fish, now, pos, params, move)
    local elapsed, windup = now - move.at, FishBehaviorKit.boss_windup(fish, 'jab')
    local slot = elapsed <= windup and -1
        or math.min(params.JabsPerSide * 2 - 1, math.floor((elapsed - windup) / params.JabStepSec + 1e-9) - 1)
    if slot > (move.last_slot or -1) then
        move.last_slot = slot
        if mgr.trigger_attack_anim then mgr:trigger_attack_anim(fish, now) end
        FishBehaviorKit.hit_head_target(mgr, fish, move.Target, pos, params, params.JabDamage, 'jab')
    end
    if now >= move.strike_at - 1e-9 then mgr:end_move(fish, 'jab-end') end
end

local function step_king_crab(mgr, fish, now, pos, params)
    local wake = FishBehaviorKit.wake_if_stunned(mgr, fish, now, false, function()
        local original = GameCfg.FishCombat and GameCfg.FishCombat.kingCrab
        ---@cast original table?
        if original then reset_rhythm(fish, now, original) end
    end)
    if wake == 'waiting' then return end
    if now >= (fish.ActiveUntil or math.huge) then mgr:stun_fish(fish, now, params); return end

    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    local move = fish.Move
    if move then
        if move.Name == 'jab' then step_jab_move(mgr, fish, now, pos, params, move) end
        return
    end
    local target, tp = FishBehaviorKit.choose_target_or_idle(mgr, fish, now, pos, params)
    if not target then return end
    if not FishBehaviorKit.within_bite(pos, tp, params) then
        FishBehaviorKit.chase_step(mgr, fish, pos, tp, dt, params, '帝王蟹', nil, true)
        return
    end
    FishBehaviorKit.try_cooldown_move(mgr, fish, now, pos, target, tp,
        'JabAt', 0, params.JabIntervalSec, 'jab',
        FishBehaviorKit.boss_windup(fish, 'jab') + params.JabStepSec * params.JabsPerSide * 2, params.BiteRange)
end

local function step_pinch_move(mgr, fish, now, pos, params, move)
    local elapsed, windup = now - move.at, FishBehaviorKit.boss_windup(fish, 'pinch')
    local strike = elapsed <= windup and 0
        or math.min(params.PinchStrikes, math.floor((elapsed - windup) / params.PinchStepSec + 1e-9))
    if strike > (move.last_strike or 0) and strike >= 1 then
        move.last_strike = strike
        FishBehaviorKit.hit_head_target(mgr, fish, move.Target, pos, params, params.PinchDamage, 'pinch')
    end
    if now >= move.strike_at - 1e-9 then mgr:end_move(fish, 'pinch-end') end
end

local function step_charge_move(mgr, fish, now, pos, params, move)
    local dash_start = move.at + FishBehaviorKit.boss_windup(fish, 'charge')
    if now >= dash_start then
        FishBehaviorKit.advance_dash_position(fish, pos, move, dash_start, now,
            params.ChargeDistance or 8, params.ChargeSpeed or (mgr:speed(fish) * 1.4), false)
        if not move.hit_done then
            local actual = FishBehaviorKit.read_position(fish.carrier.body) or pos
            local target, tp = mgr:choose_target(fish, actual, params)
            if target and tp and FishBehaviorKit.segment_distance_sq(
                    tp.x, tp.z, pos.x, pos.z, actual.x, actual.z) <= params.ChargeRange ^ 2 then
                move.hit_done = true
                mgr:hit(fish, target, params.ChargeDamage, 'charge')
            end
        end
    end
    if now >= move.strike_at - 1e-9 then mgr:end_move(fish, 'charge-end') end
end

local function step_spin_move(mgr, fish, now, pos, params, move)
    local tick = math.min(params.SpinDurationSec, math.max(0, math.floor(now - move.at)))
    if tick > (move.last_tick or 0) then
        move.last_tick = tick
        FishBehaviorKit.hit_players_in_radius(mgr, fish, pos, move.Center, nil, params.SpinRadius, params.SpinDamage, 'spin')
    end
    if now >= move.strike_at - 1e-9 then mgr:end_move(fish, 'spin-end') end
end

local BOSS_MOVES = { pinch = step_pinch_move, charge = step_charge_move, spin = step_spin_move }

local function start_boss_move(mgr, fish, now, pos, params, target, tp)
    local dist_sq = FishBehaviorKit.distance_sq(pos, tp)
    local spin_engage = params.SpinEngageRange or (math.max(params.SpinRadius or 3, params.BiteRange or 2.5) + 1.5)
    if dist_sq <= spin_engage * spin_engage and FishBehaviorKit.try_cooldown_move(
            mgr, fish, now, pos, target, tp, 'SpecialAt', math.huge, params.SpinSec,
            'spin', params.SpinDurationSec, params.SpinRadius) then
        return true
    end
    local charge_engage = params.ChargeEngageRange or (math.max(params.ChargeRange or 2.5, params.BiteRange or 2.5) + 8)
    if dist_sq <= charge_engage * charge_engage and FishBehaviorKit.try_cooldown_move(
            mgr, fish, now, pos, target, tp, 'ChargeAt', math.huge, params.ChargeSec,
            'charge', params.ChargeWindowSec, params.ChargeRange) then
        return true
    end
    return FishBehaviorKit.within_bite(pos, tp, params) and FishBehaviorKit.try_cooldown_move(
        mgr, fish, now, pos, target, tp, 'PinchAt', 0, params.PinchCooldownSec, 'pinch',
        FishBehaviorKit.boss_windup(fish, 'pinch') + params.PinchStepSec * params.PinchStrikes, params.BiteRange)
end

local function step_crab_boss(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    local move = fish.Move
    if move then
        local handler = BOSS_MOVES[move.Name]
        if handler then handler(mgr, fish, now, pos, params, move) end
        return
    end
    local target, tp = FishBehaviorKit.choose_target_or_idle(mgr, fish, now, pos, params)
    if not target then return end
    if start_boss_move(mgr, fish, now, pos, params, target, tp) then return end
    if not FishBehaviorKit.within_bite(pos, tp, params) then
        FishBehaviorKit.chase_step(mgr, fish, pos, tp, dt, params, '蟹老板', nil, true)
    end
end

CrabBehaviors.kingCrab = { init = reset_rhythm, step = step_king_crab }
CrabBehaviors.crabBoss = { init = reset_rhythm, step = step_crab_boss }

return CrabBehaviors
