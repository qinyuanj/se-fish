-- 切片 24 行为测试：crab.lua 的 step_king_crab 拆出的 helper（wake_from_stun / jab_slots / jab_hit / step_jab_move / begin_jab）。
-- 与 king_crab_combat_test.lua 分工：那边守节奏与打断，这里专打每刺结算的前置条件
-- （咬距外不结算、收招后冷却未到不起新招）与无目标帧不结算。
local FishCombat = require('tests.support.fish_combat')

-- 与 king_crab_combat_test 的 drop 同形：精英帝王蟹掉在玩家脚下，玩家站进咬距
local function drop(env)
    env:prepare()
    env.player.Character.Controller.Health = 2000
    env.player.Character.Controller.TakeDamage = function() end
    local fish = env:held_fish(env.player, 'fish23Elite')
    env.mgr:drop(env.player)
    assert.are.equal('combat', fish.State)
    local p = fish.carrier.body.Position
    env.player.Character.Position = { x = p.x, y = p.y, z = p.z + 1 }
    env.other.Character.Controller.Health = 0
    return fish
end

describe('TestCrap224KingCrab', function()
    local env

    before_each(function()
        env = FishCombat.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    it('test_jab_strike_needs_target_inside_bite_range', function()
        -- jab_hit 的咬距前置：出咬距的那一刺不结算，回到咬距的下一段照常结算
        local fish = drop(env)
        env.mgr:update()
        assert.are.equal('jab', fish.Move.Name)
        local p = fish.carrier.body.Position
        env.player.Character.Position = { x = p.x, y = p.y, z = p.z + 20 }
        env.now = 0.7
        env.mgr:update()
        assert.are.equal(0, #env.vitalsCalls, '咬距外的一刺不结算')
        env.player.Character.Position = { x = p.x, y = p.y, z = p.z + 1 }
        env.now = 0.9
        env.mgr:update()
        assert.are.equal(1, #env.vitalsCalls, '回到咬距后下一段照常结算')
        assert.are.equal(15, env.vitalsCalls[#env.vitalsCalls][3])
    end)

    it('test_no_new_jab_before_interval_expires', function()
        -- begin_jab 的冷却前置：末刺收招后冷却未到，不起新招也不追击
        local fish = drop(env)
        env.mgr:update()
        env.now = 1.7
        env.mgr:update()
        assert.is_nil(fish.Move, '末刺结算即收招')
        local calls = #env.vitalsCalls
        env.now = 2
        env.mgr:update()
        assert.is_nil(fish.Move, '冷却未到不得起新招')
        assert.are.equal(calls, #env.vitalsCalls)
    end)

    it('test_no_target_frame_strikes_nobody', function()
        -- begin_jab 的无目标分支：掉落后目标失效，本帧不结算任何伤害
        drop(env)
        env.player.Character.Controller.Health = 0
        env.now = 0.1
        env.mgr:update()
        assert.are.equal(0, #env.vitalsCalls)
    end)
end)
