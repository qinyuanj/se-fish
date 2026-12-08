-- 属性成长、封顶、移速乘区与生命周期投影回归（基于自研 AttrModel / BodyScale / LifeHost）。
local AttrModel = require('common.rules.attr_model')
local BodyScale = require('common.rules.body_scale')
local GameCfg = require('common.rules.game_cfg')

local function eval_attr(c)
    return (c.Base + c.BaseExtra) * (1 + c.Ratio) + c.Bonus
end

local function make_character()
    local u = {
        attrs = {},
        Controller = { WalkSpeed = 7, MaxHealth = 100, Health = 100, Reborn = function(self) self.Health = self.MaxHealth end },
    }
    function u:GetAttribute(k) return self.attrs[k] end
    function u:SetAttribute(k, v) self.attrs[k] = v end
    function u:SetScale(v) self.scale = v.x end
    return u
end

describe('TestAttrMigration', function()
    -- 封顶成长与麻痹清零不留残留
    it('test_capped_growth_and_paralysis_clear_without_residue', function()
        local paralyzed = AttrModel.plan({ bodyPotions = 1000, speedPotions = 1000, baseSpeed = 7, moveMultiplier = 0 })
        assert.same(900, eval_attr(paralyzed.attributes.PlayerMaxHealth))
        assert.same(3, paralyzed.body.Scale)
        assert.same(0, eval_attr(paralyzed.attributes.PlayerWalkSpeed))

        local recovered = AttrModel.plan({ bodyPotions = 1000, speedPotions = 1000, baseSpeed = 7, moveMultiplier = 1 })
        assert.same(21, eval_attr(recovered.attributes.PlayerWalkSpeed))
    end)

    -- 饥饿与武器伤害倍率按配置封顶且幂等
    it('test_hunger_and_weapon_scale_clamp_without_drift', function()
        local high = AttrModel.plan({ hunger = 1000 })
        assert.same(GameCfg.Vitals.MaxHunger, eval_attr(high.attributes.PlayerHunger))
        local low = AttrModel.plan({ hunger = -2 })
        assert.same(0, eval_attr(low.attributes.PlayerHunger))

        assert.near(1.2, eval_attr(AttrModel.weapon_components('melee', 2)), 1e-8)
        assert.near(1.3, eval_attr(AttrModel.weapon_components('melee', 3)), 1e-8)
        assert.near(1.3, eval_attr(AttrModel.weapon_components('melee', 3)), 1e-8)
    end)

    -- 药水成长幂等，移动只组合一个乘区，体型派生交互半径一致
    it('test_growth_is_idempotent_and_combines_one_move_multiplier', function()
        local plan = AttrModel.plan({ bodyPotions = 2, speedPotions = 3, baseSpeed = 7, moveMultiplier = 0.35 })
        assert.same(420, eval_attr(plan.attributes.PlayerMaxHealth))
        assert.near(3.185, eval_attr(plan.attributes.PlayerWalkSpeed), 1e-8)
        assert.near(1.4, plan.body.Scale, 1e-8)
        assert.same(BodyScale.derive(1.4).InteractRange, BodyScale.derive(plan.body.Scale).InteractRange)
    end)

    -- 生命/进食/复活都用投影后的血量上限与饥饿
    it('test_vitals_food_and_revive_use_projected_health_and_hunger', function()
        local p = { UserId = 51, Character = make_character(), attrs = {} }
        function p:GetAttribute(k) return self.attrs[k] end
        function p:SetAttribute(k, v) self.attrs[k] = v end

        local plan = AttrModel.plan({ bodyPotions = 10, speedPotions = 3, baseSpeed = 7, moveMultiplier = 0.35 })
        local function apply_growth(player)
            player.Character:SetScale({ x = plan.body.Scale, y = plan.body.Scale, z = plan.body.Scale })
            player.Character.Controller.MaxHealth = eval_attr(plan.attributes.PlayerMaxHealth)
            player.Character.Controller.WalkSpeed = eval_attr(plan.attributes.PlayerWalkSpeed)
        end

        local host = require('tests.support.life_host').start({
            now = 100,
            growth_writer = apply_growth,
            platform = { show_ad = function(_, _, _, _, on_result)
                on_result('success')
                return true
            end },
        })
        host.runtime._max_health_of = function() return eval_attr(plan.attributes.PlayerMaxHealth) end
        host:add(p)
        local life = host.runtime.life
        apply_growth(p)
        assert.same(900, life:max_health_of(p))
        assert.is_true(life:set_health(p, 300))
        assert.is_true(life:set_hunger(p, 100))
        assert.is_true(life:eat(p, 'goldfish'))
        assert.same(570, p.Character.Controller.Health)
        assert.same(190, p:GetAttribute('Hunger'))
        host:phase(p, 'dead')
        p.Character.scale = 1
        p.Character.Controller.WalkSpeed = 7
        host.events.SurvivalAction.OnServerEvent:Fire(p, { action = 'FullRevive', mode = 'ad', seq = 1 })
        assert.same('alive', life:life_status(p))
        assert.same(3, p.Character.scale)
        assert.near(3.185, p.Character.Controller.WalkSpeed, 1e-8)
        assert.same(900, p.Character.Controller.Health)
        assert.same(190, p:GetAttribute('Hunger'), '满血复活只把饥饿抬到下限，不回满')
        host:shutdown()
    end)
end)

describe('BodyProjection 与单一 Controller 写入防回归', function()
    local saved_vec3

    before_each(function()
        saved_vec3 = rawget(_G, 'Vector3')
        _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    end)

    after_each(function()
        _G.Vector3 = saved_vec3
        saved_vec3 = nil
    end)

    it('hunger 变化不触发 BodyProjection 重投影，喝药仅经 PlayerLifeController 写控制器且不重复多轮写入', function()
        local ServerRuntime = require('server.runtime.server_runtime')
        local PlayerData = require('server.rules.player_data')
        local Spoke = require('common.packages.spoke.api')
        local _ = Spoke

        local body_projections = 0
        local ctrl_writes = { MaxHealth = 0, WalkSpeed = 0 }
        local ctrl_backing = { WalkSpeed = 10, MaxHealth = 300, Health = 300, JumpPower = 12 }
        local controller = setmetatable({}, {
            __index = ctrl_backing,
            __newindex = function(_, k, v)
                if ctrl_writes[k] ~= nil then
                    ctrl_writes[k] = ctrl_writes[k] + 1
                end
                ctrl_backing[k] = v
            end,
        })
        local character = {
            Controller = controller,
            attrs = {},
            SetScale = function(self, v)
                self.scale = v.x
                body_projections = body_projections + 1
            end,
            SetAttribute = function(self, k, v) self.attrs[k] = v end,
            GetAttribute = function(self, k) return self.attrs[k] end,
        }
        local player = {
            UserId = 8081,
            Character = character,
            attrs = {},
            SetAttribute = function(self, k, v) self.attrs[k] = v end,
            GetAttribute = function(self, k) return self.attrs[k] end,
        }
        local data = PlayerData.new(player)
        data:init()

        local rt = ServerRuntime.new({
            initial_now = 100,
            bait_spots = { Enabled = false },
        })
        rt:start()
        rt:mark_started()
        rt:on_player_added(player)
        local pt = rt:on_save_ready(player, data)
        assert.is_not_nil(pt)
        assert.equals(1, body_projections)

        -- 连续变更 hunger 10 次，BodyProjection 不得重投影，也不得触碰 Controller
        ctrl_writes.MaxHealth, ctrl_writes.WalkSpeed = 0, 0
        for h = 290, 200, -10 do
            pt.states.hunger:set(h)
        end
        assert.equals(1, body_projections)
        assert.equals(0, ctrl_writes.MaxHealth)
        assert.equals(0, ctrl_writes.WalkSpeed)

        -- 喝一瓶变大药水并同步成长：体型投影 +1，MaxHealth 仅写入 1 次（sync_growth 幂等跳过重复写）
        pt.states.potion_big_count:set(1)
        assert.equals(2, body_projections)
        assert.near(1.2, character.scale, 1e-9)

        ctrl_writes.MaxHealth, ctrl_writes.WalkSpeed = 0, 0
        local applied = rt:apply_player_growth(player)
        assert.is_true(applied.Ok)
        assert.is_true(rt.life:sync_growth(player))
        assert.equals(360, ctrl_backing.MaxHealth)
        assert.equals(1, ctrl_writes.MaxHealth)

        rt:on_player_removing(player)
        rt:shutdown()
    end)
end)
