local GameCfg = require('common.rules.game_cfg')
local InventoryStack = require('common.rules.inventory_stack')
local Records = require('common.rules.records')
local Migration = require('server.rules.player_data_migration')

local integer = Migration.integer
local backpack_capacity = Migration.backpack_capacity
local is_weapon = Migration.is_weapon

local PlayerDataGrowth = {}
local Methods = {}

local function clear_held_state(self)
    ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
    local held = self.extra.inventory.selection.held
    held.kind, held.id, held.slot = nil, nil, nil
    self._held_slot_meta = nil
end

function Methods:shop_upgrade_level(kind)
    if kind == 'backpack' then
        return self.inited and self.data.upgrade_level or 0
    end
    if not self.inited then return 0 end
    local level = self.extra.growth.upgrades[kind]
    return integer(level, 0) and level or 0
end

function Methods:purchase_count(number)
    if not self.inited or not integer(number, 1) then return 0 end
    return self.extra.growth.purchases[tostring(number)] or 0
end

function Methods:note_purchase(number, count)
    local amount = count == nil and 1 or count
    if not self.inited or not integer(number, 1) or not integer(amount, 1) then return false end
    local key = tostring(number)
    self.extra.growth.purchases[key] = (self.extra.growth.purchases[key] or 0) + amount
    return true
end

function Methods:can_shop_upgrade(upgrade)
    if type(upgrade) ~= 'table' or type(upgrade.kind) ~= 'string' then return false, 'bad' end
    local spec = GameCfg.Shop.UpgradeKinds[upgrade.kind]
    if not spec or not integer(upgrade.level, 1, spec.MaxLevel) then return false, 'bad' end
    local current = self:shop_upgrade_level(upgrade.kind)
    if current >= spec.MaxLevel then return false, 'max' end
    if upgrade.level ~= current + 1 then return false, 'level' end
    return true
end

function Methods:apply_shop_upgrade(upgrade)
    local ok = self:can_shop_upgrade(upgrade)
    if not ok then return false end
    if upgrade.kind == 'backpack' then
        self.data.upgrade_level = upgrade.level
    else
        self.extra.growth.upgrades[upgrade.kind] = upgrade.level
    end
    return true
end

function Methods:weapon_damage_scale(kind)
    if not self.inited then return 1 end
    return GameCfg.Shop.damage_scale(kind, self:shop_upgrade_level(kind)) or 1
end

function Methods:magazine_size(base)
    if not self.inited or type(base) ~= 'number' then return base end
    return GameCfg.Shop.magazine_size(base, self:shop_upgrade_level('magazine'))
end

function Methods:potion_count(itemId)
    return self.inited and self.extra.growth.potions[itemId] or 0
end

function Methods:grant_weapon(itemId, count)
    if not self.inited or not is_weapon(itemId)
        or not integer(count, 1) then return false end
    self:update_data(function(data)
        data.weapons[itemId] = (data.weapons[itemId] or 0) + count
    end, true)
    return true
end

function Methods:weapon_count(itemId)
    return self.inited and self.data.weapons[itemId] or 0
end

function Methods:consume_weapon(itemId, count)
    if not self.inited or not integer(count, 1) or self:weapon_count(itemId) < count then return false end
    self:update_data(function(data)
        data.weapons[itemId] = data.weapons[itemId] - count
        if data.weapons[itemId] == 0 then data.weapons[itemId] = nil end
        if data.selected_weapon == itemId and data.weapons[itemId] == nil then data.selected_weapon = nil end
    end, true)
    return true
end

function Methods:select_weapon(itemId)
    if not self.inited then return false end
    if itemId == nil then
        self.data.selected_weapon = nil
        self:publish_item_bar()
        return true
    end
    if not is_weapon(itemId) or self:weapon_count(itemId) < 1 then return false end
    self.data.selected_weapon = self.data.selected_weapon ~= itemId and itemId or nil
    self:publish_item_bar()
    return true
end

function Methods:unequip_weapon()
    if not self.inited then return false end
    self:update_data(function(data)
        data.selected_weapon = nil
        ---@type { kind: 'slot'|'weapon'|nil, id: string?, slot: integer? }
        local held = self.extra.inventory.selection.held
        if held.kind == 'weapon' then
            clear_held_state(self)
        end
    end, true)
    return true
end

function Methods:equip_weapon(itemId)
    if not self.inited then return false end
    if itemId == nil or itemId == '' then
        return self:unequip_weapon()
    end
    if not is_weapon(itemId) or self:weapon_count(itemId) < 1 then return false end
    self:update_data(function(data)
        data.selected_weapon = itemId
        data.selected_slot = nil
        local held = self.extra.inventory.selection.held
        held.kind, held.id, held.slot = 'weapon', itemId, nil
        self._held_slot_meta = nil
    end, true)
    return true
end

function Methods:hold_weapon(itemId)
    if not self.inited then return false end
    local held = self.extra.inventory.selection.held
    if held.kind == 'weapon' and held.id == itemId then
        clear_held_state(self)
        if self.data.selected_weapon == itemId then
            self.data.selected_weapon = nil
        end
        return true
    end
    if not is_weapon(itemId) or self:weapon_count(itemId) < 1 then return false end
    self.data.selected_weapon = itemId
    self.data.selected_slot = nil
    held.kind, held.id, held.slot = 'weapon', itemId, nil
    self._held_slot_meta = nil
    return true
end

function Methods:change_coin(delta, apply, reason)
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

function Methods:add_coin(amount, apply, reason)
    if not integer(amount, 1) then return false end
    return self:change_coin(amount, apply, reason)
end

function Methods:spend_coin(amount, apply, reason)
    if not integer(amount, 1) then return false end
    return self:change_coin(-amount, apply, reason)
end

function Methods:exchange_slot(slot, product)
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

function Methods:upgrade_storage()
    local level = tonumber(self.data.upgrade_level) or 0
    local prices = GameCfg.Items.UpgradePrices ---@type integer[]
    local price = prices[level + 1]
    if not self.inited or not price then return false, 'max' end
    if not self:spend_coin(price, function(data)
        data.upgrade_level = data.upgrade_level + 1
    end, 'storage-upgrade') then return false, 'coin' end
    return true, price
end

function Methods:personal_best_scaled(fishId)
    if not self.inited or type(fishId) ~= 'string' then return nil end
    local bag = self.extra and self.extra.collection
    local weight = bag and bag.weights and bag.weights[fishId]
    if type(weight) ~= 'number' then return nil end
    return Records.scale(weight)
end

local function has_individual_mult(itemId)
    if GameCfg.Fish[itemId] then return true end
    for _, fish in pairs(GameCfg.Fish) do
        for _, drop in ipairs(fish.Drops or {}) do
            if drop.ItemId == itemId then return true end
        end
    end
    return false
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
        or math.abs(mult * 100 - math.floor(mult * 100 + 0.5)) > 1e-7 or not has_individual_mult(edit.itemId)) then
        return false, '个体倍率无效'
    end
    if edit.count > 1 and mult ~= nil then return false, '格位物品或件数无效' end
    containers[id][edit.index] = { itemId = edit.itemId, count = edit.count, containerId = id, mult = mult }
    return true
end

function Methods:apply_gm_patch(patch)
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

function PlayerDataGrowth.install(target)
    for name, fn in pairs(Methods) do
        target[name] = fn
    end
end

return PlayerDataGrowth
