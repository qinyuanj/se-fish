-- 活体鱼骨骼动画与程序姿态测试共享夹具（供 fish_skeletal_animation_test 与 fish_procedural_pose_test 复用）。
-- 提供零引擎依赖的假世界、ZXY 四元数/欧拉角数学替身、引擎全局隔离与宿主状态复位。
local SpokeClock = require('common.rules.spoke_clock')
local MgrFishCarrier = require('server.host.fish_carrier')
local FishAnimation = require('server.host.fish_animation')
local Fish = require('server.gameplay.fish')
local new_signal = require('tests.support.signal_double')

local M = {}

local function new_vec3(x, y, z)
    return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, {
        __add = function(a, b) return new_vec3(a.x + b.x, a.y + b.y, a.z + b.z) end,
    })
end

M.vec3 = new_vec3

-- 支持 ZXY 欧拉角与四元数乘法的真实数学替身（用于验证基准朝向合成与多帧零漂移）
local QuatMeta

local function make_quat(x, y, z, w, rx, ry, rz)
    local q = { x = x, y = y, z = z, w = w, Pitch = rx, Yaw = ry, Roll = rz }
    function q:GetForward() return new_vec3(0, 0, 1) end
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

M.quat_from_euler = quat_from_euler_zxy

function M.new_fake_world(opts)
    opts = opts or {}
    local next_id = opts.start_id or 500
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
            LinearVelocity = new_vec3(0, 0, 0),
            AngularVelocity = new_vec3(0, 0, 0),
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
                    opts = anim_opts,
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

function M.with_fake_engine(world, fn, quat_override)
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
                return make_quat(x, y, z, w, rx, ry, rz)
            end,
        })
    end
    rawset(_G, 'Color', { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end })
    local results = { pcall(fn) }
    for key, value in pairs(saved) do rawset(_G, key, value) end
    if not results[1] then error(results[2]) end
    return table.unpack(results, 2)
end

function M.reset_hosts()
    MgrFishCarrier.carriers = {}
    MgrFishCarrier.subscribers = {}
    FishAnimation.records = {}
    return MgrFishCarrier
end

function M.approx(a, b, eps)
    return math.abs(a - b) <= (eps or 1e-3)
end

function M.new_fish_harness(opts)
    opts = opts or {}
    M.reset_hosts()
    local world = M.new_fake_world(opts.world_opts)
    local clock = SpokeClock.new(opts.now or 10.0)
    local tree = Fish.new({ clock = clock })
    tree.World = world
    tree.CreateUnit = function(kind, props) return world:CreateUnit(kind, props) end
    if opts.combat then
        tree.publish_bite = function() end
        tree.combat_publisher = function() end
    end
    local player = {
        UserId = opts.user_id or 1,
        Character = {
            Position = new_vec3(0, 1, 0),
            Rotation = quat_from_euler_zxy(0, 0, 0),
            Controller = { Health = 100, Lift = function() end },
        },
    }
    tree.players = function() return { player } end
    return world, clock, tree, player
end

return M
