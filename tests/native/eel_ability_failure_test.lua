-- #90 迁移：电鳗技能同步装配、失败回退与施法清理（原 tests/gameplay/eel_ability_failure_test.lua）。
local ModuleCache = require('tests.support.module_cache')
local saved

describe('TestEelAbilityFailure', function()
    local ctx
    before_each(function()
        saved = { game = rawget(_G, 'game'), api = package.loaded['server.host.ability_api'] }
        ctx = {
            equipped = {},
            stopped = {},
            cleared = {},
            casts = {},
            equip_ok = true,
        }
        ctx.api = {
            equip_slot = function(unit, slot, spec)
                ctx.equipped[#ctx.equipped + 1] = { unit = unit, slot = slot, spec = spec }
                return ctx.equip_ok
            end,
            stop_ability = function(unit, slot)
                ctx.stopped[#ctx.stopped + 1] = { unit = unit, slot = slot }
                return true
            end,
            clear_unit = function(unit)
                ctx.cleared[#ctx.cleared + 1] = unit
            end,
            cast_ability = function(unit, slot)
                ctx.casts[#ctx.casts + 1] = { unit = unit, slot = slot }
                return true
            end,
            step = function() end,
        }
        package.loaded['server.host.ability_api'] = ctx.api
        ctx.mgr = assert(ModuleCache.loadfile('server/host/fish_ability.lua'))()
        ctx.fish = { Id = 1, fish_id = 'eel', carrier = { receiver = {} } }
    end)

    after_each(function()
        _G.game = saved.game
        package.loaded['server.host.ability_api'] = saved.api
    end)

    it('test_equip_failure_leaves_no_ability_record', function()
        ctx.equip_ok = false
        assert.is_false(ctx.mgr:equip_fish(ctx.fish))
        assert.is_nil(ctx.fish.ability_record)
        assert.is_false(ctx.mgr:cast_fish(ctx.fish))
    end)

    it('test_missing_receiver_rejects_equip_cleanly', function()
        ctx.fish.carrier.receiver = nil
        assert.is_false(ctx.mgr:equip_fish(ctx.fish))
        assert.is_nil(ctx.fish.ability_record)
    end)

    it('test_remove_fish_stops_and_clears_unit_idempotently', function()
        assert.is_true(ctx.mgr:equip_fish(ctx.fish))
        assert.is_not_nil(ctx.fish.ability_record)
        ctx.mgr:remove_fish(ctx.fish)
        assert.is_nil(ctx.fish.ability_record)
        assert.same(1, #ctx.stopped)
        assert.same(1, #ctx.cleared)
        -- 可重入幂等：二次 remove 不重复停止或清理
        ctx.mgr:remove_fish(ctx.fish)
        assert.same(1, #ctx.stopped)
        assert.same(1, #ctx.cleared)
        assert.is_false(ctx.mgr:cast_fish(ctx.fish))
    end)

    it('test_cast_fish_respects_dead_carrier_and_ai_can_cast_guard', function()
        assert.is_true(ctx.mgr:equip_fish(ctx.fish))
        ctx.mgr.ai = { can_cast = function() return false end }
        assert.is_false(ctx.mgr:cast_fish(ctx.fish))
        assert.same(0, #ctx.casts)

        ctx.mgr.ai = { can_cast = function() return true end }
        ctx.fish.carrier.dead = true
        assert.is_false(ctx.mgr:cast_fish(ctx.fish))
        assert.same(0, #ctx.casts)
    end)

    it('test_eel_equip_passes_radius_and_damage_and_cast_fish_calls_ability_api_directly', function()
        local ai_calls = 0
        ctx.mgr.ai = { cast_fish = function() ai_calls = ai_calls + 1; return true end }

        assert.is_true(ctx.mgr:equip_fish(ctx.fish))
        assert.same(1, #ctx.equipped)
        assert.same('eel_discharge', ctx.equipped[1].spec.behavior)
        assert.same(5, ctx.equipped[1].spec.params.radius)
        assert.same(10, ctx.equipped[1].spec.params.damage)

        assert.is_true(ctx.mgr:cast_fish(ctx.fish))
        assert.same(0, ai_calls)
        assert.same(1, #ctx.casts)
        assert.same(ctx.fish.carrier.receiver, ctx.casts[1].unit)
    end)
end)
