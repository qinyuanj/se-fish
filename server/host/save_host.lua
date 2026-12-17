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
---@field World any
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
    return {
        currentSlot = s.current, nextSlot = s.next, autosavePaused = s.paused,
        loadState = s.State or 'pending', error = s.Error, revision = s.revision, epoch = s.epoch,
    }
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
    if not self.flying[userId] and not self.pending[userId] then SaveStore.callback('AfterIdle', userId, fn); return end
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

local function forward(target, name)
    local fn = target[name]
    return function(self, ...) return fn(self, ...) end
end

function SaveHost.estimate_size(_self, value) return SaveStore.estimate_size(value) end
function SaveHost.within_budget(_self, snapshot) return SaveStore.within_budget(snapshot) end
SaveHost.with_retry = forward(SaveStore, 'with_retry')
SaveHost.load = forward(SaveStore, 'load')
SaveHost.note_write = forward(SaveStore, 'note_write')
SaveHost.restore_landing = forward(SaveStore, 'restore_landing')
SaveHost.load_into = forward(SaveStore, 'load_into')
SaveHost.write_job = forward(SaveStore, 'write_job')
SaveHost.drain = forward(SaveStore, 'drain')
SaveHost.enqueue = forward(SaveStore, 'enqueue')

local function enqueue_snapshot(self, userId, snapshot, reason)
    return self:enqueue(userId, snapshot, reason)
end
SaveHost.save = enqueue_snapshot
SaveHost.commit = enqueue_snapshot

SaveHost.resolve_request = forward(SaveOps, 'resolve_request')
SaveHost.next_operation = forward(SaveOps, 'next_operation')
SaveHost.execute = forward(SaveOps, 'execute')
SaveHost.apply_temporary = forward(SaveOps, 'apply_temporary')
SaveHost.save_explicit = forward(SaveOps, 'save_explicit')
SaveHost.read_explicit = forward(SaveOps, 'read_explicit')
SaveHost.select_next_slot = forward(SaveOps, 'select_next_slot')
SaveHost.set_autosave_paused = forward(SaveOps, 'set_autosave_paused')
SaveHost.reset_state = forward(SaveOps, 'reset_state')
SaveHost.wipe_and_restart = forward(SaveOps, 'wipe_and_restart')

function SaveHost:release_session(userId, player)
    local s = self.sessions[userId]
    if not s or player and s.Player ~= player then return end
    s.leaving = true
    self:after_idle(userId, function() if self.sessions[userId] == s then self.sessions[userId] = nil end end)
end

local function note_safe_spot(host, player, data, context)
    local ok, pos = EngineRead.read_player_position(player, context)
    if data.inited and type(data.note_safe_spot) == 'function' then
        data:note_safe_spot(ok and pos or nil, host.zone_snapshot)
    end
end

function SaveHost:save_leaving(player, data)
    local s = self.sessions[player.UserId]
    if not s or s.Player ~= player or s.data ~= data then return end
    if data and data.inited then
        note_safe_spot(self, player, data, 'SaveHost.save_leaving')
        self:save(player.UserId, data:serialize(), 'leave')
    end
end

local function flush_players_save(host, reason)
    if not host.player_data then return end
    local players = type(host.get_players) == 'function' and host.get_players()
        or (type(host.player_data.active_players) == 'function' and host.player_data:active_players())
        or nil
    if type(players) ~= 'table' then return end
    for _, player in ipairs(players) do
        local data = host.player_data:get_data_inst(player)
        if data then
            note_safe_spot(host, player, data, 'SaveHost.flush_players_save')
            host:save(player.UserId, data:serialize(), reason)
        end
    end
end

local function read_now(host)
    local clock = host.clock
    if type(clock) == 'table' and type(clock.now) == 'function' then return clock.now() end
    if type(clock) == 'function' then return clock() end
    return nil
end

function SaveHost:update()
    for userId in pairs(self.pending) do self:drain(userId) end
    local now = read_now(self)
    if now == nil then error('[SaveHost] clock 未注入') end
    local interval = cfg().AutosaveSec
    if not interval or interval <= 0 then return end
    if not self.next_autosave_at then self.next_autosave_at = now + interval; return end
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

local RESET_NIL_KEYS = {
    'next_autosave_at', 'counter', 'QaSlot', 'slot_pinned', 'store_checked',
    'Store', 'World', 'player_data', 'clock', 'get_players', 'on_ready', 'zone_snapshot',
}

function SaveHost:stop()
    self.ledger, self.pending, self.flying, self.sessions, self.waiters = {}, {}, {}, {}, {}
    for _, key in ipairs(RESET_NIL_KEYS) do self[key] = nil end
end

return SaveHost
