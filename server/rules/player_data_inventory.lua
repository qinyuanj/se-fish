local GameCfg = require('common.rules.game_cfg')
local InventoryStack = require('common.rules.inventory_stack')
local Migration = require('server.rules.player_data_migration')

local integer = Migration.integer
local is_weapon = Migration.is_weapon
local entry_cooked = Migration.entry_cooked

local PlayerDataInventory = {}
local Methods = {}

local function valid_slot(self, index, capacity)
    return self.inited and integer(index, 1, capacity)
end

local function clear_held_state(self)
    ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
    local held = self.extra.inventory.selection.held
    held.kind, held.id, held.slot = nil, nil, nil
    self._held_slot_meta = nil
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

local function current_capacity(self, id)
    local ids = GameCfg.Items.ContainerId
    if id == ids.ItemBar then return self:item_bar_capacity() end
    if id == ids.Backpack then return self:backpack_capacity() end
    return nil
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

local function fill_containers(self, item_id, remaining, stackable, max_stack, mult, cooked, placed_c, placed_s)
    local pairs_list = container_pairs(self)
    if remaining > 0 and stackable then
        for _, pair in ipairs(pairs_list) do
            if remaining <= 0 then break end
            local items = self.data.containers[pair[1]]
            for idx = 1, pair[2] do
                if remaining <= 0 then break end
                local cur = items[idx]
                if cur and (cur.count or 0) > 0 and cur.itemId == item_id
                    and InventoryStack.is_stackable(item_id, cur) then
                    local space = max_stack - (cur.count or 1)
                    if space > 0 then
                        local add = math.min(space, remaining)
                        cur.count = (cur.count or 1) + add
                        remaining = remaining - add
                        if placed_c == nil then placed_c, placed_s = pair[1], idx end
                    end
                end
            end
        end
    end
    if remaining > 0 then
        for _, pair in ipairs(pairs_list) do
            if remaining <= 0 then break end
            local items = self.data.containers[pair[1]]
            for idx = 1, pair[2] do
                if remaining <= 0 then break end
                local cur = items[idx]
                if not cur or (cur.count or 0) <= 0 then
                    local chunk = stackable and math.min(max_stack, remaining) or 1
                    items[idx] = {
                        itemId = item_id,
                        count = chunk,
                        containerId = pair[1],
                        mult = mult,
                        cooked = cooked,
                        saved = cooked ~= nil and { k = cooked } or nil,
                    }
                    remaining = remaining - chunk
                    if placed_c == nil then placed_c, placed_s = pair[1], idx end
                end
            end
        end
    end
    return placed_c, placed_s
end

function Methods:item_bar_item_count(itemId)
    if not self.inited then return 0 end
    local total = 0
    for _, entry in pairs(self.data.containers[GameCfg.Items.ContainerId.ItemBar]) do
        if entry.itemId == itemId and entry.count > 0 then total = total + entry.count end
    end
    return total
end

function Methods:item_count(itemId)
    if not self.inited then return 0 end
    local total = 0
    for _, container in pairs(self.data.containers) do
        for _, entry in pairs(container) do
            if entry.itemId == itemId and entry.count > 0 then total = total + entry.count end
        end
    end
    return total
end

function Methods:consume_item_bar_item(itemId)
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

function Methods:consume_item(itemId)
    if not self.inited then return false end
    for _, container in ipairs(container_pairs(self)) do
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

function Methods:add_item(itemId, mult, cooked, count)
    if not self.inited or type(itemId) ~= 'string' then return false end
    local amount = count == nil and 1 or count
    if not integer(amount, 1) then return false end
    local stackable = mult == nil and cooked == nil and InventoryStack.is_stackable(itemId)
    local max_stack = stackable and InventoryStack.max_stack(itemId) or 1
    if available_capacity(self, itemId, stackable, max_stack) < amount then return false end
    self:update_data(function()
        fill_containers(self, itemId, amount, stackable, max_stack, mult, cooked, nil, nil)
    end, true)
    return true
end

function Methods:add_bait(itemId, count)
    local definition = type(itemId) == 'string' and GameCfg.Items.Definitions[itemId]
    if not self.inited or not definition or definition.Container ~= GameCfg.Items.ContainerId.Bait
        or type(count) ~= 'number' or count < 1 or count ~= math.floor(count) then return false end
    self:update_data(function(data)
        data.Bait[itemId] = (data.Bait[itemId] or 0) + count
    end, true)
    return true
end

function Methods:can_grant(itemId, count)
    local definition = type(itemId) == 'string' and GameCfg.Items.Definitions[itemId]
    if not self.inited or type(definition) ~= 'table' or not integer(count, 1) then return false, 'bad' end
    if definition.Container == GameCfg.Items.ContainerId.Bait or is_weapon(itemId) then return true end
    local stackable = InventoryStack.is_stackable(itemId)
    local max_stack = stackable and InventoryStack.max_stack(itemId) or 1
    if available_capacity(self, itemId, stackable, max_stack) < count then return false, 'full' end
    return true
end

function Methods:grant_item(itemId, count)
    if is_weapon(itemId) then return self:grant_weapon(itemId, count) end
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

function Methods:move_slot(from, index, target, slot)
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
        local held = self.extra.inventory.selection.held ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
        if held.kind == 'slot' and ((from == ids.ItemBar and held.slot == index) or (target == ids.ItemBar and held.slot == slot)) then
            clear_held_state(self)
        end
    end, true)
    return true
end

function Methods:move_to_item_bar(index, target_slot, swap_if_full)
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
        local held = self.extra.inventory.selection.held ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
        if held.kind == 'slot' and held.slot == dest then
            clear_held_state(self)
        end
    end, true)
    return true, { slot = dest, swapped = true }
end

function Methods:split_stack(from_container, slot, count, target_container, target_slot)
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
        local existing = self.data.containers[dest_id][target_slot] ---@type table?
        if existing and (existing.count or 0) > 0 then return false, 'target-occupied' end
        dest_slot = target_slot
    else
        local search_order = from_id == ids.ItemBar
            and { { ids.ItemBar, self:item_bar_capacity() }, { ids.Backpack, self:backpack_capacity() } }
            or { { ids.Backpack, self:backpack_capacity() }, { ids.ItemBar, self:item_bar_capacity() } }
        for _, pair in ipairs(search_order) do
            local container = self.data.containers[pair[1]] ---@type table[]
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

function Methods:sort_backpack()
    if not self.inited then return false, 'not-ready' end
    local ids = GameCfg.Items.ContainerId
    local cap = self:backpack_capacity()
    local sorted, total = InventoryStack.sort_entries(self.data.containers[ids.Backpack], cap, ids.Backpack)
    self:update_data(function(data)
        data.containers[ids.Backpack] = sorted
    end, true)
    return true, total
end

function Methods:discard_slot(index, count)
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

--- 从指定容器（道具栏或背包）扣除指定数量并返回完整物品快照（保留现行格式 cooked 与 saved.k 烤熟度字段）。
function Methods:take_container_slot(container, index, count, take_all)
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

--- 将物品放回优先格位（若被占或不足则回退到道具栏/背包空位或可合并堆叠格），用于撤销丢弃与丢弃失败回滚。
function Methods:restore_item(spec, preferred_container, preferred_slot)
    if not self.inited or type(spec) ~= 'table' or type(spec.itemId) ~= 'string' then return false, 'bad' end
    local def = GameCfg.Items.Definitions[spec.itemId]
    if type(def) ~= 'table' then return false, 'bad' end
    local amount = spec.count == nil and 1 or spec.count
    if not integer(amount, 1) then return false, 'bad' end
    local ids = GameCfg.Items.ContainerId
    if def.Container == ids.Bait then
        return self:add_bait(spec.itemId, amount), ids.Bait, nil
    end
    if is_weapon(spec.itemId) then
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
        placed_container, placed_slot = fill_containers(
            self, spec.itemId, remaining, stackable, max_stack,
            spec.mult, cooked, placed_container, placed_slot)
    end, true)
    return true, placed_container, placed_slot
end

local function has_raw_bait(data, itemId)
    local count = data.Bait[itemId]
    return type(count) == 'number' and count >= 1
end

function Methods:eat_bait(itemId)
    if not self.inited or type(itemId) ~= 'string' or not has_raw_bait(self.data, itemId) then return false end
    self:update_data(function(data)
        data.Bait[itemId] = data.Bait[itemId] - 1
    end, true)
    return true
end

function Methods:eat_slot(index, containerId)
    local cid = containerId or GameCfg.Items.ContainerId.ItemBar
    local is_bar = cid == GameCfg.Items.ContainerId.ItemBar
    if not self.inited or type(index) ~= 'number' then return nil end
    if is_bar and index ~= self.data.selected_slot then return nil end
    local items = self.data.containers[cid]
    local entry = items and items[index]
    local definition = entry and (entry.count or 1) > 0 and GameCfg.Items.Definitions[entry.itemId]
    if not entry or not definition or type(definition.EatPercent) ~= 'number' then return nil end
    local item_id = entry.itemId
    self:update_data(function(data)
        local current = entry.count or 1
        if current > 1 then entry.count = current - 1 else data.containers[cid][index] = nil end
    end, true)
    return item_id
end

function Methods:consume_selected_bait()
    if not self.inited then return false, nil end
    local itemId = self.data.selected_bait
    if not itemId then return true, nil end
    local bossBait = GameCfg.Casting.BossBait
    if bossBait and bossBait[itemId] then
        if self:consume_item(itemId) then return true, itemId end
        self.data.selected_bait = nil
        self:publish_item_bar()
        return false, nil
    end
    if not has_raw_bait(self.data, itemId) then
        self.data.selected_bait = nil
        self:publish_item_bar()
        return false, nil
    end
    self:update_data(function(data)
        data.Bait[itemId] = data.Bait[itemId] - 1
    end, true)
    return true, itemId
end

function PlayerDataInventory.install(target)
    for name, fn in pairs(Methods) do
        target[name] = fn
    end
end

return PlayerDataInventory
