-- slice-34 定向用例：钉住 common/damage_notice.lua 拆出的校验辅助路径。
-- 覆盖点：数值有效性（类型/NaN/正负无穷）、目标 id 与位置守卫、非正伤害不发布、
-- 高度归一（非数字/非正数/无穷）、默认目标类型与暴击标记、位置拷贝、publish 广播。
local DamageNotice = require('common.damage_notice')

describe('伤害飘字载荷（slice-34 拆分路径）', function()
    local pos = { x = 1, y = 2, z = 3 }

    it('test_valid_payload_shape', function()
        local payload = DamageNotice.from_health(7, 100, 40, pos, true, 'boss', 1.5)
        assert.same({ target_type = 'boss', target_id = 7, amount = 60,
            position = { x = 1, y = 2, z = 3 }, height = 1.5, critical = true }, payload)
        assert.is_not(payload.position, pos) -- 位置是拷贝，不是同一张表
    end)

    it('test_defaults_for_optional_fields', function()
        local payload = DamageNotice.from_health(7, 30, 10, pos, nil, nil, nil)
        assert.same('fish', payload.target_type)
        assert.is_nil(payload.height)
        assert.same(false, payload.critical)
        assert.same(20, payload.amount)
    end)

    it('test_rejects_invalid_numbers', function()
        local nan = 0 / 0
        assert.is_nil(DamageNotice.from_health(7, '100', 10, pos))
        assert.is_nil(DamageNotice.from_health(7, 100, '10', pos))
        assert.is_nil(DamageNotice.from_health(7, nan, 10, pos))
        assert.is_nil(DamageNotice.from_health(7, 100, nan, pos))
        assert.is_nil(DamageNotice.from_health(7, math.huge, 10, pos))
        assert.is_nil(DamageNotice.from_health(7, 100, -math.huge, pos))
    end)

    it('test_rejects_bad_target_id_or_position', function()
        assert.is_nil(DamageNotice.from_health('7', 100, 10, pos))
        assert.is_nil(DamageNotice.from_health(nil, 100, 10, pos))
        assert.is_nil(DamageNotice.from_health(7, 100, 10, nil))
    end)

    it('test_non_positive_amount_is_not_published', function()
        assert.is_nil(DamageNotice.from_health(7, 40, 40, pos))
        assert.is_nil(DamageNotice.from_health(7, 10, 100, pos))
        assert.is_nil(DamageNotice.from_health(7, -5, -10, pos)) -- 负血量先夹到 0
        assert.same(5, DamageNotice.from_health(7, 5, -10, pos).amount)
    end)

    it('test_height_is_normalised', function()
        assert.is_nil(DamageNotice.from_health(7, 100, 40, pos, false, 'fish', 0).height)
        assert.is_nil(DamageNotice.from_health(7, 100, 40, pos, false, 'fish', -1).height)
        assert.is_nil(DamageNotice.from_health(7, 100, 40, pos, false, 'fish', math.huge).height)
        assert.is_nil(DamageNotice.from_health(7, 100, 40, pos, false, 'fish', '2').height)
        assert.same(0.1, DamageNotice.from_health(7, 100, 40, pos, false, 'fish', 0.1).height)
    end)

    it('test_publish_broadcasts_to_clients', function()
        local saved = package.loaded['common.re_util']
        local fired = {}
        package.loaded['common.re_util'] = { get_re = function(_, name)
            return { FireAllClients = function(_, payload) fired[#fired + 1] = { name, payload } end,
                __name = name }
        end }
        local ok, err = pcall(DamageNotice.publish, { amount = 1 })
        package.loaded['common.re_util'] = saved
        assert.is_true(ok, tostring(err))
        assert.same(1, #fired)
        assert.same({ amount = 1 }, fired[1][2])
    end)
end)
