-- 树林岛精英 / 首领战斗边界回归（常规招式与逃跑时限已由 spec/12_boss_moves_ranged_dive_test 与 server_fish_tree_309_test 接手）。
-- 保留独有边界：追击位移失败日志、高跃中段/末帧位移失败取消、翻滚接触实际位置与秒槽去重。
local FishCombat = require('tests.support.fish_combat')

local function vec(x, y, z) return { x = x, y = y, z = z } end

-- 放下鱼并把目标玩家摆到鱼身 (0, dz) 处；返回鱼与伤害记录表
local function drop(env, fishId, dz)
    env:prepare()
    local damages = {}
    env.player.Character.Controller.Health = 9000
    env.player.Character.Controller.TakeDamage = function(_, d) damages[#damages + 1] = d end
    local fish = env:held_fish(env.player, fishId)
    env.mgr:drop(env.player)
    assert.are.equal('combat', fish.State)
    local p = fish.carrier.body.Position
    env.player.Character.Position = vec(p.x, 2, p.z + (dz or 2))
    env.other.Character.Controller.Health = 0
    return fish, damages
end

-- 把载体 Body 换成「写 Position 会报错、其余透传」的代理，模拟引擎位移失败（真实边界）。
local function breakPosition(fish)
    local real = fish.carrier.body
    fish.carrier.body = setmetatable({}, {
        __index = function(_, key)
            if key == 'Position' then return real.Position end
            return real[key]
        end,
        __newindex = function(_, key, value)
            if key == 'Position' then error('position-write-failed') end
            real[key] = value
        end,
    })
end

describe('TestForestCombat', function()
    local env

    before_each(function()
        env = FishCombat.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    it('test_chase_failure_logs_module_operation_fish_and_error', function()
        for _, id in ipairs({ 'fish31Elite', 'fish32Boss' }) do
            local fish, damages = drop(env, id, 20)
            env.now = 0
            env.mgr:update()
            breakPosition(fish)
            local savedPrint, lines = _G.print, {}
            -- Busted 把案例体放在沙箱 _ENV 里（写全局只进 context.env），
            -- 业务模块用的是真 _G，因此采集日志必须显式写 _G.print。
            _G.print = function(...)
                local words = {}
                for _, value in ipairs({ ... }) do words[#words + 1] = tostring(value) end
                lines[#lines + 1] = table.concat(words, ' ')
            end
            env.now = 1
            local ok, err = pcall(function() env.mgr:update() end)
            _G.print = savedPrint
            assert.is_true(ok, tostring(err))
            local text = table.concat(lines, '\n')
            assert.matches('[FishTree]', text, nil, true)
            assert.matches('追击位移失败', text, nil, true)
            assert.matches('fish=' .. tostring(fish.Id), text, nil, true)
            assert.matches('position-write-failed', text, nil, true)
            assert.same({}, damages)
            env.mgr:remove(fish)
        end
    end)

    it('test_jump_displacement_failure_cancels_without_landing_damage', function()
        -- 高跃位移失败：末帧与中段两条分支都要取消招式 / 收起预警，且不按预定落点结算；
        -- 中段取消后到点也不得补结算（末帧边界保留）。
        for _, case in ipairs({ { name = '末帧', progress = 1 }, { name = '中段', progress = 0.5 } }) do
            env.now = 0 -- 每条鱼都从同一时刻掉落：高跃 50 秒节拍按掉落时刻起算
            local fish, damages = drop(env, 'fish31Elite', 20)
            local savedRandom = math.random
            math.random = function() return 0 end
            env.mgr:update()
            env.now = 50
            env.mgr:update()
            assert.are.equal('jump', fish.Move.Name)
            local dest = fish.Move.destination
            math.random = savedRandom
            env.player.Character.Position = vec(dest.x, 2, dest.z) -- 落点范围内有玩家
            breakPosition(fish)
            env.now = 50 + 1.5 * case.progress
            env.mgr:update() -- 位移失败帧
            assert.is_nil(fish.Move, case.name .. '位移失败必须取消招式 / 收起预警')
            assert.same({}, damages, case.name .. '位移失败不得按预定落点结算落地伤害')
            if case.progress < 1 then
                env.now = 50 + 1.5
                env.mgr:update() -- 到点也不得补结算
                assert.same({}, damages, '取消后不得补结算落地伤害')
            end
            env.mgr:remove(fish)
        end
    end)

    it('test_roll_contact_uses_actual_position_when_chase_fails', function()
        local fish = drop(env, 'fish32Boss', 20)
        env.other.Character.Controller.Health = 9000
        local rolled = {}
        env.other.Character.Controller.TakeDamage = function(_, d) rolled[#rolled + 1] = d end
        env.now = 0
        env.mgr:update()
        local start = fish.carrier.body.Position
        -- 第二名玩家摆在「本该滚到」的位置（追击路径中段）
        env.other.Character.Position = vec(start.x, 2, start.z + 10)
        breakPosition(fish) -- 位移失败：鱼实际没有滚过去
        env.now = 1
        env.mgr:update()
        assert.same({}, rolled, '位移失败不得按未到达的滚动路径结算接触')
    end)

    it('test_shark_roll_contact_25_dedup_per_second_slot', function()
        local fish = drop(env, 'fish32Boss', 20) -- 目标玩家在 20 米外
        local body = fish.carrier.body
        env.other.Character.Controller.Health = 9000
        local rolled = {}
        env.other.Character.Controller.TakeDamage = function(_, d) rolled[#rolled + 1] = d end
        -- 仇恨落在远处玩家：追击目标仍是 player，贴身的 other 被“滚到”
        env.mgr:note_damage(fish, env.player, 30)
        env.other.Character.Position = vec(body.Position.x, 2, body.Position.z + 2)
        env.now = 0
        env.mgr:update()
        env.now = 0.1
        env.mgr:update() -- 首个真实滚动帧才结算接触
        assert.same({ 25 }, rolled)
        env.mgr:update() -- 同秒槽重复帧不重复结算
        assert.same({ 25 }, rolled)
        -- 下一秒槽再结算一次
        env.other.Character.Position = vec(body.Position.x, 2, body.Position.z + 2)
        env.now = 1
        env.mgr:update()
        assert.same({ 25, 25 }, rolled)
    end)

    it('test_shark_roll_contact_hits_the_single_chased_target', function()
        local fish, damages = drop(env, 'fish32Boss', 20) -- other 已倒下，唯一玩家就是目标
        env.now = 0
        env.mgr:update() -- 首帧 dt=0 不位移
        assert.same({}, damages)
        env.now = 2
        env.mgr:update() -- 翻滚 17.5 米贴到咬距边缘：滚到唯一玩家
        assert.same({ 25 }, damages, '单人追击也要结算翻滚接触伤害')
        assert.is_nil(fish.Move, '接触伤害是独立段，不与扫头同帧并发')
    end)
end)
