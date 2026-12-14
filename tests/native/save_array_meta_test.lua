-- #88 迁移：存档列表元数据标记（原 tests/gameplay/save_array_meta_test.lua，8 例）。
-- #123 P0：平台在列表型 Lua 表跨引擎边界时附加 __count 长度键（真机证据 .scratch/125/playtest-20260929-215641/
-- 19-probe-save.txt：bar/bp 回读带 __count=2，同一回包的字典型 bait 不带），导致 Migrate 的严格键校验
-- 把所有老档判成「库存结构损坏」→ 读写屏障永久关闭。
-- 本单失败方式先列：合法存档因平台元数据被拒（本文件主测）；剥离时顺手放松校验放行真损坏档；
-- 长度以 __count 为准而非实际条数；平台元数据被带回内存并写回库；无标记的旧档受影响。
-- 被测入口：真实 PlayerData.Migrate/CompleteLoad 与 SaveHost 公共接口；启用点：_G.game 注入 Task/DataStore Fake。
-- it 按旧 LuaUnit 的方法名字典序注册，保持与旧套件一致的案例顺序。
-- 断言映射：assertEquals 的 table 深比较由 assert.same 承接；assertFalse 是严格 false（rawequal / hasCountKey
-- 都只返回布尔，语义不变）。
-- 注意：capturePrint 必须改写真实全局 `_G.print`。Busted 对案例文件套逐文件沙箱，
-- 裸赋值 `print = fn` 只改沙箱副本，被测模块（其 _ENV 是真实 _G）看不到，日志会全部漏捕获。
local GameCfg = require('common.rules.game_cfg')
local PlayerData = require('server.rules.player_data')
local ModuleCache = require('tests.support.module_cache')

local function copy(value)
    if type(value) ~= 'table' then return value end
    local out = {}
    for key, child in pairs(value) do out[key] = copy(child) end
    return out
end

-- 模拟引擎边界：纯列表（键全为 ≥1 的整数）回读时带 __count，字典/混合表不带（真机 bait 不带即为字典）。
local function markLists(value)
    if type(value) ~= 'table' then return value end
    local out, count, onlyArray = {}, 0, true
    for key, child in pairs(value) do
        out[key] = markLists(child)
        if type(key) == 'number' and key >= 1 and key == math.floor(key) then
            count = count + 1
        else
            onlyArray = false
        end
    end
    if onlyArray and count > 0 then out.__count = count end
    return out
end

-- 递归找 __count，任何一层残留都算写侧不干净。
local function hasCountKey(value, seen)
    if type(value) ~= 'table' then return false end
    seen = seen or {}
    if seen[value] then return false end
    seen[value] = true
    if value.__count ~= nil then return true end
    for _, child in pairs(value) do
        if hasCountKey(child, seen) then return true end
    end
    return false
end

-- 保留旧语义：失败也要把 print 还回去再重新抛出，不让捕获器泄漏到后续案例。
local function capturePrint(fn)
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

-- 真机同形 v2 档：up=6 coin=4966 zone=fishPond，bar/bp 各两条实例，带平台 __count 标记。
local function realSnapshot()
    local Migration = require('server.rules.player_data_migration')
    return {
        v = 2, coin = 4966, up = 6, zone = 'fishPond', bait = { sausage = 0, worm = 3 },
        bar = { { i = 2, id = 'garMeat', m = 1.23, n = 1 }, { i = 3, id = 'shrimpRod', n = 1 }, __count = 2 },
        bp = { { i = 2, id = 'eelMeat', m = 1.87, n = 1 }, { i = 3, id = 'tilapia', m = 1.42, n = 1 }, __count = 2 },
        extra = Migration.defaults('fishPond'),
        meta = { epoch = 0, revision = 0, sequence = 0, floor = 0, operations = { __count = 0 } },
    }
end

local function player(id) return { UserId = id, SetAttribute = function() end } end
local function pending(id)
    local data = PlayerData.new(player(id))
    data:init(true)
    return data
end
local function fresh(id)
    local data = PlayerData.new(player(id))
    data:init()
    return data
end
-- 只调 Migrate 的用例不需要 Init；IsValidSave 也走同一条路径。
local function migrator(id) return PlayerData.new(player(id)) end

describe('TestSaveArrayMeta', function()
    local env, savedGame

    -- 逐例夹具：旧 LuaUnit 对每个方法都跑 set_up/tear_down，这里同样用 before_each/after_each，
    -- 因此只调 Migrate 的案例也一样会建立引擎边界替身（与旧套件一致）。
    -- before_each 第一步保存 _G.game，夹具中途抛错时 after_each 仍能恢复全局。
    before_each(function()
        savedGame = rawget(_G, 'game')
        env = { values = {}, queue = {}, attributes = {} }
        env.store = {
            -- 平台每次回读都给列表补 __count；写回包同样带。
            GetAsync = function(_, key) return markLists(env.values[key]) end,
            UpdateAsync = function(_, key, transform)
                local value = transform(markLists(env.values[key]))
                if value then env.values[key] = copy(value) end
                return markLists(value)
            end,
            SetAsync = function(_, key, value) env.values[key] = copy(value) end,
        }
        _G.game = { GetService = function(_, name)
            if name == 'Task' then return { Spawn = function(_, fn) env.queue[#env.queue + 1] = fn end,
                Wait = function() end } end
            if name == 'DataStoreService' then return { GetDataStore = function() return env.store end } end
            if name == 'World' then return { GetServerTime = function() return 100 end } end
            if name == 'Players' then return { GetPlayers = function() return {} end } end
        end }
        env.save = assert(ModuleCache.loadfile('server/host/save_host.lua'))()
    end)
    after_each(function()
        _G.game = savedGame
        savedGame = nil
        env = nil
    end)

    local function drain()
        while #env.queue > 0 do table.remove(env.queue, 1)() end
    end

    it('test_empty_marker_and_mismatched_count_follow_actual_entries', function()
        local logs = capturePrint(function()
            local data = pending(91)
            local snapshot = realSnapshot()
            snapshot.bar = { __count = 0 }
            snapshot.bp = { { i = 2, id = 'eelMeat', n = 1 }, __count = 7 }
            assert.is_true(data:complete_load(snapshot))
            assert.same(1, data:item_count('eelMeat'))
            assert.is_nil(data.data.containers[GameCfg.Items.ContainerId.ItemBar][1])
        end)
        local joined = table.concat(logs, '\n')
        -- 声称 7 条、实际 1 条：以实际条数为准，并留一行痕迹。
        assert.is_not_nil(string.find(joined, '数组长度标记不一致', 1, true))
        assert.is_not_nil(string.find(joined, 'save.bp', 1, true))
    end)

    it('test_markerless_old_snapshot_and_migration_output_unchanged', function()
        local plain = realSnapshot()
        plain.bar.__count, plain.bp.__count = nil, nil
        local saved = migrator(97):migrate(plain)
        assert.is_not_nil(saved)
        assert.same(2, saved.v)
        assert.same('garMeat', saved.bar[1].id)
        assert.same(2, #saved.bar)
        assert.same(2, #saved.bp)
        assert.is_false(hasCountKey(saved))
        -- 入参原地不被改写（迁移只作用于副本）。
        local upstream = realSnapshot()
        assert.is_not_nil(migrator(98):migrate(upstream))
        assert.same(2, upstream.bar.__count)
        assert.same(2, upstream.v)
    end)

    it('test_mgr_save_joins_ready_and_stores_without_platform_metadata', function()
        -- 云端已有真机同形旧档：修复前这里必然走 Fail('库存结构损坏')，屏障永久关闭。
        env.values.u80 = copy(realSnapshot())
        local p = { UserId = 80, SetAttribute = function(_, key, value) env.attributes[key] = value end }
        local data = PlayerData.new(p)
        data:init(true)
        env.save:load_into(p, data)
        drain()
        assert.same('ready', env.attributes.SaveState)
        assert.same('ready', data.load_state)
        assert.is_true(data.inited)
        assert.same(4966, data.data.coin)
        assert.same(1, data:item_count('garMeat'))
        assert.same(1, data:item_count('eelMeat'))
        assert.is_false(hasCountKey(data:serialize()))
        assert.is_false(hasCountKey(env.values.u80))
        -- 就绪后普通写路径同样不把平台标记带进库。
        assert.is_true(data:add_coin(1))
        assert.is_true(env.save:save(80, data:serialize(), 'probe'))
        drain()
        assert.same(4967, env.values.u80.coin)
        assert.is_false(hasCountKey(env.values.u80))
    end)

    it('test_mgr_save_operation_reply_keeps_memory_clean', function()
        env.values.u81 = copy(realSnapshot())
        local p = { UserId = 81, SetAttribute = function() end }
        local data = PlayerData.new(p)
        data:init(true)
        env.save:load_into(p, data)
        drain()
        local op = env.save:next_operation(p, 'probe')
        local result
        -- 写回包带 __count：修复前 value.meta 会把标记带进 data.SaveMeta 并写进下一次快照。
        assert.is_true(env.save:execute(p, data, op, function(draft)
            draft:add_coin(3)
            return { awarded = 3 }
        end, function(ok, value) result = { ok, value } end))
        drain()
        assert.is_true(result[1])
        assert.same(4969, data.data.coin)
        assert.is_nil(data.save_meta.operations.__count)
        assert.is_false(hasCountKey(data:serialize()))
        assert.is_false(hasCountKey(env.values.u81))
    end)

    it('test_platform_marker_never_relaxes_corruption_rejection', function()
        local hole = realSnapshot()
        hole.bp = { [1] = { i = 2, id = 'eelMeat', n = 1 }, [3] = { i = 3, id = 'tilapia', n = 1 }, __count = 3 }
        local saved, reason = migrator(92):migrate(hole)
        assert.is_nil(saved)
        assert.same('库存序列不连续', reason)

        local badInstance = realSnapshot()
        badInstance.bar = { { i = 2, id = 'garMeat', n = 0 }, __count = 1 }
        saved, reason = migrator(93):migrate(badInstance)
        assert.is_nil(saved)
        assert.same('物品实例损坏', reason)

        local strayKey = realSnapshot()
        strayKey.bar = { { i = 2, id = 'garMeat', n = 1 }, abc = { i = 3, id = 'shrimpRod', n = 1 }, __count = 1 }
        saved, reason = migrator(94):migrate(strayKey)
        assert.is_nil(saved)
        assert.same('库存结构损坏', reason)

        -- 只有「恰好名为 __count 且值是非负整数」才认作平台标记，其它形态照旧当损坏拒绝。
        local bogusMarker = realSnapshot()
        bogusMarker.bar = { { i = 2, id = 'garMeat', n = 1 }, __count = 'two' }
        saved, reason = migrator(95):migrate(bogusMarker)
        assert.is_nil(saved)
        assert.same('库存结构损坏', reason)

        -- 标记小于实际同样不采信：长度以实际条数为准，绝不因 __count 截断物品。
        local understated = realSnapshot()
        understated.bar = { { i = 2, id = 'garMeat', n = 1 }, { i = 3, id = 'shrimpRod', n = 1 }, __count = 1 }
        local logs = capturePrint(function()
            saved = migrator(96):migrate(understated)
        end)
        assert.is_not_nil(saved)
        assert.same(2, #saved.bar)
        assert.same('shrimpRod', saved.bar[2].id)
        assert.is_not_nil(string.find(table.concat(logs, '\n'), '数组长度标记不一致', 1, true))
    end)

    it('test_real_cloud_snapshot_with_platform_count_marker_loads_ready', function()
        local data = pending(90)
        assert.is_true(data:complete_load(realSnapshot()))
        assert.same('ready', data.load_state)
        assert.same(4966, data.data.coin)
        assert.same(6, data.data.upgrade_level)
        assert.same('fishPond', data.data.Zone)
        assert.same(3, data.data.Bait.worm)
        assert.same(0, data.data.Bait.sausage)
        local bar = data.data.containers[GameCfg.Items.ContainerId.ItemBar]
        assert.same('garMeat', bar[2].itemId)
        assert.same(1.23, bar[2].mult)
        assert.same('shrimpRod', bar[3].itemId)
        assert.is_nil(bar[1])
        local bp = data.data.containers[GameCfg.Items.ContainerId.Backpack]
        assert.same('eelMeat', bp[2].itemId)
        assert.same(1.87, bp[2].mult)
        assert.same('tilapia', bp[3].itemId)
        assert.same(1.42, bp[3].mult)
        -- 平台标记不得进入内存，也不得被下一次 Serialize 写回库。
        assert.is_false(hasCountKey(data:serialize()))
    end)

    it('test_strip_export_is_a_deep_copy_that_drops_only_the_marker', function()
        -- migrate 会对副本重建 saved.bait 等字段，剥离必须走深拷贝、不与入参共享子表。
        local shared = { a = 1 }
        local input = { bar = { { i = 1, id = 'shrimpRod' }, __count = 1 }, p = shared, q = shared, keep = 7 }
        local out = PlayerData.strip_array_meta(input, 'save')
        assert.is_nil(out.bar.__count)
        assert.same('shrimpRod', out.bar[1].id)
        assert.same(7, out.keep)
        assert.is_false(rawequal(out.p, input.p))
        assert.is_false(rawequal(out.q, input.q))
        out.p.a = 2
        assert.same(1, input.p.a)
        assert.is_false(hasCountKey(out))
    end)

    it('test_v2_meta_operations_marker_is_stripped_from_memory_and_write', function()
        local source = fresh(99)
        local snapshot = source:serialize()
        snapshot.meta.sequence = 1
        snapshot.meta.operations = { { id = '99:1', sequence = 1, kind = 'probe', result = { coin = 7 } }, __count = 1 }
        snapshot.bar = { __count = 0 }
        local data = pending(99)
        assert.is_true(data:complete_load(snapshot))
        assert.same(1, #data.save_meta.operations)
        assert.same('99:1', data.save_meta.operations[1].id)
        assert.is_nil(data.save_meta.operations.__count)
        assert.is_false(hasCountKey(data:serialize()))
    end)
end)

describe('PlayerData 槽位恢复、个体倍率、GM 补丁与损坏分段', function()
    local savedDebug

    local function new_data() return PlayerData.new(player(18)) end
    local function fresh_data() local d = new_data(); d:init(); return d end
    local function place(data, container, index, itemId, mult)
        return data:apply_gm_patch({ slots = { [1] = {
            container = container, index = index, itemId = itemId, count = 1, mult = mult,
        } } })
    end

    before_each(function()
        savedDebug = GameCfg.Debug
        GameCfg.Debug = { Enabled = false }
    end)

    after_each(function()
        GameCfg.Debug = savedDebug
    end)

    it('restore_slot 仅认有效初始鱼竿格且失败不改选中态', function()
        assert.is_false(new_data():restore_slot(1))
        local data = fresh_data()
        for _, bad in ipairs({ 1, '1', nil }) do assert.is_false(data:restore_slot(bad)) end
        assert.is_nil(data.data.selected_slot)

        assert.is_true(place(data, 'itemBar', 1, 'carp'))
        assert.is_false(data:restore_slot(1))
        assert.is_nil(data.data.selected_slot)

        assert.is_true(place(data, 'itemBar', 2, 'starterRod'))
        data.data.containers.itemBar[2].count = 0
        assert.is_false(data:restore_slot(2))
        assert.is_nil(data.data.selected_slot)

        data.data.containers.itemBar[2].count = 1
        assert.is_true(data:restore_slot(2))
        assert.same(2, data.data.selected_slot)
        assert.is_false(data:restore_slot(9))
        assert.same(2, data.data.selected_slot)
    end)

    it('个体倍率覆盖鱼种表与掉落表并拒绝无来源或越界倍率', function()
        local data = fresh_data()
        assert.is_true(place(data, 'itemBar', 1, 'crayfish', 1.37))
        assert.same(1.37, data.data.containers.itemBar[1].mult)
        assert.is_true(place(data, 'itemBar', 2, 'eelMeat', 1.5))
        assert.same(1.5, data.data.containers.itemBar[2].mult)

        local ok, reason = place(data, 'itemBar', 1, 'starterRod', 1.5)
        assert.same({ false, '个体倍率无效' }, { ok, reason })
        assert.is_true(place(data, 'itemBar', 1, 'starterRod'))
        assert.is_nil(data.data.containers.itemBar[1].mult)

        for _, mult in ipairs({ 0.99, 2.01, 1.234, '1.5', true }) do
            local mok, mreason = place(data, 'backpack', 1, 'crayfish', mult)
            assert.same({ false, '个体倍率无效' }, { mok, mreason }, tostring(mult))
            assert.is_nil(data.data.containers.backpack[1])
        end
        assert.is_true(place(data, 'backpack', 1, 'crayfish', 2))
        assert.is_true(place(data, 'backpack', 2, 'eelMeat', 1))
        assert.same({ 2, 1 }, { data.data.containers.backpack[1].mult, data.data.containers.backpack[2].mult })
    end)

    it('apply_gm_patch 拒绝非法格位形状、越界数值并处理缩容清空收敛', function()
        assert.is_false(new_data():apply_gm_patch({ coin = 1 }))
        local data = fresh_data()
        local bad_slots = {
            { { [1] = { container = 'itemBar', index = 1, itemId = 'worm', count = 1 } }, '格位物品或件数无效' },
            { { [1] = { container = 'itemBar', index = 1, itemId = 'no_such_item', count = 1 } }, '格位物品或件数无效' },
            { { [1] = { container = 'itemBar', index = 1, itemId = 'carp', count = 2 } }, '格位物品或件数无效' },
            { { [1] = 5 }, '格位操作无效' },
            { { a = { container = 'itemBar', index = 1, clear = true } }, '格位操作无效' },
            { { [1] = { container = 'bogus', index = 1, clear = true } }, '格号无效' },
            { { [1] = { container = 'itemBar', index = 3, itemId = 'carp', count = 1 } }, '格号无效' },
            { { [1] = { container = 'itemBar', index = 1, clear = true }, [2] = { container = 'itemBar', index = 1, clear = true } }, '格号重复' },
            { { [1] = { container = 'itemBar', index = 1, itemId = 'carp', clear = true } }, '格位物品或件数无效' },
        }
        for _, c in ipairs(bad_slots) do
            local ok, reason = data:apply_gm_patch({ slots = c[1] })
            assert.same({ false, c[2] }, { ok, reason })
        end
        assert.is_nil(data.data.containers.itemBar[1])

        for _, c in ipairs({
            { { coin = -1 }, '金币或扩容等级无效' },
            { { upgrade_level = 99 }, '金币或扩容等级无效' },
            { { coin = 1.5 }, '金币或扩容等级无效' },
            { { slots = 5 }, '格位操作无效' },
        }) do
            local ok, reason = data:apply_gm_patch(c[1])
            assert.same({ false, c[2] }, { ok, reason })
        end

        assert.is_true(data:apply_gm_patch({ upgrade_level = 1, coin = 0 }))
        assert.same(10, data:backpack_capacity())
        assert.is_true(place(data, 'backpack', 10, 'carp'))
        assert.same({ false, '缩容将挤掉已有物品' }, { data:apply_gm_patch({ upgrade_level = 0 }) })
        assert.is_true(data:apply_gm_patch({ upgrade_level = 0, slots = { [1] = { container = 'backpack', index = 10, clear = true } } }))
        assert.is_nil(data.data.containers.backpack[10])
        assert.same(0, data.data.upgrade_level)
    end)

    it('调试初始物资溢出背包、同 ID 鱼饵累加且只认两种初始容器', function()
        GameCfg.Debug = { Enabled = true, InitialGrants = {
            { containerId = 'itemBar', itemId = 'carp', count = 1 },
            { containerId = 'itemBar', itemId = 'carp', count = 1 },
            { containerId = 'itemBar', itemId = 'carp', count = 1 },
            { containerId = 'bait', itemId = 'worm', count = 2 },
            { containerId = 'bait', itemId = 'worm', count = 3 },
        } }
        local data = fresh_data()
        local bar, bp = data.data.containers.itemBar, data.data.containers.backpack
        assert.same({ 'carp', 'itemBar', 'carp', 'itemBar' }, { bar[1].itemId, bar[1].containerId, bar[2].itemId, bar[2].containerId })
        assert.is_nil(bar[3])
        assert.same({ 'carp', 'backpack', 5, 0 }, { bp[1].itemId, bp[1].containerId, data.data.Bait.worm, data.data.coin })

        GameCfg.Debug = { Enabled = true, InitialGrants = {
            { containerId = 'backpack', itemId = 'carp', count = 1 },
            { containerId = 'weapon', itemId = 'starterRod', count = 1 },
        } }
        local other = fresh_data()
        assert.same({ 0, 0 }, { #other.data.containers.itemBar, #other.data.containers.backpack })
        assert.is_nil(next(other.data.Bait))
    end)

    it('move_slot、can_grant、exchange_slot 守卫与 update_data 失效选中清理', function()
        assert.is_false(new_data():move_slot('itemBar', 1, 'backpack', 1))
        local data = fresh_data()
        assert.is_false(data:move_slot('bogus', 1, 'backpack', 1))
        assert.is_false(data:move_slot('itemBar', 1, 'backpack', 1))
        assert.is_true(place(data, 'itemBar', 1, 'carp', 1.2))
        for _, bad in ipairs({ { 'itemBar', 1, 'itemBar', 1 }, { 'itemBar', 1, 'backpack', 99 }, { 'itemBar', 9, 'backpack', 1 } }) do
            assert.is_false(data:move_slot(bad[1], bad[2], bad[3], bad[4]))
        end
        assert.is_true(data:select_slot(1))
        assert.is_true(data:move_slot('itemBar', 1, 'backpack', 2))
        assert.is_nil(data.data.selected_slot)
        assert.same({ 'carp', 1.2 }, { data.data.containers.backpack[2].itemId, data.data.containers.backpack[2].mult })
        data.data.selected_slot = 2
        assert.is_true(data:move_slot('backpack', 2, 'itemBar', 2))
        assert.is_nil(data.data.selected_slot)
        assert.same('itemBar', data.data.containers.itemBar[2].containerId)

        -- can_grant 与 exchange_slot 守卫
        assert.is_false(new_data():can_grant('carp', 1))
        local g = fresh_data()
        for _, c in ipairs({ { 'no_such_item', 1 }, { 'carp', 0 }, { 'carp', 1.5 }, { 'carp', '2' } }) do
            assert.same({ false, 'bad' }, { g:can_grant(c[1], c[2]) })
        end
        assert.is_true(g:can_grant('worm', 5))
        for i = 1, g:item_bar_capacity() do assert.is_true(place(g, 'itemBar', i, 'carp')) end
        for i = 1, g:backpack_capacity() do assert.is_true(place(g, 'backpack', i, 'carp')) end
        assert.same({ false, 'full' }, { g:can_grant('carp', 1) })

        assert.is_false(new_data():exchange_slot(1, 'carp'))
        local blank = fresh_data()
        assert.is_false(blank:exchange_slot(1, 'carp'))
        assert.is_false(blank:exchange_slot('1', 'carp'))
        local target = fresh_data()
        assert.is_true(place(target, 'itemBar', 1, 'carp', 1.35))
        assert.same({ false, 'full' }, { target:exchange_slot(1, 'no_such_item') })
        assert.is_true(target:exchange_slot(1, 'bass'))
        assert.same({ 'bass', 1 }, { target.data.containers.itemBar[1].itemId, target.data.containers.itemBar[1].count })

        -- update_data 清理失效选中格与耗尽鱼饵
        local sel = fresh_data()
        assert.is_true(place(sel, 'itemBar', 1, 'carp'))
        assert.is_true(sel:select_slot(1))
        assert.is_true(sel:apply_gm_patch({ slots = { [1] = { container = 'itemBar', index = 1, clear = true } } }))
        assert.is_nil(sel.data.selected_slot)
        assert.is_true(place(sel, 'itemBar', 1, 'carp'))
        assert.is_true(sel:select_slot(1))
        sel.data.containers.itemBar[1].count = 0
        sel:update_data(function() end, false)
        assert.is_nil(sel.data.selected_slot)
        assert.is_true(sel:add_bait('worm', 1))
        assert.is_true(sel:select_bait('worm'))
        sel.data.Bait.worm = 0
        sel:update_data(function() end, false)
        assert.is_nil(sel.data.selected_bait)
        assert.is_true(sel:add_bait('worm', 2))
        assert.is_true(sel:select_bait('worm'))
        sel:update_data(function() end, false)
        assert.same('worm', sel.data.selected_bait)
    end)

    it('strip_array_meta 仅在不一致时告警，migrate 逐段返回损坏原因', function()
        local logs = capturePrint(function()
            local s = PlayerData.strip_array_meta({ 1, 2, __count = 5 })
            assert.same(2, #s)
            assert.is_nil(s.__count)
            local n = PlayerData.strip_array_meta({ a = { __count = 1, 1, 2 } })
            assert.same(2, #n.a)
            assert.is_nil(n.a.__count)
            local c = PlayerData.strip_array_meta({ 1, 2, __count = 2 })
            assert.same(2, #c)
            assert.is_nil(c.__count)
        end)
        assert.same(2, #logs)
        assert.is_truthy(logs[1]:find('标记=5', 1, true))
        assert.is_truthy(logs[2]:find('标记=1', 1, true))

        local data = fresh_data()
        assert.is_true(data:add_item('carp', 1.2))
        assert.is_true(data:is_valid_save(data:serialize()))
        local cases = {
            { '未知版本或不可序列化数据', function(c) c.coin = 0 / 0 end },
            { '未知版本或不可序列化数据', function(c) c.zone = string.rep('a', 20000) end },
            { '未知版本或不可序列化数据', function(c) c.meta[true] = 1 end },
            { '未知版本或不可序列化数据', function(c)
                local cur = c.extra.squad
                for _ = 1, 14 do cur.junk = {}; cur = cur.junk end
            end },
            { '基础字段损坏', function(c) c.coin = -1 end },
            { '鱼饵字段损坏', function(c) c.bait = { carp = 1 } end },
            { '鱼饵字段损坏', function(c) c.bait = { worm = -1 } end },
            { '鱼饵字段损坏', function(c) c.bait = { worm = true } end },
            { '物品实例损坏', function(c) c.bar = { { i = 1, id = 'no_such_item', n = 1 } } end },
            { '扩展字段缺失 travel', function(c) c.extra.travel = 5 end },
            { '小队字段损坏', function(c) c.extra.squad.id = -1 end },
            { '小队纪元损坏', function(c) c.extra.squad.epoch = 5 end },
            { '扩展字段损坏', function(c) c.extra.inventory.selection = nil end },
            { '扩展字段缺失 recovery', function(c) c.extra.recovery = nil end },
            { '持久身份损坏', function(c) c.extra = nil end },
            { '扩展字段缺失 squad', function(c) c.extra.squad = nil end },
            { '扩展字段缺失 compendium', function(c) c.extra.compendium = nil end },
            { '未知版本或不可序列化数据', function(c) c.v = 1 end },
        }
        for _, tc in ipairs(cases) do
            local snap = data:serialize()
            tc[2](snap)
            local migrated, reason = data:migrate(snap)
            assert.is_nil(migrated, '损坏档不得通过迁移：' .. tc[1])
            assert.same(tc[1], reason)
        end
    end)
end)
