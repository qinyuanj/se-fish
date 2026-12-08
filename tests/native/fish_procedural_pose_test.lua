-- #442：C 组 16 种无动画自定义鱼与精英帝王蟹（fish23Elite）程序姿态行为测试。
-- 仅测试 L4 宿主适配与玩法树集成行为，零引擎依赖、零生产测试接缝。
local FishCustomAssets = require('common.cfg.fish_custom_assets')
local SpokeClock = require('common.rules.spoke_clock')
local MgrFishCarrier = require('server.host.fish_carrier')
local FishAnimation = require('server.host.fish_animation')
local FishProceduralPose = require('server.host.fish_procedural_pose')
local Fish = require('server.gameplay.fish')
local CrabBehaviors = require('server.gameplay.fish.behaviors.crab')

local function new_signal()
	local slots = {}
	local signal = {}
	function signal:Connect(fn)
		slots[#slots + 1] = fn
		return {
			Disconnect = function()
				for i, f in ipairs(slots) do
					if f == fn then slots[i] = nil end
				end
			end,
		}
	end
	function signal:Fire(...)
		for _, fn in ipairs(slots) do fn(...) end
	end
	return signal
end

local function new_vec3(x, y, z)
	return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, {
		__add = function(a, b) return new_vec3(a.x + b.x, a.y + b.y, a.z + b.z) end,
	})
end

-- 支持 ZXY 欧拉角与四元数乘法的真实数学替身（用于验证基准朝向合成与多帧零漂移）
local QuatMeta
local function make_math_quat(x, y, z, w, rx, ry, rz)
	local q = {
		x = x,
		y = y,
		z = z,
		w = w,
		Pitch = rx,
		Yaw = ry,
		Roll = rz,
	}
	function q:GetForward() return new_vec3(0, 0, 1) end
	function q:GetPitch() return self.Pitch end
	function q:GetYaw() return self.Yaw end
	function q:GetRoll() return self.Roll end
	return setmetatable(q, QuatMeta)
end

local function quat_from_euler_zxy(rx, ry, rz)
	rx, ry, rz = rx or 0, ry or 0, rz or 0
	local hx, hy, hz = rx * 0.5, ry * 0.5, rz * 0.5
	local cx, sx = math.cos(hx), math.sin(hx)
	local cy, sy = math.cos(hy), math.sin(hy)
	local cz, sz = math.cos(hz), math.sin(hz)
	local qx = cy * sx * cz + sy * cx * sz
	local qy = sy * cx * cz - cy * sx * sz
	local qz = cy * cx * sz - sy * sx * cz
	local qw = cy * cx * cz + sy * sx * sz
	return make_math_quat(qx, qy, qz, qw, rx, ry, rz)
end

local function quat_to_euler_zxy(x, y, z, w)
	-- 从单位四元数提取 ZXY 欧拉角 (pitch=X, yaw=Y, roll=Z)
	local sin_x = 2 * (w * x - y * z)
	sin_x = math.max(-1, math.min(1, sin_x))
	local rx = math.asin(sin_x)
	local ry = math.atan(2 * (w * y + x * z), 1 - 2 * (x * x + y * y))
	local rz = math.atan(2 * (w * z + x * y), 1 - 2 * (x * x + z * z))
	return rx, ry, rz
end

QuatMeta = {
	__mul = function(a, b)
		local nx = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y
		local ny = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x
		local nz = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
		local nw = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
		local rx, ry, rz = quat_to_euler_zxy(nx, ny, nz, nw)
		return make_math_quat(nx, ny, nz, nw, rx, ry, rz)
	end,
}

local function new_fake_world()
	local next_id = 800
	local world = { Created = {} }
	function world:CreateUnit(unit_type, values)
		values = values or {}
		next_id = next_id + 1
		local unit = {
			UnitId = next_id,
			UnitType = unit_type,
			Name = values.Name,
			Parent = values.Parent,
			Position = values.Position or new_vec3(0, 0, 0),
			Rotation = values.Rotation,
			BodyType = values.BodyType,
			PhysicsActive = values.PhysicsActive,
			Liftable = values.Liftable,
			LinearVelocity = new_vec3(0, 0, 0),
			AngularVelocity = new_vec3(0, 0, 0),
			AnimCalls = {},
			OnLiftedBegin = new_signal(),
			OnLiftedEnd = new_signal(),
		}
		for key, value in pairs(values) do
			if unit[key] == nil then unit[key] = value end
		end
		unit.SetPosition = function(_, pos) unit.Position = pos end
		unit.Destroy = function() unit.Destroyed = true end
		unit.AddNoCollisionPairWithUnit = function() end
		unit.PlayAnimation = function(_, clip, anim_opts)
			unit.AnimCalls[#unit.AnimCalls + 1] = { clip = clip, opts = anim_opts }
		end
		if values.EnableController then
			local health_changed = new_signal()
			local died = new_signal()
			unit.Controller = {
				Health = 100,
				MaxHealth = 100,
				HealthChanged = health_changed,
				Died = died,
				TakeDamage = function(self, damage)
					self.Health = math.max(0, self.Health - damage)
					health_changed:Fire(self.Health)
					if self.Health <= 0 then died:Fire() end
				end,
			}
		end
		world.Created[#world.Created + 1] = unit
		return unit
	end
	return world
end

local function with_fake_engine(world, fn, quat_override)
	local saved = {
		game = rawget(_G, 'game'),
		Vector3 = rawget(_G, 'Vector3'),
		Quaternion = rawget(_G, 'Quaternion'),
		Color = rawget(_G, 'Color'),
	}
	rawset(_G, 'game', {
		GetService = function(_, name)
			if name == 'World' then return world end
			return nil
		end,
	})
	rawset(_G, 'Vector3', { New = function(x, y, z) return new_vec3(x, y, z) end })
	if quat_override == 'none' then
		rawset(_G, 'Quaternion', nil)
	elseif type(quat_override) == 'table' then
		rawset(_G, 'Quaternion', quat_override)
	else
		rawset(_G, 'Quaternion', {
			FromEulerAngles = quat_from_euler_zxy,
			New = function(x, y, z, w)
				local rx, ry, rz = quat_to_euler_zxy(x, y, z, w)
				return make_math_quat(x, y, z, w, rx, ry, rz)
			end,
		})
	end
	rawset(_G, 'Color', { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end })
	local results = { pcall(fn) }
	for key, value in pairs(saved) do rawset(_G, key, value) end
	if not results[1] then error(results[2]) end
	return table.unpack(results, 2)
end

local function reset_hosts()
	MgrFishCarrier.carriers = {}
	MgrFishCarrier.subscribers = {}
	FishAnimation.records = {}
end

local function approx(a, b, eps)
	return math.abs(a - b) <= (eps or 1e-3)
end

describe('FishProceduralPose (#442)', function()
	before_each(function()
		reset_hosts()
	end)

	after_each(function()
		reset_hosts()
	end)

	describe('C 组 16 种无动画鱼默认绑定与覆盖', function()
		it('C 组全部 16 种鱼均受程序姿态驱动且不调 PlayAnimation', function()
			local world = new_fake_world()
			local c_entries = {}
			for _, entry in pairs(FishCustomAssets.Entries) do
				if entry.AnimGroup == 'C' then
					c_entries[#c_entries + 1] = entry
				end
			end
			assert.are.equal(16, #c_entries)

			with_fake_engine(world, function()
				for _, entry in ipairs(c_entries) do
					for _, species_id in ipairs(entry.SpeciesIds) do
						local base_rot = quat_from_euler_zxy(0, 0.4, 0)
						local carrier = MgrFishCarrier:spawn({
							fish_id = species_id,
							Position = new_vec3(3, 1, 5),
							Rotation = base_rot,
							now = 0,
						})
						assert.is_not_nil(carrier, '创建失败: ' .. species_id)
						assert.are.equal('WorldUnit', carrier.body.UnitType)

						-- idle 态维持基准朝向
						MgrFishCarrier:update_animation(carrier, 0.1, 0.1)
						assert.is_true(approx(0, carrier.body.Rotation.Pitch))
						assert.is_true(approx(0.4, carrier.body.Rotation.Yaw))
						assert.is_true(approx(0, carrier.body.Rotation.Roll))

						-- move 态在非零相位产生清晰偏转
						MgrFishCarrier:set_anim_state(carrier, 'move', 0.2)
						local quarter_sec = 0.25 / (species_id == 'fish23Elite'
							and FishProceduralPose.CONFIG.CRAB_SWAY_HZ
							or FishProceduralPose.CONFIG.SWAY_HZ)
						MgrFishCarrier:update_animation(carrier, 0.2 + quarter_sec, quarter_sec)
						assert.is_true(math.abs(carrier.body.Rotation.Roll) > 0.05,
							species_id .. ' move 应产生清晰侧摇偏转')

						-- 切回 idle 复原基准朝向且不调用 PlayAnimation
						MgrFishCarrier:set_anim_state(carrier, 'idle', 0.6)
						assert.is_true(approx(0, carrier.body.Rotation.Pitch))
						assert.is_true(approx(0.4, carrier.body.Rotation.Yaw))
						assert.is_true(approx(0, carrier.body.Rotation.Roll))
						assert.are.equal(0, #carrier.body.AnimCalls)

						MgrFishCarrier:despawn(carrier)
					end
				end
			end)
		end)
	end)

	describe('普通与极品 C 组鱼节律摇摆、零位移与防漂移', function()
		it('move 态呈现正负交替的轻微节律左右摇摆，Position/BodyType 零变化，多帧后切回 idle 零累积漂移', function()
			local world = new_fake_world()
			with_fake_engine(world, function()
				local init_pos = new_vec3(10, 2, -4)
				local base_yaw = 0.75
				local carrier = MgrFishCarrier:spawn({
					fish_id = 'rareBostonLobster',
					Position = init_pos,
					Rotation = quat_from_euler_zxy(0, base_yaw, 0),
					now = 0,
				})
				local body = carrier.body
				local orig_body_type = body.BodyType

				MgrFishCarrier:set_anim_state(carrier, 'move', 0)
				local min_roll, max_roll = 0, 0
				local now = 0
				for _ = 1, 120 do
					now = now + 0.05
					MgrFishCarrier:update_animation(carrier, now, 0.05)
					min_roll = math.min(min_roll, body.Rotation.Roll)
					max_roll = math.max(max_roll, body.Rotation.Roll)
					-- 全程零位移与物理状态改动
					assert.are.equal(10, body.Position.x)
					assert.are.equal(2, body.Position.y)
					assert.are.equal(-4, body.Position.z)
					assert.are.equal(orig_body_type, body.BodyType)
				end
				assert.is_true(max_roll > 0.15, '应出现正向摇摆峰值')
				assert.is_true(min_roll < -0.15, '应出现负向摇摆峰值')

				-- 120 帧后切回 idle，必须精确复原基准朝向，无累积漂移
				MgrFishCarrier:set_anim_state(carrier, 'idle', now + 0.05)
				assert.is_true(approx(0, body.Rotation.Pitch))
				assert.is_true(approx(base_yaw, body.Rotation.Yaw))
				assert.is_true(approx(0, body.Rotation.Roll))
				MgrFishCarrier:despawn(carrier)
			end)
		end)

		it('外部改写水平 yaw 后同步刷新基准朝向，不锁死前进方向', function()
			local world = new_fake_world()
			with_fake_engine(world, function()
				local carrier = MgrFishCarrier:spawn({
					fish_id = 'shrimp',
					Position = new_vec3(0, 1, 0),
					Rotation = quat_from_euler_zxy(0, 0.2, 0),
					now = 0,
				})
				local body = carrier.body
				MgrFishCarrier:set_anim_state(carrier, 'move', 0)
				MgrFishCarrier:update_animation(carrier, 0.1, 0.1)

				-- 外部移动逻辑将前进朝向转向 yaw = 1.5
				body.Rotation = quat_from_euler_zxy(0, 1.5, 0)
				MgrFishCarrier:update_animation(carrier, 0.15, 0.05)
				-- 切回 idle 后应复原到新朝向 1.5，而非被锁回旧朝向 0.2
				MgrFishCarrier:set_anim_state(carrier, 'idle', 0.2)
				assert.is_true(approx(1.5, body.Rotation.Yaw))
				assert.is_true(approx(0, body.Rotation.Roll))
				MgrFishCarrier:despawn(carrier)
			end)
		end)

		it('Fish 集成：待举(await_lift)静止、举起(held)挣扎摇摆、放下(escaping)移动摇摆、移除后停止更新', function()
			local world = new_fake_world()
			local clock = SpokeClock.new(10.0)
			local tree = Fish.new({ clock = clock })
			tree.World = world
			tree.CreateUnit = function(kind, props) return world:CreateUnit(kind, props) end

			local player = {
				UserId = 101,
				Character = {
					Position = new_vec3(0, 1, 0),
					Rotation = quat_from_euler_zxy(0, 0, 0),
					Controller = { Health = 100, Lift = function() end },
				},
			}
			tree.players = function() return { player } end

			with_fake_engine(world, function()
				local fish = tree:spawn_landed(player, { fishId = 'shrimp', mult = 1 }, new_vec3(2, 1, 2))
				assert.is_not_nil(fish)
				local body = fish.carrier.body
				assert.are.equal('WorldUnit', body.UnitType)

				-- await_lift 待举期间保持稳态零偏转
				clock:step(0.1)
				assert.is_true(approx(0, body.Rotation.Roll))
				assert.is_true(approx(0, body.Rotation.Yaw))

				-- 举起（held）期间驱动挣扎节律摇摆
				tree:on_lifted(fish, player.Character)
				assert.are.equal(tree.State.held, fish.State)
				clock:step(0.1)
				assert.is_true(math.abs(body.Rotation.Roll) > 0.1, '举鱼挣扎期间应出现清晰摇摆')

				-- 放下进入 escaping 继续摇摆
				assert.is_true(tree:release(fish, 'drop'))
				assert.are.equal(tree.State.escaping, fish.State)
				clock:step(0.1)
				assert.is_true(math.abs(body.Rotation.Roll) > 0.1, '逃脱期间应保持节律摇摆')

				-- 移除后清理状态并停止姿态更新
				tree:remove(fish)
				local frozen_rot = body.Rotation
				clock:step(0.2)
				assert.are.equal(frozen_rot, body.Rotation)
				assert.is_nil(FishAnimation.records[fish.carrier])
			end)
		end)
	end)

	describe('精英帝王蟹 fish23Elite 三态（idle / attack / stun）与 crab.lua 集成', function()
		it('attack 触发明显前倾俯仰脉冲并平滑回落，stun 呈现清晰侧倾并打断攻击，退出后复原常态', function()
			local world = new_fake_world()
			with_fake_engine(world, function()
				local carrier = MgrFishCarrier:spawn({
					fish_id = 'fish23Elite',
					Position = new_vec3(5, 1, 5),
					Rotation = quat_from_euler_zxy(0, 0, 0),
					now = 0,
				})
				local body = carrier.body

				-- 1) idle 稳态零偏转
				MgrFishCarrier:set_anim_state(carrier, 'idle', 0)
				MgrFishCarrier:update_animation(carrier, 0.1, 0.1)
				assert.is_true(approx(0, body.Rotation.Pitch))
				assert.is_true(approx(0, body.Rotation.Roll))

				-- 2) attack 前倾冲刺脉冲：起手即有前倾，中段达峰值，结束后回落 idle 基准
				assert.is_true(MgrFishCarrier:trigger_attack_anim(carrier, 1.0))
				local start_pitch = body.Rotation.Pitch
				assert.is_true(start_pitch > 0.05, '攻击起手应呈现前倾俯仰')

				local half_dur = FishProceduralPose.CONFIG.CRAB_ATTACK_DURATION_SEC * 0.5
				MgrFishCarrier:update_animation(carrier, 1.0 + half_dur, half_dur)
				local peak_pitch = body.Rotation.Pitch
				assert.is_true(peak_pitch > start_pitch and peak_pitch > 0.35, '脉冲中段应达到明显前倾峰值')
				assert.is_true(approx(0, body.Rotation.Roll))

				MgrFishCarrier:update_animation(carrier, 1.0 + FishProceduralPose.CONFIG.CRAB_ATTACK_DURATION_SEC + 0.05, 0.3)
				assert.is_true(approx(0, body.Rotation.Pitch), '攻击脉冲结束后应回落至 idle 基准姿态')
				assert.is_true(approx(0, body.Rotation.Roll))

				-- 3) 攻击中被 stun 立即打断，呈现清晰可辨的侧倾姿态（显著 roll，pitch 归零）
				assert.is_true(MgrFishCarrier:trigger_attack_anim(carrier, 2.0))
				MgrFishCarrier:update_animation(carrier, 2.15, 0.15)
				assert.is_true(body.Rotation.Pitch > 0.3)

				MgrFishCarrier:set_anim_state(carrier, 'stun', 2.2)
				assert.is_true(approx(0, body.Rotation.Pitch))
				assert.is_true(body.Rotation.Roll > 0.7, '眩晕应呈现显著侧倾')

				-- 眩晕持续多帧不漂移
				for i = 1, 20 do
					MgrFishCarrier:update_animation(carrier, 2.2 + i * 0.05, 0.05)
				end
				assert.is_true(approx(FishProceduralPose.CONFIG.CRAB_STUN_ROLL_RAD, body.Rotation.Roll, 1e-2))
				assert.is_true(approx(0, body.Rotation.Pitch))

				-- 4) 退出眩晕切回 idle 复原常态基准姿态
				MgrFishCarrier:set_anim_state(carrier, 'idle', 4.0)
				assert.is_true(approx(0, body.Rotation.Pitch))
				assert.is_true(approx(0, body.Rotation.Roll))
				assert.are.equal(5, body.Position.x)
				assert.are.equal(1, body.Position.y)
				assert.are.equal(5, body.Position.z)

				MgrFishCarrier:despawn(carrier)
			end)
		end)

		it('crab.lua 乱刺多段出刺期间每段均通过 trigger_attack_anim 触发脉冲', function()
			local trigger_times = {}
			local fake_mgr = {
				State = { Combat = 'combat' },
				is_target_valid = function() return true, new_vec3(1, 0, 0) end,
				hit = function() end,
				end_move = function(_, fish) fish.Move = nil end,
				trigger_attack_anim = function(_, _, now) trigger_times[#trigger_times + 1] = now end,
			}
			local fish = {
				fish_id = 'fish23Elite',
				State = 'combat',
				facing = { x = 1, z = 0 },
				carrier = { body = { LinearVelocity = new_vec3(0, 0, 0) } },
				Move = { Name = 'jab', Target = { UserId = 1 }, at = 10.0, strike_at = 12.0 },
			}
			local params = {
				BiteRange = 4,
				HeadHalfAngleDeg = 90,
				JabsPerSide = 2,
				JabStepSec = 0.2,
				JabDamage = 10,
			}
			with_fake_engine(new_fake_world(), function()
				-- 推进多段乱刺（含重复帧不应重复触发同一段）
				CrabBehaviors.kingCrab.step(fake_mgr, fish, 10.6, new_vec3(0, 0, 0), params)
				CrabBehaviors.kingCrab.step(fake_mgr, fish, 10.65, new_vec3(0, 0, 0), params)
				CrabBehaviors.kingCrab.step(fake_mgr, fish, 10.85, new_vec3(0, 0, 0), params)
				CrabBehaviors.kingCrab.step(fake_mgr, fish, 11.1, new_vec3(0, 0, 0), params)
			end)
			assert.is_true(#trigger_times >= 2, '多段乱刺应随新段位持续触发攻击语义脉冲')
		end)
	end)

	describe('活体鱼 Calibration.Scale / YawOffset 消费、容错与清理', function()
		it('配置 Calibration.Scale 与 Calibration.YawOffset 时活体鱼 spawn 生效，未配置时与原值一致', function()
			local world = new_fake_world()
			local entry = assert(FishCustomAssets.get_species_asset('tilapia'))
			local saved_cal = entry.Calibration
			local ok, err = pcall(function()
				with_fake_engine(world, function()
					-- 1. 未配置 Calibration 且未传 opts.Scale 时，按 FishCustomAssets.resolve_live_scale 赋予活体默认缩放，Rotation 与传入一致
					entry.Calibration = nil
					local base_rot = quat_from_euler_zxy(0, 0.3, 0)
					local c_plain = MgrFishCarrier:spawn({
						fish_id = 'tilapia',
						Position = new_vec3(0, 1, 0),
						Rotation = base_rot,
						now = 0,
					})
					assert.is_not_nil(c_plain)
					assert.is_not_nil(c_plain.body.Scale)
					assert.is_true(approx(FishCustomAssets.Scale.LiveScale, c_plain.body.Scale.x))
					assert.is_true(approx(FishCustomAssets.Scale.LiveScale, c_plain.body.Scale.y))
					assert.is_true(approx(FishCustomAssets.Scale.LiveScale, c_plain.body.Scale.z))
					assert.is_true(approx(0.3, c_plain.body.Rotation:GetYaw()))
					MgrFishCarrier:despawn(c_plain)

					-- 2. 配置标量 Calibration.Scale 与 YawOffset（90 度）且未传 opts.Scale 时在活体默认缩放上叠乘并叠加偏航
					entry.Calibration = { Scale = 1.5, YawOffset = 90 }
					local c_scalar = MgrFishCarrier:spawn({
						fish_id = 'tilapia',
						Position = new_vec3(0, 1, 0),
						Rotation = quat_from_euler_zxy(0, 0.2, 0),
						now = 0,
					})
					assert.is_not_nil(c_scalar)
					local expected_scalar = FishCustomAssets.Scale.LiveScale * 1.5
					assert.is_true(approx(expected_scalar, c_scalar.body.Scale.x))
					assert.is_true(approx(expected_scalar, c_scalar.body.Scale.y))
					assert.is_true(approx(expected_scalar, c_scalar.body.Scale.z))
					assert.is_true(approx(0.2 + math.rad(90), c_scalar.body.Rotation:GetYaw(), 1e-2))
					MgrFishCarrier:despawn(c_scalar)

					-- 3. 配置三轴表 Calibration.Scale 且传入 opts.Scale 时逐分量相乘
					entry.Calibration = { Scale = { x = 2, y = 0.5, z = 1.5 }, YawOffset = -45 }
					local c_vec = MgrFishCarrier:spawn({
						fish_id = 'tilapia',
						Position = new_vec3(0, 1, 0),
						Scale = new_vec3(2, 4, 2),
						Rotation = quat_from_euler_zxy(0, 0, 0),
						now = 0,
					})
					assert.is_not_nil(c_vec)
					assert.is_true(approx(4, c_vec.body.Scale.x))
					assert.is_true(approx(2, c_vec.body.Scale.y))
					assert.is_true(approx(3, c_vec.body.Scale.z))
					assert.is_true(approx(math.rad(-45), c_vec.body.Rotation:GetYaw(), 1e-2))
					MgrFishCarrier:despawn(c_vec)
				end)
			end)
			entry.Calibration = saved_cal
			if not ok then error(err) end
		end)

		it('缺失 Quaternion、body 缺失/已销毁或 Rotation 读写抛错时静默降级绝不抛异常', function()
			local world = new_fake_world()
			-- 无全局 Quaternion
			with_fake_engine(world, function()
				local carrier = { body = { Position = new_vec3(0, 0, 0) } }
				FishAnimation.register(carrier, 'shrimp', 0)
				assert.has_no.errors(function()
					FishAnimation.set_state(carrier, 'move', 0.1)
					FishAnimation.update(carrier, 0.2, 0.1)
					FishAnimation.cleanup(carrier)
				end)
			end, 'none')

			-- body 缺失、已销毁、Rotation 抛错
			with_fake_engine(world, function()
				local broken_body = setmetatable({}, {
					__index = function(_, key)
						if key == 'Rotation' then error('rotation read failed') end
						return nil
					end,
					__newindex = function(_, key)
						if key == 'Rotation' then error('rotation write failed') end
					end,
				})
				local carriers = {
					{ body = nil },
					{ body = { Destroyed = true, Rotation = quat_from_euler_zxy(0, 0, 0) } },
					{ body = broken_body },
				}
				for _, c in ipairs(carriers) do
					FishAnimation.register(c, 'fish23Elite', 0)
					assert.has_no.errors(function()
						FishAnimation.set_state(c, 'move', 0.1)
						FishAnimation.trigger_attack(c, 0.2)
						FishAnimation.set_state(c, 'stun', 0.3)
						FishAnimation.update(c, 0.4, 0.1)
						FishAnimation.cleanup(c)
					end)
				end
			end)
		end)

		it('cleanup 后立刻停止所有姿态更新并清除内部状态', function()
			local world = new_fake_world()
			with_fake_engine(world, function()
				local carrier = MgrFishCarrier:spawn({
					fish_id = 'fish23Elite',
					Position = new_vec3(0, 1, 0),
					Rotation = quat_from_euler_zxy(0, 0, 0),
					now = 0,
				})
				local body = carrier.body
				local record = FishAnimation.records[carrier]
				assert.is_not_nil(record.c_hook_state)

				MgrFishCarrier:despawn(carrier)
				assert.is_nil(record.c_hook_state)
				assert.is_nil(FishAnimation.records[carrier])

				local frozen = body.Rotation
				MgrFishCarrier:set_anim_state(carrier, 'stun', 1.0)
				MgrFishCarrier:trigger_attack_anim(carrier, 1.1)
				MgrFishCarrier:update_animation(carrier, 1.2, 0.1)
				assert.are.equal(frozen, body.Rotation)
			end)
		end)
	end)
end)
