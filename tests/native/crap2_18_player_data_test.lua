-- 切片 18：server/data/player_data.lua 的 RestoreSlot 与 hasIndividualMult 行为测试（拆分前后都须通过）。
-- 失败方式先列：
--   1. 未初始化、格号非数字、空格、件数 < 1、物品不是初始鱼竿时仍恢复选中；
--   2. 恢复选中失败时改动了 selected_slot，或成功时没把选中落到该格；
--   3. 个体倍率只认鱼种表、漏掉只出现在掉落表的物品；或对没有倍率来源的物品、鱼饵放行；
--   4. 倍率越界（<1、>2、非整数、非数字、非数字类型）仍写进格位；
--   5. 调试初始物资溢出背包时容器 ID 记错，同 ID 鱼饵未累加，或越权容器也进库存；
--   6. 缩容清空时按新容量而不是旧容量收敛格号（残留格被误拒），或缩容挤掉已有物品仍落账；
--   7. 补丁金币/等级/格位表非法、格号重复、格号越界、键非法时仍落账；
--   8. 发放/兑换/移动在未初始化、无定义物品、件数非法、空格、满格、越界时放行；
--   9. 更新数据时不清掉已失效的选中格与选中鱼饵；
--  10. 存档数组长度标记与实际条数不符时不告警，或按标记条数（而非实际条数）继续。
-- 被测入口：PlayerData 公共接口；个体倍率没有公开入口，只能经 ApplyGMPatch 的格位倍率覆盖
-- （hasIndividualMult 的唯一使用点是格位倍率校验）。
local GameCfg = require('common.rules.game_cfg')
local PlayerData = require('server.rules.player_data')

local function new_data()
    return PlayerData.new({ UserId = 18, SetAttribute = function() end })
end

local function fresh_data()
    local data = new_data()
    data:init()
    return data
end

-- 往指定格位放一件物品（GM 补丁是唯一合法的写入入口）。
local function place(data, container, index, itemId, mult)
    return data:apply_gm_patch({ slots = { [1] = {
        container = container, index = index, itemId = itemId, count = 1, mult = mult,
    } } })
end

-- 捕获真实全局 print：busted 逐文件沙箱只改副本，被测模块的 _ENV 是真实 _G。
local function capture_print(fn)
    local logs = {}
    local real = _G.print
    _G.print = function(...)
        local parts = {}
        for i = 1, select('#', ...) do parts[#parts + 1] = tostring((select(i, ...))) end
        logs[#logs + 1] = table.concat(parts, ' ')
    end
    local ok, err = pcall(fn)
    _G.print = real
    if not ok then error(err, 0) end
    return logs
end

describe('PlayerData 切片 18：槽位恢复与个体倍率', function()
    local savedDebug

    before_each(function()
        savedDebug = GameCfg.Debug
        GameCfg.Debug = { Enabled = false }
    end)

    after_each(function()
        GameCfg.Debug = savedDebug
    end)

    -- 恢复选中只认「物品栏里那件初始鱼竿」。
    it('test_restore_slot_requires_starter_rod_in_slot', function()
        assert.is_false(new_data():restore_slot(1), '未初始化不得恢复')

        local data = fresh_data()
        assert.is_false(data:restore_slot(1), '空格不得恢复')
        assert.is_false(data:restore_slot('1'), '非数字格号不得恢复')
        assert.is_false(data:restore_slot(nil), '缺格号不得恢复')
        assert.is_nil(data.data.selected_slot)

        assert.is_true(place(data, 'itemBar', 1, 'carp'))
        assert.is_false(data:restore_slot(1), '非初始鱼竿不得恢复')
        assert.is_nil(data.data.selected_slot)

        assert.is_true(place(data, 'itemBar', 2, 'starterRod'))
        data.data.containers.itemBar[2].count = 0
        assert.is_false(data:restore_slot(2), '件数为 0 不得恢复')
        assert.is_nil(data.data.selected_slot)

        data.data.containers.itemBar[2].count = 1
        assert.is_true(data:restore_slot(2))
        assert.same(2, data.data.selected_slot)
        assert.is_false(data:restore_slot(9), '越界格号不得恢复')
        assert.same(2, data.data.selected_slot, '恢复失败不得改动选中态')
    end)

    -- 个体倍率来源：鱼种表命中与掉落表命中都要认。
    it('test_individual_mult_covers_fish_and_drop_sources', function()
        local data = fresh_data()
        -- 鱼种表命中（crayfish 是鱼种键）
        assert.is_true(place(data, 'itemBar', 1, 'crayfish', 1.37))
        assert.same(1.37, data.data.containers.itemBar[1].mult)
        -- 掉落表命中（eelMeat 只在某条鱼的 Drops 里）
        assert.is_true(place(data, 'itemBar', 2, 'eelMeat', 1.5))
        assert.same(1.5, data.data.containers.itemBar[2].mult)

        -- 没有倍率来源：带倍率拒绝，不带倍率放行
        local ok, reason = place(data, 'itemBar', 1, 'starterRod', 1.5)
        assert.is_false(ok)
        assert.same('个体倍率无效', reason)
        assert.is_true(place(data, 'itemBar', 1, 'starterRod'))
        assert.is_nil(data.data.containers.itemBar[1].mult)
    end)

    -- 倍率区间与类型：1..2 且为整数。
    it('test_individual_mult_bounds_rejected', function()
        local data = fresh_data()
        for _, mult in ipairs({ 0.99, 2.01, 1.234, '1.5', true }) do
            local ok, reason = place(data, 'backpack', 1, 'crayfish', mult)
            assert.is_false(ok, '越界或非数字倍率应拒：' .. tostring(mult))
            assert.same('个体倍率无效', reason)
            assert.is_nil(data.data.containers.backpack[1])
        end
        assert.is_true(place(data, 'backpack', 1, 'crayfish', 2))
        assert.is_true(place(data, 'backpack', 2, 'eelMeat', 1))
        assert.same(2, data.data.containers.backpack[1].mult)
        assert.same(1, data.data.containers.backpack[2].mult)
    end)

    -- 格位操作的形状校验：定义、件数、键、重复、越界、清空标记。
    it('test_gm_patch_slot_edits_reject_bad_shape', function()
        local data = fresh_data()
        local function patch(slots) return data:apply_gm_patch({ slots = slots }) end

        local ok, reason = patch({ [1] = { container = 'itemBar', index = 1, itemId = 'worm', count = 1 } })
        assert.is_false(ok)
        assert.same('格位物品或件数无效', reason, '鱼饵不得占格')

        ok, reason = patch({ [1] = { container = 'itemBar', index = 1, itemId = 'no_such_item', count = 1 } })
        assert.is_false(ok)
        assert.same('格位物品或件数无效', reason)

        ok, reason = patch({ [1] = { container = 'itemBar', index = 1, itemId = 'carp', count = 2 } })
        assert.is_false(ok)
        assert.same('格位物品或件数无效', reason, '格位件数只能是 1')

        ok, reason = patch({ [1] = 5 })
        assert.is_false(ok)
        assert.same('格位操作无效', reason)

        ok, reason = patch({ a = { container = 'itemBar', index = 1, clear = true } })
        assert.is_false(ok)
        assert.same('格位操作无效', reason)

        ok, reason = patch({ [1] = { container = 'bogus', index = 1, clear = true } })
        assert.is_false(ok)
        assert.same('格号无效', reason, '未知容器的清空先判格号')

        ok, reason = patch({ [1] = { container = 'itemBar', index = 3, itemId = 'carp', count = 1 } })
        assert.is_false(ok)
        assert.same('格号无效', reason, '物品栏初始只有 2 格')

        ok, reason = patch({
            [1] = { container = 'itemBar', index = 1, clear = true },
            [2] = { container = 'itemBar', index = 1, clear = true },
        })
        assert.is_false(ok)
        assert.same('格号重复', reason)

        ok, reason = patch({ [1] = { container = 'itemBar', index = 1, itemId = 'carp', clear = true } })
        assert.is_false(ok)
        assert.same('格位物品或件数无效', reason, '带物品字段就不是清空')
        assert.is_nil(data.data.containers.itemBar[1])
    end)

    -- 金币/等级区间、格位表形状、缩容与清空收敛。
    it('test_gm_patch_amounts_and_shrink_slots', function()
        assert.is_false(new_data():apply_gm_patch({ coin = 1 }), '未初始化不得打补丁')

        local data = fresh_data()
        local ok, reason = data:apply_gm_patch({ coin = -1 })
        assert.is_false(ok)
        assert.same('金币或扩容等级无效', reason)

        ok, reason = data:apply_gm_patch({ upgrade_level = 99 })
        assert.is_false(ok)
        assert.same('金币或扩容等级无效', reason)

        ok, reason = data:apply_gm_patch({ coin = 1.5 })
        assert.is_false(ok)
        assert.same('金币或扩容等级无效', reason, '金币必须是整数')

        ok, reason = data:apply_gm_patch({ slots = 5 })
        assert.is_false(ok)
        assert.same('格位操作无效', reason)

        assert.is_true(data:apply_gm_patch({ upgrade_level = 1, coin = 0 }))
        assert.same(10, data:backpack_capacity())
        assert.is_true(place(data, 'backpack', 10, 'carp'))
        ok, reason = data:apply_gm_patch({ upgrade_level = 0 })
        assert.is_false(ok)
        assert.same('缩容将挤掉已有物品', reason)

        -- 清空按旧容量收敛格号：缩到 0 级时仍能清掉第 10 格
        assert.is_true(data:apply_gm_patch({ upgrade_level = 0, slots = {
            [1] = { container = 'backpack', index = 10, clear = true },
        } }))
        assert.is_nil(data.data.containers.backpack[10])
        assert.same(0, data.data.upgrade_level)
    end)

    -- 调试初始物资：物品栏铺满后溢出背包，鱼饵同 ID 累加，只认两种容器。
    it('test_debug_initial_grants_overflow_and_accumulate', function()
        GameCfg.Debug = { Enabled = true, InitialGrants = {
            { containerId = 'itemBar', itemId = 'carp', count = 1 },
            { containerId = 'itemBar', itemId = 'carp', count = 1 },
            { containerId = 'itemBar', itemId = 'carp', count = 1 },
            { containerId = 'bait', itemId = 'worm', count = 2 },
            { containerId = 'bait', itemId = 'worm', count = 3 },
        } }
        local data = fresh_data()
        local bar, backpack = data.data.containers.itemBar, data.data.containers.backpack
        assert.same('carp', bar[1].itemId)
        assert.same('itemBar', bar[1].containerId)
        assert.same('carp', bar[2].itemId)
        assert.same('itemBar', bar[2].containerId)
        assert.is_nil(bar[3], '物品栏只按初始格数铺开')
        assert.same('carp', backpack[1].itemId)
        assert.same('backpack', backpack[1].containerId, '溢出物资记背包容器')
        assert.same(5, data.data.Bait.worm, '同 ID 鱼饵累加')
        assert.same(0, data.data.FishCoin)

        GameCfg.Debug = { Enabled = true, InitialGrants = {
            { containerId = 'backpack', itemId = 'carp', count = 1 },
            { containerId = 'weapon', itemId = 'starterRod', count = 1 },
        } }
        local other = fresh_data()
        assert.same(0, #other.data.containers.itemBar, '只认物品栏与鱼饵两种初始容器')
        assert.same(0, #other.data.containers.backpack)
        assert.is_nil(next(other.data.Bait))
    end)

    -- 移动：越界/同格/空格拒绝，移走或移入选中格都要清选中态。
    it('test_move_slot_rejections_and_selection_clearing', function()
        assert.is_false(new_data():move_slot('itemBar', 1, 'backpack', 1), '未初始化不得移动')

        local data = fresh_data()
        assert.is_false(data:move_slot('bogus', 1, 'backpack', 1), '未知源容器')
        assert.is_false(data:move_slot('itemBar', 1, 'backpack', 1), '空格不得移动')
        assert.is_true(place(data, 'itemBar', 1, 'carp', 1.2))
        assert.is_false(data:move_slot('itemBar', 1, 'itemBar', 1), '同格不得移动')
        assert.is_false(data:move_slot('itemBar', 1, 'backpack', 99), '目标越界')
        assert.is_false(data:move_slot('itemBar', 9, 'backpack', 1), '源越界')

        assert.is_true(data:select_slot(1))
        assert.same(1, data.data.selected_slot)
        assert.is_true(data:move_slot('itemBar', 1, 'backpack', 2))
        assert.is_nil(data.data.selected_slot, '移走选中格要清选中态')
        assert.same('carp', data.data.containers.backpack[2].itemId)
        assert.same(1.2, data.data.containers.backpack[2].mult)

        -- 移入选中格同样清选中态
        data.data.selected_slot = 2
        assert.is_true(data:move_slot('backpack', 2, 'itemBar', 2))
        assert.is_nil(data.data.selected_slot)
        assert.same('itemBar', data.data.containers.itemBar[2].containerId)
    end)

    -- 发放与兑换的前置校验：件数、定义、满格。
    it('test_can_grant_and_exchange_guards', function()
        assert.is_false(new_data():can_grant('carp', 1), '未初始化不得发放')

        local data = fresh_data()
        for _, case in ipairs({ { 'no_such_item', 1 }, { 'carp', 0 }, { 'carp', 1.5 }, { 'carp', '2' } }) do
            local ok, reason = data:can_grant(case[1], case[2])
            assert.is_false(ok, '非法发放应拒：' .. tostring(case[1]) .. '/' .. tostring(case[2]))
            assert.same('bad', reason)
        end
        assert.is_true(data:can_grant('worm', 5), '鱼饵不占格位')

        for index = 1, data:item_bar_capacity() do
            assert.is_true(place(data, 'itemBar', index, 'carp'))
        end
        for index = 1, data:backpack_capacity() do
            assert.is_true(place(data, 'backpack', index, 'carp'))
        end
        local ok, reason = data:can_grant('carp', 1)
        assert.is_false(ok)
        assert.same('full', reason)

        assert.is_false(new_data():exchange_slot(1, 'carp'), '未初始化不得兑换')
        local blank = fresh_data()
        assert.is_false(blank:exchange_slot(1, 'carp'), '空格不得兑换')
        assert.is_false(blank:exchange_slot('1', 'carp'), '非数字格号不得兑换')

        local target = fresh_data()
        assert.is_true(place(target, 'itemBar', 1, 'carp', 1.35))
        local exchanged, why = target:exchange_slot(1, 'no_such_item')
        assert.is_false(exchanged)
        assert.same('full', why, '产物无定义按发放失败处理')
        assert.is_true(target:exchange_slot(1, 'bass'))
        assert.same('bass', target.data.containers.itemBar[1].itemId)
        assert.same(1, target.data.containers.itemBar[1].count)
    end)

    -- 更新数据时清掉已失效的选中格与选中鱼饵。
    it('test_update_data_clears_stale_selection_and_bait', function()
        local data = fresh_data()

        -- 选中格被清空：GM 补丁后选中态归位
        assert.is_true(place(data, 'itemBar', 1, 'carp'))
        assert.is_true(data:select_slot(1))
        assert.same(1, data.data.selected_slot)
        assert.is_true(data:apply_gm_patch({ slots = { [1] = { container = 'itemBar', index = 1, clear = true } } }))
        assert.is_nil(data.data.selected_slot, '格位清空后不得留着选中态')

        -- 选中格件数归零同样归位
        assert.is_true(place(data, 'itemBar', 1, 'carp'))
        assert.is_true(data:select_slot(1))
        data.data.containers.itemBar[1].count = 0
        data:update_data(function() end, false)
        assert.is_nil(data.data.selected_slot)

        -- 选中鱼饵耗尽：归位；仍有存量则保留
        assert.is_true(data:add_bait('worm', 1))
        assert.is_true(data:select_bait('worm'))
        assert.same('worm', data.data.selected_bait)
        data.data.Bait.worm = 0
        data:update_data(function() end, false)
        assert.is_nil(data.data.selected_bait, '鱼饵耗尽后不得留着选中态')
        assert.is_true(data:add_bait('worm', 2))
        assert.is_true(data:select_bait('worm'))
        data:update_data(function() end, false)
        assert.same('worm', data.data.selected_bait)
    end)

    -- 存档数组长度标记：只在标记与实际条数不符时告警，并按实际条数继续。
    it('test_strip_array_meta_warns_only_on_mismatch', function()
        local logs = capture_print(function()
            local stripped = PlayerData.strip_array_meta({ 1, 2, __count = 5 })
            assert.same(2, #stripped)
            assert.is_nil(stripped.__count)
            local nested = PlayerData.strip_array_meta({ a = { __count = 1, 1, 2 } })
            assert.same(2, #nested.a)
            assert.is_nil(nested.a.__count)
            local clean = PlayerData.strip_array_meta({ 1, 2, __count = 2 })
            assert.same(2, #clean)
            assert.is_nil(clean.__count)
        end)
        assert.same(2, #logs, '两处不一致各告警一次')
        assert.is_truthy(logs[1]:find('标记=5', 1, true))
        assert.is_truthy(logs[2]:find('标记=1', 1, true))
    end)

    -- 迁移分段：基础字段/鱼饵/物品实例/扩展字段/队伍/不可序列化各段的拒绝原因。
    it('test_migrate_rejects_broken_sections_with_reasons', function()
        local data = fresh_data()
        assert.is_true(data:add_item('carp', 1.2))
        assert.is_true(data:is_valid_save(data:serialize()))

        local function reason_with(mutate)
            local snap = data:serialize()
            mutate(snap)
            local migrated, reason = data:migrate(snap)
            assert.is_nil(migrated, '损坏档不得通过迁移')
            return reason
        end

        assert.same('未知版本或不可序列化数据', reason_with(function(c) c.coin = 0 / 0 end))
        assert.same('未知版本或不可序列化数据', reason_with(function(c) c.zone = string.rep('a', 20000) end))
        assert.same('未知版本或不可序列化数据', reason_with(function(c) c.meta[true] = 1 end))
        assert.same('未知版本或不可序列化数据', reason_with(function(c)
            local cursor = c.extra.squad
            for _ = 1, 14 do cursor.junk = {}; cursor = cursor.junk end
        end))

        assert.same('基础字段损坏', reason_with(function(c) c.coin = -1 end))
        assert.same('鱼饵字段损坏', reason_with(function(c) c.bait = { carp = 1 } end))
        assert.same('鱼饵字段损坏', reason_with(function(c) c.bait = { worm = -1 } end))
        assert.same('鱼饵字段损坏', reason_with(function(c) c.bait = { worm = true } end))
        assert.same('物品实例损坏', reason_with(function(c) c.bar = { { i = 1, id = 'no_such_item', n = 1 } } end))
        assert.same('扩展字段缺失 travel', reason_with(function(c) c.extra.travel = 5 end))
        assert.same('队伍字段损坏', reason_with(function(c) c.extra.squad.id = -1 end))
        assert.same('队伍纪元损坏', reason_with(function(c) c.extra.squad.epoch = 5 end))
        assert.same('扩展字段损坏', reason_with(function(c) c.extra.inventory.selection = nil end))

        assert.same('扩展字段缺失 recovery', reason_with(function(c) c.extra.recovery = nil end))
        assert.same('持久身份损坏', reason_with(function(c) c.extra = nil end))

        -- 队伍分区缺省时按默认值补齐，不算损坏
        local patched = data:serialize()
        patched.extra.squad = nil
        local migrated = data:migrate(patched)
        assert.is_true(migrated ~= nil)
        assert.same(2, migrated.v)
        assert.is_true(type(migrated.extra.squad) == 'table')
    end)
end)
