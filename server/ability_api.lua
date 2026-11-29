local AbilityPackageAPI = require("server.packages.ability_system.api")
local AbilityAPI = { behavior_services = {} }

local packageCastAbility = AbilityPackageAPI.CastAbility
local castGuard
local extraGuards = {}
function AbilityAPI.add_cast_guard(guard)
	if type(guard) ~= 'function' then error('[AbilityAPI] CastGuard 必须是函数', 2) end
	extraGuards[#extraGuards + 1] = guard
end
function AbilityAPI.set_cast_guard(guard)
    if guard ~= nil and type(guard) ~= 'function' then error('[AbilityAPI] CastGuard 必须是函数', 2) end
    castGuard = guard
end
function AbilityAPI.cast_ability(unit, abilityIndex, releasePoint, releaseDir, releaseTarget)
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
    return packageCastAbility(unit, abilityIndex, releasePoint, releaseDir, releaseTarget)
end

local AnchorBehaviorLoaders = {
	eel_discharge = function() return require("server.ability_behaviors.eel_discharge") end,
	melee_hit = function() return require("server.ability_behaviors.melee_hit") end,
	active_cd = function() return require("server.packages.ability_system.anchors.active_cd") end,
	add_bind_diy_model = function() return require("server.packages.ability_system.anchors.add_bind_diy_model") end,
	bungee_cord = function() return require("server.packages.ability_system.anchors.bungee_cord") end,
	cast_face_target = function() return require("server.packages.ability_system.anchors.cast_face_target") end,
	caster_add_buff = function() return require("server.packages.ability_system.anchors.caster_add_buff") end,
	create_bullet_to_castangle = function() return require("server.packages.ability_system.anchors.create_bullet_to_castangle") end,
	create_landmine = function() return require("server.packages.ability_system.anchors.create_landmine") end,
	create_obstacle = function() return require("server.packages.ability_system.anchors.create_obstacle") end,
	create_teleportball = function() return require("server.packages.ability_system.anchors.create_teleportball") end,
	custom_event = function() return require("server.packages.ability_system.anchors.custom_event") end,
	destroy_ability = function() return require("server.packages.ability_system.anchors.destroy_ability") end,
	gravity_change = function() return require("server.packages.ability_system.anchors.gravity_change") end,
	play_body_animation = function() return require("server.packages.ability_system.anchors.play_body_animation") end,
	play_sfx = function() return require("server.packages.ability_system.anchors.play_sfx") end,
	play_vfx = function() return require("server.packages.ability_system.anchors.play_vfx") end,
	speed_add = function() return require("server.packages.ability_system.anchors.speed_add") end,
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
