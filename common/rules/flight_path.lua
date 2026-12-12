local GameCfg = require('common.rules.game_cfg')
local Number = require('common.rules.number')

local M = {}

local function isBadNumber(v)
    return not Number.is_finite_number(v)
end

local function isBadPoint(p)
    local t = type(p)
    if t ~= 'table' and t ~= 'userdata' and t ~= 'FVector3' then return true end
    return isBadNumber(p.x) or isBadNumber(p.y) or isBadNumber(p.z)
end

local function vec3_of(p)
    return { x = p.x, y = p.y, z = p.z }
end

---@param scene? table zone_snapshot.Zones[i]
---@param flightCfg? table GameCfg.Ability.Flight
---@return table? bounds { MinX, MaxX, MinZ, MaxZ, BottomY, TopY, GroundY, CeilingY, MaxHeight }
function M.bounds_of(scene, flightCfg)
    if type(scene) ~= 'table' then return nil end
    local b = scene.Boundary
    if type(b) ~= 'table' or isBadNumber(b.MinX) or isBadNumber(b.MaxX)
        or isBadNumber(b.MinZ) or isBadNumber(b.MaxZ) then
        return nil
    end
    flightCfg = flightCfg or GameCfg.Ability.Flight
    local safe = scene.SafeSpot
    local ground = (type(safe) == 'table' and not isBadNumber(safe.y)) and safe.y or 0
    local height = (not isBadNumber(b.max_flight_height) and b.max_flight_height > 0)
        and b.max_flight_height or flightCfg.MaxHeight
    local top = isBadNumber(b.top_y) and (ground + 60) or b.top_y
    return {
        MinX = b.MinX, MaxX = b.MaxX, MinZ = b.MinZ, MaxZ = b.MaxZ,
        bottom_y = isBadNumber(b.bottom_y) and (ground - 30) or b.bottom_y, top_y = top,
        ground_y = ground, ceiling_y = math.min(ground + height, top), MaxHeight = height,
    }
end

---@param bounds table
---@param flightCfg? table
---@param profile? table 鱼种飞行档案 { CruiseHeight, DiveIntervalSec, Speed, Mode, Center, Radius, DiveDamage }
---@param start? table 起始位置
---@param now number 起始时刻（World:GetServerTime()）
function M.new(bounds, flightCfg, profile, start, now)
    flightCfg = flightCfg or GameCfg.Ability.Flight
    profile = profile or {}
    local cruise_height = profile.CruiseHeight or flightCfg.CruiseHeight
    start = start or { x = bounds.MinX, y = bounds.ground_y + cruise_height, z = bounds.MinZ }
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
    state.Target = (not isBadPoint(target)) and vec3_of(target) or nil
end

function M.speed(state)
    return state.profile.Speed or state.cfg.Speed
end

function M.cruise_height(state)
    return state.profile.CruiseHeight or state.cfg.CruiseHeight
end

local function clampToBounds(state)
    local b, p, clamped = state.bounds, state.pos, 0
    local function clampAxis(axis, min, max)
        local v = p[axis]
        local out = v < min and min or (v > max and max or v)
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

local function updateCruise(state, dt, now, events)
    local cruiseY = state.bounds.ground_y + M.cruise_height(state)
    local speed = M.speed(state)
    local target = state.Target
    local dx, dz
    if target then
        state.Angle = state.Angle + (state.profile.TurnRate or 0.6) * dt
        local orbit_r = (not isBadNumber(state.profile.TargetOrbitRadius) and state.profile.TargetOrbitRadius > 0)
            and state.profile.TargetOrbitRadius or math.min(state.Radius or 10, 10)
        local b = state.bounds
        local tx = math.max(b.MinX, math.min(b.MaxX, target.x + math.cos(state.Angle) * orbit_r))
        local tz = math.max(b.MinZ, math.min(b.MaxZ, target.z + math.sin(state.Angle) * orbit_r))
        dx, dz = tx - state.pos.x, tz - state.pos.z
    else
        state.Angle = state.Angle + (state.profile.TurnRate or 0.2) * dt
        dx = state.Center.x + math.cos(state.Angle) * state.Radius - state.pos.x
        dz = state.Center.z + math.sin(state.Angle) * state.Radius - state.pos.z
    end
    local length = math.sqrt(dx * dx + dz * dz)
    if length > 1e-6 then
        local move_speed = (dt > 0 and length < speed * dt) and (length / dt) or speed
        state.vel.x, state.vel.z = dx / length * move_speed, dz / length * move_speed
    else
        state.vel.x, state.vel.z = 0, 0
    end
    local climb = state.cfg.ClimbSpeed
    local vy = (cruiseY - state.pos.y) * 2
    state.vel.y = vy > climb and climb or (vy < -climb and -climb or vy)
    if target and now >= state.next_dive_at then
        local profile, c = state.profile, state.cfg
        state.Phase = 'dive'
        state.phase_ends_at = now + (profile.DiveSec or c.DiveSec)
        state.next_dive_at = now + (profile.DiveIntervalSec or c.DiveIntervalSec)
        events.dive = true
        events.diveDamage = profile.DiveDamage or c.DiveDamage
        state.stats.dives = state.stats.dives + 1
    end
    return speed
end

local function updateDive(state, _dt, now, _events)
    local speed = state.profile.DiveSpeed or state.cfg.DiveSpeed
    local target = state.Target
    if target then
        local dx, dy, dz = target.x - state.pos.x, target.y - state.pos.y, target.z - state.pos.z
        local length = math.sqrt(dx * dx + dy * dy + dz * dz)
        if length > 1e-6 then
            state.vel.x, state.vel.y, state.vel.z = dx / length * speed, dy / length * speed, dz / length * speed
        end
    else
        state.vel.x, state.vel.z, state.vel.y = 0, 0, -speed
    end
    if now >= state.phase_ends_at or state.pos.y <= state.bounds.ground_y + 0.01 then
        state.Phase = 'climb'
    end
    return speed
end

local function updateClimb(state)
    local speed = M.speed(state)
    local cruiseY = state.bounds.ground_y + M.cruise_height(state)
    state.vel.x, state.vel.z = 0, 0
    state.vel.y = state.profile.ClimbSpeed or state.cfg.ClimbSpeed
    if state.pos.y >= cruiseY - 0.01 then
        state.pos.y = cruiseY
        state.Phase = 'cruise'
    end
    return speed
end

local function updateLeap(state, now)
    local apex = state.profile.LeapHeight or state.cfg.LeapHeight
    local progress = state.phase_ends_at > state.phase_started_at
        and (now - state.phase_started_at) / (state.phase_ends_at - state.phase_started_at) or 0.0
    if progress >= 1 then
        state.Phase = 'cruise'
        state.next_dive_at = now + (state.profile.DiveIntervalSec or state.cfg.DiveIntervalSec)
        return M.speed(state)
    end
    state.pos.y = state.bounds.ground_y + apex * math.sin(math.pi * progress)
    state.vel.y = 0
    return M.speed(state)
end

local function recover_last(state, events, stat_key, event_key)
    state.pos = vec3_of(state.last)
    state.vel = { x = 0, y = 0, z = 0 }
    state.stats[stat_key] = state.stats[stat_key] + 1
    events[event_key] = true
    events.position, events.phase = vec3_of(state.pos), state.Phase
    return events
end

local function phase_step(state, dt, now, events)
    if (state.profile.Mode or 'fly') == 'leap' then
        if state.Phase == 'cruise' and now >= state.next_dive_at then
            local profile, c = state.profile, state.cfg
            state.Phase = 'leap'
            state.phase_started_at = now
            state.phase_ends_at = now + (profile.LeapSec or c.LeapSec)
            state.next_dive_at = now + (profile.DiveIntervalSec or c.DiveIntervalSec)
            events.dive = true
            events.diveDamage = profile.DiveDamage or c.DiveDamage
            state.stats.dives = state.stats.dives + 1
            return M.speed(state), dt
        end
        if state.Phase == 'leap' then return updateLeap(state, now), 0 end
        return M.speed(state), dt
    end
    if state.Phase == 'dive' then return updateDive(state, dt, now, events), dt end
    if state.Phase == 'climb' then return updateClimb(state), dt end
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
    if isBadNumber(dt) or dt < 0 then
        dt = 0
    elseif dt > state.cfg.MaxStepSec then
        state.stats.step_truncations = state.stats.step_truncations + 1
        events.truncated = true
        dt = state.cfg.MaxStepSec
    end
    if isBadPoint(state.pos) or isBadPoint(state.vel) then
        return recover_last(state, events, 'nan_recoveries', 'nan')
    end
    local dx, dy, dz = state.pos.x - state.last.x, state.pos.y - state.last.y, state.pos.z - state.last.z
    local drift_limit = M.speed(state) * state.cfg.MaxStepSec * 2 + state.cfg.DriftTolerance
    if math.sqrt(dx * dx + dy * dy + dz * dz) > drift_limit then
        return recover_last(state, events, 'drifts', 'drift')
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
