-- 沙滩岛精英 / 首领战斗边界回归（常规招式与逃跑时限已由 spec/12_boss_moves_ranged_dive_test 与 server_fish_tree_309_test 接手）。
-- 保留独有边界：位移失败取消与日志、前摇目标死亡取消、冲锋跨帧去重/离路径未命中/锁朝向。
local FishCombat = require('tests.support.fish_combat')
local GameCfg = require('common.rules.game_cfg')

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

local function walrusParams() return GameCfg.FishCombat.walrus end

-- 推进到 40 秒突击节拍并等预警起手（40 秒帧可能压着上一记甩头的预警，做有界等待）；
-- 返回起手的 charge move 与鱼身位置（预警 / 冲锋期间位置不变）。
local function startCharge(env, fish)
    for t = 0.5, 39.5, 0.5 do env.now = t env.mgr:update() end
    env.now = 40
    env.mgr:update()
    local guard = 0
    while (not fish.Move or fish.Move.Name ~= 'charge') and guard < 50 do
        env.now = env.now + 0.1
        env.mgr:update()
        guard = guard + 1
    end
    assert.is_not.is_nil(fish.Move, '40 秒起到突击预警')
    assert.are.equal('charge', fish.Move.Name)
    return fish.Move, fish.carrier.body.Position
end

-- 采集 _G.print 输出（位移失败日志的验收证据）
local function capturePrint()
    local saved, lines = _G.print, {}
    _G.print = function(...)
        local words = {}
        for _, value in ipairs({ ... }) do words[#words + 1] = tostring(value) end
        lines[#lines + 1] = table.concat(words, ' ')
    end
    return saved, lines
end

describe('TestBeachCombat', function()
    local env

    before_each(function()
        env = FishCombat.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    -- ===== 虎鲸 =====

    -- 位移失败日志：追击失败（虎鲸 / 海象同口径）与海象突击位移失败都必须带模块名、鱼 id 与引擎错误
    it('test_displacement_failures_log_module_fish_and_error', function()
        for _, fishId in ipairs({ 'fish40Boss', 'fish39Elite' }) do
            local fish, damages = drop(env, fishId, 20)
            env.now = 0
            env.mgr:update()
            breakPosition(fish)
            local savedPrint, lines = capturePrint()
            env.now = 1
            local ok, err = pcall(function() env.mgr:update() end)
            _G.print = savedPrint
            assert.is_true(ok, tostring(err))
            local text = table.concat(lines, '\n')
            assert.matches('[Fish]', text, nil, true)
            assert.matches('追击位移失败', text, nil, true)
            assert.matches('fish=' .. tostring(fish.Id), text, nil, true)
            assert.matches('position-write-failed', text, nil, true)
            assert.same({}, damages)
            env.mgr:remove(fish)
        end
        -- 海象还有独立的突击位移失败日志
        local chargeFish, chargeDamages = drop(env, 'fish39Elite', 20)
        local move = startCharge(env, chargeFish)
        chargeDamages = {}
        breakPosition(chargeFish)
        local savedPrint, lines = capturePrint()
        env.now = move.at + GameCfg.FishCombat.walrus.ChargeWindupSec + 0.2
        local ok, err = pcall(function() env.mgr:update() end)
        _G.print = savedPrint
        assert.is_true(ok, tostring(err))
        local text = table.concat(lines, '\n')
        assert.matches('[Fish]', text, nil, true)
        assert.matches('突击位移失败', text, nil, true)
        assert.matches('fish=' .. tostring(chargeFish.Id), text, nil, true)
        assert.matches('position-write-failed', text, nil, true)
        assert.same({}, chargeDamages)
    end)

    it('test_orca_leap_displacement_failure_cancels_without_landing_damage', function()
        local fish, damages = drop(env, 'fish40Boss', 20)
        local savedRandom = math.random
        math.random = function() return 0 end
        for t = 0.5, 24.5, 0.5 do env.now = t env.mgr:update() end
        env.now = 25
        env.mgr:update()
        local guard = 0
        while (not fish.Move or fish.Move.Name ~= 'jump') and guard < 50 do
            env.now = env.now + 0.1
            env.mgr:update()
            guard = guard + 1
        end
        math.random = savedRandom
        assert.are.equal('jump', fish.Move.Name)
        local dest = fish.Move.destination
        damages = {}
        env.player.Character.Position = vec(dest.x, 2, dest.z) -- 落点范围内有玩家
        breakPosition(fish)
        env.now = 25 + 1.5 * 0.5
        env.mgr:update() -- 飞行中段位移失败
        assert.is_nil(fish.Move, '中段位移失败必须取消招式 / 收起预警')
        assert.same({}, damages, '位移失败不得按预定落点结算落地伤害')
        env.now = 25 + 1.5
        env.mgr:update()
        assert.same({}, damages, '取消后不得补结算落地伤害')
    end)

    -- ===== 海象 =====

    it('test_walrus_charge_cancels_when_target_dies_during_windup', function()
        local fish, damages = drop(env, 'fish39Elite', 20)
        local move = startCharge(env, fish)
        damages = {}
        env.player.Character.Controller.Health = 0
        env.now = move.at + walrusParams().ChargeWindupSec - 0.5
        env.mgr:update()
        assert.is_nil(fish.Move, '前摇目标失效必须立即取消突击')
        assert.same({}, damages, '取消的突击不得结算伤害')
        env.now = move.at + walrusParams().ChargeWindupSec + 0.5
        env.mgr:update()
        assert.same({}, damages, '取消后到达原定冲锋时间也不得补结算')
    end)

    it('test_walrus_charge_deduplicates_player_across_frames', function()
        local fish, damages = drop(env, 'fish39Elite', 20)
        local params = walrusParams()
        local move, bp = startCharge(env, fish)
        damages = {}
        env.player.Character.Controller.TakeDamage = function(_, d) damages[#damages + 1] = d end
        env.player.Character.Position = vec(bp.x, 2, bp.z + 2)
        env.now = move.at + params.ChargeWindupSec + 0.1
        env.mgr:update()
        assert.same({ 120 }, damages, '玩家进入突击走廊时结算一次')
        env.now = move.at + params.ChargeWindupSec + 0.2
        env.mgr:update()
        assert.same({ 120 }, damages, '同一玩家连续两帧处于接触范围仍只结算一次')
        env.now = move.strike_at + 0.1
        env.mgr:update()
        assert.same({ 120 }, damages, '收招帧不得重复结算同一玩家')
    end)

    it('test_walrus_charge_displacement_failure_cancels_without_damage', function()
        local fish, damages = drop(env, 'fish39Elite', 20)
        local params = walrusParams()
        local move, bp = startCharge(env, fish)
        damages = {}
        env.player.Character.Position = vec(bp.x, 2, bp.z + 10) -- 冲锋路径上
        breakPosition(fish) -- 引擎拒绝位移
        env.now = move.at + params.ChargeWindupSec + 0.2
        env.mgr:update()
        assert.is_nil(fish.Move, '突击位移失败必须取消招式 / 收起预警')
        assert.same({}, damages, '位移失败不得按预定冲锋路径结算伤害')
        env.now = 43
        env.mgr:update()
        assert.same({}, damages, '取消后不得补结算')
    end)

    it('test_walrus_charge_misses_player_off_path', function()
        local fish, damages = drop(env, 'fish39Elite', 20)
        local move, bp = startCharge(env, fish)
        damages = {}
        -- 路径外侧 5 米（> 接触距离 2.5）：不得被冲锋撞到
        env.player.Character.Position = vec(bp.x + 5, 2, bp.z + 10)
        env.now = move.at + GameCfg.FishCombat.walrus.ChargeWindupSec + 0.3
        env.mgr:update()
        env.now = fish.Move.strike_at + 0.1
        env.mgr:update()
        assert.same({}, damages, '路径外的玩家不得被冲锋撞到')
    end)

    it('test_walrus_charge_windup_locks_facing', function()
        -- 突击预警期间锁定朝向：目标挪开也不转头（直线冲锋不是跟踪导弹）
        local fish, damages = drop(env, 'fish39Elite', 20)
        local params = walrusParams()
        local move, bp = startCharge(env, fish)
        damages = {}
        assert.near(1, fish.facing.z, 1e-9, '起手朝向锁定 +z')
        env.player.Character.Position = vec(bp.x, 2, bp.z - 10) -- 预警中挪到身后（仍活着）
        env.now = move.at + params.ChargeWindupSec + 0.2
        env.mgr:update()
        assert.near(1, fish.facing.z, 1e-9, '预警 / 冲锋期间不跟着目标转头')
        env.now = fish.Move.strike_at + 0.1
        env.mgr:update()
        assert.same({}, damages, '挪到身后的目标不得被冲锋撞到')
        assert.near(params.ChargeDistance, fish.carrier.body.Position.z - bp.z, 1e-6)
    end)

    it('突击节拍到点没有可命中目标时不起手也不消耗节拍', function()
        local fish = drop(env, 'fish39Elite', 2)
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
        local fish, damages = drop(env, 'fish39Elite', 20)
        local move, bp = startCharge(env, fish)
        for i = #damages, 1, -1 do damages[i] = nil end -- 起手前的甩头伤害不参与冲锋断言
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
