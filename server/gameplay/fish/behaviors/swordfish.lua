local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

local SwordfishBehaviors = {}

local function step(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    if FishBehaviorKit.advance_jump_or_head_move(mgr, fish, now, pos, params, params.SwingDamage) then return end
    if FishBehaviorKit.try_start_jump(mgr, fish, now, pos, params) then return end
    FishBehaviorKit.engage_or_chase(mgr, fish, now, pos, params, dt, 'swing', params.SwingCooldownSec, '剑鱼')
end

SwordfishBehaviors.swordfish = { init = FishBehaviorKit.init_jump_cycle, step = step }

return SwordfishBehaviors
