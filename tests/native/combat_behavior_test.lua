-- #90 迁移：战斗命中入口（原 tests/gameplay/combat_behavior_test.lua，3 类 6 例）。
-- describe / it 名沿用旧类名与方法名；注册顺序 = 旧套件实际执行顺序（LuaUnit 按 `类名.方法名` 全局字典序，
-- 故 TestEelDischargeEntry 在前、TestMainCombatWiring 居中、TestMeleeHitEntry 在后）。
-- #128：武器命中与电鳗范围命中必须经统一伤害入口；同一判定段重放不双扣。
-- #129：玩家挥砍只认 AbilityAPI 挥砍登记（伤害/射程来自 GameCfg 表），未登记不结算。
--
-- 迁移纪律：
--   * 旧 set_up/tear_down 的替身（全局引擎 + 4 个 package.loaded 管理器模块）改成逐案例 before_each/after_each，
--     快照在夹具动作之前取，恢复在案例失败时也执行（Busted 的 after_each 在 before_each 抛错后仍跑）；
--     server/ability_behaviors/melee_hit.lua 与 eel_discharge.lua 这两个公开行为入口上观察，不伸手进实现；
--   * server/main.lua 的接线守卫读源码断言：assertStrContains 的 plain 子串语义用
--     assert.matches(needle, haystack, nil, true) 保留（`.` 在 Lua pattern 里是任意字符，不能当 pattern 跑）。
local GameCfg = require('common.game_cfg')
local ServerRuntime = require('server.world_host.server_runtime')

local function signal()
    local s = { handlers = {} }
    function s:Connect(fn)
        self.handlers[#self.handlers + 1] = fn
        return { Disconnect = function() end }
    end
    function s:Fire(...)
        for _, fn in ipairs(self.handlers) do fn(...) end
    end
    return s
end

local function vec(x, y, z)
    return setmetatable({ x = x, y = y, z = z }, { __add = function(a, b)
        return vec(a.x + b.x, a.y + b.y, a.z + b.z)
    end })
end

local function readSource(path)
    local parts = {}
    for line in io.lines(path) do
        parts[#parts + 1] = line
    end
    return table.concat(parts, "\n")
end

describe('TestEelDischargeEntry', function()
    local ctx
    local saved
    before_each(function()
        saved = { game = rawget(_G, 'game'),
            carrier = package.loaded['server.world_host.fish_carrier'],
            anchorLogic = package.loaded['server.packages.ability_system.anchor_logic'] }
        ctx = { hits = {}, seenHits = {}, hitSerial = 0 }
        ctx.vitals = {
            new_hit = function(_, source, category)
                ctx.hitSerial = ctx.hitSerial + 1
                return { id = ctx.hitSerial, source = source, category = category }
            end,
            apply_hit = function(_, hit, player, amount)
                local key = tostring(hit.id) .. ':' .. tostring(player.UserId)
                if ctx.seenHits[key] then return false end
                ctx.seenHits[key] = true
                ctx.hits[#ctx.hits + 1] = { hit, player, amount }
                return true, amount
            end,
        }
        ctx.owner = { Position = vec(0, 0, 0) }
        ctx.carrier = { receiver = ctx.owner }
        package.loaded['server.world_host.fish_carrier'] = {
            resolve_carrier = function(_, unit) return unit == ctx.owner and ctx.carrier or nil end,
        }
        ctx.inside = { UserId = 1, Character = { Position = vec(1, 0, 0), Controller = { Health = 300 } } }
        ctx.outside = { UserId = 2, Character = { Position = vec(9, 0, 0), Controller = { Health = 300 } } }
        ctx.services = { Vitals = ctx.vitals,
            FishCarrier = package.loaded['server.world_host.fish_carrier'] }
        package.loaded['server.world_host.fish_carrier'] = setmetatable({}, { __index = function()
            error('电鳗行为不应再加载 MgrFishCarrier') end })
        _G.game = { GetService = function(_, name)
            if name == 'Players' then return { GetPlayers = function() return { ctx.inside, ctx.outside } end } end
            if name == 'Task' then return {} end
            if name == 'RunService' then return { IsServer = function() return false end } end
        end }
        saved.abilityServices = require('server.ability_api').behavior_services
    end)
    after_each(function()
        _G.game = saved.game
        package.loaded['server.world_host.fish_carrier'] = saved.carrier
        package.loaded['server.packages.ability_system.anchor_logic'] = saved.anchorLogic
        local abilityApi = require('server.ability_api')
        abilityApi.behavior_services = saved.abilityServices
        abilityApi.set_cast_guard(nil)
    end)

    it('test_discharge_uses_fish_hit_and_replay_does_not_double_apply', function()
        local behavior = assert(loadfile('server/ability_behaviors/eel_discharge.lua'))()
        behavior.services = ctx.services
        assert.same(1, behavior.discharge(ctx.owner, 5, 15))
        assert.same(1, #ctx.hits)
        assert.same(ctx.carrier, ctx.hits[1][1].source)
        assert.same('fishAttack', ctx.hits[1][1].category)
        assert.same(ctx.inside, ctx.hits[1][2])
        local replay = { id = 99, source = ctx.carrier, category = 'fishAttack' }
        assert.same(1, behavior.discharge(ctx.owner, 5, 15, replay))
        assert.same(0, behavior.discharge(ctx.owner, 5, 15, replay))
        assert.same(2, #ctx.hits)
    end)

    -- #134 范围：按 GameCfg.Ability 的 5 米 / 10 伤害，边界上命中、超出与已死玩家不命中；电鳗已死锚点点火不放电。
    it('test_formal_radius_boundary_and_dead_targets', function()
        local eel = GameCfg.Ability.FishAbilities.eel
        local behavior = assert(loadfile('server/ability_behaviors/eel_discharge.lua'))()
        behavior.services = ctx.services
        ctx.inside.Character.Position = vec(3, 0, 4)
        ctx.outside.Character.Position = vec(5.01, 0, 0)
        assert.same(1, behavior.discharge(ctx.owner, eel.Radius, eel.Damage))
        assert.same(ctx.inside, ctx.hits[1][2])
        assert.same(10, ctx.hits[1][3])
        ctx.inside.Character.Controller.Health = 0
        assert.same(0, behavior.discharge(ctx.owner, eel.Radius, eel.Damage))
        local fired
        local anchor = {
            FindFirstChild = function() return { Connect = function(_, fn) fired = fn return { Disconnect = function() end } end } end,
            Destroying = { Connect = function() return { Disconnect = function() end } end },
            GetAttribute = function(_, key) return key == 'DischargeRadius' and eel.Radius or eel.Damage end,
        }
        ctx.owner.Controller = { Health = 0 }
        anchor.Parent = { Parent = { Parent = ctx.owner } }
        ctx.inside.Character.Controller.Health = 300
        behavior.Attach(anchor)
        fired()
        assert.same(1, #ctx.hits)
        ctx.owner.Controller.Health = 300
        fired()
        assert.same(2, #ctx.hits)
    end)

    it('test_runtime_behavior_services_reach_discharge', function()
        local FishAbility = require('server.fish_ability')
        local AbilityAPI = require('server.ability_api')
        local fish_ability = setmetatable({}, { __index = FishAbility })
        local carrier = ctx.services.FishCarrier
        local runtime = ServerRuntime.new({ fish_ability = fish_ability, fish_carrier = carrier })
        runtime.life.new_hit = ctx.vitals.new_hit
        runtime.life.apply_hit = ctx.vitals.apply_hit
        fish_ability:start()
        package.loaded['server.packages.ability_system.anchor_logic'] = { Attach = function() end }
        local start = signal()
        ctx.owner.Controller = { Health = 300 }
        local anchor = {
            Parent = { Parent = { Parent = ctx.owner } },
            Destroying = signal(),
            FindFirstChild = function(_, name) return name == 'AnchorStart' and start or nil end,
            GetAttribute = function(_, key) return key == 'DischargeRadius' and 5 or 15 end,
        }
        assert.is_true(AbilityAPI.attach_anchor(anchor, 'eel_discharge'))
        start:Fire()
        assert.same(1, #ctx.hits)
        assert.same(ctx.carrier, ctx.hits[1][1].source)
    end)
end)

describe('TestMainCombatWiring', function()
    -- #128：server/main.lua 必须完成战斗接线，否则运行时各管理器拿不到统一入口。
    it('test_combat_managers_are_wired_to_unified_entry', function()
        local src = readSource('server/main.lua') .. '\n' .. readSource('server/world_host/server_runtime.lua')
        for _, needle in ipairs({
            'opts.fish_ability.Vitals = runtime.life',
            'function RuntimeBehavior.damage_fish',
            'opts.fish_ability.behavior_services = {',
            'Vitals = runtime.life',
            'local fishHost = WorldRuntime.fish_host',
            'local FishTree = require("server.world_host.fish_tree")',
            'Modifier = modifier_service',
            'GM = PlayerGM',
            'function RuntimeBehavior.receive_landed',
        }) do
            assert.message('server/main.lua 缺接线：' .. needle).matches(needle, src, nil, true)
        end
    end)
end)

describe('TestMeleeHitEntry', function()
    local ctx
    local saved
    before_each(function()
        saved = {
            game = rawget(_G, 'game'), Vector3 = rawget(_G, 'Vector3'), Quaternion = rawget(_G, 'Quaternion'),
            carrier = package.loaded['server.world_host.fish_carrier'],
            gm = package.loaded['server.world_host.player_gm'],
            vendorApi = package.loaded['server.packages.ability_system.api'],
            api = package.loaded['server.ability_api'],
            swing = package.loaded['server.swing_registry'],
        }
        package.loaded['server.packages.ability_system.api'] = {}
        ctx = { controllerCalls = 0, hits = {}, swingStaged = {}, created = {} }
        _G.Vector3 = { New = vec }
        _G.Quaternion = { FromEulerAngles = function(x, y, z) return { x = x, y = y, z = z } end }
        ctx.ownerPlayer = { UserId = 7 }
        ctx.owner = { UnitId = 70, Position = vec(0, 0, 0) }
        ctx.ownerPlayer.Character = ctx.owner
        ctx.target = { UnitId = 80, UnitType = 'EggyUnit', Position = vec(1, 0, 0), Controller = {
            TakeDamage = function() ctx.controllerCalls = ctx.controllerCalls + 1 end,
        } }
        ctx.carrier = { receiver = ctx.target }
        -- #129：玩家挥砍只认 AbilityAPI 登记值；测试用假登记模块，不经真实包链
        package.loaded['server.ability_api'] = {}
        package.loaded['server.swing_registry'] = {
            take_swing = function(userId)
                local s = ctx.swingStaged[userId]
                ctx.swingStaged[userId] = nil
                return s
            end,
        }
        ctx.vitals = {
            new_hit = function(_, source, category)
                local hit = { source = source, category = category, id = 1 }
                ctx.createdHit = hit
                return hit
            end,
            apply_hit = function(_, hit, target, amount)
                ctx.hits[#ctx.hits + 1] = { hit, target, amount }
                return true, amount
            end,
        }
        package.loaded['server.world_host.fish_carrier'] = {
            resolve_carrier = function(_, target) return target == ctx.target and ctx.carrier or nil end,
        }
        package.loaded['server.world_host.player_gm'] = { get_melee_damage = function(_, _, damage) return damage end }
        ctx.services = { Vitals = ctx.vitals,
            FishCarrier = package.loaded['server.world_host.fish_carrier'], GM = package.loaded['server.world_host.player_gm'],
            Modifier = {} }
        for _, name in ipairs({ 'server.world_host.fish_carrier', 'server.world_host.player_gm' }) do
            package.loaded[name] = setmetatable({}, { __index = function()
                error('近战行为不应再加载上层管理器: ' .. name) end })
        end
        _G.game = { GetService = function(_, name)
            if name == 'RunService' then return { IsServer = function() return true end } end
            if name == 'World' then return { CreateUnit = function(_, unitType, values)
                local unit = { UnitId = 500 + #ctx.created, UnitType = unitType, OnTriggerEnter = signal() }
                for k, v in pairs(values or {}) do unit[k] = v end
                ctx.created[#ctx.created + 1] = unit
                return unit
            end, CreateAsset = function() return {} end } end
            if name == 'Players' then return { GetPlayerFromCharacter = function(_, unit)
                return ctx.ownerPlayer.Character == unit and ctx.ownerPlayer or nil
            end } end
            if name == 'PhysicsService' then return { GetPartsInPart = function() return {} end } end
            if name == 'TimerService' then return { CreateTimer = function() end } end
        end }
    end)
    after_each(function()
        _G.game = saved.game
        _G.Vector3 = saved.Vector3
        _G.Quaternion = saved.Quaternion
        package.loaded['server.world_host.fish_carrier'] = saved.carrier
        package.loaded['server.world_host.player_gm'] = saved.gm
        package.loaded['server.ability_api'] = saved.api
        package.loaded['server.swing_registry'] = saved.swing
        package.loaded['server.packages.ability_system.api'] = saved.vendorApi
    end)

    local function buildAnchor(attrs)
        local manager = { Parent = ctx.owner }
        local ability = { Parent = manager }
        local anchor = { Parent = ability, AnchorStart = signal(), Destroying = signal() }
        function anchor:FindFirstChild(name) return self[name] end
        function anchor:GetAttribute(name) return attrs[name] end
        local behavior = assert(loadfile('server/ability_behaviors/melee_hit.lua'))()
        anchor.behaviour = behavior.Attach(anchor, ctx.services)
        assert.is_nil(anchor.behaviour.root.fault)
        return anchor
    end

    local function baseAttrs()
        return {
            Duration = 0.2,
            ABILITY_ANOSTATE_HITBOX_OFFSET = vec(0, 0, 1),
            ABILITY_ANOSTATE_HITBOX_SCALE = vec(2, 2, 2),
            ABILITY_ANOSTATE_BULLET_DAMAGE = 25,
            ABILITY_ANOSTATE_HITPOWER = 0,
            ABILITY_ANOSTATE_USE_PERFAB = '',
            ABILITY_ANOSTATE_ANIMKEY = '',
        }
    end

    -- 命中盒由登记射程推导，伤害不再回落到预设属性 25；命中身份与去重口径不变。
    it('test_fish_hit_uses_staged_swing_not_attribute_25', function()
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        buildAnchor(baseAttrs()).AnchorStart:Fire()
        local hitBox = ctx.created[#ctx.created]
        assert.same(4, hitBox.Scale.z) -- 命中盒射程 = 登记射程
        assert.same(2, hitBox.Scale.x)
        hitBox.OnTriggerEnter:Fire(ctx.target)
        hitBox.OnTriggerEnter:Fire(ctx.target)
        assert.same(0, ctx.controllerCalls)
        assert.same(1, #ctx.hits)
        assert.same(ctx.createdHit, ctx.hits[1][1])
        assert.same(ctx.ownerPlayer, ctx.hits[1][1].source)
        assert.same('weapon', ctx.hits[1][1].category)
        assert.same(ctx.target, ctx.hits[1][2])
        assert.same(12, ctx.hits[1][3])
    end)

    -- 非玩家单位（鱼类施法）没有登记概念：沿用预设属性，行为不变
    it('test_non_player_owner_keeps_attribute_fallback', function()
        ctx.ownerPlayer.Character = nil -- GetPlayerFromCharacter 不再认 owner
        local attrs = baseAttrs()
        attrs.ABILITY_ANOSTATE_HITBOX_SCALE = vec(3, 2, 3)
        buildAnchor(attrs).AnchorStart:Fire()
        local hitBox = ctx.created[#ctx.created]
        assert.same(vec(3, 2, 3), hitBox.Scale)
        hitBox.OnTriggerEnter:Fire(ctx.target)
        assert.same(1, #ctx.hits)
        assert.same(25, ctx.hits[1][3])
    end)

    -- 未经登记的玩家挥砍（伪造 RequestCast）：不建命中盒、不结算伤害，只播表现
    it('test_unregistered_player_swing_deals_nothing', function()
        buildAnchor(baseAttrs()).AnchorStart:Fire()
        assert.same(0, #ctx.created)
        assert.same(0, #ctx.hits)
    end)

    -- #212：同一玩家连击时，每次挥击各建一套武器挂点与命中盒。名字里没有本次挥击的实例标识，
    -- 两个同名兄弟节点就并存在 owner 下与世界根上，按名 FindFirstChild 拿到哪个不确定。
    it('test_two_swings_of_one_owner_get_distinct_unit_names', function()
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local attrs = baseAttrs()
        attrs.ABILITY_ANOSTATE_USE_PERFAB = 'official://unit/T-weapon'
        local anchor = buildAnchor(attrs)
        anchor.AnchorStart:Fire()
        ctx.swingStaged[7] = { damage = 12, range = 4 } -- 连击的第二下同样要经服务端登记
        anchor.AnchorStart:Fire()
        local mounts, boxes = {}, {}
        for _, unit in ipairs(ctx.created) do
            if unit.UnitType == 'SkeletalSocketMount' then
                mounts[#mounts + 1] = unit.Name
            elseif unit.UnitType == 'TriggerUnit' then
                boxes[#boxes + 1] = unit.Name
            end
        end
        assert.same(2, #mounts)
        assert.same(2, #boxes)
        for _, names in ipairs({ mounts, boxes }) do
            assert.is_not.same(names[1], names[2])
            for _, name in ipairs(names) do
                assert.is_truthy(name, '建单位必须带名字')
                assert.is_truthy(string.find(name, '70', 1, true),
                    '名字要带施法者标识：' .. tostring(name))
            end
        end
    end)

    -- 命中真的结算之后才谈击退力与命中音效（#212 之后的_applyHitPower / _createHitSfx）。
    -- 失败方式：方向混进竖直分量、力度没乘方向、零力度也推人、有 Controller 时不优先控制器受力、
    -- 音效不按目标位置+偏移生成、零尺度不回收成单位尺度、Timer 不回收单位（每次挥砍泄漏一个）。
    it('test_hit_power_follows_flat_direction_and_skips_zero_power', function()
        local impulses = {}
        ctx.target.ApplyImpulse = function(_, force) impulses[#impulses + 1] = force end
        ctx.target.Position = vec(0, 9, 3) -- 高度差 9 米不算进水平方向，力度竖直分量恒为力度值
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local attrs = baseAttrs()
        attrs.ABILITY_ANOSTATE_HITPOWER = 6
        local anchor = buildAnchor(attrs)
        anchor.AnchorStart:Fire()
        ctx.created[#ctx.created].OnTriggerEnter:Fire(ctx.target)
        assert.same(1, #ctx.hits)
        assert.same(1, #impulses)
        assert.same(vec(0, 6, 6), impulses[1])

        -- 有 Controller 且能 ApplyForce 时优先控制器受力，不再走 ApplyImpulse
        local applied = {}
        ctx.target.Controller.ApplyForce = function(_, force) applied[#applied + 1] = force end
        impulses = {}
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        anchor.AnchorStart:Fire()
        ctx.created[#ctx.created].OnTriggerEnter:Fire(ctx.target)
        assert.same(1, #applied)
        assert.same(0, #impulses)
        assert.same(vec(0, 6, 6), applied[1])

        -- 力度 0（默认属性）：命中照常结算，但不推人
        impulses = {}
        ctx.target.Controller.ApplyForce = nil
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        buildAnchor(baseAttrs()).AnchorStart:Fire()
        ctx.created[#ctx.created].OnTriggerEnter:Fire(ctx.target)
        assert.same(0, #impulses)
    end)

    it('test_hit_sfx_spawns_at_target_with_offset_and_is_reaped_by_timer', function()
        local loaded, timers, destroyed = {}, {}, 0
        local GetService = _G.game.GetService
        _G.game.GetService = function(service, name)
            local found = GetService(service, name)
            if name == 'World' then
                found.LoadUnitAssetByRPS = function(_, prefab, position, rotation, scale)
                    loaded[#loaded + 1] = { prefab = prefab, position = position, rotation = rotation, scale = scale }
                    return { { Destroy = function() destroyed = destroyed + 1 end } }
                end
            elseif name == 'TimerService' then
                return { CreateTimer = function(_, _, lifetime, _, fn)
                    timers[#timers + 1] = { lifetime = lifetime, fn = fn }
                end }
            end
            return found
        end
        local attrs = baseAttrs()
        attrs.ABILITY_ANOSTATE_HIT_SFX = 'official://unit/T-hitsfx'
        attrs.ABILITY_ANOSTATE_HIT_SFX_SCALE = vec(0, 0, 0)
        attrs.ABILITY_ANOSTATE_BULLET_HITSFXOFFSET = vec(0, 1, 0)
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        buildAnchor(attrs).AnchorStart:Fire()
        ctx.created[#ctx.created].OnTriggerEnter:Fire(ctx.target)
        assert.same(1, #loaded)
        assert.same('official://unit/T-hitsfx', loaded[1].prefab)
        assert.same(vec(1, 1, 0), loaded[1].position) -- 目标位置 (1,0,0) + 偏移 (0,1,0)
        assert.same(vec(1, 1, 1), loaded[1].scale) -- 零尺度非法，回退单位尺度
        assert.same(1, #timers)
        assert.same(1, timers[1].lifetime)
        timers[1].fn()
        assert.same(1, destroyed)

        -- 预设没配音效（空串）时不建任何单位
        loaded, timers = {}, {}
        attrs.ABILITY_ANOSTATE_HIT_SFX = ''
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        buildAnchor(attrs).AnchorStart:Fire()
        ctx.created[#ctx.created].OnTriggerEnter:Fire(ctx.target)
        assert.same(0, #loaded)
        assert.same(0, #timers)
    end)
end)
