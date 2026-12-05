local ContentItems = require('common.cfg.items')
local DeepCopy = require('common.rules.deep_copy')
local GameCfg = require('common.rules.game_cfg')
local InventoryStack = require('common.rules.inventory_stack')

local PlayerDataMigration = {}

local ARRAY_MARKER_KEY = '__count'
local LEGACY_ZONE_ID_MAP = { fishPond1 = 'fishPond', shrimpPond = 'shrimpPond' }

PlayerDataMigration.legacy_zone_id_map = LEGACY_ZONE_ID_MAP
PlayerDataMigration.legacy_item_id_map = DeepCopy.copy(ContentItems.LegacyIdMap)

local function resolve_zone_id(id)
    return LEGACY_ZONE_ID_MAP[id] or id
end

local function integer(n, min, max)
    return type(n) == 'number' and n == n and n < math.huge
        and n == math.floor(n) and n >= min and n <= (max or math.maxinteger)
end

local function backpack_capacity(level)
    if level == #GameCfg.Items.UpgradePrices then return GameCfg.Items.MaxBackpackSlots end
    return GameCfg.Items.InitialBackpackSlots + level * GameCfg.Items.BackpackSlotsPerUpgrade
end

local function is_weapon(item_id)
    local definition = type(item_id) == 'string' and GameCfg.Items.Definitions[item_id] or nil
    return type(definition) == 'table' and (definition.Type == '近战武器' or definition.Type == '远程武器')
end

local function entry_cooked(entry)
    if type(entry) ~= 'table' then return nil end
    if entry.cooked ~= nil then return entry.cooked end
    return type(entry.saved) == 'table' and entry.saved.k or nil
end

local function defaults(zone)
    ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
    local held = { kind = nil, id = nil, slot = nil }
    return {
        inventory = { weapons = {}, magazines = {}, selection = { slot = nil, bait = nil,
            weapon = nil, held = held } },
        growth = { upgrades = {}, purchases = {}, potions = {} },
        survival = { health = GameCfg.Vitals.MaxHealth, hunger = GameCfg.Vitals.MaxHunger,
            weakRemaining = 0, dyingRemaining = 0, deadRemaining = 0, dying = false, dead = false },
        collection = { weights = {}, unlocked = {} }, quest = { step = 1, count = 0 },
        story = { read = {} }, travel = { arrived = {}, zone = resolve_zone_id(zone), safePoint = {} },
        lottery = { pity = 0 }, achievements = {}, recovery = {}, cooldowns = {},
        squad = { id = 0 },
    }
end

---@type fun(value: any, path: any, seen: any): any
local strip_array_meta

strip_array_meta = function(value, path, seen)
    if type(value) ~= 'table' then return value end
    seen = seen or {}
    if seen[value] then return value end
    seen[value] = true
    local out, declared, actual = {}, nil, 0
    for key, child in pairs(value) do
        if key == ARRAY_MARKER_KEY and integer(child, 0) then
            declared = child
        else
            if integer(key, 1) then actual = actual + 1 end
            out[key] = strip_array_meta(child, path and (path .. '.' .. tostring(key)) or nil, seen)
        end
    end
    seen[value] = nil
    if declared ~= nil and declared ~= actual then
        print('[PlayerData] 数组长度标记不一致，按实际条数继续', path or '?',
            '标记=' .. declared, '实际=' .. actual)
    end
    return out
end

---@type fun(value: any, seen: any, depth: any): boolean
local serializable

serializable = function(value, seen, depth)
    local kind = type(value)
    if kind == 'number' then return value == value and math.abs(value) < math.huge end
    if kind == 'string' then return #value <= 16384 end
    if kind == 'boolean' or kind == 'nil' then return true end
    if kind ~= 'table' or depth > 12 or seen[value] then return false end
    seen[value] = true
    local ok, count = true, 0
    for key, child in pairs(value) do
        count = count + 1
        if count > 4096 or (type(key) ~= 'string' and not integer(key, 1))
            or not serializable(child, seen, depth + 1) then
            ok = false
            break
        end
    end
    seen[value] = nil
    return ok
end

local function migrate_container(packed, max)
    if type(packed) ~= 'table' then return false, '库存缺失' end
    local seen, total = {}, 0
    for key, slot in pairs(packed) do
        total = total + 1
        if not integer(key, 1, max) or type(slot) ~= 'table' then return false, '库存结构损坏' end
        slot.id = PlayerDataMigration.legacy_item_id_map[slot.id] or slot.id
        if slot.n == nil then slot.n = 1 end
        local def = GameCfg.Items.Definitions[slot.id]
        local max_stack = InventoryStack.max_stack(slot.id)
        local bad_mult = slot.m ~= nil and (type(slot.m) ~= 'number' or slot.m < 1 or slot.m > 2)
        local bad_cooked = slot.k ~= nil and (type(slot.k) ~= 'number' or slot.k <= 0 or slot.k ~= slot.k or slot.k >= math.huge)
        local bad_stacked_meta = type(slot.n) == 'number' and slot.n > 1 and (slot.m ~= nil or slot.k ~= nil)
        if not def or def.Container == GameCfg.Items.ContainerId.Bait
            or not integer(slot.i, 1, max) or seen[slot.i] or not integer(slot.n, 1, max_stack)
            or bad_mult or bad_cooked or bad_stacked_meta then
            return false, '物品实例损坏'
        end
        seen[slot.i] = true
    end
    for index = 1, total do if packed[index] == nil then return false, '库存序列不连续' end end
    return true
end

local function migrate_base(saved)
    if not integer(saved.coin, 0) or not integer(saved.up, 0, #GameCfg.Items.UpgradePrices)
        or type(saved.zone) ~= 'string' or saved.zone == '' or type(saved.bait) ~= 'table' then
        return false, '基础字段损坏'
    end
    local out = {}
    for id, count in pairs(saved.bait) do
        local mapped = PlayerDataMigration.legacy_item_id_map[id] or id
        local def = GameCfg.Items.Definitions[mapped]
        if not def or def.Container ~= GameCfg.Items.ContainerId.Bait or not integer(count, 0) then
            return false, '鱼饵字段损坏'
        end
        out[mapped] = (out[mapped] or 0) + count
    end
    saved.bait = out
    return true
end

local function migrate_v2(saved)
    local meta, extra = saved.meta, saved.extra
    if type(meta) ~= 'table' or not integer(meta.epoch, 0) or not integer(meta.revision, 0)
        or not integer(meta.sequence, 0) or not integer(meta.floor, 0, meta.sequence)
        or type(meta.operations) ~= 'table' or #meta.operations > 64 or type(extra) ~= 'table' then
        return false, '持久身份损坏'
    end
    if extra.squad == nil then extra.squad = defaults(saved.zone).squad end
    for name in pairs(defaults(saved.zone)) do
        if type(extra[name]) ~= 'table' then return false, '扩展字段缺失 ' .. name end
    end
    if not integer(extra.squad.id, 0) then return false, '小队字段损坏' end
    if extra.squad.epoch ~= nil and type(extra.squad.epoch) ~= 'string' then return false, '小队纪元损坏' end
    if type(extra.inventory.selection) ~= 'table' or type(extra.travel.arrived) ~= 'table'
        or type(extra.travel.safePoint) ~= 'table' or type(extra.inventory.weapons) ~= 'table' then
        return false, '扩展字段损坏'
    end
    local held = extra.inventory.selection.held
    if type(held) ~= 'table' or held.kind ~= nil and held.kind ~= 'slot' and held.kind ~= 'weapon'
        or held.id ~= nil and type(held.id) ~= 'string'
        or held.slot ~= nil and not integer(held.slot, 1, GameCfg.Items.InitialItemBarSlots + saved.up) then
        return false, '手持状态损坏'
    end
    for item_id, count in pairs(extra.inventory.weapons) do
        local def = GameCfg.Items.Definitions[item_id]
        if not def or def.Type ~= '近战武器' and def.Type ~= '远程武器' or not integer(count, 1) then
            return false, '武器库存损坏'
        end
    end
    local growth = extra.growth
    if type(growth.upgrades) ~= 'table' or type(growth.purchases) ~= 'table' then
        return false, '成长字段损坏'
    end
    for kind, level in pairs(growth.upgrades) do
        local spec = GameCfg.Shop.UpgradeKinds[kind]
        if not spec or not integer(level, 0, spec.MaxLevel) then return false, '升级等级损坏' end
    end
    for key, count in pairs(growth.purchases) do
        if type(key) ~= 'string' or not integer(count, 0) then return false, '购买次数损坏' end
    end
    local last = meta.floor
    for _, op in ipairs(meta.operations) do
        if type(op) ~= 'table' or not integer(op.sequence, last + 1, meta.sequence)
            or type(op.id) ~= 'string' or type(op.kind) ~= 'string' or type(op.result) ~= 'table'
            or op.request_key ~= nil and type(op.request_key) ~= 'string' then
            return false, '操作日志损坏'
        end
        last = op.sequence
    end
    return true
end

function PlayerDataMigration.migrate(_, snapshot)
    if type(snapshot) ~= 'table' or (snapshot.v ~= 1 and snapshot.v ~= 2) or not serializable(snapshot, {}, 0) then
        return nil, '未知版本或不可序列化数据'
    end
    local saved = strip_array_meta(snapshot, 'save')
    local ok, reason = migrate_base(saved)
    if not ok then return nil, reason end
    local bar_capacity = GameCfg.Items.InitialItemBarSlots + saved.up
    for _, pair in ipairs({ { saved.bar, bar_capacity }, { saved.bp, backpack_capacity(saved.up) } }) do
        ok, reason = migrate_container(pair[1], pair[2])
        if not ok then return nil, reason end
    end
    if saved.v == 1 then
        saved.extra = defaults(saved.zone)
        saved.meta = { epoch = 0, revision = 0, sequence = 0, floor = 0, operations = {} }
    else
        ok, reason = migrate_v2(saved)
        if not ok then return nil, reason end
    end
    saved.v = 2
    return saved
end

function PlayerDataMigration.is_valid_save(self, snapshot)
    return self:migrate(snapshot) ~= nil
end

PlayerDataMigration.resolve_zone_id = resolve_zone_id
PlayerDataMigration.integer = integer
PlayerDataMigration.backpack_capacity = backpack_capacity
PlayerDataMigration.is_weapon = is_weapon
PlayerDataMigration.entry_cooked = entry_cooked
PlayerDataMigration.defaults = defaults
PlayerDataMigration.strip_array_meta = strip_array_meta

return PlayerDataMigration
