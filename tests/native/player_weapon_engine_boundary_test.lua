-- 武器模块的引擎边界行为：射线参数构造、在线玩家列表读取失败时的爆炸结算。
-- 只断言外部可观察结果：射线入参、伤害落点与金额、回复 ok、日志文本。
local Weapon = require('tests.support.weapon_world')

describe('TestPlayerWeaponEngineBoundary', function()
    local ctx
    local saved_params
    local saved_print
    local logs

    local function has_log(fragment)
        for _, line in ipairs(logs) do
            if string.find(line, fragment, 1, true) then return true end
        end
        return false
    end

    -- 火箭筒：命中墙体无直接目标，落点溅射仍按 5 米 100 结算。
    local function fire_rocket_at_wall()
        ctx:equip(ctx.player, 'item142')
        ctx.fish_unit.Fish[1] = { Id = 1, carrier = { body = { Position = { x = 0, y = 0, z = 0 } } } }
        ctx.rayHit = { Instance = {}, Position = { x = 0, y = 0, z = 0 } }
        local reply = ctx:attack(ctx.player)
        assert.is_true(reply.ok)
    end

    before_each(function()
        ctx = Weapon.new()
        ctx:set_up()
        saved_params = rawget(_G, 'RaycastParams')
        saved_print = rawget(_G, 'print')
        logs = {}
        _G.print = function(...)
            local parts = {}
            for index = 1, select('#', ...) do parts[#parts + 1] = tostring((select(index, ...))) end
            logs[#logs + 1] = table.concat(parts, '\t')
        end
    end)

    after_each(function()
        _G.RaycastParams = saved_params
        _G.print = saved_print
        ctx:tear_down()
    end)

    it('射线参数过滤自身角色，避免自伤判定', function()
        _G.RaycastParams = { New = function() return {} end }
        ctx:equip(ctx.player, 'item137')
        assert.is_true(ctx:attack(ctx.player).ok)
        assert.same({ ctx.player.Character }, ctx.lastRay.params.FilterDescendantsInstances)
    end)

    it('射线参数构造失败仍按无参数射线结算命中', function()
        _G.RaycastParams = { New = function() error('params unavailable') end }
        ctx:equip(ctx.player, 'item137')
        ctx.rayHit = { Instance = ctx.other.Character, Position = { x = 0, y = 2, z = 1 } }
        assert.is_true(ctx:attack(ctx.player).ok)
        assert.is_nil(ctx.lastRay.params)
        assert.is_true(has_log('RaycastParams.New 失败'))
        assert.same(1, #ctx.applied)
        assert.same(ctx.other, ctx.applied[1].target)
    end)

    it('在线玩家列表读取异常时爆炸仍结算半径内鱼类', function()
        ctx.players_service.GetPlayers = function() error('players unavailable') end
        fire_rocket_at_wall()
        assert.is_true(has_log('radial_damage 读取在线玩家失败'))
        assert.same(1, #ctx.applied)
        assert.same(ctx.fish_unit.Fish[1].carrier, ctx.applied[1].target)
        assert.same(100, ctx.applied[1].amount)
    end)

    it('在线玩家列表返回非表时按空列表结算并记录类型', function()
        ctx.players_service.GetPlayers = function() return nil end
        fire_rocket_at_wall()
        assert.is_true(has_log('radial_damage 读取在线玩家失败'))
        assert.is_true(has_log('invalid=nil'))
        assert.same(1, #ctx.applied)
        assert.same(ctx.fish_unit.Fish[1].carrier, ctx.applied[1].target)
    end)
end)
