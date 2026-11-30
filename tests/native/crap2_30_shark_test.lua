-- CRAP 清理第二轮 slice-30：server/fish_behaviors/shark.lua 的 step 拆分行为守护。
-- 覆盖点：招式段推进（起跳段/扫头段）、起跳窗口、翻滚落点选取、位移判定、
-- 翻滚接触的整秒槽与每玩家去重、接触距离与目标有效性。

local KIT = 'server.fish_behaviors.kit'
local SHARK = 'server.fish_behaviors.shark'

local saved_kit, saved_shark = package.loaded[KIT], package.loaded[SHARK]

local calls, reply

local function vec(x, y, z) return { x = x, y = y, z = z } end

package.loaded[KIT] = {
    begin_combat_frame = function(fish, now)
        calls[#calls + 1] = { 'begin', now }
        return reply.dt
    end,
    advance_head_move = function(mgr, fish, move, now, pos, params, damage)
        calls[#calls + 1] = { 'head', move and move.Name, damage }
        return reply.head
    end,
    engage_or_chase = function(mgr, fish, now, pos, params, dt, name, windup, label, skip_idle)
        calls[#calls + 1] = { 'engage', name, windup, label, skip_idle, dt }
        return reply.engage
    end,
    read_position = function(body)
        calls[#calls + 1] = { 'read', body }
        return reply.position
    end,
    segment_distance_sq = function(px, pz, ax, az, bx, bz)
        calls[#calls + 1] = { 'segment', px, pz, ax, az, bx, bz }
        return reply.distance
    end,
    init_jump_cycle = function(fish, now, combat)
        fish.JumpAt = now + combat.JumpIntervalSec
        fish.roll_slot = -1
    end,
}
package.loaded[SHARK] = nil
local Shark = require(SHARK)

local function new_mgr(opts)
    opts = opts or {}
    local mgr = { jumps = {}, started = {}, hits = {}, player_list = opts.players or {}, ai = opts.ai }
    function mgr:advance_jump(fish, now, pos, params)
        self.jumps[#self.jumps + 1] = { now = now, pos = pos }
    end
    function mgr:start_jump(fish, now, pos, params)
        self.started[#self.started + 1] = { now = now }
    end
    function mgr:players() return self.player_list end
    function mgr:is_target_valid(player, actual, params) return player.valid ~= false, player.cp or actual end
    function mgr:hit(fish, player, damage, kind)
        self.hits[#self.hits + 1] = { player = player, damage = damage, kind = kind }
    end
    return mgr
end

local function new_fish(over)
    local fish = { Id = 1, roll_hits = {}, carrier = { body = { Position = vec(0, 0, 0) } } }
    for k, v in pairs(over or {}) do fish[k] = v end
    return fish
end

local PARAMS = { SweepDamage = 30, SweepCooldownSec = 4, BiteRange = 5, RollDamage = 12 }

local function called(kind)
    local n = 0
    for _, call in ipairs(calls) do if call[1] == kind then n = n + 1 end end
    return n
end

local function last(kind)
    for i = #calls, 1, -1 do
        if calls[i][1] == kind then return calls[i] end
    end
end

before_each(function()
    calls = {}
    reply = { dt = 0.5, head = false, engage = false, position = nil, distance = 0 }
end)

after_each(function()
    package.loaded[KIT] = saved_kit
    package.loaded[SHARK] = saved_shark
end)

describe('三头鲨 step：招式段与起跳', function()
    it('没有招式段时直接进追击判定', function()
        local mgr = new_mgr()
        local fish = new_fish()
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 0), PARAMS)
        assert.are.equal(0, called('head'))
        local engage = last('engage')
        assert.are.equal('sweep', engage[2])
        assert.are.equal(PARAMS.SweepCooldownSec, engage[3])
        assert.are.equal('三头鲨', engage[4])
        assert.is_true(engage[5])
        assert.are.equal(0.5, engage[6])
        assert.are.equal(0, #mgr.hits)
    end)

    it('起跳段交给 advance_jump 并收口', function()
        local mgr = new_mgr()
        local fish = new_fish({ Move = { Name = 'jump' } })
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 0), PARAMS)
        assert.are.equal(1, #mgr.jumps)
        assert.are.equal(0, called('head'))
        assert.are.equal(0, called('engage'))
    end)

    it('扫头段被 head_move 处理掉时不再继续', function()
        reply.head = true
        local mgr = new_mgr()
        local fish = new_fish({ Move = { Name = 'sweep' } })
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 0), PARAMS)
        local head = last('head')
        assert.are.equal('sweep', head[2])
        assert.are.equal(PARAMS.SweepDamage, head[3])
        assert.are.equal(0, called('engage'))
    end)

    it('扫头段没处理掉时继续追击判定', function()
        local mgr = new_mgr()
        local fish = new_fish({ Move = { Name = 'sweep' } })
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 0), PARAMS)
        assert.are.equal(1, called('head'))
        assert.are.equal(1, called('engage'))
    end)

    it('起跳窗口到了就起跳，没到就继续', function()
        local mgr = new_mgr()
        local fish = new_fish({ JumpAt = 10 })
        Shark.shark.step(mgr, fish, 9, vec(0, 0, 0), PARAMS)
        assert.are.equal(0, #mgr.started)
        assert.are.equal(1, called('engage'))
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 0), PARAMS)
        assert.are.equal(1, #mgr.started)
        assert.are.equal(10, mgr.started[1].now)
    end)

    it('init_jump_cycle 直接挂在 shark.init 上', function()
        local fish = { roll_slot = 0 }
        Shark.shark.init(fish, 5, { JumpIntervalSec = 6 })
        assert.are.equal(11, fish.JumpAt)
        assert.are.equal(-1, fish.roll_slot)
    end)
end)

describe('三头鲨 step：翻滚接触', function()
    it('读不到实际位置就不结算', function()
        reply.engage = true
        local mgr = new_mgr({ players = { { UserId = 7 } } })
        local fish = new_fish()
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 0), PARAMS)
        assert.are.equal(1, called('read'))
        assert.are.equal(0, called('segment'))
        assert.are.equal(0, #mgr.hits)
    end)

    it('没有判定基准就不结算', function()
        reply.engage, reply.position = true, vec(3, 0, 4)
        local mgr = new_mgr({ players = { { UserId = 7 } } })
        local fish = new_fish()
        Shark.shark.step(mgr, fish, 10, nil, PARAMS)
        assert.are.equal(0, called('segment'))
        assert.are.equal(0, #mgr.hits)
    end)

    it('鱼没挪窝就不结算', function()
        reply.engage, reply.position = true, vec(1, 0, 2)
        local mgr = new_mgr({ players = { { UserId = 7 } } })
        local fish = new_fish()
        Shark.shark.step(mgr, fish, 10, vec(1, 0, 2), PARAMS)
        assert.are.equal(0, called('segment'))
        assert.are.equal(0, #mgr.hits)
    end)

    it('AI 接管时用出生点作为判定基准', function()
        reply.engage, reply.position, reply.distance = true, vec(3, 0, 4), 1
        local mgr = new_mgr({ players = { { UserId = 7 } }, ai = {} })
        local fish = new_fish({ roll_from = vec(0, 0, 0) })
        Shark.shark.step(mgr, fish, 10, vec(9, 0, 9), PARAMS)
        local segment = last('segment')
        assert.are.equal(3, segment[2])
        assert.are.equal(4, segment[3])
        assert.are.equal(0, segment[4])
        assert.are.equal(0, segment[5])
        assert.are.equal(3, segment[6])
        assert.are.equal(4, segment[7])
        assert.are.equal(1, #mgr.hits)
        assert.are.equal(PARAMS.RollDamage, mgr.hits[1].damage)
        assert.are.equal('roll', mgr.hits[1].kind)
    end)

    it('目标无效或超出咬距时不结算', function()
        reply.engage, reply.position = true, vec(3, 0, 4)
        local invalid = { UserId = 7, valid = false }
        local far = { UserId = 8, cp = vec(100, 0, 100) }
        reply.distance = PARAMS.BiteRange ^ 2 + 1
        local mgr = new_mgr({ players = { invalid, far } })
        local fish = new_fish()
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 1), PARAMS)
        assert.are.equal(1, called('segment'))
        assert.are.equal(0, #mgr.hits)
    end)

    it('同一秒内同一玩家只吃一次翻滚', function()
        reply.engage, reply.position = true, vec(3, 0, 4)
        local player = { UserId = 7 }
        local mgr = new_mgr({ players = { player, player } })
        local fish = new_fish()
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 1), PARAMS)
        assert.are.equal(1, #mgr.hits)
        assert.are.equal(10, fish.roll_slot)
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 1), PARAMS)
        assert.are.equal(1, #mgr.hits)
    end)

    it('换秒后重置该秒的命中记录', function()
        reply.engage, reply.position = true, vec(3, 0, 4)
        local player = { UserId = 7 }
        local mgr = new_mgr({ players = { player } })
        local fish = new_fish({ roll_slot = 9, roll_hits = { [player] = true } })
        Shark.shark.step(mgr, fish, 10, vec(0, 0, 1), PARAMS)
        assert.are.equal(10, fish.roll_slot)
        assert.are.equal(1, #mgr.hits)
    end)
end)
