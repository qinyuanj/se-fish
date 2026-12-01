
local GameCfg = require("common.game_cfg")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local Number = require("common.number")
local DamageNotice = require("common.damage_notice")
local CarryMount = require("common.carry_mount")
local FishAnimation = require("server.host.fish_animation")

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
local Mgr = {}

Mgr.RECEIVER_NAME = "FishHitReceiver"
Mgr.BODY_NAME_PREFIX = "FishCarrier"
Mgr.PRIME_VFX_NAME = "FishPrimeVfx"
Mgr.body_seq = 0

Mgr.DEFAULT_MAX_HEALTH = 100
Mgr.ANIM_STATE = FishAnimation.STATE

Mgr.carriers = {}
Mgr.subscribers = {}


local function read_prop(obj, key)
	if obj == nil then return nil end
	local ok, val = pcall(function() return obj[key] end)
	return ok and val or nil
end

local function isPositiveNumber(v)
	return Number.is_finite_number(v) and v > 0
end

local function resolveMaxHealth(opts, cfg)
	cfg = cfg or GameCfg.FishCarrier or {}
	local v = opts and opts.MaxHealth
	if v == nil then v = cfg.MaxHealth end
	return isPositiveNumber(v) and v or Mgr.DEFAULT_MAX_HEALTH
end

local function is_non_empty_str(value)
	return type(value) == 'string' and value ~= ''
end

local function resolveMesh(opts, cfg)
	opts = opts or {}
	cfg = cfg or GameCfg.FishCarrier or {}
	if is_non_empty_str(opts.RenderMeshId) then return FishCustomAssets.resolve_mesh(opts.RenderMeshId) end
	if is_non_empty_str(cfg.RenderMeshId) then return FishCustomAssets.resolve_mesh(cfg.RenderMeshId) end
	local id = opts.model_id or cfg.model_id
	if id ~= nil and id ~= "" then return FishCustomAssets.resolve_mesh(id) end
	local species = opts.fish_id and GameCfg.Fish[opts.fish_id] or nil
	if species then return FishCustomAssets.resolve_mesh(species) end
	return nil
end

--- 有骨骼动画的 A/B 组（31 种）使用单层 AnimatedUnit，C 组与官方占位使用 WorldUnit（ADR-0030）。
---@param fish_id string?
---@return 'AnimatedUnit'|'WorldUnit'
local function resolve_body_unit_type(fish_id)
	local entry = FishCustomAssets.get_species_asset(fish_id)
	if entry and (entry.AnimGroup == 'A' or entry.AnimGroup == 'B') then
		return 'AnimatedUnit'
	end
	return 'WorldUnit'
end

Mgr.resolve_max_health = resolveMaxHealth
Mgr.resolve_mesh = resolveMesh
Mgr.resolve_body_unit_type = resolve_body_unit_type


local function readPosition(unit)
	if not unit then return nil end
	if unit.GetPosition then return unit:GetPosition() end
	return read_prop(unit, "Position")
end

local function sync_prime_vfx(carrier, pos)
	local vfx = carrier and carrier.prime_vfx
	if not vfx or not pos then
		return
	end
	-- SE 引擎中 EffectUnit 不设 Parent，每帧主动同步世界坐标（#435 实机探针结论）
	local ok, err = pcall(function()
		if vfx.SetPosition then
			vfx:SetPosition(pos)
		else
			vfx.Position = pos
		end
	end)
	if not ok then
		print('[FishCarrier] 极品特效位置同步失败', carrier.body and carrier.body.UnitId, tostring(err))
	end
end

local function destroy_prime_vfx(carrier)
	local vfx = carrier and carrier.prime_vfx
	if not vfx then
		return
	end
	carrier.prime_vfx = nil
	local ok, err = pcall(function()
		if vfx.Destroy then
			vfx:Destroy()
		end
	end)
	if not ok then
		print('[FishCarrier] 极品特效销毁失败', carrier.body and carrier.body.UnitId, tostring(err))
	end
end

local function apply_calibration_scale(base_scale, cal_scale)
	local sx, sy, sz
	if type(cal_scale) == 'table' then
		sx = isPositiveNumber(cal_scale.x) and cal_scale.x or 1
		sy = isPositiveNumber(cal_scale.y) and cal_scale.y or 1
		sz = isPositiveNumber(cal_scale.z) and cal_scale.z or 1
	elseif isPositiveNumber(cal_scale) then
		sx, sy, sz = cal_scale, cal_scale, cal_scale
	else
		return base_scale
	end
	local bx, by, bz = 1, 1, 1
	if base_scale ~= nil then
		local ok, read_scale = pcall(function()
			return { x = base_scale.x, y = base_scale.y, z = base_scale.z }
		end)
		if ok and type(read_scale) == 'table' then
			if isPositiveNumber(read_scale.x) then bx = read_scale.x end
			if isPositiveNumber(read_scale.y) then by = read_scale.y end
			if isPositiveNumber(read_scale.z) then bz = read_scale.z end
		end
	end
	return Vector3.New(bx * sx, by * sy, bz * sz)
end

local function apply_calibration_yaw(base_rot, yaw_offset_deg)
	if not Number.is_finite_number(yaw_offset_deg) or yaw_offset_deg == 0 then
		return base_rot
	end
	local delta = Quaternion.FromEulerAngles(0, math.rad(yaw_offset_deg), 0)
	if base_rot == nil then
		return delta
	end
	local ok, composed = pcall(function() return base_rot * delta end)
	if ok and composed ~= nil then
		return composed
	end
	print('[FishCarrier] 活体鱼 Calibration.YawOffset 旋转合成失败', tostring(yaw_offset_deg), tostring(composed))
	return base_rot
end

local function syncReceiver(carrier, targetPosition)
	if carrier.ai_owns_movement then return end
	local body = carrier.body
	local receiver = carrier.receiver
	if not body or not receiver then
		return
	end
	local ok, pos = true, targetPosition
	if not pos then ok, pos = pcall(readPosition, body) end
	if not ok or not pos then
		return
	end
	carrier.last_position = { x = pos.x, y = pos.y, z = pos.z }
	pcall(function()
		if receiver.SetPosition then
			receiver:SetPosition(pos + carrier.receiver_offset)
		else
			receiver.Position = pos + carrier.receiver_offset
		end
	end)
	sync_prime_vfx(carrier, pos)
end

-- 建单位函数：可注入 opts.CreateUnit，缺省走 World 服务（无宿主 game 时为 nil）。
local function resolve_create_unit(opts)
	if opts.CreateUnit then
		return opts.CreateUnit
	end
	local game_service = rawget(_G, "game")
	local World = game_service ~= nil and game_service:GetService("World") or nil
	return function(kind, props)
		return World and World:CreateUnit(kind, props) or nil
	end
end

function Mgr:subscribe_died(fn)
	if type(fn) ~= "function" then
		return false
	end
	self.subscribers[#self.subscribers + 1] = fn
	return true
end

function Mgr:unsubscribe_died(fn)
	if type(fn) ~= "function" then
		return false
	end
	for i = #self.subscribers, 1, -1 do
		if self.subscribers[i] == fn then
			table.remove(self.subscribers, i)
			return true
		end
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
		carrier.body.LinearVelocity = Vector3.New(0, 0, 0)
		sync_prime_vfx(carrier, body_pos)
	end)
	if not ok then
		carrier.ai_owns_movement = false
		print('[FishCarrier] operation=SyncAiPosition', carrier.body and carrier.body.UnitId, tostring(err))
	end
	return ok
end

-- 读真血量：抛错、非数字、NaN 都按读不到处理。
local function read_controller_health(controller)
	local health = read_prop(controller, 'Health')
	return (type(health) == 'number' and health == health) and health or nil
end

function Mgr:record_health(carrier)
	if not carrier or carrier.dead or not carrier.Controller then return end
	local health = read_controller_health(carrier.Controller)
	if health == nil then return end
	local previous = carrier.Health
	local position
	if carrier.body ~= nil then
		local ok, current = pcall(readPosition, carrier.body)
		if ok and current ~= nil then position = current end
	end
	position = position or carrier.last_position
	carrier.Health = health
	if position then carrier.last_position = { x = position.x, y = position.y, z = position.z } end
	if not (carrier.body and carrier.body.UnitId and previous and health < previous) then return end
	if position == nil then
		print('[FishCarrier] 实际扣血缺少受伤位置', carrier.body.UnitId, previous, health)
		return
	end
	local heightOk, size = pcall(function() return carrier.body.Size end)
	local payload = DamageNotice.from_health(carrier.body.UnitId, previous, health, position,
		nil, 'fish', heightOk and size and size.y)
	if payload == nil then return end
	print('[FishCarrier] 实际扣血', payload.target_id, previous, health, payload.amount)
	local sent, err = pcall(self.damage_publisher or DamageNotice.publish, payload)
	if not sent then print('[FishCarrier] 伤害通知失败', carrier.body.UnitId, tostring(err)) end
end

function Mgr:notify_died(carrier)
	if not carrier or carrier.dead then return end
	self:record_health(carrier)
	carrier.dead = true
	local health = read_controller_health(carrier.Controller)
	if health ~= nil then carrier.Health = health end
	for _, fn in ipairs(self.subscribers) do
		pcall(fn, carrier)
	end
end

local function unit_in_chain(unit, nodes, uids)
	if unit == nil then return false end
	if nodes[unit] then return true end
	local uid = read_prop(unit, "UnitId")
	return uid ~= nil and uids[uid] == true
end

function Mgr:resolve_carrier(target)
	if not target then return nil end
	local linked = type(target) == "table" and rawget(target, "carrier") or nil
	local nodes, uids, cur = {}, {}, target
	for _ = 1, 6 do
		if cur == nil then break end
		nodes[cur] = true
		local uid = read_prop(cur, "UnitId")
		if uid ~= nil then uids[uid] = true end
		local parent = read_prop(cur, "Parent")
		if parent == nil or parent == cur then break end
		cur = parent
	end
	for _, carrier in pairs(self.carriers) do
		if target == carrier or linked == carrier
			or unit_in_chain(carrier.body, nodes, uids)
			or unit_in_chain(carrier.receiver, nodes, uids) then
			return carrier
		end
	end
	return nil
end

function Mgr:attach(body, opts)
	opts = opts or {}
	local createUnit = resolve_create_unit(opts)
	if not body or not createUnit then return nil end
	local pos = readPosition(body) or Vector3.New(0, 0, 0)
	local max_health = resolveMaxHealth(opts)
	local receiver = createUnit("EggyUnit", {
		Name = Mgr.RECEIVER_NAME .. "_" .. tostring(body.UnitId),
		Parent = body,
		Position = pos + (opts.receiver_offset or Vector3.New(0, 0, 0)),
		EnableController = true,
		Visible = false,
	})
	if not receiver then
		print("[FishCarrier] 受击体创建失败，这条鱼不会被挥砍扣血: " .. tostring(body.UnitId))
		return nil
	end
	local controller = receiver.Controller
	if not controller then
		pcall(function() receiver:Destroy() end)
		print("[FishCarrier] 受击体没有 Controller，伤害接口不成立: " .. tostring(body.UnitId))
		return nil
	end
	controller.MaxHealth = max_health
	controller.Health = max_health
	local carrier = {
		body = body,
		receiver = receiver,
		Controller = controller,
		MaxHealth = max_health,
		Health = max_health,
		fish_id = opts.fish_id,
		Player = opts.Player,
		receiver_offset = opts.receiver_offset or Vector3.New(0, 0, 0),
		last_position = { x = pos.x, y = pos.y, z = pos.z },
		dead = false,
	}
	carrier.health_conn = controller.HealthChanged:Connect(function()
		Mgr:record_health(carrier)
		if carrier.Health <= 0 then Mgr:notify_died(carrier) end
	end)
	carrier.died_conn = controller.Died:Connect(function() Mgr:notify_died(carrier) end)
	if body.AddNoCollisionPairWithUnit then
		pcall(body.AddNoCollisionPairWithUnit, body, receiver)
	end
	if FishCustomAssets.should_attach_prime_vfx(opts.fish_id, GameCfg.Fish) then
		local vfx_props = FishCustomAssets.build_prime_vfx_props(
			Mgr.PRIME_VFX_NAME .. "_" .. tostring(body.UnitId),
			pos,
			FishCustomAssets.PrimeVfx.LiveScale
		)
		local vs = vfx_props.Scale
		vfx_props.Scale = Vector3.New(vs.x, vs.y, vs.z)
		local vfx_ok, vfx = pcall(createUnit, "EffectUnit", vfx_props)
		if vfx_ok and vfx then
			carrier.prime_vfx = vfx
		elseif not vfx_ok then
			print("[FishCarrier] 极品金色特效创建失败，已降级: " .. tostring(body.UnitId), tostring(vfx))
		end
	end
	FishAnimation.register(carrier, opts.fish_id, opts.now)
	self.carriers[body.UnitId] = carrier
	return carrier
end

---建一条鱼载体：鱼本体（A/B 组为 AnimatedUnit，其余为 WorldUnit）+ 伤害接口
---@param opts Table { Position, Rotation, fish_id, MaxHealth, RenderMeshId, PhysicsMeshId, model_id, Mass, BodyType, GravityEnabled, LinearDamping, AngularDamping, receiver_offset, Player, now }
---@return Table? carrier, string? 失败原因
function Mgr:spawn(opts)
	opts = opts or {}
	local createUnit = resolve_create_unit(opts)
	if not createUnit then return nil, "no-world" end
	local mesh = resolveMesh(opts)
	if not mesh then return nil, "no-mesh" end
	local pos = opts.Position
	if type(pos) == 'table' and getmetatable(pos) == nil then
		pos = Vector3.New(pos.x, pos.y, pos.z)
	end
	Mgr.body_seq = Mgr.body_seq + 1
	local cfg = GameCfg.FishCarrier or {}
	local entry = FishCustomAssets.get_species_asset(opts.fish_id)
	local cal = entry and entry.Calibration
	local initial_rot = apply_calibration_yaw(
		opts.Rotation or Quaternion.FromEulerAngles(0, 0, 0),
		cal and cal.YawOffset or nil
	)
	local values = {
		Name = Mgr.BODY_NAME_PREFIX .. "_" .. tostring(Mgr.body_seq) .. "_" .. tostring(opts.fish_id or "unknown"),
		Position = pos or Vector3.New(0, 0, 0),
		Rotation = initial_rot,
		Scale = apply_calibration_scale(opts.Scale, cal and cal.Scale or nil),
		RenderMeshId = mesh,
		BodyType = opts.BodyType or 4,
		PhysicsActive = true,
		Liftable = true,
		Mass = opts.Mass or 10,
		GravityEnabled = opts.GravityEnabled ~= false,
		PhysicsMeshId = opts.PhysicsMeshId or (is_non_empty_str(cfg.PhysicsMeshId) and cfg.PhysicsMeshId or nil),
		LinearDamping = opts.LinearDamping,
		AngularDamping = opts.AngularDamping,
	}
	if opts.GravityEnabled == nil then values.GravityEnabled = true end
	if not FishCustomAssets.is_custom_mesh(mesh) then
		local species = GameCfg.Fish[opts.fish_id]
		---@cast species { VisualColor?: { [1]: number, [2]: number, [3]: number, [4]: number } }?
		local tint = species and species.VisualColor
		if tint then values.ModelColor1 = Color.New(tint[1], tint[2], tint[3], tint[4]) end
	end
	local body = createUnit(resolve_body_unit_type(opts.fish_id), values)
	if not body then return nil, "body-create-failed" end
	local carrier = self:attach(body, opts)
	if not carrier then
		pcall(function() body:Destroy() end)
		return nil, "receiver-create-failed"
	end
	return carrier
end

---单点造成的伤害；业务调用必须带 MgrVitals 颁发的命中身份
function Mgr:damage(carrier, damage, hit)
	if carrier == nil or carrier.dead or carrier.Controller == nil
		or type(hit) ~= 'table' or type(hit.id) ~= 'number' or not isPositiveNumber(damage) then
		return false
	end
	local before = read_controller_health(carrier.Controller)
	if before == nil then return false end
	local ok, err = pcall(function() carrier.Controller:TakeDamage(damage) end)
	if not ok then
		print('[FishCarrier] 受击扣血失败', carrier.body and carrier.body.UnitId, tostring(err))
		return false
	end
	self:record_health(carrier)
	local after = read_controller_health(carrier.Controller)
	if after == nil or after >= before then return false end
	if after <= 0 then self:notify_died(carrier) end
	local actual = before - after
	if self.damage_listener then
		local notified, notifyErr = pcall(self.damage_listener, carrier, actual, hit)
		if not notified then
			print('[FishCarrier] 有效伤害通知失败', carrier.body and carrier.body.UnitId, tostring(notifyErr))
		end
	end
	return true, actual
end

function Mgr.set_anim_state(_self, carrier, state, now)
	return FishAnimation.set_state(carrier, state, now)
end

function Mgr.trigger_attack_anim(_self, carrier, now)
	return FishAnimation.trigger_attack(carrier, now)
end

function Mgr.update_animation(_self, carrier, now, dt)
	return FishAnimation.update(carrier, now, dt)
end

function Mgr:despawn(carrier)
	if not carrier then
		return
	end
	FishAnimation.cleanup(carrier)
	destroy_prime_vfx(carrier)
	if carrier.health_conn then
		carrier.health_conn:Disconnect()
	end
	if carrier.died_conn then
		carrier.died_conn:Disconnect()
	end
	if carrier.body and carrier.body.UnitId then
		self.carriers[carrier.body.UnitId] = nil
	end
	pcall(function()
		if carrier.receiver then
			carrier.receiver:Destroy()
		end
	end)
	pcall(function()
		if carrier.body then
			carrier.body:Destroy()
		end
	end)
	carrier.body = nil
	carrier.receiver = nil
	carrier.Controller = nil
end

---挂点附着的落地接口：在宿主下建 SkeletalSocketMount。
---@param world any World 服务（业务侧注入，便于测试与复用）
---@param unit? any 被携带的单位（nil 表示只建挂点）
---@param host any 宿主单位（挂点的 Parent）
---@param socketName string 骨骼挂点名
---@param offset? table { x, y, z } 已净化的挂点位移
---@param rotation? any Quaternion 挂点旋转（缺省不写该字段，用预设默认）
---@return { Ok: boolean, mount?: any, Offset?: { x: number, y: number, z: number }, Error?: any }
function Mgr.attach_to_socket(world, unit, host, socketName, offset, rotation)
	if not host then return { Ok = false, Error = 'no-host' } end
	if type(socketName) ~= 'string' or socketName == '' then return { Ok = false, Error = 'no-socket' } end
	world = world or game:GetService('World')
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
			pcall(function() mount:Destroy() end)
			print('[FishCarrier] 挂点挂载失败', tostring(parentErr))
			return { Ok = false, Error = tostring(parentErr) }
		end
	end
	return { Ok = true, mount = mount, Offset = pos }
end

---@return boolean
function Mgr.detach_from_socket(mount)
	if not mount then return false end
	local ok = pcall(function()
		if mount.Parent then mount.Parent = nil end
		mount:Destroy()
	end)
	if not ok then print('[FishCarrier] 挂点销毁失败') end
	return ok
end

function Mgr.start(_self)
end

function Mgr.on_player_added(_self, _player)
end

function Mgr.on_player_removing(_self, _player)
end

function Mgr:update(_deltaTime)
	for _, carrier in pairs(self.carriers) do
		if carrier.skip_next_auto_sync then carrier.skip_next_auto_sync = nil
		else syncReceiver(carrier) end
	end
end

return Mgr
