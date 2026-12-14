-- C 组无骨骼动画活体鱼与精英帝王蟹的程序姿态表现宿主（归属 L4 server.host）。
-- 由 FishAnimation 在 C 组路径直接调用，仅读写视觉 Rotation 偏转，
-- 绝不修改 Position / LinearVelocity / AngularVelocity / BodyType 等物理或判定属性。

local EngineRead = require('common.host.engine_read')
local FishCustomAssets = require('common.cfg.fish_custom_assets')
local Number = require('common.rules.number')

local FishProceduralPose = {}

FishProceduralPose.CONFIG = {
	SWAY_HZ = 2.5,
	SWAY_ROLL_RAD = math.rad(14),
	SWAY_YAW_RAD = math.rad(8),
	CRAB_SWAY_HZ = 2.0,
	CRAB_SWAY_ROLL_RAD = math.rad(8),
	CRAB_SWAY_YAW_RAD = math.rad(5),
	CRAB_ATTACK_DURATION_SEC = 0.45,
	CRAB_ATTACK_PITCH_RAD = math.rad(28),
	CRAB_ATTACK_START_FACTOR = 0.25,
	CRAB_STUN_ROLL_RAD = math.rad(55),
	HIT_DURATION_SEC = 0.25,
	HIT_ROLL_MAX_RAD = math.rad(24),
	HIT_PITCH_MAX_RAD = math.rad(12),
	HIT_SHAKE_OMEGA = 55,
}

local ROTATION_EPSILON = 1e-4

local function resolve_time(now, record, fallback_zero)
	if Number.is_finite_number(now) then return now end
	if record and Number.is_finite_number(record.last_now) then return record.last_now end
	return fallback_zero and 0 or nil
end

local function is_body_valid(body)
	if body == nil then return false end
	local ok, destroyed = pcall(function() return body.Destroyed end) -- 引擎 userdata 缺失 Destroyed 时按有效处理
	return not (ok and destroyed == true)
end

local function safe_read_rotation(body)
	if not is_body_valid(body) then return nil end
	local ok, rot = pcall(function() return body.Rotation end) -- 引擎 userdata 无 Rotation 或已销毁时返回 nil
	return ok and rot or nil
end

local function safe_write_rotation(body, rot)
	if rot == nil or not is_body_valid(body) then return false end
	local ok = pcall(function() body.Rotation = rot end) -- 引擎 userdata 已销毁或只读替身时静默降级
	return ok == true
end

local function make_euler_quaternion(pitch, yaw, roll)
	local quat = rawget(_G, 'Quaternion')
	if not EngineRead.is_object(quat) or type(quat.FromEulerAngles) ~= 'function' then return nil end
	local ok, q = pcall(quat.FromEulerAngles, pitch, yaw, roll) -- 离线或替身 Quaternion.FromEulerAngles 异常时返回 nil
	return ok and q or nil
end

---@param rot any
local function read_xyzw(rot) return rot.x, rot.y, rot.z, rot.w end

---@return number?, number?, number?, number?
local function extract_quat_xyzw(rot)
	if rot == nil then return nil end
	local ok, x, y, z, w = pcall(read_xyzw, rot) -- 非四元数对象不可读 xyzw 时回退欧拉角
	if ok and Number.is_finite_number(x) and Number.is_finite_number(y)
		and Number.is_finite_number(z) and Number.is_finite_number(w) then
		---@cast x number
		return x, y, z, w
	end
	return nil
end

---@return number?, number?, number?
local function extract_euler_radians(rot)
	if rot == nil then return nil end
	local ok, p, y, r = pcall(function() -- 引擎旋转对象无 GetPitch/Yaw/Roll 时返回 nil
		if type(rot.GetPitch) == 'function' and type(rot.GetYaw) == 'function' and type(rot.GetRoll) == 'function' then
			return rot:GetPitch(), rot:GetYaw(), rot:GetRoll()
		end
		return nil
	end)
	if ok and Number.is_finite_number(p) and Number.is_finite_number(y) and Number.is_finite_number(r) then
		return p, y, r
	end
	return nil
end

local function same_rotation(a, b)
	if a == nil or b == nil then return a == b end
	local ok_eq, eq = pcall(function() return a == b end) -- 跨类型 userdata 比较抛错时回退数值容差比较
	if ok_eq and eq == true then return true end
	local ax, ay, az, aw = extract_quat_xyzw(a)
	local bx, by, bz, bw = extract_quat_xyzw(b)
	if ax and ay and az and aw and bx and by and bz and bw then
		local dot = ax * bx + ay * by + az * bz + aw * bw
		return math.abs(math.abs(dot) - 1) <= ROTATION_EPSILON
			or (math.abs(ax - bx) <= ROTATION_EPSILON and math.abs(ay - by) <= ROTATION_EPSILON
				and math.abs(az - bz) <= ROTATION_EPSILON and math.abs(aw - bw) <= ROTATION_EPSILON)
	end
	local ap, ayaw, ar = extract_euler_radians(a)
	local bp, byaw, br = extract_euler_radians(b)
	if ap and ayaw and ar and bp and byaw and br then
		return math.abs(ap - bp) <= ROTATION_EPSILON
			and math.abs(ayaw - byaw) <= ROTATION_EPSILON
			and math.abs(ar - br) <= ROTATION_EPSILON
	end
	return false
end

local function compose_rotation(base_rot, pitch, yaw, roll)
	if pitch == 0 and yaw == 0 and roll == 0 then
		return base_rot ~= nil and base_rot or make_euler_quaternion(0, 0, 0)
	end
	local delta = make_euler_quaternion(pitch, yaw, roll)
	if delta == nil then return nil end
	if base_rot == nil then return delta end
	local ok_mul, product = pcall(function() return base_rot * delta end) -- 引擎四元数乘法不可用或跨类型时返回 nil
	return (ok_mul and product ~= nil) and product or nil
end

local function ensure_state(record, body, now)
	local hook = record.c_hook_state
	if type(hook) ~= 'table' then
		hook = {}
		record.c_hook_state = hook
	end
	local state = hook.pose
	if type(state) ~= 'table' then
		local base = safe_read_rotation(body) or make_euler_quaternion(0, 0, 0)
		local entry = record.entry or FishCustomAssets.get_species_asset(record.fish_id)
		state = {
			base_rot = base, last_applied_rot = base,
			state = record.desired_state or 'idle',
			state_started_at = resolve_time(now, record, true),
			attack_started_at = nil, attack_until = nil,
			is_elite_crab = entry ~= nil and entry.PoseProfile == 'elite_crab',
			resting_at_base = true,
		}
		hook.pose = state
	end
	return state
end

local function sync_external_base_rotation(state, body)
	local current = safe_read_rotation(body)
	if current == nil then return end
	if state.base_rot == nil then
		state.base_rot, state.last_applied_rot = current, current
		return
	end
	if state.last_applied_rot == nil or not same_rotation(current, state.last_applied_rot) then
		state.base_rot, state.last_applied_rot, state.resting_at_base = current, current, true
	end
end

local function sway_offsets(state, now, hz, yaw_rad, roll_rad)
	local elapsed = math.max(0, now - state.state_started_at)
	local wave = math.sin(elapsed * math.pi * 2 * hz)
	return 0, wave * yaw_rad, wave * roll_rad
end

local function compute_pose_offsets(state, now)
	local cfg = FishProceduralPose.CONFIG
	if state.is_elite_crab then
		if state.state == 'stun' then return 0, 0, cfg.CRAB_STUN_ROLL_RAD end
		if state.attack_started_at ~= nil and state.attack_until ~= nil then
			if now < state.attack_until then
				local duration = math.max(1e-4, state.attack_until - state.attack_started_at)
				local progress = math.min(1.0, math.max(0.0, (now - state.attack_started_at) / duration))
				local factor = math.max(math.sin(progress * math.pi), cfg.CRAB_ATTACK_START_FACTOR * (1 - progress))
				return factor * cfg.CRAB_ATTACK_PITCH_RAD, 0, 0
			end
			state.attack_started_at, state.attack_until = nil, nil
		end
		if state.state == 'move' or state.state == 'lifted' then
			return sway_offsets(state, now, cfg.CRAB_SWAY_HZ, cfg.CRAB_SWAY_YAW_RAD, cfg.CRAB_SWAY_ROLL_RAD)
		end
		return 0, 0, 0
	end
	if state.state == 'move' or state.state == 'lifted' then
		return sway_offsets(state, now, cfg.SWAY_HZ, cfg.SWAY_YAW_RAD, cfg.SWAY_ROLL_RAD)
	end
	return 0, 0, 0
end

function FishProceduralPose.compute_hit_offsets(record, now)
	if type(record) ~= 'table' or record.hit_started_at == nil or record.hit_until == nil then
		return 0, 0, false
	end
	if not Number.is_finite_number(now) or now >= record.hit_until then
		return 0, 0, false
	end
	local duration = math.max(1e-4, record.hit_until - record.hit_started_at)
	local decay = math.max(0, math.min(1, (record.hit_until - now) / duration))
	local elapsed = math.max(0, now - record.hit_started_at)
	local cfg = FishProceduralPose.CONFIG
	return cfg.HIT_PITCH_MAX_RAD * decay, math.sin(elapsed * cfg.HIT_SHAKE_OMEGA) * cfg.HIT_ROLL_MAX_RAD * decay, true
end

local function apply_pose(carrier, state, record, now, force)
	local body = carrier and carrier.body
	if not is_body_valid(body) then return end
	sync_external_base_rotation(state, body)
	local pitch, yaw, roll = compute_pose_offsets(state, now)
	local hit_pitch, hit_roll = FishProceduralPose.compute_hit_offsets(record, now)
	pitch, roll = pitch + hit_pitch, roll + hit_roll
	local is_zero = (pitch == 0 and yaw == 0 and roll == 0)
	if is_zero and state.resting_at_base and not force then return end
	local target_rot = compose_rotation(state.base_rot, pitch, yaw, roll)
	if target_rot ~= nil and safe_write_rotation(body, target_rot) then
		state.last_applied_rot, state.resting_at_base = target_rot, is_zero
	end
end

function FishProceduralPose.on_register(carrier, record, now)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	ensure_state(record, carrier.body, now)
end

function FishProceduralPose.on_state(carrier, record, new_state, now)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	local t = resolve_time(now, record, true)
	local state = ensure_state(record, carrier.body, t)
	local changed = state.state ~= new_state
	state.state = new_state
	if changed then state.state_started_at = t end
	if new_state == 'stun' then
		state.attack_started_at, state.attack_until = nil, nil
		apply_pose(carrier, state, record, t, true)
	elseif new_state == 'idle' then
		if state.attack_until == nil or t >= state.attack_until then
			state.attack_started_at, state.attack_until = nil, nil
			apply_pose(carrier, state, record, t, true)
		end
	elseif changed then
		apply_pose(carrier, state, record, t, true)
	end
end

function FishProceduralPose.on_attack(carrier, record, now)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	local t = resolve_time(now, record, true)
	local state = ensure_state(record, carrier.body, t)
	if not state.is_elite_crab or state.state == 'stun' then return end
	state.attack_started_at = t
	state.attack_until = t + FishProceduralPose.CONFIG.CRAB_ATTACK_DURATION_SEC
	apply_pose(carrier, state, record, t, true)
end

function FishProceduralPose.on_hit(carrier, record, now)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	local t = resolve_time(now, record, true)
	apply_pose(carrier, ensure_state(record, carrier.body, t), record, t, true)
end

function FishProceduralPose.on_rebind(carrier, record, now)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	local t = resolve_time(now, record, true)
	record.c_hook_state = {}
	local state = ensure_state(record, carrier.body, t)
	state.state, state.state_started_at = record.desired_state or 'idle', t
	apply_pose(carrier, state, record, t, true)
end

function FishProceduralPose.on_update(carrier, record, now, _dt)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	local t = resolve_time(now, record, false)
	if t == nil then return end
	apply_pose(carrier, ensure_state(record, carrier.body, t), record, t, false)
end

function FishProceduralPose.apply_hit_shake(carrier, record, now, force)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return false end
	local body = carrier.body
	if not is_body_valid(body) then return false end
	local hit_pitch, hit_roll, active = FishProceduralPose.compute_hit_offsets(record, now)
	local pose = record.hit_pose
	if not active then
		if type(pose) ~= 'table' or (pose.resting_at_base and not force) then return false end
		sync_external_base_rotation(pose, body)
		local restored = compose_rotation(pose.base_rot, 0, 0, 0)
		if restored ~= nil and safe_write_rotation(body, restored) then
			pose.last_applied_rot, pose.resting_at_base = restored, true
		end
		return true
	end
	if type(pose) ~= 'table' then
		local base = safe_read_rotation(body) or make_euler_quaternion(0, 0, 0)
		pose = { base_rot = base, last_applied_rot = base, resting_at_base = true }
		record.hit_pose = pose
	else
		sync_external_base_rotation(pose, body)
	end
	local target_rot = compose_rotation(pose.base_rot, hit_pitch, 0, hit_roll)
	if target_rot ~= nil and safe_write_rotation(body, target_rot) then
		pose.last_applied_rot, pose.resting_at_base = target_rot, false
		return true
	end
	return false
end

function FishProceduralPose.reset_hit_shake(body, record)
	if type(record) ~= 'table' then return end
	local pose = record.hit_pose
	if type(pose) == 'table' and not pose.resting_at_base and is_body_valid(body) and pose.base_rot ~= nil then
		safe_write_rotation(body, pose.base_rot)
	end
	record.hit_pose = nil
end

function FishProceduralPose.on_cleanup(_carrier, record)
	if type(record) ~= 'table' then return end
	if type(record.c_hook_state) == 'table' then record.c_hook_state.pose = nil end
	record.c_hook_state, record.hit_pose = nil, nil
end

return FishProceduralPose
