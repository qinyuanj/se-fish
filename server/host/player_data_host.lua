local PlayerData = require('server.data.player_data')
local PlayerDataActions = require('server.host.player_data_actions')
local GameCfg = require('common.game_cfg')
local Number = require('common.number')
local Protocol = require('common.protocol')
local WorldSignalRouter = require('server.host.world_signal_router')
---@class PlayerDataHost
---@field SpokeHost boolean
---@field Vitals any
---@field runtime any
---@field Save any
---@field remote any
---@field zone_snapshot table?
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
    end, { zone_snapshot = self.zone_snapshot })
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
    local remote = (ctx.host and ctx.host.remote) or WorldSignalRouter.default_remote()
    local re = remote and remote:get_re(Protocol.S2C.ItemBarResult)
    if re then re:FireClient(ctx.player, result) end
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
    if ctx.op == 'attack' then
        if ctx.host.Vitals and type(ctx.host.Vitals.can_act) == 'function'
            and not ctx.host.Vitals:can_act(ctx.player) then
            deny(ctx, 'cannot-act'); return false
        end
        return true
    end
    local entry = ctx.entry
    if not entry or entry.count <= 0 then deny(ctx, 'empty'); return false end
    if ctx.op == 'discard' and ctx.host.Vitals and type(ctx.host.Vitals.can_act) == 'function'
        and not ctx.host.Vitals:can_act(ctx.player) then
        deny(ctx, 'cannot-act'); return false
    end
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
        local cooked = entry.cooked ~= nil and entry.cooked or (type(entry.saved) == 'table' and entry.saved.k or nil)
        local taken = {
            itemId = entry.itemId, count = drop_count, mult = entry.mult,
            cooked = cooked, saved = cooked ~= nil and { k = cooked } or nil, kind = 'item',
        }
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

local item_bar_recd_ok = PlayerDataActions.item_bar_recd_ok
local save_paused = PlayerDataActions.save_paused
local persist_player_data = PlayerDataActions.persist_player_data
local ITEM_BAR_SETTERS = { eat_bait = eatBait, eat_slot = eatSlot }

local function handle_item_bar_payload(host, player, payload)
    if type(payload) ~= 'table' then return end
    local action = payload.action
    if PlayerDataActions.WORLD_ITEM_ACTIONS[action] then
        PlayerDataActions.handle_world_item_action(host, player, player and DataMap[player.UserId], action, payload)
        return
    end
    local data = host:get_data_inst(player)
    if not data then
        local raw = player and DataMap[player.UserId]
        local reason = (raw and raw.load_state == 'ready') and 'save-busy' or 'not-ready'
        local remote = host.remote or WorldSignalRouter.default_remote()
        local event = remote and remote:get_re(Protocol.S2C.ItemBarResult)
        if event and type(event.FireClient) == 'function' then
            if PlayerDataActions.EXTENDED_ACTIONS[action] then
                event:FireClient(player, { ok = false, action = action, reason = reason })
            elseif action == 'Operate' then
                event:FireClient(player, { ok = false, action = 'Operate', op = payload.op, reason = reason })
            end
        end
        return
    end
    if PlayerDataActions.handle_extended_action(host, player, data, action, payload) then return end
    if action == 'Operate' then
        if item_bar_recd_ok(host, player) then host:operate(player, data, payload) end
        return
    end
    local method = ITEM_BAR_ACTIONS[action]
    if not method or save_paused(host, player) then return end
    local value = payload.value
    if not validActionValue(action, value, data) or not item_bar_recd_ok(host, player) then return end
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
    local remote = self.remote or WorldSignalRouter.default_remote()
    if not remote or type(remote.get_re) ~= 'function' then return end
    remote:get_re(Protocol.C2S.RequestItemBar).OnServerEvent:Connect(function(player)
        if remote.check_recd and remote:check_recd(player, Protocol.C2S.RequestItemBar, GameCfg.Items.ActionCooldownSec) then return end
        if self.runtime and type(self.runtime.clear_client_lost) == "function" then
            self.runtime:clear_client_lost(player)
        end
        self:send_item_bar(player, true)
    end)
    remote:get_re(Protocol.C2S.ItemBarAction).OnServerEvent:Connect(function(player, payload)
        handle_item_bar_payload(self, player, payload)
    end)
end

return PlayerDataHost
