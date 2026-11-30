-- slice-34 定向用例：钉住 server/ability_behaviors/melee_hit.lua 的依赖注入、武器挂载、
-- 挥砍动画、击退方向与结束信号回收（含拆分出的 _flat_dir / configure_weapon_unit /
-- assert_services / wire_end_signals 每条分支）。
-- 只从公开入口 M.Attach 与锚点信号观察，不伸手进实现；全局引擎与四个管理器包逐案例替换后还原。
local function signal()
    local s = { handlers = {} }
    function s:Connect(fn)
        self.handlers[#self.handlers + 1] = fn
        local entry = fn
        return { Disconnect = function()
            for i = #self.handlers, 1, -1 do
                if self.handlers[i] == entry then table.remove(self.handlers, i) end
            end
        end }
    end
    function s:Fire(...)
        for _, fn in ipairs({ table.unpack(self.handlers) }) do fn(...) end
    end
    return s
end

local function vec(x, y, z)
    return setmetatable({ x = x, y = y, z = z }, { __add = function(a, b)
        return vec(a.x + b.x, a.y + b.y, a.z + b.z)
    end })
end

describe('近战命中行为（slice-34 拆分路径）', function()
    local ctx
    local saved

    local function freshModule()
        return assert(loadfile('server/ability_behaviors/melee_hit.lua'))()
    end

    local function makeAnchor(attrs)
        local manager = { Parent = ctx.owner }
        local ability = { Parent = manager }
        local anchor = { Parent = ability, AnchorStart = signal(), AnchorEnd = signal(), Destroying = signal() }
        function anchor:FindFirstChild(name) return self[name] end
        function anchor:GetAttribute(name) return attrs[name] end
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

    local function findCreated(unitType)
        for i = #ctx.created, 1, -1 do
            if ctx.created[i].UnitType == unitType then return ctx.created[i] end
        end
        return nil
    end

    -- 把 print 收进数组，用来断言错误文案（文案与拆分前逐字一致）。
    local function capture(fn)
        local logs, oldPrint = {}, print
        _G.print = function(...)
            local parts = {}
            for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
            logs[#logs + 1] = table.concat(parts, ' ')
        end
        local ok, err = pcall(fn)
        _G.print = oldPrint
        assert.is_true(ok, tostring(err))
        return logs
    end

    before_each(function()
        saved = {
            game = rawget(_G, 'game'), Vector3 = rawget(_G, 'Vector3'), Quaternion = rawget(_G, 'Quaternion'),
            print = rawget(_G, 'print'),
            carrier = package.loaded['server.host.fish_carrier'],
            gm = package.loaded['server.gameplay.player_gm'],
            api = package.loaded['server.ability_api'],
            swing = package.loaded['server.swing_registry'],
            vendorApi = package.loaded['server.packages.ability_system.api'],
        }
        package.loaded['server.packages.ability_system.api'] = {}
        package.loaded['server.ability_api'] = {}
        ctx = { created = {}, hits = {}, swingStaged = {}, isServer = true, assetResult = {} }
        _G.Vector3 = { New = vec }
        _G.Quaternion = { FromEulerAngles = function(x, y, z) return { x = x, y = y, z = z } end }
        ctx.ownerPlayer = { UserId = 7 }
        ctx.owner = { UnitId = 70, Position = vec(0, 0, 0) }
        ctx.ownerPlayer.Character = ctx.owner
        ctx.target = { UnitId = 80, UnitType = 'EggyUnit', Position = vec(1, 0, 0),
            Controller = { TakeDamage = function() end } }
        package.loaded['server.swing_registry'] = {
            take_swing = function(userId)
                local s = ctx.swingStaged[userId]
                ctx.swingStaged[userId] = nil
                return s
            end,
        }
        package.loaded['server.host.fish_carrier'] = {
            resolve_carrier = function(_, unit) return unit == ctx.target and { receiver = ctx.target } or nil end,
        }
        package.loaded['server.gameplay.player_gm'] = {
            get_melee_damage = function(_, _, damage) return damage end,
        }
        ctx.services = { Vitals = {
            new_hit = function(_, source, category) return { source = source, category = category } end,
            apply_hit = function(_, hit, target, amount)
                ctx.hits[#ctx.hits + 1] = { hit, target, amount }
                return true, amount
            end,
        }, FishCarrier = package.loaded['server.host.fish_carrier'],
            GM = package.loaded['server.gameplay.player_gm'], Modifier = {} }
        ctx.world = {
            CreateUnit = function(_, unitType, values)
                if ctx.failCreateUnit and ctx.failCreateUnit[unitType] then return nil end
                local unit = { UnitId = 900 + #ctx.created, UnitType = unitType,
                    OnTriggerEnter = signal(), destroyed = 0 }
                for k, v in pairs(values or {}) do unit[k] = v end
                function unit:Destroy() self.destroyed = self.destroyed + 1 end
                ctx.created[#ctx.created + 1] = unit
                return unit
            end,
            CreateAsset = function(_, prefab)
                ctx.assetPrefab = prefab
                return ctx.assetResult
            end,
        }
        _G.game = { GetService = function(_, name)
            if name == 'RunService' then return { IsServer = function() return ctx.isServer end } end
            if name == 'World' then return ctx.world end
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
        _G.print = saved.print
        package.loaded['server.host.fish_carrier'] = saved.carrier
        package.loaded['server.gameplay.player_gm'] = saved.gm
        package.loaded['server.ability_api'] = saved.api
        package.loaded['server.swing_registry'] = saved.swing
        package.loaded['server.packages.ability_system.api'] = saved.vendorApi
    end)

    -- assert_services：缺一项就按原文案断言失败；注入后同模块后续 Attach 复用（拆分前 M.services 语义）。
    it('test_attach_requires_every_dependency_and_reuses_injected_services', function()
        local M = freshModule()
        assert.has_error(function() M.Attach(makeAnchor(baseAttrs())) end,
            '[melee_hit] 缺少行为依赖: Vitals')
        assert.has_error(function() M.Attach(makeAnchor(baseAttrs()),
            { Vitals = {}, FishCarrier = {}, GM = {} }) end,
            '[melee_hit] 缺少行为依赖: Modifier')
        local anchor = makeAnchor(baseAttrs())
        local behavior = M.Attach(anchor, ctx.services)
        assert.is_nil(behavior.root.fault)
        assert.same(ctx.services, M.services)
        -- 后一次不传 services：沿用已注入的那份
        local second = makeAnchor(baseAttrs())
        assert.is_nil(M.Attach(second).root.fault)
    end)

    -- M.Attach 的三处提前返回：非服务端、Duration 不为正、锚点没有 AnchorStart。
    it('test_attach_skips_client_zero_duration_and_missing_start_signal', function()
        ctx.isServer = false
        assert.is_nil(freshModule().Attach(makeAnchor(baseAttrs()), ctx.services))
        ctx.isServer = true

        local zero = baseAttrs()
        zero.Duration = 0
        local logs = capture(function()
            assert.is_nil(freshModule().Attach(makeAnchor(zero), ctx.services))
        end)
        assert.same({ '[melee_hit] WARNING: Duration 必须 > 0（命中盒随锚点生命周期回收）' }, logs)

        local noDuration = baseAttrs()
        noDuration.Duration = nil
        assert.same(1, #capture(function()
            assert.is_nil(freshModule().Attach(makeAnchor(noDuration), ctx.services))
        end))

        local anchor = makeAnchor(baseAttrs())
        anchor.AnchorStart = nil
        assert.is_nil(freshModule().Attach(anchor, ctx.services))
    end)

    -- configure_weapon_unit：武器单位只开可见，其余标志逐项关闭；未赋值的标志不动。
    it('test_weapon_unit_is_display_only_and_mounts_on_socket', function()
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local weapon = { ModelVisible = true, PhysicsActive = true, CanCollide = true,
            CanTouch = true, CanTrigger = true, CanQuery = true }
        ctx.assetResult = { weapon }
        local attrs = baseAttrs()
        attrs.ABILITY_ANOSTATE_USE_PERFAB = 'official://unit/T-weapon'
        local anchor = makeAnchor(attrs)
        assert.is_nil(freshModule().Attach(anchor, ctx.services).root.fault)
        anchor.AnchorStart:Fire()

        local mount = findCreated('SkeletalSocketMount')
        assert.is_truthy(string.find(mount.Name, '^ToolMount_70_%d+$'))
        assert.same(ctx.owner, mount.Parent)
        assert.same('origin', mount.SocketName)
        assert.same(vec(0, 0, 0), mount.SocketOffset)
        assert.same({ x = 0, y = 0, z = 0 }, mount.SocketRotation) -- 缺 QUD 属性按零旋转
        assert.same(mount, weapon.Parent)
        assert.same(vec(1, 1, 1), weapon.Scale)
        assert.is_true(weapon.ModelVisible)
        assert.is_false(weapon.PhysicsActive)
        assert.is_false(weapon.CanCollide)
        assert.is_false(weapon.CanTouch)
        assert.is_false(weapon.CanTrigger)
        assert.is_false(weapon.CanQuery)
        assert.same('official://unit/T-weapon', ctx.assetPrefab)

        -- 第二次挥砍：显式 bind socket / offset / QUD / SCALE；缺项的标志（CanQuery）保持 nil
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        ctx.assetResult = { { ModelVisible = false, CanCollide = true } }
        attrs.ABILITY_ANOSTATE_BINDSOCKET = 'hand_r'
        attrs.ABILITY_ANOSTATE_OFFSET = vec(0, 0.2, 0.1)
        attrs.ABILITY_ANOSTATE_QUD = vec(0, 90, 0)
        attrs.ABILITY_ANOSTATE_SCALE = vec(2, 2, 2)
        anchor.AnchorStart:Fire()
        local mount2 = findCreated('SkeletalSocketMount')
        assert.same('hand_r', mount2.SocketName)
        assert.same(vec(0, 0.2, 0.1), mount2.SocketOffset)
        assert.is_not.same(mount.Name, mount2.Name)
        local weapon2 = ctx.assetResult[1]
        assert.same(vec(2, 2, 2), weapon2.Scale)
        assert.is_true(weapon2.ModelVisible)
        assert.is_false(weapon2.CanCollide)
        assert.is_nil(weapon2.CanQuery)
    end)

    -- spawn_weapon 的三处失败：无预设、挂载点建不出来、资产建不出来（挂载点立即回收）。
    it('test_weapon_spawn_failure_paths_warn_and_reap_mount', function()
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local logs = capture(function() end)
        assert.same({}, logs)

        -- 无预设：不建挂载点，直接进入命中盒
        local plain = makeAnchor(baseAttrs())
        assert.is_nil(freshModule().Attach(plain, ctx.services).root.fault)
        plain.AnchorStart:Fire()
        assert.is_nil(findCreated('SkeletalSocketMount'))
        assert.is_not_nil(findCreated('TriggerUnit'))

        -- 挂载点 create 失败
        ctx.created = {}
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        ctx.failCreateUnit = { SkeletalSocketMount = true }
        ctx.assetResult = { {} }
        local attrs = baseAttrs()
        attrs.ABILITY_ANOSTATE_USE_PERFAB = 'official://unit/T-weapon'
        local failing = makeAnchor(attrs)
        freshModule().Attach(failing, ctx.services)
        logs = capture(function() failing.AnchorStart:Fire() end)
        assert.same({ '[melee_hit] WARNING: CreateUnit SkeletalSocketMount failed' }, logs)
        assert.is_nil(findCreated('SkeletalSocketMount'))
        assert.is_not_nil(findCreated('TriggerUnit'))

        -- 资产 create 失败：挂载点被 Destroy，不挂武器
        ctx.created = {}
        ctx.failCreateUnit = nil
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        ctx.assetResult = {}
        local broken = makeAnchor(attrs)
        freshModule().Attach(broken, ctx.services)
        logs = capture(function() broken.AnchorStart:Fire() end)
        local mount = findCreated('SkeletalSocketMount')
        assert.same(1, mount.destroyed)
        assert.same(0, #(ctx.assetResult))
        assert.same({ '[melee_hit] WARNING: CreateAsset failed: official://unit/T-weapon' }, logs)
    end)

    -- play_swing_anim：有动画轨才配 FilterType / Looped / Play；空 key、无 Animator、加载失败、加载抛错都不影响结算。
    it('test_swing_anim_configures_track_and_swallows_failures', function()
        local played, requested = nil, nil
        local track = { Play = function(self, a, b, c) played = { a, b, c } end }
        ctx.owner.Animator = { LoadAnimation = function(_, id) requested = id; return track end }
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local attrs = baseAttrs()
        attrs.ABILITY_ANOSTATE_ANIMKEY = 'swing_01'
        local anchor = makeAnchor(attrs)
        freshModule().Attach(anchor, ctx.services)
        anchor.AnchorStart:Fire()
        assert.same('swing_01', requested)
        assert.same(30, track.FilterType)
        assert.is_false(track.Looped)
        assert.same({ 0.05, 1, 1 }, played)
        assert.is_not_nil(findCreated('TriggerUnit'))

        -- 空动画 key：完全不碰 Animator
        requested = nil
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local emptyKey = makeAnchor(baseAttrs())
        freshModule().Attach(emptyKey, ctx.services)
        emptyKey.AnchorStart:Fire()
        assert.is_nil(requested)

        -- 没有 Animator：跳过
        ctx.owner.Animator = nil
        requested = nil
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local noAnimator = makeAnchor(attrs)
        freshModule().Attach(noAnimator, ctx.services)
        noAnimator.AnchorStart:Fire()
        assert.is_nil(requested)

        -- LoadAnimation 返回 nil：不崩、不播
        played = nil
        ctx.owner.Animator = { LoadAnimation = function() return nil end }
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local nilTrack = makeAnchor(attrs)
        freshModule().Attach(nilTrack, ctx.services)
        nilTrack.AnchorStart:Fire()
        assert.is_nil(played)

        -- LoadAnimation 抛错：pcall 吞掉，命中盒照建
        ctx.created = {}
        ctx.owner.Animator = { LoadAnimation = function() error('boom') end }
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local throwing = makeAnchor(attrs)
        freshModule().Attach(throwing, ctx.services)
        throwing.AnchorStart:Fire()
        assert.is_not_nil(findCreated('TriggerUnit'))
    end)

    -- _flat_dir / _applyHitPower：方向只取水平分量，两点重合退回 owner 朝向，端位置缺失不推人，
    -- 受力优先级 Controller.ApplyForce > ApplyImpulse > ApplyForceToCenterOfMass。
    it('test_hit_power_direction_edges_and_force_priority', function()
        local impulses, centric = {}, {}
        ctx.target.ApplyImpulse = function(_, force) impulses[#impulses + 1] = force end
        ctx.target.ApplyForceToCenterOfMass = function(_, force) centric[#centric + 1] = force end
        local attrs = baseAttrs()
        attrs.ABILITY_ANOSTATE_HITPOWER = 6
        local anchor = makeAnchor(attrs)
        freshModule().Attach(anchor, ctx.services)

        -- 力度为 0：完全不推人（拆分前 _applyHitPower 的第一个 return）
        local zeroAttrs = baseAttrs()
        local zeroAnchor = makeAnchor(zeroAttrs)
        freshModule().Attach(zeroAnchor, ctx.services)
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        zeroAnchor.AnchorStart:Fire()
        findCreated('TriggerUnit').OnTriggerEnter:Fire(ctx.target)
        assert.same(0, #impulses)
        ctx.created = {}

        local function swingAndHit()
            ctx.swingStaged[7] = { damage = 12, range = 4 }
            anchor.AnchorStart:Fire()
            findCreated('TriggerUnit').OnTriggerEnter:Fire(ctx.target)
        end

        -- 水平右前方 + 高度差：方向 (1,0,0)，竖直分量恒为力度值
        ctx.target.Position = vec(3, 9, 0)
        swingAndHit()
        assert.same(vec(6, 6, 0), impulses[#impulses])

        -- 两点重合：退回 owner 朝向（无 GetYaw 时 yaw 0 → 朝 +z）
        ctx.target.Position = vec(0, 0, 0)
        swingAndHit()
        assert.same(vec(0, 6, 6), impulses[#impulses])

        -- 目标位置取不到：不推人，但伤害照常
        local before = #impulses
        ctx.target.Position = nil
        swingAndHit()
        assert.same(before, #impulses)

        -- owner 位置取不到：同样不推人
        ctx.owner.GetPosition = function() return ctx.ownerPos end
        ctx.ownerPos = vec(0, 0, 0)
        ctx.target.Position = vec(0, 0, 3)
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        anchor.AnchorStart:Fire()
        ctx.ownerPos = nil
        findCreated('TriggerUnit').OnTriggerEnter:Fire(ctx.target)
        assert.same(before, #impulses)

        -- 有 Controller.ApplyForce 时优先控制器，不再走 ApplyImpulse / 质心
        local applied = {}
        ctx.ownerPos = vec(0, 0, 0)
        ctx.target.Controller.ApplyForce = function(_, force) applied[#applied + 1] = force end
        ctx.target.Position = vec(0, 0, 3)
        swingAndHit()
        assert.same(1, #applied)
        assert.same(vec(0, 6, 6), applied[1])
        assert.same(before, #impulses)
        assert.same(0, #centric)

        -- 只有质心受力：走最后一档
        ctx.target.Controller.ApplyForce = nil
        ctx.target.ApplyImpulse = nil
        swingAndHit()
        assert.same(1, #centric)
        assert.same(vec(0, 6, 6), centric[1])
    end)

    -- wire_end_signals：AnchorEnd 回收本次挥砍（连接断开、命中盒销毁），锚点上缺 AnchorBreak /
    -- AnchorStop 不报错。
    it('test_end_signal_clears_the_running_swing', function()
        ctx.swingStaged[7] = { damage = 12, range = 4 }
        local anchor = makeAnchor(baseAttrs())
        assert.is_nil(freshModule().Attach(anchor, ctx.services).root.fault)
        anchor.AnchorStart:Fire()
        local box = findCreated('TriggerUnit')
        box.OnTriggerEnter:Fire(ctx.target)
        assert.same(1, #ctx.hits)

        anchor.AnchorEnd:Fire()
        assert.same(1, box.destroyed)
        box.OnTriggerEnter:Fire(ctx.target)
        assert.same(1, #ctx.hits) -- 连接已断开，不再结算
    end)
end)
