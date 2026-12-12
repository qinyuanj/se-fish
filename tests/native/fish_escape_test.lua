-- #84 迁移：放下逃脱与在逃数量上限（原 tests/gameplay/fish_escape_test.lua，11 例）。
-- 覆盖范围：Fish 的放下→逃脱链路——释放路径幂等、朝水转向、射线限频、入水吞掉与在逃上限。
-- 沿用 tests/support/fish_escape 共享夹具；describe/it 名称保留旧类名与方法名，
-- 并按方法名字典序注册以保持与旧套件一致的执行顺序。
local FishEscape = require('tests.support.fish_escape')
local GameCfg = require('common.rules.game_cfg')

local function vec(x, y, z)
    return { x = x, y = y, z = z }
end

local WALL = { Name = 'Wall' }

local function speed(v)
    return math.sqrt(v.x * v.x + v.z * v.z)
end

local function finish_drop_fall(env)
    env.now = env.now + (GameCfg.FishUnit.DropFallSec or 0.35)
    env.mgr:update()
end

describe('TestFishEscape', function()
    local env

    before_each(function()
        env = FishEscape.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    it('test_death_drops_held_fish_and_breaks_cast', function()
        env:prepare()
        local aborted = {}
        env.mgr.cast.abort = function(_, player) aborted[#aborted + 1] = player end
        local fish = env:held_fish()
        env.player.Character.Controller.Died:Fire()
        assert.are.equal('escaping', fish.State)
        assert.same({ env.player }, aborted)
        assert.is_nil(env.mgr:get_held(env.player))
    end)

    it('test_drop_releases_in_front_and_starts_toward_water_without_throw', function()
        env:prepare()
        local threw = 0
        env.player.Character.Controller.Throw = function() threw = threw + 1 end
        env.player.Character.Rotation = { GetForward = function() return vec(1, 0, 0) end }
        local fish = env:held_fish(env.player, 'bass', 1.4)
        local old_body = fish.carrier.body
        assert.is_true(env.mgr:drop(env.player))
        local body = fish.carrier.body
        assert.are.equal(0, threw)
        assert.are.equal('escaping', fish.State)
        assert.is_false(body == old_body, '放下时必须用干净新体替换被 Lift 污染的旧体')
        assert.is_true(old_body.Destroyed)
        assert.same(env.world, body.Parent)
        assert.is_true(env:mounts()[1].Destroyed)
        assert.are.equal(2, body.BodyType)
        -- 放下瞬间位于玩家头顶起点，待经过 DropFallSec 后落至前方地面并朝水逃跑
        assert.near(10, body.Position.x, 1e-9)
        assert.near(2 + GameCfg.FishUnit.LiftSocketOffset.y, body.Position.y, 1e-9)
        assert.near(-20, body.Position.z, 1e-9)
        assert.is_not_nil(fish.drop_fall)
        assert.is_nil(env.mgr:get_held(env.player))
        assert.are.equal('bass', fish.fish_id)
        assert.are.equal(1.4, fish.mult)
        assert.same(env.player, env.pushed[#env.pushed])

        -- 推进一半下落时长：水平线性推进、垂直按重力加速弧线下降
        env.now = env.now + GameCfg.FishUnit.DropFallSec * 0.5
        env.mgr:update()
        assert.near(10.75, body.Position.x, 1e-6)
        assert.is_true(body.Position.y < 3.9 and body.Position.y > 2)
        assert.is_not_nil(fish.drop_fall)

        -- 推进到完整 DropFallSec：精准落到前方地面并开始朝水逃跑
        env.now = GameCfg.FishUnit.DropFallSec
        env.mgr:update()
        assert.is_nil(fish.drop_fall)
        assert.near(11.5, body.Position.x, 1e-6)
        assert.near(2, body.Position.y, 1e-6)
        assert.near(-20, body.Position.z, 1e-9)
        assert.near(3, speed(body.LinearVelocity), 1e-6)
        -- 墙外水区已覆盖南岸，这个落点朝南即可回水。
        assert.is_true(body.LinearVelocity.z < 0)
        assert.is_not_nil(fish.facing)
        assert.is_true(fish.facing.z < 0)
    end)

    it('test_drop_ground_raycast_lands_on_surface_plus_ground_height', function()
        env:prepare()
        env.player.Character.Rotation = { GetForward = function() return vec(1, 0, 0) end }
        env.hits = { { Instance = { Name = 'Ground' }, Position = vec(11.5, 0.2, -20), Distance = 4.2 } }
        local fish = env:held_fish(env.player, 'bass', 1)
        assert.is_true(env.mgr:drop(env.player))
        finish_drop_fall(env)
        assert.near(11.5, fish.carrier.body.Position.x, 1e-6)
        assert.near(0.2 + GameCfg.FishUnit.DropGroundHeight, fish.carrier.body.Position.y, 1e-6)
        assert.near(-20, fish.carrier.body.Position.z, 1e-6)
    end)

    it('test_escape_advances_body_position_when_ai_does_not_own_movement', function()
        env:prepare()
        env.mgr.ai = {
            custom = function() return true end,
            move_direction = function() return false end,
            remove = function() end,
            stop = function() end,
        }
        local fish = env:held_fish(env.player, 'bass', 1)
        assert.is_true(env.mgr:drop(env.player))
        finish_drop_fall(env)
        local start_z = fish.carrier.body.Position.z
        env.now = env.now + 0.1
        env.mgr:update()
        assert.is_true(fish.carrier.body.Position.z < start_z, 'AI 未接管位移时必须由脚本兜底推进位置')
    end)

    -- 上岸但还没被举起（awaitLift）的鱼：持有者一死，抓举相位里的 HolderAlive 效果要把鱼放走
    -- （EscapingBehavior.release_await_lift）。失败方式：鱼卡在 awaitLift 永远不动（没人举也不逃），
    -- 或放走时没记逃逸时刻/朝向与状态推送（客户端看到一条停住的鱼）。
    it('test_holder_death_releases_await_lift_fish_to_escaping', function()
        env:prepare()
        local fish = env:land(env.player)
        assert.are.equal('awaitLift', fish.State)
        env.player.Character.Controller.Died:Fire()
        assert.are.equal('escaping', fish.State, '持有者死亡后待抓举的鱼必须落到在逃')
        assert.same(env.player, fish.escape_by)
        assert.are.equal(env.now, fish.escape_at)
        assert.is_true(fish.ray_at ~= nil)
        assert.same(env.player, env.pushed[#env.pushed], '放走后必须把持有状态推给客户端')
        assert.same(fish, env.mgr.Fish[fish.Id])
    end)

    -- 离场（session_alive=false）与死亡走同一条放走路径，但 reason='leave' 还要解除归属，
    -- 否则离场玩家的鱼仍算在他名下、继续占在逃额度。
    it('test_holder_leave_releases_await_lift_fish_and_clears_owner', function()
        env:prepare()
        local fish = env:land(env.player)
        assert.are.equal('awaitLift', fish.State)
        env.mgr:on_player_removing(env.player)
        assert.are.equal('escaping', fish.State)
        assert.same(env.player, fish.escape_by, '放走必须记下是谁丢下的鱼')
        assert.is_nil(fish.Owner, '离场放走后鱼不得再挂在该玩家名下')
        assert.is_nil(fish.holder)
        assert.are.equal(env.now, fish.escape_at)
    end)

    it('test_each_player_keeps_one_escaping_fish', function()
        env:prepare()
        local first = env:held_fish(env.player, 'bass', 1)
        env.mgr:drop(env.player)
        env.now = 1
        local second = env:held_fish(env.player, 'carp', 1)
        env.mgr:drop(env.player)
        assert.is_nil(env.mgr.Fish[first.Id])
        assert.same(second, env.mgr.Fish[second.Id])
        assert.same(first.carrier, env.despawned[1])
    end)

    it('test_engine_lift_end_releases_through_same_path', function()
        env:prepare()
        local fish = env:held_fish()
        fish.carrier.body.OnLiftedEnd:Fire()
        assert.are.equal('held', fish.State)
        env.mgr:drop(env.player)
        assert.are.equal('escaping', fish.State)
        finish_drop_fall(env)
        assert.near(3, speed(fish.carrier.body.LinearVelocity), 1e-6)
    end)

    it('test_global_cap_is_online_times_two_and_kicks_oldest', function()
        env:prepare()
        local third = env:new_player(9, vec(10, 2, 5))
        -- 数量上限用例把三条鱼都留在墙内，避免先触发入水回收。
        env.other.Character.Position = vec(10, 2, -5)
        local a = env:held_fish(env.player)
        env.mgr:drop(env.player)
        env.now = 1
        local b = env:held_fish(env.other)
        env.mgr:drop(env.other)
        env.now = 2
        local c = env:held_fish(third)
        env.mgr:drop(third)
        assert.is_not.is_nil(env.mgr.Fish[a.Id])
        -- 两人离线（鱼留在场上）：在线 1 人 ⇒ 全局上限 2，踢掉最旧的
        table.remove(env.players, 2)
        table.remove(env.players, 2)
        env.now = 3
        env.mgr:update()
        assert.is_nil(env.mgr.Fish[a.Id])
        assert.is_not.is_nil(env.mgr.Fish[b.Id])
        assert.is_not.is_nil(env.mgr.Fish[c.Id])
    end)

    it('test_only_escaping_fish_vanish_on_water_xz', function()
        env:prepare()
        local waiting = env:land(env.other, 'carp', 1)
        waiting.Anchor = vec(-11.75, 5, -12.25)
        waiting.carrier.body.Position = waiting.Anchor
        local held = env:held_fish(env.player)
        held.carrier.body.Position = vec(-11, 3, -13)
        env.mgr:update()
        assert.is_not.is_nil(env.mgr.Fish[waiting.Id])
        assert.is_not.is_nil(env.mgr.Fish[held.Id])
        env.mgr:drop(env.player)
        finish_drop_fall(env)
        -- 岸上高度 y=3 高于水面 2.183，(x,z) 在池塘里就算入水
        held.carrier.body.Position = vec(-10, 3, -12)
        env.mgr:update()
        assert.is_nil(env.mgr.Fish[held.Id])
        assert.same(held.carrier, env.despawned[#env.despawned])
    end)

    it('test_other_player_cannot_drop_my_fish', function()
        env:prepare()
        local fish = env:held_fish()
        assert.is_false(env.mgr:drop(env.other))
        assert.are.equal('held', fish.State)
    end)

    it('test_ray_rate_is_capped_and_non_walls_are_ignored', function()
        env:prepare()
        local fish = env:held_fish()
        env.mgr:drop(env.player)
        finish_drop_fall(env)
        env.rays = {}
        local body = fish.carrier.body
        local trigger = { Name = 'Z1_Shop', IsA = function(_, name) return name == 'TriggerUnit' end }
        local ghost = { Name = 'Ghost', CanCollide = false }
        env.hits = { { Instance = trigger, Distance = 0.5 }, { Instance = env.other.Character, Distance = 0.6 },
            { Instance = ghost, Distance = 0.7 } }
        local before = body.LinearVelocity
        for frame = 1, 30 do
            env.now = 0.5 + frame / 30
            env.mgr:update()
        end
        local ticks, seen = 0, {}
        for _, ray in ipairs(env.rays) do
            if not seen[ray.now] then seen[ray.now] = true ticks = ticks + 1 end
        end
        assert.is_true(ticks >= 5 and ticks <= 10, 'ticks=' .. ticks)
        assert.same(before, body.LinearVelocity)
        local excluded = {}
        for _, unit in ipairs(env.rays[1].params.FilterDescendantsInstances) do excluded[unit] = true end
        assert.is_true(excluded[env.player.Character])
        assert.is_true(excluded[body])
        assert.is_true(excluded[fish.carrier.receiver])
    end)

    it('test_static_optimized_wall_hit_with_nil_instance_triggers_turn (#409)', function()
        env:prepare()
        local fish = env:held_fish()
        env.mgr:drop(env.player)
        finish_drop_fall(env)
        local body = fish.carrier.body
        local before = { x = body.LinearVelocity.x, z = body.LinearVelocity.z }
        -- 静态优化墙体在引擎射线命中时 hit.Instance == nil，必须被视为实墙触发转向
        env.hits = { { Instance = nil, Distance = 0.5 } }
        env.now = 0.6
        env.mgr:update()
        local after = body.LinearVelocity
        local dot = before.x * after.x + before.z * after.z
        assert.is_true(dot < 0.99 * (before.x * before.x + before.z * before.z))
    end)

    it('test_reheads_toward_the_nearest_zone_after_moving', function()
        env:prepare()
        local fish = env:held_fish()
        env.mgr:drop(env.player)
        finish_drop_fall(env)
        local body = fish.carrier.body
        -- 虾池水面中心 (240,-44)，南北边缘 -56/-32：两个落点均在水区之外、离虾池最近。
        body.Position = vec(240, 1, -28)
        env.now = 3.05
        env.mgr:update()
        assert.near(0, body.LinearVelocity.x, 1e-6)
        assert.near(-3, body.LinearVelocity.z, 1e-6)
        -- 挪到虾池另一侧：同一个 3 秒整点重算，方位从正南翻成正北
        body.Position = vec(240, 1, -60)
        env.now = env.now + 2.9
        env.mgr:update()
        assert.near(-3, body.LinearVelocity.z, 1e-6)
        env.now = env.now + 0.2
        env.mgr:update()
        assert.near(0, body.LinearVelocity.x, 1e-6)
        assert.near(3, body.LinearVelocity.z, 1e-6)
    end)

    it('test_release_paths_are_idempotent', function()
        env:prepare()
        local fish = env:held_fish()
        assert.is_true(env.mgr:drop(env.player))
        finish_drop_fall(env)
        local velocity = fish.carrier.body.LinearVelocity
        local escapedAt = fish.escape_at
        env.now = 0.5
        assert.is_false(env.mgr:drop(env.player))
        fish.carrier.body.OnLiftedEnd:Fire()
        env.player.Character.Controller.Died:Fire()
        assert.same(velocity, fish.carrier.body.LinearVelocity)
        assert.are.equal(escapedAt, fish.escape_at)
    end)

    it('test_turns_every_three_seconds_and_ninety_degrees_on_wall', function()
        env:prepare()
        local fish = env:held_fish()
        env.mgr:drop(env.player)
        finish_drop_fall(env)
        local body = fish.carrier.body
        local start = body.LinearVelocity
        -- 被别的方向带偏后，3 秒整点重新朝水
        body.LinearVelocity = vec(0, 0, -3)
        env.now = 2.9
        env.mgr:update()
        assert.are.equal(-3, body.LinearVelocity.z)
        env.now = 3.05
        env.mgr:update()
        assert.near(start.x, body.LinearVelocity.x, 0.2)
        assert.near(start.z, body.LinearVelocity.z, 0.2)
        -- 前方 1.5 米内有墙：转 90°
        local before = body.LinearVelocity
        env.hits = { { Instance = WALL, Distance = 1.2 } }
        env.now = 3.3
        env.mgr:update()
        local after = body.LinearVelocity
        assert.near(0, before.x * after.x + before.z * after.z, 1e-6)
        assert.near(3, speed(after), 1e-6)
    end)
end)
