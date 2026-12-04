-- #86 迁移（原 tests/gameplay/hold_operate_test.lua，#124）：
-- 失败方式先列：满格互换吞物/复制、取消拖拽仍移动、跨容器倍率丢失；
-- 首领饵从背包使用、普通饵/武器占格；选中即消费、重复操作重复扣物；
-- 非法身份/状态绕过持久屏障、落地失败扣物、重进手持悬空。
-- 被测入口：PlayerData 公共库存与选择接口。
local GameCfg = require('common.rules.game_cfg')
local PlayerData = require('server.rules.player_data')

describe("持有与操作的数据层规则", function()
    local ctx

    -- 与旧 LuaUnit 的每例 set_up/tear_down 同级成对：库存实例逐例新建，配置逐例恢复。
    before_each(function()
        ctx = {}
        ctx.debug = GameCfg.Debug
        GameCfg.Debug = { Enabled = false }
        ctx.data = PlayerData.new({ UserId = 124, SetAttribute = function() end })
        ctx.data:init()
    end)

    -- 配置逐例恢复；set_up 中途失败也照样清理。
    after_each(function()
        GameCfg.Debug = ctx.debug
    end)

    -- 各容量档位：满格互换不吞物不复制，越界/缺目标拒绝，跨容器倍率随实例走。
    it("test_all_capacity_levels_move_swap_cancel_keep_instances", function()
        for level, capacity in ipairs({ 5, 10, 15, 20, 25, 30, 40 }) do
            local d = ctx.data
            assert.is_true(d:apply_gm_patch({ upgrade_level = level - 1, coin = 0 }))
            assert.same(level + 1, d:item_bar_capacity())
            assert.same(capacity, d:backpack_capacity())
            while d:add_item('carp', 1.37) do end
            assert.is_false(d:add_item('bass', 1.99))
            assert.is_true(d:apply_gm_patch({ slots = {
                { container = 'itemBar', index = 1, itemId = 'bass', count = 1, mult = 1.99 },
            } }))
            local before = d:get_item_bar_snapshot()
            assert.is_false(d:move_slot('itemBar', 1, nil, nil))
            assert.is_false(d:move_slot('itemBar', 1, 'backpack', capacity + 1))
            assert.same(before, d:get_item_bar_snapshot())
            assert.is_true(d:move_slot('itemBar', 1, 'backpack', capacity))
            assert.same(1.99, d:get_item_bar_snapshot().backpack[capacity].mult)
            assert.same(1.37, d:get_item_bar_snapshot().slots[1].mult)
            assert.is_true(d:move_slot('backpack', capacity, 'itemBar', 1))
            assert.same(before, d:get_item_bar_snapshot())
            assert.is_true(d:discard_slot(2))
            assert.is_true(d:move_slot('backpack', capacity, 'itemBar', 2))
            assert.is_nil(d:get_item_bar_snapshot().backpack[capacity])
            assert.same(1.37, d:get_item_bar_snapshot().slots[2].mult)
        end
    end)

    -- 首领饵必须在道具栏选中才能用：背包里的饵不算持有。
    it("test_boss_bait_must_be_selected_in_item_bar_before_use", function()
        while ctx.data:add_item('carp', 1.37) do end
        assert.is_true(ctx.data:discard_slot(1))
        assert.is_true(ctx.data:move_slot('backpack', 1, 'itemBar', 1))
        assert.is_true(ctx.data:grant_item('duck', 1))
        assert.same('duck', ctx.data:get_item_bar_snapshot().backpack[1].itemId)
        assert.is_false(ctx.data:select_bait('duck'))
        assert.is_false(ctx.data:has_bait('duck'))
        local ok, bait = ctx.data:consume_selected_bait()
        assert.is_true(ok)
        assert.is_nil(bait)
        assert.same(1, ctx.data:item_count('duck'))
        assert.is_true(ctx.data:move_slot('backpack', 1, 'itemBar', 1))
        assert.is_true(ctx.data:select_bait('duck'))
        local ok, bait = ctx.data:consume_selected_bait()
        assert.is_true(ok)
        assert.same('duck', bait)
        assert.same(0, ctx.data:item_count('duck'))
        assert.is_nil(ctx.data.data.selected_bait)
    end)

    -- 重进恢复合法：手持持久化往返，槽位/武器失效时清空而不是悬空。
    it("test_held_persists_across_serialize_and_invalidates", function()
        local rod = GameCfg.Items.Id.StarterRod
        assert.is_true(ctx.data:add_item(rod, 1.37))
        assert.is_true(ctx.data:add_item('carp', 1.99))
        assert.is_true(ctx.data:hold_slot(1))
        local snapshot = ctx.data:serialize()
        local other = PlayerData.new({ UserId = 124, SetAttribute = function() end })
        other:init()
        assert.is_true(other:apply_save(snapshot))
        assert.same({ kind = 'slot', id = rod, slot = 1 }, other:get_item_bar_snapshot().held)
        -- 槽位物品与手持不符：重进后清空
        local broken = ctx.data:serialize()
        broken.bar = { { i = 1, id = 'carp', n = 1, m = 1.99 }, { i = 2, id = rod, n = 1, m = 1.37 } }
        local third = PlayerData.new({ UserId = 124, SetAttribute = function() end })
        third:init()
        assert.is_true(third:apply_save(broken))
        assert.is_nil(third:get_item_bar_snapshot().held.kind)
    end)

    -- 切手持与实际使用分两次：首次仅切手持，手持匹配才算再次；重复点击合法。
    it("test_held_toggle_first_hold_then_use", function()
        local rod = GameCfg.Items.Id.StarterRod
        assert.is_true(ctx.data:add_item(rod, 1.37))
        assert.is_true(ctx.data:add_item('carp', 1.99))
        -- 首次：切手持，选中与使用不提前发生
        assert.is_true(ctx.data:hold_slot(1))
        assert.same({ kind = 'slot', id = rod, slot = 1 }, ctx.data:get_item_bar_snapshot().held)
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedSlot)
        assert.same(1, ctx.data:get_item_bar_snapshot().slots[1].count)
        -- 重复点击同一槽：取消手持（合法，不扣物不吞格）
        assert.is_true(ctx.data:hold_slot(1))
        assert.is_nil(ctx.data:get_item_bar_snapshot().held.kind)
        -- 换槽切换手持
        assert.is_true(ctx.data:hold_slot(2))
        assert.same({ kind = 'slot', id = 'carp', slot = 2 }, ctx.data:get_item_bar_snapshot().held)
        -- 空槽/越界不成立
        assert.is_false(ctx.data:hold_slot(3))
        assert.is_false(ctx.data:hold_slot(0))
        -- 槽位物品变化后手持清空：丢弃后不再悬在失效物品上
        assert.is_true(ctx.data:hold_slot(1))
        assert.is_true(ctx.data:discard_slot(1))
        assert.is_nil(ctx.data:get_item_bar_snapshot().held.kind)
    end)

    -- 武器手持：独立库存校验，耗尽即清空，不占格不影响格位快照。
    it("test_weapon_held_inventory_backed", function()
        while ctx.data:add_item('carp', 1.37) do end
        local before = ctx.data:get_item_bar_snapshot()
        assert.is_false(ctx.data:hold_weapon('item134'))
        assert.is_true(ctx.data:grant_weapon('item134', 1))
        assert.is_true(ctx.data:hold_weapon('item134'))
        assert.same({ kind = 'weapon', id = 'item134', slot = nil }, ctx.data:get_item_bar_snapshot().held)
        assert.same(before.slots, ctx.data:get_item_bar_snapshot().slots)
        -- 再次点击取消
        assert.is_true(ctx.data:hold_weapon('item134'))
        assert.is_nil(ctx.data:get_item_bar_snapshot().held.kind)
        -- 耗尽清空
        assert.is_true(ctx.data:hold_weapon('item134'))
        assert.is_true(ctx.data:consume_weapon('item134', 1))
        assert.is_nil(ctx.data:get_item_bar_snapshot().held.kind)
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedWeapon)
    end)

    -- #130：武器不占格，满格也可授予；移动目标不能是武器容器。
    it("test_weapon_inventory_and_boss_bait_location_rules", function()
        local ids = GameCfg.Items.ContainerId
        while ctx.data:add_item('carp', 1.37) do end
        local before = ctx.data:get_item_bar_snapshot()
        -- #130：武器不占格，满格也可购买/授予（与 GrantWeapon 行为一致）
        assert.is_true(ctx.data:can_grant('item134', 1))
        assert.is_true(ctx.data:grant_weapon('item134', 1))
        local granted = ctx.data:get_item_bar_snapshot()
        assert.same(before.slots, granted.slots)
        assert.same(before.backpack, granted.backpack)
        assert.same(1, ctx.data:weapon_count('item134'))
        assert.same(1, granted.weapons.item134)
        assert.is_true(ctx.data:select_weapon('item134'))
        assert.same('item134', ctx.data:get_item_bar_snapshot().selectedWeapon)
        assert.is_true(ctx.data:select_weapon('item134'))
        assert.is_nil(ctx.data:get_item_bar_snapshot().selectedWeapon)
        assert.is_false(ctx.data:move_slot(ids.Backpack, 1, 'weapon', 1))
        assert.same(granted, ctx.data:get_item_bar_snapshot())
    end)
end)
