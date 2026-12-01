-- 战斗预警几何边界行为测试。
local Geometry = require('client.views.fish_warning_geometry')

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

    it('线段落点与 yaw 不一致时左右边界仍垂直于真实方向且半宽精确等于 width', function()
        local cases = {
            { yaw = 0, landing = { x = 10, y = 0, z = 0 }, width = 3 },
            { yaw = 0, landing = { x = 6, y = 0, z = 8 }, width = 2.5 },
            { yaw = math.pi / 2, landing = { x = -3, y = 0, z = 4 }, width = 4 },
        }
        for _, c in ipairs(cases) do
            local geom = Geometry.warn({
                position = { x = 0, y = 0, z = 0 }, range = 5, yaw = c.yaw,
                landingPoint = c.landing, width = c.width,
            }, 'line')
            local len = math.sqrt(c.landing.x ^ 2 + c.landing.z ^ 2)
            local hx, hz = c.landing.x / len, c.landing.z / len
            -- 首组左右边界（edges[1], edges[2]）与中心点（edges[3]），末组同理
            local pairs_to_check = {
                { geom.edges[1], geom.edges[2] },
                { geom.edges[#geom.edges - 2], geom.edges[#geom.edges - 1] },
            }
            for _, pair in ipairs(pairs_to_check) do
                local l, r = pair[1], pair[2]
                local dx, dz = r.x - l.x, r.z - l.z
                local span = math.sqrt(dx * dx + dz * dz)
                approx(span, c.width * 2)
                approx(dx * hx + dz * hz, 0)
            end
        end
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
