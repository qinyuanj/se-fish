-- 战斗预警几何与预警行收集的行为测试（CRAP 切片 17）。
local Geometry = require('client.views.fish_warning_geometry')
local FishCombatView = require('client.views.fish_combat_view')

local function approx(actual, expected)
    assert.is_true(math.abs(actual - expected) < 1e-9, ('期望 %s，实际 %s'):format(expected, actual))
end

local function assert_points_finite(points)
    for _, p in ipairs(points) do
        assert.is_true(p.x == p.x and p.z == p.z)
        assert.is_true(math.abs(p.x) < math.huge and math.abs(p.z) < math.huge)
    end
end

describe('fish_warning_geometry.warn', function()
    it('缺少合法坐标时返回 nil', function()
        assert.is_nil(Geometry.warn(nil, 'circle'))
        assert.is_nil(Geometry.warn('not-a-table', 'cone'))
        assert.is_nil(Geometry.warn({ position = { x = 1, y = 2 } }, 'line'))
        assert.is_nil(Geometry.warn({ position = { x = 0 / 0, y = 1, z = 1 } }, 'circle'))
    end)

    it('圆形按射程铺 8 个等角边界点', function()
        local geom = Geometry.warn({ position = { x = 1, y = 2, z = 3 }, range = 10 }, 'circle')
        assert.are.equal('circle', geom.shape)
        assert.are.equal(8, #geom.edges)
        approx(geom.center.x, 1)
        approx(geom.center.y, 2.1)
        approx(geom.center.z, 3)
        for _, p in ipairs(geom.edges) do
            approx(math.sqrt((p.x - 1) ^ 2 + (p.z - 3) ^ 2), 10)
            approx(p.y, 2.1)
        end
    end)

    it('圆形射程非法时回落到 3', function()
        local geom = Geometry.warn({ position = { x = 0, y = 0, z = 0 }, range = -5 }, 'circle')
        approx(math.sqrt(geom.edges[1].x ^ 2 + geom.edges[1].z ^ 2), 3)
        local geom2 = Geometry.warn({ position = { x = 0, y = 0, z = 0 }, range = 0 / 0 }, 'circle')
        approx(math.sqrt(geom2.edges[1].x ^ 2 + geom2.edges[1].z ^ 2), 3)
    end)

    it('线段无落点时按朝向与射程铺点', function()
        local geom = Geometry.warn({ position = { x = 0, y = 0, z = 0 }, range = 10, yaw = 0 }, 'line')
        assert.are.equal('line', geom.shape)
        assert.are.equal(8, #geom.edges)
        approx(geom.center.z, 5)
        approx(geom.center.y, 0.1)
        assert_points_finite(geom.edges)
    end)

    it('线段有落点时按落点定向定长', function()
        local geom = Geometry.warn({
            position = { x = 0, y = 0, z = 0 }, range = 4, yaw = 0,
            landingPoint = { x = 0, y = 0, z = 20 },
        }, 'line')
        assert.are.equal(12, #geom.edges)
        approx(geom.center.z, 10)
    end)

    it('落点过近时退回朝向与射程', function()
        local geom = Geometry.warn({
            position = { x = 0, y = 0, z = 0 }, range = 10, yaw = 0,
            landingPoint = { x = 0, y = 0, z = 0.00001 },
        }, 'line')
        approx(geom.center.z, 5)
        assert.are.equal(8, #geom.edges)
    end)

    it('线段宽度决定侧向半宽', function()
        local geom = Geometry.warn({ position = { x = 0, y = 0, z = 0 }, range = 10, yaw = 0, width = 4 }, 'line')
        approx(geom.edges[1].x, -4)
        approx(geom.edges[2].x, 4)
    end)

    it('扇形默认半角 60 度并给中心点', function()
        local geom = Geometry.warn({ position = { x = 0, y = 0, z = 0 }, range = 10 }, 'cone')
        assert.are.equal('cone', geom.shape)
        assert.are.equal(7, #geom.edges)
        approx(geom.center.z, 5.5)
        approx(geom.edges[1].x, math.sin(math.rad(-60)) * 5)
        approx(geom.edges[1].z, math.cos(math.rad(-60)) * 5)
    end)

    it('扇形随朝向旋转，非法半角与朝向走默认值', function()
        local geom = Geometry.warn({ position = { x = 0, y = 0, z = 0 }, range = 10, yaw = math.pi / 2 }, 'cone')
        approx(geom.center.x, 5.5)
        local geom2 = Geometry.warn({
            position = { x = 0, y = 0, z = 0 }, range = 10, yaw = 0 / 0, halfAngleDeg = -1,
        }, 'cone')
        assert.are.equal(7, #geom2.edges)
        approx(geom2.center.z, 5.5)
    end)
end)

describe('fish_combat_view.warning_spec', function()
    local spec = FishCombatView.warning_spec()
    local es = { d = function(_, value) return value end }

    local function by_key(list)
        local map = {}
        for _, item in ipairs(list) do map[item._dock_key] = item end
        return map
    end

    it('世界预警做去重复制并加 dock 键', function()
        local list = spec.items(es, {
            world_warnings = {
                { id = 2, position = { x = 0, y = 0, z = 0 }, range = 5 },
                { id = 1, position = { x = 1, y = 0, z = 0 }, range = 5 },
                { id = 1, position = { x = 9, y = 0, z = 9 }, range = 5 },
                'not-a-table',
                { position = { x = 0, y = 0, z = 0 } },
            },
        })
        assert.are.equal(2, #list)
        local map = by_key(list)
        assert.are.equal(0, map['warn:2'].position.x)
        assert.are.equal(1, map['warn:1'].position.x)
        assert.are.equal('warn', map['warn:1']._render_kind)
        assert.are.equal('warn:1', spec.key_of(map['warn:1']))
        assert.is_true(list[1]._dock_key < list[2]._dock_key)
        assert.is_true(map['warn:2'] ~= nil)
    end)

    it('战斗行按在地、非逃逸与位置过滤，再派生弱点与睡眠区', function()
        local list = spec.items(es, {
            fish_combat = {
                warnings = { { id = 7, position = { x = 0, y = 0, z = 0 } } },
                list = {
                    { id = 3, position = { x = 1, y = 2, z = 3 }, yaw = 0,
                      weak_zone = { range = 6, half_angle_deg = 90, ground_offset = 0.2 } },
                    { id = 4, position = { x = 1, y = 2, z = 3 }, grounded = false },
                    { id = 5, position = { x = 1, y = 2, z = 3 }, phase = 'escape' },
                    { id = 6, position = 'origin' },
                    { id = 8, grounded = true },
                    { id = 9, position = { x = 0, y = 0, z = 0 }, state = 'sleeping' },
                    { id = 10, position = { x = 0, y = 0, z = 0 }, wake_at = 120 },
                    { id = 11, position = { x = 0, y = 0, z = 0 }, weak_zone = { range = 0 } },
                },
            },
        })
        local map = by_key(list)
        assert.are.equal(4, #list)
        assert.is_not_nil(map['warn:7'])
        local weak = map['weak:3']
        assert.is_not_nil(weak)
        assert.are.equal('weak', weak._render_kind)
        assert.are.equal(6, weak.range)
        assert.are.equal(90, weak.halfAngleDeg)
        assert.are.equal(0.2, weak.ground_offset)
        assert.is_nil(map['weak:4'])
        assert.is_nil(map['weak:5'])
        assert.is_nil(map['weak:6'])
        assert.is_not_nil(map['sleep:9'])
        assert.are.equal('sleep', map['sleep:9']._render_kind)
        assert.is_not_nil(map['sleep:10'])
        assert.is_nil(map['weak:11'])
        assert.is_nil(map['sleep:11'])
        assert.is_nil(map['warn:4'])
        assert.is_nil(map['warn:5'])
        assert.is_nil(map['warn:11'])
        assert.is_true(list[1]._dock_key < list[#list]._dock_key)
    end)

    it('商店缺字段或非表时返回空列表', function()
        assert.are.equal(0, #spec.items(es, {}))
        assert.are.equal(0, #spec.items(es, { world_warnings = nil, fish_combat = 'bad' }))
        assert.are.equal(0, #spec.items(es, { world_warnings = {}, fish_combat = { list = {} } }))
    end)
end)
