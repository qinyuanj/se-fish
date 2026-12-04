local EngineRead = require('common.host.engine_read')
local GameCfg = require('common.rules.game_cfg')
local PlayerData = require('server.rules.player_data')
local SaveStore = require('server.host.save_store')
local SaveOps = require('server.host.save_ops')

---@class SaveHost
---@field SpokeHost boolean
---@field game_cfg table
---@field player_data_cls table
---@field ledger table
---@field pending table
---@field flying table
---@field sessions table
---@field waiters table
---@field next_autosave_at number?
---@field player_data any
---@field clock any
---@field get_players (fun(): table)?
---@field on_ready function?
---@field counter integer?
---@field QaSlot string?
---@field slot_pinned boolean?
---@field store_checked boolean?
---@field Store any
---@field zone_snapshot table?
local SaveHost = {
    SpokeHost = true,
    game_cfg = GameCfg,
    player_data_cls = PlayerData,
    ledger = {},
    pending = {},
    flying = {},
    sessions = {},
    waiters = {},
    next_autosave_at = nil,
}

local function cfg() return GameCfg.Save end

function SaveHost:key(userId)
    if not self.slot_pinned then
        ---@type string?
        local slot = cfg().QaSlot
        assert(slot == nil or slot == '' or SaveStore.valid_slot(slot), 'QA 存档槽须为 1—40 位字母、数字、下划线或连字符')
        self.QaSlot, self.slot_pinned = slot or '', true
    end
    local session = self.sessions[userId]
    local slot = session and session.current or self.QaSlot
    return cfg().KeyPrefix .. tostring(userId) .. (slot ~= '' and ':qa:' .. slot or '')
end

function SaveHost:session(userId)
    self:key(userId)
    if not self.sessions[userId] then
        self.sessions[userId] = { current = self.QaSlot, next = self.QaSlot, paused = false }
    end
    return self.sessions[userId]
end

function SaveHost:status(userId)
    local s = self:session(userId)
    return { currentSlot = s.current, nextSlot = s.next, autosavePaused = s.paused,
        loadState = s.State or 'pending', error = s.Error, revision = s.revision, epoch = s.epoch }
end

function SaveHost:is_paused(userId)
    local s = self.sessions[userId]
    return not s or s.State ~= 'ready' or s.paused or s.transition or false
end

function SaveHost:is_current(userId, session, data)
    return self.sessions[userId] == session and session.data == data and data.Player == session.Player
end

function SaveHost:fail(userId, session, reason)
    if self.sessions[userId] ~= session then return end
    session.State, session.Error = 'failed', reason
    if session.data then
        session.data.load_state, session.data.inited = 'failed', false
        if session.data.Player then session.data.Player:SetAttribute('SaveState', 'failed') end
    end
    print('[SaveHost] 读写屏障关闭', userId, tostring(session.token), reason)
end

function SaveHost:after_idle(userId, fn)
    if not self.flying[userId] and not self.pending[userId] then SaveStore.callback('AfterIdle', userId, fn) return end
    self.waiters[userId] = self.waiters[userId] or {}
    table.insert(self.waiters[userId], fn)
end

function SaveHost:finish_save(userId)
    self.flying[userId] = nil
    if self.pending[userId] then
        if self.pending[userId].retry_rounds then return end
        self:drain(userId)
        return
    end
    local callbacks = self.waiters[userId] or {}
    self.waiters[userId] = nil
    for _, fn in ipairs(callbacks) do SaveStore.callback('AfterIdle', userId, fn) end
end

function SaveHost:with_retry(label, fn) return SaveStore.with_retry(self, label, fn) end
function SaveHost:load(userId) return SaveStore.load(self, userId) end
function SaveHost.estimate_size(_self, value) return SaveStore.estimate_size(value) end
function SaveHost.within_budget(_self, snapshot) return SaveStore.within_budget(snapshot) end
function SaveHost:note_write(userId, snapshot, reason) return SaveStore.note_write(self, userId, snapshot, reason) end
function SaveHost:restore_landing(userId, player, data, session) return SaveStore.restore_landing(self, userId, player, data, session) end
function SaveHost:load_into(player, data) return SaveStore.load_into(self, player, data) end
function SaveHost:write_job(userId, job) return SaveStore.write_job(self, userId, job) end
function SaveHost:drain(userId) return SaveStore.drain(self, userId) end
function SaveHost:enqueue(userId, snapshot, reason, done) return SaveStore.enqueue(self, userId, snapshot, reason, done) end
function SaveHost:save(userId, snapshot, reason) return self:enqueue(userId, snapshot, reason) end
function SaveHost:commit(userId, snapshot, reason) return self:enqueue(userId, snapshot, reason) end

function SaveHost:resolve_request(player, data, kind, requestId) return SaveOps.resolve_request(self, player, data, kind, requestId) end
function SaveHost:next_operation(player, kind) return SaveOps.next_operation(self, player, kind) end
function SaveHost:execute(player, data, operation, transform, done) return SaveOps.execute(self, player, data, operation, transform, done) end
function SaveHost:apply_temporary(userId, data, patch, done) return SaveOps.apply_temporary(self, userId, data, patch, done) end
function SaveHost:save_explicit(userId, data, done) return SaveOps.save_explicit(self, userId, data, done) end
function SaveHost:read_explicit(userId, data, done) return SaveOps.read_explicit(self, userId, data, done) end
function SaveHost:select_next_slot(userId, slot, done) return SaveOps.select_next_slot(self, userId, slot, done) end
function SaveHost:set_autosave_paused(userId, paused) return SaveOps.set_autosave_paused(self, userId, paused) end
function SaveHost:reset_state(userId, data, persist, done) return SaveOps.reset_state(self, userId, data, persist, done) end

function SaveHost:release_session(userId, player)
    local s = self.sessions[userId]
    if not s or player and s.Player ~= player then return end
    s.leaving = true
    self:after_idle(userId, function() if self.sessions[userId] == s then self.sessions[userId] = nil end end)
end

function SaveHost:save_leaving(player, data)
    local s = self.sessions[player.UserId]
    if not s or s.Player ~= player or s.data ~= data then return end
    if data and data.inited then
        local ok, pos = EngineRead.read_player_position(player, 'SaveHost.save_leaving')
        if type(data.note_safe_point) == 'function' then
            data:note_safe_point(ok and pos or nil, self.zone_snapshot)
        end
        self:save(player.UserId, data:serialize(), 'leave')
    end
end

local function resolve_players(host)
    if type(host.get_players) == 'function' then
        return host.get_players()
    end
    if host.player_data and type(host.player_data.active_players) == 'function' then
        return host.player_data:active_players()
    end
    return nil
end

local function flush_players_save(host, reason)
    if not host.player_data then return end
    local players = resolve_players(host)
    if type(players) ~= 'table' then return end
    for _, player in ipairs(players) do
        local data = host.player_data:get_data_inst(player)
        if data then
            local ok, pos = EngineRead.read_player_position(player, 'SaveHost.flush_players_save')
            if data.inited and type(data.note_safe_point) == 'function' then
                data:note_safe_point(ok and pos or nil, host.zone_snapshot)
            end
            host:save(player.UserId, data:serialize(), reason)
        end
    end
end

local function read_now(host)
    local clock = host.clock
    if type(clock) == 'table' and type(clock.now) == 'function' then
        return clock.now()
    end
    if type(clock) == 'function' then
        return clock()
    end
    return nil
end

function SaveHost:update()
    for userId in pairs(self.pending) do self:drain(userId) end
    local now = read_now(self)
    if now == nil then error('[SaveHost] clock 未注入') end
    local interval = cfg().AutosaveSec
    if not interval or interval <= 0 then return end
    if not self.next_autosave_at then self.next_autosave_at = now + interval return end
    if now < self.next_autosave_at then return end
    self.next_autosave_at = now + interval
    flush_players_save(self, 'autosave')
end

function SaveHost:start()
    if self._bind_to_close_registered then return end
    local ok, err = pcall(function()
        game:BindToClose(function()
            if next(self.sessions) == nil and not self.player_data then return end
            flush_players_save(self, 'shutdown')
            for _ = 1, 25 do
                if next(self.pending) == nil and next(self.flying) == nil then return end
                for userId in pairs(self.pending) do self:drain(userId) end
                SaveStore.task_service():Wait(1)
            end
            print('[SaveHost] 关服刷新未排空，请核对台账')
        end)
    end)
    if ok then
        self._bind_to_close_registered = true
    else
        print('[SaveHost] BindToClose 绑定失败', tostring(err))
    end
end

function SaveHost:stop()
    self.ledger = {}
    self.pending = {}
    self.flying = {}
    self.sessions = {}
    self.waiters = {}
    self.next_autosave_at = nil
    self.counter = nil
    self.QaSlot = nil
    self.slot_pinned = nil
    self.store_checked = nil
    self.Store = nil
    self.World = nil
    self.player_data = nil
    self.clock = nil
    self.get_players = nil
    self.on_ready = nil
    self.zone_snapshot = nil
end

return SaveHost
