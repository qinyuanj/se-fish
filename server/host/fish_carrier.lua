
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local Number = require("common.rules.number")
local CarryMount = require("common.rules.carry_mount")
local FishAnimation = require("server.host.fish_animation")
local Combat = require("server.host.fish_carrier_combat")

---@class FishCarrierHost
---@field RECEIVER_NAME string
---@field BODY_NAME_PREFIX string
---@field PRIME_VFX_NAME string
---@field body_seq integer
---@field DEFAULT_MAX_HEALTH number
---@field ANIM_STATE table
---@field carriers table<any, any>
---@field subscribers table<any, any>
---@field damage_publisher any
---@field damage_listener (fun(carrier: any, actual: number, hit: any))?
---@field remote any
local Mgr = {}

Mgr.RECEIVER_NAME = "FishHitReceiver"
Mgr.BODY_NAME_PREFIX = "FishCarrier"
Mgr.PRIME_VFX_NAME = "FishPrimeVfx"
Mgr.body_seq = 0

Mgr.DEFAULT_MAX_HEALTH = 100
Mgr.ANIM_STATE = FishAnimation.STATE

Mgr.carriers = {}
Mgr.subscribers = {}


local read_prop = Combat.read_prop
local is_non_empty_str = Combat.is_non_empty_str
local readPosition = Combat.read_position
local save_last_pos = Combat.save_last_pos
local body_id = Combat.body_id
local read_xyz_positive = Combat.read_xyz_positive

local function resolveMaxHealth(opts, cfg)
	return Combat.resolve_max_health(opts, cfg, Mgr.DEFAULT_MAX_HEALTH)
end

Mgr.resolve_max_health = resolveMaxHealth
Mgr.resolve_mesh = Combat.resolve_mesh
Mgr.resolve_body_unit_type = Combat.resolve_body_unit_type

local function set_unit_pos(unit, pos)
	if unit.SetPosition then unit:SetPosition(pos) else unit.Position = pos end
end

local function copy_table(src)
	local dst = {}
	for k, v in pairs(src) do dst[k] = v end
	return dst
end

local function next_body_name(fish_id)
	Mgr.body_seq = Mgr.body_seq + 1
	return Mgr.BODY_NAME_PREFIX .. "_" .. tostring(Mgr.body_seq) .. "_" .. tostring(fish_id or "unknown")
end

local function safe_destroy(unit)
	if unit == nil then return true end
	local ok = EngineRead.destroy_unit(unit, "FishCarrier.safe_destroy")
	return ok
end

local function sync_prime_vfx(carrier, pos)
	local vfx = carrier and carrier.prime_vfx
	if not vfx or not pos then return end
	local ok, err = pcall(set_unit_pos, vfx, pos)
	if not ok then
		print('[FishCarrier] 极品特效位置同步失败', body_id(carrier), tostring(err))
	end
end

local function destroy_prime_vfx(carrier)
	local vfx = carrier and carrier.prime_vfx
	if not vfx then return end
	carrier.prime_vfx = nil
	local ok, err = safe_destroy(vfx)
	if not ok then
		print('[FishCarrier] 极品特效销毁失败', body_id(carrier), tostring(err))
	end
end

local function add_no_collision(body, receiver)
	if body and receiver and body.AddNoCollisionPairWithUnit then
		EngineRead.call_method(body, "AddNoCollisionPairWithUnit", "FishCarrier.add_no_collision", receiver)
	end
end

local function syncReceiver(carrier, targetPosition)
	if carrier.ai_owns_movement then return end
	local body, receiver = carrier.body, carrier.receiver
	if not body or not receiver then return end
	local ok, pos = true, targetPosition
	if not pos then ok, pos = pcall(readPosition, body) end -- 载体已销毁或位置未就绪时跳过同步
	if not ok or not pos then return end
	save_last_pos(carrier, pos)
	pcall(set_unit_pos, receiver, pos + carrier.receiver_offset) -- 接收体已销毁时跳过同步
	sync_prime_vfx(carrier, pos)
end

local function resolve_world()
	local ok, world = EngineRead.get_service("World", "FishCarrier.resolve_world")
	return ok and world or nil
end

local function to_vec3(pos)
	if pos == nil then return nil end
	if type(pos) == 'table' and getmetatable(pos) == nil then
		return Vector3.New(pos.x, pos.y, pos.z)
	end
	return pos
end

local function resolve_create_unit(opts)
	if opts.CreateUnit then return opts.CreateUnit end
	local World = resolve_world()
	return function(kind, props) return World and World:CreateUnit(kind, props) or nil end
end

function Mgr:subscribe_died(fn)
	if type(fn) ~= "function" then return false end
	self.subscribers[#self.subscribers + 1] = fn
	return true
end

function Mgr:unsubscribe_died(fn)
	if type(fn) ~= "function" then return false end
	for i = #self.subscribers, 1, -1 do
		if self.subscribers[i] == fn then table.remove(self.subscribers, i); return true end
	end
	return false
end

function Mgr.sync_position(_self, carrier, targetPosition)
	carrier.skip_next_auto_sync = targetPosition ~= nil
	syncReceiver(carrier, targetPosition)
end

function Mgr.sync_ai_position(_self, carrier)
	if not carrier or not carrier.ai_owns_movement then return true end
	local ok, err = pcall(function()
		local p = carrier.receiver.Position
		for _, key in ipairs({ 'x', 'y', 'z' }) do
			local value = p and p[key]
			assert(Number.is_finite_number(value), '受击体坐标异常：' .. key)
		end
		local offset = carrier.receiver_offset or Vector3.New(0, 0, 0)
		local body_pos = Vector3.New(p.x - offset.x, p.y - offset.y, p.z - offset.z)
		carrier.body.Position = body_pos
		if carrier.body.BodyType == 4 then
			carrier.body.LinearVelocity = Vector3.New(0, 0, 0)
		end
		sync_prime_vfx(carrier, body_pos)
	end)
	if not ok then
		carrier.ai_owns_movement = false
		print('[FishCarrier] operation=SyncAiPosition', body_id(carrier), tostring(err))
	end
	return ok
end

function Mgr:record_health(carrier) return Combat.record_health(self, carrier) end
function Mgr:notify_died(carrier) return Combat.notify_died(self, carrier) end
function Mgr:resolve_carrier(target) return Combat.resolve_carrier(self, target) end

function Mgr:attach(body, opts)
	opts = opts or {}
	local createUnit = resolve_create_unit(opts)
	if not body or not createUnit then return nil end
	local pos = readPosition(body) or Vector3.New(0, 0, 0)
	local max_health = resolveMaxHealth(opts)
	local world = resolve_world()
	local receiver_props = {
		Name = Mgr.RECEIVER_NAME .. "_" .. tostring(body.UnitId),
		Position = pos + (opts.receiver_offset or Vector3.New(0, 0, 0)),
		EnableController = true,
		Visible = false,
	}
	if world ~= nil then receiver_props.Parent = world end
	local receiver = createUnit("EggyUnit", receiver_props)
	if not receiver then
		print("[FishCarrier] 受击体创建失败: " .. tostring(body.UnitId))
		return nil
	end
	local controller = receiver.Controller
	if not controller then
		safe_destroy(receiver)
		print("[FishCarrier] 受击体缺少 Controller: " .. tostring(body.UnitId))
		return nil
	end
	-- 先写 MaxHealth 再写 Health（避免多重赋值右向左写入触发引擎按默认 100 钳位）
	controller.MaxHealth = max_health
	controller.Health = max_health
	local carrier = {
		body = body, receiver = receiver, Controller = controller,
		MaxHealth = max_health, Health = max_health,
		fish_id = opts.fish_id, Player = opts.Player,
		receiver_offset = opts.receiver_offset or Vector3.New(0, 0, 0),
		last_position = { x = pos.x, y = pos.y, z = pos.z }, dead = false,
	}
	carrier.health_conn = controller.HealthChanged:Connect(function()
		Mgr:record_health(carrier)
		if carrier.Health <= 0 then Mgr:notify_died(carrier) end
	end)
	carrier.died_conn = controller.Died:Connect(function() Mgr:notify_died(carrier) end)
	add_no_collision(body, receiver)
	if FishCustomAssets.should_attach_prime_vfx(opts.fish_id, GameCfg.Fish) then
		local ok_s, bs = pcall(function() return body.Scale end) -- 销毁态安全读取
		local sx, sy, sz = read_xyz_positive(ok_s and bs or nil)
		local vfx_scale = FishCustomAssets.resolve_prime_vfx_scale("live", sx, sy, sz)
		local vfx_props = FishCustomAssets.build_prime_vfx_props(
			Mgr.PRIME_VFX_NAME .. "_" .. tostring(body.UnitId), pos, vfx_scale)
		vfx_props.Scale = to_vec3(vfx_props.Scale)
		local vfx_ok, vfx = pcall(createUnit, "EffectUnit", vfx_props)
		if vfx_ok and vfx then carrier.prime_vfx = vfx
		elseif not vfx_ok then print("[FishCarrier] 极品特效创建失败: " .. tostring(body.UnitId), tostring(vfx)) end
	end
	FishAnimation.register(carrier, opts.fish_id, opts.now)
	self.carriers[body.UnitId] = carrier
	return carrier
end

function Mgr:spawn(opts)
	opts = opts or {}
	local createUnit = resolve_create_unit(opts)
	if not createUnit then return nil, "no-world" end
	local mesh = Combat.resolve_mesh(opts)
	if not mesh then return nil, "no-mesh" end
	local cfg = GameCfg.FishCarrier or {}
	local entry = FishCustomAssets.get_species_asset(opts.fish_id)
	local spawn_scale
	if opts.Scale ~= nil then
		spawn_scale = Combat.apply_calibration_scale(opts.Scale, entry)
	elseif opts.fish_id ~= nil then
		local species = GameCfg.Fish[opts.fish_id] or opts.fish_id
		local sx, sy, sz = FishCustomAssets.resolve_live_scale(species, opts.mult)
		spawn_scale = Vector3.New(sx, sy, sz)
	end
	local values = {
		Name = next_body_name(opts.fish_id),
		Position = to_vec3(opts.Position) or Vector3.New(0, 0, 0),
		Rotation = Combat.apply_calibration_yaw(opts.Rotation or Quaternion.FromEulerAngles(0, 0, 0), FishCustomAssets.calibration_yaw(entry)),
		Scale = spawn_scale,
		RenderMeshId = mesh,
		BodyType = opts.BodyType or 4,
		PhysicsActive = true,
		Liftable = true,
		Mass = opts.Mass or 10,
		GravityEnabled = opts.GravityEnabled == nil or opts.GravityEnabled ~= false,
		PhysicsMeshId = opts.PhysicsMeshId or (is_non_empty_str(cfg.PhysicsMeshId) and cfg.PhysicsMeshId or nil),
		LinearDamping = opts.LinearDamping,
		AngularDamping = opts.AngularDamping,
	}
	if not FishCustomAssets.is_custom_mesh(mesh) then
		local species = GameCfg.Fish[opts.fish_id]
		---@cast species { VisualColor?: { [1]: number, [2]: number, [3]: number, [4]: number } }?
		local tint = species and species.VisualColor
		if tint then values.ModelColor1 = Color.New(tint[1], tint[2], tint[3], tint[4]) end
	end
	local unit_type = Combat.resolve_body_unit_type(opts.fish_id)
	local body = createUnit(unit_type, values)
	if not body then return nil, "body-create-failed" end
	local carrier = self:attach(body, opts)
	if not carrier then
		safe_destroy(body)
		return nil, "receiver-create-failed"
	end
	carrier.body_spec = { unit_type = unit_type, values = copy_table(values), create_unit = createUnit }
	return carrier
end

function Mgr:replace_body(carrier, position, overrides)
	local spec = type(carrier) == 'table' and carrier.body_spec or nil
	if type(spec) ~= 'table' or type(spec.create_unit) ~= 'function' or type(spec.values) ~= 'table' then
		return nil
	end
	local old_body = carrier.body
	local new_pos = to_vec3(position) or readPosition(old_body) or Vector3.New(0, 0, 0)
	local new_values = copy_table(spec.values)
	local old_rot = read_prop(old_body, 'Rotation')
	if old_rot ~= nil then new_values.Rotation = old_rot end
	new_values.Name = next_body_name(carrier.fish_id)
	new_values.Position, new_values.BodyType = new_pos, 2
	new_values.GravityEnabled, new_values.PhysicsActive, new_values.Liftable = false, true, false
	new_values.Parent = resolve_world()
	if type(overrides) == 'table' then
		for k, v in pairs(overrides) do new_values[k] = v end
	end
	local ok, new_body = pcall(spec.create_unit, spec.unit_type, new_values)
	if not ok or not new_body then
		print('[FishCarrier] 替换干净鱼体失败', carrier.fish_id, tostring(new_body))
		return nil
	end
	local old_id = read_prop(old_body, 'UnitId')
	if old_id ~= nil then self.carriers[old_id] = nil end
	carrier.body = new_body
	local new_id = read_prop(new_body, 'UnitId')
	if new_id ~= nil then self.carriers[new_id] = carrier end
	add_no_collision(new_body, carrier.receiver)
	if FishAnimation.rebind then
		local ok_rebind, err_rebind = pcall(FishAnimation.rebind, carrier)
		if not ok_rebind then print('[FishCarrier] 换体后重绑动画失败', carrier.fish_id, tostring(err_rebind)) end
	end
	if old_body and old_body ~= new_body then safe_destroy(old_body) end
	local synced_pos = readPosition(new_body) or new_pos
	save_last_pos(carrier, synced_pos)
	sync_prime_vfx(carrier, synced_pos)
	return new_body
end

function Mgr:damage(carrier, damage, hit) return Combat.damage(self, carrier, damage, hit) end

function Mgr.set_anim_state(_self, carrier, state, now) return FishAnimation.set_state(carrier, state, now) end
function Mgr.trigger_attack_anim(_self, carrier, now) return FishAnimation.trigger_attack(carrier, now) end
function Mgr.update_animation(_self, carrier, now, dt) return FishAnimation.update(carrier, now, dt) end

function Mgr:despawn(carrier)
	if not carrier then return end
	FishAnimation.cleanup(carrier)
	destroy_prime_vfx(carrier)
	if carrier.health_conn then carrier.health_conn:Disconnect() end
	if carrier.died_conn then carrier.died_conn:Disconnect() end
	local uid = body_id(carrier)
	if uid then self.carriers[uid] = nil end
	safe_destroy(carrier.receiver)
	safe_destroy(carrier.body)
	carrier.body, carrier.receiver, carrier.Controller = nil, nil, nil
end

function Mgr.attach_to_socket(world, unit, host, socketName, offset, rotation)
	if not host then return { Ok = false, Error = 'no-host' } end
	if not is_non_empty_str(socketName) then return { Ok = false, Error = 'no-socket' } end
	world = world or resolve_world()
	---@type { x: number, y: number, z: number }
	local pos = CarryMount.safe_offset(offset or { x = 0, y = 0, z = 0 }, 0, 0).Offset
	local options = {
		Name = 'CarryMount_' .. tostring(host.Name or 'host'),
		Parent = host,
		SocketName = socketName,
		SocketOffset = Vector3.New(pos.x, pos.y, pos.z),
	}
	if rotation ~= nil then options.SocketRotation = rotation end
	local ok, mount = pcall(world.CreateUnit, world, 'SkeletalSocketMount', options)
	if not ok or not mount then
		print('[FishCarrier] 挂点创建失败', tostring(mount))
		return { Ok = false, Error = tostring(mount) }
	end
	if unit ~= nil then
		local mounted, parentErr = pcall(function() unit.Parent = mount end)
		if not mounted then
			safe_destroy(mount)
			print('[FishCarrier] 挂点挂载失败', tostring(parentErr))
			return { Ok = false, Error = tostring(parentErr) }
		end
	end
	return { Ok = true, mount = mount, Offset = pos }
end

function Mgr.detach_from_socket(mount)
	if not mount then return false end
	local ok = pcall(function()
		if mount.Parent then mount.Parent = nil end
		mount:Destroy()
	end)
	if not ok then print('[FishCarrier] 挂点销毁失败') end
	return ok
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

local function horizontal_span(v)
	return math.max(v.x or 0, v.z or 0)
end

--- 活鱼载体的水平命中包络半径（含官方占位网格逆缩放补偿与真实 Size 兜底），近战与枪械共用。
---@param carrier any
---@return number
function Mgr.hit_radius(carrier)
	local body = type(carrier) == "table" and carrier.body or nil
	local raw_s, half_size = 1.0, 0.0
	if body ~= nil then
		local ok, sc = EngineRead.read_field(body, "Scale", { context = "FishCarrier.hit_radius.Scale" })
		if ok and sc ~= nil then
			local ok_v, v = EngineRead.read_vec3(sc, { context = "FishCarrier.hit_radius.ScaleVec" })
			if ok_v and v and horizontal_span(v) > 0 then raw_s = horizontal_span(v) end
		end
		local ok_sz, sz = pcall(function() return body.Size end) -- 静默探测引擎包围尺寸，避免无 Size 属性单位刷错
		if ok_sz and sz ~= nil then
			local ok_sv, sv = EngineRead.read_vec3(sz, { context = "FishCarrier.hit_radius.SizeVec" })
			if ok_sv and sv and horizontal_span(sv) > 0 then half_size = horizontal_span(sv) * 0.5 end
		end
	end
	local effective_scale = math.max(1.0, raw_s / official_mesh_scale_of(carrier, body))
	return math.min(2.6, math.max(0.8, math.max(effective_scale * 0.65, half_size)))
end

function Mgr.start(_self) end
function Mgr.on_player_added(_self, _player) end
function Mgr.on_player_removing(_self, _player) end

function Mgr:update(_deltaTime)
	for _, carrier in pairs(self.carriers) do
		if carrier.skip_next_auto_sync then carrier.skip_next_auto_sync = nil
		else syncReceiver(carrier) end
	end
end

return Mgr
