-- 攻击命中判定（AnimatedUnit + 前向扇区兜底 + 去重）、PlayerSession 武器鱼宿主接线与活体鱼受击/重绑反馈单测。
local ServerRuntime = require("server.runtime.server_runtime")
local FishAnimation = require("server.host.fish_animation")
local FishProceduralPose = require("server.host.fish_procedural_pose")
local SwingRegistry = require("server.rules.swing_registry")

local function new_signal()
	local handlers = {}
	return {
		Connect = function(_, fn)
			handlers[#handlers + 1] = fn
			return {
				Disconnect = function()
					for i, h in ipairs(handlers) do
						if h == fn then table.remove(handlers, i) return end
					end
				end,
			}
		end,
		Fire = function(_, ...)
			for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
		end,
	}
end

local function vec(x, y, z)
	return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, {
		__add = function(a, b) return vec(a.x + b.x, a.y + b.y, a.z + b.z) end,
	})
end

local QuatMeta
local function make_quat(x, y, z, w, rx, ry, rz)
	local q = { x = x, y = y, z = z, w = w, Pitch = rx, Yaw = ry, Roll = rz }
	function q:GetForward() return vec(0, 0, 1) end
	function q:GetPitch() return self.Pitch end
	function q:GetYaw() return self.Yaw end
	function q:GetRoll() return self.Roll end
	return setmetatable(q, QuatMeta)
end

local function quat_to_euler_zxy(x, y, z, w)
	local sin_x = math.max(-1, math.min(1, 2 * (w * x - y * z)))
	local rx = math.asin(sin_x)
	local ry = math.atan(2 * (w * y + x * z), 1 - 2 * (x * x + y * y))
	local rz = math.atan(2 * (w * z + x * y), 1 - 2 * (x * x + z * z))
	return rx, ry, rz
end

local function quat_from_euler_zxy(rx, ry, rz)
	rx, ry, rz = rx or 0, ry or 0, rz or 0
	local hx, hy, hz = rx * 0.5, ry * 0.5, rz * 0.5
	local cx, sx = math.cos(hx), math.sin(hx)
	local cy, sy = math.cos(hy), math.sin(hy)
	local cz, sz = math.cos(hz), math.sin(hz)
	return make_quat(
		cy * sx * cz + sy * cx * sz,
		sy * cx * cz - cy * sx * sz,
		cy * cx * sz - sy * sx * cz,
		cy * cx * cz + sy * sx * sz,
		rx, ry, rz
	)
end

QuatMeta = {
	__mul = function(a, b)
		local nx = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y
		local ny = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x
		local nz = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
		local nw = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
		local rx, ry, rz = quat_to_euler_zxy(nx, ny, nz, nw)
		return make_quat(nx, ny, nz, nw, rx, ry, rz)
	end,
}

local function approx(a, b, eps)
	return math.abs(a - b) <= (eps or 1e-3)
end

describe("melee_hit：AnimatedUnit 命中与前向扇区兜底扫描", function()
	local saved, ctx

	local function build_melee_env(opts)
		opts = opts or {}
		local c = {
			hits = {},
			effects = {},
			carriers = {},
			parts_in_part = opts.parts_in_part or {},
			swing = opts.swing or { damage = 5, range = 2, at = 1000 },
		}
		c.owner = {
			UnitId = 1,
			Position = opts.owner_pos or vec(0, 1, 0),
			Rotation = {
				GetForward = function()
					return opts.owner_forward or vec(0, 0, 1)
				end,
			},
		}
		c.player = { UserId = 5001, Character = c.owner }

		local fish_carrier = {
			carriers = c.carriers,
			resolve_carrier = function(self, unit)
				for _, carrier in pairs(self.carriers) do
					if unit == carrier or unit == carrier.body or unit == carrier.receiver then
						return carrier
					end
				end
				return nil
			end,
		}
		local vitals = {
			new_hit = function(_, source, category)
				return { id = 1, source = source, category = category, targets = {} }
			end,
			apply_hit = function(_, hit, target, amount)
				c.hits[#c.hits + 1] = { hit = hit, target = target, amount = amount }
				return true
			end,
		}
		local gm = { get_melee_damage = function(_, _, dmg) return dmg end }
		local modifier = {
			apply_weapon_effect = function(_, source, target, effect)
				c.effects[#c.effects + 1] = { source = source, target = target, effect = effect }
			end,
		}

		package.loaded["server.rules.swing_registry"] = {
			take_swing = function()
				local s = c.swing
				c.swing = nil
				return s
			end,
		}

		c.anchor_start = new_signal()
		local anchor = {
			Destroying = new_signal(),
			GetAttribute = function(_, name)
				if name == "Duration" then return 0.3 end
				return nil
			end,
			FindFirstChild = function(_, name)
				if name == "AnchorStart" then return c.anchor_start end
				return nil
			end,
		}
		local ability_script = { Parent = { Parent = c.owner } }
		anchor.Parent = ability_script

		_G.game = {
			GetService = function(_, name)
				if name == "RunService" then return { IsServer = function() return true end } end
				if name == "Players" then
					return {
						GetPlayerFromCharacter = function(_, unit)
							if unit == c.owner then return c.player end
							return nil
						end,
					}
				end
				if name == "World" then
					return {
						CreateUnit = function(_, unit_type)
							if unit_type == "TriggerUnit" then
								c.hit_box = { UnitId = 999, OnTriggerEnter = new_signal(), Destroy = function() end }
								return c.hit_box
							end
							return nil
						end,
						GetServerTime = function() return 1000 end,
					}
				end
				if name == "PhysicsService" then
					return { GetPartsInPart = function() return c.parts_in_part end }
				end
				return nil
			end,
		}
		c.behavior = assert(loadfile("server/host/ability_behaviors/melee_hit.lua"))()
		c.behaviour = c.behavior.Attach(anchor, {
			Vitals = vitals,
			FishCarrier = fish_carrier,
			GM = gm,
			Modifier = modifier,
		})
		assert.is_nil(c.behaviour.root.fault)
		return c
	end

	before_each(function()
		saved = {
			game = rawget(_G, "game"),
			Vector3 = rawget(_G, "Vector3"),
			Quaternion = rawget(_G, "Quaternion"),
			swing = package.loaded["server.rules.swing_registry"],
		}
		_G.Vector3 = { New = vec }
		_G.Quaternion = { FromEulerAngles = quat_from_euler_zxy }
	end)

	after_each(function()
		if ctx and ctx.behaviour then ctx.behaviour:dispose() end
		ctx = nil
		_G.game = saved.game
		_G.Vector3 = saved.Vector3
		_G.Quaternion = saved.Quaternion
		package.loaded["server.rules.swing_registry"] = saved.swing
	end)

	it("可命中 AnimatedUnit 骨骼鱼体且触发 OnTriggerEnter 仅结算一次", function()
		ctx = build_melee_env({ swing = { damage = 15, range = 2, effect = { Kind = "poison" } } })
		-- 鱼放在远端避免被前向兜底扫到，单独验证 TriggerEnter 命中 AnimatedUnit
		local body = { UnitId = 201, UnitType = "AnimatedUnit", Position = vec(0, 1, 10) }
		local recv = { UnitId = 202, UnitType = "EggyUnit", Position = vec(0, 1, 10) }
		ctx.carriers[201] = { body = body, receiver = recv, dead = false }

		ctx.anchor_start:Fire()
		assert.equals(0, #ctx.hits)

		ctx.hit_box.OnTriggerEnter:Fire(body)
		assert.equals(1, #ctx.hits)
		assert.equals(body, ctx.hits[1].target)
		assert.equals(15, ctx.hits[1].amount)
		assert.equals(1, #ctx.effects)

		-- 同一挥砍再触发同鱼 receiver，绝不重复扣血
		ctx.hit_box.OnTriggerEnter:Fire(recv)
		assert.equals(1, #ctx.hits)
		assert.equals(1, #ctx.effects)
	end)

	it("前向扇区兜底可命中静止鱼，过滤背后/超距/超高度差/已死鱼，且与物理命中盒互斥不重复扣血", function()
		local pre_hit_body = { UnitId = 301, UnitType = "AnimatedUnit", Position = vec(0, 1, 1.8) }
		local pre_hit_recv = { UnitId = 302, UnitType = "EggyUnit", Position = vec(0, 1, 1.8) }
		local front_body = { UnitId = 303, UnitType = "AnimatedUnit", Position = vec(0.3, 1.2, 2.5) }
		local front_recv = { UnitId = 304, UnitType = "EggyUnit", Position = vec(0.3, 1.2, 2.5) }
		local close_back_body = { UnitId = 305, UnitType = "WorldUnit", Position = vec(0, 1, -1.0) }
		local close_back_recv = { UnitId = 306, UnitType = "EggyUnit", Position = vec(0, 1, -1.0) }
		local far_back_recv = { UnitId = 308, UnitType = "EggyUnit", Position = vec(0, 1, -1.8) }
		local too_far_recv = { UnitId = 310, UnitType = "EggyUnit", Position = vec(0, 1, 3.5) }
		local too_high_recv = { UnitId = 312, UnitType = "EggyUnit", Position = vec(0, 4.0, 1.5) }
		local dead_recv = { UnitId = 314, UnitType = "EggyUnit", Position = vec(0, 1, 1.5) }

		ctx = build_melee_env({
			swing = { damage = 5, range = 2, effect = { Kind = "burn" } },
			parts_in_part = { pre_hit_body },
		})
		ctx.carriers[301] = { body = pre_hit_body, receiver = pre_hit_recv, dead = false }
		ctx.carriers[303] = { body = front_body, receiver = front_recv, dead = false }
		ctx.carriers[305] = { body = close_back_body, receiver = close_back_recv, dead = false }
		ctx.carriers[307] = { body = { UnitId = 307 }, receiver = far_back_recv, dead = false }
		ctx.carriers[309] = { body = { UnitId = 309 }, receiver = too_far_recv, dead = false }
		ctx.carriers[311] = { body = { UnitId = 311 }, receiver = too_high_recv, dead = false }
		ctx.carriers[313] = { body = { UnitId = 313 }, receiver = dead_recv, dead = true }

		ctx.anchor_start:Fire()

		-- 应命中 pre_hit(物理盒)、front(前向扇区)、close_back(贴身 <=1.2m) 共 3 条，各 1 次
		assert.equals(3, #ctx.hits)
		assert.equals(3, #ctx.effects)
		local hit_targets = {}
		for _, h in ipairs(ctx.hits) do
			hit_targets[h.target.UnitId] = (hit_targets[h.target.UnitId] or 0) + 1
		end
		assert.equals(1, hit_targets[301])
		assert.is_nil(hit_targets[302]) -- 已通过 body 命中，兜底不再打 receiver
		assert.equals(1, hit_targets[304])
		assert.equals(1, hit_targets[306])

		-- 兜底已命中的 front 再触发 OnTriggerEnter，绝不重复扣血
		ctx.hit_box.OnTriggerEnter:Fire(front_body)
		ctx.hit_box.OnTriggerEnter:Fire(front_recv)
		assert.equals(3, #ctx.hits)
	end)
end)

describe("PlayerSession：weapon_fish_unit 默认接入 env.fish_host", function()
	local runtime

	after_each(function()
		if runtime then runtime:shutdown() end
		runtime = nil
		SwingRegistry.clear_swing(701)
	end)

	it("未显式传 opts.fish_unit 时，投掷落水爆炸仍经 env.fish_host 结算保底鱼", function()
		local GameCfg = require("common.rules.game_cfg")
		local snap = require("tests.support.zone_fixtures").snapshot(GameCfg)
		local water_zone = assert(snap.Waters[1], "缺少默认水区配置")
		local player = {
			UserId = 701,
			Name = "tester",
			CharacterAdded = new_signal(),
			CharacterRemoving = new_signal(),
			SetAttribute = function() end,
			GetAttribute = function() return nil end,
			Character = {
				Position = vec(water_zone.Center.x, water_zone.SurfaceY, water_zone.Center.z),
				Rotation = { GetForward = function() return vec(0, 0, 1) end },
				Controller = {
					Health = 100,
					MaxHealth = 100,
					WalkSpeed = 16,
					HealthChanged = new_signal(),
					Died = new_signal(),
					TakeDamage = function() end,
				},
			},
		}
		local data = {
			Player = player,
			inited = true,
			load_state = "ready",
			data = {
				FishCoin = 0,
				Zone = "fishPond",
				weapons = {},
				selected_slot = 1,
				containers = {
					[GameCfg.Items.ContainerId.ItemBar] = {
						[1] = { itemId = "item143", count = 1 },
					},
					[GameCfg.Items.ContainerId.Backpack] = {},
				},
			},
			extra = {
				growth = { potions = {}, upgrades = {} },
				inventory = { selection = { held = {} } },
				survival = { health = 100, hunger = 100 },
			},
		}
		local dispatch_weapon
		runtime = ServerRuntime.new({
			initial_now = 1000,
			zone_snapshot = snap,
			remote = {
				get_re = function()
					return {
						OnServerEvent = new_signal(),
						FireClient = function() end,
						FireAllClients = function() end,
					}
				end,
				check_recd = function() return false end,
			},
			player_data = { get_data_inst = function() return data end },
			random = function(a, b)
				if a and b then return a end
				return 0.5
			end,
			bind_weapon_action = function(dispatch)
				dispatch_weapon = dispatch
			end,
		})
		runtime:start()
		runtime:mark_started()
		runtime:on_player_added(player)
		local pt = runtime:on_save_ready(player, data)
		assert.is_not_nil(pt)
		assert.is_function(dispatch_weapon)

		local spawned = {}
		local fish_host = assert(runtime.runtime_env.fish_host)
		fish_host.spawn_blast_fish = function(_, fish_id, mult, pos, owner)
			spawned[#spawned + 1] = { fish_id = fish_id, mult = mult, pos = pos, owner = owner }
			return { Id = #spawned, carrier = { body = { Position = pos } } }
		end

		dispatch_weapon(player, {
			action = "throw",
			slot = 1,
			target = { x = water_zone.Center.x, y = water_zone.SurfaceY, z = water_zone.Center.z },
		})
		runtime.clock:advance(GameCfg.Ability.Throw.FlightSec + 0.05)

		assert.is_true(#spawned >= GameCfg.Ability.Throw.FishMin,
			"weapon_fish_unit 接入 env.fish_host 后落水爆炸应调用 spawn_blast_fish")
		assert.equals(player, spawned[1].owner)
	end)
end)

describe("FishAnimation：trigger_hit 受击反馈与 rebind 重绑", function()
	local saved

	before_each(function()
		FishAnimation.records = {}
		saved = {
			Quaternion = rawget(_G, "Quaternion"),
			Color = rawget(_G, "Color"),
		}
		rawset(_G, "Quaternion", { FromEulerAngles = quat_from_euler_zxy })
		rawset(_G, "Color", { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end })
	end)

	after_each(function()
		FishAnimation.records = {}
		rawset(_G, "Quaternion", saved.Quaternion)
		rawset(_G, "Color", saved.Color)
	end)

	local function make_body(unit_type, rot, color)
		local body = {
			UnitId = 1,
			UnitType = unit_type,
			Rotation = rot or quat_from_euler_zxy(0, 0.3, 0),
			ModelColor1 = color,
			AnimCalls = {},
		}
		body.PlayAnimation = function(_, clip, opts)
			body.AnimCalls[#body.AnimCalls + 1] = { clip = clip, looped = opts.looped, speed = opts.speed }
		end
		return body
	end

	it("A 组骨骼鱼受击触发闪红与高频阻尼抖动，到期自动复原原色与基准朝向（含连击与无原色兜底）", function()
		local orig_color = { r = 40, g = 180, b = 220, a = 255 }
		local body = make_body("AnimatedUnit", quat_from_euler_zxy(0, 0.3, 0), orig_color)
		local carrier = { body = body }

		FishAnimation.register(carrier, "tilapia", 10.0)
		FishAnimation.update(carrier, 10.5, 0.5)
		assert.equals("Swim_1", body.AnimCalls[1].clip)

		-- 触发受击：立即变红且产生仰头偏转
		assert.is_true(FishAnimation.trigger_hit(carrier, 11.0))
		assert.same({ r = 255, g = 85, b = 85, a = 255 }, body.ModelColor1)
		assert.is_true(body.Rotation:GetPitch() > math.rad(10), "受击瞬间应仰头")

		-- 中段（+0.03s）出现高频阻尼滚转摇晃
		FishAnimation.update(carrier, 11.03, 0.03)
		assert.is_true(math.abs(body.Rotation:GetRoll()) > math.rad(10), "受击中段应有明显高频摇晃")

		-- 闪红中再次受击：不把闪红误存为原色
		assert.is_true(FishAnimation.trigger_hit(carrier, 11.08))
		assert.same({ r = 255, g = 85, b = 85, a = 255 }, body.ModelColor1)

		-- 过闪红期（11.08 + 0.14 = 11.22）：原色恢复为 orig_color，抖动尚未结束
		FishAnimation.update(carrier, 11.23, 0.15)
		assert.equals(orig_color, body.ModelColor1)
		assert.is_true(body.Rotation:GetPitch() > math.rad(2))

		-- 过受击抖动期（11.08 + 0.25 = 11.33）：基准朝向精确复原
		FishAnimation.update(carrier, 11.35, 0.12)
		assert.is_true(approx(0, body.Rotation:GetPitch()))
		assert.is_true(approx(0.3, body.Rotation:GetYaw()))
		assert.is_true(approx(0, body.Rotation:GetRoll()))

		-- 原色为 nil 时，闪红结束后恢复默认白色 (255,255,255,255)
		local body_nil = make_body("AnimatedUnit", quat_from_euler_zxy(0, 0, 0), nil)
		local carrier_nil = { body = body_nil }
		FishAnimation.register(carrier_nil, "tilapia", 20.0)
		assert.is_true(FishAnimation.trigger_hit(carrier_nil)) -- 不传 now，使用 record.last_now
		assert.same({ r = 255, g = 85, b = 85, a = 255 }, body_nil.ModelColor1)
		FishAnimation.update(carrier_nil, 20.16, 0.16)
		assert.same({ r = 255, g = 255, b = 255, a = 255 }, body_nil.ModelColor1)
	end)

	it("无 Color 全局时受击不抛错且 C 组程序姿态鱼同样叠加受击抖动并复原", function()
		rawset(_G, "Color", nil)
		local body = make_body("WorldUnit", quat_from_euler_zxy(0, 0.5, 0), nil)
		local carrier = { body = body }

		FishAnimation.register(carrier, "shrimp", 1.0)
		assert.has_no.errors(function()
			assert.is_true(FishAnimation.trigger_hit(carrier, 2.0))
			assert.is_true(body.Rotation:GetPitch() > math.rad(10))
			FishAnimation.update(carrier, 2.03, 0.03)
			assert.is_true(math.abs(body.Rotation:GetRoll()) > math.rad(10))
			FishAnimation.update(carrier, 2.30, 0.27)
		end)
		assert.is_true(approx(0, body.Rotation:GetPitch()))
		assert.is_true(approx(0.5, body.Rotation:GetYaw()))
		assert.is_true(approx(0, body.Rotation:GetRoll()))
		assert.equals(0, #body.AnimCalls)
	end)

	it("rebind 替换 body 后保留动画状态：A 组在新 body 重播当前骨骼态，C 组重置姿态基线与原色缓存", function()
		-- 1. A 组骨骼鱼：在 move 态替换 body
		local old_a = make_body("AnimatedUnit", quat_from_euler_zxy(0, 0, 0), { r = 10, g = 20, b = 30, a = 255 })
		local carrier_a = { body = old_a }
		FishAnimation.register(carrier_a, "tilapia", 0)
		FishAnimation.update(carrier_a, 0.5, 0.5)
		FishAnimation.set_state(carrier_a, "move", 0.6)
		assert.equals("Swim_2", old_a.AnimCalls[#old_a.AnimCalls].clip)

		local new_color = { r = 200, g = 210, b = 220, a = 255 }
		local new_a = make_body("AnimatedUnit", quat_from_euler_zxy(0, 1.0, 0), new_color)
		carrier_a.body = new_a
		assert.is_true(FishAnimation.rebind(carrier_a, 1.0))
		assert.equals(1, #new_a.AnimCalls)
		assert.equals("Swim_2", new_a.AnimCalls[1].clip)

		-- 新 body 受击后还原的是 new_color，而非旧 body 的颜色
		assert.is_true(FishAnimation.trigger_hit(carrier_a, 1.1))
		assert.same({ r = 255, g = 85, b = 85, a = 255 }, new_a.ModelColor1)
		FishAnimation.update(carrier_a, 1.3, 0.2)
		assert.equals(new_color, new_a.ModelColor1)

		-- 2. C 组程序姿态鱼：在 move 态替换新朝向 body 后重置基线并持续摇摆
		local old_c = make_body("WorldUnit", quat_from_euler_zxy(0, 0.2, 0), nil)
		local carrier_c = { body = old_c }
		FishAnimation.register(carrier_c, "shrimp", 0)
		FishAnimation.set_state(carrier_c, "move", 0.1)
		FishAnimation.update(carrier_c, 0.2, 0.1)

		local new_c = make_body("WorldUnit", quat_from_euler_zxy(0, 1.4, 0), nil)
		carrier_c.body = new_c
		assert.is_true(FishAnimation.rebind(carrier_c, 0.5))
		local quarter = 0.25 / FishProceduralPose.CONFIG.SWAY_HZ
		FishAnimation.update(carrier_c, 0.5 + quarter, quarter)
		assert.is_true(math.abs(new_c.Rotation:GetRoll()) > 0.1)
		FishAnimation.set_state(carrier_c, "idle", 1.0)
		assert.is_true(approx(1.4, new_c.Rotation:GetYaw()))
		assert.is_true(approx(0, new_c.Rotation:GetRoll()))
	end)
end)
