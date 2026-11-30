-- ModifierLeaf 官方包投影与实体效果存储的边界行为（CRAP 切片 17）。
local ModifierLeaf = require('server.host.modifier_leaf')

local PRESETS = { poison = 'p:poison', burn = 'p:burn', frost = 'p:frost', paralyze = 'p:paralyze', weak = 'p:weak' }

local function count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

local function make_api(over)
    local api = { Enums = { CreateResult = { Added = 1, Reobtained = 2 } }, added = 1, removed = 0 }
    api.AddModifier = function(owner, preset, cfg)
        api.last_add = { owner = owner, preset = preset, cfg = cfg }
        if api.add_error then error(api.add_error) end
        return api.added
    end
    api.GetUnitModifiers = function()
        if api.get_error then error(api.get_error) end
        return api.list or { { id = 'entity' } }
    end
    api.RemoveModifier = function(entity)
        api.removed = api.removed + 1
        api.last_removed = entity
    end
    for key, value in pairs(over or {}) do api[key] = value end
    if over and over.no_enums then api.Enums = nil end
    return api
end

local function fake_es()
    local es = { memos = {}, effects = {} }
    function es:memo(name, fn)
        self.memos[name] = fn
        return 'active:' .. name
    end
    function es:effect(name, fn)
        self.effects[name] = fn
        return 'sink:' .. name
    end
    return es
end

local function fake_ls(character, active)
    local ls = { cleanups = {}, reactions = {} }
    function ls:d(sig)
        if type(sig) == 'string' and sig:find('active:', 1, true) then return active end
        return character
    end
    function ls:on_cleanup(fn) self.cleanups[#self.cleanups + 1] = fn end
    function ls:reaction(name, fn) self.reactions[name] = fn end
    return ls
end

local function fake_rs(snap)
    return { d = function() return snap end }
end

describe('ModifierLeaf.push_modifier', function()
    local opts = { presets = PRESETS }

    it('宿主、预设与时长任一不合法都不往下走', function()
        local api = make_api()
        assert.is_nil(select(1, ModifierLeaf.push_modifier(api, 'not-an-object', 'poison', 1, nil, opts)))
        local entity, err = ModifierLeaf.push_modifier(api, {}, 'nope', 1, nil, opts)
        assert.is_nil(entity)
        assert.are.equal('modifier-preset-missing:nope', err)
        local entity2, err2 = ModifierLeaf.push_modifier(api, {}, 'poison', 0, nil, opts)
        assert.is_nil(entity2)
        assert.are.equal('invalid-duration', err2)
        local entity3, err3 = ModifierLeaf.push_modifier(api, {}, 'poison', 0 / 0, nil, opts)
        assert.is_nil(entity3)
        assert.are.equal('invalid-duration', err3)
        assert.is_nil(api.last_add)
    end)

    it('官方包抛错或返回非成功态时回传错误串', function()
        local api = make_api({ add_error = 'add-boom' })
        local entity, err = ModifierLeaf.push_modifier(api, {}, 'poison', 2, nil, opts)
        assert.is_nil(entity)
        assert.is_truthy(err:find('add-boom', 1, true))
        local api2 = make_api({ added = 3 })
        local entity2, err2 = ModifierLeaf.push_modifier(api2, {}, 'poison', 2, nil, opts)
        assert.is_nil(entity2)
        assert.are.equal('3', err2)
    end)

    it('取实体失败时返回 modifier-instance-missing', function()
        local api = make_api({ get_error = 'get-boom' })
        local entity, err = ModifierLeaf.push_modifier(api, {}, 'poison', 2, nil, opts)
        assert.is_nil(entity)
        assert.are.equal('modifier-instance-missing', err)
        local api2 = make_api({ list = {} })
        local entity2, err2 = ModifierLeaf.push_modifier(api2, {}, 'poison', 2, nil, opts)
        assert.is_nil(entity2)
        assert.are.equal('modifier-instance-missing', err2)
    end)

    it('枚举、字符串与布尔三种成功口径都认，并下发 removeMode = 0', function()
        local api = make_api()
        local entity, err = ModifierLeaf.push_modifier(api, {}, 'poison', 2, { x = 1 }, opts)
        assert.are.equal('entity', entity.id)
        assert.is_nil(err)
        assert.are.equal('p:poison', api.last_add.preset)
        assert.are.equal(0, api.last_add.cfg.removeMode)
        assert.are.equal(2, api.last_add.cfg.duration)
        local str_api = make_api({ no_enums = true, added = 'Reobtained' })
        assert.is_not_nil(ModifierLeaf.push_modifier(str_api, {}, 'burn', 2, nil, opts))
        local bool_api = make_api({ no_enums = true, added = true })
        assert.is_not_nil(ModifierLeaf.push_modifier(bool_api, {}, 'burn', 2, nil, opts))
        local rejected = make_api({ no_enums = true, added = 'Rejected' })
        assert.is_nil(ModifierLeaf.push_modifier(rejected, {}, 'burn', 2, nil, opts))
    end)
end)

describe('ModifierLeaf.build_add_config', function()
    it('叠层上限决定叠层模式，缺失配置时退化为单层', function()
        local stacked = ModifierLeaf.build_add_config('poison', 3, nil)
        assert.are.equal(5, stacked.maxStackCount)
        assert.are.equal(2, stacked.stackCountMode)
        local single = ModifierLeaf.build_add_config('weak', 3, nil)
        assert.are.equal(1, single.maxStackCount)
        assert.are.equal(0, single.stackCountMode)
    end)

    it('角色对象的 Character 优先作为来源，非对象来源置空', function()
        local character = { kind = 'character' }
        local source = { Character = character }
        assert.are.equal(character, ModifierLeaf.build_add_config('poison', 3, source).source)
        local plain = { kind = 'plain' }
        assert.are.equal(plain, ModifierLeaf.build_add_config('poison', 3, plain).source)
        assert.is_nil(ModifierLeaf.build_add_config('poison', 3, 'not-an-object').source)
    end)
end)

describe('ModifierLeaf.mount_slot', function()
    local function tree_with(signals)
        return { states = { character = { Name = 'character' } }, modifier_signals = signals }
    end

    it('非法类型与缺信号时一律不挂点', function()
        local es = fake_es()
        ModifierLeaf.mount_slot(es, tree_with({ poison = {} }), 'nope', nil, { modifier_api = make_api() })
        ModifierLeaf.mount_slot(es, {}, 'poison', nil, { modifier_api = make_api() })
        ModifierLeaf.mount_slot(es, tree_with({}), 'poison', nil, { modifier_api = make_api() })
        assert.are.equal(0, count(es.memos))
        assert.are.equal(0, count(es.effects))
    end)

    it('信号齐备时登记活跃判定与投影效果', function()
        local es = fake_es()
        local api = make_api()
        local sig = { now = function() return { revision = 1, remaining = 3, duration = 3 } end }
        assert.is_not_nil(ModifierLeaf.mount_slot(es, tree_with({ poison = sig }), 'poison', nil,
            { modifier_api = api, presets = PRESETS }))
        assert.is_not_nil(es.memos['ModifierLeafActive:poison'])
        assert.is_not_nil(es.effects['Leaf:ModifierSink:poison'])
    end)

    it('活跃判定覆盖剩余时长、暂停与非表快照', function()
        local es = fake_es()
        ModifierLeaf.mount_slot(es, tree_with({ burn = {} }), 'burn', nil, { modifier_api = make_api() })
        local memo = es.memos['ModifierLeafActive:burn']
        assert.is_true(memo(fake_rs({ remaining = 1 })))
        assert.is_false(memo(fake_rs({ remaining = 1, paused = true })))
        assert.is_false(memo(fake_rs({ remaining = 0 })))
        assert.is_false(memo(fake_rs(nil)))
    end)

    it('投影效果：角色缺失、未激活与快照非法都不推实体', function()
        local api = make_api()
        local sig = { now = function() return { revision = 1, remaining = 2, duration = 3 } end }
        local es = fake_es()
        ModifierLeaf.mount_slot(es, tree_with({ poison = sig }), 'poison', nil,
            { modifier_api = api, presets = PRESETS })
        local sink = es.effects['Leaf:ModifierSink:poison']
        sink(fake_ls('not-an-object', true))
        sink(fake_ls({ Name = 'character' }, false))
        assert.is_nil(api.last_add)
    end)

    it('投影效果：推实体、清理与刷新反应协同', function()
        local api = make_api()
        local errors = {}
        local sig = { now = function() return { revision = 1, remaining = 2, duration = 3, source = { tag = 'src' } } end }
        local es = fake_es()
        ModifierLeaf.mount_slot(es, tree_with({ poison = sig }), 'poison', nil,
            { modifier_api = api, presets = PRESETS, on_error = function(msg) errors[#errors + 1] = msg end })
        local ls = fake_ls({ Name = 'character' }, true)
        es.effects['Leaf:ModifierSink:poison'](ls)
        assert.are.equal('p:poison', api.last_add.preset)
        assert.are.equal(2, api.last_add.cfg.duration)
        assert.are.equal(1, #ls.cleanups)
        local reaction = ls.reactions['SyncModifierSink:poison']

        reaction(fake_rs(nil))
        reaction(fake_rs({ revision = 2, paused = true }))
        reaction(fake_rs({ revision = 1 }))
        api.added = 9
        reaction(fake_rs({ revision = 2, remaining = 2, duration = 2 }))
        assert.are.equal(1, #errors)
        assert.is_truthy(errors[1]:find('RefreshModifier(poison)', 1, true))
        api.added = 1
        reaction(fake_rs({ revision = 3, remaining = 2, duration = 2 }))
        assert.are.equal(1, #errors)

        ls.cleanups[1]()
        assert.are.equal(1, api.removed)
        ls.cleanups[1]()
        assert.are.equal(1, api.removed)
    end)

    it('make_slot_mounter 与 mount 按 5 类效果铺开', function()
        local es = fake_es()
        local mount = ModifierLeaf.make_slot_mounter({ modifier_api = make_api(), presets = PRESETS })
        assert.is_nil(mount(es, tree_with({}), 'burn', nil))
        ModifierLeaf.mount(es, tree_with({}))
        assert.are.equal(0, count(es.effects))
    end)
end)

describe('ModifierLeaf.create_entity_store', function()
    local function make_store(api, over)
        local env = { now = 100, ticks = 0, errors = {} }
        local opts = {
            modifier_api = api,
            presets = PRESETS,
            now = function() return env.now end,
            on_dot_tick = function(target, kind, damage, source, stacks)
                env.ticks = env.ticks + 1
                env.last_tick = { target = target, kind = kind, damage = damage, source = source, stacks = stacks }
                if env.on_tick then env.on_tick() end
            end,
            on_error = function(msg) env.errors[#env.errors + 1] = msg end,
        }
        for key, value in pairs(over or {}) do opts[key] = value end
        env.store = ModifierLeaf.create_entity_store(opts)
        return env
    end

    local function carrier_target()
        local carrier = { receiver = { Name = 'receiver' }, dead = false }
        return carrier, { carrier = carrier }
    end

    it('缺 now 时钟直接报错', function()
        local ok, err = pcall(ModifierLeaf.create_entity_store, { modifier_api = make_api() })
        assert.is_false(ok)
        assert.is_truthy(tostring(err):find('now', 1, true))
    end)

    it('类型、宿主与时长非法时拒绝施加', function()
        local api = make_api()
        local env = make_store(api)
        local _, carrier = carrier_target()
        assert.are.equal('invalid-modifier-kind', select(2, env.store:apply(nil, carrier, 'nope')))
        assert.are.equal('no-effect-owner', select(2, env.store:apply(nil, 'not-an-object', 'poison')))
        assert.are.equal('invalid-duration', select(2, env.store:apply(nil, carrier, 'poison', 0)))
        assert.is_nil(api.last_add)
    end)

    it('施加、叠层与剩余时长按配置推进', function()
        local api = make_api()
        local env = make_store(api)
        local carrier, target = carrier_target()
        assert.is_true(env.store:apply({ tag = 'src' }, target, 'poison'))
        assert.are.equal(3, api.last_add.cfg.duration)
        assert.are.equal(3, env.store:get_remaining(target, 'poison'))
        assert.is_true(env.store:apply({ tag = 'src2' }, target, 'poison'))
        local record = env.store.store_env.records[carrier]
        assert.are.equal(2, record.effects.poison.stacks)
        assert.are.equal(0, env.store:get_remaining(target, 'burn'))
        assert.are.equal(0, env.store:get_remaining('not-an-object', 'poison'))
    end)

    it('DOT 按跳结算并在过期后摘除槽位', function()
        local api = make_api()
        local env = make_store(api)
        local _, target = carrier_target()
        assert.is_true(env.store:apply({ tag = 'src' }, target, 'poison'))
        env.now = 101
        env.store:step()
        assert.are.equal(1, env.ticks)
        assert.are.equal(1, env.last_tick.damage)
        assert.are.equal(1, env.last_tick.stacks)
        env.now = 105
        env.store:step(105)
        assert.are.equal(3, env.ticks)
        assert.is_nil(env.store.store_env.records[target.carrier])
    end)

    it('结算途中被清掉的槽位立即停止跳伤', function()
        local api = make_api()
        local env = make_store(api)
        local _, target = carrier_target()
        env.on_tick = function() env.store:clear(target, 'poison') end
        assert.is_true(env.store:apply(nil, target, 'poison'))
        env.now = 101
        env.store:step()
        assert.are.equal(1, env.ticks)
    end)

    it('载体死亡时整条记录清掉', function()
        local api = make_api()
        local env = make_store(api)
        local carrier, target = carrier_target()
        assert.is_true(env.store:apply(nil, target, 'burn'))
        carrier.dead = true
        env.store:step()
        assert.is_nil(env.store.store_env.records[carrier])
        assert.are.equal(1, api.removed)
    end)

    it('官方包推实体失败时报错并回收空记录', function()
        local api = make_api({ added = 9 })
        local env = make_store(api)
        local carrier, target = carrier_target()
        local ok, err = env.store:apply(nil, target, 'poison')
        assert.is_false(ok)
        assert.are.equal('9', err)
        assert.is_nil(env.store.store_env.records[carrier])
        assert.are.equal(1, #env.errors)
        assert.is_truthy(env.errors[1]:find('EntityAddModifier(poison)', 1, true))
    end)

    it('武器效果按 Kind 转调，非表效果直接拒绝', function()
        local api = make_api()
        local env = make_store(api)
        local _, target = carrier_target()
        assert.is_false(select(1, env.store:apply_weapon_effect(nil, target, 'burn')))
        assert.is_true(env.store:apply_weapon_effect(nil, target, { Kind = 'burn' }))
        assert.are.equal('p:burn', api.last_add.preset)
    end)

    it('移速倍率随控制、虚弱与霜冻叠加', function()
        local api = make_api()
        local env = make_store(api)
        local _, target = carrier_target()
        assert.are.equal(1, env.store:get_move_multiplier(target))
        assert.is_true(env.store:apply(nil, target, 'weak'))
        assert.are.equal(0.5, env.store:get_move_multiplier(target))
        assert.is_true(env.store:apply(nil, target, 'frost'))
        assert.is_true(math.abs(env.store:get_move_multiplier(target) - 0.35) < 1e-9)
        assert.is_false(env.store:is_controlled(target))
        assert.is_true(env.store:apply(nil, target, 'paralyze'))
        assert.is_true(env.store:is_controlled(target))
        assert.are.equal(0, env.store:get_move_multiplier(target))
    end)

    it('clear / clear_target / clear_by_source / clear_all 逐级回收', function()
        local api = make_api()
        local env = make_store(api)
        local carrier, target = carrier_target()
        local source = { tag = 'src' }
        assert.is_false(env.store:clear(target, 'poison'))
        assert.is_true(env.store:apply(source, target, 'poison'))
        assert.is_true(env.store:apply({ tag = 'other' }, target, 'burn'))
        env.store:clear_by_source(nil)
        env.store:clear_by_source(source)
        assert.is_nil(env.store.store_env.records[carrier].effects.poison)
        assert.is_not_nil(env.store.store_env.records[carrier].effects.burn)
        env.store:clear_target(target)
        assert.is_nil(env.store.store_env.records[carrier])
        assert.is_true(env.store:apply(source, target, 'frost'))
        env.store:clear_all()
        assert.is_nil(env.store.store_env.records[carrier])
    end)

    it('清理非对象目标与未知载体的调用是空操作', function()
        local api = make_api()
        local env = make_store(api)
        env.store:clear_target('not-an-object')
        env.store:clear_all()
        assert.is_nil(api.last_add)
        assert.are.equal(0, api.removed)
    end)
end)
