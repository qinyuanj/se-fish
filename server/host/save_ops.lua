-- 存档幂等结算与 GM 显式操作（L4 宿主层）：负责请求身份签发/重放、有序状态变换提交，
-- 以及 GM 临时补丁、显式读写与下一局切槽。本模块无状态，全部实例态归宿主持有。

local DeepCopy = require('common.rules.deep_copy')
local EngineRead = require('common.host.engine_read')
local GameCfg = require('common.rules.game_cfg')
local PlayerData = require('server.rules.player_data')
local SaveStore = require('server.host.save_store')

local SaveOps = {}

local function save_cfg(host)
    return (host and host.game_cfg or GameCfg).Save
end

local function player_data_cls(host)
    return host and host.player_data_cls or PlayerData
end

-- 幂等入口：命中记录就回放，否则发新身份。返回 operation, 'new' | 'replay' 或 nil, 原因。
---@param host SaveHost
---@param player any
---@param data any
---@param kind any
---@param requestId any
---@return table? operation, string mode_or_reason
function SaveOps.resolve_request(host, player, data, kind, requestId)
    local userId = player and player.UserId
    local s = userId and host.sessions[userId]
    if not s or not host:is_current(userId, s, data) or s.State ~= 'ready'
        or type(kind) ~= 'string' or #kind < 1 or #kind > 80 then
        return nil, 'invalid'
    end
    local id_ok = type(requestId) == 'number'
        and (requestId == math.floor(requestId) and requestId >= 1 and requestId <= 2147483647)
        or (type(requestId) == 'table' and type(requestId.request_key) == 'string'
            and type(requestId.id) == 'string' and type(requestId.sequence) == 'number' and requestId.kind == kind)
    if not id_ok then return nil, 'invalid' end
    local request_key = type(requestId) == 'number' and (s.token .. ':' .. kind .. ':' .. requestId) or requestId.request_key
    local recorded
    for _, item in ipairs(data.save_meta.operations) do
        if item.request_key == request_key then recorded = item break end
    end
    if not recorded then
        if type(requestId) == 'table' then return nil, 'expired' end
        if host:is_paused(userId) then return nil, 'pending' end
        local operation = host:next_operation(player, kind)
        if not operation then return nil, 'pending' end
        operation.request_key = request_key
        return operation, 'new'
    end
    if type(requestId) == 'table' and (requestId.id ~= recorded.id
        or requestId.sequence ~= recorded.sequence or requestId.kind ~= recorded.kind) then
        return nil, 'identity-conflict'
    end
    return { id = recorded.id, sequence = recorded.sequence, kind = kind,
        request_key = recorded.request_key }, 'replay'
end

--- 基于当前已确认的持久化序号生成下一笔操作身份。
---@param host SaveHost
---@param player any
---@param kind any
---@return table? operation
function SaveOps.next_operation(host, player, kind)
    local s = host.sessions[player.UserId]
    if not s or s.Player ~= player or host:is_paused(player.UserId) or not s.data.inited
        or type(kind) ~= 'string' or #kind < 1 or #kind > 80 then return nil end
    local sequence = s.data.save_meta.sequence + 1
    return { id = tostring(player.UserId) .. ':' .. sequence, sequence = sequence, kind = kind }
end

local function build_next_value(draft, operation, result)
    local next_value = draft:serialize()
    next_value.meta.sequence = operation.sequence
    table.insert(next_value.meta.operations, { id = operation.id, sequence = operation.sequence,
        kind = operation.kind, request_key = operation.request_key, result = DeepCopy.copy(result) })
    while #next_value.meta.operations > 64 do
        next_value.meta.floor = table.remove(next_value.meta.operations, 1).sequence
    end
    return next_value
end

--- 等待写队列空闲后在离屏草稿上执行状态变换并先落库再回写内存。
---@param host SaveHost
---@param player any
---@param data any
---@param operation any
---@param transform function
---@param done function
---@return boolean accepted, string? reason
function SaveOps.execute(host, player, data, operation, transform, done)
    local userId, s = player.UserId, host.sessions[player.UserId]
    if not s or not host:is_current(userId, s, data) or s.State ~= 'ready' or not data.inited
        or type(operation) ~= 'table' or type(operation.sequence) ~= 'number'
        or operation.sequence ~= math.floor(operation.sequence) or operation.sequence < 1
        or operation.id ~= tostring(userId) .. ':' .. operation.sequence
        or type(operation.kind) ~= 'string' or #operation.kind < 1 or #operation.kind > 80
        or (operation.request_key ~= nil and type(operation.request_key) ~= 'string')
        or type(transform) ~= 'function' or type(done) ~= 'function' then
        return false, 'invalid'
    end
    for _, recorded in ipairs(data.save_meta.operations) do
        if recorded.id == operation.id then
            if recorded.kind ~= operation.kind or operation.request_key ~= nil
                and recorded.request_key ~= operation.request_key then
                return false, 'identity-conflict'
            end
            SaveStore.callback('结果重放', userId, done, true, DeepCopy.copy(recorded.result))
            return true
        end
    end
    local meta = data.save_meta
    if operation.sequence <= meta.sequence then return false, 'expired' end
    if host:is_paused(userId) then return false, 'pending' end
    if operation.sequence ~= meta.sequence + 1 then return false, 'out-of-order' end

    s.transition = true
    host:after_idle(userId, function()
        if not host:is_current(userId, s, data) then return end
        local ok_pos, pos = EngineRead.read_player_position(player, 'SaveOps.execute')
        if type(data.note_safe_spot) == 'function' then
            data:note_safe_spot(ok_pos and pos or nil, host.zone_snapshot)
        end
        local snapshot = data:serialize()
        local draft = player_data_cls(host).new({ UserId = userId, SetAttribute = function() end }, nil, {
            zone_snapshot = host.zone_snapshot,
        })
        draft:init()
        draft:apply_save(snapshot)
        local ok, result, reason = pcall(transform, draft)
        if not ok or type(result) ~= 'table' then
            s.transition = false
            print('[SaveHost] 结算拒绝', userId, operation.id, operation.kind, tostring(result), tostring(reason))
            SaveStore.callback('结算拒绝', userId, done, false, ok and reason or tostring(result))
            return
        end
        local next_value = build_next_value(draft, operation, result)
        if not data:is_valid_save(next_value) or not host:within_budget(next_value) then
            s.transition = false
            SaveStore.callback('结算容量拒绝', userId, done, false, 'invalid-result-or-budget')
            return
        end
        data.inited = false
        host.pending[userId] = { session = s, Key = s.Key, snapshot = next_value, Reason = operation.kind,
            done = function(written, value)
                if not host:is_current(userId, s, data) then return end
                s.transition = false
                if not written then
                    host:fail(userId, s, '结算未确认 ' .. tostring(value))
                    SaveStore.callback('结算失败', userId, done, false, value)
                    return
                end
                data.inited = true
                data:apply_save(value)
                data:publish_item_bar()
                print('[SaveHost] operation', userId, operation.id, operation.kind,
                    'coinBefore=' .. snapshot.coin, 'coinAfter=' .. value.coin,
                    'bar=' .. #value.bar, 'bp=' .. #value.bp)
                SaveStore.callback('结算完成', userId, done, true, DeepCopy.copy(result))
            end }
        host:drain(userId)
    end)
    return true
end

--- 应用 GM 临时补丁并暂停自动存档，直至显式保存或重载覆盖。
---@param host SaveHost
---@param userId any
---@param data any
---@param patch table
---@param done function?
---@return boolean accepted, string? failure
function SaveOps.apply_temporary(host, userId, data, patch, done)
    local s = host:session(userId)
    if s.transition or s.State ~= 'ready' or not host:is_current(userId, s, data) then
        return false, '存档尚未就绪'
    end
    s.transition = true
    local accepted, failure = true, nil
    host:after_idle(userId, function()
        if not host:is_current(userId, s, data) then return end
        local ok, reason = data:apply_gm_patch(patch)
        accepted, failure = ok, reason
        if ok then s.paused = true end
        s.transition = false
        SaveStore.callback('GM 临时状态', userId, done, ok, reason)
    end)
    return accepted, failure
end

--- GM 显式保存当前内存态并在成功后恢复自动存档。
---@param host SaveHost
---@param userId any
---@param data any
---@param done function?
---@return boolean accepted, string? failure
function SaveOps.save_explicit(host, userId, data, done)
    local s = host:session(userId)
    if s.transition or s.State ~= 'ready' or not host:is_current(userId, s, data) then return false, '存档尚未就绪' end
    s.transition = true
    host:after_idle(userId, function()
        if not host:is_current(userId, s, data) then return end
        local ok_pos, pos = EngineRead.read_player_position(s.Player or data.Player, 'SaveOps.save_explicit')
        if type(data.note_safe_spot) == 'function' then
            data:note_safe_spot(ok_pos and pos or nil, host.zone_snapshot)
        end
        local snapshot = data:serialize()
        s.transition, s.paused = false, false
        local accepted = host:enqueue(userId, snapshot, 'gm', function(ok, result)
            if not host:is_current(userId, s, data) then return end
            s.paused = not ok
            SaveStore.callback('GM 保存', userId, done, ok, ok and nil or result)
        end)
        if not accepted then
            s.paused = true
            SaveStore.callback('GM 保存拒绝', userId, done, false, '存档写入未受理')
        end
    end)
    return true
end

--- GM 显式从 DataStore 回读并校验会话后覆盖当前内存态。
---@param host SaveHost
---@param userId any
---@param data any
---@param done function?
---@return boolean accepted, string? failure
function SaveOps.read_explicit(host, userId, data, done)
    local s = host:session(userId)
    if s.transition or s.State ~= 'ready' or not host:is_current(userId, s, data) then return false, '存档尚未就绪' end
    s.transition = true
    host:after_idle(userId, function()
        SaveStore.task_service():Spawn(function()
            if not host:is_current(userId, s, data) then return end
            local revision = data.revision
            local value, status = host:load(userId)
            if not host:is_current(userId, s, data) then return end
            local valid = status == 'found' and data.revision == revision
                and data:is_valid_save(value) and value.meta
                and value.meta.session == s.token and value.meta.revision == s.revision
            if valid then data:apply_save(value) end
            s.transition = false
            SaveStore.callback('GM 读取', userId, done, valid or false,
                not valid and '读取失败、状态已变化或存档无效' or nil)
        end)
    end)
    return true
end

--- 为玩家指定下一次进图生效的存档槽位并写入持久化槽选择。
---@param host SaveHost
---@param userId any
---@param slot any
---@param done function?
---@return boolean accepted, string? failure
function SaveOps.select_next_slot(host, userId, slot, done)
    if slot ~= '' and not SaveStore.valid_slot(slot) then
        return false, '存档槽须为 1—40 位字母、数字、下划线或连字符'
    end
    local s, store = host:session(userId), SaveStore.get_store(host)
    if s.slot_choosing or not store then return false, '槽选择进行中或服务不可用' end
    s.slot_choosing = true
    SaveStore.task_service():Spawn(function()
        local ok = host:with_retry('选择槽 ' .. userId, function()
            store:SetAsync(save_cfg(host).KeyPrefix .. userId .. ':gm-slot', slot)
        end)
        if ok and host.sessions[userId] == s then s.next = slot end
        s.slot_choosing = false
        local waiters = s.slot_waiters or {}
        s.slot_waiters = nil
        for _, fn in ipairs(waiters) do SaveStore.callback('槽选择', userId, fn) end
        if host.sessions[userId] == s then
            SaveStore.callback('槽选择结果', userId, done, ok, not ok and '存档槽选择未保存' or nil)
        end
    end)
    return true
end

--- 切换自动存档暂停状态（GM 调试或测试场景防止误写云端存档）。
---@param host SaveHost
---@param userId any
---@param paused any
---@return boolean ok, string? failure
function SaveOps.set_autosave_paused(host, userId, paused)
    if type(paused) ~= 'boolean' then return false, '暂停开关须为布尔值' end
    local s = host:session(userId)
    if s.transition or s.State ~= 'ready' then return false, '存档尚未就绪' end
    s.paused = paused
    return true
end

--- 等待写队列空闲后重置玩家数据为初始开荒态；默认暂停自动存，persist=true 时立即落库并恢复自动存。
---@param host SaveHost
---@param userId any
---@param data any
---@param persist any
---@param done function?
---@return boolean accepted, string? failure
function SaveOps.reset_state(host, userId, data, persist, done)
    local s = host:session(userId)
    if s.transition or s.State ~= 'ready' or not host:is_current(userId, s, data) then
        return false, '存档尚未就绪'
    end
    local do_persist = persist == true
    local include_grants = true
    if type(persist) == 'table' then
        do_persist = persist.persist == true
        if persist.include_initial_grants ~= nil then
            include_grants = persist.include_initial_grants == true
        end
    end
    s.transition = true
    host:after_idle(userId, function()
        if not host:is_current(userId, s, data) then return end
        local ok, reason = data:reset_to_initial(include_grants)
        if not ok then
            s.transition = false
            SaveStore.callback('GM 重置', userId, done, false, reason)
            return
        end
        if do_persist then
            local snapshot = data:serialize()
            s.transition, s.paused = false, false
            local accepted = host:enqueue(userId, snapshot, 'gm-reset', function(saved_ok, result)
                if not host:is_current(userId, s, data) then return end
                s.paused = not saved_ok
                SaveStore.callback('GM 重置保存', userId, done, saved_ok, saved_ok and nil or result)
            end)
            if not accepted then
                s.paused = true
                SaveStore.callback('GM 重置拒绝', userId, done, false, '存档写入未受理')
            end
            return
        end
        s.paused = true
        s.transition = false
        SaveStore.callback('GM 重置', userId, done, true, nil)
    end)
    return true
end

local function remove_store_key(store, key)
    if type(store.RemoveAsync) == 'function' then
        store:RemoveAsync(key)
    elseif type(store.SetAsync) == 'function' then
        store:SetAsync(key, nil)
    else
        error('DataStore 不支持删除键')
    end
end

--- 等待写队列排空后删除当前槽云端存档，并以全新会话 token 重新认领第 1 版开荒档且恢复自动存档。
---@param host SaveHost
---@param userId any
---@param data any
---@param done function?
---@return boolean accepted, string? failure
function SaveOps.wipe_and_restart(host, userId, data, done)
    local s = host:session(userId)
    if s.transition or s.slot_choosing or s.State ~= 'ready' or not host:is_current(userId, s, data) then
        return false, '存档尚未就绪'
    end
    local store = SaveStore.get_store(host)
    if not store then return false, '存档服务不可用' end
    s.transition = true
    host:after_idle(userId, function()
        SaveStore.task_service():Spawn(function()
            if not host:is_current(userId, s, data) then return end
            local key = s.Key or host:key(userId)
            local ok_rm = host:with_retry('删档 ' .. tostring(userId), function()
                remove_store_key(store, key)
                return true
            end)
            if not host:is_current(userId, s, data) then return end
            if not ok_rm then
                s.transition = false
                SaveStore.callback('GM 删档重开', userId, done, false, '云端存档删除失败')
                return
            end
            local fresh = player_data_cls(host).new({ UserId = userId, SetAttribute = function() end }, nil, {
                zone_snapshot = host.zone_snapshot,
            })
            fresh:init()
            local candidate = fresh:serialize()
            host.counter = (host.counter or 0) + 1
            local next_token = tostring(userId) .. ':' .. tostring(host.counter) .. ':'
                .. tostring({}) .. ':' .. tostring(math.random())
            local ok_claim, claimed = host:with_retry('删档认领 ' .. tostring(userId), function()
                return store:UpdateAsync(key, function(current)
                    if not host:is_current(userId, s, data) then return nil end
                    if current and current.meta and current.meta.session == next_token then return current end
                    if current ~= nil then return nil end
                    local next_value = DeepCopy.copy(candidate)
                    next_value.meta.epoch = 1
                    next_value.meta.revision = 1
                    next_value.meta.session = next_token
                    return next_value
                end)
            end)
            if not host:is_current(userId, s, data) then return end
            if not ok_claim or not claimed or not claimed.meta or claimed.meta.session ~= next_token then
                s.transition = false
                host:fail(userId, s, '删档后新会话认领失败')
                SaveStore.callback('GM 删档重开', userId, done, false, '新档认领失败')
                return
            end
            s.Key, s.token = key, next_token
            s.epoch, s.revision, s.write_sequence = claimed.meta.epoch, claimed.meta.revision, 0
            s.paused, s.transition = false, false
            data:apply_save(claimed)
            data:sync()
            data:publish_item_bar()
            host:restore_landing(userId, s.Player or data.Player, data, s, true)
            host:note_write(userId, claimed, 'wipe-restart')
            SaveStore.callback('GM 删档重开', userId, done, true, nil)
        end)
    end)
    return true
end

return SaveOps
