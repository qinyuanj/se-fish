local GameCfg = require('common.rules.game_cfg')
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')
local WorldQuery = require('server.host.world_query')

local CrabBehaviors = {}

local function reset_rhythm(fish, now, params)
    if params.ActiveSec then fish.ActiveUntil = now + params.ActiveSec end
    fish.JabAt = -1
    fish.PinchAt = -1
    fish.SpecialAt = now + (params.SpinSec or 0)
    fish.ChargeAt = now + (params.ChargeSec or 0)
end

local function init(fish, now, params)
    reset_rhythm(fish, now, params)
end

-- 眩晕苏醒：位移清零、等唤醒时刻、按原始配置重置节奏。
-- 返回 true 表示本帧到此为止（仍在眩晕中）。
local function wake_from_stun(mgr, fish, body, now)
    if fish.State ~= 'stunned' then return false end
    WorldQuery.set_velocity(body, Vector3.New(0, 0, 0))
    if now < (fish.wake_at or math.huge) then return true end
    fish.State, fish.wake_at = mgr.State.Combat, nil
    -- 唤醒使用原始配置；普通 step 继续使用宿主合并 BossMoves 后的参数。
    local original_params = GameCfg.FishCombat and GameCfg.FishCombat.kingCrab
    ---@cast original_params table?
    if original_params then reset_rhythm(fish, now, original_params) end
    if mgr.set_anim_state then mgr:set_anim_state(fish, 'move', now) end
    mgr:publish_combat(fish)
    return false
end

-- 乱刺分段：预警期内不出刺（-1），之后按步长算到第几段。
local function jab_slots(elapsed, windup, params)
    if elapsed <= windup then return -1 end
    return math.min(params.JabsPerSide * 2 - 1, math.floor((elapsed - windup) / params.JabStepSec + 1e-9) - 1)
end

-- 单段命中结算：目标仍有效、在咬距内、且在头前才吃伤害。
local function jab_hit(mgr, fish, move, pos, params)
    local target, tp = mgr:is_target_valid(move.Target, pos, params)
    if not target then return end
    if not FishBehaviorKit.within_bite(pos, tp, params) then return end
    if not FishBehaviorKit.in_head_zone(pos, fish.facing, tp, params) then return end
    mgr:hit(fish, move.Target, params.JabDamage, 'jab')
end

-- 乱刺招式推进：同段重复帧不双结算，段末收招。
local function step_jab_move(mgr, fish, now, pos, params, move)
    local slot = jab_slots(now - move.at, FishBehaviorKit.boss_windup(fish, 'jab'), params)
    if slot > (move.last_slot or -1) then
        move.last_slot = slot
        if mgr.trigger_attack_anim then mgr:trigger_attack_anim(fish, now) end
        jab_hit(mgr, fish, move, pos, params)
    end
    if now < move.strike_at - 1e-9 then return end
    mgr:end_move(fish, 'jab-end')
end

-- 起手乱刺：不在咬距就持续追击（含冷却期间），已在咬距内再等冷却结束后起招。
local function begin_jab(mgr, fish, now, pos, params, dt)
    local target, tp = mgr:choose_target(fish, pos, params)
    if not target then
        if mgr.ai then mgr.ai:custom(fish) end
        if mgr.set_anim_state then mgr:set_anim_state(fish, 'idle', now) end
        return
    end
    if not FishBehaviorKit.within_bite(pos, tp, params) then
        FishBehaviorKit.chase_step(mgr, fish, pos, tp, dt, params, '帝王蟹', nil, true)
        return
    end
    if now < (fish.JabAt or 0) then return end
    fish.JabAt = now + params.JabIntervalSec
    mgr:start_move(fish, 'jab', pos, target, tp, now,
        FishBehaviorKit.boss_windup(fish, 'jab') + params.JabStepSec * params.JabsPerSide * 2, params.BiteRange)
end

local function step_king_crab(mgr, fish, now, pos, params)
    local body = fish.carrier.body
    if wake_from_stun(mgr, fish, body, now) then return end
    if now >= (fish.ActiveUntil or math.huge) then
        mgr:stun_fish(fish, now, params)
        return
    end

    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    local move = fish.Move
    if move then
        if move.Name == 'jab' then step_jab_move(mgr, fish, now, pos, params, move) end
        return
    end
    begin_jab(mgr, fish, now, pos, params, dt)
end

-- 夹击段数：蓄力期内为 0，之后按步长算到第几段。
local function pinch_strike_index(fish, move, now, params)
    local elapsed = now - move.at
    local windup = FishBehaviorKit.boss_windup(fish, 'pinch')
    if elapsed <= windup then return 0 end
    return math.min(params.PinchStrikes,
        math.floor((elapsed - windup) / params.PinchStepSec + 1e-9))
end

-- 夹击：按 windup + 步长算到第几段命中，每段只结算一次。
local function step_pinch_move(mgr, fish, now, pos, params, move)
    local strike = pinch_strike_index(fish, move, now, params)
    if strike > (move.last_strike or 0) and strike >= 1 then
        move.last_strike = strike
        local target, tp = mgr:is_target_valid(move.Target, pos, params)
        if target and FishBehaviorKit.within_bite(pos, tp, params)
            and FishBehaviorKit.in_head_zone(pos, fish.facing, tp, params) then
            mgr:hit(fish, move.Target, params.PinchDamage, 'pinch')
        end
    end
    if now < move.strike_at - 1e-9 then return end
    mgr:end_move(fish, 'pinch-end')
end

-- 冲锋：windup 结束后沿锁定朝向推进冲程并按经过路径只判定一次命中。
local function step_charge_move(mgr, fish, now, pos, params, move)
    local windup = FishBehaviorKit.boss_windup(fish, 'charge')
    local dash_start = move.at + windup
    if now >= dash_start then
        if not move.dash_from then
            move.dash_from = { x = pos.x, y = pos.y, z = pos.z }
        end
        local facing = fish.facing or { x = 0, z = 1 }
        local max_dist = params.ChargeDistance or 8
        local dash_speed = params.ChargeSpeed or (mgr:speed(fish) * 1.4)
        local progress = math.min(max_dist, math.max(0, (now - dash_start) * dash_speed))
        if progress > 0 then
            WorldQuery.set_position(fish.carrier.body, Vector3.New(
                move.dash_from.x + facing.x * progress, pos.y,
                move.dash_from.z + facing.z * progress))
        end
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
    if now < move.strike_at - 1e-9 then return end
    mgr:end_move(fish, 'charge-end')
end

-- 旋转：每 tick 结算一次范围内的玩家。
local function step_spin_move(mgr, fish, now, pos, params, move)
    local tick = math.min(params.SpinDurationSec, math.max(0, math.floor(now - move.at)))
    if tick > (move.last_tick or 0) then
        move.last_tick = tick
        for _, player in ipairs(mgr:players()) do
            local valid, cp = mgr:is_target_valid(player, move.Center)
            if valid and (cp.x - pos.x)^2 + (cp.z - pos.z)^2 <= params.SpinRadius^2 then
                mgr:hit(fish, player, params.SpinDamage, 'spin')
            end
        end
    end
    if now < move.strike_at - 1e-9 then return end
    mgr:end_move(fish, 'spin-end')
end

-- 进行中的招式推进：任何招式在本帧都不会再往下走。
local function advance_boss_move(mgr, fish, now, pos, params, move)
    if move.Name == 'pinch' then step_pinch_move(mgr, fish, now, pos, params, move) return end
    if move.Name == 'charge' then step_charge_move(mgr, fish, now, pos, params, move) return end
    if move.Name == 'spin' then step_spin_move(mgr, fish, now, pos, params, move) return end
end

-- 按优先级起特殊技：旋转 → 冲锋 → 夹击；特殊技带起手距离门控避免远距原地空放。
local function start_boss_move(mgr, fish, now, pos, params, target, tp)
    local dist_sq = FishBehaviorKit.distance_sq(pos, tp)
    local spin_engage = params.SpinEngageRange or (math.max(params.SpinRadius or 3, params.BiteRange or 2.5) + 1.5)
    if now >= (fish.SpecialAt or math.huge) and dist_sq <= spin_engage * spin_engage then
        fish.SpecialAt = now + params.SpinSec
        mgr:start_move(fish, 'spin', pos, target, tp, now, params.SpinDurationSec, params.SpinRadius)
        return true
    end
    local charge_engage = params.ChargeEngageRange or (math.max(params.ChargeRange or 2.5, params.BiteRange or 2.5) + 8)
    if now >= (fish.ChargeAt or math.huge) and dist_sq <= charge_engage * charge_engage then
        fish.ChargeAt = now + params.ChargeSec
        mgr:start_move(fish, 'charge', pos, target, tp, now, params.ChargeWindowSec, params.ChargeRange)
        return true
    end
    if now >= (fish.PinchAt or 0) and FishBehaviorKit.within_bite(pos, tp, params) then
        fish.PinchAt = now + params.PinchCooldownSec
        mgr:start_move(fish, 'pinch', pos, target, tp, now,
            FishBehaviorKit.boss_windup(fish, 'pinch') + params.PinchStepSec * params.PinchStrikes, params.BiteRange)
        return true
    end
    return false
end

local function step_crab_boss(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    local move = fish.Move
    if move then
        advance_boss_move(mgr, fish, now, pos, params, move)
        return
    end
    local target, tp = mgr:choose_target(fish, pos, params)
    if not target then
        if mgr.ai then mgr.ai:custom(fish) end
        if mgr.set_anim_state then mgr:set_anim_state(fish, 'idle', now) end
        return
    end
    if start_boss_move(mgr, fish, now, pos, params, target, tp) then return end
    if not FishBehaviorKit.within_bite(pos, tp, params) then
        FishBehaviorKit.chase_step(mgr, fish, pos, tp, dt, params, '蟹老板', nil, true)
    end
end

CrabBehaviors.kingCrab = { init = init, step = step_king_crab }
CrabBehaviors.crabBoss = { init = init, step = step_crab_boss }

return CrabBehaviors
