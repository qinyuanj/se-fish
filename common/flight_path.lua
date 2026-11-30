local GameCfg = require('common.game_cfg')
local Number = require('common.number')

local M = {}

local function cfg()
    return GameCfg.Ability.Flight
end

local function isBadNumber(v)
    return not Number.is_finite_number(v)
end

local function isBadPoint(p)
    return type(p) ~= 'table' or isBadNumber(p.x) or isBadNumber(p.y) or isBadNumber(p.z)
end

local function vec3_of(p)
    return { x = p.x, y = p.y, z = p.z }
end

-- 坏数（NaN/±inf/非数）时用兜底值。
local function number_or(value, fallback)
    if isBadNumber(value) then return fallback end
    return value
end

-- 四至必须是有限数；缺任何一个就不给边界。
local function valid_boundary(b)
    if type(b) ~= 'table' then return false end
    for _, key in ipairs({ 'MinX', 'MaxX', 'MinZ', 'MaxZ' }) do
        if isBadNumber(b[key]) then return false end
    end
    return true
end

-- 地面高度取安全点 y，缺省 0。
local function ground_of(scene)
    local safe = scene.SafePoint
    if type(safe) ~= 'table' or isBadNumber(safe.y) then return 0 end
    return safe.y
end

-- 飞行高度上限：非法或非正时退回配置。
local function height_of(boundary, flightCfg)
    local height = boundary.max_flight_height
    if isBadNumber(height) or height <= 0 then return flightCfg.MaxHeight end
    return height
end

---@param scene? table GameCfg.Zones[i].Scene
---@param flightCfg? table GameCfg.Ability.Flight
---@return table? bounds { MinX, MaxX, MinZ, MaxZ, BottomY, TopY, GroundY, CeilingY, MaxHeight }
function M.bounds_of(scene, flightCfg)
    if type(scene) ~= 'table' or not valid_boundary(scene.Boundary) then return nil end
    flightCfg = flightCfg or cfg()
    local b = scene.Boundary
    local ground = ground_of(scene)
    local height = height_of(b, flightCfg)
    local top = number_or(b.top_y, ground + 60)
    return {
        MinX = b.MinX, MaxX = b.MaxX, MinZ = b.MinZ, MaxZ = b.MaxZ,
        bottom_y = number_or(b.bottom_y, ground - 30), top_y = top,
        ground_y = ground, ceiling_y = math.min(ground + height, top), MaxHeight = height,
    }
end

--- 巡航高度缺省先看鱼种档案，档案没写才退回共享配置。
---@param profile table 鱼种飞行档案
---@param flightCfg table GameCfg.Ability.Flight
---@return number
local function default_cruise_height(profile, flightCfg)
    return profile.CruiseHeight or flightCfg.CruiseHeight
end

---@param bounds table
---@param flightCfg? table
---@param profile? table 鱼种飞行档案 { CruiseHeight, DiveIntervalSec, Speed, Mode, Center, Radius, DiveDamage }
---@param start? table 起始位置
---@param now number 起始时刻（World:GetServerTime()）
function M.new(bounds, flightCfg, profile, start, now)
    flightCfg = flightCfg or cfg()
    profile = profile or {}
    start = start or { x = bounds.MinX, y = bounds.ground_y + default_cruise_height(profile, flightCfg), z = bounds.MinZ }
    now = isBadNumber(now) and 0 or now
    return {
        bounds = bounds, cfg = flightCfg, profile = profile,
        pos = vec3_of(start), last = vec3_of(start), vel = { x = 0, y = 0, z = 0 },
        Phase = 'cruise', Target = nil,
        Center = profile.Center or { x = (bounds.MinX + bounds.MaxX) / 2, z = (bounds.MinZ + bounds.MaxZ) / 2 },
        Radius = profile.Radius or 15,
        Angle = 0,
        next_dive_at = now + (profile.DiveIntervalSec or flightCfg.DiveIntervalSec),
        phase_ends_at = 0,
        stats = { frames = 0, clamps = 0, nan_recoveries = 0, drifts = 0, dives = 0, step_truncations = 0 },
        clamp_log = {},
    }
end

function M.set_target(state, target)
    state.Target = (type(target) == 'table' and not isBadPoint(target)) and vec3_of(target) or nil
end

function M.speed(state)
    return state.profile.Speed or state.cfg.Speed
end

function M.CruiseHeight(state)
    return state.profile.CruiseHeight or state.cfg.CruiseHeight
end

local function clampToBounds(state)
    local b, p = state.bounds, state.pos
    local clamped = 0
    local function clampAxis(axis, min, max)
        local v = p[axis]
        local out = v
        if v < min then out = min elseif v > max then out = max end
        if out ~= v then
            p[axis] = out
            clamped = clamped + 1
            if #state.clamp_log < 64 then
                state.clamp_log[#state.clamp_log + 1] = { axis = axis, from = v, to = out, phase = state.Phase }
            end
        end
    end
    clampAxis('x', b.MinX, b.MaxX)
    clampAxis('y', math.max(b.bottom_y, b.ground_y), math.min(b.ceiling_y, b.top_y))
    clampAxis('z', b.MinZ, b.MaxZ)
    state.stats.clamps = state.stats.clamps + clamped
    return clamped
end

local function driftLimit(state, _dt)
    return M.speed(state) * state.cfg.MaxStepSec * 2 + state.cfg.DriftTolerance
end

-- 巡航目标点偏移：有 Target 直奔，否则绕中心盘旋。
local function cruise_offset(state, dt)
    local target = state.Target
    if target then return target.x - state.pos.x, target.z - state.pos.z end
    state.Angle = state.Angle + (state.profile.TurnRate or 0.2) * dt
    local spot = { x = state.Center.x + math.cos(state.Angle) * state.Radius,
        z = state.Center.z + math.sin(state.Angle) * state.Radius }
    return spot.x - state.pos.x, spot.z - state.pos.z
end

-- 水平速度：朝目标点满速，重合则停。
local function steer_horizontal(state, dx, dz, speed)
    local length = math.sqrt(dx * dx + dz * dz)
    if length > 1e-6 then state.vel.x, state.vel.z = dx / length * speed, dz / length * speed return end
    state.vel.x, state.vel.z = 0, 0
end

-- 垂直速度：追巡航高度并夹在爬升速度内。
local function steer_vertical(state, cruiseY)
    local climb = state.cfg.ClimbSpeed
    local vy = (cruiseY - state.pos.y) * 2
    if vy > climb then vy = climb elseif vy < -climb then vy = -climb end
    state.vel.y = vy
end

-- 到点俯冲：进入 dive 并结算一次俯冲事件。
local function start_dive(state, now, events)
    local profile, c = state.profile, state.cfg
    state.Phase = 'dive'
    state.phase_ends_at = now + (profile.DiveSec or c.DiveSec)
    state.next_dive_at = now + (profile.DiveIntervalSec or c.DiveIntervalSec)
    events.dive = true
    events.diveDamage = profile.DiveDamage or c.DiveDamage
    state.stats.dives = state.stats.dives + 1
end

local function updateCruise(state, dt, now, events)
    local cruiseY = state.bounds.ground_y + M.CruiseHeight(state)
    local speed = M.speed(state)
    local dx, dz = cruise_offset(state, dt)
    steer_horizontal(state, dx, dz, speed)
    steer_vertical(state, cruiseY)
    if state.Target and now >= state.next_dive_at then start_dive(state, now, events) end
    return speed
end

local function updateDive(state, _dt, now, _events)
    local c = state.cfg
    local speed = state.profile.DiveSpeed or c.DiveSpeed
    local target = state.Target
    if target then
        local dx, dy, dz = target.x - state.pos.x, target.y - state.pos.y, target.z - state.pos.z
        local length = math.sqrt(dx * dx + dy * dy + dz * dz)
        if length > 1e-6 then
            state.vel.x, state.vel.y, state.vel.z = dx / length * speed, dy / length * speed, dz / length * speed
        end
    else
        state.vel.x, state.vel.z = 0, 0
        state.vel.y = -speed
    end
    local floor = state.bounds.ground_y
    if now >= state.phase_ends_at or state.pos.y <= floor + 0.01 then
        state.Phase = 'climb'
    end
    return speed
end

local function updateClimb(state, _dt, _now, _events)
    local speed = M.speed(state)
    local cruiseY = state.bounds.ground_y + M.CruiseHeight(state)
    state.vel.x, state.vel.z = 0, 0
    state.vel.y = state.profile.ClimbSpeed or state.cfg.ClimbSpeed
    if state.pos.y >= cruiseY - 0.01 then
        state.pos.y = cruiseY
        state.Phase = 'cruise'
    end
    return speed
end

local function updateLeap(state, _dt, now, _events)
    local c = state.cfg
    local apex = state.profile.LeapHeight or c.LeapHeight
    local progress = 0.0
    if state.phase_ends_at > state.phase_started_at then
        progress = (now - state.phase_started_at) / (state.phase_ends_at - state.phase_started_at)
    end
    if progress >= 1 then
        state.Phase = 'cruise'
        state.next_dive_at = now + (state.profile.DiveIntervalSec or c.DiveIntervalSec)
        return M.speed(state)
    end
    state.pos.y = state.bounds.ground_y + apex * math.sin(math.pi * progress)
    state.vel.y = 0
    return M.speed(state)
end

-- 帧间隔归一到 [0, MaxStepSec]，超限记一次截断。
local function sanitize_step(state, dt, events)
    if isBadNumber(dt) or dt < 0 then return 0 end
    if dt > state.cfg.MaxStepSec then
        state.stats.step_truncations = state.stats.step_truncations + 1
        events.truncated = true
        return state.cfg.MaxStepSec
    end
    return dt
end

-- 位置/速度出现非法数：退回上一帧并记一次自愈。
local function recover_nan(state, events)
    state.pos = vec3_of(state.last)
    state.vel = { x = 0, y = 0, z = 0 }
    state.stats.nan_recoveries = state.stats.nan_recoveries + 1
    events.nan = true
end

-- 单帧位移超过漂移上限：视为被外力顶飞。
local function drifted(state, dt)
    local dx, dy, dz = state.pos.x - state.last.x, state.pos.y - state.last.y, state.pos.z - state.last.z
    return math.sqrt(dx * dx + dy * dy + dz * dz) > driftLimit(state, dt)
end

-- 漂移恢复：退回上一帧并记一次漂移。
local function recover_drift(state, events)
    state.pos = vec3_of(state.last)
    state.vel = { x = 0, y = 0, z = 0 }
    state.stats.drifts = state.stats.drifts + 1
    events.drift = true
end

-- 起跳：进入 leap 相位并排好落地与下次起跳时刻。
local function start_leap(state, now, events)
    local profile, c = state.profile, state.cfg
    state.Phase = 'leap'
    state.phase_started_at = now
    state.phase_ends_at = now + (profile.LeapSec or c.LeapSec)
    state.next_dive_at = now + (profile.DiveIntervalSec or c.DiveIntervalSec)
    events.dive = true
    events.diveDamage = profile.DiveDamage or c.DiveDamage
    state.stats.dives = state.stats.dives + 1
end

-- 飞跃模式：到点起跳、跳中按曲线推进（跳中本帧不再位移）。
local function leap_step(state, dt, now, events)
    if state.Phase == 'cruise' and now >= state.next_dive_at then start_leap(state, now, events) return M.speed(state), dt end
    if state.Phase == 'leap' then return updateLeap(state, dt, now, events), 0 end
    return M.speed(state), dt
end

-- 按模式与相位推进一步，返回速度与本帧实际使用的 dt。
local function phase_step(state, dt, now, events)
    if (state.profile.Mode or 'fly') == 'leap' then return leap_step(state, dt, now, events) end
    if state.Phase == 'dive' then return updateDive(state, dt, now, events), dt end
    if state.Phase == 'climb' then return updateClimb(state, dt, now, events), dt end
    return updateCruise(state, dt, now, events), dt
end

---@param state table
---@param now number World:GetServerTime()
---@param dt number 帧间隔
---@return table events { nan?, drift?, clamped?, dive?, position, phase }
function M.step(state, now, dt)
    local events = { nan = false, drift = false, clamped = 0, dive = false }
    if isBadNumber(now) then now = state.last_at or 0 end
    state.last_at = now
    dt = sanitize_step(state, dt, events)
    if isBadPoint(state.pos) or isBadPoint(state.vel) then
        recover_nan(state, events)
        events.position, events.phase = vec3_of(state.pos), state.Phase
        return events
    end
    if drifted(state, dt) then
        recover_drift(state, events)
        events.position, events.phase = vec3_of(state.pos), state.Phase
        return events
    end
    state.stats.frames = state.stats.frames + 1
    local speed, step_dt = phase_step(state, dt, now, events)
    if speed then
        state.pos.x = state.pos.x + state.vel.x * step_dt
        state.pos.y = state.pos.y + state.vel.y * step_dt
        state.pos.z = state.pos.z + state.vel.z * step_dt
    end

    events.clamped = clampToBounds(state)
    state.last = vec3_of(state.pos)
    events.position = vec3_of(state.pos)
    events.phase = state.Phase
    return events
end

return M
