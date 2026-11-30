
local World = game:GetService("World") ---@cast World World?

local GameCfg = require("common.game_cfg")
local AbilityAPI = require("server.ability_api")
local AbilityPackageAPI = require("server.packages.ability_system.api")

---@class FishAbilityHost
---@field SpokeHost boolean
---@field pending_fish_cleanup table<any, any>
---@field pending_fish_equip table<any, any>
---@field Modifier any
---@field ai any
---@field behavior_services table?
local FishAbility = { SpokeHost = true, pending_fish_cleanup = {}, pending_fish_equip = {} }

local EQUIP_RETRY_INTERVAL = 0.1
local EQUIP_RETRY_COUNT = 50

local function create_manager(character, preset_key)
	local assets = World and World:CreateAsset(preset_key)
	local manager = assets and assets[1]
	if not manager then
		print("[FishAbility] 技能管理器预设创建失败: " .. tostring(preset_key))
		return nil
	end
	manager.Parent = character
	return manager
end

-- 锚点实例属性覆盖：预设里「已声明的属性」改不动默认值（issue #7 坑 2），
-- 关键值在挂接前直接 SetAttribute 到实例；{x,y,z} 表转成 Vector3（GameCfg 要保持纯数据可单测）。
local function set_anchor_attribute(anchor, key, value, preset_key)
	if type(value) == "table" then
		value = Vector3.New(value.x or 0, value.y or 0, value.z or 0)
	end
	local ok, err = pcall(anchor.SetAttribute, anchor, key, value)
	if ok then return true end
	print("[FishAbility] 锚点属性覆盖失败: " .. tostring(preset_key) .. " " .. tostring(key) .. " " .. tostring(err))
	return false
end

local function apply_anchor_attributes(anchor, attrs, preset_key)
	if not attrs then return end
	for key, value in pairs(attrs) do
		if not set_anchor_attribute(anchor, key, value, preset_key) then return false end
	end
	return true
end

local function create_anchor(ability_script, entry)
	local assets = World and World:CreateAsset(entry.Anchor)
	local anchor = assets and assets[1]
	if not anchor then
		print("[FishAbility] 锚点预设创建失败: " .. tostring(entry.Anchor))
		return nil
	end
	anchor.Parent = ability_script
	if apply_anchor_attributes(anchor, entry.AnchorAttributes, entry.Anchor) == false then
        anchor:Destroy()
        return nil
    end
	local ok, err = pcall(AbilityAPI.attach_anchor, anchor, entry.AnchorBehavior)
	if not ok or err ~= true then
		print("[FishAbility] 锚点挂接失败: " .. tostring(err))
        local removed, remove_error = pcall(function() anchor:Destroy() end)
        if not removed then print('[FishAbility] 回收失败锚点', tostring(remove_error)) end
        return nil
	end
	return anchor
end

function FishAbility:remove_fish(fish)
    if self.Modifier then self.Modifier:clear_target(fish) end
    self.pending_fish_equip[fish] = nil
    local record = fish.ability_record
    if not record then return end
    record.cancelled = true
    if record.ready then
        local ok, err = pcall(AbilityPackageAPI.StopAbility, record.receiver, record.entry.Index)
        if not ok then print('[FishAbility] 停止鱼技能失败', fish.Id, tostring(err)) end
    end
    local ok, err = pcall(function() record.manager:Destroy() end)
    if not ok then
        if not self.pending_fish_cleanup[fish] then
            print('[FishAbility] 回收鱼技能管理器失败，将重试', fish.Id, tostring(err))
        end
        self.pending_fish_cleanup[fish] = true
        return
    end
    self.pending_fish_cleanup[fish] = nil
    fish.ability_record = nil
end

-- 取消或记录已被换掉：从待装配队列摘掉，不再碰技能对象。
local function equip_aborted(self, fish, record)
    if record.cancelled or fish.ability_record ~= record then
        self.pending_fish_equip[fish] = nil
        return true
    end
    return false
end

-- 载体死亡：摘掉待装配并走完整回收。
local function equip_carrier_dead(self, fish)
    if not fish.carrier.dead then return false end
    self.pending_fish_equip[fish] = nil
    self:remove_fish(fish)
    return true
end

-- 冷却中：递减后仍在冷却就跳过这一帧。
local function equip_cooling(record, delta_time)
    if record.cooldown <= 0 then return false end
    record.cooldown = record.cooldown - (delta_time or 0)
    return record.cooldown > 0
end

-- 造技能锚点：属性表由技能条目与鱼种拼出，伤害缺省用鱼种攻击。
local function build_anchor(ability, record)
    local entry = record.entry
    return create_anchor(ability, {
        Anchor = entry.Anchor,
        AnchorBehavior = entry.AnchorBehavior,
        AnchorAttributes = { Duration = 0, start_time = 0, DischargeRadius = entry.Radius,
            DischargeDamage = entry.Damage or record.species.Attack },
    })
end

-- 单次装配尝试：返回 'ready'（已就绪）、'failed'（锚点没建出来）或 nil（管理器还没好，等下次）。
local function equip_attempt(self, fish, record)
    record.attempts = record.attempts + 1
    local ability = AbilityPackageAPI.AddAbility(record.receiver, record.entry.AssetId, record.entry.Index)
    if not ability then return nil end
    ability:SetAttribute('CastTime', record.entry.CastSec)
    ability:SetAttribute('CdTime', 0)
    local anchor = build_anchor(ability, record)
    if not anchor then return 'failed' end
    record.ready = true
    self.pending_fish_equip[fish] = nil
    print('[FishAbility] 电鳗技能就绪', fish.Id)
    return 'ready'
end

-- 一次装配流程：就绪即返回；锚点失败先回收鱼；否则退避到下一帧，超次即放弃。
local function equip_step(self, fish, record)
    local outcome = equip_attempt(self, fish, record)
    if outcome == 'ready' then return end
    if outcome == 'failed' then
        self.pending_fish_equip[fish] = nil
        self:remove_fish(fish)
        return
    end
    if record.attempts >= EQUIP_RETRY_COUNT then
        self.pending_fish_equip[fish] = nil
        print('[FishAbility] 电鳗技能装配超时', fish.Id)
        self:remove_fish(fish)
        return
    end
    record.cooldown = EQUIP_RETRY_INTERVAL
end

local function try_equip_fish(self, fish, record, delta_time)
    if equip_aborted(self, fish, record) then return end
    if equip_carrier_dead(self, fish) then return end
    if equip_cooling(record, delta_time) then return end
    local ok, err = pcall(equip_step, self, fish, record)
    if ok then return end
    self.pending_fish_equip[fish] = nil
    print('[FishAbility] 电鳗技能装配失败', fish.Id, tostring(err))
    self:remove_fish(fish)
end

function FishAbility:equip_fish(fish)
    if fish.ability_record then return true end
    local species = GameCfg.Fish[fish.fish_id]
    local entry = GameCfg.Ability.FishAbilities[species.Combat]
    local receiver = fish.carrier.receiver
    if not entry or not receiver then return false end
    local manager = create_manager(receiver, GameCfg.Ability.ManagerPreset)
    if not manager then return false end
    local record = {
        manager = manager,
        receiver = receiver,
        entry = entry,
        species = species,
        attempts = 0,
        cooldown = 0,
    }
    fish.ability_record = record
    self.pending_fish_equip[fish] = record
    return true
end

function FishAbility:cast_fish(fish)
    local record = fish.ability_record
    if not record or not record.ready or record.cancelled or fish.carrier.dead then return false end
    if self.ai then return self.ai:cast_fish(fish) end
    return AbilityAPI.cast_ability(record.receiver, record.entry.Index)
end

function FishAbility:start()
	if self.behavior_services then
		AbilityAPI.behavior_services = self.behavior_services
	end
end

function FishAbility:update(delta_time)
    for fish in pairs(self.pending_fish_cleanup) do self:remove_fish(fish) end
    local pending_equip = {}
    for fish, record in pairs(self.pending_fish_equip) do pending_equip[fish] = record end
    for fish, record in pairs(pending_equip) do
        if self.pending_fish_equip[fish] == record then
            try_equip_fish(self, fish, record, delta_time)
        end
    end
end

return FishAbility
