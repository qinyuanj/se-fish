-- #89 迁移（原 tests/gameplay/status_effect_test.lua，#139 T18 大奖成长切片 3）：
-- MgrModifier 持续效果与 MgrAbility 属性应用。
-- 失败方式（先列后写）：
--   1. 毒/灼烧叠层无上限或刷新清零层数；DOT 不走 T07/#128 统一伤害入口（绕过 new_hit/apply_hit）；
--   2. 霜冻/麻痹可叠加（重复命中把时间越加越长）；失效后状态残留继续生效；
--   3. 移速多写口：成长/虚弱/霜冻/麻痹各自写 WalkSpeed，恢复顺序丢成长（#131 已知边界根因）；
--   4. 目标离场（玩家退出/鱼移除）后状态不清理，DOT 打空目标、查询泄漏；
--   5. body_plan 读不存在的 player.Data 恒为 0（#132 原型死代码），存档里的药水永远不生效。
-- 启用点：注入可控时钟与引擎替身，Vitals/PlayerData/Survival 以替身注入：
--   server.ability_api 与技能包 server.packages.ability_system.api（加载即注册事件，不可载真包）；
--   Vitals/PlayerData/Survival 以假实现注入（与 main.lua 的接线同形状）。
-- 旧 set_up/tear_down 逐例映射为 before_each/after_each：替换的全局（game / Vector3）、模块缓存
-- before_each 幂等。describe/it 名沿用旧类名与方法名，案例顺序沿用旧 LuaUnit 的字典序执行序。
local GameCfg = require('common.rules.game_cfg')
local AttrModel = require('common.rules.attr_model')
local BodyScale = require('common.rules.body_scale')

local function make_attr_driver(player_data, move_mult_fn)
    local driver = {
        player_data = player_data,
        move_mult_fn = move_mult_fn,
        States = {},
        Vitals = nil,
    }
    local function eval(c) return (c.Base + c.BaseExtra) * (1 + c.Ratio) + c.Bonus end
    local function potions(self, p)
        local d = self.player_data and self.player_data:get_data_inst(p)
        if not d then return 0, 0 end
        return d:potion_count(GameCfg.Ability.BodyScale.PotionItem), d:potion_count(GameCfg.Ability.SpeedPotion.Item)
    end
    function driver:state(p)
        local uid = p and p.UserId
        if not uid then return nil end
        local st = self.States[uid]
        if not st then
            st = { baseSpeed = nil, pending = false, player = p }
            self.States[uid] = st
        end
        return st
    end
    function driver:capture_base_speed(p)
        local st = self:state(p)
        if not st or st.baseSpeed then return end
        local ws = p.Character and p.Character.Controller and p.Character.Controller.WalkSpeed
        st.baseSpeed = (type(ws) == 'number' and ws > 0) and ws or GameCfg.Ability.MoveSpeed.Base
    end
    function driver:body_plan(p)
        local bp = potions(self, p)
        return BodyScale.plan(bp)
    end
    function driver:max_health(p) return self:body_plan(p).Health end
    function driver:refresh_move_speed(p)
        local st = self:state(p)
        if not st then return false end
        if not st.baseSpeed then self:capture_base_speed(p) end
        local ctrl = p.Character and p.Character.Controller
        if not ctrl then return false end
        local bp, sp = potions(self, p)
        local mult = self.move_mult_fn and self.move_mult_fn(p) or 1
        local plan = AttrModel.plan({ bodyPotions = bp, speedPotions = sp, baseSpeed = st.baseSpeed, moveMultiplier = mult })
        local ok, err = pcall(function() ctrl.WalkSpeed = eval(plan.attributes.PlayerWalkSpeed) end)
        if not ok then st.pending = true return false, err end
        st.pending = false
        return true
    end
    function driver:apply_growth(p)
        local st = self:state(p)
        if not st then return { Ok = false, Error = 'no-player' } end
        local bp = potions(self, p)
        local bplan = BodyScale.plan(bp)
        if p.Character and p.Character.SetScale then
            p.Character:SetScale({ x = bplan.Scale, y = bplan.Scale, z = bplan.Scale })
        end
        if self.Vitals and self.Vitals.refresh_max_health then
            local ok, err = self.Vitals:refresh_max_health(p)
            if ok == false then st.pending = true return { Ok = false, Error = err } end
        end
        local ok, err = self:refresh_move_speed(p)
        if not ok then return { Ok = false, Error = err } end
        return { Ok = true }
    end
    function driver:update()
        for _, st in pairs(self.States) do
            if st.pending and st.player then self:apply_growth(st.player) end
        end
    end
    function driver:on_player_removing(p)
        if p and p.UserId then self.States[p.UserId] = nil end
    end
    return driver
end

local function signal()
    local callbacks = {}
    return {
        Connect = function(_, fn) callbacks[#callbacks + 1] = fn
            return { Disconnect = function() end } end,
        Fire = function(_, ...) for _, cb in ipairs(callbacks) do cb(...) end end,
    }
end

describe('TestStatusEffect', function()
    local ctx

    before_each(function()
        ctx = {
            now = 100,
            savedGame = rawget(_G, 'game'),
            savedAPI = package.loaded['server.host.ability_api'],
            savedPackageAPI = package.loaded['server.packages.ability_system.api'],
            savedMgr = package.loaded['server.host.fish_ability'],
            bodyScales = {},
            hits = {},
            refreshedMaxHealth = {},
            potions = {},
            weak = false,
        }
        local state = ctx
        _G.game = { GetService = function(_, name)
            if name == 'World' then return { GetServerTime = function() return state.now end,
                CreateAsset = function() return nil end } end
            if name == 'Players' then return { GetPlayerFromCharacter = function(_, unit)
                return unit and unit.PlayerRef or nil
            end } end
            if name == 'Task' then return { Spawn = function() end, Wait = function() end } end
            return {}
        end }
        package.loaded['server.host.ability_api'] = {
            set_cast_guard = function() end,
        }
        package.loaded['server.packages.ability_system.api'] = {}
        state.mgr = assert(loadfile('server/host/fish_ability.lua'))()
        -- 假 Vitals：记录 DOT 结算（统一入口证据）
        state.mgr.Vitals = {
            new_hit = function(_, source, category) return { source = source, category = category, targets = {} } end,
            apply_hit = function(_, hit, target, amount)
                state.hits[#state.hits + 1] = { target = target, amount = amount, category = hit.category,
                    source = hit.source }
                return true
            end,
            refresh_max_health = function(_, player) state.refreshedMaxHealth[#state.refreshedMaxHealth + 1] = player; return true end,
            FishCarrier = nil, -- 按需在各用例里装
        }
        -- 假 PlayerData / Survival
        state.mgr.player_data = { get_data_inst = function() return {
            potion_count = function(_, itemId) return state.potions[itemId] or 0 end } end }
        state.mgr.Survival = { GetState = function()
            return state.weak and { weakUntil = state.now + 60 } or nil
        end }
        state.runtime = require('tests.support.modifier_runtime').new(state.now)
        state.mgr.Modifier = state.runtime.load_modifier()
        state.mgr.Modifier.Vitals = state.mgr.Vitals
        state.attr = make_attr_driver(state.mgr.player_data,
            function(p) return state.mgr.Modifier:get_move_multiplier(p) end)
        state.mgr.Modifier.Ability = state.attr
        local character = state.runtime.unit('character')
        character.Controller = { WalkSpeed = 7 }
        function character:SetScale(v) state.bodyScales[#state.bodyScales + 1] = v.x end
        state.player = { UserId = 13901, Character = character,
            CharacterAdded = signal(), CharacterRemoving = signal() }
        state.attr.Vitals = state.mgr.Vitals
    end)

    after_each(function()
        if not ctx then return end
        _G.game = ctx.savedGame
        package.loaded['server.host.ability_api'] = ctx.savedAPI
        package.loaded['server.packages.ability_system.api'] = ctx.savedPackageAPI
        package.loaded['server.host.fish_ability'] = ctx.savedMgr
    end)

    local function advance(sec)
        ctx.runtime.wait(sec)
        ctx.now = ctx.runtime.now
        ctx.mgr.Modifier:update()
        ctx.attr:update()
        ctx.mgr:update(sec)
    end

    local function installFish()
        local carrier = { body = ctx.runtime.unit('fish'), dead = false }
        local fish = { Id = 77, carrier = carrier }
        ctx.mgr.Vitals.FishCarrier = { resolve_carrier = function(_, target)
            if target == fish or target == carrier or target == carrier.body then return carrier end
        end }
        return fish, carrier
    end

    -- 成长一站应用：体型 + 血量上限刷新 + 移速（喝药后只调一次 apply_growth）
    it('test_apply_growth_applies_scale_health_and_speed', function()
        ctx.potions.item167 = 20
        ctx.potions.item168 = 10
        ctx.attr:capture_base_speed(ctx.player)
        local applied = ctx.attr:apply_growth(ctx.player)
        assert.is_true(applied.Ok)
        assert.same(3, ctx.bodyScales[#ctx.bodyScales])
        assert.same(ctx.player, ctx.refreshedMaxHealth[1])
        assert.near(21, ctx.player.Character.Controller.WalkSpeed, 1e-9)
    end)

    -- 灼烧：每层 4 点，一跳 = 层数 × 4
    it('test_burn_ticks_damage_per_stack', function()
        local target = { UserId = 13903, Character = ctx.runtime.unit('target') }
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, target, { Kind = 'burn' })
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, target, { Kind = 'burn' })
        advance(1.0)
        assert.same(1, #ctx.hits)
        assert.same(8, ctx.hits[1].amount)
    end)

    -- 基准速捕获：只捕一次（异常速度不覆盖基准），无控制器时回落配置基准 7
    it('test_capture_base_speed_once_with_cfg_fallback', function()
        ctx.attr:capture_base_speed(ctx.player)
        ctx.attr:refresh_move_speed(ctx.player)
        assert.same(7, ctx.player.Character.Controller.WalkSpeed)
        ctx.player.Character.Controller.WalkSpeed = 999 -- 已被外部改坏
        ctx.attr:capture_base_speed(ctx.player)
        ctx.attr:refresh_move_speed(ctx.player)
        assert.message('基准只捕一次').same(7, ctx.player.Character.Controller.WalkSpeed)
        local bare = { UserId = 13905 }
        ctx.attr:capture_base_speed(bare)
        ctx.attr:refresh_move_speed(bare)
        assert.same(GameCfg.Ability.MoveSpeed.Base, ctx.attr:state(bare).baseSpeed, '无控制器回落配置基准')
    end)

    -- 刷新已过期状态视为全新（层数不继承）
    it('test_expired_dot_restarts_from_zero_stacks', function()
        local target = { UserId = 13904, Character = ctx.runtime.unit('target') }
        for _ = 1, 5 do ctx.mgr.Modifier:apply_weapon_effect(ctx.player, target, { Kind = 'poison' }) end
        advance(4) -- 到期清空
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, target, { Kind = 'poison' })
        assert.same(1, ctx.mgr.Modifier.ModifierAPI.GetUnitModifiers(target.Character, 'test:poison')[1]:GetAttribute('CurrCount'))
    end)

    -- 鱼的 DOT 也走统一入口；鱼死亡（carrier.Dead）即清理
    it('test_fish_dot_ticks_and_dead_fish_is_cleaned', function()
        local fish, carrier = installFish()
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, fish, { Kind = 'burn' })
        advance(1)
        assert.same(1, #ctx.hits)
        assert.same(4, ctx.hits[1].amount)
        carrier.dead = true
        advance(0.1)
        advance(1) -- 到期前不再跳
        assert.message('死鱼不再吃 DOT').same(1, #ctx.hits)
    end)

    -- 鱼侧：霜冻减速 0.7、麻痹 0；鱼移除（remove_fish）后状态清理
    it('test_fish_speed_factor_and_cleanup_on_remove', function()
        local fish = installFish()
        assert.same(1, ctx.mgr.Modifier:get_move_multiplier(fish))
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, fish, { Kind = 'frost' })
        assert.near(0.7, ctx.mgr.Modifier:get_move_multiplier(fish), 1e-9)
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, fish, { Kind = 'paralyze' })
        assert.same(0, ctx.mgr.Modifier:get_move_multiplier(fish))
        assert.is_true(ctx.mgr.Modifier:is_controlled(fish))
        advance(0.5) -- 麻痹到期
        assert.near(0.7, ctx.mgr.Modifier:get_move_multiplier(fish), 1e-9)
        ctx.mgr:remove_fish(fish)
        assert.message('鱼移除后效果清理').same(1, ctx.mgr.Modifier:get_move_multiplier(fish))
        assert.is_false(ctx.mgr.Modifier:is_controlled(fish))
    end)

    -- 霜冻：移速经唯一口写 0.7 倍；重复命中只刷新不衰减两次；到期恢复
    it('test_frost_slows_once_refreshes_and_restores', function()
        ctx.attr:capture_base_speed(ctx.player)
        assert.is_true(ctx.mgr.Modifier:apply_weapon_effect(ctx.player, ctx.player, { Kind = 'frost' }))
        assert.near(7 * 0.7, ctx.player.Character.Controller.WalkSpeed, 1e-9)
        advance(2)
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, ctx.player, { Kind = 'frost' })
        assert.message('霜冻不叠加').near(7 * 0.7, ctx.player.Character.Controller.WalkSpeed, 1e-9)
        assert.same(3, ctx.mgr.Modifier:get_remaining(ctx.player, 'frost'))
        advance(3) -- 到期
        assert.message('霜冻失效恢复').near(7, ctx.player.Character.Controller.WalkSpeed, 1e-9)
    end)

    -- 审查边界：引擎拒绝速度写入与上限刷新失败必须传播到整体成长结果，不伪装体型成功。
    it('test_growth_propagates_controller_write_failure_and_retries', function()
        local c = ctx.player.Character.Controller
        ctx.attr:capture_base_speed(ctx.player)
        c.WalkSpeed = nil
        setmetatable(c, { __newindex = function(_, key) error('拒绝写属性:' .. key) end })
        local applied = ctx.attr:apply_growth(ctx.player)
        assert.is_false(applied.Ok)
        assert.matches('WalkSpeed', tostring(applied.Error), nil, true)
        setmetatable(c, nil)
        ctx.potions.item167 = 20
        ctx.attr:update() -- 生产心跳重试当前存档属性
        assert.same(21, c.WalkSpeed)
        assert.is_true(ctx.attr:apply_growth(ctx.player).Ok)
        ctx.mgr.Vitals.refresh_max_health = function() return false, '拒绝写MaxHealth' end
        applied = ctx.attr:apply_growth(ctx.player)
        assert.is_false(applied.Ok)
        assert.matches('MaxHealth', tostring(applied.Error), nil, true)
    end)

    -- 血量上限按变大药水数（委托 AttrGrowth/BodyScale）；body_plan 改走注入的 PlayerData
    it('test_max_health_and_body_plan_read_injected_player_data', function()
        ctx.potions.item168 = 10
        assert.same(900, ctx.attr:max_health(ctx.player))
        local plan = ctx.attr:body_plan(ctx.player)
        assert.same(3, plan.Scale)
        assert.same(900, plan.Health)
        -- #132 死代码回归：引擎玩家没有 .Data 字段也不报错、按 0 个处理
        ctx.mgr.player_data = nil
        ctx.attr.player_data = nil
        assert.same(1, ctx.attr:body_plan(ctx.player).Scale)
        assert.same(300, ctx.attr:max_health(ctx.player))
    end)

    -- 麻痹：无法行动闸 + 移速 0；0.5 秒到期恢复；不叠加
    it('test_paralyze_blocks_acts_and_zeroes_speed_briefly', function()
        ctx.attr:capture_base_speed(ctx.player)
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, ctx.player, { Kind = 'paralyze' })
        assert.is_true(ctx.mgr.Modifier:is_controlled(ctx.player))
        assert.same(0, ctx.player.Character.Controller.WalkSpeed)
        advance(0.3)
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, ctx.player, { Kind = 'paralyze' })
        assert.message('麻痹只刷新').same(0.5, ctx.mgr.Modifier:get_remaining(ctx.player, 'paralyze'))
        advance(0.5)
        assert.is_false(ctx.mgr.Modifier:is_controlled(ctx.player))
        assert.near(7, ctx.player.Character.Controller.WalkSpeed, 1e-9)
    end)

    -- 玩家离场：效果与基准速清理
    it('test_player_removal_clears_effects_and_base_speed', function()
        ctx.attr:capture_base_speed(ctx.player)
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, ctx.player, { Kind = 'poison' })
        ctx.attr:on_player_removing(ctx.player)
        ctx.mgr.Modifier:on_player_removing(ctx.player)
        assert.same(0, ctx.mgr.Modifier:get_remaining(ctx.player, 'poison'))
        assert.is_nil(ctx.attr.States[13901])
        advance(2)
        assert.message('离场后不再跳').same(0, #ctx.hits)
    end)

    -- 毒：叠层上限 5、刷新保层数与 tick 相位、每秒一跳走统一入口、3 秒失效
    it('test_poison_stacks_caps_refreshes_and_ticks_via_unified_entry', function()
        local src, target = ctx.player, { UserId = 13902, Character = ctx.runtime.unit('target') }
        for _ = 1, 6 do
            assert.is_true(ctx.mgr.Modifier:apply_weapon_effect(src, target, { Kind = 'poison' }))
        end
        local entity = ctx.mgr.Modifier.ModifierAPI.GetUnitModifiers(target.Character, 'test:poison')[1]
        assert.message('毒最多 5 层').same(5, entity:GetAttribute('CurrCount'))
        assert.same(3, ctx.mgr.Modifier:get_remaining(target, 'poison'))
        -- 刷新：层数保留、持续刷新、tick 相位不变
        advance(1.5) -- 到 101.5：第一跳已结算（5 层 × 1 = 5）
        assert.same(1, #ctx.hits)
        assert.same(5, ctx.hits[1].amount)
        assert.same('dot', ctx.hits[1].category)
        assert.same(src, ctx.hits[1].source)
        assert.same(target, ctx.hits[1].target)
        ctx.mgr.Modifier:apply_weapon_effect(src, target, { Kind = 'poison' })
        assert.same(5, entity:GetAttribute('CurrCount'))
        assert.same(3, ctx.mgr.Modifier:get_remaining(target, 'poison'))
        -- 第二跳 102、第三跳 103、104 之后 104.5 到期失效：每跳都重新 new_hit
        advance(0.5)
        advance(1.0)
        assert.same(3, #ctx.hits)
        advance(1.0) -- 104：第四跳
        assert.same(4, #ctx.hits)
        advance(0.5) -- 104.5 到期
        assert.message('到期后状态应清空').same(0, ctx.mgr.Modifier:get_remaining(target, 'poison'))
        advance(5)
        assert.message('失效后不再跳').same(4, #ctx.hits)
    end)

    -- 移速唯一口：成长 × 虚弱 × 霜冻在同一处连乘（20 个加速 + 虚弱 + 霜冻 = 7×3×0.5×0.7）
    it('test_refresh_move_speed_is_the_single_write_point', function()
        ctx.potions.item167 = 20
        ctx.attr:capture_base_speed(ctx.player)
        ctx.attr:refresh_move_speed(ctx.player)
        assert.near(21, ctx.player.Character.Controller.WalkSpeed, 1e-9)
        ctx.mgr.Modifier:apply(nil, ctx.player, 'weak')
        ctx.attr:refresh_move_speed(ctx.player)
        assert.near(10.5, ctx.player.Character.Controller.WalkSpeed, 1e-9)
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, ctx.player, { Kind = 'frost' })
        assert.near(21 * 0.5 * 0.7, ctx.player.Character.Controller.WalkSpeed, 1e-9)
        -- 虚弱消退（Survival 委托同一路径）：霜冻仍在，只去掉 0.5
        ctx.mgr.Modifier:clear(ctx.player, 'weak')
        ctx.attr:refresh_move_speed(ctx.player)
        assert.near(21 * 0.7, ctx.player.Character.Controller.WalkSpeed, 1e-9)
        advance(3)
        assert.message('全部失效后回到成长后速度').near(21, ctx.player.Character.Controller.WalkSpeed, 1e-9)
    end)

    -- 来源退出策略：取消其所有效果；真实 Vitals 在退出前签发来源身份，退出后不再产生无来源 DOT。
    it('test_source_leave_cancels_dot_via_public_lifecycle', function()
        local fish, carrier = installFish()
        local seen, calls = {}, 0
        ctx.mgr.Vitals.FishCarrier.damage = function(_, _, amount, hit)
            calls = calls + 1
            seen[calls] = (hit and hit.sourcePlayer) or nil
            assert.same(1, amount)
            return true, amount
        end
        local Host = require('tests.support.life_host')
        local host = Host.start({ now = ctx.now, fish_carrier = ctx.mgr.Vitals.FishCarrier })
        host:add(ctx.player)
        local v = host.runtime.life
        ctx.mgr.Vitals = v
        ctx.mgr.Modifier.Vitals = v
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, fish, { Kind = 'poison' })
        advance(1)
        assert.same({ ctx.player }, seen)
        host:remove(ctx.player)
        host:shutdown()
        ctx.attr:on_player_removing(ctx.player)
        ctx.mgr.Modifier:on_player_removing(ctx.player)
        advance(1)
        assert.message('来源离场后取消效果，不再生成无来源DOT').same(1, calls)
    end)

    -- 真实效果计时 + 真实逃跑更新：麻痹0.5秒到期恢复霜冻速度，霜冻3秒到期恢复原速。
    it('test_straight_escape_uses_real_status_expiration', function()
        local oldVector = _G.Vector3
        _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
        local unit = assert(loadfile('server/gameplay/fish.lua'))()
        unit.Modifier = ctx.mgr.Modifier
        local fish, carrier = installFish()
        fish.fish_id, fish.straight_escape, fish.heading = 'alligatorGar', true, { x = 1, z = 0 }
        carrier.body.Position = { x = 9999, y = 500, z = 9999 }
        local base = GameCfg.Fish.alligatorGar.Speed
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, fish, { Kind = 'frost' })
        ctx.mgr.Modifier:apply_weapon_effect(ctx.player, fish, { Kind = 'paralyze' })
        unit:update_escaping(fish, ctx.now)
        assert.same(0, carrier.body.LinearVelocity.x)
        advance(0.5)
        unit:update_escaping(fish, ctx.now)
        assert.near(base * 0.7, carrier.body.LinearVelocity.x, 1e-9)
        advance(2.5)
        unit:update_escaping(fish, ctx.now)
        _G.Vector3 = oldVector
        assert.same(base, carrier.body.LinearVelocity.x)
    end)

    -- 无法解析的目标不建状态
    it('test_unresolvable_target_is_rejected', function()
        assert.is_false(ctx.mgr.Modifier:apply_weapon_effect(ctx.player, {}, { Kind = 'poison' }))
        assert.is_false(ctx.mgr.Modifier:apply_weapon_effect(ctx.player, nil, { Kind = 'poison' }))
        assert.is_false(ctx.mgr.Modifier:apply_weapon_effect(ctx.player, ctx.player, { Kind = 'nosuch' }))
        assert.same(0, ctx.mgr.Modifier:get_remaining(ctx.player, 'poison'))
    end)
end)

describe('EntityEffects boundary contracts', function()
    local EntityEffects = require('server.gameplay.shared.entity_effects')

    it('apply accepts weak kind and reduces move multiplier', function()
        local clock = 10
        local store = EntityEffects.create({
            now = function() return clock end,
            push_modifier = function() return { id = 'm1' }, nil end,
            remove_modifier = function() end,
        })
        local target = { Id = 'fish_weak_1' }
        local ok, err = store:apply('src_1', target, 'weak', 5)
        assert.is_true(ok)
        assert.is_nil(err)
        assert.is_near(GameCfg.Survival.WeakSpeedScale, store:get_move_multiplier(target), 1e-6)
    end)

    it('get_remaining returns exact expires_at minus now when clock is nonzero', function()
        local clock = 100
        local store = EntityEffects.create({
            now = function() return clock end,
            push_modifier = function() return { id = 'm2' }, nil end,
            remove_modifier = function() end,
        })
        local target = { Id = 'fish_rem_1' }
        assert.is_true(store:apply('src_1', target, 'poison', 10))
        clock = 103.5
        assert.is_near(6.5, store:get_remaining(target, 'poison'), 1e-6)
    end)

    it('clear removes effect even after carrier is marked dead', function()
        local clock = 50
        local removed = 0
        local store = EntityEffects.create({
            now = function() return clock end,
            push_modifier = function() return { id = 'm3' }, nil end,
            remove_modifier = function() removed = removed + 1 end,
        })
        local carrier = { dead = false, receiver = { Id = 'recv_dead_1' } }
        local target = { carrier = carrier }
        assert.is_true(store:apply('src_1', target, 'burn', 8))
        carrier.dead = true
        assert.is_true(store:clear(target, 'burn'))
        assert.are.equal(1, removed)
    end)
end)
