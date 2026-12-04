local AbilityPackageAPI = require("server.packages.ability_system.api")
local AnchorScheduler = require("server.host.anchor_scheduler")
local AbilityAPI = { behavior_services = {} }

local package_cast_ability = AbilityPackageAPI.CastAbility
local package_accumulate_ability = AbilityPackageAPI.AccumulateAbility
local package_switch_next_ability = AbilityPackageAPI.SwitchNextAbility
local cast_guards = {}
local guard_order = {}

local function check_cast_guards(unit, ability_index)
	for _, slot in ipairs(guard_order) do
		local guard = cast_guards[slot]
		if guard then
			local ok, allowed = pcall(guard, unit, ability_index)
			if not ok then print('[AbilityAPI] 施法守卫失败', tostring(slot), tostring(unit), tostring(ability_index), tostring(allowed)) end
			if not ok or allowed ~= true then return false end
		end
	end
	return true
end

-- 显式架构权衡：本仓不修改 server/packages/ 官方包源码；官方包加载即注册 RE 并在客户端请求时
-- 通过表字段派发 CastAbility(..., true) / AccumulateAbility / SwitchNextAbility，
-- 因此由本 L4 适配层在此包装上述入口，确保客户端直连 RE 同样经过业务施法守卫。
if type(package_cast_ability) == "function" then
	local function guarded_package_cast(unit, ability_index, release_point, release_dir, release_target, from_client)
		if from_client == true and not check_cast_guards(unit, ability_index) then
			return false
		end
		return package_cast_ability(unit, ability_index, release_point, release_dir, release_target, from_client)
	end
	AbilityPackageAPI.CastAbility = guarded_package_cast
end
if type(package_accumulate_ability) == "function" then
	local function guarded_accumulate(unit, ability_index, ...)
		if not check_cast_guards(unit, ability_index) then return false end
		return package_accumulate_ability(unit, ability_index, ...)
	end
	AbilityPackageAPI.AccumulateAbility = guarded_accumulate
end
if type(package_switch_next_ability) == "function" then
	local function guarded_switch_next(unit, ability_index, ...)
		if not check_cast_guards(unit, ability_index) then return false end
		return package_switch_next_ability(unit, ability_index, ...)
	end
	AbilityPackageAPI.SwitchNextAbility = guarded_switch_next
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

function AbilityAPI.cast_ability(unit, ability_index, release_point, release_dir, release_target)
	if not check_cast_guards(unit, ability_index) then return false end
	return package_cast_ability(unit, ability_index, release_point, release_dir, release_target)
end

local AnchorBehaviorLoaders = {
	eel_discharge = function() return require("server.host.ability_behaviors.eel_discharge") end,
	melee_hit = function() return require("server.host.ability_behaviors.melee_hit") end,
}

---把锚点单位挂到技能单位下（锚点应先 parent 到技能单位）
---@param anchorScript Script 锚点脚本单位
---@param behaviorModule string 锚点行为名（AnchorBehaviorLoaders 的键，如 "melee_hit"）
---@return boolean 是否已挂接
function AbilityAPI.attach_anchor(anchorScript, behaviorModule)
	if not anchorScript then
		return false
	end

	AnchorScheduler.attach(anchorScript)

	if behaviorModule and behaviorModule ~= "" then
		local loadBehavior = AnchorBehaviorLoaders[behaviorModule]
		local behavior = loadBehavior and loadBehavior()
		if type(behavior) ~= "table" or type(behavior.Attach) ~= "function" then
			error("[AbilityAPI] 锚点行为模块不可用: " .. tostring(behaviorModule), 2)
		end
		behavior.Attach(anchorScript, AbilityAPI.behavior_services)
	end

	return true
end

return AbilityAPI
