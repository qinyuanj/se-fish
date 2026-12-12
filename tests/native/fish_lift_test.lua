-- #84 迁移：举鱼与新手任务事实（原 tests/gameplay/fish_lift_test.lua，12 例）。
-- 覆盖范围：Fish 的服务端抓举流程——上岸自动 Lift、挂点挂载、持有状态推送、任务事实上报。
-- describe/it 名称沿用旧 LuaUnit 类名与方法名，并用方法名字典序注册，
-- 保持与旧套件（LuaUnit 按类名、方法名排序执行）一致的加载与执行顺序。
local FishLift = require('tests.support.fish_lift')

local function vec(x, y, z)
    return Vector3.New(x, y, z)
end

-- 旧 TestFishLift:hold / :spyQuest 两个类内辅助，改为接收 env 的本地函数。
local function hold(env, player)
    local fish = env:land(player)
    fish.carrier.body.OnLiftedBegin:Fire(player.Character)
    assert.same(fish, env.mgr:get_held(player))
    return fish
end

local function spyQuest(env)
    env.facts = {}
    env.mgr.Quest = { notify = function(_, kind, player, payload)
        env.facts[#env.facts + 1] = { kind = kind, player = player, itemId = payload.itemId, eventId = payload.eventId }
        return true
    end }
end

describe('TestFishLift', function()
    local env

    -- 逐例夹具：旧 LuaUnit 每个方法都走 set_up/tear_down，这里同样用 before_each/after_each，
    -- 使 set_up 失败时当前层级的 after_each 仍然执行清理。
    before_each(function()
        env = FishLift.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    it('test_collision_isolation_covers_players_receivers_and_other_fish', function()
        local first = env:land(env.player)
        local second = env:land(env.other, 'carp', 1.2)
        local a, b = first.carrier, second.carrier
        assert.is_true(b.body.Pairs[env.player.Character])
        assert.is_true(b.body.Pairs[env.other.Character])
        assert.is_true(b.body.Pairs[a.body] or a.body.Pairs[b.body])
        assert.is_true(b.body.Pairs[a.receiver])
        assert.is_true(a.body.Pairs[b.receiver])
        assert.is_false(a.receiver.Controller.LiftedEnabled)
        local late = env:new_player(9, vec(0, 2, 0))
        assert.is_true(a.body.Pairs[late.Character])
        local respawned = { Position = vec(0, 2, 0), Controller = {} }
        late.Character = respawned
        late.CharacterAdded:Fire(respawned)
        assert.is_true(a.body.Pairs[respawned])
    end)

    it('test_drop_in_water_death_and_lift_end_do_not_notify', function()
        spyQuest(env)
        env.player.Character.Position = vec(-11.75, 2, -14)
        hold(env, env.player)
        env.mgr:drop(env.player)
        env.player.Character.Position = vec(10, 2, -20)
        hold(env, env.player)
        env.mgr:on_died(env.player)
        local fish = hold(env, env.other)
        env.mgr:release(fish, 'liftEnd')
        assert.are.equal(0, #env.facts)
    end)

    it('test_drop_on_shore_notifies_holder_once', function()
        spyQuest(env)
        local fish = hold(env, env.player)
        assert.is_true(env.mgr:drop(env.player))
        assert.is_false(env.mgr:drop(env.player))
        env.mgr:release(fish, 'liftEnd')
        assert.are.equal(1, #env.facts)
        assert.are.equal('DropShore', env.facts[1].kind)
        assert.same(env.player, env.facts[1].player)
        assert.are.equal('bass', env.facts[1].itemId)
        assert.is_not.is_nil(env.facts[1].eventId)
    end)

    it('test_duplicate_lifted_begin_keeps_one_mount_and_holder', function()
        local fish = env:land(env.player)
        fish.carrier.body.OnLiftedBegin:Fire(env.player.Character)
        fish.carrier.body.OnLiftedBegin:Fire(env.other.Character)
        assert.are.equal(1, #env:mounts())
        assert.same(env.player, fish.holder)
        assert.is_nil(env.mgr:get_held(env.other))
    end)

    it('test_held_info_keeps_species_and_multiplier_and_pushes_state', function()
        local fish = env:land(env.player, 'goldfish', 1.85)
        assert.same({ fishId = 'goldfish', mult = 1.85 }, env.mgr:held_info(env.player))
        fish.carrier.body.OnLiftedBegin:Fire(env.player.Character)
        assert.same({ fishId = 'goldfish', mult = 1.85 }, env.mgr:held_info(env.player))
        assert.same(env.player, env.pushed[#env.pushed])
    end)

    it('test_holding_blocks_new_lift_and_cast', function()
        local fish = env:land(env.player)
        fish.carrier.body.OnLiftedBegin:Fire(env.player.Character)
        local second = env:land(env.player, 'carp', 1.1)
        assert.are.equal(1, #env.lifts)
        assert.are.equal('awaitLift', second.State)
        env.now = 10
        env.mgr:update()
        assert.are.equal(1, #env.lifts)
        assert.is_false(env.mgr:can_cast(env.player))
        assert.is_true(env.mgr:can_cast(env.other))
    end)

    it('test_kill_is_attributed_to_owner_only_once', function()
        spyQuest(env)
        local fish = env:land(env.player)
        assert.is_not.is_nil(env.mgr:take_killed(fish))
        assert.is_nil(env.mgr:take_killed(fish))
        assert.are.equal(1, #env.facts)
        assert.are.equal('Kill', env.facts[1].kind)
        assert.same(env.player, env.facts[1].player)
        assert.are.equal('bass', env.facts[1].itemId)
        assert.is_not.is_nil(env.facts[1].eventId)
        local held = hold(env, env.other)
        env.mgr:take_killed(held)
        assert.are.equal(2, #env.facts)
        assert.same(env.other, env.facts[2].player)
        assert.are_not.equal(env.facts[1].eventId, env.facts[2].eventId)
    end)

    it('test_landing_lifts_once_and_mounts_on_head', function()
        local fish = env:land(env.player)
        assert.are.equal(1, #env.lifts)
        assert.same(env.player.Character, env.lifts[1])
        fish.carrier.body.OnLiftedBegin:Fire(env.player.Character)
        fish.carrier.body.BodyType = 2
        assert.are.equal('held', fish.State)
        assert.same(fish, env.mgr:get_held(env.player))
        local mounts = env:mounts()
        assert.are.equal(1, #mounts)
        assert.are.equal('origin', mounts[1].SocketName)
        assert.same(env.player.Character, mounts[1].Parent)
        assert.near(1.9, mounts[1].SocketOffset.y, 1e-9)
        assert.are.equal(0, mounts[1].SocketOffset.x)
        assert.same(mounts[1], fish.carrier.body.Parent)
        env.now = 5
        env.mgr:update()
        assert.are.equal(2, fish.carrier.body.BodyType)
        assert.are.equal(1, #env.lifts)
    end)

    it('test_lifted_begin_without_argument_uses_pending_lifter', function()
        local fish = env:land(env.player)
        fish.carrier.body.OnLiftedBegin:Fire()
        assert.same(env.player, fish.holder)
    end)

    it('test_owner_leaving_removes_held_fish_and_mount', function()
        local fish = env:land(env.player)
        fish.carrier.body.OnLiftedBegin:Fire(env.player.Character)
        env.mgr:on_player_removing(env.player)
        assert.is_nil(env.mgr:get_held(env.player))
        assert.are.equal(0, #env.despawned)
        assert.is_true(env:mounts()[1].Destroyed)
        env.now = 10
        env.mgr:update()
        assert.are.equal(1, #env.despawned)
    end)

    it('test_unconfirmed_lift_retries_after_confirm_window_with_cap', function()
        local fish = env:land(env.player)
        env.now = 0.3
        env.mgr:update()
        assert.are.equal(1, #env.lifts)
        -- 3 次确认窗内重试用尽即可；再往后是 AwaitLiftTimeoutSec 的兜底，不在本例断言范围。
        for step = 1, 6 do
            env.now = 0.3 + step * 0.5
            env.mgr:update()
        end
        assert.are.equal(3, #env.lifts)
        assert.are.equal('awaitLift', fish.State)
    end)

    it('test_held_blocker_does_not_disarm_lift_retry', function()
        local first = env:land(env.player)
        first.carrier.body.OnLiftedBegin:Fire(env.player.Character)
        local second = env:land(env.player, 'carp', 1.1)
        assert.are.equal(1, #env.lifts)
        assert.is_not.is_nil(second.lift_at)
        assert.is_true(env.mgr:drop(env.player))
        env.now = 2
        env.mgr:update()
        assert.are.equal(2, #env.lifts)
        assert.are.equal('awaitLift', second.State)
    end)

    it('test_unconfirmed_await_lift_times_out_to_escaping', function()
        local fish = env:land(env.player)
        assert.are.equal('awaitLift', fish.State)
        env.now = 11
        env.mgr:update()
        assert.are.equal('escaping', fish.State)
        assert.same(env.player, fish.escape_by)
    end)

    it('test_owner_leaving_releases_await_lift_through_release_path', function()
        -- 拿不到持有者树时 HolderAlive 效果不会触发，只能靠离场兜底，必须走与放下相同的释放路径
        env.holder_trees[env.player.UserId] = nil
        local fish = env:land(env.player)
        fish.carrier.body.BodyType = 4
        env.mgr:on_player_removing(env.player)
        assert.are.equal('escaping', fish.State)
        assert.are.equal(2, fish.carrier.body.BodyType)
        assert.same(env.player, fish.escape_by)
    end)

    it('test_waiting_fish_is_held_still_and_nan_is_reset', function()
        local fish = env:land(env.player)
        local body = fish.carrier.body
        assert.is_false(fish.carrier.Opts.GravityEnabled)
        local anchor = body.Position
        body.Position = vec(anchor.x + 0.4, anchor.y - 0.3, anchor.z)
        body.LinearVelocity = vec(1, 0, 0)
        env.mgr:update()
        assert.near(anchor.x, body.Position.x, 1e-9)
        assert.near(anchor.y, body.Position.y, 1e-9)
        assert.are.equal(0, body.LinearVelocity.x)
        body.Position = vec(0 / 0, 1, 1)
        env.mgr:update()
        assert.near(anchor.z, body.Position.z, 1e-9)
    end)
end)
