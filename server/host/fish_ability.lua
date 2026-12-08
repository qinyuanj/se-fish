-- 活鱼技能宿主适配器：同步向纯 Lua AbilityAPI 装配/施法/回收鱼技能，零重试队列。
local GameCfg = require("common.rules.game_cfg")
local AbilityAPI = require("server.host.ability_api")

---@class FishAbilityHost
---@field SpokeHost boolean
---@field Modifier any
---@field ai any
---@field behavior_services table?
local FishAbility = { SpokeHost = true }

function FishAbility:remove_fish(fish)
	if not fish then return end
	if self.Modifier then self.Modifier:clear_target(fish) end
	local record = fish.ability_record
	if not record then return end
	record.cancelled = true
	if record.ready then
		local ok, err = pcall(AbilityAPI.stop_ability, record.receiver, record.entry.Index)
		if not ok then print("[FishAbility] 停止鱼技能失败", fish.Id, tostring(err)) end
	end
	pcall(AbilityAPI.clear_unit, record.receiver) -- 鱼体销毁时兜底清理槽位
	fish.ability_record = nil
end

function FishAbility.equip_fish(_, fish)
	if not fish then return false end
	if fish.ability_record then return true end
	local species = GameCfg.Fish[fish.fish_id]
	local entry = species and GameCfg.Ability.FishAbilities[species.Combat]
	local receiver = fish.carrier and fish.carrier.receiver
	if not entry or not receiver then return false end
	local ok = AbilityAPI.equip_slot(receiver, entry.Index, {
		behavior = entry.AnchorBehavior,
		cast_sec = entry.CastSec or 0,
		cd_sec = 0,
		params = {
			radius = entry.Radius,
			damage = entry.Damage or species.Attack,
		},
	})
	if not ok then return false end
	fish.ability_record = {
		receiver = receiver,
		entry = entry,
		species = species,
		ready = true,
		cancelled = false,
	}
	return true
end

function FishAbility:cast_fish(fish)
	local record = fish and fish.ability_record
	if not record or not record.ready or record.cancelled or not fish.carrier or fish.carrier.dead then
		return false
	end
	if self.ai and type(self.ai.can_cast) == "function" and not self.ai:can_cast(fish) then
		return false
	end
	return AbilityAPI.cast_ability(record.receiver, record.entry.Index)
end

function FishAbility:start()
	if self.behavior_services then
		AbilityAPI.behavior_services = self.behavior_services
	end
end

function FishAbility:stop()
	if self.behavior_services and AbilityAPI.behavior_services == self.behavior_services then
		AbilityAPI.behavior_services = {}
	end
	self.Modifier = nil
	self.ai = nil
	self.behavior_services = nil
end

function FishAbility.update(_, _delta_time)
	AbilityAPI.step()
end

return FishAbility
