-- #84 迁移：AI 生命周期与帧驱动宿主控制器（原 tests/gameplay/ai_migration_test.lua）。
-- 覆盖范围：FishAi 帧驱动控制器 → 实际载体交接、边界输入校验（NaN/Inf）、可重入幂等，
-- 以及 Fish 侧释放/删除必交接、失败交接不启动业务移动。
local FishLift = require('tests.support.fish_lift')
local GameCfg = require('common.rules.game_cfg')

local function make_vec(x, y, z)
    return { x = x or 0, y = y or 0, z = z or 0 }
end

local function vec_len(v)
    return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
end

local function make_unit(id)
    local moves = {}
    local unit = {
        Id = id,
        Parent = {},
        Position = make_vec(0, 0, 0),
        Controller = {
            WalkSpeed = 0,
            moves = moves,
        },
    }
    function unit.Controller:Move(dir)
        moves[#moves + 1] = dir
    end
    function unit:Destroy()
        self.Parent = nil
    end
    return unit
end

describe('TestAiMigration', function()
    local env

    before_each(function()
        env = {}
        local e = setmetatable({
            Vector3 = { New = make_vec },
            require = require,
        }, { __index = _G })
        env.mgr = assert(loadfile('server/host/fish_ai.lua', 't', e))()
        env.unit = make_unit(5301)
        env.fish = { Id = 1, carrier = { receiver = env.unit, body = make_unit(5302) } }
    end)

    after_each(function()
        env = nil
    end)

    it('test_chase_parameter_changes_take_effect_on_same_target', function()
        local target = make_unit(5303)
        target.Position = make_vec(10, 0, 0)
        assert.is_true(env.mgr:chase(env.fish, target, 3, 1, 30))
        assert.is_true(env.mgr:tick(env.fish))
        assert.are.equal(1, env.unit.Controller.moves[#env.unit.Controller.moves].x)

        assert.is_true(env.mgr:chase(env.fish, target, 3, 15, 30))
        assert.are.equal(0, vec_len(env.unit.Controller.moves[#env.unit.Controller.moves]))

        assert.is_true(env.mgr:chase(env.fish, target, 3, 1, 30))
        assert.are.equal(1, env.unit.Controller.moves[#env.unit.Controller.moves].x)

        assert.is_true(env.mgr:chase(env.fish, target, 3, 1, 5))
        assert.are.equal(0, vec_len(env.unit.Controller.moves[#env.unit.Controller.moves]))
    end)

    it('test_chase_stops_in_range_and_resumes_when_target_leaves_without_reissuing', function()
        local target = make_unit(5303)
        target.Position = make_vec(20, 0, 0)
        assert.is_true(env.mgr:chase(env.fish, target, 3, 2.5, 30))
        assert.is_true(env.mgr:tick(env.fish))
        assert.are.equal(1, env.unit.Controller.moves[#env.unit.Controller.moves].x)

        -- 重复下发相同 chase 参数复用现有状态，不重置
        assert.is_true(env.mgr:chase(env.fish, target, 3, 2.5, 30))

        -- 目标贴近到停止距离内：tick 停步
        target.Position = make_vec(1, 0, 0)
        assert.is_true(env.mgr:tick(env.fish))
        assert.are.equal(0, vec_len(env.unit.Controller.moves[#env.unit.Controller.moves]))

        -- 目标重新拉开距离：下一帧 tick 自动恢复追击
        target.Position = make_vec(20, 0, 0)
        assert.is_true(env.mgr:tick(env.fish))
        assert.are.equal(1, env.unit.Controller.moves[#env.unit.Controller.moves].x)
    end)

    it('test_death_revokes_commands_and_restart_rebuilds', function()
        assert.is_true(env.mgr:move_direction(env.fish, make_vec(1, 0, 0), 3))
        assert.is_true(env.mgr:tick(env.fish))
        env.mgr:stop()
        assert.is_false(env.mgr:move_direction(env.fish, make_vec(0, 0, 1), 3))
        assert.is_false(env.mgr:tick(env.fish))
        env.mgr:start()
        assert.is_true(env.mgr:move_direction(env.fish, make_vec(0, 0, 1), 3))
        assert.is_true(env.mgr:tick(env.fish))
        assert.are.equal(1, env.unit.Controller.moves[#env.unit.Controller.moves].z)

        assert.is_true(env.mgr:remove(env.fish))
        -- 可重入幂等：二次 remove 不报错且保持状态干净
        assert.is_true(env.mgr:remove(env.fish))
        assert.is_false(env.fish.carrier.ai_owns_movement)
        assert.are.equal(0, vec_len(env.unit.Controller.moves[#env.unit.Controller.moves]))
    end)

    it('test_failed_stop_rejects_same_frame_custom_handoff', function()
        env.unit.Controller.Move = function() error('stop-denied') end
        assert.is_false(env.mgr:custom(env.fish))
        assert.is_false(env.mgr:custom(env.fish))
        assert.is_false(env.mgr:chase(env.fish, make_unit(5303), 3, 1, 30))
    end)

    it('test_invalid_official_position_revokes_ownership_without_poisoning_body', function()
        env.mgr:move_direction(env.fish, make_vec(1, 0, 0), 3)
        env.unit.Position = make_vec(0 / 0, 0, 0)
        local carrier_host = require('server.host.fish_carrier')
        assert.is_false(carrier_host:sync_ai_position(env.fish.carrier))
        assert.is_false(env.fish.carrier.ai_owns_movement)
        assert.are.equal(0, env.fish.carrier.body.Position.x)
    end)

    it('test_rejects_non_finite_speed_or_direction_inputs', function()
        assert.is_false(env.mgr:move_direction(env.fish, make_vec(0 / 0, 0, 0), 3))
        assert.is_false(env.mgr:move_direction(env.fish, make_vec(1, 0, 0), 0 / 0))
        assert.is_false(env.mgr:move_direction(env.fish, make_vec(1, 0, 0), math.huge))
        assert.is_false(env.mgr:move_direction(env.fish, make_vec(1, 0, 0), -1))
        local target = make_unit(5303)
        assert.is_false(env.mgr:chase(env.fish, target, 3, 0 / 0, 30))
        assert.is_false(env.mgr:chase(env.fish, target, 3, 1, math.huge))
        assert.is_false(env.fish.carrier.ai_owns_movement == true)
    end)

    it('test_official_move_yields_to_trajectory_and_rebuilds_after_control', function()
        assert.is_true(env.mgr:move_direction(env.fish, make_vec(1, 0, 0), 3))
        assert.is_true(env.mgr:tick(env.fish))
        assert.are.equal(1, env.unit.Controller.moves[#env.unit.Controller.moves].x)

        env.mgr:pause(env.fish, true)
        assert.are.equal(0, vec_len(env.unit.Controller.moves[#env.unit.Controller.moves]))
        assert.is_false(env.mgr:move_direction(env.fish, make_vec(0, 0, 1), 3))
        assert.is_false(env.mgr:tick(env.fish))

        env.mgr:pause(env.fish, false)
        assert.is_true(env.mgr:move_direction(env.fish, make_vec(0, 0, 1), 3))
        assert.is_true(env.mgr:tick(env.fish))
        assert.are.equal(1, env.unit.Controller.moves[#env.unit.Controller.moves].z)

        assert.is_true(env.mgr:custom(env.fish))
        assert.is_false(env.fish.carrier.ai_owns_movement)
        assert.are.equal(0, vec_len(env.unit.Controller.moves[#env.unit.Controller.moves]))
    end)

    it('test_target_character_replacement_rebuilds_chase_without_old_target', function()
        local a, b = make_unit(5303), make_unit(5304)
        a.Position = make_vec(20, 0, 0)
        b.Position = make_vec(0, 0, 20)
        assert.is_true(env.mgr:chase(env.fish, a, 3, 1, 30))
        assert.is_true(env.mgr:tick(env.fish))
        assert.is_true(env.mgr:chase(env.fish, b, 3, 1, 30))
        assert.is_true(env.mgr:tick(env.fish))
        local last = env.unit.Controller.moves[#env.unit.Controller.moves]
        assert.are.equal(0, last.x)
        assert.are.equal(1, last.z)

        b:Destroy()
        assert.is_true(env.mgr:tick(env.fish))
        assert.are.equal(0, vec_len(env.unit.Controller.moves[#env.unit.Controller.moves]))
    end)

    it('test_trajectory_fish_enters_official_stop_and_returns_receiver_to_body', function()
        env.unit.Position = make_vec(90, 10, 90)
        env.fish.carrier.body.Position = make_vec(1, 2, 3)
        assert.is_true(env.mgr:custom(env.fish))
        assert.are.equal(1, env.unit.Position.x)
        assert.is_not.is_nil(env.unit.Controller.moves[1])
        assert.are.equal(0, vec_len(env.unit.Controller.moves[1]))
    end)
end)

describe('TestFishAiLifecycle', function()
    local env

    before_each(function()
        env = FishLift.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    it('test_every_configured_fish_hands_off_on_release_and_remove', function()
        local calls = {}
        env.mgr.ai = {
            custom = function(_, fish) calls[fish] = (calls[fish] or 0) + 1; return true end,
            remove = function(_, fish) calls[fish] = (calls[fish] or 0) + 1 end,
            move_direction = function() return true end, stop = function() end,
        }
        for id in pairs(GameCfg.Fish) do
            local fish = env:land(env.player, id)
            fish.carrier.body.OnLiftedBegin:Fire(env.player.Character)
            env.mgr:drop(env.player)
            assert.is_not.is_nil(calls[fish], '未交接鱼种：' .. id)
            local before = calls[fish]
            env.mgr:remove(fish)
            assert.is_true(calls[fish] > before, '未清理鱼种：' .. id)
        end
    end)

    it('test_failed_handoff_does_not_start_business_move', function()
        env.mgr.ai = { custom = function() return false end, stop = function() end }
        local fish = env:land(env.player)
        env.mgr:start_move(fish, 'peck', { x = 0, y = 0, z = 0 }, nil, nil, 1, 2, 3)
        assert.is_nil(fish.Move)
    end)

    it('test_stop_cancels_pending_bite_and_start_preserves_escape_deadline', function()
        env.mgr.ai = { custom = function() return true end, pause = function() end,
            stop = function(self) self.Stopped = true end, start = function(self) self.Stopped = false end }
        local fish = env:land(env.player)
        fish.bite_aim = { Target = env.player, strike_at = 1 }
        fish.flee_at = 30
        env.mgr:stop()
        assert.is_nil(fish.bite_aim)
        env.mgr:start()
        assert.are.equal(30, fish.flee_at)
    end)
end)
