-- 存档底层存储适配（L4 宿主层）：负责 DataStore 读写重试、容量预算、台账落账、
-- 进图认领与落点恢复，以及同玩家单队列串行排空写档。本模块无状态，全部实例态归宿主持有。

local DeepCopy = require('common.rules.deep_copy')
local GameCfg = require('common.rules.game_cfg')
local StoreHandle = require('server.host.store_handle')
local PlayerData = require('server.rules.player_data')

local SaveStore = {}

-- DataStore 句柄缓存字段与取不到时的说明。字段名沿用既有的 store_checked/Store（save_test 直接复位它们模拟服务缺失）。
local STORE_CACHE = { checked = 'store_checked', store = 'Store' }
local STORE_LOG = '[SaveHost] DataStore 不可用，保持读档失败屏障'
local MAX_SNAPSHOT_BYTES = 256 * 1024

local function save_cfg(host)
    return (host and host.game_cfg or GameCfg).Save
end

local function player_data_cls(host)
    return host and host.player_data_cls or PlayerData
end

--- 返回当前存档配置段。
---@param host SaveHost?
---@return table
function SaveStore.cfg(host)
    return save_cfg(host)
end

--- 获取并缓存当前存档宿主的 DataStore 句柄。
---@param host SaveHost
---@return any store
function SaveStore.get_store(host)
    return StoreHandle.get(host, STORE_CACHE, save_cfg(host).Store, STORE_LOG)
end

--- 获取服务端 Task 服务，不可用时显式报错以防协程状态锁死。
---@return Task
function SaveStore.task_service()
    local svc = game:GetService('Task')
    ---@cast svc Task?
    if not svc then error('[SaveHost] Task 服务不可用') end
    return svc
end

--- 校验存档槽位名（1-40 位字母、数字、下划线或连字符）。
---@param slot any
---@return boolean
function SaveStore.valid_slot(slot)
    return type(slot) == 'string' and #slot >= 1 and #slot <= 40 and slot:match('^[%w_-]+$') ~= nil
end

--- 安全触发异步回调并记录异常，不中断后续队列处理。
---@param label string
---@param userId any
---@param fn function?
---@param ... any
function SaveStore.callback(label, userId, fn, ...)
    if not fn then return end
    local ok, err = pcall(fn, ...)
    if not ok then print('[SaveHost] 回调失败', label, userId, tostring(err)) end
end

--- 递归比较两个持久化快照结构是否完全相等。
---@param a any
---@param b any
---@return boolean
function SaveStore.equal(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= 'table' then return a == b end
    for k, v in pairs(a) do if not SaveStore.equal(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end

--- 按配置最大重试次数与退避间隔执行存储操作。
---@param host SaveHost?
---@param label string
---@param fn function
---@return boolean ok, any value
function SaveStore.with_retry(host, label, fn)
    local cfg = save_cfg(host)
    for attempt = 1, cfg.MaxRetries do
        local ok, value = pcall(fn)
        if ok then return true, value end
        print('[SaveHost]', label, '失败', attempt, tostring(value))
        if attempt < cfg.MaxRetries then
            SaveStore.task_service():Wait(cfg.RetryDelaySec)
        end
    end
    return false, nil
end

--- 读取玩家当前槽位对应的原始存档数据。
---@param host SaveHost
---@param userId any
---@return any value, 'failed' | 'missing' | 'found' status
function SaveStore.load(host, userId)
    local store = SaveStore.get_store(host)
    if not store then return nil, 'failed' end
    local key = host:key(userId)
    local ok, value = host:with_retry('读档 ' .. tostring(userId), function() return store:GetAsync(key) end)
    if not ok then return nil, 'failed' end
    return value, value == nil and 'missing' or 'found'
end

--- 估算序列化结构字节体积，用于单档上限守卫。
---@param value any
---@return integer
function SaveStore.estimate_size(value)
    if type(value) == 'string' then return #value end
    if type(value) == 'number' then return 8 end
    if type(value) ~= 'table' then return 1 end
    local total = 2
    for k, v in pairs(value) do
        total = total + SaveStore.estimate_size(k) + SaveStore.estimate_size(v) + 2
    end
    return total
end

--- 检查快照是否满足 256KB 单档预算限制。
---@param snapshot any
---@return boolean
function SaveStore.within_budget(snapshot)
    return SaveStore.estimate_size(snapshot) <= MAX_SNAPSHOT_BYTES
end

--- 记录一次成功落库后的体积、修订号与操作台账。
---@param host SaveHost
---@param userId any
---@param snapshot table
---@param reason string
function SaveStore.note_write(host, userId, snapshot, reason)
    local ledger = host.ledger[userId] or { writes = 0 }
    ledger.writes, ledger.bytes = ledger.writes + 1, SaveStore.estimate_size(snapshot)
    ledger.last_reason, ledger.revision = reason, snapshot.meta.revision
    ledger.operation_count = #snapshot.meta.operations
    host.ledger[userId] = ledger
    print('[SaveHost] 落账', userId, reason, 'revision=' .. ledger.revision,
        'bytes=' .. ledger.bytes, 'writes=' .. ledger.writes, 'ops=' .. ledger.operation_count)
end

local function finite_number(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

local function read_character_position(character)
    if not character then return nil end
    local ok, pos = pcall(function() -- 兼容无 Position 或已销毁角色对象
        if character.GetPosition then return character:GetPosition() end
        return character.Position
    end)
    if not ok or pos == nil then return nil end
    local x, y, z
    local ok_xyz = pcall(function() -- 兼容非常规向量对象
        x, y, z = pos.x, pos.y, pos.z
    end)
    if not ok_xyz or not finite_number(x) or not finite_number(y) or not finite_number(z) then
        return nil
    end
    return { x = x, y = y, z = z }
end

local function inside_boundary(pos, bounds)
    if not pos or type(bounds) ~= 'table' then return false end
    return pos.x > bounds.MinX and pos.x < bounds.MaxX
        and pos.z > bounds.MinZ and pos.z < bounds.MaxZ
end

--- 进图完成后恢复存档区域安全落点（修正越界落点，或把出生在 Z1 的跨区存档角色传回对应区域）。
---@param host SaveHost
---@param userId any
---@param player any
---@param data any
---@param session table
function SaveStore.restore_landing(host, userId, player, data, session, force_teleport)
    if not host:is_current(userId, session, data) then return end
    local snap = host.zone_snapshot or data.zone_snapshot
    local point, corrected = data:resolve_safe_spot(snap)
    if not point then return end
    local game_cfg = host and host.game_cfg or GameCfg
    local home_zone = game_cfg.Ferry and game_cfg.Ferry.HomeZone or 'fishPond'
    local zone = data.data and data.data.Zone or home_zone
    local scene = game_cfg.zone_scene and game_cfg.zone_scene(zone, snap) or nil
    local boundary = scene and scene.Boundary or nil

    local function needs_teleport(character)
        if force_teleport or corrected then return true end
        if zone == home_zone then return false end
        local cur = read_character_position(character)
        if boundary then return not inside_boundary(cur, boundary) end
        return true
    end

    local function teleport(character)
        if not needs_teleport(character) then return end
        local ok, err = pcall(function()
            local pos = Vector3 ~= nil and type(Vector3.New) == 'function'
                and Vector3.New(point.x, point.y, point.z)
                or { x = point.x, y = point.y, z = point.z }
            if character.SetPosition then character:SetPosition(pos) else character.Position = pos end
        end)
        if not ok then print('[SaveHost] 安全落点恢复失败', userId, tostring(err)) end
    end
    if player.Character then teleport(player.Character) return end
    if not corrected and zone == home_zone then return end
    if not player.CharacterAdded then return end
    ---@type Connection?
    local connection
    connection = player.CharacterAdded:Connect(function(character)
        if host.sessions[userId] ~= session then
            if connection then connection:Disconnect() end
            return
        end
        teleport(character)
        if connection then connection:Disconnect() end
    end)
end

local function run_load(host, userId, player, data, s)
    if not host:is_current(userId, s, data) then return end
    local store = SaveStore.get_store(host)
    if not store then host:fail(userId, s, '存档服务不可用') return end
    local ok_slot, slot = host:with_retry('读取槽选择 ' .. userId, function()
        return store:GetAsync(save_cfg(host).KeyPrefix .. userId .. ':gm-slot')
    end)
    if not host:is_current(userId, s, data) then return end
    if not ok_slot or slot ~= nil and slot ~= '' and not SaveStore.valid_slot(slot) then
        host:fail(userId, s, '槽选择读取失败或损坏') return
    end
    if slot ~= nil then s.current, s.next = slot, slot end
    s.Key = host:key(userId)

    local loaded, status = host:load(userId)
    if not host:is_current(userId, s, data) then return end
    if status == 'failed' then host:fail(userId, s, '读取失败，不初始化新档') return end

    local candidate, reason
    if loaded == nil then
        local fresh = player_data_cls(host).new({ UserId = userId, SetAttribute = function() end }, nil, {
            zone_snapshot = host.zone_snapshot,
        })
        fresh:init()
        candidate = fresh:serialize()
    else
        candidate, reason = data:migrate(loaded)
    end
    if not candidate then host:fail(userId, s, reason) return end
    if not host:within_budget(candidate) then host:fail(userId, s, '存档容量超预算') return end

    local ok_claim, claimed = host:with_retry('认领会话 ' .. userId, function()
        return store:UpdateAsync(s.Key, function(current)
            if not host:is_current(userId, s, data) then return nil end
            if current and current.meta and current.meta.session == s.token then return current end
            if not SaveStore.equal(current, loaded) then return nil end
            local next_value = DeepCopy.copy(candidate)
            next_value.meta.epoch = next_value.meta.epoch + 1
            next_value.meta.revision = next_value.meta.revision + 1
            next_value.meta.session = s.token
            return next_value
        end)
    end)
    if not host:is_current(userId, s, data) then return end
    if not ok_claim or not claimed or claimed.meta.session ~= s.token then
        host:fail(userId, s, '会话认领失败或版本冲突') return
    end

    s.State, s.revision, s.epoch = 'ready', claimed.meta.revision, claimed.meta.epoch
    if not data:complete_load(claimed) then host:fail(userId, s, '恢复数据无效') return end
    host:restore_landing(userId, player, data, s)
    host:note_write(userId, claimed, status == 'missing' and 'new' or 'load')
    player:SetAttribute('SaveState', 'ready')
    print('[SaveHost] ready', userId, s.token, 'coin=' .. claimed.coin, 'sequence=' .. claimed.meta.sequence)
    if host.on_ready then host.on_ready(player, data) end
    if host.player_data then host.player_data:send_item_bar(player, true) end
end

--- 为刚入场玩家创建受保护会话并发起异步读档认领流程。
---@param host SaveHost
---@param player any
---@param data any
function SaveStore.load_into(host, player, data)
    local userId = player.UserId
    local previous = host:session(userId)
    if previous.data and previous.data ~= data then
        previous.data.inited, previous.data.load_state = false, 'stale'
    end
    host.counter = (host.counter or 0) + 1
    local s = { current = host.QaSlot, next = host.QaSlot, paused = false,
        State = 'pending', Player = player, data = data,
        token = tostring(userId) .. ':' .. tostring(host.counter) .. ':' .. tostring({}) .. ':' .. tostring(math.random()) }
    host.sessions[userId] = s
    data.inited, data.load_state = false, 'pending'
    player:SetAttribute('SaveState', 'pending')
    local function load()
        SaveStore.task_service():Spawn(function() run_load(host, userId, player, data, s) end)
    end
    if previous.slot_choosing then
        previous.slot_waiters = previous.slot_waiters or {}
        table.insert(previous.slot_waiters, load)
    else load() end
end

--- 通过 UpdateAsync CAS 提交单笔写档任务并同步修订台账。
---@param host SaveHost
---@param userId any
---@param job table
---@return boolean ok, any value_or_reason
function SaveStore.write_job(host, userId, job)
    local s = job.session
    if host.sessions[userId] ~= s then return false, 'stale' end
    if not job.base_revision then
        job.base_revision = s.revision
        job.snapshot.meta.revision = s.revision + 1
        job.snapshot.meta.epoch, job.snapshot.meta.session = s.epoch, s.token
        s.write_sequence = (s.write_sequence or 0) + 1
        job.Id = s.token .. ':write:' .. s.write_sequence
        job.snapshot.meta.write = job.Id
    end
    local ok, value = host:with_retry('写档 ' .. userId .. ' ' .. job.Reason, function()
        return SaveStore.get_store(host):UpdateAsync(job.Key, function(current)
            if host.sessions[userId] ~= s then return nil end
            if type(current) ~= 'table' or type(current.meta) ~= 'table'
                or current.meta.session ~= s.token or current.meta.epoch ~= s.epoch then return nil end
            if current.meta.write == job.Id then return current end
            if current.meta.revision ~= job.base_revision then return nil end
            return DeepCopy.copy(job.snapshot)
        end)
    end)
    if host.sessions[userId] ~= s then return false, 'stale' end
    if not ok then return false, 'retry' end
    if not value or not value.meta or value.meta.write ~= job.Id then
        host:fail(userId, s, '写入会话或修订冲突')
        return false, 'conflict'
    end
    s.revision = value.meta.revision
    if s.data and s.data.Player == s.Player then
        s.data.save_meta = player_data_cls(host).strip_array_meta(value.meta, 'stored.meta')
    end
    host:note_write(userId, value, job.Reason)
    return true, value
end

local function append_job(current, job)
    if not current then return job end
    if not current.base_revision and not current.done and not current.after then return job end
    local last = current
    while last.after do last = last.after end
    last.after = job
    return current
end

local function run_drain(host, userId)
    while host.pending[userId] do
        local job = host.pending[userId]
        host.pending[userId] = nil
        local ok, result = host:write_job(userId, job)
        if not ok and result == 'retry' and not job.no_retry then
            job.retry_rounds = (job.retry_rounds or 0) + 1
            if job.retry_rounds <= 3 then
                local queued = host.pending[userId]
                if queued then job.after = append_job(job.after, queued) end
                host.pending[userId] = job
                break
            end
            print('[SaveHost] 写档重试耗尽，关闭会话', userId, job.Reason)
            host:fail(userId, job.session, '写档重试耗尽')
        end
        SaveStore.callback('写入结果', userId, job.done, ok, result)
        if not ok and result == 'retry' and job.session.State == 'failed' then
            local current = job.after
            while current do
                SaveStore.callback('后续写入取消', userId, current.done, false, '写档失败')
                current = current.after
            end
            host.pending[userId] = nil
            break
        end
        if job.after then host.pending[userId] = append_job(job.after, host.pending[userId]) end
    end
end

--- 启动单玩家后台写档排空协程（同玩家同时至多一条在飞）。
---@param host SaveHost
---@param userId any
function SaveStore.drain(host, userId)
    if host.flying[userId] then return end
    host.flying[userId] = true
    SaveStore.task_service():Spawn(function()
        run_drain(host, userId)
        host:finish_save(userId)
    end)
end

--- 校验并入队一笔快照写档请求，自动与队列中尚未派发的普通快照合并。
---@param host SaveHost
---@param userId any
---@param snapshot any
---@param reason string?
---@param done function?
---@return boolean accepted
function SaveStore.enqueue(host, userId, snapshot, reason, done)
    local s = host.sessions[userId]
    if not s or s.State ~= 'ready' or s.paused or s.transition or not s.data or not s.data.inited
        or not SaveStore.get_store(host) then
        return false
    end
    if not snapshot or not s.data:is_valid_save(snapshot) or not host:within_budget(snapshot)
        or snapshot.meta.session ~= s.token then
        return false
    end
    local job = { session = s, Key = s.Key, snapshot = DeepCopy.copy(snapshot), Reason = reason or 'save', done = done,
        no_retry = reason == 'gm' }
    host.pending[userId] = append_job(host.pending[userId], job)
    host:drain(userId)
    return true
end

return SaveStore
