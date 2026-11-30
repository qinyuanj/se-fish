-- FishAi 指令下发与施法信号的边界行为（CRAP 切片 17）。
-- 用自定义 env 加载被测文件，官方 AI 包被替换成记录调用次数的假表。
local real_new

local function make_ai_api()
    local calls = { start = 0, stop_ai = 0, stop_move = 0, basic = 0 }
    local api = {}
    api.calls, api.on_basic = calls, nil
    api.Funcs = {
            StartAI = function() calls.start = calls.start + 1 end,
            StopAI = function() calls.stop_ai = calls.stop_ai + 1 end,
            StopMove = function() calls.stop_move = calls.stop_move + 1 end,
        MoveDirection = function(unit, dir, a, b) calls.direction = { unit = unit, dir = dir, a = a, b = b } end,
        ChaseTarget = function(unit, target, range, dist)
            calls.chase = { unit = unit, target = target, range = range, dist = dist }
        end,
        BasicCommand = function(receiver, cmd, index)
            calls.basic = calls.basic + 1
            calls.basic_args = { receiver = receiver, cmd = cmd, index = index }
            if api.on_basic then api.on_basic() end
        end,
    }
    api.Configs = { CMD_ABILITY = 7 }
    return api
end

local function make_mgr(api)
    local env = setmetatable({}, { __index = _G })
    env.require = function(name)
        if name == 'server.packages.official_ai_feature.api' then return api end
        return require(name)
    end
    local mgr = assert(loadfile('server/host/fish_ai.lua', 't', env))()
    mgr.ai_api = api
    local stop_ability = { calls = 0 }
    mgr.AbilityAPI = {
        StopAbility = function(receiver, index)
            stop_ability.calls = stop_ability.calls + 1
            stop_ability.args = { receiver = receiver, index = index }
        end,
    }
    mgr.stop_ability = stop_ability
    return mgr
end

local function make_fish()
    return {
        Id = 11,
        carrier = {
            receiver = { Controller = { WalkSpeed = 0 }, Position = { x = 0, y = 0, z = 0 } },
            body = { Position = { x = 1, y = 2, z = 3 } },
            receiver_offset = { x = 0.5, y = 0, z = 0 },
            ai_owns_movement = false,
        },
    }
end

local function make_record(overrides)
    local record = {
        ready = true,
        cancelled = false,
        receiver = { name = 'receiver' },
        entry = { Index = 3 },
    }
    for key, value in pairs(overrides or {}) do record[key] = value end
    return record
end

local function make_cast_api(signals)
    return {
        GetAbility = function() return { script = true } end,
        GetAbilityByScript = function()
            return { getSignals = function() return signals end }
        end,
    }
end

before_each(function()
    real_new = Vector3.New
    Vector3.New = function(x, y, z)
        return { x = x, y = y, z = z }
    end
end)

after_each(function()
    Vector3.New = real_new
end)

describe('FishAi.attach', function()
    it('空鱼与缺接收单位一律拒绝', function()
        local mgr = make_mgr(make_ai_api())
        assert.is_false(mgr:attach(nil))
        assert.is_false(mgr:attach({ Id = 1 }))
        assert.is_false(mgr:attach({ Id = 2, carrier = {} }))
        assert.is_false(mgr:attach({ Id = 3, carrier = { receiver = {} } }))
        assert.is_false(mgr:attach({ Id = 4, carrier = { receiver = { Controller = false } } }))
    end)

    it('接收单位齐全时打上挂接标记', function()
        local mgr = make_mgr(make_ai_api())
        local fish = make_fish()
        assert.is_true(mgr:attach(fish))
        assert.is_true(fish.ai_leaf.attached)
    end)
end)

describe('FishAi.command', function()
    it('停机、暂停与缺 Controller 时都不下发', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local target = { Position = { x = 0, z = 0 } }
        mgr:stop()
        assert.is_false(mgr:command(make_fish(), 'chase', target, nil, 3, 5, 2))
        mgr:start()
        local paused = make_fish()
        paused.ai_leaf = { paused = true }
        assert.is_false(mgr:command(paused, 'chase', target, nil, 3, 5, 2))
        local no_controller = make_fish()
        no_controller.carrier.receiver.Controller = nil
        assert.is_false(mgr:command(no_controller, 'chase', target, nil, 3, 5, 2))
        assert.are.equal(0, api.calls.start)
    end)

    it('朝向指令落到 MoveDirection 并写回站位与速度', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        assert.is_true(mgr:move_direction(fish, { x = 0, z = 1 }, 5))
        local unit = fish.carrier.receiver
        assert.are.equal(1.5, unit.Position.x)
        assert.are.equal(2, unit.Position.y)
        assert.are.equal(3, unit.Position.z)
        assert.are.equal(5, unit.Controller.WalkSpeed)
        assert.are.equal(1, api.calls.start)
        assert.are.equal(2, api.calls.stop_move)
        assert.are.equal(0, api.calls.direction.a)
        assert.is_true(fish.carrier.ai_owns_movement)
        assert.are.equal('direction', fish.ai_leaf.Mode)
    end)

    it('相同指令不重复下发，脱离所有权后重新下发', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        local target = { Position = { x = 0, z = 0 } }
        assert.is_true(mgr:Chase(fish, target, 3, 5, 2))
        assert.is_true(mgr:Chase(fish, target, 3, 5, 2))
        assert.are.equal(1, api.calls.start)
        assert.are.equal(5, api.calls.chase.dist)
        assert.are.equal(2, api.calls.chase.range)
        fish.carrier.ai_owns_movement = false
        assert.is_true(mgr:Chase(fish, target, 3, 5, 2))
        assert.are.equal(2, api.calls.start)
    end)

    it('贴进射程又被拉开时按新距离重发', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        local target = { Position = { x = 0, z = 3 } }
        assert.is_true(mgr:Chase(fish, target, 3, 5, 2))
        assert.are.equal(3, fish.ai_leaf.last_distance)
        target.Position = { x = 0, z = 10 }
        assert.is_true(mgr:Chase(fish, target, 3, 5, 2))
        assert.are.equal(2, api.calls.start)
        assert.is_true(fish.ai_leaf.last_distance > 5)
    end)

    it('引擎下发失败时清空模式并回落到自定义态', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        local target = { Position = { x = 0, z = 0 } }
        fish.carrier.body = nil
        assert.is_false(mgr:Chase(fish, target, 3, 5, 2))
        assert.is_nil(fish.ai_leaf.Mode)
        assert.is_false(fish.carrier.ai_owns_movement)
        assert.is_false(fish.ai_leaf.initialized)
    end)
end)

describe('FishAi.cast_fish', function()
    it('停机、暂停、无记录、未就绪、已取消与载体死亡都不施法', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        fish.ability_record = make_record()
        mgr:stop()
        assert.is_false(mgr:cast_fish(fish))
        mgr:start()
        fish.ai_leaf = { paused = true }
        assert.is_false(mgr:cast_fish(fish))
        fish.ai_leaf = {}
        fish.ability_record = nil
        assert.is_false(mgr:cast_fish(fish))
        fish.ability_record = make_record({ ready = false })
        assert.is_false(mgr:cast_fish(fish))
        fish.ability_record = make_record({ cancelled = true })
        assert.is_false(mgr:cast_fish(fish))
        fish.ability_record = make_record()
        fish.carrier.dead = true
        assert.is_false(mgr:cast_fish(fish))
        assert.are.equal(0, api.calls.basic)
    end)

    it('技能信号缺失时不动手', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        fish.ability_record = make_record()
        mgr.AbilityAPI = { GetAbility = function() return nil end }
        assert.is_false(mgr:cast_fish(fish))
        mgr.AbilityAPI = { GetAbility = function() return {} end, GetAbilityByScript = function() return {} end }
        assert.is_false(mgr:cast_fish(fish))
        assert.are.equal(0, api.calls.basic)
    end)

    it('同步发出的 CastStart 记为成功并断开连接', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        fish.ability_record = make_record()
        local connection = { disconnected = false }
        connection.Disconnect = function(self) self.disconnected = true end
        local signals = {
            CastStart = { Connect = function(_, fn) api.on_basic = fn; return connection end },
        }
        mgr.AbilityAPI = make_cast_api(signals)
        assert.is_true(mgr:cast_fish(fish))
        assert.are.equal(1, api.calls.basic)
        assert.are.equal(7, api.calls.basic_args.cmd)
        assert.are.equal(3, api.calls.basic_args.index)
        assert.is_true(connection.disconnected)
    end)

    it('本次调用没有发出 CastStart 时不算成功', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        fish.ability_record = make_record()
        local connection = { disconnected = false }
        connection.Disconnect = function(self) self.disconnected = true end
        mgr.AbilityAPI = make_cast_api({ CastStart = { Connect = function() return connection end } })
        assert.is_false(mgr:cast_fish(fish))
        assert.is_true(connection.disconnected)
    end)

    it('技能接口抛错时只报错不抛出', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        fish.ability_record = make_record()
        mgr.AbilityAPI = { GetAbility = function() error('boom') end }
        assert.is_false(mgr:cast_fish(fish))
        assert.are.equal(0, api.calls.basic)
    end)
end)

describe('FishAi 生命周期', function()
    it('remove 清空叶子并把移动权还给载体', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        local target = { Position = { x = 0, z = 0 } }
        assert.is_true(mgr:Chase(fish, target, 3, 5, 2))
        assert.is_true(mgr:remove(fish))
        assert.is_nil(fish.ai_leaf)
        assert.is_false(fish.carrier.ai_owns_movement)
        assert.is_true(mgr:remove(nil))
    end)

    it('pause 走 custom 并在有就绪记录时停掉技能', function()
        local api = make_ai_api()
        local mgr = make_mgr(api)
        local fish = make_fish()
        fish.ability_record = make_record()
        mgr:pause(fish, true)
        assert.is_true(fish.ai_leaf.paused)
        assert.are.equal(1, mgr.stop_ability.calls)
        assert.are.equal(3, mgr.stop_ability.args.index)
        mgr:pause(fish, false)
        assert.is_false(fish.ai_leaf.paused)
        assert.are.equal(1, mgr.stop_ability.calls)
    end)
end)
