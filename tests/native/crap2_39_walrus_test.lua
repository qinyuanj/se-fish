-- CRAP 切片 39：海象突击节拍与冲锋结算的两条边界（拆分 helper 后行为不变）。
-- 失败方式先列：
--   1. 突击节拍到点却没有可命中目标时照样起手，或把节拍白白消耗掉——目标恢复后要再等 40 秒；
--   2. 冲锋途中目标倒下仍按预定走廊结算伤害，人已经倒下还被补一刀；
--   3. 目标恢复可命中后没有在下一帧立刻起手。
local FishCombat = require('tests.support.fish_combat')

local function vec(x, y, z) return { x = x, y = y, z = z } end

--- 放下精英海象并把目标玩家摆到鱼身前 dz 米处；返回鱼与伤害记录表。
local function dropElite(env, dz)
    env:prepare()
    local damages = {}
    env.player.Character.Controller.Health = 9000
    env.player.Character.Controller.TakeDamage = function(_, d) damages[#damages + 1] = d end
    local fish = env:held_fish(env.player, 'fish39Elite')
    env.mgr:drop(env.player)
    assert.are.equal('combat', fish.State)
    local p = fish.carrier.body.Position
    env.player.Character.Position = vec(p.x, 2, p.z + (dz or 2))
    env.other.Character.Controller.Health = 0
    return fish, damages
end

--- 推进到突击预警起手并返回 charge move（40 秒帧可能压着上一记甩头的预警，做有界等待）。
local function startCharge(env, fish)
    for t = 0.5, 39.5, 0.5 do env.now = t env.mgr:update() end
    env.now = 40
    env.mgr:update()
    for _ = 1, 50 do
        if fish.Move and fish.Move.Name == 'charge' then break end
        env.now = env.now + 0.1
        env.mgr:update()
    end
    assert.are.equal('charge', fish.Move and fish.Move.Name, '40 秒节拍没有起手突击')
    return fish.Move
end

describe('CRAP 切片 39 海象突击边界', function()
    local env

    before_each(function()
        env = FishCombat.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    it('突击节拍到点没有可命中目标时不起手也不消耗节拍', function()
        local fish = dropElite(env, 2)
        local beat = fish.ChargeAt
        assert.is_not.is_nil(beat, '精英海象没有突击节拍')
        env.player.Character.Controller.Health = 0 -- 唯一目标倒在节拍之前：候选为空

        for t = 0.5, 39.5, 0.5 do env.now = t env.mgr:update() end
        env.now = beat
        env.mgr:update()
        assert.is_nil(fish.Move, '没有可命中目标时不得起手突击')
        assert.are.equal(beat, fish.ChargeAt, '空转消耗了突击节拍，目标恢复后要再等一整轮')

        env.player.Character.Controller.Health = 9000
        local p = fish.carrier.body.Position
        env.player.Character.Position = vec(p.x, 2, p.z + 2)
        env.now = beat + 0.1
        env.mgr:update()
        assert.are.equal('charge', fish.Move and fish.Move.Name, '目标恢复可命中后没有在下一帧起手')
    end)

    it('冲锋途中目标倒下不再结算伤害，照常走到收招帧', function()
        local fish, damages = dropElite(env, 20)
        local move = startCharge(env, fish)
        for i = #damages, 1, -1 do damages[i] = nil end -- 起手前的甩头伤害不参与冲锋断言
        local bp = fish.carrier.body.Position
        env.player.Character.Position = vec(bp.x, 2, bp.z + 10) -- 冲锋走廊正中间

        env.now = move.windup_at + 0.2 -- 冲程 4 米，还没走到人身上
        env.mgr:update()
        assert.same({}, damages, '没走到人身上就结算了伤害')

        env.player.Character.Controller.Health = 0 -- 走廊上倒下
        env.now = move.strike_at + 0.1 -- 冲程已覆盖整条走廊
        env.mgr:update()
        assert.is_nil(fish.Move, '冲锋走完没有照常收招')
        assert.same({}, damages, '倒下后整段冲锋都在补结算伤害')
    end)
end)
