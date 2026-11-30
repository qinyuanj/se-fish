-- CRAP 清理第二轮 slice-30：server/gameplay/fish_phases/lifted.lua 拆分后的行为守护。
-- 覆盖点：resolve_lifter 的四条分支、on_lifted 的等待判定/找不到空手抓举者/建挂点失败/挂点成功
-- 落状态与通知、HolderAlive 效果的存活判定与释放原因、帧回调与收尾销毁挂点。

local LiftedPhase = require('server.gameplay.fish_phases.lifted')

local saved_Vector3 = _G.Vector3
local saved_print = _G.print

local logs = {}
local created = {}

local function vec(x, y, z) return { x = x, y = y, z = z } end

local function state(value)
    local s = { value = value }
    function s:set(v) self.value = v end
    return s
end

local function new_es()
    return { d = function(_, signal) return signal and signal.value or nil end }
end

local function new_host(opts)
    opts = opts or {}
    created = {}
    local host = {
        State = { await_lift = 'awaitLift', held = 'held', wild = 'wild' },
        Fish = {}, held = {}, released = {}, released_await = {},
        states = {}, pushed = {}, stabilized = 0,
    }
    LiftedPhase.install(host, {
        readPosition = function() return opts.position end,
        cfg = function()
            return { LiftAttempts = 3, LiftSocket = 'origin',
                LiftSocketOffset = vec(0, 1.9, 0), AwaitDriftTolerance = 2 }
        end,
        createUnit = opts.create_unit or function(_, unit_type, values)
            local unit = { UnitType = unit_type, Destroyed = false }
            for k, v in pairs(values) do unit[k] = v end
            function unit:Destroy() self.Destroyed = true end
            created[#created + 1] = unit
            return unit
        end,
    })
    local now_value = opts.now or 0
    function host:now() return now_value end
    function host:players() return opts.players or {} end
    function host:set_state(fish, s) self.states[#self.states + 1] = { fish = fish, state = s } end
    function host:release(fish, reason)
        self.released[#self.released + 1] = { fish = fish, reason = reason }
    end
    function host:release_await_lift(fish, reason)
        self.released_await[#self.released_await + 1] = { fish = fish, reason = reason }
    end
    function host:get_player_tree(player) return opts.trees and opts.trees[player.UserId] or nil end
    function host:frame_clock() return { on_frame = { name = 'TestLiftedFrame' } } end
    function host:begin_phase_frame(fish, now)
        if opts.begin_frame then return opts.begin_frame(now) end
        return now
    end
    host.cast = opts.cast
    return host
end

local function new_player(user_id, character)
    return { UserId = user_id, Character = character or { Position = vec(0, 0, 0) } }
end

local function new_fish(owner, over)
    local fish = { Id = 1, fish_id = 'bass', mult = 1.5, State = 'awaitLift',
        Owner = owner, carrier = { body = { Parent = 'carrier' } } }
    for k, v in pairs(over or {}) do fish[k] = v end
    return fish
end

local function mount_phase(host, fish)
    local ps = { effects = {}, subs = {}, cleanups = {} }
    function ps:effect(name, fn) self.effects[name] = fn end
    function ps:subscribe(sig, fn) self.subs[#self.subs + 1] = { sig = sig, fn = fn } end
    function ps:on_cleanup(fn) self.cleanups[#self.cleanups + 1] = fn end
    LiftedPhase.mount(host, fish, ps)
    return ps
end

describe('抓举阶段（拆分后行为）', function()
    before_each(function()
        logs = {}
        _G.Vector3 = { New = function(x, y, z) return vec(x, y, z) end }
        _G.print = function(...)
            local parts = {}
            for i = 1, select('#', ...) do parts[#parts + 1] = tostring((select(i, ...))) end
            logs[#logs + 1] = table.concat(parts, ' ')
        end
    end)

    after_each(function()
        _G.print = saved_print
        _G.Vector3 = saved_Vector3
    end)

    local function logged(needle)
        for _, line in ipairs(logs) do
            if line:find(needle, 1, true) then return true end
        end
        return false
    end

    describe('抓举者解析', function()
        it('回调没带抓举者时按 lift_at 回落到所有者', function()
            local owner = new_player(7)
            local host = new_host()
            local fish = new_fish(owner)
            assert.is_nil(host:resolve_lifter(fish, nil))
            fish.lift_at = 5
            assert.same(owner, host:resolve_lifter(fish, nil))
        end)

        it('所有者自己的角色直接命中', function()
            local owner = new_player(7)
            local host = new_host()
            local fish = new_fish(owner)
            assert.same(owner, host:resolve_lifter(fish, owner.Character))
        end)

        it('别的玩家抓住时按角色反查', function()
            local owner = new_player(7)
            local other = new_player(8)
            local host = new_host({ players = { owner, other } })
            local fish = new_fish(owner)
            assert.same(other, host:resolve_lifter(fish, other.Character))
        end)

        it('角色对不上时没有抓举者', function()
            local owner = new_player(7)
            local host = new_host({ players = { owner, new_player(8) } })
            local fish = new_fish(owner)
            assert.is_nil(host:resolve_lifter(fish, { Position = vec(0, 0, 0) }))
        end)
    end)

    describe('抓举回调', function()
        it('不在等待抓举阶段时忽略回调', function()
            local owner = new_player(7)
            local host = new_host()
            local fish = new_fish(owner)
            host:on_lifted(fish, owner.Character)
            assert.are.equal(0, #host.states)
            assert.is_nil(fish.mount)
        end)

        it('找不到空手抓举者时记日志并返回', function()
            local owner = new_player(7)
            local host = new_host()
            local fish = new_fish(owner)
            host.Fish[fish.Id] = fish
            host:on_lifted(fish, nil)
            assert.is_true(logged('抓举回调找不到空手的抓举者'))
            assert.are.equal(0, #created)
        end)

        it('抓举者手上已有鱼时记日志并返回', function()
            local owner = new_player(7)
            local host = new_host()
            local fish = new_fish(owner)
            host.Fish[fish.Id] = fish
            host.held[owner.UserId] = new_fish(owner, { Id = 2 })
            host:on_lifted(fish, owner.Character)
            assert.is_true(logged('抓举回调找不到空手的抓举者'))
            assert.are.equal(0, #created)
        end)

        it('建挂点抛错时记日志并返回', function()
            local owner = new_player(7)
            local host = new_host({ create_unit = function() error('no-socket') end })
            local fish = new_fish(owner)
            host.Fish[fish.Id] = fish
            host:on_lifted(fish, owner.Character)
            assert.is_true(logged('顶鱼挂点创建失败'))
            assert.is_true(logged('no-socket'))
            assert.is_nil(fish.mount)
            assert.are.equal(0, #host.states)
        end)

        it('建挂点返回空时记日志并返回', function()
            local owner = new_player(7)
            local host = new_host({ create_unit = function() return nil end })
            local fish = new_fish(owner)
            host.Fish[fish.Id] = fish
            host:on_lifted(fish, owner.Character)
            assert.is_true(logged('顶鱼挂点创建失败'))
            assert.is_nil(fish.mount)
        end)

        it('挂点成功后落状态、绑持有关系并通知 cast', function()
            local owner = new_player(7)
            local tree = state(nil)
            local pushed = {}
            local host = new_host({ cast = { PushState = function(_, player) pushed[#pushed + 1] = player end },
                trees = { [7] = tree } })
            local fish = new_fish(owner, { holder_tree_state = state(nil) })
            host.Fish[fish.Id] = fish
            host:on_lifted(fish, owner.Character)
            assert.are.equal(1, #created)
            assert.same(created[1], fish.mount)
            assert.same(owner, fish.holder)
            assert.are.equal('held', host.states[1].state)
            assert.same(tree, fish.holder_tree)
            assert.same(tree, fish.holder_tree_state.value)
            assert.same(fish, host.held[owner.UserId])
            assert.same(created[1], fish.carrier.body.Parent)
            assert.same(owner, pushed[1])
            assert.is_true(logged('举起'))
            assert.are.equal('origin', created[1].SocketName)
            assert.are.equal('FishMount_1', created[1].Name)
            assert.same(owner.Character, created[1].Parent)
            assert.near(1.9, created[1].SocketOffset.y, 1e-9)
        end)

        it('没有 cast、持有者树与状态槽时也照常挂上', function()
            local owner = new_player(7)
            local host = new_host()
            host.get_player_tree = nil
            local fish = new_fish(owner)
            host.Fish[fish.Id] = fish
            host:on_lifted(fish, owner.Character)
            assert.same(created[1], fish.mount)
            assert.is_nil(fish.holder_tree)
            assert.same(fish, host.held[owner.UserId])
            assert.is_true(logged('举起'))
        end)
    end)

    describe('HolderAlive 效果', function()
        local function held_fish(host, over)
            local owner = new_player(7)
            local fish = new_fish(owner, over)
            host.Fish[fish.Id] = fish
            return fish
        end

        it('没有持有者树时只同步字段', function()
            local host = new_host()
            local fish = held_fish(host, { State = 'held', holder_tree_state = state(nil) })
            local ps = mount_phase(host, fish)
            ps.effects.HolderAlive(new_es())
            assert.is_nil(fish.holder_tree)
            assert.are.equal(0, #host.released)
        end)

        it('状态已不在等待或持有时不处理', function()
            local host = new_host()
            local tree = { memos = { is_alive = state(true) }, session_alive = state(false) }
            local fish = held_fish(host, { State = 'wild', holder_tree_state = state(tree) })
            local ps = mount_phase(host, fish)
            ps.effects.HolderAlive(new_es())
            assert.same(tree, fish.holder_tree)
            assert.are.equal(0, #host.released)
        end)

        it('没有存活事实时不处理', function()
            local host = new_host()
            local fish = held_fish(host, { State = 'held', holder_tree_state = state({}) })
            local ps = mount_phase(host, fish)
            ps.effects.HolderAlive(new_es())
            assert.are.equal(0, #host.released)
        end)

        it('会话断开时按离场释放持有的鱼', function()
            local host = new_host()
            local session = state(false)
            function session:now() return false end
            local tree = { memos = { is_alive = state(true) }, session_alive = session }
            local fish = held_fish(host, { State = 'held', holder_tree_state = state(tree) })
            local ps = mount_phase(host, fish)
            ps.effects.HolderAlive(new_es())
            assert.are.equal(1, #host.released)
            assert.are.equal('leave', host.released[1].reason)
            assert.are.equal(0, #host.released_await)
        end)

        it('抓举者角色死亡时按失能释放等待中的鱼', function()
            local host = new_host()
            local session = state(true)
            function session:now() return 3 end
            local tree = { memos = { is_alive = state(false) }, session_alive = session }
            local fish = held_fish(host, { holder_tree_state = state(tree) })
            local ps = mount_phase(host, fish)
            ps.effects.HolderAlive(new_es())
            assert.are.equal(1, #host.released_await)
            assert.are.equal('life', host.released_await[1].reason)
            assert.are.equal(0, #host.released)
        end)
    end)

    describe('帧回调与收尾', function()
        it('帧上没有时间就不推进', function()
            local host = new_host()
            local fish = new_fish(new_player(7), { carrier = {} })
            local ps = mount_phase(host, fish)
            ps.subs[1].fn(nil)
            assert.are.equal(0, host.stabilized)
        end)

        it('帧上有时间时先稳定再按状态推进', function()
            local host = new_host({ position = vec(100, 0, 0) })
            local anchor = vec(0, 0, 0)
            local fish = new_fish(new_player(7), { carrier = { body = {} }, Anchor = anchor })
            local ps = mount_phase(host, fish)
            ps.subs[1].fn({ now = 7 })
            assert.same(anchor, fish.carrier.body.Position)
        end)

        it('收尾销毁挂点并清字段', function()
            local host = new_host()
            local fish = new_fish(new_player(7), { carrier = {} })
            local ps = mount_phase(host, fish)
            local unit = new_host()
            local mount = { Destroyed = false }
            function mount:Destroy() self.Destroyed = true end
            fish.mount = mount
            ps.cleanups[1]()
            assert.is_true(mount.Destroyed)
            assert.is_nil(fish.mount)
            assert.is_table(unit)
        end)

        it('没有挂点时收尾不报错', function()
            local host = new_host()
            local fish = new_fish(new_player(7), { carrier = {} })
            local ps = mount_phase(host, fish)
            ps.cleanups[1]()
            assert.is_nil(fish.mount)
        end)
    end)
end)
