local PlayerData = require('server.data.player_data')
local GameCfg = require('common.game_cfg')
local InventoryStack = require('common.inventory_stack')
local Number = require('common.number')
---@class PlayerDataHost
---@field SpokeHost boolean
---@field Vitals any
---@field runtime any
---@field Save any
local PlayerDataHost = { SpokeHost = true }
local DataMap = {}

function PlayerDataHost.get_data_inst(_self, player)
    local data = player and DataMap[player.UserId]
    if data and data.Player == player and data.inited and data.load_state == 'ready' then return data end
end

function PlayerDataHost:send_item_bar(player, forcePush)
    local data = self:get_data_inst(player)
    if not data then return false end
    if self.Vitals and self.Vitals.RefreshHeldDamage then self.Vitals:RefreshHeldDamage(player, data) end
    local tree = self.runtime and self.runtime:get_player_tree(player.UserId)
    if tree then
        return forcePush and self:sync_player_tree(player, true) or false
    end
    print('[PlayerDataHost] 缺少 PlayerTree，无法同步 ItemBarState', player and player.UserId)
    return false
end

function PlayerDataHost:sync_player_tree(player, forcePush)
    local tree = self.runtime and self.runtime:get_player_tree(player.UserId)
    local data = self:get_data_inst(player)
    if not tree or not data then return false end
    return tree:sync_from_data(data, forcePush and { force_push = true } or nil)
end

function PlayerDataHost:on_player_added(player)
    local current = DataMap[player.UserId]
    if current and current.Player == player then return end
    if current then self:on_player_removing(current.Player) end
    local data = PlayerData.new(player, function(owner, source)
        if self:get_data_inst(owner) == source then self:send_item_bar(owner) end
    end)
    DataMap[player.UserId] = data
    data:init(self.Save ~= nil)
    if self.Save then self.Save:load_into(player, data) end
    self:send_item_bar(player)
end

function PlayerDataHost:on_player_removing(player)
    local world = self.runtime and type(self.runtime.get_world) == 'function' and self.runtime:get_world() or nil
    if world and type(world.clear_player_undo) == 'function' and player then
        world:clear_player_undo(player.UserId)
    end
    local data = DataMap[player.UserId]
    if data and data.Player == player then
        DataMap[player.UserId] = nil
        if self.Save then self.Save:save_leaving(player, data) end
        data:destroy()
        if self.Save then self.Save:release_session(player.UserId, player) end
    end
end

local function isPositiveInt(value)
    return Number.is_finite_number(value) and value == math.floor(value) and value >= 1
end

local function validActionValue(action, value, data)
    if action == 'SelectSlot' or action == 'DiscardSlot' or action == 'EatSlot' then
        return isPositiveInt(value) and value <= data:item_bar_capacity()
    end
    if action == 'MoveToItemBar' then
        return isPositiveInt(value) and value <= data:backpack_capacity()
    end
    if action == 'SelectBait' and value == nil then return true end
    return type(value) == 'string' and data:has_bait(value)
end

local function eatBait(mgr, player, data, value)
    if mgr.Vitals and not mgr.Vitals:can_eat(player, value) then return end
    if data:eat_bait(value) and mgr.Vitals then mgr.Vitals:eat(player, value) end
end

local function eatSlot(mgr, player, data, value)
    if not mgr.Vitals then return end
    local slot = data.data.selected_slot
    local entry = value == slot and data.data.containers[GameCfg.Items.ContainerId.ItemBar][slot]
    if not entry or entry.count <= 0 or not mgr.Vitals:can_eat(player, entry.itemId) then return end
    local cooked = GameCfg.Items.cook_rate(entry)
    local itemId = data:eat_slot(slot)
    if itemId then mgr.Vitals:eat(player, itemId, cooked) end
end

local function finish(ctx, result)
    _G.REUtil:get_re('ItemBarResult'):FireClient(ctx.player, result)
end

local function deny(ctx, reason)
    finish(ctx, { ok = false, reason = reason })
end

local function world_of(host)
    local runtime = host.runtime
    return runtime and runtime:get_world() or nil
end

local OPERATION_KINDS = { eat = true, discard = true, attack = true }

local function prepare_operation(ctx)
    if not OPERATION_KINDS[ctx.op] then deny(ctx, 'unknown-op'); return false end
    if ctx.op == 'attack' then
        if type(ctx.weapon) ~= 'string' or ctx.data:weapon_count(ctx.weapon) < 1 then
            deny(ctx, 'bad-weapon'); return false
        end
        return true
    end
    if not isPositiveInt(ctx.slot) or ctx.slot > ctx.data:item_bar_capacity() then
        deny(ctx, 'bad-slot'); return false
    end
    local entry = ctx.data.data.containers[GameCfg.Items.ContainerId.ItemBar][ctx.slot]
    ctx.entry = entry
    if ctx.op == 'discard' then
        local world = world_of(ctx.host)
        ctx.drop_api = world ~= nil and type(world.try_drop) == 'function'
        ctx.drop = entry and { itemId = entry.itemId, mult = entry.mult, cooked = entry.cooked, slot = ctx.slot } or nil
        local held = ctx.data.extra.inventory.selection.held
        ctx.will_drop = held.kind == 'slot' and held.slot == ctx.slot
    end
    return true
end

local function precheck(ctx)
    if ctx.op == 'attack' then return true end
    local entry = ctx.entry
    if not entry or entry.count <= 0 then deny(ctx, 'empty'); return false end
    if ctx.op == 'eat' and ctx.host.Vitals then
        local ok_eat = (GameCfg.Items.is_potion(entry.itemId) and type(ctx.host.Vitals.can_act) == 'function')
            and ctx.host.Vitals:can_act(ctx.player)
            or ctx.host.Vitals:can_eat(ctx.player, entry.itemId)
        if not ok_eat then deny(ctx, 'cannot-eat'); return false end
    end
    return true
end

local function ensure_slot_selected(target, slot)
    if target.data.selected_slot ~= slot then
        target:select_slot(slot)
    end
end

local function transform(ctx, target)
    local held = target.extra.inventory.selection.held
    if ctx.op == 'attack' then
        if held.kind == 'weapon' and held.id == ctx.weapon then return nil, 'combat-pending' end
        if not target:hold_weapon(ctx.weapon) then return nil, 'bad-weapon' end
        return { ok = true, op = 'attack', held = true }
    end
    if held.kind ~= 'slot' or held.slot ~= ctx.slot then
        if not target:hold_slot(ctx.slot) then return nil, 'empty' end
        return { ok = true, op = ctx.op, held = true }
    end
    local slot = ctx.slot
    local entry = target.data.containers[GameCfg.Items.ContainerId.ItemBar][slot]
    if not entry or entry.count <= 0 then return nil, 'empty' end
    if ctx.op == 'discard' then
        if not ctx.drop_api then return nil, 'drop-unavailable' end
        local drop_count = ctx.payload and ctx.payload.all == true and (entry.count or 1)
            or (ctx.payload and ctx.payload.count ~= nil and ctx.payload.count or 1)
        if not isPositiveInt(drop_count) or drop_count > (entry.count or 1) then return nil, 'bad-count' end
        local taken = { itemId = entry.itemId, count = drop_count, mult = entry.mult, cooked = entry.cooked, kind = 'item' }
        if not target:discard_slot(slot, drop_count) then return nil, 'empty' end
        ctx.dropped_entry = taken
        return { ok = true, op = 'discard', held = false, itemId = taken.itemId, count = drop_count }
    end
    if GameCfg.Items.is_potion(entry.itemId) then
        local limit = GameCfg.Items.PotionLimits[entry.itemId]
        local count = target.extra.growth.potions[entry.itemId] or 0
        if limit and count >= limit then return nil, 'potion-capped' end
        target.extra.growth.potions[entry.itemId] = count + 1
        ensure_slot_selected(target, slot)
        target:update_data(function(d)
            local cur = d.containers[GameCfg.Items.ContainerId.ItemBar][slot]
            if cur and (cur.count or 1) > 1 then
                cur.count = cur.count - 1
            else
                d.containers[GameCfg.Items.ContainerId.ItemBar][slot] = nil
            end
        end, true)
        return { ok = true, op = 'eat', held = false, itemId = entry.itemId, action = 'potion' }
    end
    ensure_slot_selected(target, slot)
    local itemId = target:eat_slot(slot)
    if not itemId then return nil, 'empty' end
    return { ok = true, op = 'eat', held = false, itemId = itemId, cooked = GameCfg.Items.cook_rate(entry) }
end

local function finalize_operation(ctx, result)
    if ctx.op == 'discard' and ctx.will_drop then
        local world = world_of(ctx.host)
        local dropped, drop_info
        if world and type(world.try_drop) == 'function' then
            dropped, drop_info = world:try_drop(ctx.player, GameCfg.Items.ContainerId.ItemBar, ctx.slot, ctx.dropped_entry)
        end
        if world and type(world.try_drop) == 'function' and not dropped then
            print('[PlayerDataHost] 丢弃未落到地面', ctx.player.UserId, tostring(ctx.drop and ctx.drop.itemId))
        end
        if not dropped then
            ctx.host:sync_player_tree(ctx.player)
            return finish(ctx, { ok = false, op = 'discard', reason = 'drop-rejected' })
        end
        if type(drop_info) == 'table' then
            result.drop_id = drop_info.drop_id
            result.item_id = drop_info.item_id
            result.item_name = drop_info.item_name
            result.count = drop_info.count
            result.source = drop_info.source
            result.slot = drop_info.slot
            result.undo_sec = drop_info.undo_sec
        end
    end
    if ctx.op == 'eat' and result.itemId and result.action ~= 'potion' and ctx.host.Vitals then
        ctx.host.Vitals:eat(ctx.player, result.itemId, result.cooked)
    end
    ctx.host:sync_player_tree(ctx.player)
    if result.action == 'potion' then
        local runtime = ctx.host.runtime
        if runtime and type(runtime.apply_player_growth) == 'function' then
            local ok, applied = pcall(runtime.apply_player_growth, runtime, ctx.player)
            if not ok or type(applied) ~= 'table' or not applied.Ok then
                print('[PlayerDataHost] 成长应用失败', ctx.player.UserId, tostring(applied))
            end
        end
        if ctx.host.Vitals and type(ctx.host.Vitals.sync_growth) == 'function' then
            ctx.host.Vitals:sync_growth(ctx.player)
        end
    end
    finish(ctx, result)
end

function PlayerDataHost:operate(player, data, payload)
    local ctx = {
        host = self, player = player, data = data, payload = payload,
        op = payload.op, weapon = payload.weapon, slot = payload.slot,
    }
    if not prepare_operation(ctx) then return end
    if not self.Save then
        if not precheck(ctx) then return end
        local result, reason = transform(ctx, ctx.data)
        if not result then return finish(ctx, { ok = false, op = ctx.op, reason = reason }) end
        finalize_operation(ctx, result)
        return
    end
    local request_id = payload.operation
    if request_id ~= nil and type(request_id) ~= 'table' then return deny(ctx, 'bad-operation') end
    local operation, mode = self.Save:resolve_request(player, data, 'operate:' .. ctx.op, request_id ~= nil and request_id or payload.seq)
    if not operation then return deny(ctx, tostring(mode)) end
    if mode == 'replay' then
        self.Save:execute(player, data, operation, function() return nil, 'expired' end,
            function(written, result) if written then finish(ctx, result) else deny(ctx, tostring(result)) end end)
        return
    end
    if not precheck(ctx) then return end
    local accepted, failure = self.Save:execute(player, data, operation,
        function(target) return transform(ctx, target) end,
        function(written, result)
            if not written then return deny(ctx, tostring(result)) end
            finalize_operation(ctx, result)
        end)
    if not accepted then deny(ctx, tostring(failure)) end
end

local function notifyEquippedBait(mgr, player, method, value)
    if method ~= 'select_bait' or value == nil or not mgr.Quest then return end
    mgr.next_fact_id = (mgr.next_fact_id or 0) + 1
    mgr.Quest:notify('EquipBait', player, { itemId = value,
        eventId = 'bait:' .. tostring(player.UserId) .. ':' .. tostring(mgr.next_fact_id) })
end

local ITEM_BAR_ACTIONS = {
    SelectSlot = 'select_slot',
    SelectBait = 'select_bait',
    EatBait = 'eat_bait',
    EatSlot = 'eat_slot',
    DiscardSlot = 'discard_slot',
    MoveToItemBar = 'move_to_item_bar',
}

local function item_bar_recd_ok(player)
    return not _G.REUtil:check_recd(player, 'ItemBarAction', GameCfg.Items.ActionCooldownSec)
end

local function save_paused(host, player)
    local save = host.Save
    return save ~= nil and type(save.is_paused) == 'function' and save:is_paused(player.UserId) == true
end

local function persist_player_data(host, player, data, reason)
    local save = host.Save
    if save ~= nil and type(save.save) == 'function' and data and data.inited then
        save:save(player.UserId, data:serialize(), reason)
    end
end

local ITEM_BAR_SETTERS = { eat_bait = eatBait, eat_slot = eatSlot }
local WORLD_ITEM_ACTIONS = { Pickup = true, Drop = true, UndoDiscard = true }
local WORLD_ITEM_FALLBACKS = {
    Pickup = { method = 'try_pickup', run = function(world, player, payload) return world:try_pickup(player, payload.value) end },
    Drop = { method = 'try_drop', run = function(world, player, payload)
        return world:try_drop(player, payload.container, payload.index ~= nil and payload.index or payload.slot, nil, { count = payload.count, all = payload.all })
    end },
    UndoDiscard = { method = 'try_undo_discard', run = function(world, player, payload) return world:try_undo_discard(player, payload.drop_id) end },
}

local function handle_world_item_action(host, player, action, payload)
    local raw = player and DataMap[player.UserId]
    if not raw or raw.Player ~= player or raw.load_state ~= 'ready' then return end
    if not item_bar_recd_ok(player) then return end
    local world = world_of(host)
    if not world then return end
    local env = world.ground_loot_env
    local world_save = env and env.opts and env.opts.save
    if world_save ~= host.Save and (not raw.inited or save_paused(host, player)) then return end
    local ok
    if type(world.handle_item_bar_action) == 'function' then
        ok = world:handle_item_bar_action(player, payload, true) == true
    else
        local fb = WORLD_ITEM_FALLBACKS[action]
        ok = fb ~= nil and type(world[fb.method]) == 'function' and fb.run(world, player, payload) == true
    end
    if ok and world_save ~= host.Save then
        persist_player_data(host, player, raw, 'item_bar:' .. action)
    end
end

local function reply_item_bar(player, payload)
    _G.REUtil:get_re('ItemBarResult'):FireClient(player, payload)
end

local function handle_extended_item_bar_action(host, player, data, action, payload)
    if action == 'MoveToItemBar' then
        if save_paused(host, player) then return true end
        local index = payload.value ~= nil and payload.value or payload.slot
        local target_slot = payload.target_slot
        if not isPositiveInt(index) or index > data:backpack_capacity() then return true end
        if target_slot ~= nil and (not isPositiveInt(target_slot) or target_slot > data:item_bar_capacity()) then return true end
        if not item_bar_recd_ok(player) then return true end
        local ok, info = data:move_to_item_bar(index, target_slot, payload.swap_if_full ~= false)
        if ok then
            host:send_item_bar(player)
            host:sync_player_tree(player)
            persist_player_data(host, player, data, 'item_bar:MoveToItemBar')
            reply_item_bar(player, {
                ok = true, action = 'MoveToItemBar', from_slot = index,
                to_slot = info and info.slot or nil, swapped = info and info.swapped == true or false,
            })
        else
            reply_item_bar(player, { ok = false, action = 'MoveToItemBar', reason = 'full' })
        end
        return true
    end
    if action == 'UnequipWeapon' or action == 'EquipWeapon' then
        if save_paused(host, player) or not item_bar_recd_ok(player) then return true end
        local weapon = action == 'UnequipWeapon' and nil or payload.weapon
        if weapon ~= nil and type(weapon) ~= 'string' then
            reply_item_bar(player, { ok = false, action = action, reason = 'bad-weapon' })
            return true
        end
        local ok = action == 'UnequipWeapon' and data:unequip_weapon() or data:equip_weapon(weapon)
        if ok then
            host:send_item_bar(player)
            host:sync_player_tree(player)
            persist_player_data(host, player, data, 'item_bar:' .. action)
            reply_item_bar(player, { ok = true, action = action, weapon = data.data.selected_weapon })
        else
            reply_item_bar(player, { ok = false, action = action, reason = 'bad-weapon' })
        end
        return true
    end
    if action == 'SortBackpack' then
        if save_paused(host, player) or not item_bar_recd_ok(player) then return true end
        local ok, count_or_err = data:sort_backpack()
        if ok then
            host:send_item_bar(player)
            host:sync_player_tree(player)
            persist_player_data(host, player, data, 'item_bar:SortBackpack')
            reply_item_bar(player, { ok = true, action = 'SortBackpack', count = count_or_err })
        else
            reply_item_bar(player, { ok = false, action = 'SortBackpack', reason = tostring(count_or_err) })
        end
        return true
    end
    if action == 'SplitStack' then
        if save_paused(host, player) or not item_bar_recd_ok(player) then return true end
        local slot = payload.slot ~= nil and payload.slot or payload.index
        if not isPositiveInt(slot) or not isPositiveInt(payload.count) then
            reply_item_bar(player, { ok = false, action = 'SplitStack', reason = 'bad' })
            return true
        end
        if payload.target_slot ~= nil and not isPositiveInt(payload.target_slot) then
            reply_item_bar(player, { ok = false, action = 'SplitStack', reason = 'bad-target' })
            return true
        end
        local ok, info = data:split_stack(payload.container, slot, payload.count, payload.target_container, payload.target_slot)
        if ok then
            host:send_item_bar(player)
            host:sync_player_tree(player)
            persist_player_data(host, player, data, 'item_bar:SplitStack')
            reply_item_bar(player, {
                ok = true, action = 'SplitStack',
                from_container = info.from_container, from_source = InventoryStack.source_label(info.from_container),
                from_slot = info.from_slot, to_container = info.to_container,
                to_source = InventoryStack.source_label(info.to_container), to_slot = info.to_slot,
                item_id = info.item_id, count = info.count, remaining = info.remaining,
            })
        else
            reply_item_bar(player, { ok = false, action = 'SplitStack', reason = tostring(info) })
        end
        return true
    end
    return false
end

local function handle_item_bar_payload(host, player, payload)
    if type(payload) ~= 'table' then return end
    local action = payload.action
    if WORLD_ITEM_ACTIONS[action] then return handle_world_item_action(host, player, action, payload) end
    local data = host:get_data_inst(player)
    if not data then return end
    if handle_extended_item_bar_action(host, player, data, action, payload) then return end
    if action == 'MoveSlot' then
        if save_paused(host, player) then return end
        local from = InventoryStack.normalize_container_id(payload.from)
        local target = InventoryStack.normalize_container_id(payload.target)
        local index, slot = payload.index, payload.slot
        if not from or not target or not isPositiveInt(index) or not isPositiveInt(slot) or not item_bar_recd_ok(player) then
            return
        end
        if data:move_slot(from, index, target, slot) then
            host:send_item_bar(player)
            host:sync_player_tree(player)
            persist_player_data(host, player, data, 'item_bar:MoveSlot')
        end
        return
    end
    if action == 'Operate' then
        if item_bar_recd_ok(player) then host:operate(player, data, payload) end
        return
    end
    local method = ITEM_BAR_ACTIONS[action]
    if not method or save_paused(host, player) then return end
    local value = payload.value
    if not validActionValue(action, value, data) or not item_bar_recd_ok(player) then return end
    local revision_before = data.revision
    local setter = ITEM_BAR_SETTERS[method]
    if setter then
        setter(host, player, data, value)
    elseif data[method](data, value) then
        host:send_item_bar(player)
        notifyEquippedBait(host, player, method, value)
    else
        return
    end
    host:sync_player_tree(player)
    if data.revision ~= revision_before then
        persist_player_data(host, player, data, 'item_bar:' .. method)
    end
end

function PlayerDataHost:start()
    _G.REUtil:get_re('RequestItemBar').OnServerEvent:Connect(function(player)
        if _G.REUtil:check_recd(player, 'RequestItemBar', GameCfg.Items.ActionCooldownSec) then return end
        self:send_item_bar(player, true)
    end)
    _G.REUtil:get_re('ItemBarAction').OnServerEvent:Connect(function(player, payload)
        handle_item_bar_payload(self, player, payload)
    end)
end

return PlayerDataHost
