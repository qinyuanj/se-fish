-- CRAP 清理第二轮 slice-06：server/gameplay/fish_tree.lua 拆分后的行为守护。
-- 覆盖点（与拆分一一对应）：towardWater 的分区水域选中、AI 投影的启动/停止/失败日志、
-- 落地鱼与爆炸鱼共用的提鱼禁用与提鱼事件绑定、击杀落点与归属更新、收鱼两段清理、
-- 停机两段清理与连接断开、玩家死亡与离场的目标清扫、AI 受控的进入与退出、
-- 受伤前置校验与控制器血量回滚、血量通知的三条分支。
local Cfg = require('common.game_cfg')
local WaterJudge = require('common.math_water_judge')

local MODULES = { 'server.host.fish_carrier', 'server.gameplay.fish_tree' }

local function vec(x, y, z) return { x = x, y = y, z = z } end

local function signal()
    local slots = {}
    return {
        Connect = function(_, fn) slots[fn] = true; return { Disconnect = function() slots[fn] = nil end } end,
        Fire = function(_, ...)
            local copy = {}
            for fn in pairs(slots) do copy[#copy + 1] = fn end
            for _, fn in ipairs(copy) do if slots[fn] then fn(...) end end
        end,
        Count = function() local n = 0; for _ in pairs(slots) do n = n + 1 end; return n end,
    }
end

-- 假作用域：memo/effect 把回调登记到 store，effect 还给叶子一份子作用域。
-- memo 直接返回回调结果，因此 ms:d(phase) 等价于 phase 本身。
local function fake_scope(store)
    local scope = {}
    function scope:memo(name, fn) store[name] = fn; return fn(scope) end
    function scope:effect(name, fn)
        local leaf = fake_scope(store)
        store[name] = function() fn(leaf) end
        return name
    end
    function scope:d(value) return value end
    function scope:subscribe(_, fn) store.subscribed = fn end
    function scope:on_cleanup(fn) store.cleanup = fn end
    return scope
end

local Fixture = {}

function Fixture:set_up()
    self.saved = { game = rawget(_G, 'game'), Vector3 = rawget(_G, 'Vector3') }
    self.modules = {}
    for _, name in ipairs(MODULES) do
        self.modules[name] = package.loaded[name]
        package.loaded[name] = nil
    end
    self.now, self.calls, self.spawned = 500, {}, {}
    self.spawn_fail, self.receiver, self.body = nil, nil, nil
    local env = self
    -- 玩家服务缺失即可：isolate 走 Mgr.players 得到空表，不影响本文件的断言。
    _G.game = nil
    _G.Vector3 = { New = vec }
    package.loaded['server.host.fish_carrier'] = {
        spawn = function(_, opts)
            if env.spawn_fail then return nil, 'spawn-failed' end
            local carrier = {
                body = env.body or { Position = opts.Position, LinearVelocity = vec(0, 0, 0) },
                receiver = env.receiver,
            }
            env.spawned[#env.spawned + 1] = carrier
            return carrier
        end,
        despawn = function() env.calls[#env.calls + 1] = { name = 'despawn' } end,
        sync_ai_position = function() return true end,
    }
    self.Tree = require('server.gameplay.fish_tree')
    self.mgr = self.Tree.new({ clock = { now = function() return env.now end, on_frame = {} } })
    self.species_id = (next(Cfg.Fish))
    self:base_stubs()
end

function Fixture:tear_down()
    for _, name in ipairs(MODULES) do package.loaded[name] = self.modules[name] end
    package.loaded['server.host.fish_carrier'] = self.modules['server.host.fish_carrier']
    _G.game, _G.Vector3 = self.saved.game, self.saved.Vector3
end

function Fixture:base_stubs()
    local env = self
    local function rec(name)
        return function(_, ...) env.calls[#env.calls + 1] = { name = name, args = { ... } } end
    end
    for _, name in ipairs({ 'isolate', 'spawn_tree', 'request_lift', 'on_lifted', 'release',
        'set_heading', 'end_bite', 'end_move', 'end_boss_attack', 'end_air_attacks',
        'release_carried', 'publish_combat', 'publish_bite', 'start_combat_channel' }) do
        self.mgr[name] = rec(name)
    end
    self.mgr.escaping = function() return {} end
    self.mgr.players = function() return {} end
end

function Fixture:count(name)
    local n = 0
    for _, call in ipairs(self.calls) do if call.name == name then n = n + 1 end end
    return n
end

function Fixture:fish(over)
    self.mgr.next_id = (self.mgr.next_id or 0) + 1
    local fish = { Id = self.mgr.next_id, fish_id = self.species_id, mult = 1,
        State = self.Tree.State.held, threat = {},
        carrier = { body = { Position = vec(1, 2, 3) } } }
    for k, v in pairs(over or {}) do fish[k] = v end
    self.mgr.Fish[fish.Id] = fish
    return fish
end

describe('fish_tree 拆分后的水域朝向', function()
    local f
    before_each(function() f = Fixture; f:set_up() end)
    after_each(function() f:tear_down() end)

    it('区内取本区水域，区外回落到全局水域', function()
        local real_toward = WaterJudge.toward
        local seen = {}
        WaterJudge.toward = function(zones, pos) seen[#seen + 1] = zones; return real_toward(zones, pos) end
        local ok, err = pcall(function()
            local zone = Cfg.Zones[6]
            local water = zone.Scene.Waters[1]
            local fish = f:fish({ State = f.Tree.State.await_lift, Owner = { UserId = 1 },
                carrier = { body = { Position = vec(water.Center.x, water.Center.y, water.Center.z) } } })
            assert.is_true(f.mgr:release_await_lift(fish, 'leave'))
            assert.equals(zone.Scene.Waters, seen[#seen])
            assert.equals(1, f:count('set_heading'))

            local far = f:fish({ State = f.Tree.State.await_lift, Owner = { UserId = 2 },
                carrier = { body = { Position = vec(-9000, 0, -9000) } } })
            assert.is_true(f.mgr:release_await_lift(far, 'leave'))
            assert.equals(Cfg.Water.Zones, seen[#seen])
            assert.equals(2, f:count('set_heading'))
        end)
        WaterJudge.toward = real_toward
        assert.is_true(ok, tostring(err))
    end)
end)

describe('fish_tree 拆分后的 AI 投影挂载', function()
    local f
    before_each(function() f = Fixture; f:set_up() end)
    after_each(function() f:tear_down() end)

    it('没有投影时什么都不建', function()
        local store = {}
        assert.is_nil((f.mgr:mount_ai_projection(f:fish(), fake_scope(store), 'combat')))
        assert.is_nil(store['OfficialAiActive'])
    end)

    it('战斗相位启动成功，清理时停一次', function()
        local store, started, stopped = {}, 0, 0
        f.mgr.ai_projection = { start = function(_, id) started = started + 1; return true end,
            stop = function(_, id) stopped = stopped + 1 end }
        local fish = f:fish()
        f.mgr:mount_ai_projection(fish, fake_scope(store), 'combat')
        store['OfficialAiLeaf']()
        assert.equals(1, started)
        store.subscribed()
        assert.equals(1, started)
        store.cleanup()
        assert.equals(1, stopped)
    end)

    it('野性相位不启动也不订阅', function()
        local store, started, stopped = {}, 0, 0
        f.mgr.ai_projection = { start = function() started = started + 1; return true end,
            stop = function() stopped = stopped + 1 end }
        f.mgr:mount_ai_projection(f:fish(), fake_scope(store), 'wild')
        store['OfficialAiLeaf']()
        assert.equals(0, started)
        assert.equals(0, stopped)
        assert.is_nil(store.subscribed)
        assert.is_nil(store.cleanup)
    end)

    it('start 返回 false 或抛错都按失败记日志，且不置已启动', function()
        local store, logged = {}, {}
        f.mgr.logger = { error = function(msg, label, err) logged[#logged + 1] = { msg, label, err } end }
        f.mgr.ai_projection = { start = function() return false end }
        f.mgr:mount_ai_projection(f:fish(), fake_scope(store), 'combat')
        store['OfficialAiLeaf']()
        assert.equals('[FishTree] operation=AiStart', logged[1][1])
        assert.equals('start returned false', logged[1][3])

        logged = {}
        f.mgr.ai_projection = { start = function() error('start-boom') end }
        f.mgr:mount_ai_projection(f:fish(), fake_scope(store), 'combat')
        store['OfficialAiLeaf']()
        assert.matches('start%-boom', logged[1][3])
    end)

    it('stop 抛错走 AiStop 日志，没有 stop 就不调用', function()
        local store, logged = {}, {}
        f.mgr.logger = { error = function(msg, label, err) logged[#logged + 1] = { msg, label, err } end }
        f.mgr.ai_projection = { start = function() return true end, stop = function() error('stop-boom') end }
        f.mgr:mount_ai_projection(f:fish(), fake_scope(store), 'combat')
        store['OfficialAiLeaf']()
        store.cleanup()
        assert.equals('[FishTree] operation=AiStop', logged[1][1])
        assert.matches('stop%-boom', logged[1][3])

        local second, started = {}, 0
        f.mgr.ai_projection = { start = function() started = started + 1; return true end }
        f.mgr:mount_ai_projection(f:fish(), fake_scope(second), 'combat')
        second['OfficialAiLeaf']()
        second.cleanup()
        assert.equals(1, started)
    end)
end)

describe('fish_tree 拆分后的生成与击杀', function()
    local f
    before_each(function() f = Fixture; f:set_up() end)
    after_each(function() f:tear_down() end)

    it('落地鱼入参不全直接拒绝', function()
        assert.is_nil((f.mgr:spawn_landed(nil, nil, vec(0, 0, 0))))
        local ok, reason = f.mgr:spawn_landed({ UserId = 1 }, { fishId = f.species_id, mult = '1' }, vec(0, 0, 0))
        assert.is_nil(ok)
        assert.equals('bad-catch', reason)
    end)

    it('落地鱼透传载体失败原因', function()
        f.spawn_fail = true
        local fish, reason = f.mgr:spawn_landed({ UserId = 1 },
            { fishId = f.species_id, mult = 2 }, vec(0, 0, 0))
        assert.is_nil(fish)
        assert.equals('spawn-failed', reason)
    end)

    it('落地鱼关掉玩家提鱼、绑上提鱼事件并登记', function()
        local controller = { LiftedEnabled = true }
        local begin_signal, end_signal = signal(), signal()
        f.receiver = { Controller = controller }
        f.body = { Position = vec(0, 0, 0), OnLiftedBegin = begin_signal, OnLiftedEnd = end_signal }
        local player = { UserId = 9 }
        local states = 0
        f.mgr.on_state_changed = function() states = states + 1 end
        f.mgr.get_player_tree = function() return 'tree-of-9' end
        local fish = f.mgr:spawn_landed(player, { fishId = f.species_id, mult = 2 }, vec(4, 5, 6))
        assert.is_false(controller.LiftedEnabled)
        assert.equals('tree-of-9', fish.holder_tree)
        assert.equals(f.Tree.State.await_lift, fish.State)
        assert.equals(fish, f.mgr.Fish[fish.Id])
        assert.equals(2, #fish.conns)
        assert.equals(1, f:count('isolate'))
        assert.equals(1, f:count('spawn_tree'))
        assert.equals(1, f:count('request_lift'))
        assert.equals(1, states)
        local lifted = { UnitId = 77 }
        begin_signal:Fire(lifted)
        assert.equals(fish, f.calls[#f.calls].args[1])
        assert.equals(lifted, f.calls[#f.calls].args[2])
        end_signal:Fire()
        assert.equals('release', f.calls[#f.calls].name)
    end)

    it('落地鱼没有提鱼事件时不设连接', function()
        f.body = { Position = vec(0, 0, 0) }
        local fish = f.mgr:spawn_landed({ UserId = 3 }, { fishId = f.species_id, mult = 1 }, vec(0, 0, 0))
        assert.is_nil(fish.conns)
        assert.equals(1, f:count('request_lift'))
        assert.is_nil(fish.holder_tree)
    end)

    it('爆炸鱼同样关掉玩家提鱼并按 TTL 记野性到期', function()
        local controller = { LiftedEnabled = true }
        f.receiver = { Controller = controller }
        local fish = f.mgr:spawn_blast_fish(f.species_id, 3, vec(0, 0, 0), { UserId = 5 })
        assert.is_false(controller.LiftedEnabled)
        local ttl = (Cfg.Ability.Throw and Cfg.Ability.Throw.FishTtlSec) or 60
        assert.equals(500 + ttl, fish.wild_until)
        assert.equals(f.Tree.State.wild, fish.State)
        assert.equals(1, f:count('spawn_tree'))
    end)

    it('击杀取持鱼玩家脚下，并推持有状态与任务计数', function()
        local pushed, notified = {}, {}
        f.mgr.cast = { PushState = function(_, player) pushed[#pushed + 1] = player end }
        f.mgr.Quest = { notify = function(_, kind, player, payload)
            notified[#notified + 1] = { kind = kind, player = player, payload = payload }
        end }
        local holder = { UserId = 12, Character = { Position = vec(7, 8, 9) } }
        local owner = { UserId = 13 }
        local fish = f:fish({ State = f.Tree.State.held, holder = holder, Owner = owner })
        local result = f.mgr:take_killed(fish)
        assert.equals(7, result.position.x)
        assert.equals(1, #pushed)
        assert.equals(holder, pushed[1])
        assert.equals('Kill', notified[1].kind)
        assert.equals(owner, notified[1].player)
        assert.equals('kill:' .. fish.Id, notified[1].payload.eventId)
        assert.is_nil(f.mgr.Fish[fish.Id])
    end)

    it('击杀非持有鱼退回鱼身位置，没有载具时用落点', function()
        local fish = f:fish({ State = f.Tree.State.wild, carrier = { body = { Position = vec(1, 1, 1) } } })
        assert.equals(1, f.mgr:take_killed(fish).position.x)

        local air = f:fish({ State = f.Tree.State.wild, Anchor = vec(4, 4, 4), carrier = { body = {} } })
        assert.equals(4, f.mgr:take_killed(air).position.x)
    end)

    it('不在册的鱼击杀返回 nil', function()
        assert.is_nil(f.mgr:take_killed(nil))
        assert.is_nil(f.mgr:take_killed({ Id = 404, State = f.Tree.State.wild, carrier = { body = {} } }))
    end)
end)

describe('fish_tree 拆分后的收鱼与停机', function()
    local f
    before_each(function() f = Fixture; f:set_up() end)
    after_each(function() f:tear_down() end)

    it('收鱼先停攻击再退场，第二段回收资产', function()
        local removed, conns, destroyed = {}, {}, {}
        local ai = { remove = function(_, fish) removed[#removed + 1] = fish end }
        f.mgr.ai = ai
        f.mgr.Ability = { remove_fish = function(_, fish) f.calls[#f.calls + 1] = { name = 'ability' } end }
        local holder = { UserId = 21 }
        local fish = f:fish({ holder = holder, Carry = { target_player = holder }, discharge_at = 1,
            wake_at = 9, MoveName = 'swim',
            conns = { { Disconnect = function() conns[#conns + 1] = 'a' end },
                { Disconnect = function() conns[#conns + 1] = 'b' end } },
            mount = { Destroy = function() destroyed[#destroyed + 1] = true end } })
        f.mgr.held[holder.UserId] = fish
        f.mgr:cleanup_fish(fish)
        assert.is_true(fish.cleaned)
        assert.equals(1, #removed)
        assert.equals(1, f:count('release_carried'))
        assert.equals(1, f:count('end_bite'))
        assert.equals(1, f:count('end_move'))
        assert.equals(1, f:count('publish_bite'))
        assert.is_nil(fish.wake_at)
        assert.is_nil(fish.MoveName)
        assert.is_nil(f.mgr.Fish[fish.Id])
        assert.equals(1, f:count('publish_combat'))
        assert.equals(1, f:count('ability'))
        assert.equals('a,b', table.concat(conns, ','))
        assert.is_nil(fish.conns)
        assert.is_nil(f.mgr.held[holder.UserId])
        assert.equals(1, f:count('despawn'))
        assert.equals(1, #destroyed)
        assert.is_nil(fish.mount)
        f.mgr:cleanup_fish(fish)
        assert.equals(1, #removed)
    end)

    it('干净鱼收尾不碰可选依赖', function()
        assert.is_nil(f.mgr:cleanup_fish(nil))
        local fish = f:fish()
        f.mgr.ai, f.mgr.Ability = nil, nil
        f.mgr:cleanup_fish(fish)
        assert.is_nil(f.mgr.Fish[fish.Id])
        assert.equals(0, f:count('publish_bite'))
        assert.equals(1, f:count('despawn'))
    end)

    it('停机停掉攻击与 AI 侧动作并断连接', function()
        local paused, closed = 0, {}
        f.mgr.ai = { stop = function() paused = paused + 1 end }
        local fish = f:fish({ Aquatic = { leap = {} }, Carry = { target_player = {} } })
        local added = { Disconnect = function() closed[#closed + 1] = 'added' end }
        local died = { Disconnect = function() closed[#closed + 1] = 'died' end }
        f.mgr.links = { [1] = { Added = added, Died = died }, [2] = { Added = added } }
        f.mgr.combat_request_conn = { Disconnect = function() closed[#closed + 1] = 'combat' end }
        f.mgr:stop()
        assert.equals(1, paused)
        assert.equals(1, f:count('end_air_attacks'))
        assert.equals(1, f:count('end_boss_attack'))
        assert.equals(1, f:count('end_bite'))
        assert.equals(1, f:count('end_move'))
        assert.equals(2, f:count('release_carried'))
        assert.is_nil(fish.Aquatic.leap)
        assert.equals('added,died,added,combat', table.concat(closed, ','))
        assert.is_nil(f.mgr.combat_request_conn)
    end)

    it('没有 AI 时停机只停攻击', function()
        f:fish()
        f.mgr.ai = nil
        f.mgr:stop()
        assert.equals(1, f:count('end_air_attacks'))
        assert.equals(0, f:count('end_bite'))
        assert.equals(0, f:count('end_move'))
    end)

    it('断开玩家连接时只断已建的那一路', function()
        local closed = {}
        f.mgr.links = { [31] = { Died = { Disconnect = function() closed[#closed + 1] = 'died' end } } }
        f.mgr:clear_links({ UserId = 31 })
        assert.equals('died', closed[1])
        assert.is_nil(f.mgr.links[31])
        f.mgr:clear_links({ UserId = 31 })
        assert.equals(1, #closed)
    end)
end)

describe('fish_tree 拆分后的玩家死亡与离场清扫', function()
    local f
    before_each(function() f = Fixture; f:set_up() end)
    after_each(function() f:tear_down() end)

    it('玩家死亡清掉指向他的预警、携带、咬与移动', function()
        local player = { UserId = 41 }
        local aborted = {}
        f.mgr.cast = { abort = function(_, p) aborted[#aborted + 1] = p end }
        f.mgr.ai = { custom = function(_, fish) f.calls[#f.calls + 1] = { name = 'custom' } end }
        local fish = f:fish({ boss_warn = { Target = player }, Aquatic = { leap = {}, head_at = {} },
            Carry = { target_player = player }, bite_aim = { Target = player },
            Move = { Target = player }, heading = vec(1, 0, 0) })
        f.mgr:on_died(player)
        assert.equals(1, f:count('end_boss_attack'))
        assert.is_nil(fish.Aquatic.leap)
        assert.is_nil(fish.Aquatic.head_at)
        assert.equals(2, f:count('release_carried'))
        assert.equals(1, f:count('end_bite'))
        assert.equals(1, f:count('end_move'))
        assert.equals(1, f:count('set_heading'))
        assert.equals(1, #aborted)
        assert.equals(player, aborted[1])
    end)

    it('没有 AI 时只做第一轮清扫', function()
        local player = { UserId = 42 }
        f.mgr.ai = nil
        f:fish({ Carry = { target_player = player }, bite_aim = { Target = player } })
        f.mgr:on_died(player)
        assert.equals(1, f:count('release_carried'))
        assert.equals(0, f:count('end_bite'))
    end)

    it('玩家离场清目标并把待提鱼改成在逃', function()
        local player = { UserId = 51 }
        f.mgr.ai = { custom = function() end }
        local other = { UserId = 52 }
        local fish = f:fish({ Owner = player, State = f.Tree.State.await_lift,
            Carry = { target_player = player },
            boss_warn = { Target = player }, Aquatic = { leap = {}, head_at = {} },
            bite_aim = { Target = player }, Move = { Target = player }, heading = vec(0, 0, 1),
            threat = { [player] = 3, [other] = 1 }, target_override = player })
        f.mgr:on_player_removing(player)
        assert.equals(1, f:count('end_boss_attack'))
        assert.equals(1, f:count('release_carried'))
        assert.equals(1, f:count('end_bite'))
        assert.equals(1, f:count('end_move'))
        assert.equals(1, f:count('set_heading'))
        assert.is_nil(fish.threat[player])
        assert.equals(1, fish.threat[other])
        assert.is_nil(fish.target_override)
        assert.equals(f.Tree.State.escaping, fish.State)
        assert.equals(500, fish.escape_at)
        assert.equals(500 + (Cfg.Fish[f.species_id].EscapeSec or 1), fish.flee_at)
        assert.is_nil(fish.Owner)
        assert.is_nil(fish.holder)
    end)

    it('没有鱼种配置时在逃按 1 秒计时，非待提鱼不动', function()
        local player = { UserId = 53 }
        local stray = f:fish({ Owner = player, fish_id = 'not-a-fish', State = f.Tree.State.await_lift })
        f.mgr:on_player_removing(player)
        assert.equals(501, stray.flee_at)
        local wild = f:fish({ Owner = player, State = f.Tree.State.wild })
        f.mgr:on_player_removing(player)
        assert.equals(f.Tree.State.wild, wild.State)
    end)
end)

describe('fish_tree 拆分后的 AI 受控', function()
    local f
    before_each(function() f = Fixture; f:set_up() end)
    after_each(function() f:tear_down() end)

    it('没有 AI 时永远不受控', function()
        assert.is_false(f.mgr:ai_controlled(f:fish(), 600))
    end)

    it('AI 停摆即受控，首次进入清掉攻击与计时', function()
        local pauses = {}
        f.mgr.ai = { Stopped = true, pause = function(_, fish, value) pauses[#pauses + 1] = value end }
        local fish = f:fish({ control_at = nil, Phase = { pending = { 1 }, cooldown = { a = 10 } },
            Aquatic = { leap = 1, head_at = 2, head_center = 3, last_at = 1 },
            Flight = { Phase = 'dive', next_dive_at = 9 }, Carry = { target_player = {} },
            heading = vec(1, 0, 0), ActiveUntil = 1 })
        assert.is_true(f.mgr:ai_controlled(fish, 600))
        assert.equals(600, fish.control_at)
        assert.is_nil(fish.Phase.pending)
        assert.is_nil(fish.Aquatic.leap)
        assert.equals('cruise', fish.Flight.Phase)
        assert.is_false(fish.dive_active)
        assert.equals(600, fish.Aquatic.last_at)
        assert.equals(600, fish.combat_step_at)
        assert.equals(600, fish.flight_at)
        assert.equals(600, fish.phase_at)
        assert.equals(0, fish.carrier.body.LinearVelocity.x)
        assert.equals(1, f:count('release_carried'))
        assert.is_true(pauses[1])
        f.mgr:ai_controlled(fish, 700)
        assert.equals(600, fish.control_at)
    end)

    it('外部控制接口返回 true 也算受控，读失败按受控处理', function()
        f.mgr.ai = { Stopped = false, pause = function() end }
        f.mgr.Modifier = { is_controlled = function() return true end }
        local fish = f:fish({ carrier = { body = { Position = vec(0, 0, 0) } } })
        assert.is_true(f.mgr:ai_controlled(fish, 610))
        assert.equals(610, fish.control_at)

        f.mgr.Modifier = { is_controlled = function() return false end }
        local free = f:fish()
        assert.is_false(f.mgr:ai_controlled(free, 610))

        f.mgr.Modifier = { is_controlled = function() error('mod-boom') end }
        local broken = f:fish()
        assert.is_true(f.mgr:ai_controlled(broken, 610))
        assert.equals(610, broken.control_at)
    end)

    it('退出受控把冻结的计时整体后移', function()
        local pauses = {}
        f.mgr.ai = { Stopped = false, pause = function(_, fish, value) pauses[#pauses + 1] = value end }
        local fish = f:fish({ control_at = 600, ActiveUntil = 10,
            Phase = { cooldown = { a = 1, b = 2 } }, Flight = { next_dive_at = 3 },
            Aquatic = { next_leap_at = 4 }, heading = vec(1, 0, 0) })
        assert.is_false(f.mgr:ai_controlled(fish, 620))
        assert.equals(30, fish.ActiveUntil)
        assert.equals(21, fish.Phase.cooldown.a)
        assert.equals(22, fish.Phase.cooldown.b)
        assert.equals(23, fish.Flight.next_dive_at)
        assert.equals(24, fish.Aquatic.next_leap_at)
        assert.equals(620, fish.Aquatic.last_at)
        assert.is_nil(fish.control_at)
        assert.is_false(pauses[1])
        assert.equals(1, f:count('set_heading'))
    end)

    it('从未受控的鱼退出分支不动作', function()
        f.mgr.ai = { Stopped = false, pause = function() end }
        local fish = f:fish()
        assert.is_false(f.mgr:ai_controlled(fish, 620))
        assert.equals(0, f:count('set_heading'))
        assert.is_nil(fish.control_at)
    end)
end)

describe('fish_tree 拆分后的受伤与通知', function()
    local f
    before_each(function() f = Fixture; f:set_up() end)
    after_each(function() f:tear_down() end)

    it('入参不合法直接拒绝', function()
        local fish = f:fish()
        local ok, reason = f.mgr:damage_fish({ Id = 404 }, 5)
        assert.is_false(ok)
        assert.equals('invalid-fish', reason)
        ok, reason = f.mgr:damage_fish(fish, 0)
        assert.is_false(ok)
        assert.equals('invalid-amount', reason)
        ok, reason = f.mgr:damage_fish(fish, 0 / 0)
        assert.is_false(ok)
        assert.equals('invalid-amount', reason)
        ok, reason = f.mgr:damage_fish(fish, '5')
        assert.is_false(ok)
        assert.equals('invalid-amount', reason)
    end)

    it('没有载体返回 missing-carrier', function()
        local fish = f:fish()
        fish.carrier = nil
        local ok, reason = f.mgr:damage_fish(fish, 1)
        assert.is_false(ok)
        assert.equals('missing-carrier', reason)
    end)

    it('血量非有限数拒绝', function()
        local fish = f:fish({ carrier = { Health = 0 / 0 } })
        local ok, reason = f.mgr:damage_fish(fish, 1)
        assert.is_false(ok)
        assert.equals('invalid-health', reason)
    end)

    it('打到 0 走击杀通知，成功即返回 true', function()
        local died = {}
        f.mgr.on_carrier_died = function(_, carrier) died[#died + 1] = carrier; return true end
        local carrier = { Health = 10, Controller = { Health = 10 } }
        local fish = f:fish({ carrier = carrier })
        assert.is_true(f.mgr:damage_fish(fish, 50))
        assert.equals(0, carrier.Health)
        assert.equals(0, carrier.Controller.Health)
        assert.equals(carrier, died[1])
    end)

    it('击杀通知返回 false 或抛错都算失败', function()
        local carrier = { Health = 1 }
        local fish = f:fish({ carrier = carrier })
        f.mgr.on_carrier_died = function() return false end
        local ok, reason = f.mgr:damage_fish(fish, 9)
        assert.is_false(ok)
        assert.equals('on-carrier-died-failed', reason)

        carrier.Health = 1
        f.mgr.on_carrier_died = function() error('died-boom') end
        ok, reason = f.mgr:damage_fish(fish, 9)
        assert.is_false(ok)
        assert.matches('died%-boom', reason)
    end)

    it('未致死时通知状态变更，回调抛错返回失败', function()
        local carrier = { Health = 100 }
        local fish = f:fish({ carrier = carrier })
        assert.is_true(f.mgr:damage_fish(fish, 30))
        assert.equals(70, carrier.Health)

        carrier.Health = 100
        f.mgr.on_state_changed = function() end
        assert.is_true(f.mgr:damage_fish(fish, 30))

        carrier.Health = 100
        f.mgr.on_state_changed = function() error('state-boom') end
        local ok, reason = f.mgr:damage_fish(fish, 30)
        assert.is_false(ok)
        assert.matches('state%-boom', reason)
    end)

    it('控制器读失败按原因返回', function()
        local carrier = setmetatable({ Health = 100 }, { __index = function(_, key)
            if key == 'Controller' then error('ctrl-boom') end
        end })
        local fish = f:fish({ carrier = carrier })
        local ok, reason = f.mgr:damage_fish(fish, 10)
        assert.is_false(ok)
        assert.equals('read_error', reason)
    end)

    it('载体血量写失败时回滚控制器血量', function()
        local controller = { Health = 100 }
        local carrier = setmetatable({}, {
            __index = function(_, key)
                if key == 'Health' then return 100 end
                if key == 'Controller' then return controller end
            end,
            __newindex = function(_, key)
                if key == 'Health' then error('write-boom') end
            end,
        })
        local fish = f:fish({ carrier = carrier })
        local ok, reason = f.mgr:damage_fish(fish, 25)
        assert.is_false(ok)
        assert.equals('write_error', reason)
        assert.equals(100, controller.Health)
        assert.equals(100, carrier.Health)
    end)
end)
