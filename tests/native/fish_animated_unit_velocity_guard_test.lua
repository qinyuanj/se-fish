-- 模拟 SE 引擎 AnimatedUnit（读属性正常、写 LinearVelocity 抛错），
-- 验证活鱼战斗与眩晕/睡眠/水域阶段均经 WorldQuery 容错推进，不抛未捕获异常。
local FishCombat = require('tests.support.fish_combat')
local Islet = require('tests.support.isle_combat')
local GameCfg = require('common.rules.game_cfg')

local function vec(x, y, z) return { x = x, y = y, z = z } end

local function arm_player(player, health)
    local damages = {}
    player.Character.Controller.Health = health
    player.Character.Controller.TakeDamage = function(_, d) damages[#damages + 1] = d end
    return damages
end

local function wrap_animated_unit_body(fish)
    local real = fish.carrier.body
    local stats = { velocity_writes = 0 }
    fish.carrier.body = setmetatable({}, {
        __index = function(_, key) return real[key] end,
        __newindex = function(_, key, value)
            if key == 'LinearVelocity' then
                stats.velocity_writes = stats.velocity_writes + 1
                error('AnimatedUnit 没有成员 LinearVelocity')
            end
            real[key] = value
        end,
    })
    return stats
end

local function drop_combat_fish(env, fish_id, dx, dz)
    env:prepare()
    local damages = arm_player(env.player, 9000)
    local fall_sec = GameCfg.FishUnit.DropFallSec or 0.35
    env.now = -fall_sec - 0.05
    local fish = env:held_fish(env.player, fish_id)
    env.mgr:drop(env.player)
    env.player.Character.Position = vec(999, 2, 999)
    env.other.Character.Position = vec(999, 2, 999)
    env.now = -0.01
    env.mgr:update()
    env.now = 0
    local p = fish.carrier.body.Position
    env.player.Character.Position = vec(p.x + (dx or 0), 2, p.z + (dz or 0))
    local stats = wrap_animated_unit_body(fish)
    return fish, stats, damages
end

local function step_ok(env, at)
    env.now = at
    local ok, err = pcall(function() env.mgr:update() end)
    assert.is_true(ok, tostring(err))
end

describe('AnimatedUnit 拒写 LinearVelocity 容错守卫', function()
    local env

    before_each(function()
        env = FishCombat.new()
        env:set_up()
    end)

    after_each(function()
        env:tear_down()
    end)

    it('test_shrimp_combat_and_stun_cycle_survive_readonly_velocity', function()
        local cfg = GameCfg.FishCombat.shrimp
        local fish, stats = drop_combat_fish(env, 'fish15Elite', 0, 1.5)
        step_ok(env, 0)
        assert.is_not_nil(fish.Move)
        step_ok(env, 0.5)
        step_ok(env, cfg.ActiveSec)
        assert.are.equal('stunned', fish.State)
        step_ok(env, cfg.ActiveSec + 1)
        assert.are.equal('stunned', fish.State)
        step_ok(env, cfg.ActiveSec + cfg.StunSec)
        assert.are.equal('combat', fish.State)
        assert.is_true(stats.velocity_writes > 0)
    end)

    it('test_dragon_dive_and_stun_cycle_survive_readonly_velocity', function()
        local cfg = GameCfg.FishCombat.dragon
        local fish, stats = drop_combat_fish(env, 'fish16Boss', 0, 1.5)
        step_ok(env, 0)
        local rain_at = fish.SpecialAt
        step_ok(env, rain_at)
        assert.are.equal('rain', fish.Move and fish.Move.Name)
        step_ok(env, rain_at + cfg.RainSec)
        assert.are.equal('dive', fish.Move and fish.Move.Name)
        local dive_at = fish.Move.at
        step_ok(env, dive_at + cfg.DiveSec * 0.5)
        assert.is_true(fish.carrier.body.Position.y > fish.Move.Center.y)
        step_ok(env, dive_at + cfg.DiveSec)
        assert.are.equal('stunned', fish.State)
        step_ok(env, dive_at + cfg.DiveSec + cfg.StunSec)
        assert.are.equal('combat', fish.State)
        assert.is_true(stats.velocity_writes > 0)
    end)

    it('test_king_crab_stun_wake_and_crab_boss_survive_readonly_velocity', function()
        local king_cfg = GameCfg.FishCombat.kingCrab
        local king, king_stats = drop_combat_fish(env, 'fish23Elite', 0, 8)
        step_ok(env, 0)
        step_ok(env, 0.5)
        step_ok(env, king_cfg.ActiveSec)
        assert.are.equal('stunned', king.State)
        step_ok(env, king_cfg.ActiveSec + 1)
        assert.are.equal('stunned', king.State)
        step_ok(env, king_cfg.ActiveSec + king_cfg.StunSec)
        assert.are.equal('combat', king.State)
        assert.is_true(king_stats.velocity_writes > 0)
        env.mgr:remove(king)

        local boss_cfg = GameCfg.FishCombat.crabBoss
        local boss, boss_stats = drop_combat_fish(env, 'fish24Boss', 0, 8)
        step_ok(env, 0)
        step_ok(env, 0.5)
        step_ok(env, boss_cfg.SpinSec)
        assert.are.equal('spin', boss.Move and boss.Move.Name)
        step_ok(env, boss_cfg.SpinSec + boss_cfg.SpinDurationSec)
        assert.is_nil(boss.Move)
        assert.is_true(boss_stats.velocity_writes > 0)
    end)

    it('test_eel_discharge_sleep_wake_survives_readonly_velocity', function()
        local cfg = GameCfg.FishCombat.eel
        local casts = 0
        env.mgr.Ability = {
            equip_fish = function() end,
            remove_fish = function() end,
            cast_fish = function() casts = casts + 1; return true end,
        }
        local fish, stats = drop_combat_fish(env, 'eel', 0, 2)
        local t = 0
        for _ = 1, 80 do
            step_ok(env, t)
            if fish.State == 'sleeping' then break end
            t = t + 0.5
        end
        assert.are.equal('sleeping', fish.State)
        assert.is_true(casts >= cfg.DischargeCount)
        step_ok(env, fish.wake_at - 0.1)
        assert.are.equal('sleeping', fish.State)
        step_ok(env, fish.wake_at)
        assert.are.equal('attacking', fish.State)
        assert.is_true(stats.velocity_writes > 0)
    end)

    it('test_swordfish_shark_walrus_orca_survive_readonly_velocity', function()
        math.random = function() return 0 end

        local sf, sf_stats = drop_combat_fish(env, 'fish31Elite', 0, 12)
        step_ok(env, 0)
        step_ok(env, 0.5)
        step_ok(env, sf.JumpAt)
        assert.are.equal('jump', sf.Move and sf.Move.Name)
        step_ok(env, sf.Move.strike_at)
        assert.is_nil(sf.Move)
        assert.is_true(sf_stats.velocity_writes > 0)
        env.mgr:remove(sf)

        local shark, shark_stats = drop_combat_fish(env, 'fish32Boss', 0, 12)
        step_ok(env, 0)
        step_ok(env, 0.5)
        step_ok(env, shark.JumpAt)
        assert.are.equal('jump', shark.Move and shark.Move.Name)
        step_ok(env, shark.Move.strike_at)
        assert.is_nil(shark.Move)
        assert.is_true(shark_stats.velocity_writes > 0)
        env.mgr:remove(shark)

        local walrus, walrus_stats = drop_combat_fish(env, 'fish39Elite', 0, 10)
        step_ok(env, 0)
        step_ok(env, 0.5)
        step_ok(env, walrus.ChargeAt)
        assert.are.equal('charge', walrus.Move and walrus.Move.Name)
        step_ok(env, walrus.Move.windup_at + 0.2)
        step_ok(env, walrus.Move.strike_at)
        assert.is_nil(walrus.Move)
        assert.is_true(walrus_stats.velocity_writes > 0)
        env.mgr:remove(walrus)

        local orca, orca_stats = drop_combat_fish(env, 'fish40Boss', 0, 10)
        step_ok(env, 0)
        step_ok(env, 0.5)
        step_ok(env, orca.RoarAt)
        assert.are.equal('roar', orca.Move and orca.Move.Name)
        step_ok(env, orca.Move.strike_at)
        assert.is_nil(orca.Move)
        assert.is_true(orca_stats.velocity_writes > 0)
    end)

    it('test_boss_aquatic_and_ai_controlled_survive_readonly_velocity', function()
        local isle = Islet.new(7)
        local ok_run, run_err = pcall(function()
            local fish = isle:drop('fish55Elite')
            local stats = wrap_animated_unit_body(fish)
            assert.is_not_nil(fish.Aquatic)
            isle:advance(1)
            local leap_at = fish.Aquatic.next_leap_at
            isle:advance(leap_at)
            assert.is_not_nil(fish.Aquatic.leap)
            local acfg = GameCfg.Ability.Aquatic
            isle:advance(leap_at + acfg.LeapWindupSec + acfg.LeapSec * 0.5)
            isle:advance(leap_at + acfg.LeapWindupSec + acfg.LeapSec + 0.05)
            assert.is_nil(fish.Aquatic.leap)

            isle.mgr.ai = { Stopped = true, pause = function() end, custom = function() end }
            isle:advance(isle.now + 0.1)
            assert.is_not_nil(fish.control_at)
            isle.mgr.ai.Stopped = false
            isle:advance(isle.now + 0.1)
            assert.is_nil(fish.control_at)
            isle.mgr.ai = nil
            assert.is_true(stats.velocity_writes > 0)
        end)
        isle:tear_down()
        assert.is_true(ok_run, tostring(run_err))
    end)
end)
