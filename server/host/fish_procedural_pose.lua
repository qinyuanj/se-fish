-- C 组无骨骼动画活体鱼与精英帝王蟹的程序姿态表现宿主（归属 L4 server.host）。
-- 由 FishAnimation 作为默认 group_c_handler 调用，仅读写视觉 Rotation 偏转，
-- 绝不修改 Position / LinearVelocity / AngularVelocity / BodyType 等物理或判定属性。

local Number = require('common.number')

---@class FishProceduralPoseState
---@field base_rot any
---@field last_applied_rot any
---@field state string
---@field state_started_at number
---@field attack_started_at number?
---@field attack_until number?
---@field is_elite_crab boolean
---@field resting_at_base boolean

local FishProceduralPose = {}

local ELITE_CRAB_IDS = {
	fish23Elite = true,
}

FishProceduralPose.CONFIG = {
	-- 普通/极品 C 组鱼移动与举鱼挣扎时的轻微节律左右摇摆
	SWAY_HZ = 2.5,
	SWAY_ROLL_RAD = math.rad(14),
	SWAY_YAW_RAD = math.rad(8),

	-- 精英帝王蟹移动摇摆、乱刺前倾脉冲与眩晕侧倾
	CRAB_SWAY_HZ = 2.0,
	CRAB_SWAY_ROLL_RAD = math.rad(8),
	CRAB_SWAY_YAW_RAD = math.rad(5),
	CRAB_ATTACK_DURATION_SEC = 0.45,
	CRAB_ATTACK_PITCH_RAD = math.rad(28),
	CRAB_ATTACK_START_FACTOR = 0.25,
	CRAB_STUN_ROLL_RAD = math.rad(55),
}

local ROTATION_EPSILON = 1e-4

---@param value any
---@return number?
local function finite_number(value)
	return Number.is_finite_number(value) and value or nil
end

---@param body any
---@return boolean
local function is_body_valid(body)
	if body == nil then return false end
	-- 兼容测试替身与引擎 userdata：读取 Destroyed 失败时按有效处理，真正写失败由 pcall 兜底
	local ok, destroyed = pcall(function() return body.Destroyed end)
	if ok and destroyed == true then return false end
	return true
end

---@param body any
---@return any
local function safe_read_rotation(body)
	if not is_body_valid(body) then return nil end
	local ok, rot = pcall(function() return body.Rotation end)
	if not ok then return nil end
	return rot
end

---@param body any
---@param rot any
---@return boolean
local function safe_write_rotation(body, rot)
	if rot == nil or not is_body_valid(body) then return false end
	-- SE userdata 销毁后写入或测试只读替身抛错时静默降级，不中断主玩法
	local ok = pcall(function() body.Rotation = rot end)
	return ok == true
end

--- ZXY 顺序欧拉角（弧度）转四元数分量 (x, y, z, w)，供仅提供 Quaternion.New 时兜底。
---@param rx number
---@param ry number
---@param rz number
---@return number, number, number, number
local function euler_zxy_to_quat(rx, ry, rz)
	local hx, hy, hz = rx * 0.5, ry * 0.5, rz * 0.5
	local cx, sx = math.cos(hx), math.sin(hx)
	local cy, sy = math.cos(hy), math.sin(hy)
	local cz, sz = math.cos(hz), math.sin(hz)
	local qx = cy * sx * cz + sy * cx * sz
	local qy = sy * cx * cz - cy * sx * sz
	local qz = cy * cx * sz - sy * sx * cz
	local qw = cy * cx * cz + sy * sx * sz
	return qx, qy, qz, qw
end

---@param pitch number
---@param yaw number
---@param roll number
---@return any
local function make_euler_quaternion(pitch, yaw, roll)
	local quat = rawget(_G, 'Quaternion')
	if type(quat) ~= 'table' and type(quat) ~= 'userdata' then
		return nil
	end
	local ok_from_angles, from_angles = pcall(function() return quat.FromEulerAngles end)
	if ok_from_angles and type(from_angles) == 'function' then
		local ok, q = pcall(from_angles, pitch, yaw, roll)
		if ok and q ~= nil then return q end
	end
	local ok_from_euler, from_euler = pcall(function() return quat.FromEuler end)
	if ok_from_euler and type(from_euler) == 'function' then
		local ok, q = pcall(from_euler, pitch, yaw, roll)
		if ok and q ~= nil then return q end
	end
	local ok_new, new_fn = pcall(function() return quat.New end)
	if ok_new and type(new_fn) == 'function' then
		local qx, qy, qz, qw = euler_zxy_to_quat(pitch, yaw, roll)
		local ok, q = pcall(new_fn, qx, qy, qz, qw)
		if ok and q ~= nil then return q end
	end
	return nil
end

---@param rot any
---@return number?, number?, number?, number?
local function extract_quat_xyzw(rot)
	if rot == nil then return nil end
	local ok, x, y, z, w = pcall(function()
		return rot.x, rot.y, rot.z, rot.w
	end)
	if not ok then return nil end
	local nx, ny, nz, nw = finite_number(x), finite_number(y), finite_number(z), finite_number(w)
	if nx and ny and nz and nw then
		return nx, ny, nz, nw
	end
	return nil
end

---@param rot any
---@return number?, number?, number?
local function extract_euler_radians(rot)
	if rot == nil then return nil end
	local ok_m, p, y, r = pcall(function()
		if type(rot.GetPitch) == 'function' and type(rot.GetYaw) == 'function' and type(rot.GetRoll) == 'function' then
			return rot:GetPitch(), rot:GetYaw(), rot:GetRoll()
		end
		return nil
	end)
	if ok_m then
		local np, ny, nr = finite_number(p), finite_number(y), finite_number(r)
		if np and ny and nr then return np, ny, nr end
	end
	local ok_f, fp, fy, fr = pcall(function()
		return rot.Pitch, rot.Yaw, rot.Roll
	end)
	if ok_f then
		local np, ny, nr = finite_number(fp), finite_number(fy), finite_number(fr)
		if np and ny and nr then return np, ny, nr end
	end
	local ok_r, rx, ry, rz = pcall(function()
		return rot.rx, rot.ry, rot.rz
	end)
	if ok_r then
		local np, ny, nr = finite_number(rx), finite_number(ry), finite_number(rz)
		if np and ny and nr then return np, ny, nr end
	end
	local ok_v, vx, vy, vz, vw = pcall(function()
		return rot.x, rot.y, rot.z, rot.w
	end)
	if ok_v and vw == nil then
		local np, ny, nr = finite_number(vx), finite_number(vy), finite_number(vz)
		if np and ny and nr then return np, ny, nr end
	end
	return nil
end

---@param a any
---@param b any
---@return boolean
local function same_rotation(a, b)
	if a == nil or b == nil then return a == b end
	local ok_eq, eq = pcall(function() return a == b end)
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

--- 在基准朝向上叠加局部欧拉偏转；零偏转直接返回基准朝向，避免多帧累积误差。
---@param base_rot any
---@param pitch number
---@param yaw number
---@param roll number
---@return any
local function compose_rotation(base_rot, pitch, yaw, roll)
	if pitch == 0 and yaw == 0 and roll == 0 then
		if base_rot ~= nil then return base_rot end
		return make_euler_quaternion(0, 0, 0)
	end
	local delta = make_euler_quaternion(pitch, yaw, roll)
	if delta == nil then return nil end
	if base_rot == nil then return delta end
	-- 真引擎 Quaternion 与支持乘法的替身优先走四元数合成
	local ok_mul, product = pcall(function() return base_rot * delta end)
	if ok_mul and product ~= nil then
		return product
	end
	-- 兼容仅含欧拉角字段且无 __mul 的轻量替身
	local bp, by, br = extract_euler_radians(base_rot)
	if bp ~= nil and by ~= nil and br ~= nil then
		return make_euler_quaternion(bp + pitch, by + yaw, br + roll)
	end
	return delta
end

---@param record table
---@param body any
---@param now number?
---@return FishProceduralPoseState
local function ensure_state(record, body, now)
	local hook = record.c_hook_state
	if type(hook) ~= 'table' then
		hook = {}
		record.c_hook_state = hook
	end
	---@type FishProceduralPoseState?
	local state = hook.pose
	if type(state) ~= 'table' then
		local base = safe_read_rotation(body) or make_euler_quaternion(0, 0, 0)
		state = {
			base_rot = base,
			last_applied_rot = base,
			state = record.desired_state or 'idle',
			state_started_at = finite_number(now) or finite_number(record.last_now) or 0,
			attack_started_at = nil,
			attack_until = nil,
			is_elite_crab = ELITE_CRAB_IDS[record.fish_id] == true,
			resting_at_base = true,
		}
		hook.pose = state
	end
	return state
end

--- 若外部逻辑（如战斗转向）改写了 body.Rotation，同步刷新基准朝向，避免锁死前进朝向。
---@param state FishProceduralPoseState
---@param body any
local function sync_external_base_rotation(state, body)
	local current = safe_read_rotation(body)
	if current == nil then return end
	if state.base_rot == nil then
		state.base_rot = current
		state.last_applied_rot = current
		return
	end
	if state.last_applied_rot == nil or not same_rotation(current, state.last_applied_rot) then
		state.base_rot = current
		state.last_applied_rot = current
		state.resting_at_base = true
	end
end

--- 计算当前时刻局部欧拉偏转 (pitch, yaw, roll)（弧度）。
---@param state FishProceduralPoseState
---@param now number
---@return number, number, number
local function compute_pose_offsets(state, now)
	local cfg = FishProceduralPose.CONFIG
	if state.is_elite_crab then
		if state.state == 'stun' then
			return 0, 0, cfg.CRAB_STUN_ROLL_RAD
		end
		if state.attack_started_at ~= nil and state.attack_until ~= nil then
			if now < state.attack_until then
				local duration = math.max(1e-4, state.attack_until - state.attack_started_at)
				local progress = math.min(1, math.max(0, (now - state.attack_started_at) / duration))
				local wave = math.sin(progress * math.pi)
				-- 起手瞬间保留可观测前倾，中段达峰值，末尾平滑归零
				local start_blend = cfg.CRAB_ATTACK_START_FACTOR * (1 - progress)
				local factor = math.max(wave, start_blend)
				return factor * cfg.CRAB_ATTACK_PITCH_RAD, 0, 0
			end
			state.attack_started_at = nil
			state.attack_until = nil
		end
		if state.state == 'move' or state.state == 'lifted' then
			local elapsed = math.max(0, now - state.state_started_at)
			local phase = elapsed * math.pi * 2 * cfg.CRAB_SWAY_HZ
			local wave = math.sin(phase)
			return 0, wave * cfg.CRAB_SWAY_YAW_RAD, wave * cfg.CRAB_SWAY_ROLL_RAD
		end
		return 0, 0, 0
	end

	if state.state == 'move' or state.state == 'lifted' then
		local elapsed = math.max(0, now - state.state_started_at)
		local phase = elapsed * math.pi * 2 * cfg.SWAY_HZ
		local wave = math.sin(phase)
		return 0, wave * cfg.SWAY_YAW_RAD, wave * cfg.SWAY_ROLL_RAD
	end
	return 0, 0, 0
end

---@param carrier table
---@param state FishProceduralPoseState
---@param now number
---@param force boolean?
local function apply_pose(carrier, state, now, force)
	local body = carrier and carrier.body
	if not is_body_valid(body) then return end
	sync_external_base_rotation(state, body)
	local pitch, yaw, roll = compute_pose_offsets(state, now)
	local is_zero = (pitch == 0 and yaw == 0 and roll == 0)
	if is_zero and state.resting_at_base and not force then
		return
	end
	local target_rot = compose_rotation(state.base_rot, pitch, yaw, roll)
	if target_rot == nil then return end
	if safe_write_rotation(body, target_rot) then
		state.last_applied_rot = target_rot
		state.resting_at_base = is_zero
	end
end

---@param carrier table
---@param record table
---@param now number?
function FishProceduralPose.on_register(carrier, record, now)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	ensure_state(record, carrier.body, now)
end

---@param carrier table
---@param record table
---@param new_state string
---@param now number?
function FishProceduralPose.on_state(carrier, record, new_state, now)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	local t = finite_number(now) or finite_number(record.last_now) or 0
	local state = ensure_state(record, carrier.body, t)
	local changed = state.state ~= new_state
	state.state = new_state
	if changed then
		state.state_started_at = t
	end
	if new_state == 'stun' then
		-- 眩晕立即打断进行中的攻击前倾脉冲并切入侧倾
		state.attack_started_at = nil
		state.attack_until = nil
		apply_pose(carrier, state, t, true)
		return
	end
	if new_state == 'idle' then
		if state.attack_until == nil or t >= state.attack_until then
			state.attack_started_at = nil
			state.attack_until = nil
			apply_pose(carrier, state, t, true)
		end
		return
	end
	if changed then
		apply_pose(carrier, state, t, true)
	end
end

---@param carrier table
---@param record table
---@param now number?
function FishProceduralPose.on_attack(carrier, record, now)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	local t = finite_number(now) or finite_number(record.last_now) or 0
	local state = ensure_state(record, carrier.body, t)
	if not state.is_elite_crab then return end
	if state.state == 'stun' then return end
	state.attack_started_at = t
	state.attack_until = t + FishProceduralPose.CONFIG.CRAB_ATTACK_DURATION_SEC
	apply_pose(carrier, state, t, true)
end

---@param carrier table
---@param record table
---@param now number
---@param _dt number
function FishProceduralPose.on_update(carrier, record, now, _dt)
	if type(carrier) ~= 'table' or type(record) ~= 'table' then return end
	local t = finite_number(now) or finite_number(record.last_now)
	if t == nil then return end
	local state = ensure_state(record, carrier.body, t)
	apply_pose(carrier, state, t, false)
end

---@param _carrier table
---@param record table
function FishProceduralPose.on_cleanup(_carrier, record)
	if type(record) ~= 'table' then return end
	if type(record.c_hook_state) == 'table' then
		record.c_hook_state.pose = nil
	end
	record.c_hook_state = nil
end

return FishProceduralPose
