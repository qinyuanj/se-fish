local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')
local WorldQuery = require('server.host.world_query')

local ShrimpBehaviors = {}

local function variant_init(fish, now, params)
    fish.ActiveUntil = now + (params.ActiveSec or params.SpecialSec)
    fish.SpecialAt = now + (params.SpecialSec or 0)
    fish.combo = 0
end

local function refresh_special_move(combat, mgr, fish, now, pos, params)
    local move = fish.Move
    if combat ~= 'dragon' or now < fish.SpecialAt or (move and move.Name ~= 'peck') then return move, false end
    fish.SpecialAt = now + params.SpecialSec
    if not mgr:start_move(fish, 'rain', pos, nil, nil, now, params.RainSec, params.RainRadius) then
        return nil, true
    end
    fish.Move.last_tick = 0
    return fish.Move, false
end

local function run_rain(mgr, fish, now, pos, params, move)
    local tick = math.min(params.RainSec, math.floor(now - move.at))
    if tick > move.last_tick then
        move.last_tick = tick
        FishBehaviorKit.hit_players_in_radius(mgr, fish, move.Center, move.Center, nil, params.RainRadius, params.RainDamage, 'rain')
    end
    if now < move.strike_at then return end
    mgr:end_move(fish, 'rain-end')
    local target, tp = mgr:choose_target(fish, pos, params)
    mgr:start_move(fish, 'dive', pos, target, tp, now, params.DiveSec, params.DiveRadius)
end

local function run_dive(mgr, fish, now, params, move)
    local progress = math.min(1, math.max(0, (now - move.at) / params.DiveSec))
    local dest = move.destination or move.Center
    WorldQuery.set_position(fish.carrier.body, Vector3.New(
        move.Center.x + (dest.x - move.Center.x) * progress,
        move.Center.y + math.sin(progress * math.pi) * params.DiveHeight,
        move.Center.z + (dest.z - move.Center.z) * progress))
    if now < move.strike_at then return end
    mgr:end_move(fish, 'dive-end')
    FishBehaviorKit.hit_players_in_radius(mgr, fish, dest, dest, nil, params.DiveRadius, params.DiveDamage, 'dive')
    mgr:stun_fish(fish, now, params)
end

local function run_melee(mgr, fish, now, pos, params, move)
    local valid, cp = mgr:is_target_valid(move.Target, pos, params)
    if not valid or not FishBehaviorKit.within_bite(pos, cp, params) then
        mgr:end_move(fish, 'cancel')
        return false
    end
    if now < move.strike_at then return true end
    mgr:end_move(fish, 'strike')
    if FishBehaviorKit.in_head_zone(pos, fish.facing, cp, params) then
        local damage = move.Name == 'tail' and params.TailDamage
            or (move.Name == 'peck' and params.PeckDamage or params.ClawDamage)
        local applied = mgr:hit(fish, move.Target, damage, move.Name)
        if applied and move.Name == 'tail' then
            local f = fish.facing or { x = 0, z = 1 }
            local ok, reason = WorldQuery.set_position(move.Target.Character, Vector3.New(
                cp.x + f.x * params.KnockHorizontal, cp.y + params.KnockUp, cp.z + f.z * params.KnockHorizontal))
            if not ok then print('[Fish] 尾刺击飞失败', fish.Id, tostring(reason)) end
        end
    end
    fish.combo = ((fish.combo or 0) + 1) % 3
    return false
end

local function variant_step(combat, mgr, fish, now, pos, params)
    ---@type number
    local dt = math.max(0, now - (fish.combat_step_at or now))
    fish.combat_step_at = now
    local wake = FishBehaviorKit.wake_if_stunned(mgr, fish, now, true, function()
        fish.ActiveUntil, fish.combo = now + (params.ActiveSec or params.SpecialSec), 0
    end)
    if wake == 'waiting' then return end
    if wake == 'woke' then dt = 0 end
    if combat == 'shrimp' and now >= fish.ActiveUntil then mgr:stun_fish(fish, now, params); return end

    local move, ended = refresh_special_move(combat, mgr, fish, now, pos, params)
    if ended then return end
    if move then
        WorldQuery.set_velocity(fish.carrier.body, Vector3.New(0, 0, 0))
        if move.Name == 'rain' then run_rain(mgr, fish, now, pos, params, move); return end
        if move.Name == 'dive' then run_dive(mgr, fish, now, params, move); return end
        if run_melee(mgr, fish, now, pos, params, move) then return end
        dt = 0
    end
    local target, tp = FishBehaviorKit.choose_target_or_idle(mgr, fish, now, pos, params, true)
    if not target then return end
    if FishBehaviorKit.within_bite(pos, tp, params) then
        WorldQuery.set_velocity(fish.carrier.body, Vector3.New(0, 0, 0))
        local name = combat == 'dragon' and 'peck' or ((fish.combo or 0) == 2 and 'tail' or 'claw')
        mgr:start_move(fish, name, pos, target, tp, now, params.BiteCooldownSec, params.BiteRange)
        return
    end
    FishBehaviorKit.chase_direct(mgr, fish, pos, target, tp, dt, params, '虾池')
end

local function make_variant(combat)
    return {
        init = variant_init,
        step = function(mgr, fish, now, pos, params) return variant_step(combat, mgr, fish, now, pos, params) end,
    }
end

ShrimpBehaviors.shrimp = make_variant('shrimp')
ShrimpBehaviors.dragon = make_variant('dragon')

return ShrimpBehaviors
