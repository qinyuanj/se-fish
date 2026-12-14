local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

local SharkBehaviors = {}

local function settle_roll(mgr, fish, now, pos, params)
    local actual = FishBehaviorKit.read_position(fish.carrier.body)
    local origin = (mgr.ai and fish.roll_from) or pos
    if not actual or not origin or (actual.x == origin.x and actual.z == origin.z) then return end
    local slot = math.floor(now)
    if fish.roll_slot ~= slot then fish.roll_slot, fish.roll_hits = slot, {} end
    local r2 = params.BiteRange ^ 2
    for _, player in ipairs(mgr:players()) do
        if not fish.roll_hits[player] then
            local valid, cp = mgr:is_target_valid(player, actual, params)
            if valid and FishBehaviorKit.segment_distance_sq(cp.x, cp.z, origin.x, origin.z, actual.x, actual.z) <= r2 then
                fish.roll_hits[player] = true
                mgr:hit(fish, player, params.RollDamage, 'roll')
            end
        end
    end
end

local function step(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    if FishBehaviorKit.advance_jump_or_head_move(mgr, fish, now, pos, params, params.SweepDamage) then return end
    if FishBehaviorKit.try_start_jump(mgr, fish, now, pos, params) then return end
    if FishBehaviorKit.engage_or_chase(mgr, fish, now, pos, params, dt, 'sweep', params.SweepCooldownSec, '三头鲨', true) then
        settle_roll(mgr, fish, now, pos, params)
    end
end

SharkBehaviors.shark = { init = FishBehaviorKit.init_jump_cycle, step = step }

return SharkBehaviors
