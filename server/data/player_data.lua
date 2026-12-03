local DeepCopy = require('common.deep_copy')
local GameCfg = require('common.game_cfg')
local InventoryStack = require('common.inventory_stack')
local Records = require('common.records')

---@class PlayerData
---@field zone_snapshot table?
local PlayerData = {}
PlayerData.__index = PlayerData

local function integer(n, min, max)
    return type(n) == 'number' and n == n and n < math.huge
        and n == math.floor(n) and n >= min and n <= (max or math.maxinteger)
end

local ARRAY_MARKER_KEY = '__count'

---@type fun(value: any, path: any, seen: any): any
local stripArrayMeta

stripArrayMeta = function(value, path, seen)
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
            out[key] = stripArrayMeta(child, path and (path .. '.' .. tostring(key)) or nil, seen)
        end
    end
    seen[value] = nil
    if declared ~= nil and declared ~= actual then
        print('[PlayerData] 数组长度标记不一致，按实际条数继续', path or '?',
            '标记=' .. declared, '实际=' .. actual)
    end
    return out
end
PlayerData.strip_array_meta = stripArrayMeta

local function finitePoint(point)
    return type(point) == 'table'
        and type(point.x) == 'number' and point.x == point.x and math.abs(point.x) < math.huge
        and type(point.y) == 'number' and point.y == point.y and math.abs(point.y) < math.huge
        and type(point.z) == 'number' and point.z == point.z and math.abs(point.z) < math.huge
end
local function insideBoundary(point, bounds)
    if not finitePoint(point) or type(bounds) ~= 'table' then return false end
    return point.x > bounds.MinX and point.x < bounds.MaxX
        and point.z > bounds.MinZ and point.z < bounds.MaxZ
end

function PlayerData:resolve_safe_point(zone_snapshot)
    local scene = GameCfg.zone_scene(GameCfg.resolve_zone_id(self.data.Zone), zone_snapshot or self.zone_snapshot)
    if not scene or not scene.Boundary or not finitePoint(scene.SafePoint) then return nil, false end
    local mark = self.extra.travel.safePoint
    if insideBoundary(mark, scene.Boundary) then
        return { x = mark.x, y = mark.y, z = mark.z }, false
    end
    local fallback = { x = scene.SafePoint.x, y = scene.SafePoint.y, z = scene.SafePoint.z }
    self.extra.travel.safePoint = fallback
    return fallback, true
end

function PlayerData:note_safe_point(zone_snapshot)
    if not self.inited then return end
    local snap = zone_snapshot or self.zone_snapshot
    local scene = GameCfg.zone_scene(GameCfg.resolve_zone_id(self.data.Zone), snap)
    if not scene or not scene.Boundary then return end
    self:resolve_safe_point(snap)
    local character = self.Player and self.Player.Character
    local position = character and character.Position
    if position and insideBoundary(position, scene.Boundary) then
        self.extra.travel.safePoint = { x = position.x, y = position.y, z = position.z }
    end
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
        story = { read = {} }, travel = { arrived = {}, zone = GameCfg.resolve_zone_id(zone), safePoint = {} },
        lottery = { pity = 0 }, achievements = {}, recovery = {}, cooldowns = {},
        party = { id = 0 },
    }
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

local function hasIndividualMult(itemId)
    if GameCfg.Fish[itemId] then return true end
    for _, fish in pairs(GameCfg.Fish) do
        for _, drop in ipairs(fish.Drops or {}) do
            if drop.ItemId == itemId then return true end
        end
    end
    return false
end

local function initial_grants(items, backpack)
    local bait = {}
    local debugCfg = GameCfg.Debug
    if not debugCfg or not debugCfg.Enabled then return bait end
    local ids = GameCfg.Items.ContainerId
    for _, grant in ipairs(debugCfg.InitialGrants or {}) do
        if grant.containerId == ids.ItemBar then
            local to_bar = #items < GameCfg.Items.InitialItemBarSlots
            local target = to_bar and items or backpack
            target[#target + 1] = {
                itemId = grant.itemId,
                count = grant.count,
                containerId = to_bar and ids.ItemBar or ids.Backpack,
            }
        elseif grant.containerId == ids.Bait then
            bait[grant.itemId] = (bait[grant.itemId] or 0) + grant.count
        end
    end
    return bait
end

function PlayerData.new(player, onItemBarChanged, opts)
    return setmetatable({
        Player = player,
        inited = false,
        on_item_bar_changed = onItemBarChanged,
        zone_snapshot = type(opts) == 'table' and opts.zone_snapshot or nil,
    }, PlayerData)
end

function PlayerData:init(waitForLoad)
    if not self.Player or self.inited then return end
    if waitForLoad then self.load_state = 'pending' return end
    self.load_state = 'ready'
    ---@type table[]
    local items = {}
    ---@type table[]
    local backpack = {}
    local bait = initial_grants(items, backpack)
    self.data = {
        FishCoin = 0,
        containers = { [GameCfg.Items.ContainerId.ItemBar] = items, [GameCfg.Items.ContainerId.Backpack] = backpack },
        upgrade_level = 0,
        Bait = bait,
        weapons = {},
        selected_slot = nil,
        selected_bait = nil,
        selected_weapon = nil,
        Progress = {},
        Zone = GameCfg.Ferry.HomeZone,
    }
    self.extra = defaults(self.data.Zone)
    self.save_meta = { epoch = 0, revision = 0, sequence = 0, floor = 0, operations = {} }
    self.inited = true
    self.revision = 0
    self:sync()
end

function PlayerData:complete_load(snapshot)
    if not self.Player then return false end
    if snapshot ~= nil and not self:is_valid_save(snapshot) then
        self.load_state = 'failed'
        return false
    end
    self:init()
    if snapshot then self:apply_save(snapshot) end
    self.load_state = 'ready'
    return true
end

local function backpack_capacity(level)
    if level == #GameCfg.Items.UpgradePrices then return GameCfg.Items.MaxBackpackSlots end
    return GameCfg.Items.InitialBackpackSlots + level * GameCfg.Items.BackpackSlotsPerUpgrade
end

local function migrate_container(packed, max)
    if type(packed) ~= 'table' then return false, '库存缺失' end
    local seen, total = {}, 0
    for key, slot in pairs(packed) do
        total = total + 1
        if not integer(key, 1, max) or type(slot) ~= 'table' then return false, '库存结构损坏' end
        slot.id = GameCfg.Items.LegacyIdMap[slot.id] or slot.id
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
        local mapped = GameCfg.Items.LegacyIdMap[id] or id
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
    if extra.party == nil then extra.party = defaults(saved.zone).party end
    for name in pairs(defaults(saved.zone)) do
        if type(extra[name]) ~= 'table' then return false, '扩展字段缺失 ' .. name end
    end
    if not integer(extra.party.id, 0) then return false, '队伍字段损坏' end
    if extra.party.epoch ~= nil and type(extra.party.epoch) ~= 'string' then return false, '队伍纪元损坏' end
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

function PlayerData.migrate(_, snapshot)
    if type(snapshot) ~= 'table' or (snapshot.v ~= 1 and snapshot.v ~= 2) or not serializable(snapshot, {}, 0) then
        return nil, '未知版本或不可序列化数据'
    end
    local saved = stripArrayMeta(snapshot, 'save')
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

function PlayerData:is_valid_save(snapshot)
    return self:migrate(snapshot) ~= nil
end

function PlayerData:serialize()
    if not self.inited then return nil end
    self:note_safe_point()
    local function pack(containerId)
        local out = {}
        for index, entry in pairs(self.data.containers[containerId]) do
            if entry and entry.count > 0 then
                local slot = DeepCopy.copy(entry.saved or {})
                local cooked = entry.cooked ~= nil and entry.cooked or slot.k
                slot.i, slot.id, slot.n, slot.m, slot.k = index, entry.itemId, entry.count, entry.mult, cooked
                out[#out + 1] = slot
            end
        end
        table.sort(out, function(a, b) return a.i < b.i end)
        return out
    end
    local bait = {}
    for itemId, count in pairs(self.data.Bait) do bait[itemId] = count end
    self.extra.inventory.selection.slot = self.data.selected_slot
    self.extra.inventory.selection.bait = self.data.selected_bait
    self.extra.inventory.selection.weapon = self.data.selected_weapon
    self.extra.inventory.weapons = DeepCopy.copy(self.data.weapons)
    self.extra.travel.zone = GameCfg.resolve_zone_id(self.data.Zone)
    return {
        v = 2,
        extra = DeepCopy.copy(self.extra),
        meta = DeepCopy.copy(self.save_meta),
        coin = self.data.FishCoin,
        bar = pack(GameCfg.Items.ContainerId.ItemBar),
        bp = pack(GameCfg.Items.ContainerId.Backpack),
        bait = bait,
        up = self.data.upgrade_level,
        zone = self.data.Zone,
    }
end

function PlayerData:apply_save(snapshot)
    if not self.inited then return false end
    local saved, reason = self:migrate(snapshot)
    if not saved then
        print('[PlayerData] 拒绝存档', self.Player and self.Player.UserId, reason)
        return false
    end
    local function unpack(packed, containerId)
        local items = {}
        for _, slot in ipairs(packed) do
            items[slot.i] = { itemId = slot.id, count = slot.n or 1, mult = slot.m, cooked = slot.k,
                containerId = containerId, saved = DeepCopy.copy(slot) }
        end
        return items
    end
    self.data.FishCoin = saved.coin
    self.data.upgrade_level, self.data.Zone = saved.up, saved.zone
    self.data.Bait = saved.bait
    self.data.containers = {
        [GameCfg.Items.ContainerId.ItemBar] = unpack(saved.bar, GameCfg.Items.ContainerId.ItemBar),
        [GameCfg.Items.ContainerId.Backpack] = unpack(saved.bp, GameCfg.Items.ContainerId.Backpack),
    }
    self.extra, self.save_meta = saved.extra, saved.meta
    self.data.selected_slot = self.extra.inventory.selection.slot
    self.data.selected_bait = self.extra.inventory.selection.bait
    self.data.selected_weapon = self.extra.inventory.selection.weapon
    self.data.weapons = DeepCopy.copy(self.extra.inventory.weapons)
    ---@type { slot: integer, itemId: string, mult: number?, cooked: number? }?
    self._held_slot_meta = nil
    self:sanitize_held()
    self.revision = (self.revision or 0) + 1
    self:sync()
    return true
end

function PlayerData:item_bar_capacity()
    return GameCfg.Items.InitialItemBarSlots + self.data.upgrade_level
end

function PlayerData:backpack_capacity()
    return backpack_capacity(self.data.upgrade_level)
end

local function apply_slot_edit(self, containers, key, edit, level, seen)
    if type(key) ~= 'number' or not integer(key, 1, 100) or type(edit) ~= 'table' then
        return false, '格位操作无效'
    end
    local ids, id = GameCfg.Items.ContainerId, edit.container
    local max, old_max
    if id == ids.ItemBar then max, old_max = GameCfg.Items.InitialItemBarSlots + level, self:item_bar_capacity()
    elseif id == ids.Backpack then max, old_max = backpack_capacity(level), self:backpack_capacity() end
    local limit = max and (edit.clear == true and math.max(max, old_max) or max)
    if not max or not integer(edit.index, 1, limit) then return false, '格号无效' end
    local unique = id .. ':' .. edit.index
    if seen[unique] then return false, '格号重复' end
    seen[unique] = true
    if edit.clear == true and edit.itemId == nil and edit.count == nil and edit.mult == nil then
        containers[id][edit.index] = nil
        return true
    end
    local def = type(edit.itemId) == 'string' and GameCfg.Items.Definitions[edit.itemId]
    local max_stack = InventoryStack.max_stack(edit.itemId)
    if edit.clear ~= nil or not def or def.Container == ids.Bait or not integer(edit.count, 1, max_stack) then
        return false, '格位物品或件数无效'
    end
    local mult = edit.mult
    if mult ~= nil and (type(mult) ~= 'number' or mult < 1 or mult > 2
        or math.abs(mult * 100 - math.floor(mult * 100 + 0.5)) > 1e-7 or not hasIndividualMult(edit.itemId)) then
        return false, '个体倍率无效'
    end
    if edit.count > 1 and mult ~= nil then return false, '格位物品或件数无效' end
    containers[id][edit.index] = { itemId = edit.itemId, count = edit.count, containerId = id, mult = mult }
    return true
end

function PlayerData:apply_gm_patch(patch)
    if not self.inited or type(patch) ~= 'table' then return false, '状态尚未就绪' end
    local coin = patch.coin == nil and self.data.FishCoin or patch.coin
    local level = patch.upgrade_level == nil and self.data.upgrade_level or patch.upgrade_level
    if not integer(coin, 0, math.maxinteger) or not integer(level, 0, #GameCfg.Items.UpgradePrices) then
        return false, '金币或扩容等级无效'
    end
    if patch.slots ~= nil and type(patch.slots) ~= 'table' then return false, '格位操作无效' end
    local ids, containers = GameCfg.Items.ContainerId, {}
    for _, id in ipairs({ ids.ItemBar, ids.Backpack }) do
        local clone = {}
        for index, entry in pairs(self.data.containers[id]) do clone[index] = entry end
        containers[id] = clone
    end
    local seen = {}
    for key, edit in pairs(patch.slots or {}) do
        local ok, reason = apply_slot_edit(self, containers, key, edit, level, seen)
        if not ok then return false, reason end
    end
    for _, pair in ipairs({ { ids.ItemBar, GameCfg.Items.InitialItemBarSlots + level }, { ids.Backpack, backpack_capacity(level) } }) do
        for index, entry in pairs(containers[pair[1]]) do
            if entry and (type(index) ~= 'number' or index > pair[2]) then return false, '缩容将挤掉已有物品' end
        end
    end
    self:change_coin(coin - self.data.FishCoin, function(data)
        data.upgrade_level = level
        data.containers = containers
    end, 'gm-state')
    return true
end

local function copySlots(items, capacity)
    local slots = {}
    for index = 1, capacity do
        local entry = items[index]
        if entry and (entry.count == nil or entry.count > 0) then
            slots[index] = { itemId = entry.itemId, count = entry.count or 1,
                containerId = entry.containerId, mult = entry.mult, cooked = entry.cooked }
        end
    end
    return slots
end

function PlayerData:get_item_bar_snapshot()
    if not self.inited then return nil end
    local bait = {}
    for itemId, count in pairs(self.data.Bait) do
        bait[itemId] = count
    end
    local bosses = {}
    for itemId in pairs(GameCfg.Casting.BossBait or {}) do bosses[#bosses + 1] = itemId end
    table.sort(bosses)
    for _, itemId in ipairs(bosses) do
        local count = self:item_bar_item_count(itemId)
        if count >= 1 then bait[itemId] = count end
    end
    return {
        slots = copySlots(self.data.containers[GameCfg.Items.ContainerId.ItemBar], self:item_bar_capacity()),
        slotCount = self:item_bar_capacity(),
        backpack = copySlots(self.data.containers[GameCfg.Items.ContainerId.Backpack], self:backpack_capacity()),
        backpackCount = self:backpack_capacity(),
        upgrade_level = self.data.upgrade_level,
        bait = bait,
        coin = self.data.FishCoin,
        selectedSlot = self.data.selected_slot,
        selectedBait = self.data.selected_bait,
        weapons = DeepCopy.copy(self.data.weapons),
        selectedWeapon = self.data.selected_weapon,
        held = DeepCopy.copy(self.extra.inventory.selection.held),
    }
end

local function valid_slot(self, index, capacity)
    return self.inited and integer(index, 1, capacity)
end

local function entry_cooked(entry)
    if type(entry) ~= 'table' then return nil end
    if entry.cooked ~= nil then return entry.cooked end
    return type(entry.saved) == 'table' and entry.saved.k or nil
end

local function clear_held_state(self)
    ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
    local held = self.extra.inventory.selection.held
    held.kind, held.id, held.slot = nil, nil, nil
    self._held_slot_meta = nil
end

local function set_held_slot_state(self, index, entry)
    ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
    local held = self.extra.inventory.selection.held
    held.kind, held.id, held.slot = 'slot', entry.itemId, index
    self._held_slot_meta = {
        slot = index,
        itemId = entry.itemId,
        mult = entry.mult,
        cooked = entry_cooked(entry),
    }
end

local function isWeapon(itemId)
    local definition = type(itemId) == 'string' and GameCfg.Items.Definitions[itemId] or nil
    return type(definition) == 'table' and (definition.Type == '近战武器' or definition.Type == '远程武器')
end

function PlayerData:select_slot(index)
    if not valid_slot(self, index, self:item_bar_capacity()) then return false end
    local entry = self.data.containers[GameCfg.Items.ContainerId.ItemBar][index]
    ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
    local held = self.extra.inventory.selection.held
    local held_conflict = held.kind ~= 'slot' or held.slot ~= index
    local should_select = (held_conflict or self.data.selected_slot ~= index) and entry and (entry.count or 0) > 0
    if should_select then
        -- 选中即手持：同步选中槽位与手持状态，并与武器装备互斥
        self.data.selected_slot = index
        self.data.selected_weapon = nil
        set_held_slot_state(self, index, entry)
    else
        self.data.selected_slot = nil
        if held.kind == 'weapon' then
            self.data.selected_weapon = nil
        end
        clear_held_state(self)
    end
    return true
end

function PlayerData:hold_slot(index)
    if not valid_slot(self, index, self:item_bar_capacity()) then return false end
    local held = self.extra.inventory.selection.held
    if held.kind == 'slot' and held.slot == index then
        clear_held_state(self)
        return true
    end
    local entry = self.data.containers[GameCfg.Items.ContainerId.ItemBar][index]
    if not entry or (entry.count or 0) <= 0 then return false end
    set_held_slot_state(self, index, entry)
    return true
end

function PlayerData:sanitize_held()
    ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
    local held = self.extra.inventory.selection.held
    local item_bar_id = GameCfg.Items.ContainerId.ItemBar
    if self.data.selected_weapon ~= nil and self:weapon_count(self.data.selected_weapon) < 1 then
        self.data.selected_weapon = nil
    end
    if held.kind == 'slot' then
        local slot_index = type(held.slot) == 'number' and held.slot or nil
        local slot_valid = slot_index ~= nil and integer(slot_index, 1, self:item_bar_capacity())
        local entry = (slot_valid and slot_index ~= nil) and self.data.containers[item_bar_id][slot_index] or nil
        local item_id = entry and type(entry.itemId) == 'string' and entry.itemId or nil
        local wrong_container = entry and entry.containerId ~= nil and entry.containerId ~= item_bar_id
        ---@type { slot: integer, itemId: string, mult: number?, cooked: number? }?
        local meta = self._held_slot_meta
        local meta_mismatch = meta ~= nil and meta.slot == slot_index
            and (entry == nil or item_id ~= meta.itemId or entry.mult ~= meta.mult or entry_cooked(entry) ~= meta.cooked)
        if not entry or item_id == nil or (entry.count or 0) <= 0 or item_id ~= held.id
            or wrong_container or meta_mismatch then
            clear_held_state(self)
        elseif slot_index ~= nil then
            self._held_slot_meta = {
                slot = slot_index,
                itemId = item_id,
                mult = entry.mult,
                cooked = entry_cooked(entry),
            }
        end
    elseif held.kind == 'weapon' then
        if type(held.id) ~= 'string' or not isWeapon(held.id) or self:weapon_count(held.id) < 1 or held.slot ~= nil then
            clear_held_state(self)
        else
            self._held_slot_meta = nil
        end
    elseif held.kind ~= nil then
        clear_held_state(self)
    else
        self._held_slot_meta = nil
    end
end

function PlayerData:shop_upgrade_level(kind)
    if kind == 'backpack' then
        return self.inited and self.data.upgrade_level or 0
    end
    if not self.inited then return 0 end
    local level = self.extra.growth.upgrades[kind]
    return integer(level, 0) and level or 0
end

function PlayerData:purchase_count(number)
    if not self.inited or not integer(number, 1) then return 0 end
    return self.extra.growth.purchases[tostring(number)] or 0
end

function PlayerData:note_purchase(number, count)
    local amount = count == nil and 1 or count
    if not self.inited or not integer(number, 1) or not integer(amount, 1) then return false end
    local key = tostring(number)
    self.extra.growth.purchases[key] = (self.extra.growth.purchases[key] or 0) + amount
    return true
end

function PlayerData:can_shop_upgrade(upgrade)
    if type(upgrade) ~= 'table' or type(upgrade.kind) ~= 'string' then return false, 'bad' end
    local spec = GameCfg.Shop.UpgradeKinds[upgrade.kind]
    if not spec or not integer(upgrade.level, 1, spec.MaxLevel) then return false, 'bad' end
    local current = self:shop_upgrade_level(upgrade.kind)
    if current >= spec.MaxLevel then return false, 'max' end
    if upgrade.level ~= current + 1 then return false, 'level' end
    return true
end

function PlayerData:apply_shop_upgrade(upgrade)
    local ok = self:can_shop_upgrade(upgrade)
    if not ok then return false end
    if upgrade.kind == 'backpack' then
        self.data.upgrade_level = upgrade.level
    else
        self.extra.growth.upgrades[upgrade.kind] = upgrade.level
    end
    return true
end

function PlayerData:weapon_damage_scale(kind)
    if not self.inited then return 1 end
    return GameCfg.Shop.damage_scale(kind, self:shop_upgrade_level(kind)) or 1
end

function PlayerData:magazine_size(base)
    if not self.inited or type(base) ~= 'number' then return base end
    return GameCfg.Shop.magazine_size(base, self:shop_upgrade_level('magazine'))
end

function PlayerData:grant_weapon(itemId, count)
    if not self.inited or not isWeapon(itemId)
        or not integer(count, 1) then return false end
    self:update_data(function(data)
        data.weapons[itemId] = (data.weapons[itemId] or 0) + count
    end, true)
    return true
end

function PlayerData:weapon_count(itemId)
    return self.inited and self.data.weapons[itemId] or 0
end

function PlayerData:potion_count(itemId)
    return self.inited and self.extra.growth.potions[itemId] or 0
end

function PlayerData:consume_weapon(itemId, count)
    if not self.inited or not integer(count, 1) or self:weapon_count(itemId) < count then return false end
    self:update_data(function(data)
        data.weapons[itemId] = data.weapons[itemId] - count
        if data.weapons[itemId] == 0 then data.weapons[itemId] = nil end
        if data.selected_weapon == itemId and data.weapons[itemId] == nil then data.selected_weapon = nil end
    end, true)
    return true
end

function PlayerData:select_weapon(itemId)
    if not self.inited then return false end
    if itemId == nil then
        self.data.selected_weapon = nil
        self:publish_item_bar()
        return true
    end
    if not isWeapon(itemId) or self:weapon_count(itemId) < 1 then return false end
    self.data.selected_weapon = self.data.selected_weapon ~= itemId and itemId or nil
    self:publish_item_bar()
    return true
end

function PlayerData:unequip_weapon()
    if not self.inited then return false end
    self:update_data(function(data)
        data.selected_weapon = nil
        local held = self.extra.inventory.selection.held
        if held.kind == 'weapon' then
            clear_held_state(self)
        end
    end, true)
    return true
end

function PlayerData:equip_weapon(itemId)
    if not self.inited then return false end
    if itemId == nil or itemId == '' then
        return self:unequip_weapon()
    end
    if not isWeapon(itemId) or self:weapon_count(itemId) < 1 then return false end
    self:update_data(function(data)
        data.selected_weapon = itemId
        data.selected_slot = nil
        local held = self.extra.inventory.selection.held
        held.kind, held.id, held.slot = 'weapon', itemId, nil
        self._held_slot_meta = nil
    end, true)
    return true
end

function PlayerData:hold_weapon(itemId)
    if not self.inited then return false end
    local held = self.extra.inventory.selection.held
    if held.kind == 'weapon' and held.id == itemId then
        clear_held_state(self)
        if self.data.selected_weapon == itemId then
            self.data.selected_weapon = nil
        end
        return true
    end
    if not isWeapon(itemId) or self:weapon_count(itemId) < 1 then return false end
    self.data.selected_weapon = itemId
    self.data.selected_slot = nil
    held.kind, held.id, held.slot = 'weapon', itemId, nil
    self._held_slot_meta = nil
    return true
end

function PlayerData:restore_slot(index)
    if not self.inited or type(index) ~= 'number' then return false end
    local entry = self.data.containers[GameCfg.Items.ContainerId.ItemBar][index]
    if not entry or entry.count < 1 or entry.itemId ~= GameCfg.Items.Id.StarterRod then return false end
    self.data.selected_slot = index
    self.data.selected_weapon = nil
    set_held_slot_state(self, index, entry)
    return true
end

local function hasBait(data, itemId)
    local count = data.Bait[itemId]
    return type(count) == 'number' and count >= 1
end

function PlayerData:set_zone(zone)
    if not self.inited or type(zone) ~= 'string' or zone == '' then return false end
    self:update_data(function(data) data.Zone = zone end, false)
    return true
end

function PlayerData:item_bar_item_count(itemId)
    if not self.inited then return 0 end
    local total = 0
    for _, entry in pairs(self.data.containers[GameCfg.Items.ContainerId.ItemBar]) do
        if entry.itemId == itemId and entry.count > 0 then total = total + entry.count end
    end
    return total
end

function PlayerData:item_count(itemId)
    if not self.inited then return 0 end
    local total = 0
    for _, container in pairs(self.data.containers) do
        for _, entry in pairs(container) do
            if entry.itemId == itemId and entry.count > 0 then total = total + entry.count end
        end
    end
    return total
end

local function decrement_entry(items, index, amount)
    local entry = items[index]
    if not entry then return false end
    local current = entry.count or 1
    if current < amount then return false end
    if current > amount then
        entry.count = current - amount
    else
        items[index] = nil
    end
    return true
end

function PlayerData:consume_item_bar_item(itemId)
    if not self.inited then return false end
    local items = self.data.containers[GameCfg.Items.ContainerId.ItemBar]
    for index = 1, self:item_bar_capacity() do
        local entry = items[index]
        if entry and entry.itemId == itemId and (entry.count or 1) > 0 then
            self:update_data(function()
                decrement_entry(items, index, 1)
            end, true)
            return true
        end
    end
    return false
end

function PlayerData:consume_item(itemId)
    if not self.inited then return false end
    for _, container in ipairs({
        { GameCfg.Items.ContainerId.ItemBar, self:item_bar_capacity() },
        { GameCfg.Items.ContainerId.Backpack, self:backpack_capacity() },
    }) do
        ---@type table<integer, any>
        local items = self.data.containers[container[1]]
        for index = 1, container[2] do
            local entry = items[index]
            if entry and entry.itemId == itemId and (entry.count or 1) > 0 then
                self:update_data(function()
                    decrement_entry(items, index, 1)
                end, true)
                return true
            end
        end
    end
    return false
end

function PlayerData:has_bait(itemId)
    if not self.inited or type(itemId) ~= 'string' then return false end
    if hasBait(self.data, itemId) then return true end
    local bossBait = GameCfg.Casting.BossBait
    return bossBait ~= nil and bossBait[itemId] ~= nil and self:item_bar_item_count(itemId) >= 1
end

function PlayerData:select_bait(itemId)
    if not self.inited then return false end
    if itemId == nil then
        self.data.selected_bait = nil
        return true
    end
    if type(itemId) ~= 'string' or not self:has_bait(itemId) then return false end
    self.data.selected_bait = itemId
    return true
end

function PlayerData:eat_bait(itemId)
    if not self.inited or type(itemId) ~= 'string' or not hasBait(self.data, itemId) then return false end
    self:update_data(function(data)
        data.Bait[itemId] = data.Bait[itemId] - 1
    end, true)
    return true
end

function PlayerData:eat_slot(index)
    if not self.inited or type(index) ~= 'number' or index ~= self.data.selected_slot then return nil end
    local items = self.data.containers[GameCfg.Items.ContainerId.ItemBar]
    local entry = items[index]
    local definition = entry and (entry.count or 1) > 0 and GameCfg.Items.Definitions[entry.itemId]
    if not entry or not definition or type(definition.EatPercent) ~= 'number' then return nil end
    local item_id = entry.itemId
    self:update_data(function(data)
        decrement_entry(data.containers[GameCfg.Items.ContainerId.ItemBar], index, 1)
    end, true)
    return item_id
end

function PlayerData:consume_selected_bait()
    if not self.inited then return false, nil end
    local itemId = self.data.selected_bait
    if not itemId then return true, nil end
    local bossBait = GameCfg.Casting.BossBait
    if bossBait and bossBait[itemId] then
        if self:consume_item_bar_item(itemId) then return true, itemId end
        self.data.selected_bait = nil
        self:publish_item_bar()
        return false, nil
    end
    if not hasBait(self.data, itemId) then
        self.data.selected_bait = nil
        self:publish_item_bar()
        return false, nil
    end
    self:update_data(function(data)
        data.Bait[itemId] = data.Bait[itemId] - 1
    end, true)
    return true, itemId
end

local function container_pairs(self)
    return {
        { GameCfg.Items.ContainerId.ItemBar, self:item_bar_capacity() },
        { GameCfg.Items.ContainerId.Backpack, self:backpack_capacity() },
    }
end

local function available_capacity(self, itemId, stackable, max_stack)
    ---@type number
    local total = 0
    for _, container in ipairs(container_pairs(self)) do
        local items = self.data.containers[container[1]]
        for index = 1, container[2] do
            local entry = items[index]
            if not entry or (entry.count or 0) <= 0 then
                total = total + (stackable and max_stack or 1)
            elseif stackable and entry.itemId == itemId and InventoryStack.is_stackable(itemId, entry) then
                local space = max_stack - (entry.count or 1)
                if space > 0 then total = total + space end
            end
        end
    end
    return total
end

function PlayerData:add_item(itemId, mult, cooked, count)
    if not self.inited or type(itemId) ~= 'string' then return false end
    local amount = count == nil and 1 or count
    if not integer(amount, 1) then return false end
    local stackable = mult == nil and cooked == nil and InventoryStack.is_stackable(itemId)
    local max_stack = stackable and InventoryStack.max_stack(itemId) or 1
    if available_capacity(self, itemId, stackable, max_stack) < amount then return false end
    self:update_data(function()
        ---@type number
        local remaining = amount
        local pairs_list = container_pairs(self)
        if stackable then
            for _, container in ipairs(pairs_list) do
                if remaining <= 0 then break end
                local items = self.data.containers[container[1]]
                for index = 1, container[2] do
                    if remaining <= 0 then break end
                    local entry = items[index]
                    if entry and (entry.count or 0) > 0 and entry.itemId == itemId
                        and InventoryStack.is_stackable(itemId, entry) then
                        local space = max_stack - (entry.count or 1)
                        if space > 0 then
                            local add = math.min(space, remaining)
                            entry.count = (entry.count or 1) + add
                            remaining = remaining - add
                        end
                    end
                end
            end
        end
        for _, container in ipairs(pairs_list) do
            if remaining <= 0 then break end
            local items = self.data.containers[container[1]]
            for index = 1, container[2] do
                if remaining <= 0 then break end
                local entry = items[index]
                if not entry or (entry.count or 0) <= 0 then
                    local chunk = stackable and math.min(max_stack, remaining) or 1
                    items[index] = {
                        itemId = itemId,
                        count = chunk,
                        containerId = container[1],
                        mult = mult,
                        cooked = cooked,
                        saved = cooked and { k = cooked } or nil,
                    }
                    remaining = remaining - chunk
                end
            end
        end
    end, true)
    return true
end

function PlayerData:add_bait(itemId, count)
    local definition = type(itemId) == 'string' and GameCfg.Items.Definitions[itemId]
    if not self.inited or not definition or definition.Container ~= GameCfg.Items.ContainerId.Bait
        or type(count) ~= 'number' or count < 1 or count ~= math.floor(count) then return false end
    self:update_data(function(data)
        data.Bait[itemId] = (data.Bait[itemId] or 0) + count
    end, true)
    return true
end

function PlayerData:can_grant(itemId, count)
    local definition = type(itemId) == 'string' and GameCfg.Items.Definitions[itemId]
    if not self.inited or type(definition) ~= 'table' or not integer(count, 1) then return false, 'bad' end
    if definition.Container == GameCfg.Items.ContainerId.Bait or isWeapon(itemId) then return true end
    local stackable = InventoryStack.is_stackable(itemId)
    local max_stack = stackable and InventoryStack.max_stack(itemId) or 1
    if available_capacity(self, itemId, stackable, max_stack) < count then return false, 'full' end
    return true
end

function PlayerData:grant_item(itemId, count)
    if isWeapon(itemId) then return self:grant_weapon(itemId, count) end
    local ok, reason = self:can_grant(itemId, count)
    if not ok then return false, reason end
    if GameCfg.Items.Definitions[itemId].Container == GameCfg.Items.ContainerId.Bait then
        return self:add_bait(itemId, count)
    end
    if InventoryStack.is_stackable(itemId) then
        return self:add_item(itemId, nil, nil, count)
    end
    for _ = 1, count do self:add_item(itemId) end
    return true
end

function PlayerData:change_coin(delta, apply, reason)
    if not self.inited then return false end
    local balance = self.data.FishCoin + delta
    if balance < 0 then
        print('[PlayerData] 金币不足', self.Player and self.Player.UserId, reason, delta, 'FishCoin=' .. tostring(self.data.FishCoin))
        return false
    end
    self:update_data(function(data)
        if apply then apply(data) end
        data.FishCoin = balance
    end, true)
    print('[PlayerData] 金币' .. (delta >= 0 and '收入' or '支出'), self.Player and self.Player.UserId, reason,
        (delta >= 0 and '+' or '') .. tostring(delta), 'FishCoin=' .. tostring(balance))
    return true
end

function PlayerData:add_coin(amount, apply, reason)
    if not integer(amount, 1) then return false end
    return self:change_coin(amount, apply, reason)
end

function PlayerData:spend_coin(amount, apply, reason)
    if not integer(amount, 1) then return false end
    return self:change_coin(-amount, apply, reason)
end

function PlayerData:exchange_slot(slot, product)
    local items = self.inited and self.data.containers[GameCfg.Items.ContainerId.ItemBar]
    local kept = (type(slot) == 'number' and items) and items[slot] or nil
    if type(kept) ~= 'table' or kept.count <= 0 or type(product) ~= 'string' then return false, 'bad' end
    if not self:can_grant(product, 1) then return false, 'full' end
    self:update_data(function(d)
        d.containers[GameCfg.Items.ContainerId.ItemBar][slot] = nil
    end, false)
    if not self:add_item(product) then
        self:update_data(function(d)
            d.containers[GameCfg.Items.ContainerId.ItemBar][slot] = kept
        end, true)
        print('[PlayerData] 兑换发放失败，已退回原物品', self.Player and self.Player.UserId, kept.itemId, product)
        return false, 'full'
    end
    return true
end

local function current_capacity(self, id)
    local ids = GameCfg.Items.ContainerId
    if id == ids.ItemBar then return self:item_bar_capacity() end
    if id == ids.Backpack then return self:backpack_capacity() end
    return nil
end

function PlayerData:move_slot(from, index, target, slot)
    if not self.inited then return false end
    local ids = GameCfg.Items.ContainerId
    local source_max, target_max = current_capacity(self, from), current_capacity(self, target)
    if not source_max or not target_max or not integer(index, 1, source_max)
        or not integer(slot, 1, target_max) or (from == target and index == slot) then
        return false
    end
    local source, destination = self.data.containers[from], self.data.containers[target]
    if not source[index] then return false end
    self:update_data(function()
        source[index], destination[slot] = destination[slot], source[index]
        if source[index] then source[index].containerId = from end
        destination[slot].containerId = target
        local selected = self.data.selected_slot
        if selected ~= nil and ((from == ids.ItemBar and selected == index) or (target == ids.ItemBar and selected == slot)) then
            self.data.selected_slot = nil
        end
        local held = self.extra.inventory.selection.held
        if held.kind == 'slot' and ((from == ids.ItemBar and held.slot == index) or (target == ids.ItemBar and held.slot == slot)) then
            clear_held_state(self)
        end
    end, true)
    return true
end

function PlayerData:move_to_item_bar(index, target_slot, swap_if_full)
    if not valid_slot(self, index, self:backpack_capacity()) then return false end
    local ids = GameCfg.Items.ContainerId
    local backpack = self.data.containers[ids.Backpack]
    local entry = backpack[index]
    if not entry or (entry.count or 1) <= 0 then return false end
    local bar = self.data.containers[ids.ItemBar]
    local cap = self:item_bar_capacity()
    if target_slot ~= nil and integer(target_slot, 1, cap) then
        local target_entry = bar[target_slot]
        if not target_entry or (target_entry.count or 0) <= 0 then
            self:update_data(function()
                backpack[index] = nil
                bar[target_slot] = entry
                entry.containerId = ids.ItemBar
            end, true)
            return true, { slot = target_slot, swapped = false }
        end
    end
    for slot = 1, cap do
        if not bar[slot] or (bar[slot].count or 0) <= 0 then
            self:update_data(function()
                backpack[index] = nil
                bar[slot] = entry
                entry.containerId = ids.ItemBar
            end, true)
            return true, { slot = slot, swapped = false }
        end
    end
    if swap_if_full ~= true then
        return false
    end
    local dest = target_slot
    if dest == nil then
        local held = self.extra.inventory.selection.held
        if held.kind == 'slot' and integer(held.slot, 1, cap) then
            dest = held.slot
        elseif integer(self.data.selected_slot, 1, cap) then
            dest = self.data.selected_slot
        else
            dest = 1
        end
    end
    if not integer(dest, 1, cap) then return false end
    self:update_data(function()
        local displaced = bar[dest]
        bar[dest] = entry
        entry.containerId = ids.ItemBar
        backpack[index] = displaced
        if displaced then displaced.containerId = ids.Backpack end
        if self.data.selected_slot == dest then
            self.data.selected_slot = nil
        end
        local held = self.extra.inventory.selection.held
        if held.kind == 'slot' and held.slot == dest then
            clear_held_state(self)
        end
    end, true)
    return true, { slot = dest, swapped = true }
end

function PlayerData:split_stack(from_container, slot, count, target_container, target_slot)
    if not self.inited then return false, 'not-ready' end
    local ids = GameCfg.Items.ContainerId
    local from_id = InventoryStack.normalize_container_id(from_container)
    local from_cap = from_id and current_capacity(self, from_id) or nil
    if not from_id or not from_cap or not integer(slot, 1, from_cap) or not integer(count, 1) then
        return false, 'bad'
    end
    local source = self.data.containers[from_id]
    if not source then return false, 'bad' end
    local entry = source[slot]
    local current = type(entry) == 'table' and InventoryStack.normalize_count(entry.count) or nil
    if not entry or not current then return false, 'empty' end
    if not InventoryStack.is_stackable(entry.itemId, entry) then return false, 'not-stackable' end
    if current < 2 or count >= current then return false, 'bad-count' end

    local dest_id, dest_slot
    if target_container ~= nil or target_slot ~= nil then
        dest_id = InventoryStack.normalize_container_id(target_container or from_id)
        local dest_cap = dest_id and current_capacity(self, dest_id) or nil
        if not dest_id or not dest_cap or not integer(target_slot, 1, dest_cap) then
            return false, 'bad-target'
        end
        if dest_id == from_id and target_slot == slot then return false, 'bad-target' end
        local existing = self.data.containers[dest_id][target_slot]
        if existing and (existing.count or 0) > 0 then return false, 'target-occupied' end
        dest_slot = target_slot
    else
        local search_order = from_id == ids.ItemBar
            and { { ids.ItemBar, self:item_bar_capacity() }, { ids.Backpack, self:backpack_capacity() } }
            or { { ids.Backpack, self:backpack_capacity() }, { ids.ItemBar, self:item_bar_capacity() } }
        for _, pair in ipairs(search_order) do
            local container = self.data.containers[pair[1]]
            for idx = 1, pair[2] do
                if not container[idx] or (container[idx].count or 0) <= 0 then
                    dest_id, dest_slot = pair[1], idx
                    break
                end
            end
            if dest_id ~= nil then break end
        end
        if dest_id == nil then return false, 'full' end
    end

    self:update_data(function(data)
        local src = data.containers[from_id][slot]
        src.count = (src.count or 1) - count
        data.containers[dest_id][dest_slot] = {
            itemId = src.itemId,
            count = count,
            containerId = dest_id,
        }
    end, true)
    return true, {
        from_container = from_id,
        from_slot = slot,
        to_container = dest_id,
        to_slot = dest_slot,
        item_id = entry.itemId,
        count = count,
        remaining = current - count,
    }
end

function PlayerData:sort_backpack()
    if not self.inited then return false, 'not-ready' end
    local ids = GameCfg.Items.ContainerId
    local cap = self:backpack_capacity()
    local sorted, total = InventoryStack.sort_entries(self.data.containers[ids.Backpack], cap, ids.Backpack)
    self:update_data(function(data)
        data.containers[ids.Backpack] = sorted
    end, true)
    return true, total
end

function PlayerData:upgrade_storage()
    local price = GameCfg.Items.UpgradePrices[self.data.upgrade_level + 1]
    if not self.inited or not price then return false, 'max' end
    if not self:spend_coin(price, function(data)
        data.upgrade_level = data.upgrade_level + 1
    end, 'storage-upgrade') then return false, 'coin' end
    return true, price
end

function PlayerData:discard_slot(index, count)
    if not valid_slot(self, index, self:item_bar_capacity()) then return false end
    local items = self.data.containers[GameCfg.Items.ContainerId.ItemBar]
    local entry = items[index]
    if not entry then return false end
    local current = entry.count or 1
    local take = count == nil and current or count
    if not integer(take, 1, current) then return false end
    self:update_data(function()
        decrement_entry(items, index, take)
    end, false)
    return true
end

--- 从指定容器（快捷栏或背包）扣除指定数量并返回完整物品快照（兼容旧存档 saved.k 烤熟度）。
function PlayerData:take_container_slot(container, index, count, take_all)
    if not self.inited then return nil, 'not-ready' end
    local container_id = InventoryStack.normalize_container_id(container)
    local cap = container_id and current_capacity(self, container_id) or nil
    if not container_id or not cap or not integer(index, 1, cap) then return nil, 'bad' end
    local items = self.data.containers[container_id]
    if type(items) ~= 'table' then return nil, 'bad' end
    local entry = items[index]
    if type(entry) ~= 'table' or (entry.count or 0) <= 0 or type(entry.itemId) ~= 'string' then
        return nil, 'empty'
    end
    local current = entry.count or 1
    local take = take_all == true and current or (count == nil and 1 or count)
    if not integer(take, 1, current) then return nil, 'bad-count' end
    local cooked = entry_cooked(entry)
    local taken = {
        itemId = entry.itemId,
        count = take,
        mult = entry.mult,
        cooked = cooked,
        saved = cooked ~= nil and { k = cooked } or nil,
        kind = 'item',
    }
    self:update_data(function()
        decrement_entry(items, index, take)
    end, false)
    return taken, container_id
end

--- 将物品放回优先格位（若被占或不足则回退到快捷栏/背包空位或可合并堆叠格），用于撤销丢弃与丢弃失败回滚。
function PlayerData:restore_item(spec, preferred_container, preferred_slot)
    if not self.inited or type(spec) ~= 'table' or type(spec.itemId) ~= 'string' then return false, 'bad' end
    local def = GameCfg.Items.Definitions[spec.itemId]
    if type(def) ~= 'table' then return false, 'bad' end
    local amount = spec.count == nil and 1 or spec.count
    if not integer(amount, 1) then return false, 'bad' end
    local ids = GameCfg.Items.ContainerId
    if def.Container == ids.Bait then
        return self:add_bait(spec.itemId, amount), ids.Bait, nil
    end
    if isWeapon(spec.itemId) then
        return self:grant_weapon(spec.itemId, amount), 'weapons', nil
    end
    local cooked = entry_cooked(spec)
    local stackable = spec.mult == nil and cooked == nil and InventoryStack.is_stackable(spec.itemId, spec)
    local max_stack = stackable and InventoryStack.max_stack(spec.itemId) or 1
    if not stackable and amount > 1 then return false, 'bad' end
    if available_capacity(self, spec.itemId, stackable, max_stack) < amount then return false, 'full' end
    local pref_id = InventoryStack.normalize_container_id(preferred_container)
    local pref_cap = pref_id and current_capacity(self, pref_id) or nil
    local placed_container, placed_slot = nil, nil
    self:update_data(function()
        ---@type number
        local remaining = amount
        if pref_id and pref_cap and integer(preferred_slot, 1, pref_cap) then
            local items = self.data.containers[pref_id]
            if type(items) == 'table' then
                local cur = items[preferred_slot]
                if not cur or (cur.count or 0) <= 0 then
                    local chunk = stackable and math.min(max_stack, remaining) or 1
                    items[preferred_slot] = {
                        itemId = spec.itemId, count = chunk, containerId = pref_id,
                        mult = spec.mult, cooked = cooked, saved = cooked ~= nil and { k = cooked } or nil,
                    }
                    remaining = remaining - chunk
                    placed_container, placed_slot = pref_id, preferred_slot
                elseif stackable and cur.itemId == spec.itemId and InventoryStack.is_stackable(spec.itemId, cur) then
                    local space = max_stack - (cur.count or 1)
                    if space > 0 then
                        local add = math.min(space, remaining)
                        cur.count = (cur.count or 1) + add
                        remaining = remaining - add
                        placed_container, placed_slot = pref_id, preferred_slot
                    end
                end
            end
        end
        local pairs_list = container_pairs(self)
        if remaining > 0 and stackable then
            for _, pair in ipairs(pairs_list) do
                if remaining <= 0 then break end
                local items = self.data.containers[pair[1]]
                for idx = 1, pair[2] do
                    if remaining <= 0 then break end
                    local cur = items[idx]
                    if cur and (cur.count or 0) > 0 and cur.itemId == spec.itemId
                        and InventoryStack.is_stackable(spec.itemId, cur) then
                        local space = max_stack - (cur.count or 1)
                        if space > 0 then
                            local add = math.min(space, remaining)
                            cur.count = (cur.count or 1) + add
                            remaining = remaining - add
                            if placed_container == nil then placed_container, placed_slot = pair[1], idx end
                        end
                    end
                end
            end
        end
        for _, pair in ipairs(pairs_list) do
            if remaining <= 0 then break end
            local items = self.data.containers[pair[1]]
            for idx = 1, pair[2] do
                if remaining <= 0 then break end
                local cur = items[idx]
                if not cur or (cur.count or 0) <= 0 then
                    local chunk = stackable and math.min(max_stack, remaining) or 1
                    items[idx] = {
                        itemId = spec.itemId, count = chunk, containerId = pair[1],
                        mult = spec.mult, cooked = cooked, saved = cooked ~= nil and { k = cooked } or nil,
                    }
                    remaining = remaining - chunk
                    if placed_container == nil then placed_container, placed_slot = pair[1], idx end
                end
            end
        end
    end, true)
    return true, placed_container, placed_slot
end

function PlayerData:clear_inventory(scope)
    if not self.inited then return false, '状态尚未就绪' end
    local ids = GameCfg.Items.ContainerId
    local valid = scope == 'all' or scope == 'itemBar' or scope == 'backpack'
        or scope == 'weapons' or scope == 'bait'
    if not valid then return false, '无效清空范围' end
    self:update_data(function(data)
        if scope == 'all' or scope == 'itemBar' then
            data.containers[ids.ItemBar] = {}
            data.selected_slot = nil
        end
        if scope == 'all' or scope == 'backpack' then
            data.containers[ids.Backpack] = {}
        end
        if scope == 'all' or scope == 'weapons' then
            data.weapons = {}
            data.selected_weapon = nil
            self.extra.inventory.weapons = {}
            self.extra.inventory.selection.weapon = nil
        end
        if scope == 'all' or scope == 'bait' then
            data.Bait = {}
        end
    end, true)
    return true
end

function PlayerData:reset_to_initial(include_initial_grants)
    if not self.inited then return false, '状态尚未就绪' end
    ---@type table[]
    local items = {}
    ---@type table[]
    local backpack = {}
    local bait = include_initial_grants == true and initial_grants(items, backpack) or {}
    local ids = GameCfg.Items.ContainerId
    local ok = self:change_coin(-self.data.FishCoin, function(data)
        data.containers = { [ids.ItemBar] = items, [ids.Backpack] = backpack }
        data.upgrade_level = 0
        data.Bait = bait
        data.weapons = {}
        data.selected_slot = nil
        data.selected_bait = nil
        data.selected_weapon = nil
        data.Progress = {}
        data.Zone = GameCfg.Ferry.HomeZone
        self.extra = defaults(data.Zone)
    end, 'gm-reset')
    if not ok then return false, '重置金币失败' end
    return true
end

function PlayerData:publish_item_bar()
    if self.on_item_bar_changed then
        self.on_item_bar_changed(self.Player, self)
    end
end

function PlayerData:update_data(updateCallBack, doSync)
    if not self.inited or not updateCallBack then return end
    self.touched = true
    updateCallBack(self.data)
    self.revision = (self.revision or 0) + 1
    local selected = self.data.selected_slot
    if selected then
        local entry = self.data.containers[GameCfg.Items.ContainerId.ItemBar][selected]
        if not entry or entry.count <= 0 then self.data.selected_slot = nil end
    end
    local bait_id = self.data.selected_bait
    if bait_id and not self:has_bait(bait_id) then self.data.selected_bait = nil end
    self:sanitize_held()
    if doSync then
        self:sync()
        self:publish_item_bar()
    end
end

function PlayerData:sync()
    if not self.Player or not self.inited then return end
    self.Player:SetAttribute('FishCoin', self.data.FishCoin)
end

function PlayerData:destroy()
    self.Player = nil
    self.data = nil
    self.on_item_bar_changed = nil
    self.inited = false
    self.save_meta = nil
    self.revision = nil
end

function PlayerData:personal_best_scaled(fishId)
    if not self.inited or type(fishId) ~= 'string' then return nil end
    local bag = self.extra and self.extra.collection
    local weight = bag and bag.weights and bag.weights[fishId]
    if type(weight) ~= 'number' then return nil end
    return Records.scale(weight)
end

return PlayerData
