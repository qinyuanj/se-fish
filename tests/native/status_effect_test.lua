-- 状态效果与属性成长行为回归（直接驱动自研 PlayerEffects / EntityEffects / AttrModel / BodyScale）。
local GameCfg = require('common.rules.game_cfg')
local AttrModel = require('common.rules.attr_model')
local BodyScale = require('common.rules.body_scale')
local SpokeClock = require('common.rules.spoke_clock')
local Player = require('server.gameplay.player')
local EntityEffects = require('server.gameplay.shared.entity_effects')

local function eval_attr(c)
    return (c.Base + c.BaseExtra) * (1 + c.Ratio) + c.Bonus
end

local function make_ready_data(player, potions)
    potions = potions or {}
    return {
        Player = player,
        inited = true,
        load_state = 'ready',
        data = {
            coin = 0,
            rodLevel = 1,
            containers = { itemBar = {}, backpack = {} },
            Bait = {},
            weapons = {},
        },
        extra = {
            inventory = { selection = { held = nil } },
            growth = { potions = potions, upgrades = {} },
            cooldowns = {},
            survival = {},
            quest = {},
        },
        potion_count = function(self, id)
            return self.extra.growth.potions[id] or 0
        end,
        shop_upgrade_level = function() return 0 end,
    }
end

describe('TestStatusEffect', function()
    local clock, hits, player, character, pt, entity_store

    before_each(function()
        clock = SpokeClock.new(100)
        hits = {}
        character = {
            attrs = {},
            Controller = { WalkSpeed = 7, MaxHealth = 300, Health = 300 },
            SetScale = function(self, v) self.scale = v.x end,
            GetAttribute = function(self, k) return self.attrs[k] end,
            SetAttribute = function(self, k, v) self.attrs[k] = v end,
        }
        player = { UserId = 13901, Character = character }
        pt = Player.spawn({
            player = player,
            data = make_ready_data(player),
            clock = clock,
            effects = {
                on_dot_tick = function(tree, kind, damage, source)
                    hits[#hits + 1] = { target = tree.player, kind = kind, amount = damage, source = source }
                end,
            },
        })
        entity_store = EntityEffects.create({
            now = function() return clock.now() end,
            on_dot_tick = function(target, kind, damage, source)
                hits[#hits + 1] = { target = target, kind = kind, amount = damage, source = source }
            end,
        })
    end)

    after_each(function()
        if pt then pt:dispose(); pt = nil end
        if entity_store then entity_store:clear_all(); entity_store = nil end
    end)

    local function advance(sec)
        clock:advance(sec)
        entity_store:step()
    end

    it('test_apply_growth_applies_scale_health_and_speed', function()
        local plan = AttrModel.plan({ bodyPotions = 10, speedPotions = 20, baseSpeed = 7, moveMultiplier = 1 })
        assert.same(3, plan.body.Scale)
        assert.same(900, eval_attr(plan.attributes.PlayerMaxHealth))
        assert.near(21, eval_attr(plan.attributes.PlayerWalkSpeed), 1e-9)
    end)

    it('test_burn_ticks_damage_per_stack', function()
        local attacker = { UserId = 13902 }
        assert.is_true(pt:apply_modifier('burn', { source = attacker }))
        assert.is_true(pt:apply_modifier('burn', { source = attacker }))
        advance(1.0)
        assert.same(1, #hits)
        assert.same(8, hits[1].amount)
        assert.same('burn', hits[1].kind)
    end)

    it('test_poison_caps_at_five_stacks_and_restarts_after_expiry', function()
        local attacker = { UserId = 13902 }
        for _ = 1, 7 do
            assert.is_true(pt:apply_modifier('poison', { source = attacker }))
        end
        advance(1.0)
        assert.same(1, #hits)
        assert.same(5, hits[1].amount)
        advance(3.0)
        assert.same(0, pt:get_modifier_remaining('poison'))
        assert.is_true(pt:apply_modifier('poison', { source = attacker }))
        local before = #hits
        advance(1.0)
        assert.same(before + 1, #hits)
        assert.same(1, hits[#hits].amount)
    end)

    it('test_fish_dot_ticks_and_dead_fish_is_cleaned', function()
        local carrier = { receiver = { id = 'fish77' }, dead = false }
        local fish = { Id = 77, carrier = carrier }
        assert.is_true(entity_store:apply(player, fish, 'burn'))
        advance(1.0)
        assert.same(1, #hits)
        assert.same(4, hits[1].amount)
        carrier.dead = true
        advance(0.1)
        advance(1.0)
        assert.same(1, #hits)
    end)

    it('test_fish_speed_factor_and_cleanup_on_remove', function()
        local carrier = { receiver = { id = 'fish78' }, dead = false }
        local fish = { Id = 78, carrier = carrier }
        assert.same(1, entity_store:get_move_multiplier(fish))
        assert.is_true(entity_store:apply(player, fish, 'frost'))
        assert.near(0.7, entity_store:get_move_multiplier(fish), 1e-9)
        assert.is_true(entity_store:apply(player, fish, 'paralyze'))
        assert.same(0, entity_store:get_move_multiplier(fish))
        assert.is_true(entity_store:is_controlled(fish))
        advance(0.5)
        assert.near(0.7, entity_store:get_move_multiplier(fish), 1e-9)
        entity_store:clear_target(fish)
        assert.same(1, entity_store:get_move_multiplier(fish))
        assert.is_false(entity_store:is_controlled(fish))
    end)

    it('test_frost_slows_once_refreshes_and_restores', function()
        assert.is_true(pt:apply_modifier('frost'))
        assert.near(0.7, pt.memos.move_multiplier:now(), 1e-9)
        advance(2.0)
        assert.is_true(pt:apply_modifier('frost'))
        assert.near(0.7, pt.memos.move_multiplier:now(), 1e-9)
        assert.near(3.0, pt:get_modifier_remaining('frost'), 1e-9)
        advance(3.0)
        assert.near(1.0, pt.memos.move_multiplier:now(), 1e-9)
    end)

    it('test_paralyze_blocks_acts_and_zeroes_speed_briefly', function()
        assert.is_true(pt:apply_modifier('paralyze'))
        assert.is_false(pt.memos.can_act:now())
        assert.same(0, pt.memos.move_multiplier:now())
        advance(0.3)
        assert.is_true(pt:apply_modifier('paralyze'))
        assert.near(0.5, pt:get_modifier_remaining('paralyze'), 1e-9)
        advance(0.5)
        assert.is_true(pt.memos.can_act:now())
        assert.near(1.0, pt.memos.move_multiplier:now(), 1e-9)
    end)

    it('test_player_removal_clears_effects_and_stops_dot', function()
        assert.is_true(pt:apply_modifier('poison', { source = player }))
        pt:dispose()
        pt = nil
        advance(2.0)
        assert.same(0, #hits)
    end)

    it('test_body_scale_plan_and_weak_multiplier_stack_with_frost', function()
        assert.same(900, BodyScale.plan(10).Health)
        assert.same(3, BodyScale.plan(10).Scale)
        assert.is_true(pt:apply_modifier('weak', { duration = GameCfg.Survival.WeakSec }))
        assert.near(GameCfg.Survival.WeakSpeedScale, pt.memos.move_multiplier:now(), 1e-9)
        assert.is_true(pt:apply_modifier('frost'))
        assert.near(GameCfg.Survival.WeakSpeedScale * 0.7, pt.memos.move_multiplier:now(), 1e-9)
    end)
end)
