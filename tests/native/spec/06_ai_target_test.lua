-- 条款 6-29 / 6-30 / 6-31（docs/acceptance/06-combat-and-growth.md，#260）与
-- #260 接线验收：业务直接按 L5 纯策略 common.ai_target_policy 裁决目标；属性与效果投影保持一致。
--
-- 业务入口：MgrFishUnit:spawn_landed + drop 放下哥斯拉（一只鱼贯通），逐帧 update 推进服务端权威时钟；
-- 玩家经公开损伤登记口 note_damage 记累计有效伤害，经 set_target_override 指定特殊招式目标。
-- 观察三条外部可见结果：
--   1. 玩家血量：爪击只落在被选中的目标身上；
--   2. 业务裁决结果（choose_target）：Policy.order 负责伤害优先、最近距离与 UserId 数值裁决，
--      不调用官方 AI 搜敌/追击，移动仍归自研 FishBehaviors / FlightPath；
--   3. 属性/效果投影值：MgrAttr 对 attr_rule 的分量写入，MgrModifier 对 modifier_system 的效果实例。
-- 客户端没有任何目标选择入口：目标只由服务端裁决。
--
-- 失败方式（编码前列出）：
--   1. 近的玩家盖过累计伤害更高的玩家（6-29）；
--   2. 濒死 / 死亡 / 离线 / 离战范围的玩家仍被选中（6-30）；
--   3. 特殊招式指定目标被自动仇恨覆盖（6-31）；
--   4. 目标选择改写了受击体移动所有权或鱼本体位置；
--   5. 属性/效果投影与 AttrModel / GameCfg 公差不一致。

local Islet = require('tests.support.isle_combat')
local GameCfg = require('common.rules.game_cfg')

local function need(cond, ...)
    if not cond then error(string.format(...), 2) end
end

describe('第 6 节 官方 AI 目标选择接线（哥斯拉贯通）', function()
    local env

    local function vec(x, y, z) return env.vec(x, y, z) end

    -- 候选玩家：UserId 自选（并列裁决要按号码大小分辨真假），血量足够大不让爪击打死。
    local function spawn(userId)
        local controller = { Health = 100000, MaxHealth = 100000,
            HealthChanged = env.signal(), Died = env.signal() }
        function controller:TakeDamage(d)
            self.Health = math.max(0, self.Health - d)
            self.HealthChanged:Fire(self.Health)
            if self.Health == 0 then self.Died:Fire() end
        end
        local player = { UserId = userId, Character = { Controller = controller, Position = vec(0, 0, 0),
            Rotation = _G.Quaternion.FromEulerAngles() }, CharacterAdded = env.signal(),
            CharacterRemoving = env.signal(), SetAttribute = function() end }
        env.players[#env.players + 1] = player
        env.lifeHost:add(player)
        env.mgr:on_player_added(player)
        return player
    end

    local function addRival()
        env.rival = spawn(3702)
    end

    local function place(fish, player, distance)
        local p = fish.carrier.body.Position
        player.Character.Position = vec(p.x + distance, p.y, p.z)
    end

    local function dropBoss()
        local fish = env:drop('fish56Boss')
        -- 官方包 utils.isValidUnit 要求单位有 Parent；宿主世界里受击体挂在 World 下。
        fish.carrier.receiver.Parent = env.world
        return fish
    end

    local function choose(fish, params)
        return (env.mgr:choose_target(fish, fish.carrier.body.Position, params))
    end

    before_each(function()
        env = Islet.new(7)
        local p = Islet.shore_dry_point(7)
        env.player.Character.Position = vec(p.x, p.y, p.z)
        env.player.Character.Controller.Health = 100000
        addRival()
    end)

    after_each(function()
        env:tear_down()
    end)

    it('条款 6-29：业务按累计有效伤害裁决，爪击优先落在最高伤害玩家身上', function()
        local fish = dropBoss()
        place(fish, env.player, 3)
        place(fish, env.rival, 1.5)
        env.mgr:note_damage(fish, env.player, 300)
        env.mgr:note_damage(fish, env.rival, 10)

        env:advance(0.2)
        assert.same(env.player, choose(fish), '业务裁决没有选中累计伤害更高的玩家')

        local before = env.player.Character.Controller.Health
        local rivalBefore = env.rival.Character.Controller.Health
        env:advance(2.4)
        need(env.player.Character.Controller.Health < before, '高伤害玩家没有被爪击')
        need(before - env.player.Character.Controller.Health
            > rivalBefore - env.rival.Character.Controller.Health,
            '爪击没有优先落在累计伤害最高的玩家身上')
    end)

    it('条款 6-29：没有伤害记录时回退最近的有效玩家', function()
        local fish = dropBoss()
        place(fish, env.player, 3)
        place(fish, env.rival, 1.5)
        env:advance(0.2)
        assert.same(env.rival, choose(fish), '无伤害记录时应选最近玩家')
    end)

    -- 6-29（review #249-10）：伤害与距离都打平时按 UserId 数值裁决，不是字符串序
    -- （91 与 100：数值 91 更小，字符串序 '100' < '91' 会选反）。
    it('条款 6-29：同伤害同距离按 UserId 数值裁决', function()
        local fish = dropBoss()
        place(fish, env.player, 20)
        place(fish, env.rival, 22)
        local low, high = spawn(91), spawn(100)
        local p = fish.carrier.body.Position
        low.Character.Position = vec(p.x + 2, p.y, p.z)
        high.Character.Position = vec(p.x - 2, p.y, p.z)
        env:advance(0.2)
        local selected = env.mgr:choose_target(fish, p)
        assert.same(low, selected, '业务裁决目标不是号码更小的玩家')
    end)

    it('条款 6-30：死亡与离线的玩家不参与选择', function()
        local fish = dropBoss()
        place(fish, env.player, 3)
        place(fish, env.rival, 1.5)
        env.mgr:note_damage(fish, env.player, 300)

        -- 累计伤害最高的玩家死亡：立刻从仇恨账本清除，改选近处仍有效的对手。
        env.player.Character.Controller.Died:Fire()
        env:advance(0.4)
        assert.same(env.rival, choose(fish), '死亡玩家仍被选中')
        assert.is_nil(fish.threat[env.player], '死亡玩家的伤害记录没有清除')

        -- 换到有伤害的玩家，再让他离线（离开玩家列表）：同样不能成为目标。
        env.mgr:note_damage(fish, env.rival, 900)
        env.players[2] = nil
        env:advance(0.6)
        assert.is_nil(choose(fish), '离线玩家仍被选中')

        -- 濒死：生命入口拒伤（与生存濒死语义一致），累计伤害最高也不参与选择。
        local wounded = spawn(3703)
        place(fish, wounded, 2)
        local pos = fish.carrier.body.Position
        assert.same(wounded, (env.mgr:choose_target(fish, pos)), '新玩家应接替成为目标')
        env.mgr:note_damage(fish, wounded, 900)
        env.vitals:apply_hit(env.vitals:new_hit(nil, 'fishAttack'), wounded, 1000000)
        assert.equals('downed', env.vitals:life_status(wounded))
        assert.is_nil((env.mgr:choose_target(fish, pos)), '濒死玩家仍被选中')
        assert.is_nil(fish.threat[wounded], '濒死玩家的伤害记录没有清除')
    end)

    it('条款 6-31：特殊招式指定目标优先于自动伤害排序，失效后回到自动目标', function()
        local fish = dropBoss()
        place(fish, env.player, 1.5)
        place(fish, env.rival, 3)
        env.mgr:note_damage(fish, env.player, 300)
        env:advance(0.2)
        assert.same(env.player, choose(fish))

        assert.is_true(env.mgr:set_target_override(fish, env.rival))
        env:advance(0.4)
        assert.same(env.rival, choose(fish), '指定目标没有优先于自动目标')

        env.rival.Character.Controller.Died:Fire()
        env:advance(0.6)
        assert.is_nil(fish.target_override)
        assert.same(env.player, choose(fish), '指定目标失效后没有回到自动目标')
    end)

    it('接线守卫：目标选择不移交移动所有权，不写鱼本体位移', function()
        local fish = dropBoss()
        place(fish, env.player, 2)
        env:advance(1)
        assert.is_not_true(fish.carrier.ai_owns_movement, '受击体的移动所有权被官方 AI 接管')
        local pos = fish.carrier.body.Position
        place(fish, env.player, 2)
        env:advance(0.2)
        assert.same(pos.x, fish.carrier.body.Position.x, '目标选择不应改动鱼本体位置')
    end)
end)
-- #260 接线验收：属性与效果投影。目标选择用到的有效伤害来自同一条投影链——
-- 自研 AttrModel 只产分量，官方 attr_rule 持有运行期属性；效果由 modifier_system 持有。
describe('接线验收：属性与效果投影一致', function()
    it('AttrModel 的分量与官方 attr_rule 投影值一致', function()
        local AttrRuntime = require('tests.support.attr_runtime')
        local Model = require('common.rules.attr_model')
        local GameCfg = require('common.rules.game_cfg')
        local data = { body = 2, speed = 3 }
        function data:potion_count(id)
            return id == GameCfg.Ability.SpeedPotion.Item and self.speed or self.body
        end
        local mgr = AttrRuntime.new({ get_data_inst = function() return data end }, function() return 0.5 end)
        local player = { UserId = 72, Character = { Controller = { WalkSpeed = 7 },
            GetChildren = function() return {} end, SetScale = function() end } }
        local plan = mgr:plan(player)
        local expected = Model.plan({ bodyPotions = 2, speedPotions = 3, baseSpeed = 7, moveMultiplier = 0.5 })
        assert.same(expected.attributes.PlayerWalkSpeed, plan.attributes.PlayerWalkSpeed,
            'MgrAttr:Plan 与 AttrModel:Plan 分量不一致')
        local growth_only = Model.plan({ speedPotions = 3 }).attributes.PlayerWalkSpeed
        assert.near(1.3, 1 + growth_only.Ratio, 1e-9, 'AttrModel 与药水成长公式不一致')

        assert.is_true(mgr:apply_growth(player).Ok)
        local speed = mgr.AttrAPI.Funcs.GetAttr(player.Character, 'PlayerWalkSpeed')
        local c = expected.attributes.PlayerWalkSpeed
        assert.near((c.Base + c.BaseExtra) * (1 + c.Ratio) + c.Bonus, speed, 1e-9,
            '官方 attr_rule 的属性值与 AttrModel 分量不一致')
    end)

    -- 条款 6-26：霜之新星命中减速 30%、霜冻不叠加（持续 3 秒由效果定义给，这里断言倍率与不叠加）。
    it('条款 6-26：效果投影由 modifier_system 持有，霜冻减速 30% 且不叠加', function()
        local Runtime = require('tests.support.modifier_runtime')
        local rt = Runtime.new(100)
        local modifier = rt:load_modifier()
        local player = { UserId = 73, Character = rt.unit('character') }
        assert.is_true(modifier:apply(nil, player, 'frost'), '霜冻效果没有交给官方效果系统')
        assert.near(0.7, modifier:get_move_multiplier(player), 1e-9, '霜冻减速不是 30%')
        assert.is_true(modifier:apply(nil, player, 'frost'), '重复霜冻应刷新持续')
        assert.near(0.7, modifier:get_move_multiplier(player), 1e-9, '霜冻效果叠加了')
    end)
end)

-- 6-30 的「离开战斗范围」只在飞行鱼上成立：update_flying 用 Flight.AggroRange 做候选过滤。
-- 业务入口：spawn_landed + drop 放下白头鹰，逐帧 update 推进；观察业务裁决口与自研轨迹目标。
describe('第 6 节 6-30：离开战斗范围的玩家退出飞行鱼目标', function()
    local env

    local function vec(x, y, z) return env.vec(x, y, z) end

    before_each(function()
        env = Islet.new(6)
        local p = Islet.shore_dry_point(6)
        env.player.Character.Position = vec(p.x, p.y, p.z)
    end)

    after_each(function()
        env:tear_down()
    end)

    it('条款 6-30：离开索敌半径的玩家不再被飞行鱼锁定', function()
        local fish = env:drop('fish47Elite')
        fish.carrier.receiver.Parent = env.world
        assert.is_not_nil(fish.Flight, '精英鱼应在空中飞行')
        local range = GameCfg.Ability.Flight.AggroRange
        local p = fish.carrier.body.Position
        env.player.Character.Position = vec(p.x + 5, p.y, p.z)
        env:advance(0.3)
        assert.same(env.player, (env.mgr:choose_target(fish, fish.carrier.body.Position, { AggroRange = range })),
            '索敌半径内的玩家应被锁定')
        assert.is_not_nil(fish.Flight.Target, '索敌半径内应给轨迹一个追击点')

        -- 走出 Flight.AggroRange：候选过滤在外，业务裁决无目标，轨迹不再追这个玩家。
        local at = fish.carrier.body.Position
        env.player.Character.Position = vec(at.x + range + 20, at.y, at.z)
        env:advance(env.now + 0.2) -- advance 收的是绝对时刻
        assert.is_nil((env.mgr:choose_target(fish, fish.carrier.body.Position, { AggroRange = range })),
            '离开战斗范围仍被选为目标')
        assert.is_nil(fish.Flight.Target, '离开战斗范围后轨迹仍在追玩家')
    end)
end)

-- review #249-6：起手时长统一按 BossMoves.key_of 反查逐招行（与预警广播同一条行），
-- 不再按字面鱼键硬取；取不到时调用方按 0 退化，不 nil 崩。
describe('第 6 节：逐招表按 KeyOf 反查', function()
    local BossMoves = require('common.cfg.boss_moves')

    it('逐招行按 KeyOf 反查，预警与起手时长同源', function()
        assert.is_true(#BossMoves.Rows > 0)
        -- 有 Combat 标签的鱼：key_of 就是标签；没有标签时退回鱼种 Id。
        local crab = assert(GameCfg.Fish.fish23Elite)
        assert.same('kingCrab', BossMoves.key_of(crab, crab.Id))
        assert.same('fishPlain', BossMoves.key_of({ Id = 'fishPlain' }, 'fishPlain'))
        assert.same('fishPlain', BossMoves.key_of(nil, 'fishPlain'))
        -- 走逐招表起手时长的三族鱼：key_of 必须取到行，预警广播与起手时长读同一格数值。
        for _, key in ipairs({ 'kingCrab', 'crabBoss', 'eel' }) do
            local rows = BossMoves.for_fish(key)
            assert.is_true(#rows > 0, '逐招行缺族：' .. key)
            for _, row in ipairs(rows) do
                assert.same(row, BossMoves.get(key, row.Move), '逐招行取不到：' .. key .. '.' .. row.Move)
                local warning = assert(BossMoves.warning_of(key, row.Move),
                    '预警取不到：' .. key .. '.' .. row.Move)
                assert.same(row.Warning.WindupSec, warning.WindupSec, '起手时长与预警不是同一行数值')
            end
        end
        -- 缺行退化：取不到返回 nil，调用方按 0 / 空表兜底，不再按字面鱼键硬取。
        assert.is_nil(BossMoves.get('noSuchFish', 'noSuchMove'))
        assert.same('noSuchFish', BossMoves.key_of(nil, 'noSuchFish'))
    end)

    it('起手时长与预警广播取的是同一行', function()
        -- 帝王蟹的鱼种 Id 是 fish23Elite，逐招行键是它的 Combat 标签 kingCrab；
        -- 按字面鱼键硬取会落空，按 key_of 才取到广播预警用的同一行。
        local species = assert(GameCfg.Fish.fish23Elite)
        local key = BossMoves.key_of(species, species.Id)
        assert.same('kingCrab', key)
        assert.same(BossMoves.warning_of(key, 'jab').WindupSec, BossMoves.get(key, 'jab').Warning.WindupSec)
        assert.is_nil(BossMoves.get(species.Id, 'jab'), '按鱼种 Id 硬取应当落空，这正是要修的字面鱼键')
    end)
end)

-- 6-26：霜之新星（枪械大奖特效）经武器命中业务入口挂 3 秒霜冻，重复命中只刷新不叠加。
-- 预设键取 GameCfg.Ability.ModifierPresets（不用测试替身）。只替引擎边界：射线、角色、RE、时钟。
describe('接线验收：霜之新星命中经武器入口挂霜冻（6-26）', function()
    local ctx
    local function v3(x, y, z) return { x = x, y = y, z = z } end

    before_each(function()
        -- 起始时钟不为 0：枪械射速按「上次开火时刻」算，0 会被当成刚开过枪（冷却中）。
        ctx = { now = 100, sent = {}, saved = { game = rawget(_G, 'game'), vector = rawget(_G, 'Vector3'),
            reutil = rawget(_G, 'REUtil'), re = package.loaded['common.host.re_util'] } }
        local env = ctx
        _G.Vector3 = { New = function(x, y, z) return v3(x, y, z) end }
        _G.game = { GetService = function(_, name)
            if name == 'World' then return { GetServerTime = function() return env.now end } end
            if name == 'PhysicsService' then return { Raycast = function() return env.rayHit end } end
            if name == 'Players' then
                return { GetPlayers = function() return { env.player } end,
                    GetPlayerFromCharacter = function(_, character)
                        if character == env.target.Character then return env.target end
                        return nil
                    end }
            end
            return {}
        end }
        package.loaded['common.host.re_util'] = nil
        _G.REUtil = { get_re = function(_, name)
            env.sent[name] = env.sent[name] or {}
            local record = env.sent[name]
            local function signal()
                return { Connect = function() return { Disconnect = function() end } end }
            end
            return { OnServerEvent = signal(), OnClientEvent = signal(),
                FireClient = function(_, _player, payload) record[#record + 1] = payload end }
        end }

        env.player = { UserId = 91, Character = { Position = v3(0, 0, 0),
            Rotation = { GetForward = function() return v3(0, 0, 1) end } } }
        env.rt = require('tests.support.modifier_runtime').new(100)
        env.modifier = env.rt:load_modifier()
        env.modifier.Presets = nil -- 走 GameCfg.Ability.ModifierPresets 的真实预设键
        env.refreshed = 0
        env.modifier.Ability = { refresh_move_speed = function() env.refreshed = env.refreshed + 1; return true end }
        -- 目标角色用引擎替身单位：modifier_system 的容器按单位建，真实角色也是单位对象。
        local character = env.rt.unit('character')
        character.Controller = { Health = 300, MaxHealth = 300 }
        character.Position = v3(0, 0, 5)
        env.target = { UserId = 92, Character = character }
        env.rayHit = { Instance = env.target.Character, Position = v3(0, 0, 5) }
        env.data = { get_item_bar_snapshot = function()
                return { held = { kind = 'weapon', id = 'item163' }, weapons = { item163 = 1 } }
            end, magazine_size = function(_, base) return base end }
        local SpokeClock = require('common.rules.spoke_clock')
        local spoke = require('common.packages.spoke.api')
        local PlayerWeapon = require('server.gameplay.player_tree.player_weapon')
        env.clock = SpokeClock.new(env.now)
        local heldState = spoke.State.new('AiTarget626.held', { kind = 'weapon', id = 'item163' })
        local selectedState = spoke.State.new('AiTarget626.selected', nil)
        local weaponsState = spoke.State.new('AiTarget626.weapons', { item163 = 1 })
        local canActState = spoke.State.new('AiTarget626.can_act', true)
        local scalesState = spoke.State.new('AiTarget626.scales', { melee = 1, ranged = 1, explosive = 1 })
        local fakeTree = {
            player = env.player, data = env.data, clock = env.clock,
            states = { held = heldState, selected_weapon = selectedState, weapons = weaponsState },
            memos = { can_act = canActState, weapon_damage_scales = scalesState },
            get_item_bar_snapshot = function() return env.data:get_item_bar_snapshot() end,
        }
        local weaponHandle
        env.spokeTree = spoke.SpokeTree.spawn(spoke.Effect.new('AiTarget626', function(scope)
            weaponHandle = PlayerWeapon.mount(scope, fakeTree, {
                remote = _G.REUtil,
                new_hit = function(source, category)
                    return { source = source, sourcePlayer = source, category = category }
                end,
                apply_hit = function(hit, target, amount)
                    if target ~= env.target then return false end
                    env.damage = (env.damage or 0) + amount
                    return true
                end,
                apply_effect = function(source, target, kind)
                    return env.modifier:apply_weapon_effect(source, target, { Kind = kind })
                end,
            })
        end))
        env.weapon = {
            Attack = function(_, _player, aim)
                env.clock:step(math.max(0, env.now - env.clock.now()), env.now)
                weaponHandle:handle({ action = 'attack', aim = aim })
                local replies = env.sent.WeaponResult
                return replies and replies[#replies] or nil
            end,
        }
    end)

    after_each(function()
        if not ctx then return end
        if ctx.spokeTree then ctx.spokeTree:dispose() end
        _G.game, _G.Vector3, _G.REUtil = ctx.saved.game, ctx.saved.vector, ctx.saved.reutil
        package.loaded['common.host.re_util'] = ctx.saved.re
        ctx = nil
    end)

    it('条款 6-26：命中挂 3 秒霜冻，减速 30%，重复命中只刷新不叠加', function()
        assert.is_truthy(GameCfg.Ability.ModifierPresets.frost, '霜冻预设键应由共享配置给出')
        local gcfg = GameCfg.Ability.Guns.item163
        local hit = ctx.weapon:Attack(ctx.player, v3(0, 0, 1))
        assert.is_true(hit and hit.ok, '武器命中入口没有结算成功')
        assert.same(gcfg.Damage, ctx.damage, '枪伤没走统一伤害入口')
        assert.same(3, ctx.modifier:get_remaining(ctx.target, 'frost'), '命中后霜冻不是 3 秒')
        assert.near(0.7, ctx.modifier:get_move_multiplier(ctx.target), 1e-9, '霜冻减速不是 30%')
        assert.is_true(ctx.refreshed > 0, '减速投影没有跟着刷新移速')

        -- 1 秒后再命中：只把剩余时间刷回 3 秒，不叠成两层 / 6 秒。
        ctx.rt.wait(1)
        ctx.now = ctx.now + 1.1
        assert.same(2, ctx.modifier:get_remaining(ctx.target, 'frost'), '霜冻剩余时间没有随时钟走')
        assert.is_true(ctx.weapon:Attack(ctx.player, v3(0, 0, 1)).ok, '第二次命中结算失败')
        assert.same(3, ctx.modifier:get_remaining(ctx.target, 'frost'), '重复命中应刷新到 3 秒而不是叠加')
        assert.near(0.7, ctx.modifier:get_move_multiplier(ctx.target), 1e-9, '霜冻效果叠加了')
    end)

    it('条款 6-26：脱靶不挂霜冻（特效只在伤害被接受后挂）', function()
        ctx.rayHit = nil
        assert.is_true(ctx.weapon:Attack(ctx.player, v3(0, 0, 1)).ok, '未命中也应正常回执')
        assert.same(0, ctx.modifier:get_remaining(ctx.target, 'frost'), '脱靶仍挂了霜冻')
        assert.is_nil(ctx.damage)
    end)
end)
