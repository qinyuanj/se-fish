-- 服务端纯 Lua 技能执行器与门控 API：
-- 负责槽位装配、施法守卫、CastSec 施法窗口、CdSec 冷却、定时收尾与单位离场成对清理。
local Number = require("common.rules.number")

local finite = Number.is_finite_number

local AbilityAPI = {
	behavior_services = {},
	clock = nil,
	schedule_delay = nil,
	cancel_delay = nil,
}

local AnchorBehaviorLoaders = {
	eel_discharge = function() return require("server.host.ability_behaviors.eel_discharge") end,
	melee_hit = function() return require("server.host.ability_behaviors.melee_hit") end,
}

---@type table<any, table<number, table>>
local units = {}
local cast_guards = {}
local guard_order = {}

local function now_sec()
	if type(AbilityAPI.clock) == "function" then
		return AbilityAPI.clock()
	end
	local ok, t = pcall(function() -- 离线单测无 game/World 时回退 0
		---@type any
		local world = game and game:GetService("World")
		return world and world:GetServerTime() or nil
	end)
	if ok and finite(t) then return t end
	return 0
end

local function is_valid_slot(slot)
	return finite(slot) and slot >= 0 and math.floor(slot) == slot
end

local function read_vec3(v)
	return v.x, v.y, v.z
end

local function is_valid_vec3_opt(v)
	if v == nil then return true end
	local ok, x, y, z = pcall(read_vec3, v) -- 兼容引擎 userdata 向量读取
	return ok and finite(x) and finite(y) and finite(z)
end

local function is_valid_dir_opt(v)
	if v == nil then return true end
	if not is_valid_vec3_opt(v) then return false end
	local len = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
	return finite(len) and len >= 1e-6
end

local function check_cast_guards(unit, ability_index)
	for _, slot in ipairs(guard_order) do
		local guard = cast_guards[slot]
		if guard then
			local ok, allowed = pcall(guard, unit, ability_index)
			if not ok then
				print("[AbilityAPI] 施法守卫失败", tostring(slot), tostring(unit), tostring(ability_index), tostring(allowed))
			end
			if not ok or allowed ~= true then return false end
		end
	end
	return true
end

local function cancel_timer(handle)
	if handle == nil then return end
	if type(AbilityAPI.cancel_delay) == "function" then
		pcall(AbilityAPI.cancel_delay, handle) -- 外部定时器句柄可能已过期释放
		return
	end
	if type(handle) == "table" and type(handle.cancel) == "function" then
		pcall(handle.cancel) -- 定时器句柄取消兜底
		return
	end
	---@type boolean, any
	local ok_task, task_svc = pcall(function() return game and game:GetService("Task") end) -- 离线环境可能无 Task 服务
	if ok_task and task_svc and type(task_svc.Cancel) == "function" then
		pcall(task_svc.Cancel, task_svc, handle) -- 引擎任务可能已自动完成
		return
	end
	if type(handle) == "table" or type(handle) == "userdata" then
		pcall(function() -- TimerService 句柄可能已被引擎回收
			if handle.Destroy then handle:Destroy() end
		end)
	end
end

local function schedule_timer(delay_sec, callback)
	if type(AbilityAPI.schedule_delay) == "function" then
		return AbilityAPI.schedule_delay(delay_sec, callback)
	end
	---@type boolean, any
	local ok_task, task_svc = pcall(function() return game and game:GetService("Task") end) -- 离线环境可能无 Task 服务
	if ok_task and task_svc and type(task_svc.Delay) == "function" then
		return task_svc:Delay(delay_sec, callback)
	end
	---@type boolean, any
	local ok_ts, timer_svc = pcall(function() return game and game:GetService("TimerService") end) -- 离线环境可能无 TimerService
	if ok_ts and timer_svc and type(timer_svc.CreateTimer) == "function" then
		return timer_svc:CreateTimer(1, delay_sec, false, callback)
	end
	return nil
end

local function finish_slot(state)
	if not state then return end
	if state.timer ~= nil then
		local h = state.timer
		state.timer = nil
		cancel_timer(h)
	end
	state.in_cast = false
	local cancel_fn = state.cancel
	state.cancel = nil
	if type(cancel_fn) == "function" then
		pcall(cancel_fn) -- 行为清理幂等兜底，宿主单位可能已销毁
	end
end

local function clear_guards()
	cast_guards = {}
	guard_order = {}
end

local function register_guard_slot(slot, guard)
	if guard == nil then
		if cast_guards[slot] ~= nil then
			cast_guards[slot] = nil
			for i = #guard_order, 1, -1 do
				if guard_order[i] == slot then
					table.remove(guard_order, i)
				end
			end
		end
		return
	end
	if type(guard) ~= "function" then error("[AbilityAPI] CastGuard 必须是函数", 2) end
	if cast_guards[slot] == nil then
		guard_order[#guard_order + 1] = slot
	end
	cast_guards[slot] = guard
end

function AbilityAPI.set_cast_guard(guard, slot)
	if slot ~= nil then
		register_guard_slot(slot, guard)
		return
	end
	clear_guards()
	if guard == nil then return end
	if type(guard) == "function" then
		register_guard_slot("default", guard)
		return
	end
	if type(guard) == "table" then
		local keys = {}
		for k in pairs(guard) do keys[#keys + 1] = k end
		table.sort(keys, function(a, b)
			if type(a) == "number" and type(b) == "number" then return a < b end
			return tostring(a) < tostring(b)
		end)
		for _, k in ipairs(keys) do
			local fn = guard[k]
			if type(fn) ~= "function" then error("[AbilityAPI] CastGuard 必须是函数", 2) end
			register_guard_slot(k, fn)
		end
		return
	end
	error("[AbilityAPI] CastGuard 必须是函数", 2)
end

local function resolve_start_fn(spec)
	if type(spec.start) == "function" then return spec.start end
	if type(spec.behavior) == "string" and spec.behavior ~= "" then
		local loader = AnchorBehaviorLoaders[spec.behavior]
		local mod = loader and loader()
		if type(mod) == "table" and type(mod.start) == "function" then
			return mod.start
		end
	end
	return nil
end

---同步装配指定单位的技能槽位；同槽覆盖前自动停止旧施法。
---@param unit any
---@param slot number
---@param spec { behavior?: string, start?: function, cast_sec?: number, cd_sec?: number, params?: table }
---@return boolean
function AbilityAPI.equip_slot(unit, slot, spec)
	if unit == nil or not is_valid_slot(slot) or type(spec) ~= "table" then
		return false
	end
	local start_fn = resolve_start_fn(spec)
	if not start_fn then return false end
	local cast_sec = spec.cast_sec or 0
	local cd_sec = spec.cd_sec or 0
	if not finite(cast_sec) or cast_sec < 0 or not finite(cd_sec) or cd_sec < 0 then
		return false
	end

	local slots = units[unit]
	if not slots then
		slots = {}
		units[unit] = slots
	end
	if slots[slot] then
		finish_slot(slots[slot])
	end
	slots[slot] = {
		cast_sec = cast_sec,
		cd_sec = cd_sec,
		in_cast = false,
		cast_until = 0,
		cd_until = 0,
		timer = nil,
		cancel = nil,
		start = start_fn,
		params = spec.params,
	}
	return true
end

function AbilityAPI.stop_ability(unit, ability_index)
	local slots = unit ~= nil and units[unit] or nil
	local state = slots and slots[ability_index] or nil
	if not state then return false end
	finish_slot(state)
	return true
end

function AbilityAPI.clear_unit(unit)
	local slots = unit ~= nil and units[unit] or nil
	if not slots then return end
	for _, state in pairs(slots) do
		finish_slot(state)
	end
	units[unit] = nil
end

function AbilityAPI.is_in_cast(unit, ability_index)
	if unit == nil then return false end
	local slots = units[unit]
	local state = slots and slots[ability_index]
	return type(state) == "table" and state.in_cast == true
end

function AbilityAPI.step(now)
	local current = now or now_sec()
	for _, slots in pairs(units) do
		for _, state in pairs(slots) do
			if state.in_cast and current >= state.cast_until - 1e-9 then
				finish_slot(state)
			end
		end
	end
end

function AbilityAPI.cast_ability(unit, ability_index, release_point, release_dir, release_target)
	if unit == nil or not is_valid_slot(ability_index) then return false, "bad-slot" end
	if not is_valid_vec3_opt(release_point) then return false, "bad-point" end
	if not is_valid_dir_opt(release_dir) then return false, "bad-dir" end
	if not check_cast_guards(unit, ability_index) then return false, "guard-blocked" end

	local slots = units[unit]
	local state = slots and slots[ability_index]
	if not state then return false, "not-equipped" end

	local now = now_sec()
	if state.in_cast and now >= state.cast_until - 1e-9 then
		finish_slot(state)
	end
	if state.in_cast then return false, "in-cast" end
	if state.cd_sec > 0 and now < state.cd_until - 1e-9 then return false, "cooldown" end

	state.in_cast = true
	state.cast_until = now + state.cast_sec
	if state.cd_sec > 0 then state.cd_until = now + state.cd_sec end

	local ok, cancel_or_err = pcall(state.start, unit, state.params, AbilityAPI.behavior_services,
		release_point, release_dir, release_target)
	if not ok then
		state.in_cast = false
		print("[AbilityAPI] 技能执行失败", tostring(unit), tostring(ability_index), tostring(cancel_or_err))
		return false, tostring(cancel_or_err)
	end
	if type(cancel_or_err) == "function" then
		state.cancel = cancel_or_err
	end

	if state.cast_sec > 0 then
		state.timer = schedule_timer(state.cast_sec, function()
			state.timer = nil
			finish_slot(state)
		end)
	else
		finish_slot(state)
	end
	return true
end

function AbilityAPI.reset()
	for unit in pairs(units) do
		AbilityAPI.clear_unit(unit)
	end
	units = {}
	clear_guards()
end

return AbilityAPI
