-- 切片 24 行为测试：eel.lua 的 step 拆出的 helper（wake_up / try_sleep / advance_discharge / begin_discharge / cast_discharge）。
-- 与 eel_combat_test.lua 分工：那边守整条状态机，这里专打拆分后每帧的边界帧——
-- 睡眠未到期不得提前唤醒、预警未到期不得施法、施法被拒只重试不计数、没有 Quaternion 也照睡。
local FishEscape = require('tests.support.fish_escape')

-- 放下一条电鳗；castOk 决定每次施法结果
local function droppedEel(env, castOk)
    env:prepare()
    local log = { casts = 0, published = {} }
    env.castOk = castOk or function() return true end
    env.mgr.Ability = {
        equip_fish = function() return true end,
        cast_fish = function()
            if not env.castOk() then return false end
            log.casts = log.casts + 1
            return true
        end,
        remove_fish = function() end,
    }
    env.mgr.combat_publisher = function(payload) log.published[#log.published + 1] = payload end
    local fish = env:held_fish(env.player, 'eel')
    env.mgr:drop(env.player)
    return fish, log
end

local function at(env, now, times)
    env.now = now
    for _ = 1, times or 1 do env.mgr:update() end
end

-- 五次放电一秒一次：0 起手预警，i+0.5 放电，i+1 收尾
local function dischargeAll(env)
    at(env, 0)
    for i = 0, 4 do
        at(env, i + 0.5)
        at(env, i + 1)
    end
end

describe('TestCrap224Eel', function()
    local env

    before_each(function()
        env = FishEscape.new()
        env:set_up()
    end)
    after_each(function()
        env:tear_down()
    end)

    it('test_no_cast_before_windup_time', function()
        -- begin_discharge 的预警帧：放电时刻还没到，本帧不得施法
        local fish, log = droppedEel(env)
        at(env, 0)
        assert.are.equal(0, log.casts)
        assert.are.equal('attacking', fish.State)
        at(env, 0.4)
        assert.are.equal(0, log.casts, '预警未到期不施法')
        assert.are.equal(0.5, fish.discharge_at)
    end)

    it('test_rejected_cast_retries_without_counting', function()
        -- cast_discharge 的失败分支：被拒不计数、不入睡，下一帧同一时刻重试
        local fish, log = droppedEel(env, function() return false end)
        at(env, 0)
        at(env, 0.5)
        assert.are.equal(0, log.casts)
        assert.are.equal(0, fish.discharges, '被拒不得计数')
        assert.are.equal('attacking', fish.State, '被拒不得入睡')
        assert.is_true(fish.cast_rejected)
        env.castOk = function() return true end
        at(env, 0.5)
        assert.are.equal(1, log.casts, '同帧重试成功')
        assert.are.equal(1, fish.discharges)
        assert.is_nil(fish.cast_rejected)
    end)

    it('test_sleeping_frame_before_wake_time_returns_early', function()
        -- wake_up 的未到期分支：睡眠帧直接返回，不推动状态也不发快照
        local fish, log = droppedEel(env)
        dischargeAll(env)
        at(env, 5)
        assert.are.equal('sleeping', fish.State)
        local published = #log.published
        at(env, 14.9)
        assert.are.equal('sleeping', fish.State, '未到唤醒时刻继续睡')
        assert.are.equal(published, #log.published, '睡眠帧不得推战斗快照')
        at(env, 15)
        -- 唤醒帧先发布 combat，同帧再重新起手（与原实现一致）
        assert.are.equal('attacking', fish.State, '唤醒后同帧重新起手')
        assert.are.equal('combat', log.published[#log.published - 1].state)
        assert.are.equal('attacking', log.published[#log.published].state)
    end)

    it('test_sleep_roll_without_quaternion_still_sleeps', function()
        -- try_sleep 的旋转兜底：没有 Quaternion 时照睡，只是不写躺姿
        local fish = droppedEel(env)
        dischargeAll(env)
        local oldQuaternion = _G.Quaternion
        _G.Quaternion = nil
        local ok, err = pcall(function()
            at(env, 5)
            assert.are.equal('sleeping', fish.State)
        end)
        _G.Quaternion = oldQuaternion
        assert.is_true(ok, tostring(err))
    end)
end)
