local GameCfg = require('common.rules.game_cfg')
local Number = require('common.rules.number')
local BossMoves = require('common.cfg.boss_moves')
local WorldQuery = require('server.host.world_query')

local FishBehaviorKit = {}

-- 跳跃型鱼（三头鲨、剑鱼）共用的起手：登记首次跳跃时刻，并复位翻滚命中缓存位。
function FishBehaviorKit.init_jump_cycle(fish, now, combat)
    fish.JumpAt = now + combat.JumpIntervalSec
    fish.roll_slot = -1
end

function FishBehaviorKit.distance_sq(pos, cp)
    if not pos or not cp then return math.huge end
    return (cp.x - pos.x) * (cp.x - pos.x) + (cp.z - pos.z) * (cp.z - pos.z)
end

function FishBehaviorKit.read_position(unit)
    local ok, pos = pcall(function() return unit.Position end) -- 引擎单位已销毁或无 Position 时返回 nil
    if ok and pos and Number.is_finite_number(pos.x) and Number.is_finite_number(pos.y)
        and Number.is_finite_number(pos.z) then
        return { x = pos.x, y = pos.y, z = pos.z }
    end
end

function FishBehaviorKit.flat_direction(x, z)
    local length = math.sqrt(x * x + z * z)
    if length < 0.01 then return nil end
    return x / length, z / length
end

function FishBehaviorKit.within_bite(pos, tpos, params)
    local dx, dz = tpos.x - pos.x, tpos.z - pos.z
    return dx * dx + dz * dz <= params.BiteRange * params.BiteRange
end

function FishBehaviorKit.in_head_zone(pos, facing, tpos, params)
    local dx, dz = tpos.x - pos.x, tpos.z - pos.z
    local d2 = dx * dx + dz * dz
    if d2 > params.BiteRange * params.BiteRange then return false end
    if d2 < 1e-4 or not facing then return true end
    local limit = math.cos(math.rad(params.HeadHalfAngleDeg or 180))
    return (dx * facing.x + dz * facing.z) / math.sqrt(d2) > limit + 1e-9
end

function FishBehaviorKit.segment_distance_sq(px, pz, ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    local len_sq = dx * dx + dz * dz
    if len_sq <= 1e-12 then
        local ex, ez = px - ax, pz - az
        return ex * ex + ez * ez
    end
    ---@type number
    local t = ((px - ax) * dx + (pz - az) * dz) / len_sq
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    local ex, ez = px - (ax + t * dx), pz - (az + t * dz)
    return ex * ex + ez * ez
end

function FishBehaviorKit.begin_combat_frame(fish, now)
    WorldQuery.set_velocity(fish.carrier.body, Vector3.New(0, 0, 0))
    ---@type number
    local dt = math.max(0, now - (fish.combat_step_at or now))
    fish.combat_step_at = now
    return dt
end

local function apply_body_step(body, fish, pos, fx, fz, step, label, plain_id)
    local moved, reason = WorldQuery.set_position(body, Vector3.New(
        pos.x + (fx or 0) * step, pos.y, pos.z + (fz or 0) * step))
    if not moved then
        print('[Fish] ' .. label .. '追击位移失败',
            plain_id and fish.Id or ('fish=' .. tostring(fish.Id)), tostring(reason))
    end
    return moved
end

local function chase_via_body(mgr, fish, pos, tpos, dt, params, label, skip_idle, plain_id, zero_vel)
    local body = fish.carrier.body
    local fx, fz = FishBehaviorKit.flat_direction(tpos.x - pos.x, tpos.z - pos.z)
    mgr:face(fish, fx, fz, params)
    local distance = math.sqrt((tpos.x - pos.x)^2 + (tpos.z - pos.z)^2)
    local step = math.min(mgr:speed(fish) * dt, math.max(0, distance - params.BiteRange))
    if skip_idle and step <= 0 then return false end
    if zero_vel then WorldQuery.set_velocity(body, Vector3.New(0, 0, 0)) end
    return apply_body_step(body, fish, pos, fx, fz, step, label, plain_id)
end

function FishBehaviorKit.chase_step(mgr, fish, pos, tpos, dt, params, label, skip_idle, plain_id)
    if mgr.set_anim_state then mgr:set_anim_state(fish, 'move') end
    if mgr.ai then
        local target = mgr:choose_target(fish, pos, params)
        if not target then mgr.ai:custom(fish); return false end
        mgr:face(fish, FishBehaviorKit.flat_direction(tpos.x - pos.x, tpos.z - pos.z))
        local previous = fish.official_roll_from
        fish.official_roll_from = { x = pos.x, y = pos.y, z = pos.z }
        fish.roll_from = previous
        mgr.ai:chase(fish, target.Character, mgr:speed(fish), params.BiteRange, params.AggroRange)
        return previous ~= nil and (previous.x ~= pos.x or previous.z ~= pos.z)
    end
    return chase_via_body(mgr, fish, pos, tpos, dt, params, label, skip_idle, plain_id, false)
end

function FishBehaviorKit.chase_direct(mgr, fish, pos, target, tpos, dt, params, label)
    local fx, fz = FishBehaviorKit.flat_direction(tpos.x - pos.x, tpos.z - pos.z)
    mgr:face(fish, fx, fz, params)
    if mgr.set_anim_state then mgr:set_anim_state(fish, 'move') end
    if mgr.ai then
        mgr.ai:chase(fish, target.Character, mgr:speed(fish), params.BiteRange, params.AggroRange)
        return
    end
    chase_via_body(mgr, fish, pos, tpos, dt, params, label, false, true, true)
end

function FishBehaviorKit.choose_target_or_idle(mgr, fish, now, pos, params, zero_vel)
    local target, tpos = mgr:choose_target(fish, pos, params)
    if target then return target, tpos end
    if mgr.ai then mgr.ai:custom(fish) end
    if zero_vel then WorldQuery.set_velocity(fish.carrier.body, Vector3.New(0, 0, 0)) end
    if mgr.set_anim_state then mgr:set_anim_state(fish, 'idle', now) end
    return nil
end

function FishBehaviorKit.wake_if_stunned(mgr, fish, now, check_sleeping, on_wake)
    if fish.State ~= 'stunned' and not (check_sleeping and fish.State == mgr.State.sleeping) then
        return 'active'
    end
    WorldQuery.set_velocity(fish.carrier.body, Vector3.New(0, 0, 0))
    if now < (fish.wake_at or math.huge) then return 'waiting' end
    fish.State, fish.wake_at = mgr.State.Combat, nil
    if on_wake then on_wake() end
    if mgr.set_anim_state then mgr:set_anim_state(fish, 'move', now) end
    mgr:publish_combat(fish)
    return 'woke'
end

function FishBehaviorKit.hit_head_target(mgr, fish, target, pos, params, damage, move_name)
    local valid, tp = mgr:is_target_valid(target, pos, params)
    if valid and FishBehaviorKit.within_bite(pos, tp, params)
        and FishBehaviorKit.in_head_zone(pos, fish.facing, tp, params) then
        mgr:hit(fish, target, damage, move_name)
        return true
    end
    return false
end

function FishBehaviorKit.hit_players_in_radius(mgr, fish, center, validate_pos, validate_params, radius, damage, move_name, filter)
    local r2 = radius * radius
    for _, player in ipairs(mgr:players()) do
        local valid, cp = mgr:is_target_valid(player, validate_pos, validate_params)
        if valid and (cp.x - center.x) ^ 2 + (cp.z - center.z) ^ 2 <= r2 and (not filter or filter(cp)) then
            mgr:hit(fish, player, damage, move_name)
        end
    end
end

function FishBehaviorKit.advance_dash_position(fish, pos, move, start_at, now, max_dist, speed, always_write)
    if not move.dash_from then move.dash_from = { x = pos.x, y = pos.y, z = pos.z } end
    local facing = fish.facing or { x = 0, z = 1 }
    local progress = math.min(max_dist, math.max(0, (now - start_at) * speed))
    if progress <= 0 and not always_write then return true, nil end
    return WorldQuery.set_position(fish.carrier.body, Vector3.New(
        move.dash_from.x + facing.x * progress, pos.y,
        move.dash_from.z + facing.z * progress))
end

function FishBehaviorKit.try_start_jump(mgr, fish, now, pos, params)
    if now < (fish.JumpAt or math.huge) then return false end
    mgr:start_jump(fish, now, pos, params)
    return true
end

function FishBehaviorKit.try_cooldown_move(mgr, fish, now, pos, target, tp, field, default_at, cd, name, windup, range, shape)
    if now < (fish[field] or default_at) then return false end
    fish[field] = now + cd
    mgr:start_move(fish, name, pos, target, tp, now, windup, range, shape)
    return true
end

function FishBehaviorKit.advance_head_move(mgr, fish, move, now, pos, params, damage)
    local valid, tp = mgr:is_target_valid(move.Target, pos, params)
    if not valid or not FishBehaviorKit.within_bite(pos, tp, params) then
        mgr:end_move(fish, 'cancel')
        return false
    end
    if now < move.strike_at - 1e-9 then return true end
    mgr:end_move(fish, move.Name)
    if FishBehaviorKit.in_head_zone(pos, fish.facing, tp, params) then
        mgr:hit(fish, move.Target, damage, move.Name)
    end
    return true
end

function FishBehaviorKit.advance_jump_or_head_move(mgr, fish, now, pos, params, damage)
    local move = fish.Move
    if not move then return false end
    if move.Name == 'jump' then
        mgr:advance_jump(fish, now, pos, params)
        return true
    end
    return FishBehaviorKit.advance_head_move(mgr, fish, move, now, pos, params, damage)
end

function FishBehaviorKit.engage_or_chase(mgr, fish, now, pos, params, dt, name, windup, label, skip_idle)
    local target, tpos = FishBehaviorKit.choose_target_or_idle(mgr, fish, now, pos, params)
    if not target then return false end
    if FishBehaviorKit.within_bite(pos, tpos, params) then
        mgr:start_move(fish, name, pos, target, tpos, now, windup, params.BiteRange)
        return false
    end
    return FishBehaviorKit.chase_step(mgr, fish, pos, tpos, dt, params, label, skip_idle)
end

function FishBehaviorKit.boss_windup(fish, move)
    local row = BossMoves.get(BossMoves.key_of(GameCfg.Fish[fish.fish_id], fish.fish_id), move) or {}
    local warning = row.Warning
    local windup = type(warning) == 'table' and warning.WindupSec or nil
    return type(windup) == 'number' and windup or 0
end

function FishBehaviorKit.install_behavior(behavior, required, env_field, tag)
    return function(Mgr, context)
        for _, key in ipairs(required) do
            assert(type(context[key]) == 'function', tag .. ': context.' .. key .. ' 必须是函数')
        end
        Mgr[env_field] = context
        for name, method in pairs(behavior) do
            Mgr[name] = method
        end
    end
end

return FishBehaviorKit
