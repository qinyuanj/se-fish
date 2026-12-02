local AbilityPackageAPI = require("server.packages.ability_system.api")
local AbilityAPI = { behavior_services = {} }

local packageCastAbility = AbilityPackageAPI.CastAbility
local castGuard
local extraGuards = {}

local function check_cast_guards(unit, abilityIndex)
	if castGuard then
		local ok, allowed = pcall(castGuard, unit, abilityIndex)
		if not ok then print('[AbilityAPI] 施法守卫失败', tostring(allowed)) end
		if not ok or allowed ~= true then return false end
	end
	for _, guard in ipairs(extraGuards) do
		local ok, allowed = pcall(guard, unit, abilityIndex)
		if not ok then print('[AbilityAPI] 追加施法守卫失败', tostring(allowed)) end
		if not ok or allowed ~= true then return false end
	end
	return true
end

-- 官方包加载即自动注册 RE 并调用 AbilityPackageAPI.CastAbility(..., true)，
-- 在不改 vendor 的前提下，于此包装该入口，强制让客户端直连请求同样走施法守卫。
if type(packageCastAbility) == "function" then
	local function guarded_package_cast(unit, abilityIndex, releasePoint, releaseDir, releaseTarget, fromClient)
		if fromClient == true and not check_cast_guards(unit, abilityIndex) then
			return false
		end
		return packageCastAbility(unit, abilityIndex, releasePoint, releaseDir, releaseTarget, fromClient)
	end
	AbilityPackageAPI.CastAbility = guarded_package_cast
end

function AbilityAPI.add_cast_guard(guard)
	if type(guard) ~= 'function' then error('[AbilityAPI] CastGuard 必须是函数', 2) end
	extraGuards[#extraGuards + 1] = guard
end

function AbilityAPI.set_cast_guard(guard)
	if guard ~= nil and type(guard) ~= 'function' then error('[AbilityAPI] CastGuard 必须是函数', 2) end
	castGuard = guard
end

function AbilityAPI.cast_ability(unit, abilityIndex, releasePoint, releaseDir, releaseTarget)
	if not check_cast_guards(unit, abilityIndex) then return false end
	return packageCastAbility(unit, abilityIndex, releasePoint, releaseDir, releaseTarget)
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
