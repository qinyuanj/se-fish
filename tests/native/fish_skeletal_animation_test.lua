-- #439：活体鱼载体分流（A/B 组 AnimatedUnit vs C 组/占位 WorldUnit）与骨骼语义动画行为测试。
-- 使用假世界 + 假时钟（SpokeClock），不引入任何生产侧测试接口。
local FishCustomAssets = require('common.cfg.fish_custom_assets')
local SpokeClock = require('common.rules.spoke_clock')
local MgrFishCarrier = require('server.host.fish_carrier')
local FishAnimation = require('server.host.fish_animation')
local FishTree = require('server.gameplay.fish.fish_tree')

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

local function new_fake_world(opts)
    opts = opts or {}
    local next_id = 500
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
            Visible = values.Visible,
            EnableController = values.EnableController,
            BodyType = values.BodyType,
            PhysicsActive = values.PhysicsActive,
            Liftable = values.Liftable,
            RenderMeshId = values.RenderMeshId,
            NoCollidePairs = {},
            AnimCalls = {},
            OnLiftedBegin = new_signal(),
            OnLiftedEnd = new_signal(),
        }
        for key, value in pairs(values) do
            if unit[key] == nil then unit[key] = value end
        end
        unit.SetPosition = function(_, pos) unit.Position = pos end
        unit.Destroy = function() unit.Destroyed = true end
        unit.AddNoCollisionPairWithUnit = function(_, other)
            unit.NoCollidePairs[#unit.NoCollidePairs + 1] = other
        end
        if not opts.no_play_animation then
            unit.PlayAnimation = function(_, clip, anim_opts)
                if opts.play_throws then
                    error(opts.play_throws)
                end
                unit.AnimCalls[#unit.AnimCalls + 1] = {
                    clip = clip,
                    looped = anim_opts and anim_opts.looped,
                    speed = anim_opts and anim_opts.speed,
                }
            end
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

local QuatMeta
local function make_quat(x, y, z, w, rx, ry, rz)
    local q = { x = x, y = y, z = z, w = w, Pitch = rx, Yaw = ry, Roll = rz }
    function q:GetForward() return new_vec3(0, 0, 1) end
    function q:GetPitch() return self.Pitch end
    function q:GetYaw() return self.Yaw end
    function q:GetRoll() return self.Roll end
    return setmetatable(q, QuatMeta)
end

local function quat_from_euler(rx, ry, rz)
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
        local sin_x = math.max(-1, math.min(1, 2 * (nw * nx - ny * nz)))
        local rx = math.asin(sin_x)
        local ry = math.atan(2 * (nw * ny + nx * nz), 1 - 2 * (nx * nx + ny * ny))
        local rz = math.atan(2 * (nw * nz + nx * ny), 1 - 2 * (nx * nx + nz * nz))
        return make_quat(nx, ny, nz, nw, rx, ry, rz)
    end,
}

local function with_fake_engine(world, fn)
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
    rawset(_G, 'Quaternion', { FromEulerAngles = quat_from_euler })
    rawset(_G, 'Color', { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end })
    local results = { pcall(fn) }
    for key, value in pairs(saved) do rawset(_G, key, value) end
    if not results[1] then error(results[2]) end
    return table.unpack(results, 2)
end

local function fresh_carrier_host()
    MgrFishCarrier.carriers = {}
    MgrFishCarrier.subscribers = {}
    FishAnimation.records = {}
    return MgrFishCarrier
end

describe('FishSkeletalAnimation (#439)', function()
    after_each(function()
        FishAnimation.records = {}
        MgrFishCarrier.carriers = {}
        MgrFishCarrier.subscribers = {}
    end)

    describe('载体分流（A/B 组 AnimatedUnit vs C 组与官方占位 WorldUnit）', function()
        it('A 组与 B 组 31 种鱼本体创建为单层 AnimatedUnit 且保留抓举与受击体隔离', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local ab_count = 0
            local c_count = 0
            with_fake_engine(world, function()
                for _, entry in pairs(FishCustomAssets.Entries) do
                    local fish_id = entry.SpeciesIds[1]
                    local carrier = mgr:spawn({
                        fish_id = fish_id,
                        Position = new_vec3(1, 2, 3),
                        now = 10,
                    })
                    assert.is_not_nil(carrier, '创建失败: ' .. tostring(fish_id))
                    if entry.AnimGroup == 'A' or entry.AnimGroup == 'B' then
                        ab_count = ab_count + 1
                        assert.are.equal('AnimatedUnit', carrier.body.UnitType, fish_id .. ' 必须为 AnimatedUnit')
                    else
                        c_count = c_count + 1
                        assert.are.equal('WorldUnit', carrier.body.UnitType, fish_id .. ' 必须为 WorldUnit')
                    end
                    assert.is_true(carrier.body.Liftable)
                    assert.is_true(carrier.body.PhysicsActive)
                    assert.are.equal(4, carrier.body.BodyType)
                    assert.are.equal('EggyUnit', carrier.receiver.UnitType)
                    assert.are.equal(carrier.receiver, carrier.body.NoCollidePairs[1])
                    mgr:despawn(carrier)
                end
            end)
            assert.are.equal(31, ab_count)
            assert.are.equal(16, c_count)
        end)

        it('未导入官方占位鱼继续创建为 WorldUnit', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local carrier = with_fake_engine(world, function()
                return mgr:spawn({
                    fish_id = 'placeholder_official_fish',
                    RenderMeshId = 'official://mesh/7000544',
                    Position = new_vec3(0, 1, 0),
                    now = 10,
                })
            end)
            assert.is_not_nil(carrier)
            assert.are.equal('WorldUnit', carrier.body.UnitType)
        end)
    end)

    describe('0.5 秒同步就绪窗口、防抖与攻击回落', function()
        it('就绪前变态不空发 PlayAnimation，到达 0.5 秒后自动补播最新期望态', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local carrier = with_fake_engine(world, function()
                return mgr:spawn({ fish_id = 'tilapia', Position = new_vec3(0, 1, 0), now = 10.0 })
            end)

            assert.are.equal(0, #carrier.body.AnimCalls)
            mgr:set_anim_state(carrier, 'move', 10.1)
            mgr:set_anim_state(carrier, 'stun', 10.3)
            mgr:update_animation(carrier, 10.49, 0.19)
            assert.are.equal(0, #carrier.body.AnimCalls)

            mgr:update_animation(carrier, 10.50, 0.01)
            assert.are.equal(1, #carrier.body.AnimCalls)
            assert.are.equal('Swim_1', carrier.body.AnimCalls[1].clip)
            assert.is_true(carrier.body.AnimCalls[1].looped)
            assert.is_true(carrier.body.AnimCalls[1].speed > 0 and carrier.body.AnimCalls[1].speed <= 0.2)
        end)

        it('稳态下重复同语义态具备防抖，不重复发送 PlayAnimation', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local carrier = with_fake_engine(world, function()
                return mgr:spawn({ fish_id = 'tilapia', Position = new_vec3(0, 1, 0), now = 0 })
            end)

            mgr:update_animation(carrier, 0.5, 0.5)
            assert.are.equal(1, #carrier.body.AnimCalls)
            assert.are.equal('Swim_1', carrier.body.AnimCalls[1].clip)

            mgr:set_anim_state(carrier, 'idle', 0.6)
            mgr:set_anim_state(carrier, 'idle', 0.7)
            assert.are.equal(1, #carrier.body.AnimCalls)

            mgr:set_anim_state(carrier, 'move', 0.8)
            mgr:set_anim_state(carrier, 'move', 0.9)
            assert.are.equal(2, #carrier.body.AnimCalls)
            assert.are.equal('Swim_2', carrier.body.AnimCalls[2].clip)
            assert.are.equal(1.0, carrier.body.AnimCalls[2].speed)
        end)

        it('一次性攻击播完后自动回落当前持续态，且攻击中收到眩晕立即打断', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local carrier = with_fake_engine(world, function()
                return mgr:spawn({ fish_id = 'tilapia', Position = new_vec3(0, 1, 0), now = 0 })
            end)

            mgr:set_anim_state(carrier, 'move', 0.1)
            mgr:update_animation(carrier, 0.5, 0.5)
            assert.are.equal('Swim_2', carrier.body.AnimCalls[1].clip)

            assert.is_true(mgr:trigger_attack_anim(carrier, 1.0))
            assert.are.equal(2, #carrier.body.AnimCalls)
            assert.are.equal('Attack_Bite', carrier.body.AnimCalls[2].clip)
            assert.is_false(carrier.body.AnimCalls[2].looped)

            -- 攻击播放期间切换持续期望态为 idle，不打断攻击，播完后直接回落 idle
            mgr:set_anim_state(carrier, 'idle', 1.2)
            mgr:update_animation(carrier, 1.5, 0.3)
            assert.are.equal(2, #carrier.body.AnimCalls)

            mgr:update_animation(carrier, 1.85, 0.35)
            assert.are.equal(3, #carrier.body.AnimCalls)
            assert.are.equal('Swim_1', carrier.body.AnimCalls[3].clip)
            assert.is_true(carrier.body.AnimCalls[3].looped)

            -- 再次攻击并立即被眩晕打断
            assert.is_true(mgr:trigger_attack_anim(carrier, 2.0))
            assert.are.equal('Attack_Bite', carrier.body.AnimCalls[4].clip)
            mgr:set_anim_state(carrier, 'stun', 2.1)
            assert.are.equal(5, #carrier.body.AnimCalls)
            assert.are.equal('Swim_1', carrier.body.AnimCalls[5].clip)
            assert.is_true(carrier.body.AnimCalls[5].speed <= 0.2)
        end)
    end)

    describe('B 组 6 种专属动画映射', function()
        it('虾霸 fish_015 攻击在 attack_1 与 attack_2 间交替触发，持续态区分速度', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local carrier = with_fake_engine(world, function()
                return mgr:spawn({ fish_id = 'fish15Elite', Position = new_vec3(0, 1, 0), now = 0 })
            end)

            mgr:update_animation(carrier, 0.5, 0.5)
            local idle_call = carrier.body.AnimCalls[1]
            assert.are.equal('fish_015_a_walk', idle_call.clip)
            assert.is_true(idle_call.looped)
            assert.is_true(idle_call.speed > 0.2 and idle_call.speed < 0.8)

            mgr:set_anim_state(carrier, 'move', 0.6)
            assert.are.equal('fish_015_a_walk', carrier.body.AnimCalls[2].clip)
            assert.are.equal(1.0, carrier.body.AnimCalls[2].speed)

            mgr:trigger_attack_anim(carrier, 1.0)
            assert.are.equal('fish_015_a_attack_1', carrier.body.AnimCalls[3].clip)
            assert.is_false(carrier.body.AnimCalls[3].looped)

            mgr:trigger_attack_anim(carrier, 2.0)
            assert.are.equal('fish_015_a_attack_2', carrier.body.AnimCalls[4].clip)
            assert.is_false(carrier.body.AnimCalls[4].looped)

            mgr:trigger_attack_anim(carrier, 3.0)
            assert.are.equal('fish_015_a_attack_1', carrier.body.AnimCalls[5].clip)
        end)

        it('蟹老板 fish_024 与哥斯拉 fish_056 正确映射 walk 与专属 attack', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local cases = {
                { fish_id = 'fish24Boss', walk = 'fish_024_a_walk', attack = 'fish_024_a_attack' },
                { fish_id = 'fish56Boss', walk = 'fish_056_a_walk', attack = 'fish_056_a_attack' },
            }
            for _, item in ipairs(cases) do
                local carrier = with_fake_engine(world, function()
                    return mgr:spawn({ fish_id = item.fish_id, Position = new_vec3(0, 1, 0), now = 0 })
                end)
                mgr:update_animation(carrier, 0.5, 0.5)
                assert.are.equal(item.walk, carrier.body.AnimCalls[1].clip)
                assert.is_true(carrier.body.AnimCalls[1].speed < 1.0)

                mgr:set_anim_state(carrier, 'move', 0.6)
                assert.are.equal(item.walk, carrier.body.AnimCalls[2].clip)
                assert.are.equal(1.0, carrier.body.AnimCalls[2].speed)

                assert.is_true(mgr:trigger_attack_anim(carrier, 0.7))
                assert.are.equal(item.attack, carrier.body.AnimCalls[3].clip)
                assert.is_false(carrier.body.AnimCalls[3].looped)
                mgr:despawn(carrier)
            end
        end)

        it('海参、企鹅、海绵单段 walk 物种按速度区分 idle/move/stun，触发攻击安全忽略', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local cases = {
                { fish_id = 'item65', walk = 'fish_033_a_walk' },
                { fish_id = 'item82', walk = 'fish_042_a_walk' },
                { fish_id = 'item99', walk = 'fish_051_a_walk' },
            }
            for _, item in ipairs(cases) do
                local carrier = with_fake_engine(world, function()
                    return mgr:spawn({ fish_id = item.fish_id, Position = new_vec3(0, 1, 0), now = 0 })
                end)
                mgr:update_animation(carrier, 0.5, 0.5)
                local idle_speed = carrier.body.AnimCalls[1].speed
                assert.are.equal(item.walk, carrier.body.AnimCalls[1].clip)

                mgr:set_anim_state(carrier, 'move', 0.6)
                local move_speed = carrier.body.AnimCalls[2].speed
                assert.are.equal(item.walk, carrier.body.AnimCalls[2].clip)

                mgr:set_anim_state(carrier, 'stun', 0.7)
                local stun_speed = carrier.body.AnimCalls[3].speed
                assert.are.equal(item.walk, carrier.body.AnimCalls[3].clip)

                assert.is_true(stun_speed < idle_speed and idle_speed < move_speed)
                assert.is_false(mgr:trigger_attack_anim(carrier, 0.8))
                assert.are.equal(3, #carrier.body.AnimCalls)
                mgr:despawn(carrier)
            end
        end)
    end)

    describe('异常保护、C 组预留挂钩与 despawn 清理', function()
        it('底层 PlayAnimation 抛错或方法缺失时静默降级绝不中断玩法', function()
            local mgr = fresh_carrier_host()
            local throw_world = new_fake_world({ play_throws = 'engine anim missing' })
            local carrier1 = with_fake_engine(throw_world, function()
                return mgr:spawn({ fish_id = 'tilapia', Position = new_vec3(0, 1, 0), now = 0 })
            end)
            assert.has_no.errors(function()
                mgr:update_animation(carrier1, 0.6, 0.6)
                mgr:set_anim_state(carrier1, 'move', 0.7)
                mgr:trigger_attack_anim(carrier1, 0.8)
            end)

            local missing_world = new_fake_world({ no_play_animation = true })
            local carrier2 = with_fake_engine(missing_world, function()
                return mgr:spawn({ fish_id = 'tilapia', Position = new_vec3(0, 1, 0), now = 0 })
            end)
            assert.has_no.errors(function()
                mgr:update_animation(carrier2, 0.6, 0.6)
                mgr:set_anim_state(carrier2, 'move', 0.7)
                mgr:trigger_attack_anim(carrier2, 0.8)
            end)
        end)

        it('C 组鱼不调用 PlayAnimation，由程序姿态驱动 Rotation 变化且 despawn 后清理', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            with_fake_engine(world, function()
                local carrier = mgr:spawn({ fish_id = 'shrimp', Position = new_vec3(0, 1, 0), now = 0 })
                local body = carrier.body
                mgr:set_anim_state(carrier, 'move', 0)
                mgr:update_animation(carrier, 0.1, 0.1)
                assert.are.equal(0, #body.AnimCalls)
                assert.is_true(math.abs(body.Rotation:GetRoll()) > 0.1)
                mgr:despawn(carrier)
                assert.is_nil(FishAnimation.records[carrier])
            end)
        end)

        it('despawn 后彻底清理动画状态并停止后续更新', function()
            local mgr = fresh_carrier_host()
            local world = new_fake_world()
            local carrier = with_fake_engine(world, function()
                return mgr:spawn({ fish_id = 'tilapia', Position = new_vec3(0, 1, 0), now = 0 })
            end)
            local body = carrier.body
            mgr:despawn(carrier)
            assert.is_nil(FishAnimation.records[carrier])
            mgr:set_anim_state(carrier, 'move', 0.6)
            mgr:trigger_attack_anim(carrier, 0.7)
            mgr:update_animation(carrier, 1.0, 0.3)
            assert.are.equal(0, #body.AnimCalls)
        end)
    end)

    describe('玩法阶段流转驱动语义态（FishTree 集成）', function()
        it('钓起待举 -> 举起 -> 放下逃脱 -> 移除 全链路按语义态驱动动画', function()
            fresh_carrier_host()
            local world = new_fake_world()
            local clock = SpokeClock.new(10.0)
            local tree = FishTree.new({ clock = clock })
            tree.World = world
            tree.CreateUnit = function(kind, props) return world:CreateUnit(kind, props) end

            local player = {
                UserId = 1,
                Character = {
                    Position = new_vec3(0, 1, 0),
                    Rotation = { GetForward = function() return new_vec3(0, 0, 1) end },
                    Controller = {
                        Health = 100,
                        Lift = function() end,
                    },
                },
            }
            tree.players = function() return { player } end

            with_fake_engine(world, function()
                local fish = tree:spawn_landed(player, { fishId = 'tilapia', mult = 1 }, new_vec3(2, 1, 2))
                assert.is_not_nil(fish)
                local body = fish.carrier.body
                assert.are.equal('AnimatedUnit', body.UnitType)
                assert.are.equal(0, #body.AnimCalls)

                -- 0.5 秒同步就绪后补播 await_lift -> idle
                clock:step(0.5)
                assert.are.equal(1, #body.AnimCalls)
                assert.are.equal('Swim_1', body.AnimCalls[1].clip)

                -- 举起保持 idle（防抖不重播）
                tree:on_lifted(fish, player.Character)
                assert.are.equal(tree.State.held, fish.State)
                assert.are.equal(1, #body.AnimCalls)

                -- 放下进入 escaping -> move（release 会替换为未受 Lift 污染的新本体，需刷新 body 引用）
                assert.is_true(tree:release(fish, 'drop'))
                assert.are.equal(tree.State.escaping, fish.State)
                body = fish.carrier.body
                assert.is_true(#body.AnimCalls >= 1)
                assert.are.equal('Swim_2', body.AnimCalls[#body.AnimCalls].clip)

                -- 移除后清理动画记录，不再更新
                local calls_before_remove = #body.AnimCalls
                tree:remove(fish)
                assert.is_nil(FishAnimation.records[fish.carrier])
                clock:step(1.0)
                assert.are.equal(calls_before_remove, #body.AnimCalls)
            end)
        end)

        it('战斗鱼起招触发攻击动画、眩晕切 stun 且移除后清理', function()
            fresh_carrier_host()
            local world = new_fake_world()
            local clock = SpokeClock.new(20.0)
            local tree = FishTree.new({ clock = clock })
            tree.World = world
            tree.CreateUnit = function(kind, props) return world:CreateUnit(kind, props) end
            tree.publish_bite = function() end
            tree.combat_publisher = function() end

            local player = {
                UserId = 2,
                Character = {
                    Position = new_vec3(0, 1, 0),
                    Rotation = { GetForward = function() return new_vec3(0, 0, 1) end },
                    Controller = { Health = 100, Lift = function() end },
                },
            }
            tree.players = function() return { player } end

            with_fake_engine(world, function()
                local fish = tree:spawn_landed(player, { fishId = 'fish15Elite', mult = 1 }, new_vec3(2, 1, 2))
                assert.is_not_nil(fish)
                local body = fish.carrier.body
                assert.are.equal('AnimatedUnit', body.UnitType)

                clock:step(0.5)
                assert.are.equal('fish_015_a_walk', body.AnimCalls[1].clip)

                tree:on_lifted(fish, player.Character)
                assert.is_true(tree:release(fish, 'drop'))
                assert.are.equal(tree.State.Combat, fish.State)
                body = fish.carrier.body
                assert.are.equal('fish_015_a_walk', body.AnimCalls[#body.AnimCalls].clip)
                assert.are.equal(1.0, body.AnimCalls[#body.AnimCalls].speed)

                -- 起招触发第一次攻击（attack_1）
                assert.is_true(tree:start_move(fish, 'claw', new_vec3(2, 1, 2), player, new_vec3(0, 1, 0), clock.now(), 0.5, 4))
                assert.are.equal('fish_015_a_attack_1', body.AnimCalls[#body.AnimCalls].clip)

                -- 眩晕打断并切 stun
                tree:stun_fish(fish, clock.now(), { StunSec = 3 })
                assert.are.equal('fish_015_a_walk', body.AnimCalls[#body.AnimCalls].clip)
                assert.is_true(body.AnimCalls[#body.AnimCalls].speed <= 0.2)

                tree:remove(fish)
                assert.is_nil(FishAnimation.records[fish.carrier])
            end)
        end)
    end)
end)
