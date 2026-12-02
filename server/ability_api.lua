local AbilityPackageAPI = require("server.packages.ability_system.api")
local AbilityAPI = { behavior_services = {} }

local package_cast_ability = AbilityPackageAPI.CastAbility
local package_accumulate_ability = AbilityPackageAPI.AccumulateAbility
local package_switch_next_ability = AbilityPackageAPI.SwitchNextAbility
local cast_guard
local extra_guards = {}

local function check_cast_guards(unit, ability_index)
	if cast_guard then
		local ok, allowed = pcall(cast_guard, unit, ability_index)
		if not ok then print('[AbilityAPI] 施法守卫失败', tostring(unit), tostring(ability_index), tostring(allowed)) end
		if not ok or allowed ~= true then return false end
	end
	for _, guard in ipairs(extra_guards) do
		local ok, allowed = pcall(guard, unit, ability_index)
		if not ok then print('[AbilityAPI] 追加施法守卫失败', tostring(unit), tostring(ability_index), tostring(allowed)) end
		if not ok or allowed ~= true then return false end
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

function AbilityAPI.add_cast_guard(guard)
	if type(guard) ~= 'function' then error('[AbilityAPI] CastGuard 必须是函数', 2) end
	extra_guards[#extra_guards + 1] = guard
end

function AbilityAPI.set_cast_guard(guard)
	if guard ~= nil and type(guard) ~= 'function' then error('[AbilityAPI] CastGuard 必须是函数', 2) end
	cast_guard = guard
end

function AbilityAPI.cast_ability(unit, ability_index, release_point, release_dir, release_target)
	if not check_cast_guards(unit, ability_index) then return false end
	return package_cast_ability(unit, ability_index, release_point, release_dir, release_target)
end

local AnchorBehaviorLoaders = {
	eel_discharge = function() return require("server.ability_behaviors.eel_discharge") end,
	melee_hit = function() return require("server.ability_behaviors.melee_hit") end,
}

---把锚点单位挂到技能单位下（锚点应先 parent 到技能单位）
---@param anchorScript Script 锚点脚本单位
---@param behaviorModule string 锚点行为名（AnchorBehaviorLoaders 的键，如 "melee_hit"）
---@return boolean 是否已挂接
function AbilityAPI.attach_anchor(anchorScript, behaviorModule)
	if not anchorScript then
		return false
	end

	require("server.packages.ability_system.anchor_logic").Attach(anchorScript)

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
