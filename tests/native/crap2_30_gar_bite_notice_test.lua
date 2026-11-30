-- CRAP 清理第二轮 slice-30：common/gar_bite_notice.lua 的 valid 拆分行为守护。
-- 覆盖点：鱼编号必须是有限非 0 整数、kind 只有 clear 与 lock、可选宽度的缺省与非法值、
-- lock 的位置三元组/朝向/射程/时长各分支，顺序与拆分前一致。

local GarBiteNotice = require('common.gar_bite_notice')

local function lock(over)
    local payload = { kind = 'lock', fishId = 3, yaw = 0.5, range = 6, duration = 2,
        position = { x = 1, y = 2, z = 3 } }
    for k, v in pairs(over or {}) do payload[k] = v end
    return payload
end

describe('咬击预警载荷校验', function()
    it('非 table 一律拒绝', function()
        assert.is_false(GarBiteNotice.valid(nil))
        assert.is_false(GarBiteNotice.valid('lock'))
        assert.is_false(GarBiteNotice.valid(7))
    end)

    it('鱼编号必须是有限非 0 整数', function()
        assert.is_false(GarBiteNotice.valid({ kind = 'clear' }))
        assert.is_false(GarBiteNotice.valid({ kind = 'clear', fishId = 0 }))
        assert.is_false(GarBiteNotice.valid({ kind = 'clear', fishId = 1.5 }))
        assert.is_false(GarBiteNotice.valid({ kind = 'clear', fishId = 1 / 0 }))
        assert.is_false(GarBiteNotice.valid({ kind = 'clear', fishId = 0 / 0 }))
        assert.is_false(GarBiteNotice.valid({ kind = 'clear', fishId = '3' }))
        assert.is_true(GarBiteNotice.valid({ kind = 'clear', fishId = 12, reason = 'bite' }))
    end)

    it('kind 只有 clear 与 lock 两种', function()
        assert.is_false(GarBiteNotice.valid({ fishId = 3 }))
        assert.is_false(GarBiteNotice.valid({ fishId = 3, kind = 'bite' }))
        assert.is_false(GarBiteNotice.valid({ fishId = 3, kind = 1 }))
    end)

    it('clear 只校验编号，不要求几何字段', function()
        assert.is_true(GarBiteNotice.valid({ kind = 'clear', fishId = 3 }))
    end)

    it('width 缺省合法，给了就必须是正有限数', function()
        assert.is_true(GarBiteNotice.valid(lock()))
        assert.is_true(GarBiteNotice.valid(lock({ width = 12 })))
        assert.is_false(GarBiteNotice.valid(lock({ width = 0 })))
        assert.is_false(GarBiteNotice.valid(lock({ width = -2 })))
        assert.is_false(GarBiteNotice.valid(lock({ width = 0 / 0 })))
        assert.is_false(GarBiteNotice.valid(lock({ width = '12' })))
    end)

    it('lock 的位置必须是有限三元组', function()
        local no_position = lock()
        no_position.position = nil
        assert.is_false(GarBiteNotice.valid(no_position))
        assert.is_false(GarBiteNotice.valid(lock({ position = { x = 0 / 0, y = 0, z = 0 } })))
        assert.is_false(GarBiteNotice.valid(lock({ position = { x = 0, y = 1 / 0, z = 0 } })))
        assert.is_false(GarBiteNotice.valid(lock({ position = { x = 0, y = 0 } })))
        assert.is_false(GarBiteNotice.valid(lock({ position = 3 })))
    end)

    it('lock 的朝向是有限数，射程与时长是正有限数', function()
        local no_yaw = lock()
        no_yaw.yaw = nil
        assert.is_false(GarBiteNotice.valid(no_yaw))
        assert.is_false(GarBiteNotice.valid(lock({ yaw = 0 / 0 })))
        assert.is_false(GarBiteNotice.valid(lock({ range = 0 })))
        assert.is_false(GarBiteNotice.valid(lock({ range = 1 / 0 })))
        assert.is_false(GarBiteNotice.valid(lock({ range = '6' })))
        assert.is_false(GarBiteNotice.valid(lock({ duration = 0 })))
        assert.is_false(GarBiteNotice.valid(lock({ duration = -1 })))
        assert.is_true(GarBiteNotice.valid(lock()))
        assert.is_true(GarBiteNotice.valid(lock({ yaw = -0.5, width = 8 })))
    end)

    it('lock 与 clear 的构造器产出都能过校验', function()
        assert.is_true(GarBiteNotice.valid(GarBiteNotice.clear(9, 'miss')))
        assert.is_true(GarBiteNotice.valid(
            GarBiteNotice.lock(9, { x = 1, y = 2, z = 3 }, 0, 1, 6, 45, 2)))
    end)
end)
