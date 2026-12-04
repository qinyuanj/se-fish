local DeepCopy = require('common.rules.deep_copy')
local GameCfg = require('common.rules.game_cfg')
local Migration = require('server.rules.player_data_migration')
local Growth = require('server.rules.player_data_growth')
local Inventory = require('server.rules.player_data_inventory')

local integer = Migration.integer
local backpack_capacity = Migration.backpack_capacity
local is_weapon = Migration.is_weapon
local entry_cooked = Migration.entry_cooked
local defaults = Migration.defaults

---@class PlayerData
---@field Player any
---@field inited boolean
---@field load_state string?
---@field data table
---@field extra table
---@field save_meta table?
---@field revision integer?
---@field touched boolean?
---@field zone_snapshot table?
---@field item_bar_item_count fun(self: PlayerData, itemId: string): integer
---@field weapon_count fun(self: PlayerData, itemId: string): integer
---@field consume_item_bar_item fun(self: PlayerData, itemId: string): boolean
---@field change_coin fun(self: PlayerData, delta: number, apply?: function, reason?: string): boolean
---@field can_grant fun(self: PlayerData, itemId: string, count: integer): boolean, string?
---@field add_item fun(self: PlayerData, itemId: string, mult?: number, cooked?: number, count?: integer): boolean
---@field add_bait fun(self: PlayerData, itemId: string, count: integer): boolean
---@field grant_weapon fun(self: PlayerData, itemId: string, count: integer): boolean
local PlayerData = {}
PlayerData.__index = PlayerData

PlayerData.strip_array_meta = Migration.strip_array_meta
PlayerData.migrate = Migration.migrate
PlayerData.is_valid_save = Migration.is_valid_save

local function finite_point(point)
    return type(point) == 'table'
        and type(point.x) == 'number' and point.x == point.x and math.abs(point.x) < math.huge
        and type(point.y) == 'number' and point.y == point.y and math.abs(point.y) < math.huge
        and type(point.z) == 'number' and point.z == point.z and math.abs(point.z) < math.huge
end

local function inside_boundary(point, bounds)
    if not finite_point(point) or type(bounds) ~= 'table' then return false end
    return point.x > bounds.MinX and point.x < bounds.MaxX
        and point.z > bounds.MinZ and point.z < bounds.MaxZ
end

function PlayerData:resolve_safe_point(zone_snapshot)
    local scene = GameCfg.zone_scene(Migration.resolve_zone_id(self.data.Zone), zone_snapshot or self.zone_snapshot)
    if not scene or not scene.Boundary or not finite_point(scene.SafePoint) then return nil, false end
    local mark = self.extra.travel.safePoint
    if inside_boundary(mark, scene.Boundary) then
        return { x = mark.x, y = mark.y, z = mark.z }, false
    end
    local fallback = { x = scene.SafePoint.x, y = scene.SafePoint.y, z = scene.SafePoint.z }
    self.extra.travel.safePoint = fallback
    return fallback, true
end

function PlayerData:note_safe_point(pos_xyz, zone_snapshot)
    if not self.inited then return end
    local snap = zone_snapshot or self.zone_snapshot
    local scene = GameCfg.zone_scene(Migration.resolve_zone_id(self.data.Zone), snap)
    if not scene or not scene.Boundary then return end
    self:resolve_safe_point(snap)
    if pos_xyz and inside_boundary(pos_xyz, scene.Boundary) then
        self.extra.travel.safePoint = { x = pos_xyz.x, y = pos_xyz.y, z = pos_xyz.z }
    end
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
    self.extra.travel.zone = Migration.resolve_zone_id(self.data.Zone)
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

local function copy_slots(items, capacity)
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
        slots = copy_slots(self.data.containers[GameCfg.Items.ContainerId.ItemBar], self:item_bar_capacity()),
        slotCount = self:item_bar_capacity(),
        backpack = copy_slots(self.data.containers[GameCfg.Items.ContainerId.Backpack], self:backpack_capacity()),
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
        if type(held.id) ~= 'string' or not is_weapon(held.id) or self:weapon_count(held.id) < 1 or held.slot ~= nil then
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

function PlayerData:restore_slot(index)
    if not self.inited or type(index) ~= 'number' then return false end
    local entry = self.data.containers[GameCfg.Items.ContainerId.ItemBar][index]
    if not entry or entry.count < 1 or entry.itemId ~= GameCfg.Items.Id.StarterRod then return false end
    self.data.selected_slot = index
    self.data.selected_weapon = nil
    set_held_slot_state(self, index, entry)
    return true
end

local function has_bait(data, itemId)
    local count = data.Bait[itemId]
    return type(count) == 'number' and count >= 1
end

function PlayerData:has_bait(itemId)
    if not self.inited or type(itemId) ~= 'string' then return false end
    if has_bait(self.data, itemId) then return true end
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
    if not self.inited or type(itemId) ~= 'string' or not has_bait(self.data, itemId) then return false end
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
        local current = entry.count or 1
        if current > 1 then entry.count = current - 1 else data.containers[GameCfg.Items.ContainerId.ItemBar][index] = nil end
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
    if not has_bait(self.data, itemId) then
        self.data.selected_bait = nil
        self:publish_item_bar()
        return false, nil
    end
    self:update_data(function(data)
        data.Bait[itemId] = data.Bait[itemId] - 1
    end, true)
    return true, itemId
end

function PlayerData:set_zone(zone)
    if not self.inited or type(zone) ~= 'string' or zone == '' then return false end
    self:update_data(function(data) data.Zone = zone end, false)
    return true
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

Growth.install(PlayerData)
Inventory.install(PlayerData)

return PlayerData
