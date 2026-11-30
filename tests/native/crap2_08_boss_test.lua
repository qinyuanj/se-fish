-- CRAP 清理第二轮 slice-08：server/gameplay/fish_phases/boss.lua 叼人与水生拆分后的行为守护。
-- 覆盖点（与拆分一一对应）：
--   1) start_aquatic 改用共享的 scene_at：缺 Scene 的区域跳过而不是裸取报错，命中水域才起水生；
--   2) grab_player 拆出的建态与挂点：attach 失败只打日志、挂点建不出来不影响叼人、
--      咬完目标失效要按 gone 放开、已有携带与拿不到宿主位置都直接拒；
--   3) update_carry 拆出的取帧/推步/摆位/接触/溅射：目标消失与 follow/step 释放都要放下、
--      接触伤害按间隔结算、水生贴身还要波及旁边的玩家；
--   4) release_carried 拆出的放下结算：没有携带直接拒，有携带要解挂点、摆落点、算摔伤；
--   5) update_aquatic 拆出的抬头一击与位移推进：抬头到点结算头击、扑击失效时本帧不再写位置。
local Cfg = require('common.game_cfg')

local MODULES = { 'server.host.fish_carrier', 'server.gameplay.fish_tree',
    'common.carry_mount', 'common.gar_bite_notice' }

local function vec(x, y, z) return { x = x, y = y, z = z } end

describe('boss 叼人与水生拆分后的行为', function()
    local env
    local saved

    before_each(function()
        env = { now = 100, logs = {}, players = {}, calls = {}, step = {}, follow = nil }
        saved = {
            game = rawget(_G, 'game'),
            Vector3 = rawget(_G, 'Vector3'),
            print = print,
            contact = Cfg.Ability.Carry.ContactDamage,
            interval = Cfg.Ability.Carry.ContactIntervalSec,
            zones = Cfg.Zones,
            modules = {},
        }
        for _, name in ipairs(MODULES) do
            saved.modules[name] = package.loaded[name]
            package.loaded[name] = nil
        end
        _G.Vector3 = { New = vec }
        _G.game = nil
        _G.print = function(...)
            local parts = {}
            for i = 1, select('#', ...) do parts[i] = tostring(select(i, ...)) end
            env.logs[#env.logs + 1] = table.concat(parts, ' ')
        end
        package.loaded['common.gar_bite_notice'] = {
            lock = function(...) env.locked = { ... }; return {} end,
        }
        package.loaded['common.carry_mount'] = {
            new = function(_, pos, yaw, now)
                return { host = pos, Yaw = yaw, Offset = vec(0, 0, 0), created_at = now }
            end,
            attach = function(_, at) env.attach_at = at; return env.attach_result or { Ok = true } end,
            step = function() return env.step end,
            follow = function(_, tpos) return env.follow or { Position = tpos } end,
            release = function(_, _, reason) env.calls[#env.calls + 1] = { name = 'release', reason = reason } end,
            drop_point = function() return env.drop or vec(9, 0, 9) end,
        }
        package.loaded['server.host.fish_carrier'] = {
            spawn = function(_, opts)
                return { body = opts.Position and { Position = opts.Position } or {} }
            end,
            despawn = function() end,
            sync_ai_position = function() return true end,
            sync_position = function() return true end,
            attach_to_socket = function()
                if env.socket_raises then error('socket boom') end
                return env.socket_result or { Ok = true, mount = { UnitType = 'mount' } }
            end,
            detach_from_socket = function() env.detached = true; return true end,
        }
        local Tree = require('server.gameplay.fish_tree')
        env.mgr = Tree.new({ clock = { now = function() return env.now end, on_frame = {} } })
        local mgr = env.mgr
        mgr.players = function() return env.players end
        mgr.is_target_valid = function(_, _, pos) return env.valid ~= false, env.target_pos or pos end
        mgr.hit = function(_, _, target, damage, kind)
            env.calls[#env.calls + 1] = { name = 'hit', target = target, damage = damage, kind = kind }
        end
        mgr.end_boss_attack = function() end
        mgr.publish_combat = function() env.published = (env.published or 0) + 1 end
        mgr.now = function() return env.now end
        mgr.speed = function() return 10 end
        mgr.ai = nil
        -- 接触伤害的开关与间隔在本文件里显式设定，避免依赖默认数值。
        Cfg.Ability.Carry.ContactDamage = 10
        Cfg.Ability.Carry.ContactIntervalSec = 1
    end)

    after_each(function()
        for _, name in ipairs(MODULES) do package.loaded[name] = saved.modules[name] end
        _G.game, _G.Vector3, _G.print = saved.game, saved.Vector3, saved.print
        Cfg.Ability.Carry.ContactDamage = saved.contact
        Cfg.Ability.Carry.ContactIntervalSec = saved.interval
        Cfg.Zones = saved.zones
    end)

    local function fish(over)
        local f = { Id = 101, fish_id = 'fish56Boss', Yaw = 0,
            carrier = { body = { Position = vec(1, 2, 3) } } }
        for k, v in pairs(over or {}) do f[k] = v end
        env.mgr.Fish[f.Id] = f
        return f
    end

    local function count(name)
        local n = 0
        for _, call in ipairs(env.calls) do if call.name == name then n = n + 1 end end
        return n
    end

    local function reasons(name)
        local out = {}
        for _, call in ipairs(env.calls) do
            if call.name == name then out[#out + 1] = call.reason end
        end
        return out
    end

    local function logged(pattern)
        for _, line in ipairs(env.logs) do if line:find(pattern) then return line end end
        return nil
    end

    local water = { Center = vec(0, 0, 0), SurfaceY = 0, HalfXZ = 4 }
    local box = { MinX = -5, MinY = 0, MinZ = -5, MaxX = 5, MaxY = 3, MaxZ = 5 }

    -- 水生状态一律由 start_aquatic 建点，避免用例自己拼字段（Angle 等由建点负责）。
    local function aquatic_fish(state_over, fish_over)
        Cfg.Zones = { { Scene = { Boundary = box, cruise_water = water } } }
        local f = fish(fish_over)
        env.mgr:start_aquatic(f, env.now)
        Cfg.Zones = saved.zones
        for k, v in pairs(state_over or {}) do f.Aquatic[k] = v end
        return f
    end

    it('test_start_aquatic_picks_the_water_zone', function()
        Cfg.Zones = {
            {}, -- 缺 Scene 的区域：拆分后按 scene_at 跳过，不再裸取 zone.Scene.Boundary
            { Scene = { Boundary = box, cruise_water = water } },
        }
        local f = fish()
        local ok = env.mgr:start_aquatic(f, env.now)
        Cfg.Zones = saved.zones
        assert.is_true(ok)
        assert.same(water, f.Aquatic.Water)
        assert.same(env.now, f.Aquatic.last_at)
        assert.same(0, f.Aquatic.Angle)
        assert.same(1, env.published)
    end)

    it('test_start_aquatic_without_water_returns_false', function()
        Cfg.Zones = { { Scene = { Boundary = box, Waters = {} } } }
        local f = fish()
        local ok = env.mgr:start_aquatic(f, env.now)
        Cfg.Zones = saved.zones
        assert.is_false(ok)
        assert.is_nil(f.Aquatic)
    end)

    it('test_grab_player_rejects_a_second_carry', function()
        local f = fish({ Carry = { host = vec(0, 0, 0) } })
        assert.is_false(env.mgr:grab_player(f, { UserId = 7 }, env.now, 5))
        assert.same(0, count('hit'))
    end)

    it('test_grab_player_needs_a_host_position', function()
        local f = fish()
        f.carrier.body = {}
        assert.is_false(env.mgr:grab_player(f, { UserId = 7 }, env.now, 5))
        assert.is_nil(f.Carry)
        assert.same(0, count('hit'))
    end)

    it('test_grab_player_logs_when_the_carry_cannot_attach', function()
        env.attach_result = { Ok = false, Reason = 'too-far' }
        local f = fish()
        assert.is_false(env.mgr:grab_player(f, { UserId = 7 }, env.now, 5))
        assert.is_nil(f.Carry)
        assert.is_not_nil(logged('叼人失败'))
    end)

    it('test_grab_player_survives_a_broken_socket', function()
        env.socket_result = { Ok = false, Error = 'no-socket' }
        local f = fish()
        local target = { UserId = 3701, Character = { Position = vec(2, 2, 3) } }
        assert.is_true(env.mgr:grab_player(f, target, env.now, 5))
        assert.is_nil(f.carry_mount)
        assert.is_not_nil(logged('叼人挂点创建失败'))
        -- 挂点接口自己抛错也只打日志，叼人不回滚
        env.socket_raises = true
        local g = fish({ Id = 102 })
        assert.is_true(env.mgr:grab_player(g, { UserId = 3702 }, env.now, 5))
        assert.is_nil(g.carry_mount)
        assert.is_not_nil(logged('叼人挂点创建失败'))
    end)

    it('test_grab_player_releases_when_the_bitten_target_is_gone', function()
        env.valid = false
        local f = fish()
        assert.is_false(env.mgr:grab_player(f, { UserId = 7 }, env.now, 5))
        assert.is_nil(f.Carry)
        assert.same({ 'gone' }, reasons('release'))
    end)

    it('test_update_carry_hits_on_the_contact_interval', function()
        local target = { UserId = 7, Character = { Position = vec(2, 2, 3) } }
        local f = fish({ contact_at = 99, Carry = {
            target_player = target, last_step_at = env.now, Yaw = 0, Offset = vec(0, 0, 0) } })
        env.mgr:update_carry(f, env.now)
        assert.same(1, count('hit'))
        assert.same('carry', env.calls[#env.calls].kind)
        assert.same(env.now, f.contact_at)
        -- 间隔没到：同一帧序列里不再结算接触伤害
        env.mgr:update_carry(f, env.now + 0.2)
        assert.same(1, count('hit'))
    end)

    it('test_update_carry_splashes_nearby_players_in_water', function()
        local target = { UserId = 7, Character = { Position = vec(2, 2, 3) } }
        local near, far = { UserId = 8 }, { UserId = 9 }
        env.players = { target, near, far }
        env.mgr.is_target_valid = function(_, player, pos)
            if player == far then return true, vec(50, 0, 50) end
            return true, pos
        end
        local f = fish({ contact_at = 0, Aquatic = { Water = water }, Carry = {
            target_player = target, last_step_at = env.now, Yaw = 0, Offset = vec(0, 0, 0) } })
        env.mgr:update_carry(f, env.now)
        local kinds = {}
        for _, call in ipairs(env.calls) do kinds[#kinds + 1] = call.kind end
        assert.same({ 'carry', 'carryContact' }, kinds)
    end)

    it('test_update_carry_releases_when_the_target_disappears', function()
        local f = fish({ Carry = { target_player = { UserId = 7 }, last_step_at = env.now } })
        env.mgr:update_carry(f, env.now)
        assert.is_nil(f.Carry)
        assert.same({ 'gone' }, reasons('release'))
    end)

    it('test_update_carry_releases_where_step_and_follow_say', function()
        local target = { UserId = 7, Character = { Position = vec(2, 2, 3) } }
        env.step = { released = true, drop_point = vec(3, 0, 3), Reason = 'lifetime' }
        local f = fish({ Carry = { target_player = target, last_step_at = env.now } })
        env.mgr:update_carry(f, env.now)
        assert.is_nil(f.Carry)
        assert.same({ 'lifetime' }, reasons('release'))
        assert.same(3, target.Character.Position.x)

        env.step = {}
        env.follow = { released = true, Position = vec(4, 0, 4), Reason = 'timeout' }
        local g = fish({ Id = 103, Carry = { target_player = target, last_step_at = env.now } })
        env.calls = {}
        env.mgr:update_carry(g, env.now)
        assert.is_nil(g.Carry)
        assert.same({ 'timeout' }, reasons('release'))
        assert.same(4, target.Character.Position.x)
    end)

    it('test_release_carried_without_a_carry_returns_false', function()
        assert.is_false(env.mgr:release_carried(fish(), nil, 'release'))
        assert.same(0, #env.calls)
    end)

    it('test_release_carried_detaches_and_drops', function()
        local target = { UserId = 7, Character = { Position = vec(2, 2, 3) } }
        local f = fish({ carry_mount = { UnitType = 'socket-mount' },
            Carry = { target_player = target, Yaw = 0, ground_y = 0 } })
        assert.is_true(env.mgr:release_carried(f, vec(5, 0, 5), 'drop'))
        assert.is_nil(f.Carry)
        assert.is_true(env.detached)
        assert.same(5, target.Character.Position.x)
        assert.same('fall', env.calls[#env.calls].kind)
        assert.is_not_nil(logged('放开玩家'))
    end)

    it('test_update_aquatic_strikes_the_head', function()
        local player = { UserId = 8 }
        env.players = { player }
        local f = aquatic_fish({ next_leap_at = env.now + 100, head_at = env.now,
            head_center = vec(1, 2, 3) })
        env.mgr:update_aquatic(f, env.now)
        assert.same(1, count('hit'))
        assert.same('head', env.calls[1].kind)
        assert.is_nil(f.Aquatic.head_at)
    end)

    it('test_update_aquatic_skips_an_invalid_leap', function()
        env.valid = false
        local player = { UserId = 8 }
        env.players = { player }
        local f = aquatic_fish({ next_leap_at = env.now + 100,
            leap = { at = env.now - 10, Origin = vec(1, 2, 3), Center = vec(1, 2, 3), Target = player } })
        env.mgr:update_aquatic(f, env.now)
        -- 扑击落地被判失效：溅射与抓取都不发生，也不再走抬头预警
        assert.same(0, count('hit'))
        assert.is_nil(f.Aquatic.leap)
        assert.is_nil(f.Aquatic.head_at)
        assert.is_nil(env.locked)
    end)

    it('test_update_aquatic_releases_the_carried_player_in_water', function()
        local target = { UserId = 7, Character = { Position = vec(2, 2, 3) } }
        env.mgr.boss_env.inWater = function() return true end
        local f = aquatic_fish({ next_leap_at = env.now + 100 },
            { Carry = { target_player = target, last_step_at = env.now, Yaw = 0, Offset = vec(0, 0, 0) } })
        env.mgr:update_aquatic(f, env.now)
        assert.is_nil(f.Carry)
        assert.same({ 'water' }, reasons('release'))
    end)
end)
