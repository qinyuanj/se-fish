local BossMoves = require('common.cfg.boss_moves')
local GarBiteNotice = require('common.rules.gar_bite_notice')
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')
local WorldQuery = require('server.host.world_query')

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
        WorldQuery.set_rotation(fish.carrier.body, combat_rotation * Quaternion.FromEulerAngles(0,
            math.sin((now - fish.attack_at) * math.pi * 2 * params.FlailHz) * params.FlailRadians, 0))
    end
end

local function init(fish)
    fish.discharges = 0
    fish.warn_at = nil
    fish.discharge_at = nil
    fish.wake_at = nil
    fish.cast_rejected = nil
end

-- 唤醒：睡眠未到期则本帧到此为止；到期切回战斗并清空放电节奏。
local function wake_up(mgr, fish, body, now)
    if fish.State ~= mgr.State.sleeping then return false end
    if now < fish.wake_at then return true end
    if fish.combat_rotation then WorldQuery.set_rotation(body, fish.combat_rotation) end
    mgr:set_state(fish, mgr.State.Combat)
    fish.wake_at = nil
    fish.discharges = 0
    fish.warn_at, fish.discharge_at = nil, nil
    print('[Fish] 电鳗醒来', 'fish=' .. tostring(fish.Id))
    mgr:publish_combat(fish)
    return false
end

-- 放电打满后入睡；返回 true 表示本帧到此为止（预警未到期或已入睡）。
local function try_sleep(mgr, fish, body, now, params, attacking, done)
    if not attacking or done < params.DischargeCount or fish.discharge_at then return false end
    if now < (fish.warn_at or math.huge) then return true end
    local combat_rotation = fish.combat_rotation
    ---@cast combat_rotation table?
    if combat_rotation and Quaternion then
        WorldQuery.set_rotation(body, combat_rotation * Quaternion.FromEulerAngles(0, 0, params.SleepRollRadians))
    end
    mgr:set_state(fish, mgr.State.sleeping)
    fish.wake_at = now + params.SleepSec
    fish.warn_at = nil
    publish_bite(mgr, GarBiteNotice.clear(fish.Id, 'sleep'))
    print('[Fish] 电鳗睡眠', 'fish=' .. tostring(fish.Id), 'wakeAt=' .. tostring(fish.wake_at))
    mgr:publish_combat(fish)
    return true
end

-- 放电节拍：未起手则进入攻击态，已起手则等冷却与预警各到期。
-- 返回（本帧是否结束, 本帧的有效放电次数）。
local function advance_discharge(mgr, fish, now, attacking, done)
    if fish.discharge_at then
        return now < fish.discharge_at, done
    end
    if not attacking then
        fish.State, fish.attack_at = mgr.State.attacking, now
        fish.discharges = 0
        fish.warn_at = now
        return false, 0
    end
    return now < fish.warn_at, done
end

-- 预警：锁定咬击提示并排定放电时刻。
local function begin_discharge(mgr, fish, body, now, params)
    local windup = boss_windup(fish, 'discharge')
    local warning = BossMoves.warning_of('eel', 'discharge')
    ---@cast warning EelWarning
    local notice = GarBiteNotice.lock(fish.Id, fish.combat_position or body.Position, 0, 1,
        warning.Range, 180, warning.WindupSec)
    notice.move, notice.shape, notice.notice = 'discharge', warning.Shape, warning.Notice
    publish_bite(mgr, notice)
    fish.discharge_at, fish.warn_at = now + windup, now + params.DischargeIntervalSec
    if mgr.trigger_attack_anim then mgr:trigger_attack_anim(fish, now) end
    mgr:publish_combat(fish)
end

-- 施法：成功则计数并回推；被拒只把时刻挪到本帧重试，不计数、不入睡。
local function cast_discharge(mgr, fish, now, params, done)
    local cast_ok, casted = true, false
    if mgr.Ability then cast_ok, casted = pcall(mgr.Ability.cast_fish, mgr.Ability, fish) end
    if not cast_ok then
        print('[Fish] 电鳗施法异常', 'fish=' .. tostring(fish.Id), tostring(casted))
    end
    if not cast_ok or not casted then
        fish.discharge_at = now
        if not fish.cast_rejected then
            fish.cast_rejected = true
            print('[Fish] 电鳗施法未成功，下帧重试', 'fish=' .. tostring(fish.Id), 'done=' .. tostring(done))
        end
        return
    end
    fish.cast_rejected, fish.discharge_at = nil, nil
    fish.discharges = done + 1
    print('[Fish] 电鳗放电', 'fish=' .. tostring(fish.Id), fish.discharges .. '/' .. params.DischargeCount)
    mgr:publish_combat(fish)
end

local function step(mgr, fish, now, _pos, params)
    local body = fish.carrier.body
    if not fish.drop_fall then
        WorldQuery.set_position(body, fish.combat_position)
    end
    WorldQuery.set_velocity(body, Vector3.New(0, 0, 0))
    if wake_up(mgr, fish, body, now) then return end
    local attacking = fish.State == mgr.State.attacking
    local done = fish.discharges or 0
    if attacking then flail(fish, now, params) end
    if try_sleep(mgr, fish, body, now, params, attacking, done) then return end
    local stop
    stop, done = advance_discharge(mgr, fish, now, attacking, done)
    if stop then return end
    if not fish.discharge_at then
        begin_discharge(mgr, fish, body, now, params)
        return
    end
    cast_discharge(mgr, fish, now, params, done)
end

EelBehaviors.eel = { init = init, step = step }

return EelBehaviors
