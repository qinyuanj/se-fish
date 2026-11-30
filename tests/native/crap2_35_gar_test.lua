-- CRAP 清理第二轮 slice-35：server/fish_behaviors/gar.lua 的 step 拆分行为守护。
-- 直接以桩 mgr 驱动 GarBehaviors.gar.step，逐段锁定：追咬前置（取消/停速等待/结算）、
-- 常规寻敌（无目标停速、脱距追击、进入咬距下锁）以及各处速度写入失败时的退让路径。

local GameCfg = require('common.game_cfg')
local Gar = require('server.fish_behaviors.gar')

local PARAMS = { BiteRange = 100, AggroRange = 800, HeadHalfAngleDeg = 60 }
local ATTACK = GameCfg.Fish.alligatorGar.Attack
local ORIGIN = { x = 0, y = 0, z = 0 }

local function capturePrint()
    local saved, lines = _G.print, {}
    _G.print = function(...)
        local words = {}
        for _, value in ipairs({ ... }) do words[#words + 1] = tostring(value) end
        lines[#lines + 1] = table.concat(words, ' ')
    end
    return saved, lines
end

-- 速度写入必失败的载体：模拟引擎拒绝写 LinearVelocity。
local function locked_body()
    return setmetatable({}, { __newindex = function() error('velocity-write-failed') end })
end

local function new_fish(over)
    local fish = {
        fish_id = 'alligatorGar',
        Id = 11,
        facing = { x = 1, y = 0, z = 0 },
        carrier = { body = {} },
        bite_aim = nil,
    }
    for key, value in pairs(over or {}) do fish[key] = value end
    return fish
end

local function new_mgr()
    local mgr = {
        log = {},
        valid = true,
        apos = { x = 1, y = 0, z = 0 },
        target = nil,
        tpos = { x = 1, y = 0, z = 0 },
        speed_value = 100,
        ai = nil,
    }
    function mgr:note(name) self.log[#self.log + 1] = name end
    function mgr:is_target_valid(target, pos, params)
        self:note('is_target_valid')
        return self.valid, self.apos
    end
    function mgr:end_bite(fish, reason) self:note('end_bite:' .. reason) end
    function mgr:hit(fish, target, damage, kind, label)
        self:note(table.concat({ 'hit', tostring(damage), kind, tostring(label) }, ':'))
    end
    function mgr:choose_target(fish, pos, params)
        self:note('choose_target')
        return self.target, self.tpos
    end
    function mgr:speed(fish) return self.speed_value end
    function mgr:face(fish, ux, uz, params) self:note('face') end
    function mgr:lock_bite(fish, target, pos, tpos, now, params) self:note('lock_bite') end
    return mgr
end

local function new_ai()
    local ai = { log = {} }
    function ai:custom(fish) self.log[#self.log + 1] = 'custom' end
    function ai:Chase(fish, character, speed, distance, range)
        self.log[#self.log + 1] = table.concat({ 'Chase', tostring(character), tostring(speed),
            tostring(distance), tostring(range) }, ':')
    end
    return ai
end

describe('TestCrap2S35Gar', function()
    it('test_init_clears_bite_aim', function()
        local fish = new_fish({ bite_aim = { Target = { UserId = 7 }, strike_at = 0 } })
        Gar.gar.init(fish)
        assert.is_nil(fish.bite_aim)
    end)

    it('test_idle_without_target_hands_over_to_ai_and_stops', function()
        local mgr, ai, fish = new_mgr(), new_ai(), new_fish()
        mgr.ai = ai
        Gar.gar.step(mgr, fish, 10, ORIGIN, PARAMS)
        assert.same({ 'choose_target' }, mgr.log)
        assert.same({ 'custom' }, ai.log)
        local v = fish.carrier.body.LinearVelocity
        assert.same(0, v.x)
        assert.same(0, v.y)
        assert.same(0, v.z)
    end)

    it('test_idle_without_ai_only_stops', function()
        local mgr, ai, fish = new_mgr(), new_ai(), new_fish()
        mgr.ai = nil
        Gar.gar.step(mgr, fish, 10, ORIGIN, PARAMS)
        assert.same({ 'choose_target' }, mgr.log)
        assert.same({}, ai.log)
        assert.same(0, fish.carrier.body.LinearVelocity.z)
    end)

    it('test_idle_velocity_failure_keeps_step_alive', function()
        local mgr = new_mgr()
        local fish = new_fish({ carrier = { body = locked_body() } })
        local saved, lines = capturePrint()
        local ok, err = pcall(function() Gar.gar.step(mgr, fish, 10, ORIGIN, PARAMS) end)
        _G.print = saved
        assert.is_true(ok, tostring(err))
        local text = table.concat(lines, '\n')
        assert.matches('[FishTree] 鳄雀鳝无目标停速 LinearVelocity 失败', text, nil, true)
        assert.matches('fish=' .. tostring(fish.Id), text, nil, true)
        assert.matches('velocity-write-failed', text, nil, true)
        assert.same({ 'choose_target' }, mgr.log)
    end)

    it('test_invalid_bite_target_cancels_then_chases', function()
        local mgr = new_mgr()
        mgr.valid = false
        mgr.target = { Character = 'player7' }
        mgr.tpos = { x = 1, y = 0, z = 0 }
        local fish = new_fish({ bite_aim = { Target = { UserId = 7 }, strike_at = 100 } })
        Gar.gar.step(mgr, fish, 10, ORIGIN, PARAMS)
        assert.same({ 'is_target_valid', 'end_bite:cancel', 'choose_target', 'lock_bite' }, mgr.log)
        assert.same(0, fish.carrier.body.LinearVelocity.x)
    end)

    it('test_bite_target_out_of_range_cancels', function()
        local mgr = new_mgr()
        mgr.valid = true
        mgr.apos = { x = PARAMS.BiteRange + 1, y = 0, z = 0 }
        local fish = new_fish({ bite_aim = { Target = { UserId = 7 }, strike_at = 100 } })
        Gar.gar.step(mgr, fish, 10, ORIGIN, PARAMS)
        assert.same({ 'is_target_valid', 'end_bite:cancel', 'choose_target' }, mgr.log)
        assert.same(0, fish.carrier.body.LinearVelocity.z)
    end)

    it('test_bite_stop_velocity_failure_aborts_frame', function()
        local mgr = new_mgr()
        local fish = new_fish({
            carrier = { body = locked_body() },
            bite_aim = { Target = { UserId = 7 }, strike_at = 100 },
        })
        local saved, lines = capturePrint()
        local ok, err = pcall(function() Gar.gar.step(mgr, fish, 10, ORIGIN, PARAMS) end)
        _G.print = saved
        assert.is_true(ok, tostring(err))
        assert.matches('追咬停速 LinearVelocity 失败', table.concat(lines, '\n'), nil, true)
        -- 写失败即收咬取消，本帧不再寻敌
        assert.same({ 'is_target_valid', 'end_bite:cancel' }, mgr.log)
    end)

    it('test_bite_waits_before_strike_at', function()
        local mgr = new_mgr()
        local fish = new_fish({ bite_aim = { Target = { UserId = 7 }, strike_at = 100 } })
        Gar.gar.step(mgr, fish, 90, ORIGIN, PARAMS)
        -- 只写停速、既不结算也不寻敌
        assert.same({ 'is_target_valid' }, mgr.log)
        assert.same(0, fish.carrier.body.LinearVelocity.x)
    end)

    it('test_bite_in_head_zone_hits_target', function()
        local mgr = new_mgr()
        mgr.apos = { x = 1, y = 0, z = 0 }
        local fish = new_fish({
            facing = { x = 1, y = 0, z = 0 },
            bite_aim = { Target = { UserId = 7 }, strike_at = 100 },
        })
        Gar.gar.step(mgr, fish, 100, ORIGIN, PARAMS)
        -- 结算后同一帧继续寻敌（与原实现一致）
        assert.same({ 'is_target_valid', 'end_bite:bite',
            'hit:' .. tostring(ATTACK) .. ':bite:首领追咬', 'choose_target' }, mgr.log)
    end)

    it('test_bite_from_behind_misses_and_logs', function()
        local mgr = new_mgr()
        mgr.apos = { x = -1, y = 0, z = 0 }
        local fish = new_fish({
            facing = { x = 1, y = 0, z = 0 },
            bite_aim = { Target = { UserId = 7 }, strike_at = 100 },
        })
        local saved, lines = capturePrint()
        Gar.gar.step(mgr, fish, 100, ORIGIN, PARAMS)
        _G.print = saved
        assert.same({ 'is_target_valid', 'end_bite:miss', 'choose_target' }, mgr.log)
        local text = table.concat(lines, '\n')
        assert.matches('[FishTree] 首领咬空（绕后）', text, nil, true)
        assert.matches('target=7', text, nil, true)
    end)

    it('test_out_of_range_chase_hands_over_to_ai', function()
        local mgr, ai, fish = new_mgr(), new_ai(), new_fish()
        mgr.ai = ai
        mgr.target = { Character = 'player7' }
        mgr.tpos = { x = 0, y = 0, z = PARAMS.BiteRange + 200 }
        Gar.gar.step(mgr, fish, 10, ORIGIN, PARAMS)
        assert.same({ 'choose_target', 'face' }, mgr.log)
        assert.same({ table.concat({ 'Chase', 'player7', '100',
            tostring(PARAMS.BiteRange), tostring(PARAMS.AggroRange) }, ':') }, ai.log)
        -- 交给宿主 AI 时不重复自写速度
        assert.is_nil(fish.carrier.body.LinearVelocity)
    end)

    it('test_out_of_range_chase_without_ai_writes_velocity', function()
        local mgr, fish = new_mgr(), new_fish()
        mgr.ai = nil
        mgr.target = { Character = 'player7' }
        mgr.tpos = { x = 0, y = 0, z = PARAMS.BiteRange + 200 }
        Gar.gar.step(mgr, fish, 10, ORIGIN, PARAMS)
        assert.same({ 'choose_target', 'face' }, mgr.log)
        local v = fish.carrier.body.LinearVelocity
        assert.same(0, v.x)
        assert.same(0, v.y)
        assert.same(100, v.z)
    end)

    it('test_in_range_target_locks_bite', function()
        local mgr, fish = new_mgr(), new_fish()
        mgr.target = { Character = 'player7' }
        mgr.tpos = { x = 1, y = 0, z = 0 }
        Gar.gar.step(mgr, fish, 42, ORIGIN, PARAMS)
        assert.same({ 'choose_target', 'lock_bite' }, mgr.log)
        assert.same(0, fish.carrier.body.LinearVelocity.x)
    end)

    it('test_lock_velocity_failure_skips_lock', function()
        local mgr = new_mgr()
        mgr.target = { Character = 'player7' }
        mgr.tpos = { x = 1, y = 0, z = 0 }
        local fish = new_fish({ carrier = { body = locked_body() } })
        local saved, lines = capturePrint()
        local ok, err = pcall(function() Gar.gar.step(mgr, fish, 42, ORIGIN, PARAMS) end)
        _G.print = saved
        assert.is_true(ok, tostring(err))
        assert.matches('锁定前停速 LinearVelocity 失败', table.concat(lines, '\n'), nil, true)
        assert.same({ 'choose_target' }, mgr.log)
    end)
end)
