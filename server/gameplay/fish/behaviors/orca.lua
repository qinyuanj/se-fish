local BossMoves = require('common.cfg.boss_moves')
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

local OrcaBehaviors = {}

local function init(fish, now, combat_params, species)
    local params = BossMoves.combat_params(combat_params, BossMoves.key_of(species, fish.fish_id))
    fish.JumpAt = now + params.JumpIntervalSec
    fish.RoarAt = now + params.RoarSec
    fish.TailAt = now + params.TailSec
    fish.ClawAt = -1
end

local ATTACK_SETTLERS = {
    claw = function(mgr, fish, pos, params, move)
        mgr:end_move(fish, 'claw')
        FishBehaviorKit.hit_head_target(mgr, fish, move.Target, pos, params, params.ClawDamage, 'claw')
    end,
    roar = function(mgr, fish, pos, params, move)
        mgr:end_move(fish, 'roar')
        local valid, tp = mgr:is_target_valid(move.Target, pos, params)
        if valid and (tp.x - pos.x)^2 + (tp.z - pos.z)^2 <= params.RoarRange * params.RoarRange then
            mgr:hit(fish, move.Target, params.RoarDamage, 'roar')
        end
    end,
    tail = function(mgr, fish, pos, params)
        mgr:end_move(fish, 'tail')
        local facing = fish.facing or { x = 0, z = 1 }
        FishBehaviorKit.hit_players_in_radius(mgr, fish, pos, pos, params, params.TailRadius, params.TailDamage, 'tail',
            function(cp) return (cp.x - pos.x) * facing.x + (cp.z - pos.z) * facing.z < 0 end)
    end,
}

local function step_attack_move(mgr, fish, now, pos, params, move)
    if move.Name == 'jump' then mgr:advance_jump(fish, now, pos, params); return end
    if now < move.strike_at - 1e-9 then
        if not mgr:is_target_valid(move.Target, pos, params) then mgr:end_move(fish, 'cancel') end
        return
    end
    local settle = ATTACK_SETTLERS[move.Name]
    if settle then settle(mgr, fish, pos, params, move) end
end

local function step(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    if fish.Move then step_attack_move(mgr, fish, now, pos, params, fish.Move); return end
    if FishBehaviorKit.try_start_jump(mgr, fish, now, pos, params) then return end
    local target, tp = FishBehaviorKit.choose_target_or_idle(mgr, fish, now, pos, params)
    if not target then return end
    if FishBehaviorKit.try_cooldown_move(mgr, fish, now, pos, target, tp,
            'RoarAt', math.huge, params.RoarSec, 'roar', params.RoarWindupSec, params.RoarRange, 'circle')
        or FishBehaviorKit.try_cooldown_move(mgr, fish, now, pos, target, tp,
            'TailAt', math.huge, params.TailSec, 'tail', params.TailWindupSec, params.TailRadius, 'circle')
        or (FishBehaviorKit.within_bite(pos, tp, params) and FishBehaviorKit.try_cooldown_move(
            mgr, fish, now, pos, target, tp, 'ClawAt', 0, params.ClawCooldownSec, 'claw', params.ClawWindupSec, params.BiteRange)) then
        return
    end
    if not FishBehaviorKit.within_bite(pos, tp, params) then
        FishBehaviorKit.chase_step(mgr, fish, pos, tp, dt, params, '虎鲸')
    end
end

OrcaBehaviors.orca = { init = init, step = step }

return OrcaBehaviors
