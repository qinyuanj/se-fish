-- #84 迁移：鳄雀鳝首领战与头部攻击绕后（原 tests/gameplay/gar_combat_test.lua，13 例）。
-- 覆盖范围：FishTree 的战斗状态机——放下进入 combat、追最近的活人、咬合约（咬距/冷却/鱼种攻击）、
-- 预警锁定朝向、目标失效即取消、逃跑时限转直线逃脱、预警协议校验。
-- 沿用 tests/support/fish_combat 共享夹具（含 Quaternion / math.random 的保存与还原）。
-- describe/it 名称保留旧类名与方法名，并按方法名字典序注册以保持旧套件执行顺序。
local FishCombat = require('tests.support.fish_combat')
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')
local GameCfg = require('common.rules.game_cfg')

local function vec(x, y, z) return { x = x, y = y, z = z } end

local function armPlayer(player, health)
    local damages = {}
    player.Character.Controller.Health = health
    player.Character.Controller.TakeDamage = function(_, d) damages[#damages + 1] = d end
    return damages
end

local function gar() return GameCfg.FishCombat.gar end

local function lastNotice(env, kind)
    for i = #env.notices, 1, -1 do
        if env.notices[i].kind == kind then return env.notices[i] end
    end
end

-- 放下并完成头顶落地后把玩家摆到鱼身 (dx,dz) 处；返回鱼、鱼身位置、伤害记录
local function dropNear(env, dx, dz)
    env:prepare()
    local damages = armPlayer(env.player, 300)
    local fall_sec = GameCfg.FishUnit.DropFallSec or 0.35
    env.now = -fall_sec - 0.05
    local fish = env:held_fish(env.player, 'alligatorGar')
    env.mgr:drop(env.player)
    env.player.Character.Position = vec(999, 2, 999)
    env.other.Character.Position = vec(999, 2, 999)
    env.now = -0.01
    env.mgr:update()
    env.now = 0
    local p = fish.carrier.body.Position
    env.player.Character.Position = vec(p.x + dx, 2, p.z + dz)
    return fish, p, damages
end

-- 在真实引擎属性写入边界注入故障，其余载体行为保持不变。
local function breakLinearVelocity(fish)
    local real = fish.carrier.body
    fish.carrier.body = setmetatable({}, {
        __index = function(_, key) return real[key] end,
        __newindex = function(_, key, value)
            if key == 'LinearVelocity' then error('velocity-write-failed') end
            real[key] = value
        end,
    })
end

local function capturePrint()
    local saved, lines = _G.print, {}
    _G.print = function(...)
        local words = {}
        for _, value in ipairs({ ... }) do words[#words + 1] = tostring(value) end
        lines[#lines + 1] = table.concat(words, ' ')
    end
    return saved, lines
end

describe('TestGarCombat', function()
    local env

    before_each(function()
        env = FishCombat.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    it('test_chase_velocity_failure_logs_and_does_not_start_bite', function()
        local fish, _, damages = dropNear(env, 10, 0)
        breakLinearVelocity(fish)
        local savedPrint, lines = capturePrint()
        local ok, err = pcall(function() env.mgr:update() end)
        _G.print = savedPrint
        assert.is_true(ok, tostring(err))
        local text = table.concat(lines, '\n')
        assert.matches('[FishTree]', text, nil, true)
        assert.matches('追击 LinearVelocity 失败', text, nil, true)
        assert.matches('fish=' .. tostring(fish.Id), text, nil, true)
        assert.matches('velocity-write-failed', text, nil, true)
        assert.is_nil(fish.bite_aim)
        assert.same({}, damages)
    end)

    it('test_lock_velocity_failure_aborts_bite_warning', function()
        local fish, _, damages = dropNear(env, 0, 2)
        breakLinearVelocity(fish)
        local savedPrint, lines = capturePrint()
        local ok, err = pcall(function() env.mgr:update() end)
        _G.print = savedPrint
        assert.is_true(ok, tostring(err))
        local text = table.concat(lines, '\n')
        assert.matches('锁定前停速 LinearVelocity 失败', text, nil, true)
        assert.matches('fish=' .. tostring(fish.Id), text, nil, true)
        assert.matches('velocity-write-failed', text, nil, true)
        assert.is_nil(fish.bite_aim)
        assert.is_nil(lastNotice(env, 'lock'))
        assert.same({}, damages)
    end)

    it('test_idle_velocity_failure_logs_and_returns_without_bite', function()
        local fish, _, damages = dropNear(env, 0, 2)
        env.downed[env.player] = true
        env.downed[env.other] = true
        breakLinearVelocity(fish)
        local savedPrint, lines = capturePrint()
        local ok, err = pcall(function() env.mgr:update() end)
        _G.print = savedPrint
        assert.is_true(ok, tostring(err))
        local text = table.concat(lines, '\n')
        assert.matches('无目标停速 LinearVelocity 失败', text, nil, true)
        assert.matches('fish=' .. tostring(fish.Id), text, nil, true)
        assert.matches('velocity-write-failed', text, nil, true)
        assert.is_nil(fish.bite_aim)
        assert.same({}, damages)
    end)

    it('test_active_bite_velocity_failure_cancels_without_damage', function()
        local fish, _, damages = dropNear(env, 0, 2)
        env.mgr:update()
        assert.is_not.is_nil(fish.bite_aim)
        breakLinearVelocity(fish)
        env.now = gar().BiteCooldownSec
        local savedPrint, lines = capturePrint()
        local ok, err = pcall(function() env.mgr:update() end)
        _G.print = savedPrint
        assert.is_true(ok, tostring(err))
        local text = table.concat(lines, '\n')
        assert.matches('追咬停速 LinearVelocity 失败', text, nil, true)
        assert.matches('fish=' .. tostring(fish.Id), text, nil, true)
        assert.matches('velocity-write-failed', text, nil, true)
        assert.is_nil(fish.bite_aim)
        assert.are.equal('cancel', lastNotice(env, 'clear').reason)
        assert.same({}, damages)
    end)

    it('test_bite_is_skipped_when_vitals_entry_is_not_wired', function()
        -- #128 健壮性：Vitals 未接线（如独立测试或接线遗漏）时追咬不得报错，只停住不咬
        env:prepare()
        armPlayer(env.player, 300)
        local fish = env:held_fish(env.player, 'alligatorGar')
        env.mgr:drop(env.player)
        env.mgr.Vitals = nil
        local body = fish.carrier.body
        env.player.Character.Position = vec(body.Position.x, 2, body.Position.z)
        local cd = GameCfg.FishCombat.gar.BiteCooldownSec
        env.now = cd
        env.mgr:update()
        assert.are.equal(300, env.player.Character.Controller.Health)
    end)

    it('test_bite_only_in_range_with_cooldown_and_species_attack', function()
        env:prepare()
        local damages = armPlayer(env.player, 300)
        local fish = env:held_fish(env.player, 'alligatorGar')
        env.mgr:drop(env.player)
        local body = fish.carrier.body
        -- 站进咬距：首个冷却期是起手预警，不立刻咬
        env.player.Character.Position = vec(body.Position.x, 2, body.Position.z)
        env.mgr:update()
        assert.same({}, damages)
        assert.near(0, body.LinearVelocity.x, 1e-6)
        assert.near(0, body.LinearVelocity.z, 1e-6)
        local cd = GameCfg.FishCombat.gar.BiteCooldownSec
        env.now = cd
        local savedPrint, lines = capturePrint()
        env.mgr:update()
        _G.print = savedPrint
        assert.same({ 30 }, damages)
        assert.are.equal(1, #env.vitalsCalls)
        assert.same(fish, env.vitalsCalls[1][1].source)
        assert.are.equal('fishAttack', env.vitalsCalls[1][1].category)
        assert.same(env.player, env.vitalsCalls[1][2])
        assert.are.equal(30, env.vitalsCalls[1][3])
        assert.are.equal('bite', lastNotice(env, 'clear').reason)
        local text = table.concat(lines, '\n')
        assert.matches('[FishTree] 首领追咬 alligatorGar 30 fish=' .. tostring(fish.Id), text, nil, true)
        assert.not_matches('[FishTree] 命中', text, nil, true)
        env.now = cd + 0.1
        env.mgr:update()
        assert.same({ 30 }, damages)
        env.now = cd * 2
        env.mgr:update()
        assert.same({ 30, 30 }, damages)
        -- 走出咬距：不咬，恢复追击
        env.player.Character.Position = vec(body.Position.x + 10, 2, body.Position.z)
        env.now = cd * 3
        env.mgr:update()
        assert.same({ 30, 30 }, damages)
        assert.is_true(body.LinearVelocity.x > 0)
    end)

    it('test_body_rotation_follows_chase_and_locked_facing', function()
        local yaws = {}
        _G.Quaternion = { FromEulerAngles = function(x, y, z)
            yaws[#yaws + 1] = y
            return { x = x, y = y, z = z }
        end }
        local fish, p = dropNear(env, 10, 0)
        env.mgr:update()
        local body = fish.carrier.body
        assert.near(math.pi / 2 + gar().ModelYawOffset, body.Rotation.y, 1e-9) -- 朝 +x 追
        env.player.Character.Position = vec(p.x, 2, p.z + 2)
        env.mgr:update()
        assert.near(gar().ModelYawOffset, body.Rotation.y, 1e-9) -- 锁定朝 +z
        assert.is_true(#yaws >= 2)
    end)

    it('test_drop_enters_combat_and_chases_nearest_living_player', function()
        env:prepare()
        armPlayer(env.player, 300)
        armPlayer(env.other, 300)
        local equipped = 0
        env.mgr.Ability = { equip_fish = function() equipped = equipped + 1 end }
        local fish = env:held_fish(env.player, 'alligatorGar')
        env.mgr:drop(env.player)
        assert.are.equal('combat', fish.State)
        assert.is_not.is_nil(fish.flee_at)
        -- 放下后玩家走开：鱼追最近的 env.player（+z 方向），速度取鱼种 Speed=6；不走技能装配
        env.player.Character.Position = vec(10, 2, 0)
        env.mgr:update()
        local v = fish.carrier.body.LinearVelocity
        assert.near(0, v.x, 1e-6)
        assert.near(6, v.z, 1e-6)
        assert.are.equal(0, equipped)
        -- env.player 倒下后改追 env.other（-x 方向）
        env.player.Character.Controller.Health = 0
        env.mgr:update()
        v = fish.carrier.body.LinearVelocity
        assert.is_true(v.x > 0)
        assert.near(6, math.sqrt(v.x * v.x + v.z * v.z), 1e-6)
    end)

    it('test_fish_removed_or_fleeing_during_windup_never_bites', function()
        local fish, _, damages = dropNear(env, 0, 2)
        env.mgr:update()
        assert.is_not.is_nil(env.mgr:take_killed(fish)) -- 被打死走统一 remove
        assert.are.equal('gone', lastNotice(env, 'clear').reason)
        env.now = gar().BiteCooldownSec
        env.mgr:update()
        assert.same({}, damages)
        -- 逃跑时限在预警中到期：转逃脱并收起预警
        env.notices = {}
        local fish2 = env:held_fish(env.player, 'alligatorGar')
        env.mgr:drop(env.player)
        local p2 = fish2.carrier.body.Position
        env.player.Character.Position = vec(p2.x, 2, p2.z + 2)
        env.now = fish2.flee_at - 0.5
        env.mgr:update()
        assert.is_not.is_nil(fish2.bite_aim)
        env.now = fish2.flee_at
        env.mgr:update()
        assert.are.equal('escaping', fish2.State)
        assert.is_nil(fish2.bite_aim)
        assert.are.equal('gone', lastNotice(env, 'clear').reason)
        assert.same({}, damages)
    end)

    it('test_flee_deadline_switches_to_straight_escape', function()
        env:prepare()
        armPlayer(env.player, 300)
        local fish = env:held_fish(env.player, 'alligatorGar')
        env.mgr:drop(env.player)
        env.player.Character.Position = vec(10, 2, 0)
        env.now = 299
        env.mgr:update()
        assert.are.equal('combat', fish.State)
        env.now = 300
        env.mgr:update()
        assert.are.equal('escaping', fish.State)
        assert.is_true(fish.straight_escape)
        -- 直线逃脱朝最近的拼接水区 PondSouth_7_1（中心 11.5,-26.5），从 (10,-18) 朝南。
        assert.is_true(fish.carrier.body.LinearVelocity.z < 0)
    end)

    it('test_head_zone_geometry_and_range_boundary', function()
        local params = gar()
        local pos, facing = vec(0, 0, 0), { x = 0, z = 1 }
        local head = FishBehaviorKit.in_head_zone
        assert.is_true(head(pos, facing, vec(0, 0, params.BiteRange), params))        -- 正前方恰好咬距
        assert.is_false(head(pos, facing, vec(0, 0, params.BiteRange + 0.01), params)) -- 超出一点
        assert.is_true(head(pos, facing, vec(1, 0, 0.2), params))                     -- 斜前方
        assert.is_false(head(pos, facing, vec(1, 0, 0), params))                      -- 正侧面算后身
        assert.is_false(head(pos, facing, vec(0, 0, -1), params))                     -- 身后
        assert.is_false(head(pos, facing, vec(-0.5, 0, -2), params))                  -- 后身斜后
        assert.is_true(head(pos, facing, vec(0, 0, 0), params))                       -- 与中点重合无方向，按贴脸算
    end)

    it('test_missing_quaternion_or_failed_publish_does_not_break_bite', function()
        _G.Quaternion = nil
        local _, _, damages = dropNear(env, 0, 2)
        env.mgr.publish_bite = function() error('re-down') end
        env.mgr:update()
        env.now = gar().BiteCooldownSec
        env.mgr:update()
        assert.same({ 30 }, damages)
    end)

    it('test_notice_protocol_validation', function()
        local N = require('common.rules.gar_bite_notice')
        local lock = N.lock(3, vec(1, 2, 3), 1, 0, 2.5, 90, 1.5)
        assert.is_true(N.valid(lock))
        assert.near(math.pi / 2, lock.yaw, 1e-9)
        assert.is_true(N.valid(N.clear(3, 'miss')))
        assert.is_false(N.valid(nil))
        assert.is_false(N.valid({ kind = 'lock', fishId = 3 }))
        assert.is_false(N.valid(N.lock(3, vec(0 / 0, 0, 0), 1, 0, 2.5, 90, 1.5)))
        assert.is_false(N.valid(N.lock(3, vec(0, 0, 0), 1, 0, 0, 90, 1.5)))
        assert.is_false(N.valid({ kind = 'boom', fishId = 3 }))
    end)

    it('test_side_step_during_windup_counts_as_rear', function()
        local fish, p, damages = dropNear(env, 0, 2)
        env.mgr:update()
        env.player.Character.Position = vec(p.x + 2, 2, p.z)
        env.now = gar().BiteCooldownSec
        env.mgr:update()
        assert.same({}, damages)
        assert.is_not.is_nil(fish.bite_aim) -- 仍在咬距内：重新起咬
    end)

    it('test_target_downed_or_leaving_during_windup_cancels_bite', function()
        local fish, p, damages = dropNear(env, 0, 2)
        armPlayer(env.other, 300)
        env.other.Character.Position = vec(p.x + 40, 2, p.z)
        env.mgr:update()
        env.downed[env.player] = true
        env.now = 0.5
        env.mgr:update()
        assert.are.equal('cancel', lastNotice(env, 'clear').reason)
        -- 取消后改追另一名合法玩家，不原地发呆
        assert.is_true(fish.carrier.body.LinearVelocity.x > 0)
        assert.is_nil(fish.bite_aim)
        env.now = gar().BiteCooldownSec
        env.mgr:update()
        assert.same({}, damages)
        assert.are.equal(0, #env.vitalsCalls)
    end)

    it('test_threat_target_and_override_reselect_legal_targets', function()
        env:prepare()
        armPlayer(env.player, 300)
        armPlayer(env.other, 300)
        local fish = env:held_fish(env.player, 'alligatorGar')
        env.mgr:drop(env.player)
        local body = fish.carrier.body
        env.mgr:note_damage(fish, env.player, 30)
        env.mgr:note_damage(fish, env.other, 10)
        -- other 更近，但累计有效伤害更高的 player 优先
        env.other.Character.Position = vec(body.Position.x, 2, body.Position.z + 10)
        env.player.Character.Position = vec(body.Position.x + 10, 2, body.Position.z)
        env.mgr:update()
        assert.is_true(body.LinearVelocity.x > 0)
        -- 特殊招式目标优先于仇恨
        env.mgr:set_target_override(fish, env.other)
        env.mgr:update()
        assert.is_true(body.LinearVelocity.z > 0)
        -- 指定目标失效即清理，回到最高仇恨；最高仇恨失效后重选合法目标
        env.downed[env.other] = true
        env.mgr:update()
        assert.is_true(body.LinearVelocity.x > 0)
        assert.is_nil(fish.target_override)
        env.downed[env.player] = true
        env.downed[env.other] = false
        env.mgr:update()
        assert.is_true(body.LinearVelocity.z > 0)
        assert.is_nil(fish.threat[env.player])
    end)

    it('test_windup_locks_facing_so_circling_behind_misses_then_reaims', function()
        local fish, p, damages = dropNear(env, 0, 2)
        local cd = gar().BiteCooldownSec
        env.mgr:update()
        assert.is_not.is_nil(fish.bite_aim)
        assert.near(1, fish.facing.z, 1e-9)
        local lock = lastNotice(env, 'lock')
        assert.are.equal(fish.Id, lock.fishId)
        assert.near(0, lock.yaw, 1e-9)
        assert.are.equal(gar().BiteRange, lock.range)
        assert.near(cd, lock.duration, 1e-9)
        -- 预警中绕到身后（仍在咬距内）：鱼不跟着转头
        env.player.Character.Position = vec(p.x, 2, p.z - 2)
        env.now = cd / 2
        env.mgr:update()
        assert.near(1, fish.facing.z, 1e-9)
        env.now = cd
        env.mgr:update()
        assert.same({}, damages)
        assert.are.equal('miss', lastNotice(env, 'clear').reason)
        -- 咬空后按冷却重新对准身后的目标，不立刻补咬
        assert.near(-1, fish.facing.z, 1e-9)
        env.now = cd + 0.1
        env.mgr:update()
        assert.same({}, damages)
        env.now = cd * 2
        env.mgr:update()
        assert.same({ 30 }, damages)
        assert.are.equal('bite', lastNotice(env, 'clear').reason)
    end)
end)
