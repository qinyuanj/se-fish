local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

local WalrusBehaviors = {}

local function init(fish, now, params)
    fish.ChargeAt = now + params.ChargeSec
end

local function advance_charge(mgr, fish, now, pos, params, move)
    if now < move.windup_at - 1e-9 then
        if not mgr:is_target_valid(move.Target, pos, params) then mgr:end_move(fish, 'cancel') end
        return
    end
    local moved, reason = FishBehaviorKit.advance_dash_position(
        fish, pos, move, move.windup_at, now, params.ChargeDistance, params.ChargeSpeed, true)
    if not moved then
        print('[Fish] 海象突击位移失败', 'fish=' .. tostring(fish.Id), tostring(reason))
        mgr:end_move(fish, 'cancel')
        return
    end
    local actual = FishBehaviorKit.read_position(fish.carrier.body)
    if actual then
        local r2 = params.ChargeContactRange * params.ChargeContactRange
        for _, player in ipairs(mgr:players()) do
            if not move.hits[player] then
                local valid, cp = mgr:is_target_valid(player, actual, params)
                if valid and FishBehaviorKit.segment_distance_sq(
                        cp.x, cp.z, move.dash_from.x, move.dash_from.z, actual.x, actual.z) <= r2 then
                    move.hits[player] = true
                    mgr:hit(fish, player, params.ChargeDamage, 'charge')
                end
            end
        end
    end
    if now >= move.strike_at - 1e-9 then mgr:end_move(fish, 'charge-end') end
end

local function start_charge_if_due(mgr, fish, now, pos, params)
    if now < (fish.ChargeAt or math.huge) then return false end
    local target, tp = mgr:choose_target(fish, pos, params)
    if not target then
        if mgr.ai then mgr.ai:custom(fish) end
        return true
    end
    fish.ChargeAt = now + params.ChargeSec
    local started = mgr:start_move(fish, 'charge', pos, target, tp, now,
        params.ChargeWindupSec + params.ChargeDistance / params.ChargeSpeed, params.ChargeDistance)
    if started then
        fish.Move.windup_at, fish.Move.hits = now + params.ChargeWindupSec, {}
    end
    return true
end

local function step(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    local move = fish.Move
    if move then
        if move.Name == 'swing' then
            if FishBehaviorKit.advance_head_move(mgr, fish, move, now, pos, params, params.SwingDamage) then return end
        else
            if move.Name == 'charge' then advance_charge(mgr, fish, now, pos, params, move) end
            return
        end
    end
    if start_charge_if_due(mgr, fish, now, pos, params) then return end
    FishBehaviorKit.engage_or_chase(mgr, fish, now, pos, params, dt, 'swing', params.SwingCooldownSec, '海象')
end

WalrusBehaviors.walrus = { init = init, step = step }

return WalrusBehaviors
