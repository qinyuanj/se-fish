-- 玩家近战挥砍行为（纯 Lua 回调形态，替代 AnchorStart/AnchorEnd 锚点脚本）。
local EngineRead = require("common.host.engine_read")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.rules.game_cfg")
local BodyRead = require("server.host.body_read")
local SwingRegistry = require("server.rules.swing_registry")

local M = { services = {} }

local SwingSeq = 0

local TRIGGER_BOX_PREFAB_ID = 57450
local HIT_SFX_LIFETIME = 1.0
local HITTABLE_UNIT_TYPES = {
	EggyUnit = true,
	HumanUnit = true,
	pet_unit = true,
	PhysicsUnit = true,
	AnimatedUnit = true,
}

local function get_position(unit)
	if not unit then return nil end
	if unit.GetPosition then return unit:GetPosition() end
	return unit.Position
end

local function get_yaw(unit)
	return (unit and unit.GetYaw) and (unit:GetYaw() or 0.0) or 0.0
end

local function safe_scale(scale, fallback)
	if not scale or scale.x <= 0.0 or scale.y <= 0.0 or scale.z <= 0.0 then return fallback end
	return scale
end

local function euler_deg_to_quat(v)
	return v and Quaternion.FromEulerAngles(math.rad(v.x), math.rad(v.y), math.rad(v.z))
		or Quaternion.FromEulerAngles(0, 0, 0)
end

local function to_vec3(v, fallback)
	if v == nil then return fallback end
	if type(v) == "table" and v.x ~= nil then
		return Vector3.New(v.x, v.y, v.z)
	end
	return v
end

local function is_hittable(unit)
	if not unit then return false end
	local fc = M.services.FishCarrier
	if fc and type(fc.resolve_carrier) == "function" and fc:resolve_carrier(unit) ~= nil then
		return true
	end
	local ut = unit.UnitType
	if ut ~= nil then
		return HITTABLE_UNIT_TYPES[ut] == true or (ut == "WorldUnit" and unit.PhysicsActive == true)
	end
	return unit.Controller ~= nil
end

local function apply_damage(target, damage, hit)
	if not damage or damage == 0.0 or not hit then return false end
	if M.services.FishCarrier:resolve_carrier(target) then
		return (M.services.Vitals:apply_hit(hit, target, damage))
	end
	local players = game:GetService("Players") ---@cast players Players?
	local target_player = players and players.GetPlayerFromCharacter and players:GetPlayerFromCharacter(target)
	if target_player then
		return (M.services.Vitals:apply_hit(hit, target_player, damage))
	end
	return false
end

local function apply_hit_power(target, power, owner)
	if not power or power == 0.0 then return end
	local owner_pos, target_pos = get_position(owner), get_position(target)
	if not owner_pos or not target_pos then return end
	local dx, dz = target_pos.x - owner_pos.x, target_pos.z - owner_pos.z
	local len = math.sqrt(dx * dx + dz * dz)
	local dir
	if len < 0.0001 then
		local yaw = get_yaw(owner)
		dir = Vector3.New(math.sin(yaw), 0.0, math.cos(yaw))
	else
		dir = Vector3.New(dx / len, 0.0, dz / len)
	end
	local force = Vector3.New(dir.x * power, power, dir.z * power)
	local ctrl = target.Controller
	if ctrl and ctrl.ApplyForce then ctrl:ApplyForce(force)
	elseif target.ApplyImpulse then target:ApplyImpulse(force)
	elseif target.ApplyForceToCenterOfMass then target:ApplyForceToCenterOfMass(force) end
end

local function load_unit_asset_by_rps(world, prefab, pos, rot, scale)
	if not world or not world.LoadUnitAssetByRPS then return nil end
	return world:LoadUnitAssetByRPS(prefab, pos, rot, scale)
end

local function create_hit_sfx(params, target)
	local prefab = params.ABILITY_ANOSTATE_HIT_SFX
	local pos = (prefab and prefab ~= "") and get_position(target) or nil
	if not pos then return end
	local scale = safe_scale(to_vec3(params.ABILITY_ANOSTATE_HIT_SFX_SCALE), Vector3.New(1, 1, 1))
	local rotation = euler_deg_to_quat(params.ABILITY_ANOSTATE_HIT_SFX_ROTATION)
	local offset = to_vec3(params.ABILITY_ANOSTATE_BULLET_HITSFXOFFSET, Vector3.New(0, 0, 0))
	local world = game:GetService("World")
	local units = load_unit_asset_by_rps(world, prefab, pos + offset, rotation, scale)
	if units and units[1] then
		local sfx = units[1]
		local timer_service = game:GetService("TimerService") ---@cast timer_service TimerService?
		if timer_service then
			timer_service:CreateTimer(1, HIT_SFX_LIFETIME, false, function()
				pcall(function() sfx:Destroy() end) -- 命中特效定时器到期时可能已先被引擎回收
			end)
		end
	end
end

local function cleanup_state(state)
	if not state or state.cleaned then return end
	state.cleaned = true
	if state.enter_conn then
		pcall(function() state.enter_conn:Disconnect() end) -- 触发器或信号可能已先卸载
		state.enter_conn = nil
	end
	for _, field in ipairs({ "tu", "weapon_mount", "weapon_unit" }) do
		local unit = state[field]
		if unit and unit.UnitId then pcall(function() unit:Destroy() end) end -- 挥砍收尾清理临时单位，可能已随宿主销毁
		state[field] = nil
	end
end

local WEAPON_UNIT_FLAGS = { "ModelVisible", "PhysicsActive", "CanCollide", "CanTouch", "CanTrigger", "CanQuery" }

local function spawn_weapon(params, owner, swing_seq, state)
	local prefab = params.ABILITY_ANOSTATE_USE_PERFAB or ""
	if prefab == "" then return end
	local world = game:GetService("World") ---@cast world World?
	if not world then return end
	local body_scale = BodyRead.scale_of(owner)
	local raw_offset = to_vec3(params.ABILITY_ANOSTATE_OFFSET, Vector3.New(0, 0, 0))
	local scaled_offset = BodyRead.scale_offset(raw_offset, body_scale)
	local mount = world:CreateUnit("SkeletalSocketMount", {
		Name = "ToolMount_" .. tostring(owner.UnitId) .. "_" .. tostring(swing_seq),
		Parent = owner,
		SocketName = params.ABILITY_ANOSTATE_BINDSOCKET or "origin",
		SocketOffset = Vector3.New(scaled_offset.x, scaled_offset.y, scaled_offset.z),
		SocketRotation = euler_deg_to_quat(params.ABILITY_ANOSTATE_QUD),
	})
	if not mount then print("[melee_hit] WARNING: CreateUnit SkeletalSocketMount failed"); return end
	local assets = world:CreateAsset(prefab)
	if not assets or not assets[1] then
		pcall(function() mount:Destroy() end) -- 武器预设加载失败后回滚清理挂点
		print("[melee_hit] WARNING: CreateAsset failed:", prefab)
		return
	end
	local weapon_unit = assets[1] ---@cast weapon_unit BasePart
	weapon_unit.Parent = mount
	local base_scale = safe_scale(to_vec3(params.ABILITY_ANOSTATE_SCALE), Vector3.New(1, 1, 1))
	local scaled_weapon = BodyRead.scale_vec(base_scale, body_scale)
	weapon_unit.Scale = Vector3.New(scaled_weapon.x, scaled_weapon.y, scaled_weapon.z)
	for _, flag in ipairs(WEAPON_UNIT_FLAGS) do
		if weapon_unit[flag] ~= nil then weapon_unit[flag] = flag == "ModelVisible" end
	end
	state.weapon_unit = weapon_unit
	state.weapon_mount = mount
end

local function read_unit_position_safe(unit)
	if not unit then return nil end
	local ok, pos = pcall(get_position, unit) -- 引擎 userdata 已销毁或无 Position 时返回 nil
	if not ok or pos == nil then return nil end
	local x, y, z
	local ok_xyz = pcall(function() -- 兼容非常规引擎向量类型，不可索引时返回 nil
		x, y, z = pos.x, pos.y, pos.z
	end)
	if not ok_xyz or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
	if x ~= x or y ~= y or z ~= z then return nil end
	return { x = x, y = y, z = z }
end

local function read_forward_xz(owner)
	local ok, fwd = pcall(function() -- 引擎 userdata Rotation/GetForward 不可读时回退 yaw
		local rot = owner and owner.Rotation
		if rot and rot.GetForward then return rot:GetForward() end
		return nil
	end)
	if ok and fwd ~= nil then
		local fx, fz
		local ok_xz = pcall(function() -- 兼容非常规前向向量类型，不可索引时回退 yaw
			fx, fz = fwd.x, fwd.z
		end)
		if ok_xz and type(fx) == "number" and type(fz) == "number" and fx == fx and fz == fz then
			local len = math.sqrt(fx * fx + fz * fz)
			if len > 1e-4 then return fx / len, fz / len end
		end
	end
	local yaw = get_yaw(owner)
	if type(yaw) == "number" and yaw == yaw then
		return math.sin(yaw), math.cos(yaw)
	end
	return 0.0, 1.0
end

local function process_hit(hit, target)
	local state, owner = hit.state, hit.owner
	local is_self = target == owner or (owner and target and owner.UnitId and target.UnitId and owner.UnitId == target.UnitId)
	if not target or not target.UnitId or not is_hittable(target) or is_self then return end
	if state and state.weapon_unit and target == state.weapon_unit then return end
	local fc = M.services.FishCarrier
	local carrier = (fc and type(fc.resolve_carrier) == "function") and fc:resolve_carrier(target) or nil
	if carrier and hit.hit_carriers[carrier] then return end
	if hit.hit_map[target.UnitId] then return end
	hit.hit_map[target.UnitId] = true
	if carrier then
		hit.hit_carriers[carrier] = true
		if carrier.body and carrier.body.UnitId then hit.hit_map[carrier.body.UnitId] = true end
		if carrier.receiver and carrier.receiver.UnitId then hit.hit_map[carrier.receiver.UnitId] = true end
	end
	if not apply_damage(target, hit.damage, state and state.hit) then return end
	print("[melee_hit] 命中 uid=" .. tostring(hit.player and hit.player.UserId or owner.UnitId),
		"target=" .. tostring(target.UnitId), "damage=" .. tostring(hit.damage))
	apply_hit_power(target, hit.power, owner)
	create_hit_sfx(hit.params, target)
	local modifier = M.services.Modifier
	if hit.player and state and state.effect and modifier and modifier.apply_weapon_effect then
		local ok, err = pcall(modifier.apply_weapon_effect, modifier, hit.player, target, state.effect)
		if not ok then print("[melee_hit] 武器特效应用失败", tostring(err)) end
	end
end

local function has_persistent_held_weapon(owner, player)
	if not owner or not player or not player.UserId then return false end
	local mount_name = "HeldRodMount_" .. tostring(player.UserId)
	if type(owner.FindFirstChild) == "function" then
		local ok, found = EngineRead.call_method(owner, "FindFirstChild", { context = "melee_hit.FindFirstChild" }, mount_name)
		if ok and found ~= nil then return true end
	end
	if type(owner.GetChildren) == "function" then
		local ok, children = EngineRead.call_method(owner, "GetChildren", { context = "melee_hit.GetChildren" })
		if ok and type(children) == "table" then
			for _, child in ipairs(children) do
				local ok_n, cname = EngineRead.read_field(child, "Name", { context = "melee_hit.ChildName" })
				if ok_n and cname == mount_name then return true end
			end
		end
	end
	return false
end

local function official_mesh_scale_of(carrier, body)
	local fish_id = type(carrier) == "table" and carrier.fish_id or nil
	if type(fish_id) == "string" and fish_id ~= "" and FishCustomAssets.get_species_asset(fish_id) == nil then
		local species = GameCfg.Fish and GameCfg.Fish[fish_id] or nil
		if species ~= nil then
			local os = FishCustomAssets.official_mesh_scale(species)
			if type(os) == "number" and os > 0 and os < 1 then return os end
		end
	end
	if body ~= nil then
		local ok_m, mesh = pcall(function() return body.RenderMeshId end) -- 静默探测官方占位网格 ID，避免无此字段单位刷错
		if ok_m and type(mesh) == "string" and mesh ~= "" then
			local os = FishCustomAssets.OfficialFishScale and FishCustomAssets.OfficialFishScale[mesh] or nil
			if type(os) == "number" and os > 0 and os < 1 then return os end
		end
	end
	return 1.0
end

local function carrier_hit_radius(carrier)
	local body = type(carrier) == "table" and carrier.body or nil
	local raw_s, half_size = 1.0, 0.0
	if body ~= nil then
		local ok, sc = EngineRead.read_field(body, "Scale", { context = "melee_hit.Scale" })
		if ok and sc ~= nil then
			local ok_v, v = EngineRead.read_vec3(sc, { context = "melee_hit.ScaleVec" })
			if ok_v and v then
				local span_s = math.max(v.x or 0, v.z or 0)
				if span_s > 0 then raw_s = span_s end
			end
		end
		local ok_sz, sz = pcall(function() return body.Size end) -- 静默探测引擎包围尺寸，避免无 Size 属性单位刷错
		if ok_sz and sz ~= nil then
			local ok_sv, sv = EngineRead.read_vec3(sz, { context = "melee_hit.SizeVec" })
			if ok_sv and sv then
				local span = math.max(sv.x or 0, sv.z or 0)
				if span > 0 then half_size = span * 0.5 end
			end
		end
	end
	local effective_scale = math.max(1.0, raw_s / official_mesh_scale_of(carrier, body))
	return math.min(2.6, math.max(0.8, math.max(effective_scale * 0.65, half_size)))
end

local function scan_fallback_fish_hits(owner, hit)
	local fc = M.services.FishCarrier
	local carriers = fc and fc.carriers
	if type(carriers) ~= "table" then return end
	local op = read_unit_position_safe(owner)
	if not op then return end
	local fwd_x, fwd_z = read_forward_xz(owner)
	local base_range = hit.range or 2.0
	for _, carrier in pairs(carriers) do
		if type(carrier) == "table" and carrier.dead ~= true and not hit.hit_carriers[carrier] then
			local recv, body = carrier.receiver, carrier.body
			local already = (recv and recv.UnitId and hit.hit_map[recv.UnitId])
				or (body and body.UnitId and hit.hit_map[body.UnitId])
			if not already then
				local fp = read_unit_position_safe(recv) or read_unit_position_safe(body)
				if fp then
					local body_radius = carrier_hit_radius(carrier)
					local max_range = base_range + body_radius
					local max_dy = math.max(2.6, body_radius + 1.6)
					local dx, dz = fp.x - op.x, fp.z - op.z
					local dist_xz = math.sqrt(dx * dx + dz * dz)
					if dist_xz <= max_range and math.abs(fp.y - op.y) <= max_dy then
						local in_sector = dist_xz <= math.max(1.2, body_radius * 0.85)
						if not in_sector and dist_xz > 1e-4 then
							local dot = (dx / dist_xz) * fwd_x + (dz / dist_xz) * fwd_z
							in_sector = dot >= 0.0
						end
						if in_sector then
							local target = (recv and recv.UnitId) and recv or body
							if target then process_hit(hit, target) end
						end
					end
				end
			end
		end
	end
end

local REQUIRED_SERVICES = { "Vitals", "FishCarrier", "GM", "Modifier" }

function M.start(owner, params, services)
	if services then M.services = services end
	for _, name in ipairs(REQUIRED_SERVICES) do
		assert(M.services[name], "[melee_hit] 缺少行为依赖: " .. name)
	end
	if not owner or not owner.UnitId then return nil end
	params = type(params) == "table" and params or {}

	local state = {}
	SwingSeq = SwingSeq + 1
	local swing_seq = SwingSeq
	local players = game:GetService("Players") ---@cast players Players?
	local player = players and players:GetPlayerFromCharacter(owner)
	local hit_box = {
		offset = to_vec3(params.ABILITY_ANOSTATE_HITBOX_OFFSET, Vector3.New(0, 1, 0)),
		scale = safe_scale(to_vec3(params.ABILITY_ANOSTATE_HITBOX_SCALE), Vector3.New(2, 2, 2)),
		damage = params.ABILITY_ANOSTATE_BULLET_DAMAGE or 0.0,
		range = 2.0,
	}
	if player then
		local swing = SwingRegistry.take_swing(player.UserId)
		if not swing then
			print("[melee_hit] 玩家挥砍缺少服务端登记，只播表现不结算伤害 uid=" .. tostring(player.UserId))
			return nil
		end
		local range = (type(swing.range) == "number" and swing.range > 0) and swing.range or 2.0
		hit_box.offset = Vector3.New(0, 1, range / 2)
		hit_box.scale = Vector3.New(2, 2, range)
		hit_box.damage = M.services.GM:get_melee_damage(player, swing.damage)
		hit_box.range = range
		state.effect = swing.effect
	end
	state.hit = M.services.Vitals:new_hit(player or owner, "weapon")
	if not has_persistent_held_weapon(owner, player) then
		spawn_weapon(params, owner, swing_seq, state)
	end
	local anim_id = params.ABILITY_ANOSTATE_ANIMKEY or ""
	if player == nil and anim_id ~= "" and owner.Animator then
		local ok_anim, anim_err = pcall(function()
			local track = owner.Animator:LoadAnimation(anim_id)
			if track then track.FilterType = 30; track.Looped = false; track:Play(0.05, 1, 1) end
		end)
		if not ok_anim then
			print("[melee_hit] WARNING: PlayAnimation failed:", tostring(anim_id), tostring(anim_err))
		end
	end
	local owner_pos = get_position(owner)
	if not owner_pos then
		cleanup_state(state)
		return nil
	end
	local sync_facing = params.ABILITY_ANOSTATE_FACE_SYNC
	local yaw = (sync_facing == nil or sync_facing) and get_yaw(owner) or 0.0
	local c, s = math.cos(yaw), math.sin(yaw)
	local center = owner_pos + Vector3.New(
		hit_box.offset.x * c + hit_box.offset.z * s,
		hit_box.offset.y,
		-hit_box.offset.x * s + hit_box.offset.z * c
	)
	local world = game:GetService("World") ---@cast world World?
	local tu = world and world:CreateUnit("TriggerUnit", {
		PhysicsMeshId = TRIGGER_BOX_PREFAB_ID,
		Scale = hit_box.scale,
		Position = center,
		Rotation = Quaternion.FromEulerAngles(0, yaw, 0),
		Name = "MeleeHitBox_" .. tostring(owner.UnitId) .. "_" .. tostring(swing_seq),
	})
	if not tu then
		print("[melee_hit] WARNING: failed to create trigger unit")
		cleanup_state(state)
		return nil
	end
	---@cast tu TriggerUnit
	state.tu = tu
	local hit = {
		params = params,
		owner = owner,
		player = player,
		state = state,
		damage = hit_box.damage,
		range = hit_box.range,
		power = params.ABILITY_ANOSTATE_HITPOWER or 0.0,
		hit_map = {},
		hit_carriers = {},
	}
	if tu.OnTriggerEnter and type(tu.OnTriggerEnter.Connect) == "function" then
		state.enter_conn = tu.OnTriggerEnter:Connect(function(other_unit)
			process_hit(hit, other_unit)
		end)
	end
	local physics = game:GetService("PhysicsService") ---@cast physics PhysicsService?
	local units = physics and physics.GetPartsInPart and physics:GetPartsInPart(tu)
	if type(units) == "table" then
		for _, unit in ipairs(units) do process_hit(hit, unit) end
	end
	scan_fallback_fish_hits(owner, hit)
	return function()
		cleanup_state(state)
	end
end

return M
