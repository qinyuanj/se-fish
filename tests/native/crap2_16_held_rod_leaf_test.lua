-- swarm2 slice-16：held_rod_leaf 行为补测（左手持竿投影：解析 -> 建视觉 -> 失败回收 -> 叶子清理）。
-- 失败方式先列：
--   1. 槽位/武器两种 held 形态解析串行，或数量为 0 的条目仍被当成「手里有东西」；
--   2. 物品缺 Visual/Socket 时仍去建挂点，或未知 / 非字符串 item_id 没走 no-visual；
--   3. 挂点或模型创建失败后没回收半成品（泄漏挂点），或错误串前缀漂移；
--   4. 鱼竿没走共享 RodVisual（误用 item.Visual），或其它武器误用 RodVisual；
--   5. 叶子在 character / held_visual_item_id 信号缺失时仍建视觉，或把 no-visual / invalid-args 当失败上报；
--   6. 叶子清理没按「先模型后挂点」逆序销毁，或对象已失效时抛错。
local GameCfg = require('common.game_cfg')

-- 假 Unit：Destroy 记录到日志并置位，供清理顺序断言
local function fakeUnit(name, log)
    local unit = { name = name, destroyed = false }
    function unit:Destroy()
        log.destroyed[#log.destroyed + 1] = name
        self.destroyed = true
    end
    return unit
end

-- 假 create_unit：按第 n 次调用返回 plan[n]；plan[n] 为 function 时被调用，带 error 时抛错
local function fakeCreate(plan, log)
    return function(unit_type, props)
        log.calls[#log.calls + 1] = { type = unit_type, props = props }
        local step = plan[#log.calls]
        if type(step) == 'function' then return step(unit_type, props) end
        if type(step) == 'table' and step.error then error(step.error, 0) end
        return step
    end
end

describe('TestCrap216HeldRodLeaf', function()
    local HeldRodLeaf, savedVector3, savedColor

    before_each(function()
        savedVector3 = rawget(_G, 'Vector3')
        savedColor = rawget(_G, 'Color')
        _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
        _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
        package.loaded['server.host.held_rod_leaf'] = nil
        HeldRodLeaf = require('server.host.held_rod_leaf')
    end)

    after_each(function()
        _G.Vector3, _G.Color = savedVector3, savedColor
        package.loaded['server.host.held_rod_leaf'] = nil
    end)

    describe('resolve_visual_item_id：槽位与武器两种 held 形态', function()
        it('槽位形态取物品栏里 quantity > 0 的条目', function()
            local bar = { [1] = { count = 1, itemId = 'starterRod' }, [2] = { count = 0, itemId = 'proRod' } }
            assert.equals('starterRod', HeldRodLeaf.resolve_visual_item_id({ kind = 'slot', slot = 1 }, 2, bar))
        end)

        it('数量为 0 的条目不算持有，且槽位形态不回退到 selected_slot', function()
            local bar = { [1] = { count = 0, itemId = 'starterRod' }, [2] = { count = 1, itemId = 'proRod' } }
            assert.is_nil(HeldRodLeaf.resolve_visual_item_id({ kind = 'slot', slot = 1 }, 2, bar))
            -- kind 存在但 slot 缺失：沿用 held 的 nil 槽位，不读 selected_slot
            assert.is_nil(HeldRodLeaf.resolve_visual_item_id({ kind = 'slot' }, 2, bar))
        end)

        it('held 非槽位形态时回退到 selected_slot', function()
            local bar = { [2] = { count = 3, itemId = 'proRod' } }
            assert.equals('proRod', HeldRodLeaf.resolve_visual_item_id(nil, 2, bar))
            assert.equals('proRod', HeldRodLeaf.resolve_visual_item_id('junk', 2, bar))
            -- item_bar 不是表：拿不到条目
            assert.is_nil(HeldRodLeaf.resolve_visual_item_id(nil, 2, 'oops'))
            -- 槽位为空
            assert.is_nil(HeldRodLeaf.resolve_visual_item_id(nil, nil, bar))
        end)

        it('武器形态取带 Visual.Socket 的手持武器，其余一律 nil', function()
            -- 近战武器分类带 Socket='r_weapon'
            assert.equals('item135', HeldRodLeaf.resolve_visual_item_id({ kind = 'weapon', id = 'item135' }, nil, nil))
            -- 爆炸物分类没有 Socket：不投影
            assert.is_nil(HeldRodLeaf.resolve_visual_item_id({ kind = 'weapon', id = 'item143' }, nil, nil))
            -- 未知物品 ID
            assert.is_nil(HeldRodLeaf.resolve_visual_item_id({ kind = 'weapon', id = 'no-such-item' }, nil, nil))
            -- 无 id 的武器
            assert.is_nil(HeldRodLeaf.resolve_visual_item_id({ kind = 'weapon' }, nil, nil))
        end)

        it('物品栏里的非鱼竿会被武器形态覆盖，鱼竿优先保留', function()
            local bar = { [1] = { count = 1, itemId = 'item135' } }
            -- 手持近战武器：槽位里的物品不是鱼竿 -> 走武器分支
            assert.equals('item135', HeldRodLeaf.resolve_visual_item_id({ kind = 'weapon', id = 'item135' }, 1, bar))
            assert.is_nil(HeldRodLeaf.resolve_visual_item_id({ kind = 'weapon', id = 'item143' }, 1, bar))
        end)
    end)

    describe('create_visual：入参与定义校验', function()
        local log

        before_each(function()
            log = { calls = {}, destroyed = {} }
        end)

        it('create_unit / character / item_id 任一不合法都回 invalid-args 且不建 Unit', function()
            local create = fakeCreate({}, log)
            assert.equals('invalid-args', select(3, HeldRodLeaf.create_visual('nope', 1, {}, 'starterRod')))
            assert.equals('invalid-args', select(3, HeldRodLeaf.create_visual(create, 1, nil, 'starterRod')))
            assert.equals('invalid-args', select(3, HeldRodLeaf.create_visual(create, 1, {}, 42)))
            assert.equals(0, #log.calls)
        end)

        it('未知 item_id 回 no-visual', function()
            local create = fakeCreate({}, log)
            local mount, model, err = HeldRodLeaf.create_visual(create, 1, {}, 'no-such-item')
            assert.is_nil(mount)
            assert.is_nil(model)
            assert.equals('no-visual', err)
            assert.equals(0, #log.calls)
        end)

        it('定义缺 Visual 的物品回 no-visual 且不建挂点', function()
            local id = '__s16_no_visual'
            GameCfg.Items.Definitions[id] = { Id = id, Type = '__s16_未分类' }
            local ok, mount, model, err = pcall(HeldRodLeaf.create_visual, fakeCreate({}, log), 1, {}, id)
            GameCfg.Items.Definitions[id] = nil
            assert.is_true(ok)
            assert.is_nil(mount)
            assert.is_nil(model)
            assert.equals('no-visual', err)
            assert.equals(0, #log.calls)
        end)
    end)

    describe('create_visual：挂点与模型的失败回收', function()
        local log, character

        before_each(function()
            log = { calls = {}, destroyed = {} }
            character = { Name = 'EggyCharacter' }
        end)

        it('挂点返回 nil 时回 mount-failed', function()
            local _, _, err = HeldRodLeaf.create_visual(fakeCreate({ nil }, log), 7, character, 'starterRod')
            assert.equals('mount-failed:nil', err)
            assert.equals(1, #log.calls)
            assert.equals('SkeletalSocketMount', log.calls[1].type)
        end)

        it('挂点 pcall 抛错时把错误串进 mount-failed', function()
            local _, _, err = HeldRodLeaf.create_visual(fakeCreate({ { error = 'socket 不存在' } }, log), 7, character, 'starterRod')
            assert.equals('mount-failed:socket 不存在', err)
            assert.equals(1, #log.calls)
        end)

        it('模型失败时回收已建好的挂点并回 model-failed', function()
            local mount = fakeUnit('mount', log)
            local _, model, err = HeldRodLeaf.create_visual(fakeCreate({ mount, nil }, log), 7, character, 'starterRod')
            assert.is_nil(model)
            assert.equals('model-failed:nil', err)
            assert.equals(2, #log.calls)
            assert.is_true(mount.destroyed)
            assert.same({ 'mount' }, log.destroyed)
        end)
    end)

    describe('create_visual：成功路径与配置选择', function()
        local log, character, mount, model

        before_each(function()
            log = { calls = {}, destroyed = {} }
            character = { Name = 'EggyCharacter' }
            mount = fakeUnit('mount', log)
            model = fakeUnit('model', log)
        end)

        it('鱼竿用共享 RodVisual，武器用物品自身 Visual', function()
            local m1, d1, e1 = HeldRodLeaf.create_visual(fakeCreate({ mount, model }, log), 42, character, 'starterRod')
            assert.equals(mount, m1)
            assert.equals(model, d1)
            assert.is_nil(e1)
            assert.equals('HeldRodMount_42', log.calls[1].props.Name)
            assert.equals(character, log.calls[1].props.Parent)
            assert.equals(GameCfg.Items.RodVisual.Socket, log.calls[1].props.SocketName)
            assert.equals('HeldRod_42', log.calls[2].props.Name)
            assert.equals(mount, log.calls[2].props.Parent)
            assert.equals(GameCfg.Items.RodVisual.Mesh, log.calls[2].props.RenderMeshId)
            assert.same({ x = 0.2, y = 0.25, z = 0.2 }, log.calls[2].props.Scale)
            assert.same({ r = 255, g = 255, b = 255, a = 255 }, log.calls[2].props.ModelColor1)
            assert.is_false(log.calls[2].props.PhysicsActive)
            assert.is_false(log.calls[2].props.CanCollide)
            assert.equals(0, #log.destroyed)
        end)

        it('非鱼竿武器走 item.Visual 的 Socket 与 Mesh', function()
            local def = GameCfg.Items.Definitions['item135']
            local _, _, err = HeldRodLeaf.create_visual(fakeCreate({ mount, model }, log), 9, character, 'item135')
            assert.is_nil(err)
            assert.equals(def.Visual.Socket, log.calls[1].props.SocketName)
            assert.equals(def.Visual.Mesh, log.calls[2].props.RenderMeshId)
        end)
    end)

    describe('mount：叶子主体', function()
        local log, player_tree, values, s

        local function effect_scope(es_values, es_log)
            return {
                d = function(_, sig)
                    es_log.signals[#es_log.signals + 1] = sig
                    return es_values[sig]
                end,
                on_cleanup = function(_, fn) es_log.cleanups[#es_log.cleanups + 1] = fn end,
            }
        end

        local function builder(es, log_)
            return {
                effect = function(_, name, fn)
                    log_.effect = name
                    fn(es)
                    return { name = name }
                end,
            }
        end

        before_each(function()
            log = { calls = {}, destroyed = {}, signals = {}, cleanups = {}, errors = {}, prints = {} }
            values = { char = { Name = 'EggyCharacter' }, item = 'starterRod', retry = 'retry-token' }
            player_tree = {
                user_id = 42,
                states = { character = 'char', held_rod_retry = 'retry' },
                memos = { held_visual_item_id = 'item' },
            }
            s = builder(effect_scope(values, log), log)
        end)

        it('注册名为 Leaf:HeldRodProjection 的叶子并按信号建视觉', function()
            local mount, model = fakeUnit('mount', log), fakeUnit('model', log)
            local handle = HeldRodLeaf.mount(s, player_tree, { create_unit = fakeCreate({ mount, model }, log) })
            assert.equals('Leaf:HeldRodProjection', handle.name)
            assert.equals('Leaf:HeldRodProjection', log.effect)
            -- 先解析 retry，再解析 character / item
            assert.same({ 'retry', 'char', 'item' }, log.signals)
            assert.equals(2, #log.calls)
            assert.is_false(player_tree._held_rod_failed)
        end)

        it('清理逆序销毁：先模型后挂点', function()
            local mount, model = fakeUnit('mount', log), fakeUnit('model', log)
            HeldRodLeaf.mount(s, player_tree, { create_unit = fakeCreate({ mount, model }, log) })
            assert.equals(1, #log.cleanups)
            log.cleanups[1]()
            assert.same({ 'model', 'mount' }, log.destroyed)
            -- 清理可重入：再次清理不抛错
            assert.is_true(pcall(log.cleanups[1]))
        end)

        it('character 或 item 信号缺失时不建视觉', function()
            player_tree.states = nil
            HeldRodLeaf.mount(s, player_tree, { create_unit = fakeCreate({}, log) })
            assert.equals(0, #log.calls)

            player_tree.states = { character = 'char' }
            player_tree.memos = nil
            HeldRodLeaf.mount(s, player_tree, { create_unit = fakeCreate({}, log) })
            assert.equals(0, #log.calls)
        end)

        it('character 解析为 nil 时不建视觉（失败标记按旧语义先行清零）', function()
            values.char = nil
            player_tree._held_rod_failed = true
            HeldRodLeaf.mount(s, player_tree, { create_unit = fakeCreate({}, log) })
            assert.equals(0, #log.calls)
            assert.is_false(player_tree._held_rod_failed)
        end)

        it('没注入 create_unit 时静默跳过，不调用上报', function()
            player_tree._held_rod_failed = true
            HeldRodLeaf.mount(s, player_tree, { on_error = function(msg) log.errors[#log.errors + 1] = msg end })
            assert.equals(0, #log.calls)
            assert.equals(0, #log.errors)
            assert.is_false(player_tree._held_rod_failed)
        end)

        it('真实失败走 on_error 并点亮失败标记', function()
            local mount = fakeUnit('mount', log)
            HeldRodLeaf.mount(s, player_tree, {
                create_unit = fakeCreate({ mount, nil }, log),
                on_error = function(msg) log.errors[#log.errors + 1] = msg end,
            })
            assert.equals(1, #log.errors)
            assert.equals('[HeldRodLeaf] 左手持竿投影失败: model-failed:nil', log.errors[1])
            assert.is_true(player_tree._held_rod_failed)
        end)

        it('no-visual 属于常规降级，不上报也不点亮标记', function()
            values.item = 'item143'
            player_tree._held_rod_failed = false
            HeldRodLeaf.mount(s, player_tree, {
                create_unit = fakeCreate({}, log),
                on_error = function(msg) log.errors[#log.errors + 1] = msg end,
            })
            assert.equals(0, #log.errors)
            assert.equals(0, #log.calls)
            assert.is_false(player_tree._held_rod_failed)
        end)

        it('opts 非表时按空表处理，仍注册叶子', function()
            local handle = HeldRodLeaf.mount(s, player_tree, nil)
            assert.equals('Leaf:HeldRodProjection', handle.name)
            assert.equals(0, #log.calls)
        end)
    end)
end)
