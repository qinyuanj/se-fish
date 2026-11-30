-- CRAP 清理第二轮 slice-08：common/math_water_judge.lua 校验与诊断拆分后的行为守护。
-- 既有 water_judge_test / zone_scene_125_test 已经钉住「SurfaceY 缺失、HalfXZ 非正、有限性、重名、
-- 缺实体/重名/错位」这几条与配置真值；这里只补拆分后新露出来的分支：
--   check_id / check_center 的必填校验、非 table 水区、长方形尺寸只给一半、
--   诊断里没配 Scene 的区只进 pending 不看实体、期望实体没写 Position 不算错位、
--   以及快照位置是 NaN 时按错位报（有限性检查在诊断侧同样生效）。
local Judge = require('common.math_water_judge')

describe('TestMathWaterJudgeSplit', function()
    it('test_build_rejects_a_zone_that_is_not_a_table', function()
        assert.error_matches(function() Judge.build({ 'fishPond' }) end, '不是 table', nil, true)
    end)

    it('test_build_rejects_a_zone_without_id', function()
        assert.error_matches(function()
            Judge.build({ { Center = { x = 0, z = 0 }, HalfXZ = 1, SurfaceY = 2 } })
        end, '缺 Id', nil, true)
        assert.error_matches(function()
            Judge.build({ { Id = '', Center = { x = 0, z = 0 }, HalfXZ = 1, SurfaceY = 2 } })
        end, '缺 Id', nil, true)
    end)

    it('test_build_rejects_a_center_without_numeric_axes', function()
        assert.error_matches(function()
            Judge.build({ { Id = 'a', Center = { x = 0 }, HalfXZ = 1, SurfaceY = 2 } })
        end, 'Center', nil, true)
        assert.error_matches(function()
            Judge.build({ { Id = 'a', Center = 'pond', HalfXZ = 1, SurfaceY = 2 } })
        end, 'Center', nil, true)
    end)

    it('test_build_rejects_a_half_given_alone_or_negative', function()
        assert.error_matches(function()
            Judge.build({ { Id = 'a', Center = { x = 0, z = 0 }, HalfX = 2, SurfaceY = 2 } })
        end, 'HalfX/HalfZ', nil, true)
        assert.error_matches(function()
            Judge.build({ { Id = 'a', Center = { x = 0, z = 0 }, HalfX = -2, HalfZ = 2, SurfaceY = 2 } })
        end, 'HalfX/HalfZ', nil, true)
    end)

    it('test_inspect_scene_pends_a_zone_without_a_scene', function()
        local report = Judge.inspect_scene({ { Id = 'noScene', Name = '无名区' } }, {})
        assert.same({ 'noScene' }, report.pending_zones)
        assert.same({}, report.issues)
        assert.is_true(report.entities_match)
    end)

    it('test_inspect_scene_ignores_entities_without_an_expected_position', function()
        local zones = { { Id = 'lake', Name = '湖', Scene = { State = 'resolved',
            Entities = { { Name = 'Marker' } } } } }
        local report = Judge.inspect_scene(zones, { { Name = 'Marker' } })
        assert.same({}, report.issues)
        assert.is_true(report.entities_match)
        assert.same({}, report.pending_zones)
    end)

    it('test_inspect_scene_reports_a_non_finite_snapshot_position', function()
        local zones = { { Id = 'lake', Name = '湖', Scene = { State = 'resolved',
            Entities = { { Name = 'CrabWater', Position = { x = 1, y = 2, z = 3 } } } } } }
        local report = Judge.inspect_scene(zones, {
            { Name = 'CrabWater', Position = { x = 1, y = 0 / 0, z = 3 } },
        })
        assert.same({ { ZoneId = 'lake', zone_name = '湖', Name = 'CrabWater', code = 'position' } },
            report.issues)
        assert.is_false(report.entities_match)
    end)
end)
