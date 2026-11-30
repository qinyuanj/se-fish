
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local DamageNotice = require("common.damage_notice")
local CarryMount = require("common.carry_mount")

---@class FishCarrierHost
---@field RECEIVER_NAME string
---@field BODY_NAME_PREFIX string
---@field body_seq integer
---@field DEFAULT_MAX_HEALTH number
---@field carriers table<any, any>
---@field subscribers table<any, any>
---@field damage_publisher any
---@field damage_listener (fun(carrier: any, actual: number, hit: any))?
local Mgr = {}

Mgr.RECEIVER_NAME = "FishHitReceiver"
Mgr.BODY_NAME_PREFIX = "FishCarrier"
Mgr.body_seq = 0

Mgr.DEFAULT_MAX_HEALTH = 100

Mgr.carriers = {}
Mgr.subscribers = {}


local function isPositiveNumber(v)
	return Number.is_finite_number(v) and v > 0
end

local function resolveMaxHealth(opts, cfg)
	cfg = cfg or GameCfg.FishCarrier or {}
	local v = opts and opts.MaxHealth
	if v == nil then
		v = cfg.MaxHealth
	end
	if not isPositiveNumber(v) then
		return Mgr.DEFAULT_MAX_HEALTH
	end
	return v
end

-- 非空字符串判定：nil 与非字符串都算未配置。
local function is_identity_string(value)
	return type(value) == 'string' and value ~= ''
end

-- 模型号回落到官方资产 URI。
local function mesh_from_id(id)
	return "official://mesh/" .. tostring(id)
end

local function resolveMesh(opts, cfg)
	opts = opts or {}
	cfg = cfg or GameCfg.FishCarrier or {}
	if is_identity_string(opts.RenderMeshId) then
		return opts.RenderMeshId
	end
	if is_identity_string(cfg.RenderMeshId) then
		return cfg.RenderMeshId
	end
	local id = opts.model_id or cfg.model_id
	if id ~= nil and id ~= "" then
		return mesh_from_id(id)
	end
	return nil
end

Mgr.resolve_max_health = resolveMaxHealth
Mgr.resolve_mesh = resolveMesh


local function readPosition(unit)
	if not unit then
		return nil
	end
	if unit.GetPosition then
		return unit:GetPosition()
	end
	local ok, pos = pcall(function()
		return unit.Position
	end)
	if ok then
		return pos
	end
	return nil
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

function Mgr:sync_position(carrier, targetPosition)
	carrier.skip_next_auto_sync = targetPosition ~= nil
	syncReceiver(carrier, targetPosition)
end

function Mgr:sync_ai_position(carrier)
	if not carrier or not carrier.ai_owns_movement then return true end
	local ok, err = pcall(function()
		local p = carrier.receiver.Position
		for _, key in ipairs({ 'x', 'y', 'z' }) do
			local value = p and p[key]
			assert(Number.is_finite_number(value), '受击体坐标异常：' .. key)
		end
		local offset = carrier.receiver_offset or Vector3.New(0, 0, 0)
		carrier.body.Position = Vector3.New(p.x - offset.x, p.y - offset.y, p.z - offset.z)
		carrier.body.LinearVelocity = Vector3.New(0, 0, 0)
	end)
	if not ok then
		carrier.ai_owns_movement = false
		print('[FishCarrier] operation=SyncAiPosition', carrier.body and carrier.body.UnitId, tostring(err))
	end
	return ok
end

-- 读真血量：抛错、非数字、NaN 都按读不到处理。
local function read_controller_health(controller)
	local ok, health = pcall(function() return controller.Health end)
	if not ok or type(health) ~= 'number' or health ~= health then
		return nil
	end
	return health
end

-- 受伤位置：优先当前体位置，读不到退到最近一次同步位置。
local function resolve_hit_position(carrier)
	if carrier.body ~= nil then
		local ok, current = pcall(readPosition, carrier.body)
		if ok and current ~= nil then
			return current
		end
	end
	return carrier.last_position
end

-- 伤害通知：按真血量差广播，body 高度用于飘字。
local function publish_health_notice(publisher, carrier, previous, health, position)
	local heightOk, size = pcall(function() return carrier.body.Size end)
	local height = heightOk and size and size.y
	local payload = DamageNotice.from_health(carrier.body.UnitId, previous, health, position,
		nil, 'fish', height)
	if payload == nil then
		return
	end
	print('[FishCarrier] 实际扣血', payload.target_id, previous, health, payload.amount)
	local sent, err = pcall(publisher, payload)
	if not sent then
		print('[FishCarrier] 伤害通知失败', carrier.body.UnitId, tostring(err))
	end
end

-- 掉血上报：有上次血量且确实掉血才发通知；缺位置只记日志。
local function report_health_drop(mgr, carrier, previous, health, position)
	if not (carrier.body and carrier.body.UnitId and previous and health < previous) then
		return
	end
	if position == nil then
		print('[FishCarrier] 实际扣血缺少受伤位置', carrier.body.UnitId, previous, health)
		return
	end
	publish_health_notice(mgr.damage_publisher or DamageNotice.publish, carrier, previous, health, position)
end

-- 实测（M18 台账 §11.3）：致命那一下引擎**只发 `Died`、不发 `HealthChanged`**，所以两条都要接。
-- 通知前把 Controller 的真血量同步回记录：致命一击时 Died 早于 HealthChanged，
-- 订阅者若读 carrier.Health 会看到上一档的值（实测读到 25 而不是 0）。
function Mgr:record_health(carrier)
	if not carrier or carrier.dead or not carrier.Controller then return end
	local health = read_controller_health(carrier.Controller)
	if health == nil then return end
	local previous = carrier.Health
	local position = resolve_hit_position(carrier)
	carrier.Health = health
	if position then carrier.last_position = { x = position.x, y = position.y, z = position.z } end
	report_health_drop(self, carrier, previous, health, position)
end

function Mgr:notify_died(carrier)
	if not carrier or carrier.dead then
		return
	end
	self:record_health(carrier)
	carrier.dead = true
	if carrier.Controller then
		local ok, health = pcall(function()
			return carrier.Controller.Health
		end)
		if ok and type(health) == "number" then
			carrier.Health = health
		end
	end
	for _, fn in ipairs(self.subscribers) do
		pcall(fn, carrier)
	end
end

function Mgr:resolve_carrier(target)
    if not target then return nil end
    for _, carrier in pairs(self.carriers) do
        if target == carrier or target == carrier.body or target == carrier.receiver
            or target.carrier == carrier then
            return carrier
        end
    end
end

-- 受击体：与鱼本体同名的受击点。EggyUnit + EnableController 是引擎里唯一「脚本能建、
-- 又带 Controller」的单位类型（WorldUnit 挂不上 Controller，#32 的根因）。
local function create_receiver(body, createUnit, opts, pos, max_health)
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
		pcall(function()
			receiver:Destroy()
		end)
		print("[FishCarrier] 受击体没有 Controller，伤害接口不成立: " .. tostring(body.UnitId))
		return nil
	end
	controller.MaxHealth = max_health
	controller.Health = max_health
	return receiver, controller
end

-- 载体账本：Health 由 record_health 同步成真血量。
local function build_carrier(body, receiver, controller, opts, pos, max_health)
	return {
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
end

-- 血量事件：致命一击只发 Died，故两条都接。
local function wire_health_events(carrier)
	local controller = carrier.Controller
	carrier.health_conn = controller.HealthChanged:Connect(function()
		Mgr:record_health(carrier)
		if carrier.Health <= 0 then
			Mgr:notify_died(carrier)
		end
	end)
	carrier.died_conn = controller.Died:Connect(function()
		Mgr:notify_died(carrier)
	end)
end

-- 受击体与本体互不碰撞，否则挥砍推挤会把鱼弹开。
local function disable_collision_pair(body, receiver)
	if body.AddNoCollisionPairWithUnit then
		pcall(body.AddNoCollisionPairWithUnit, body, receiver)
	end
end

function Mgr:attach(body, opts)
	opts = opts or {}
	local createUnit = resolve_create_unit(opts)
	if not body or not createUnit then
		return nil
	end
	local pos = readPosition(body) or Vector3.New(0, 0, 0)
	local max_health = resolveMaxHealth(opts)
	local receiver, controller = create_receiver(body, createUnit, opts, pos, max_health)
	if receiver == nil then
		return nil
	end
	local carrier = build_carrier(body, receiver, controller, opts, pos, max_health)
	wire_health_events(carrier)
	disable_collision_pair(body, receiver)
	self.carriers[body.UnitId] = carrier
	return carrier
end

-- 位置归一化：{x,y,z} 表升成 Vector3。
local function normalize_position(position)
	if type(position) == 'table' and getmetatable(position) == nil then
		return Vector3.New(position.x, position.y, position.z)
	end
	return position
end

-- 鱼种外观色：未登记的鱼种返回 nil。
local function fish_tint(opts)
	---@type table<string, any>?
	local species = GameCfg.Fish[opts.fish_id]
	return species and species.VisualColor
end

local function apply_fish_tint(values, tint)
	if tint then
		values.ModelColor1 = Color.New(tint[1], tint[2], tint[3], tint[4])
	end
end

-- 物理覆盖：显式字段优先，缺省回落配置表。
local function apply_physics_overrides(values, opts, cfg)
	if opts.PhysicsMeshId then
		values.PhysicsMeshId = opts.PhysicsMeshId
	elseif is_identity_string(cfg.PhysicsMeshId) then
		values.PhysicsMeshId = cfg.PhysicsMeshId
	end
	if opts.LinearDamping then
		values.LinearDamping = opts.LinearDamping
	end
	if opts.AngularDamping then
		values.AngularDamping = opts.AngularDamping
	end
end

-- 自增序号拼进单位名，便于日志排查。
local function body_name(fish_id)
	Mgr.body_seq = Mgr.body_seq + 1
	return Mgr.BODY_NAME_PREFIX .. "_" .. tostring(Mgr.body_seq) .. "_" .. tostring(fish_id or "unknown")
end

local function build_unit_values(opts, mesh, position)
	local values = {
		Name = body_name(opts.fish_id),
		Position = position or Vector3.New(0, 0, 0),
		Rotation = opts.Rotation or Quaternion.FromEulerAngles(0, 0, 0),
		RenderMeshId = mesh,
		BodyType = opts.BodyType or 4,
		PhysicsActive = true,
		Liftable = true,
		Mass = opts.Mass or 10,
		GravityEnabled = opts.GravityEnabled,
	}
	if values.GravityEnabled == nil then
		values.GravityEnabled = true
	end
	return values
end

---建一条鱼载体：鱼本体（WorldUnit + 官方鱼模型）+ 伤害接口
---@param opts Table { Position, Rotation, fish_id, MaxHealth, RenderMeshId, PhysicsMeshId, model_id, Mass, BodyType, GravityEnabled, LinearDamping, AngularDamping, receiver_offset, Player }
---@return Table? carrier, string? 失败原因
function Mgr:spawn(opts)
	opts = opts or {}
	local createUnit = resolve_create_unit(opts)
	if not createUnit then
		return nil, "no-world"
	end
	local mesh = resolveMesh(opts)
	if not mesh then
		return nil, "no-mesh"
	end
	local values = build_unit_values(opts, mesh, normalize_position(opts.Position))
	apply_fish_tint(values, fish_tint(opts))
	apply_physics_overrides(values, opts, GameCfg.FishCarrier or {})
	local body = createUnit("WorldUnit", values)
	if not body then
		return nil, "body-create-failed"
	end
	local carrier = self:attach(body, opts)
	if not carrier then
		pcall(function()
			body:Destroy()
		end)
		return nil, "receiver-create-failed"
	end
	return carrier
end

---单点造成的伤害；业务调用必须带 MgrVitals 颁发的命中身份
-- 命中身份校验：必须带 MgrVitals 颁发的 id，否则视为越权直伤。
local function is_valid_hit(hit)
	return type(hit) == 'table' and type(hit.id) == 'number'
end

local function is_damage_target(carrier, hit)
	if carrier == nil or carrier.dead or carrier.Controller == nil then
		return false
	end
	return is_valid_hit(hit)
end

-- 扣血：TakeDamage 抛错只记日志，不让异常穿到挥砍链路。
local function apply_damage(carrier, damage)
	local ok, err = pcall(function() carrier.Controller:TakeDamage(damage) end)
	if ok then
		return true
	end
	print('[FishCarrier] 受击扣血失败', carrier.body and carrier.body.UnitId, tostring(err))
	return false
end

-- 有效伤害通知：监听方抛错只记日志。
local function notify_actual_damage(mgr, carrier, actual, hit)
	if not mgr.damage_listener then
		return
	end
	local notified, notifyErr = pcall(mgr.damage_listener, carrier, actual, hit)
	if not notified then
		print('[FishCarrier] 有效伤害通知失败', carrier.body and carrier.body.UnitId, tostring(notifyErr))
	end
end

function Mgr:Damage(carrier, damage, hit)
	if not is_damage_target(carrier, hit) or not isPositiveNumber(damage) then
		return false
	end
	local before = read_controller_health(carrier.Controller)
	if before == nil then return false end
	if not apply_damage(carrier, damage) then return false end
	self:record_health(carrier)
	local after = read_controller_health(carrier.Controller)
	if after == nil or after >= before then return false end
	if after <= 0 then self:notify_died(carrier) end
	local actual = before - after
	notify_actual_damage(self, carrier, actual, hit)
	return true, actual
end

function Mgr:despawn(carrier)
	if not carrier then
		return
	end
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

-- 挂点参数校验：宿主与骨骼挂点名是硬前提。
---@return string? err 校验失败原因；nil 表示通过
local function validate_socket_args(host, socketName)
	if not host then
		return 'no-host'
	end
	if type(socketName) ~= 'string' or socketName == '' then
		return 'no-socket'
	end
	return nil
end

-- 挂点选项：只在显式给旋转时才写 SocketRotation。
local function socket_mount_options(host, socketName, pos, rotation)
	local options = {
		Name = 'CarryMount_' .. tostring(host.Name or 'host'),
		Parent = host,
		SocketName = socketName,
		SocketOffset = Vector3.New(pos.x, pos.y, pos.z),
	}
	if rotation ~= nil then
		options.SocketRotation = rotation
	end
	return options
end

local function create_socket_mount(world, host, socketName, pos, rotation)
	local ok, mount = pcall(world.CreateUnit, world, 'SkeletalSocketMount',
		socket_mount_options(host, socketName, pos, rotation))
	if not ok or not mount then
		print('[FishCarrier] 挂点创建失败', tostring(mount))
		return nil, tostring(mount)
	end
	return mount
end

-- 挂载：失败要连挂点一起销毁，避免留下空挂点。
local function mount_unit(unit, mount)
	if unit == nil then
		return true
	end
	local ok, err = pcall(function() unit.Parent = mount end)
	if ok then
		return true
	end
	pcall(function() mount:Destroy() end)
	print('[FishCarrier] 挂点挂载失败', tostring(err))
	return false, tostring(err)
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
	local invalid = validate_socket_args(host, socketName)
	if invalid ~= nil then
		return { Ok = false, Error = invalid }
	end
	world = world or game:GetService('World')
	---@type { x: number, y: number, z: number }
	local pos = CarryMount.safe_offset(offset or { x = 0, y = 0, z = 0 }, 0, 0).Offset
	local mount, mountErr = create_socket_mount(world, host, socketName, pos, rotation)
	if mount == nil then
		return { Ok = false, Error = mountErr }
	end
	local mounted, parentErr = mount_unit(unit, mount)
	if not mounted then
		return { Ok = false, Error = parentErr }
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

function Mgr:start()
end

function Mgr:on_player_added(_player)
end

function Mgr:on_player_removing(_player)
end

function Mgr:update(_deltaTime)
	for _, carrier in pairs(self.carriers) do
		if carrier.skip_next_auto_sync then carrier.skip_next_auto_sync = nil
		else syncReceiver(carrier) end
	end
end

return Mgr
