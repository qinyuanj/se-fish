-- 第 46 片：阶段首领每帧驱动（update_boss_phase）与出招分流（strike_boss_attack）的分支补测。
-- 只驱动真实 server/gameplay/fish_tree.lua + server/gameplay/fish_phases/boss.lua：
-- 载具（server.host.fish_carrier）与引擎全局走替身，carry_mount / boss_phase / gar_bite_notice 全用真模块。
--
-- 失败方式（先列后写）：
--   1. 一帧里没有阶段态却继续驱动（应当移除这条鱼，且不再选目标）；
--   2. 阶段切换、被打断、阶段已不在存活态时预警不收（咬击圈留在场上）；
--   3. 收起预警的原因串串味（阶段去向 / 打断原因 / 目标消失三种写法）；
--   4. 踩踏、致命吐息、抓取、普通命中四类出招走错分支（抓取不叼人、吐息按普通命中结算）；
--   5. 抓取不看半径（离得远还叼人）或没目标位置也算咬中；
--   6. 首帧没有 phase_at 基准时不按 0 秒推进。
local GameCfg = require('common.game_cfg')
local Phase = require('common.boss_phase')

local function vec(x, y, z)
    return { x = x, y = y, z = z }
end

describe('TestCrap2_46BossPhaseDrive', function()
    local ctx
    local saved

    local function new_fish(id, fish_id, position, health)
        local body = { UnitType = 'FishCarrier', Position = vec(position.x, position.y, position.z),
            Parent = nil, LinearVelocity = vec(0, 0, 0), Rotation = nil }
        return { Id = id, fish_id = fish_id, Yaw = 0, Anchor = vec(position.x, position.y, position.z),
            carrier = { body = body, Health = health or GameCfg.Fish[fish_id].Health,
                MaxHealth = GameCfg.Fish[fish_id].Health, dead = false }, threat = {} }
    end

    local function new_player(user_id, position)
        return { UserId = user_id, Character = { Position = vec(position.x, position.y, position.z),
            Controller = { Health = 100, MaxHealth = 100 } } }
    end

    -- 最小阶段配置：招式表 / 招式集 / 阈值都可覆写，阈值留空即本帧不跨阶段。
    local function phase_cfg(over)
        local cfg = { Thresholds = {}, AttackSets = { normal = {} }, Attacks = {} }
        for key, value in pairs(over or {}) do cfg[key] = value end
        return cfg
    end

    -- 冷却按建态时刻起算，所以阶段态建在十秒前，第一帧就能出手。
    local function new_state(cfg, fish)
        return Phase.new(cfg, ctx.now - 10, fish.carrier.body.Position)
    end

    local function frame(fish, now)
        ctx.now = now
        ctx.mgr:update_boss_phase(fish, now, fish.carrier.body.Position)
    end

    before_each(function()
        saved = { Vector3 = rawget(_G, 'Vector3'), Quaternion = rawget(_G, 'Quaternion'),
            RaycastParams = rawget(_G, 'RaycastParams'), game = rawget(_G, 'game'),
            carrier = package.loaded['server.host.fish_carrier'],
            boss = package.loaded['server.gameplay.fish_phases.boss'],
            tree = package.loaded['server.gameplay.fish_tree'] }
        ctx = { now = 100, players = {}, hits = {}, bites = {}, removed = {}, mounts = {},
            ai_calls = 0, choose_calls = 0, combat = 0, valid = true }
        _G.Vector3 = { New = vec }
        _G.Quaternion = { New = function() return {} end, FromEulerAngles = function() return {} end }
        _G.RaycastParams = { new = function() return {} end }
        _G.game = { GetService = function(_, name)
            if name == 'World' then return { GetServerTime = function() return ctx.now end } end
            if name == 'Players' then return { GetPlayers = function() return ctx.players end } end
            return {}
        end }
        package.loaded['server.host.fish_carrier'] = {
            spawn = function() return nil end,
            despawn = function() end,
            sync_position = function() end,
            sync_ai_position = function() end,
            attach_to_socket = function(_, unit, host, socket_name, offset)
                local mount = { UnitType = 'SkeletalSocketMount', Parent = host,
                    SocketName = socket_name, SocketOffset = offset, Destroyed = false }
                function mount:Destroy() self.Destroyed = true end
                ctx.mounts[#ctx.mounts + 1] = mount
                return { Ok = true, mount = mount, Offset = offset }
            end,
            detach_from_socket = function() return true end,
        }
        package.loaded['server.gameplay.fish_phases.boss'] = nil
        package.loaded['server.gameplay.fish_tree'] = nil
        ctx.mgr = assert(loadfile('server/gameplay/fish_tree.lua'))()
        ctx.mgr.World = _G.game:GetService('World')
        -- 只替换与本片无关的宿主接缝（索敌、命中、移除、广播）；阶段机与叼人逻辑走真代码。
        ctx.mgr.ai = nil
        ctx.mgr.players = function() return ctx.players end
        ctx.mgr.face = function() end
        ctx.mgr.now = function() return ctx.now end
        ctx.mgr.speed = function() return 10 end
        ctx.mgr.choose_target = function()
            ctx.choose_calls = ctx.choose_calls + 1
            return ctx.target, ctx.tpos
        end
        ctx.mgr.is_target_valid = function(_, player, position)
            return ctx.valid ~= false, ctx.target_pos or position
        end
        ctx.mgr.hit = function(_, fish, target, damage, kind)
            ctx.hits[#ctx.hits + 1] = { fish = fish, target = target, damage = damage, kind = kind }
        end
        ctx.mgr.publish_bite = function(_, notice) ctx.bites[#ctx.bites + 1] = notice end
        ctx.mgr.publish_combat = function() ctx.combat = ctx.combat + 1 end
        ctx.mgr.remove = function(_, fish) ctx.removed[#ctx.removed + 1] = fish end
    end)
    after_each(function()
        _G.Vector3 = saved.Vector3
        _G.Quaternion = saved.Quaternion
        _G.RaycastParams = saved.RaycastParams
        _G.game = saved.game
        package.loaded['server.host.fish_carrier'] = saved.carrier
        package.loaded['server.gameplay.fish_phases.boss'] = saved.boss
        package.loaded['server.gameplay.fish_tree'] = saved.tree
    end)

    -- 失败方式 6 + 4：首帧基准、AI 自定义、普通命中结算都在一帧里；活着的同阶段帧不收预警。
    it('test_plain_frame_strikes_the_target_and_keeps_the_warning', function()
        local cfg = phase_cfg({ AttackSets = { normal = { 'claw' } },
            Attacks = { claw = { Range = 6, Damage = 12, IntervalSec = 2 } } })
        local fish = new_fish(1, 'fish56Boss', { x = 0, y = 0, z = 0 })
        local player = new_player(9, { x = 1, y = 0, z = 0 })
        ctx.players = { player }
        ctx.target, ctx.tpos = player, vec(1, 0, 0)
        fish.Phase = new_state(cfg, fish)
        fish.boss_warn = { Origin = vec(0, 0, 0) }
        ctx.mgr.ai = { custom = function(_, driven) ctx.ai_calls = ctx.ai_calls + 1; ctx.ai_fish = driven end }
        frame(fish, ctx.now)
        assert.same(1, ctx.ai_calls)
        assert.same(fish, ctx.ai_fish)
        assert.same(ctx.now, fish.phase_at) -- 首帧没有基准：按 0 秒推进后基准挪到本帧
        assert.same(1, ctx.choose_calls)
        assert.same(1, #ctx.hits)
        assert.same(player, ctx.hits[1].target)
        assert.same(12, ctx.hits[1].damage)
        assert.same('claw', ctx.hits[1].kind)
        assert.is_not_nil(fish.boss_warn)
        assert.same(0, #ctx.bites)
    end)

    -- 失败方式 4：踩踏按踩踏结算，不走普通命中（这里没预警，踩踏自己提前返回）。
    it('test_stomp_branch_does_not_fall_through_to_a_plain_hit', function()
        local cfg = phase_cfg({ AttackSets = { normal = { 'stomp' } },
            Attacks = { stomp = { Range = 8, Damage = 5, IntervalSec = 3 } } })
        local fish = new_fish(2, 'fish56Boss', { x = 0, y = 0, z = 0 })
        ctx.players = { new_player(9, { x = 1, y = 0, z = 0 }) }
        ctx.target, ctx.tpos = ctx.players[1], vec(1, 0, 0)
        fish.Phase = new_state(cfg, fish)
        frame(fish, ctx.now)
        assert.same(1, fish.Phase.stats.Attacks)
        assert.same(0, #ctx.hits)
        assert.same(0, #ctx.bites)
    end)

    -- 失败方式 4：致命吐息按吐息结算（lethal 来自 OneShot），同样不能回落成普通命中。
    it('test_lethal_branch_routes_to_breath', function()
        local cfg = phase_cfg({ AttackSets = { normal = { 'breath' } },
            Attacks = { breath = { Range = 40, Damage = 1000, OneShot = true, IntervalSec = 5 } } })
        local fish = new_fish(3, 'fish56Boss', { x = 0, y = 0, z = 0 })
        ctx.players = { new_player(9, { x = 1, y = 0, z = 0 }) }
        ctx.target, ctx.tpos = ctx.players[1], vec(1, 0, 0)
        fish.Phase = new_state(cfg, fish)
        frame(fish, ctx.now)
        assert.same(1, fish.Phase.stats.Attacks)
        assert.same(0, #ctx.hits)
    end)

    -- 失败方式 5：咬中且在抓取半径内——叼人，不是普通命中。
    it('test_bite_in_grab_range_grabs_the_player', function()
        local cfg = phase_cfg({ AttackSets = { normal = { 'bite' } },
            Attacks = { bite = { Range = 40, Damage = 100, IntervalSec = 5 } } })
        local fish = new_fish(4, 'fish56Boss', { x = 0, y = 0, z = 0 })
        local player = new_player(9, { x = 1, y = 0, z = 0 })
        ctx.players = { player }
        ctx.target, ctx.tpos = player, vec(1, 0, 0)
        fish.Phase = new_state(cfg, fish)
        frame(fish, ctx.now)
        assert.same(1, #ctx.hits)
        assert.same('bite', ctx.hits[1].kind)
        assert.is_not_nil(fish.Carry)
        assert.same(player, fish.Carry.target_player)
        assert.same(GameCfg.Ability.Carry.Socket, fish.carry_mount.SocketName)
    end)

    -- 失败方式 5：射程内但落在抓取半径外——按普通咬击结算，不叼人。
    it('test_bite_out_of_grab_range_hits_instead_of_grabbing', function()
        local cfg = phase_cfg({ AttackSets = { normal = { 'bite' } },
            Attacks = { bite = { Range = 500, Damage = 100, IntervalSec = 5 } } })
        local fish = new_fish(5, 'fish56Boss', { x = 0, y = 0, z = 0 })
        local player = new_player(9, { x = 300, y = 0, z = 0 })
        ctx.players = { player }
        ctx.target, ctx.tpos = player, vec(300, 0, 0)
        fish.Phase = new_state(cfg, fish)
        frame(fish, ctx.now)
        assert.same(1, #ctx.hits)
        assert.same('bite', ctx.hits[1].kind)
        assert.is_nil(fish.Carry)
    end)

    -- 失败方式 3：前摇中目标位置消失——打断，预警按 lostTarget 收起。
    it('test_lost_target_interrupt_clears_the_warning', function()
        local cfg = phase_cfg({ AttackSets = { normal = { 'claw' } },
            Attacks = { claw = { Range = 20, Damage = 9, WindupSec = 0.6, IntervalSec = 2 } } })
        local fish = new_fish(6, 'fish56Boss', { x = 0, y = 0, z = 0 })
        ctx.players = { new_player(9, { x = 1, y = 0, z = 0 }) }
        ctx.target, ctx.tpos = ctx.players[1], vec(1, 0, 0)
        fish.Phase = new_state(cfg, fish)
        frame(fish, ctx.now)
        assert.is_not_nil(fish.Phase.pending)
        assert.is_not_nil(fish.boss_warn)
        ctx.target, ctx.tpos = ctx.players[1], nil
        frame(fish, ctx.now + 0.1)
        assert.is_nil(fish.Phase.pending)
        assert.is_nil(fish.boss_warn)
        assert.same('lostTarget', ctx.bites[#ctx.bites].reason)
    end)

    -- 失败方式 3：前摇中首领死掉——打断，预警按打断原因 death 收起。
    it('test_death_interrupt_clears_the_warning', function()
        local cfg = phase_cfg({ AttackSets = { normal = { 'claw' } },
            Attacks = { claw = { Range = 20, Damage = 9, WindupSec = 0.6, IntervalSec = 2 } } })
        local fish = new_fish(7, 'fish56Boss', { x = 0, y = 0, z = 0 })
        ctx.players = { new_player(9, { x = 1, y = 0, z = 0 }) }
        ctx.target, ctx.tpos = ctx.players[1], vec(1, 0, 0)
        fish.Phase = new_state(cfg, fish)
        frame(fish, ctx.now)
        assert.is_not_nil(fish.Phase.pending)
        fish.carrier.dead = true
        frame(fish, ctx.now + 0.1)
        assert.is_false(fish.Phase.alive)
        assert.is_nil(fish.boss_warn)
        assert.same('death', ctx.bites[#ctx.bites].reason)
        assert.same(1, fish.Phase.stats.interrupts)
    end)

    -- 失败方式 2 + 3：没有待发攻击的死亡——靠「阶段已不在存活态」收预警，原因回退 gone。
    it('test_dead_phase_without_pending_clears_the_warning', function()
        local cfg = phase_cfg({})
        local fish = new_fish(8, 'fish56Boss', { x = 0, y = 0, z = 0 })
        ctx.players = { new_player(9, { x = 1, y = 0, z = 0 }) }
        ctx.target, ctx.tpos = ctx.players[1], vec(1, 0, 0)
        fish.Phase = new_state(cfg, fish)
        fish.boss_warn = { Origin = vec(0, 0, 0) }
        fish.carrier.dead = true
        frame(fish, ctx.now)
        assert.is_false(fish.Phase.alive)
        assert.is_nil(fish.boss_warn)
        assert.same(1, #ctx.bites)
        assert.same('gone', ctx.bites[1].reason)
        assert.same(0, #ctx.hits)
    end)

    -- 失败方式 2 + 3：跨阶段——按阶段去向 water 收预警，并切到入水阶段。
    it('test_phase_change_clears_the_warning_with_the_target_phase', function()
        local safe = GameCfg.Zones[7].Scene.SafePoint
        local fish = new_fish(9, 'fish56Boss', { x = safe.x, y = safe.y, z = safe.z }, 5000)
        ctx.mgr.Fish[fish.Id] = fish
        fish.carrier.MaxHealth = 10000
        fish.Phase = Phase.new(GameCfg.Ability.BossPhase, ctx.now - 10, fish.carrier.body.Position)
        fish.phase_at = ctx.now
        fish.boss_warn = { Origin = vec(safe.x, safe.y, safe.z) }
        frame(fish, ctx.now + 0.05)
        assert.same('water', fish.Phase.Phase)
        assert.is_nil(fish.boss_warn)
        assert.same('clear', ctx.bites[#ctx.bites].kind)
        assert.same('water', ctx.bites[#ctx.bites].reason)
        assert.is_not_nil(fish.Aquatic)
    end)

    -- 失败方式 1：没有阶段态就移除这条鱼，且不再选目标。
    it('test_frame_without_phase_removes_the_fish', function()
        local fish = new_fish(10, 'fish56Boss', { x = 0, y = 0, z = 0 })
        fish.Phase = nil
        frame(fish, ctx.now)
        assert.same(1, #ctx.removed)
        assert.same(fish, ctx.removed[1])
        assert.same(0, ctx.choose_calls)
        assert.is_nil(fish.phase_at)
    end)

    -- 失败方式 4：招出了但没有目标可打——不结算伤害，也不算咬中。
    it('test_attack_without_target_deals_no_damage', function()
        local cfg = phase_cfg({ AttackSets = { normal = { 'claw' } },
            Attacks = { claw = { Range = 6, Damage = 12, IntervalSec = 2 } } })
        local fish = new_fish(11, 'fish56Boss', { x = 0, y = 0, z = 0 })
        ctx.players = { new_player(9, { x = 1, y = 0, z = 0 }) }
        ctx.target, ctx.tpos = nil, vec(1, 0, 0)
        fish.Phase = new_state(cfg, fish)
        frame(fish, ctx.now)
        assert.same(1, fish.Phase.stats.Attacks)
        assert.same(0, #ctx.hits)
        assert.is_nil(fish.Carry)
    end)
end)
