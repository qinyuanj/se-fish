local BossMoves = require('common.cfg.boss_moves')
local GarBiteNotice = require('common.gar_bite_notice')
local FishBehaviorKit = require('server.fish_behaviors.kit')

---@class EelWarning
---@field Range number
---@field WindupSec number
---@field Shape string
---@field Notice string

local EelBehaviors = {}

local boss_windup = FishBehaviorKit.boss_windup

local function publish_bite(mgr, payload)
    local env = mgr.combat_env
    if env and env.publishBite then
        env.publishBite(mgr, payload)
    else
        mgr:publish_bite(payload)
    end
end

local function flail(fish, now, params)
    local combat_rotation = fish.combat_rotation
    ---@cast combat_rotation table?
    if combat_rotation and Quaternion then
        fish.carrier.body.Rotation = combat_rotation * Quaternion.FromEulerAngles(0,
            math.sin((now - fish.attack_at) * math.pi * 2 * params.FlailHz) * params.FlailRadians, 0)
    end
end

local function init(fish)
    fish.discharges = 0
    fish.warn_at = nil
    fish.discharge_at = nil
    fish.wake_at = nil
    fish.cast_rejected = nil
end

local function step(mgr, fish, now, _pos, params)
    local body = fish.carrier.body
    body.Position = fish.combat_position
    body.LinearVelocity = Vector3.New(0, 0, 0)
    if fish.State == mgr.State.sleeping then
        if now < fish.wake_at then return end
        if fish.combat_rotation then body.Rotation = fish.combat_rotation end
        mgr:set_state(fish, mgr.State.Combat)
        fish.wake_at = nil
        fish.discharges = 0
        fish.warn_at, fish.discharge_at = nil, nil
        print('[FishTree] 电鳗醒来', 'fish=' .. tostring(fish.Id))
        mgr:publish_combat(fish)
    end
    local attacking = fish.State == mgr.State.attacking
    local done = fish.discharges or 0
    local windup = boss_windup(fish, 'discharge')
    local interval = params.DischargeIntervalSec
    if attacking then flail(fish, now, params) end
    if attacking and done >= params.DischargeCount and not fish.discharge_at then
        if now < (fish.warn_at or math.huge) then return end
        local combat_rotation = fish.combat_rotation
        ---@cast combat_rotation table?
        if combat_rotation and Quaternion then
            body.Rotation = combat_rotation * Quaternion.FromEulerAngles(0, 0, params.SleepRollRadians)
        end
        mgr:set_state(fish, mgr.State.sleeping)
        fish.wake_at = now + params.SleepSec
        fish.warn_at = nil
        publish_bite(mgr, GarBiteNotice.clear(fish.Id, 'sleep'))
        print('[FishTree] 电鳗睡眠', 'fish=' .. tostring(fish.Id), 'wakeAt=' .. tostring(fish.wake_at))
        mgr:publish_combat(fish)
        return
    end
    if fish.discharge_at then
        if now < fish.discharge_at then return end
    elseif not attacking then
        fish.State, fish.attack_at = mgr.State.attacking, now
        done, fish.discharges = 0, 0
        fish.warn_at = now
    elseif now < fish.warn_at then
        return
    end
    if not fish.discharge_at then
        local warning = BossMoves.warning_of('eel', 'discharge')
        ---@cast warning EelWarning
        local notice = GarBiteNotice.lock(fish.Id, fish.combat_position or body.Position, 0, 1,
            warning.Range, 180, warning.WindupSec)
        notice.move, notice.shape, notice.notice = 'discharge', warning.Shape, warning.Notice
        publish_bite(mgr, notice)
        fish.discharge_at, fish.warn_at = now + windup, now + interval
        mgr:publish_combat(fish)
        return
    end
    local cast_ok, casted = true, false
    if mgr.Ability then cast_ok, casted = pcall(mgr.Ability.cast_fish, mgr.Ability, fish) end
    if not cast_ok then
        print('[FishTree] 电鳗施法异常', 'fish=' .. tostring(fish.Id), tostring(casted))
    end
    if not cast_ok or not casted then
        fish.discharge_at = now
        if not fish.cast_rejected then
            fish.cast_rejected = true
            print('[FishTree] 电鳗施法未成功，下帧重试', 'fish=' .. tostring(fish.Id), 'done=' .. tostring(done))
        end
        return
    end
    fish.cast_rejected, fish.discharge_at = nil, nil
    fish.discharges = done + 1
    print('[FishTree] 电鳗放电', 'fish=' .. tostring(fish.Id), fish.discharges .. '/' .. params.DischargeCount)
    mgr:publish_combat(fish)
end

EelBehaviors.eel = { init = init, step = step }

return EelBehaviors
