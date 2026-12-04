-- #86 迁移（原 tests/gameplay/item_bar_test.lua）：道具栏/背包/鱼饵栏的数据层规则。
-- 被测入口：PlayerData 公共库存接口；启用点：构造注入的通知回调。
local GameCfg = require('common.rules.game_cfg')
local PlayerData = require('server.rules.player_data')

local function player()
    local p = { UserId = 34, attributes = {} }
    function p:SetAttribute(key, value) self.attributes[key] = value end
    return p
end

describe("道具栏与鱼饵栏", function()
    local ctx

    -- 与旧 LuaUnit 的每例 set_up/tear_down 同级成对。
    -- #49：进图白送只在调试开关下发放，这些用例沿用它的起始库存（鱼竿在第 1 格、蚯蚓若干）。
    before_each(function()
        ctx = {}
        ctx.savedGrantDebug = GameCfg.Debug
        GameCfg.Debug = { Enabled = true, InitialGrants = ctx.savedGrantDebug.InitialGrants }
        ctx.data = PlayerData.new(player())
        ctx.data:init()
    end)

    -- 调试配置逐例恢复；set_up 中途失败也照样清理。
    after_each(function()
        GameCfg.Debug = ctx.savedGrantDebug
    end)

    it("test_backpack_requires_transfer_before_use", function()
        assert.is_true(ctx.data:add_item('carp', 1.2))
        assert.is_true(ctx.data:add_item('bass', 1.5))
        local snapshot = ctx.data:get_item_bar_snapshot()
        assert.same('bass', snapshot.backpack[1].itemId)
        assert.same(1.5, snapshot.backpack[1].mult)
        assert.is_false(ctx.data:select_slot(3))
        assert.is_nil(ctx.data:eat_slot(1))
        assert.is_false(ctx.data:move_to_item_bar(1))
        assert.is_true(ctx.data:discard_slot(2))
        assert.is_false(ctx.data:move_to_item_bar(6))
        assert.is_true(ctx.data:move_to_item_bar(1))
        snapshot = ctx.data:get_item_bar_snapshot()
        assert.is_nil(snapshot.backpack[1])
        assert.same(1.5, snapshot.slots[2].mult)
        assert.same(GameCfg.Items.ContainerId.ItemBar, snapshot.slots[2].containerId)
        assert.is_true(ctx.data:select_slot(2))
        assert.same('bass', ctx.data:eat_slot(2))
    end)

    it("test_chief_bait_occupies_storage_and_debug_grants_overflow_to_backpack", function()
        local cfg = GameCfg.Debug
        GameCfg.Debug = { Enabled = true, InitialGrants = {
            { itemId = 'starterRod', count = 1, containerId = GameCfg.Items.ContainerId.ItemBar },
            { itemId = 'carp', count = 1, containerId = GameCfg.Items.ContainerId.ItemBar },
            { itemId = 'bass', count = 1, containerId = GameCfg.Items.ContainerId.ItemBar },
        } }
        local other = PlayerData.new(player())
        other:init()
        GameCfg.Debug = cfg
        assert.same('bass', other:get_item_bar_snapshot().backpack[1].itemId)
        assert.is_true(other:add_item('duck'))
        assert.same('duck', other:get_item_bar_snapshot().backpack[2].itemId)
        -- #124 起背包鸭子仍可展示，但 bait 只列道具栏可挂数；转入后才出现在快照 bait 表
        assert.is_nil(other:get_item_bar_snapshot().bait.duck)
        assert.is_true(other:move_slot('backpack', 2, 'itemBar', 1))
        assert.same(1, other:get_item_bar_snapshot().bait.duck)
    end)

    it("test_consume_selected_bait_only_on_effective_cast", function()
        assert.is_true(ctx.data:select_bait('worm'))
        for remaining = 9, 1, -1 do
            local ok, itemId = ctx.data:consume_selected_bait()
            assert.is_true(ok)
            assert.same('worm', itemId)
            assert.same(remaining, ctx.data:get_item_bar_snapshot().bait.worm)
            assert.same('worm', ctx.data:get_item_bar_snapshot().selectedBait)
        end
        local ok, itemId = ctx.data:consume_selected_bait()
        assert.is_true(ok)
        assert.same('worm', itemId)
        assert.same(0, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedBait)
        local withoutBait, emptyId = ctx.data:consume_selected_bait()
        assert.is_true(withoutBait)
        assert.is_nil(emptyId)
        assert.same(0, ctx.data:get_item_bar_snapshot().bait.worm)
    end)

    it("test_depletion_and_discard_clear_selection", function()
        assert.is_true(ctx.data:select_slot(1))
        assert.is_true(ctx.data:discard_slot(1))
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedSlot)
        assert.is_nil(ctx.data:get_item_bar_snapshot().slots[1])
        assert.is_false(ctx.data:discard_slot(1))
        ctx.data.data.Bait.worm = 1
        assert.is_true(ctx.data:select_bait('worm'))
        assert.same(1, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.is_true(ctx.data:consume_selected_bait())
        assert.same(0, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedBait)
        assert.is_false(ctx.data:eat_bait('worm'))
        assert.is_true(ctx.data:select_bait(nil))
    end)

    it("test_eat_and_cast_share_inventory_and_last_eat_clears_selection", function()
        ctx.data.data.Bait.worm = 2
        assert.is_true(ctx.data:select_bait('worm'))
        assert.is_true(ctx.data:eat_bait('worm'))
        assert.same(1, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.same('worm', ctx.data:get_item_bar_snapshot().selectedBait)
        assert.is_true(ctx.data:eat_bait('worm'))
        assert.same(0, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedBait)
        assert.is_false(ctx.data:eat_bait('worm'))
        assert.is_false(ctx.data:select_bait('worm'))
        assert.is_false(ctx.data:eat_bait('bogus'))
    end)

    it("test_external_depletion_clears_selected_slot", function()
        assert.is_true(ctx.data:select_slot(1))
        ctx.data:update_data(function(data)
            data.containers[GameCfg.Items.ContainerId.ItemBar][1].count = 0
        end)
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedSlot)
        assert.is_nil(ctx.data:get_item_bar_snapshot().slots[1])
    end)

    it("test_failed_upgrade_does_not_change_capacity_or_coin", function()
        local ok, reason = ctx.data:upgrade_storage()
        assert.is_false(ok)
        assert.same('coin', reason)
        assert.same(2, ctx.data:get_item_bar_snapshot().slotCount)
        assert.same(0, ctx.data.data.FishCoin)
    end)

    it("test_initial_snapshot_has_two_slots_and_separate_bait", function()
        local state = ctx.data:get_item_bar_snapshot()
        assert.same(2, state.slotCount)
        assert.same(5, state.backpackCount)
        assert.same(0, state.upgrade_level)
        assert.same('starterRod', state.slots[1].itemId)
        assert.is_nil(state.slots[2])
        assert.same(10, state.bait.worm)
        assert.is_nil(state.selectedSlot)
    end)

    -- 通知走注入的回调，不反查全局管理器。
    it("test_injected_item_bar_notification_without_global_manager", function()
        local previous = _G.MgrPlayerData
        _G.MgrPlayerData = setmetatable({}, { __index = function() error('不应反查管理器') end })
        local events = {}
        local bound = PlayerData.new(player(), function(owner, data)
            events[#events + 1] = { owner = owner, data = data }
        end)
        -- pcall 包住主体：中途失败也要恢复 _G.MgrPlayerData，再抛错让本例失败。
        local ok, err = pcall(function()
            bound:init()
            bound:select_bait('worm')
            bound:eat_bait('worm')
            assert.same(1, #events)
            assert.equal(events[1].owner, bound.Player)
            assert.equal(events[1].data, bound)
            bound:destroy()
        end)
        _G.MgrPlayerData = previous
        assert.is_true(ok, tostring(err))
    end)

    it("test_selection_does_not_consume_and_none_does_not_refund", function()
        assert.is_true(ctx.data:select_bait('worm'))
        assert.same(10, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.same('worm', ctx.data:get_item_bar_snapshot().selectedBait)
        assert.is_true(ctx.data:select_bait('worm'))
        assert.same(10, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.is_true(ctx.data:select_bait(nil))
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedBait)
        assert.same(10, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.is_false(ctx.data:select_bait('bogus'))
        assert.is_false(ctx.data:select_bait(7))
    end)

    it("test_slot_selection_and_empty_or_same_slot_cancels", function()
        assert.is_true(ctx.data:select_slot(1))
        assert.same(1, ctx.data:get_item_bar_snapshot().selectedSlot)
        assert.is_true(ctx.data:select_slot(1))
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedSlot)
        assert.is_true(ctx.data:select_slot(1))
        assert.is_true(ctx.data:select_slot(2))
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedSlot)
        assert.is_false(ctx.data:select_slot(3))
        assert.is_false(ctx.data:select_slot(1.5))
    end)

    it("test_switch_bait_does_not_spend_old_or_new_until_consume", function()
        ctx.data.data.Bait.shrimp = 2
        assert.is_true(ctx.data:select_bait('worm'))
        assert.is_true(ctx.data:select_bait('shrimp'))
        assert.same(10, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.same(2, ctx.data:get_item_bar_snapshot().bait.shrimp)
        local ok, itemId = ctx.data:consume_selected_bait()
        assert.is_true(ok)
        assert.same('shrimp', itemId)
        assert.same(10, ctx.data:get_item_bar_snapshot().bait.worm)
        assert.same(1, ctx.data:get_item_bar_snapshot().bait.shrimp)
    end)

    it("test_unavailable_selected_bait_cannot_be_consumed", function()
        assert.is_true(ctx.data:select_bait('worm'))
        ctx.data:update_data(function(data) data.Bait.worm = 0 end)
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedBait)
        assert.is_false(ctx.data:select_bait('worm'))
        ctx.data.data.selected_bait = 'worm'
        local ok, itemId = ctx.data:consume_selected_bait()
        assert.is_false(ok)
        assert.is_nil(itemId)
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedBait)
        assert.same(0, ctx.data:get_item_bar_snapshot().bait.worm)
    end)

    it("test_upgrade_prices_capacity_and_full_grant", function()
        assert.is_true(ctx.data:add_coin(6300, nil, 'test'))
        for level, price in ipairs(GameCfg.Items.UpgradePrices) do
            local ok, paid = ctx.data:upgrade_storage()
            assert.is_true(ok)
            assert.same(price, paid)
            local snapshot = ctx.data:get_item_bar_snapshot()
            assert.same(2 + level, snapshot.slotCount)
            assert.same(level == 6 and 40 or 5 + 5 * level, snapshot.backpackCount)
        end
        assert.same(0, ctx.data.data.FishCoin)
        assert.is_false(ctx.data:upgrade_storage())
        for _ = 1, 47 do assert.is_true(ctx.data:add_item('carp', 1)) end
        assert.is_false(ctx.data:add_item('carp', 1))
        assert.is_false(ctx.data:can_grant('carp', 1))
    end)
end)
