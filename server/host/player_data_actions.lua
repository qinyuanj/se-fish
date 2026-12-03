-- 服务端道具栏/背包扩展协议与世界掉落转发（L4 server.host）：
-- 统一封装 SaveHost:execute 事务、can_act 权限拦截、save_paused 失败回执与 UndoDiscard 必达回执。
local GameCfg = require('common.game_cfg')
local InventoryStack = require('common.inventory_stack')
local Number = require('common.number')
local Protocol = require('common.protocol')
local WorldSignalRouter = require('server.host.world_signal_router')

local PlayerDataActions = {}

local function is_positive_int(value)
    return Number.is_finite_number(value) and value == math.floor(value) and value >= 1
end

local function reply_item_bar(host, player, payload)
    local remote = (host and host.remote) or WorldSignalRouter.default_remote()
    local event = remote and remote:get_re(Protocol.S2C.ItemBarResult)
    if event and type(event.FireClient) == 'function' then
        event:FireClient(player, payload)
    end
end

local function reply_loot(host, player, payload)
    local remote = (host and host.remote) or WorldSignalRouter.default_remote()
    local event = remote and remote:get_re(Protocol.S2C.LootResult)
    if event and type(event.FireClient) == 'function' then
        event:FireClient(player, payload)
    end
end

local function world_of(host)
    local runtime = host.runtime
    return runtime and type(runtime.get_world) == 'function' and runtime:get_world() or nil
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

local function item_bar_recd_ok(host, player)
    local remote = (host and host.remote) or WorldSignalRouter.default_remote()
    return not (remote and remote.check_recd and remote:check_recd(player, Protocol.C2S.ItemBarAction, GameCfg.Items.ActionCooldownSec))
end

local function player_can_act(host, player)
    if host.Vitals and type(host.Vitals.can_act) == 'function' then
        return host.Vitals:can_act(player) == true
    end
    local runtime = host.runtime
    local tree = runtime and type(runtime.get_player_tree) == 'function'
        and runtime:get_player_tree(player.UserId) or nil
    if tree and tree.memos and tree.memos.can_act and type(tree.memos.can_act.now) == 'function' then
        return tree.memos.can_act:now() == true
    end
    return true
end

local function supports_save_tx(save)
    return type(save) == 'table'
        and type(save.execute) == 'function'
        and (type(save.next_operation) == 'function' or type(save.resolve_request) == 'function')
end

--- 统一执行背包/物品栏变更：优先走 SaveHost:execute 离屏草稿事务，无 Save 时同步执行。
local function execute_tx(host, player, data, action, payload, transform, on_done)
    if save_paused(host, player) then
        on_done(false, 'save-busy')
        return
    end
    local save = host.Save
    if not supports_save_tx(save) then
        local result, reason = transform(data)
        if not result then
            on_done(false, reason)
            return
        end
        host:send_item_bar(player)
        host:sync_player_tree(player)
        persist_player_data(host, player, data, 'item_bar:' .. action)
        on_done(true, result)
        return
    end
    local kind = 'item_bar:' .. action
    local operation, mode
    if type(payload) == 'table' and (payload.operation ~= nil or payload.seq ~= nil) then
        if payload.operation ~= nil and type(payload.operation) ~= 'table' then
            on_done(false, 'bad-operation')
            return
        end
        if type(save.resolve_request) == 'function' then
            local req = payload.operation ~= nil and payload.operation or payload.seq
            operation, mode = save:resolve_request(player, data, kind, req)
            if not operation then
                on_done(false, tostring(mode or 'invalid'))
                return
            end
        end
    end
    if operation == nil and type(save.next_operation) == 'function' then
        operation = save:next_operation(player, kind)
        if not operation then
            on_done(false, 'save-busy')
            return
        end
    end
    if operation == nil then
        on_done(false, 'save-busy')
        return
    end
    if mode == 'replay' then
        local accepted, failure = save:execute(player, data, operation,
            function() return nil, 'expired' end,
            function(written, result) on_done(written == true, result) end)
        if not accepted then on_done(false, tostring(failure or 'expired')) end
        return
    end
    local accepted, failure = save:execute(player, data, operation,
        function(draft) return transform(draft) end,
        function(written, result)
            if not written then
                on_done(false, result)
                return
            end
            host:send_item_bar(player)
            host:sync_player_tree(player)
            on_done(true, result)
        end)
    if not accepted then
        on_done(false, tostring(failure or 'pending'))
    end
end

local function reply_undo_fail(host, player, drop_id, reason, message)
    local fail = {
        ok = false,
        action = 'UndoDiscard',
        drop_id = drop_id,
        reason = reason,
        message = message,
    }
    reply_loot(host, player, fail)
    reply_item_bar(host, player, fail)
end

local function handle_undo_discard(host, player, raw, payload)
    local drop_id = payload.drop_id
    if not raw or raw.Player ~= player or raw.load_state ~= 'ready' then
        reply_undo_fail(host, player, drop_id, 'not-ready', '存档尚未就绪')
        return
    end
    if type(drop_id) ~= 'string' or drop_id == '' then
        reply_undo_fail(host, player, drop_id, 'bad', '撤销丢弃失败')
        return
    end
    if not player_can_act(host, player) then
        reply_undo_fail(host, player, drop_id, 'cannot-act', '当前无法撤销丢弃')
        return
    end
    if save_paused(host, player) or not raw.inited then
        reply_undo_fail(host, player, drop_id, 'save-busy', '存档同步中，请稍后再试')
        return
    end
    local world = world_of(host)
    if not world then
        reply_undo_fail(host, player, drop_id, 'unavailable', '当前无法撤销丢弃')
        return
    end
    if not item_bar_recd_ok(host, player) then
        reply_undo_fail(host, player, drop_id, 'cooldown', '操作过快，请稍后再试')
        return
    end
    if supports_save_tx(host.Save) and type(world.begin_undo_discard) == 'function'
        and type(world.commit_undo_discard) == 'function' and type(world.abort_undo_discard) == 'function' then
        local ok_begin, undo_ctx = world:begin_undo_discard(player, drop_id)
        if not ok_begin or type(undo_ctx) ~= 'table' then return end
        execute_tx(host, player, raw, 'UndoDiscard', payload, function(draft)
            local ok_restore, dst_container, dst_slot = draft:restore_item(
                undo_ctx.spec, undo_ctx.rec.container, undo_ctx.rec.slot
            )
            if not ok_restore then return nil, dst_container or 'full' end
            return { ok = true, container = dst_container, slot = dst_slot }
        end, function(written, res)
            if not written then
                local reason = tostring(res or 'rejected')
                local msg = reason == 'full' and '背包已满'
                    or ((reason == 'save-busy' or reason == 'pending') and '存档同步中，请稍后再试' or '撤销丢弃失败')
                world:abort_undo_discard(player, drop_id, reason, msg)
                return
            end
            world:commit_undo_discard(player, drop_id, res.container, res.slot)
        end)
        return
    end
    local env = world.ground_loot_env
    local world_save = env and env.opts and env.opts.save
    local ok
    if type(world.handle_item_bar_action) == 'function' then
        ok = world:handle_item_bar_action(player, payload, true) == true
    elseif type(world.try_undo_discard) == 'function' then
        ok = world:try_undo_discard(player, drop_id) == true
    else
        reply_undo_fail(host, player, drop_id, 'unavailable', '当前无法撤销丢弃')
        return
    end
    if ok and world_save ~= host.Save then
        persist_player_data(host, player, raw, 'item_bar:UndoDiscard')
    end
end

local function handle_drop(host, player, raw, payload)
    local index = payload.index ~= nil and payload.index or payload.slot
    if not raw or raw.Player ~= player or raw.load_state ~= 'ready' then
        reply_item_bar(host, player, { ok = false, action = 'Drop', index = index, reason = 'not-ready' })
        return
    end
    local container_id = InventoryStack.normalize_container_id(payload.container)
    if not container_id or not is_positive_int(index) then
        reply_item_bar(host, player, { ok = false, action = 'Drop', index = index, reason = 'bad' })
        return
    end
    if not player_can_act(host, player) then
        reply_item_bar(host, player, { ok = false, action = 'Drop', index = index, reason = 'cannot-act' })
        return
    end
    if save_paused(host, player) or not raw.inited then
        reply_item_bar(host, player, { ok = false, action = 'Drop', index = index, reason = 'save-busy' })
        return
    end
    local world = world_of(host)
    if not world then
        reply_item_bar(host, player, { ok = false, action = 'Drop', index = index, reason = 'unavailable' })
        return
    end
    if not item_bar_recd_ok(host, player) then
        reply_item_bar(host, player, { ok = false, action = 'Drop', index = index, reason = 'cooldown' })
        return
    end
    if supports_save_tx(host.Save) and type(world.try_drop) == 'function' then
        execute_tx(host, player, raw, payload.action, payload, function(draft)
            local taken, cid_or_err = draft:take_container_slot(container_id, index, payload.count, payload.all)
            if not taken then return nil, cid_or_err or 'empty' end
            return { ok = true, taken = taken, container = cid_or_err, index = index }
        end, function(written, res)
            if not written then
                reply_item_bar(host, player, { ok = false, action = 'Drop', index = index, reason = tostring(res or 'rejected') })
                return
            end
            local ok_drop, drop_info = world:try_drop(player, res.container, res.index, res.taken)
            if ok_drop and type(drop_info) == 'table' then
                reply_item_bar(host, player, {
                    ok = true, action = 'Drop', drop_id = drop_info.drop_id,
                    item_id = drop_info.item_id, item_name = drop_info.item_name,
                    count = drop_info.count, source = drop_info.source,
                    container = drop_info.container, slot = drop_info.slot,
                    index = res.index, undo_sec = drop_info.undo_sec,
                })
                return
            end
            -- 地面放置失败：自动回滚已扣除的格位并通知失败，防止吞物
            execute_tx(host, player, raw, 'DropRollback', {}, function(draft)
                local ok_back, dst_c, dst_s = draft:restore_item(res.taken, res.container, res.index)
                if not ok_back then return nil, dst_c or 'rollback-failed' end
                return { ok = true, container = dst_c, slot = dst_s }
            end, function(rb_written, rb_res)
                if not rb_written then
                    print('[PlayerDataActions] DropRollback 失败', player and player.UserId, tostring(rb_res))
                end
                reply_item_bar(host, player, { ok = false, action = 'Drop', index = res.index, reason = 'drop-rejected' })
            end)
        end)
        return
    end
    local env = world.ground_loot_env
    local world_save = env and env.opts and env.opts.save
    local ok, drop_info
    if type(world.handle_item_bar_action) == 'function' then
        ok, drop_info = world:handle_item_bar_action(player, payload, true)
    elseif type(world.try_drop) == 'function' then
        ok, drop_info = world:try_drop(player, payload.container, index, nil, { count = payload.count, all = payload.all })
    end
    if ok == true then
        if world_save ~= host.Save then
            persist_player_data(host, player, raw, 'item_bar:Drop')
        end
        if type(drop_info) == 'table' then
            reply_item_bar(host, player, {
                ok = true, action = 'Drop', drop_id = drop_info.drop_id,
                item_id = drop_info.item_id, item_name = drop_info.item_name,
                count = drop_info.count, source = drop_info.source,
                container = drop_info.container, slot = drop_info.slot,
                index = index, undo_sec = drop_info.undo_sec,
            })
        end
    else
        reply_item_bar(host, player, { ok = false, action = 'Drop', index = index, reason = tostring(drop_info or 'drop-rejected') })
    end
end

local WORLD_PICKUP_ACTIONS = {
    Pickup = { method = 'try_pickup', run = function(world, player, payload) return world:try_pickup(player, payload.value) end },
    PickupAll = { method = 'try_pickup_all', run = function(world, player, payload) return world:try_pickup_all(player, payload.ids) end },
}

local WORLD_DIRECT_HANDLERS = {
    UndoDiscard = handle_undo_discard,
    Drop = handle_drop,
}

PlayerDataActions.WORLD_ITEM_ACTIONS = { Pickup = true, PickupAll = true, Drop = true, UndoDiscard = true }
PlayerDataActions.EXTENDED_ACTIONS = {
    MoveToItemBar = true, MoveSlot = true, UnequipWeapon = true,
    EquipWeapon = true, SortBackpack = true, SplitStack = true,
}

function PlayerDataActions.handle_world_item_action(host, player, raw, action, payload)
    local direct = WORLD_DIRECT_HANDLERS[action]
    if direct ~= nil then
        direct(host, player, raw, payload)
        return
    end
    local function fail_pickup_all(reason)
        if action == 'PickupAll' then
            reply_loot(host, player, { ok = false, action = 'PickupAll', reason = reason, pickedCount = 0, items = {} })
        end
    end
    if not raw or raw.Player ~= player or raw.load_state ~= 'ready' then
        fail_pickup_all('not-ready')
        return
    end
    if action == 'Pickup' and type(payload.value) ~= 'string' and type(payload.value) ~= 'number' then
        return
    end
    if action == 'PickupAll' and payload.ids ~= nil and type(payload.ids) ~= 'table' then
        fail_pickup_all('bad')
        return
    end
    local world = world_of(host)
    if not world then
        fail_pickup_all('unavailable')
        return
    end
    local env = world.ground_loot_env
    local world_save = env and env.opts and env.opts.save
    if not raw.inited or save_paused(host, player) then
        fail_pickup_all('save-busy')
        if action == 'Pickup' then
            local id = tostring(payload.value)
            if world_save ~= host.Save or (env and env.records and env.records[id] ~= nil) then
                reply_loot(host, player, { ok = false, action = 'Pickup', id = id, reason = 'save-busy' })
            end
        end
        return
    end
    if not item_bar_recd_ok(host, player) then
        fail_pickup_all('cooldown')
        return
    end
    local ok
    if type(world.handle_item_bar_action) == 'function' then
        ok = world:handle_item_bar_action(player, payload, true) == true
    else
        local fb = WORLD_PICKUP_ACTIONS[action]
        ok = fb ~= nil and type(world[fb.method]) == 'function' and fb.run(world, player, payload) == true
    end
    if ok and world_save ~= host.Save then
        persist_player_data(host, player, raw, 'item_bar:' .. action)
    end
end

function PlayerDataActions.handle_extended_action(host, player, data, action, payload)
    if not PlayerDataActions.EXTENDED_ACTIONS[action] then return false end

    if not player_can_act(host, player) then
        reply_item_bar(host, player, { ok = false, action = action, reason = 'cannot-act' })
        return true
    end
    if save_paused(host, player) then
        reply_item_bar(host, player, { ok = false, action = action, reason = 'save-busy' })
        return true
    end
    if not item_bar_recd_ok(host, player) then
        reply_item_bar(host, player, { ok = false, action = action, reason = 'cooldown' })
        return true
    end

    if action == 'MoveToItemBar' then
        local index = payload.value ~= nil and payload.value or payload.slot
        local target_slot = payload.target_slot
        if not is_positive_int(index) or index > data:backpack_capacity() then
            reply_item_bar(host, player, { ok = false, action = action, reason = 'bad' })
            return true
        end
        if target_slot ~= nil and (not is_positive_int(target_slot) or target_slot > data:item_bar_capacity()) then
            reply_item_bar(host, player, { ok = false, action = action, reason = 'bad-target' })
            return true
        end
        local swap_if_full = payload.swap_if_full ~= false
        execute_tx(host, player, data, action, payload, function(draft)
            local ok, info = draft:move_to_item_bar(index, target_slot, swap_if_full)
            if not ok then return nil, 'full' end
            return {
                ok = true, action = action, from_slot = index,
                to_slot = info and info.slot or nil, swapped = info and info.swapped == true or false,
            }
        end, function(written, res)
            if written then reply_item_bar(host, player, res)
            else reply_item_bar(host, player, { ok = false, action = action, reason = tostring(res or 'full') }) end
        end)
    elseif action == 'MoveSlot' then
        local from = InventoryStack.normalize_container_id(payload.from)
        local target = InventoryStack.normalize_container_id(payload.target)
        local index, slot = payload.index, payload.slot
        if not from or not target or not is_positive_int(index) or not is_positive_int(slot) then
            reply_item_bar(host, player, { ok = false, action = action, reason = 'bad' })
            return true
        end
        execute_tx(host, player, data, action, payload, function(draft)
            if not draft:move_slot(from, index, target, slot) then return nil, 'bad' end
            return { ok = true, action = action, from = from, index = index, target = target, slot = slot }
        end, function(written, res)
            if written then reply_item_bar(host, player, res)
            else reply_item_bar(host, player, { ok = false, action = action, reason = tostring(res or 'bad') }) end
        end)
    elseif action == 'UnequipWeapon' or action == 'EquipWeapon' then
        local weapon = action == 'UnequipWeapon' and nil or payload.weapon
        if weapon ~= nil and type(weapon) ~= 'string' then
            reply_item_bar(host, player, { ok = false, action = action, reason = 'bad-weapon' })
            return true
        end
        execute_tx(host, player, data, action, payload, function(draft)
            local ok = action == 'UnequipWeapon' and draft:unequip_weapon() or draft:equip_weapon(weapon)
            if not ok then return nil, 'bad-weapon' end
            return { ok = true, action = action, weapon = draft.data.selected_weapon }
        end, function(written, res)
            if written then reply_item_bar(host, player, res)
            else reply_item_bar(host, player, { ok = false, action = action, reason = tostring(res or 'bad-weapon') }) end
        end)
    elseif action == 'SortBackpack' then
        execute_tx(host, player, data, action, payload, function(draft)
            local ok, count_or_err = draft:sort_backpack()
            if not ok then return nil, tostring(count_or_err) end
            return { ok = true, action = action, count = count_or_err }
        end, function(written, res)
            if written then reply_item_bar(host, player, res)
            else reply_item_bar(host, player, { ok = false, action = action, reason = tostring(res or 'rejected') }) end
        end)
    elseif action == 'SplitStack' then
        local slot = payload.slot ~= nil and payload.slot or payload.index
        if not is_positive_int(slot) or not is_positive_int(payload.count) then
            reply_item_bar(host, player, { ok = false, action = action, reason = 'bad' })
            return true
        end
        if payload.target_slot ~= nil and not is_positive_int(payload.target_slot) then
            reply_item_bar(host, player, { ok = false, action = action, reason = 'bad-target' })
            return true
        end
        execute_tx(host, player, data, action, payload, function(draft)
            local ok, info = draft:split_stack(payload.container, slot, payload.count, payload.target_container, payload.target_slot)
            if not ok then return nil, tostring(info) end
            return {
                ok = true, action = action,
                from_container = info.from_container, from_source = InventoryStack.source_label(info.from_container),
                from_slot = info.from_slot, to_container = info.to_container,
                to_source = InventoryStack.source_label(info.to_container), to_slot = info.to_slot,
                item_id = info.item_id, count = info.count, remaining = info.remaining,
            }
        end, function(written, res)
            if written then reply_item_bar(host, player, res)
            else reply_item_bar(host, player, { ok = false, action = action, reason = tostring(res or 'rejected') }) end
        end)
    end
    return true
end

PlayerDataActions.player_can_act = player_can_act
PlayerDataActions.save_paused = save_paused
PlayerDataActions.persist_player_data = persist_player_data
PlayerDataActions.item_bar_recd_ok = item_bar_recd_ok

return PlayerDataActions
