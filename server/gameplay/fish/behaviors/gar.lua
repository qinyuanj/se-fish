local GameCfg = require('common.rules.game_cfg')
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')
local WorldQuery = require('server.host.world_query')

local GarBehaviors = {}

local function init(fish)
    fish.bite_aim = nil
end

local function write_linear_velocity(fish, body, operation, x, y, z)
    local ok, reason = WorldQuery.set_velocity(body, Vector3.New(x, y, z))
    if not ok then
        print('[Fish] 鳄雀鳝' .. operation .. ' LinearVelocity 失败',
            'fish=' .. tostring(fish.Id), tostring(reason))
    end
    return ok
end

local function stop_movement(mgr, fish, body, operation)
    if mgr.ai then
        mgr.ai:custom(fish)
        WorldQuery.set_velocity(body, Vector3.New(0, 0, 0))
        return true
    end
    return write_linear_velocity(fish, body, operation, 0, 0, 0)
end

-- 停速写入成功返回 false；写失败则收咬取消，并告诉调用方本帧到此为止（返回 true）。
local function stop_or_cancel_bite(mgr, fish, body, operation)
    if stop_movement(mgr, fish, body, operation) then
        return false
    end
    mgr:end_bite(fish, 'cancel')
    return true
end

-- 追咬目标复核：目标失效或脱出咬距即取消追咬；有效时返回目标当前位置。
local function check_bite_target(mgr, fish, pos, params, aim)
    local valid, apos = mgr:is_target_valid(aim.Target, pos, params)
    if valid and FishBehaviorKit.within_bite(pos, apos, params) then
        return apos
    end
    mgr:end_bite(fish, 'cancel')
    return nil
end

-- 结算追咬：头区命中算咬中，绕后算空咬（只打日志，不改状态）。
local function strike(mgr, fish, pos, params, species, aim, apos)
    if FishBehaviorKit.in_head_zone(pos, fish.facing, apos, params) then
        mgr:end_bite(fish, 'bite')
        mgr:hit(fish, aim.Target, species.Attack, 'bite', '首领追咬')
        return
    end
    mgr:end_bite(fish, 'miss')
    print('[Fish] 首领咬空（绕后）', fish.fish_id, 'target=' .. tostring(aim.Target.UserId),
        'fish=' .. tostring(fish.Id))
end

-- 追咬前置：起咬取消 / 停速等待 / 结算。返回 true 表示本帧 step 到此结束。
local function advance_bite(mgr, fish, now, pos, params, species, body)
    local aim = fish.bite_aim
    if not aim then
        return false
    end
    local apos = check_bite_target(mgr, fish, pos, params, aim)
    if not apos then
        return false
    end
    if stop_or_cancel_bite(mgr, fish, body, '追咬停速') then
        return true
    end
    if now < aim.strike_at then
        return true
    end
    strike(mgr, fish, pos, params, species, aim, apos)
    return false
end

-- 无目标：交回宿主 AI 决策，并原地停速。
local function idle(mgr, fish, body)
    stop_movement(mgr, fish, body, '无目标停速')
    if mgr.set_anim_state then mgr:set_anim_state(fish, 'idle') end
end

-- 脱距：有宿主 AI 就交给 AI 追向目标，否则按朝向自写速度直线追击。
local function run_toward(mgr, fish, target, pos, tpos, params, body)
    local ux, uz = FishBehaviorKit.flat_direction(tpos.x - pos.x, tpos.z - pos.z)
    local speed = mgr:speed(fish)
    mgr:face(fish, ux, uz, params)
    if mgr.set_anim_state then mgr:set_anim_state(fish, 'move') end
    if mgr.ai then
        mgr.ai:chase(fish, target.Character, speed, params.BiteRange, params.AggroRange)
        return
    end
    write_linear_velocity(fish, body, '追击', (ux or 0) * speed, 0, (uz or 0) * speed)
end

-- 常规寻敌：无目标停速、脱距追击、进入咬距则下锁。
local function chase(mgr, fish, now, pos, params, body)
    local target, tpos = mgr:choose_target(fish, pos, params)
    if not target then
        idle(mgr, fish, body)
        return
    end
    if not FishBehaviorKit.within_bite(pos, tpos, params) then
        run_toward(mgr, fish, target, pos, tpos, params, body)
        return
    end
    if not stop_movement(mgr, fish, body, '锁定前停速') then
        return
    end
    mgr:lock_bite(fish, target, pos, tpos, now, params)
end

local function step(mgr, fish, now, pos, params)
    local species = GameCfg.Fish[fish.fish_id]
    local body = fish.carrier.body
    if advance_bite(mgr, fish, now, pos, params, species, body) then
        return
    end
    chase(mgr, fish, now, pos, params, body)
end

GarBehaviors.gar = { init = init, step = step }

return GarBehaviors
