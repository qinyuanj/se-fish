local GameCfg = require('common.game_cfg')
local Protocol = require('common.protocol')
local Records = require('common.records')
local Adapter = require('server.data.records_adapter')
local SignalRouter = require('server.host.world_signal_router')

---@class WorldRecordsHost
---@field adapter table
---@field cache table
---@field pending table
---@field reading table
---@field last_seq table
---@field last_seq_players table
---@field stats table
---@field player_data any
---@field remote any
---@field task_service any
local Mgr = {
    adapter = Adapter, cache = {}, pending = {}, reading = {}, last_seq = {}, last_seq_players = {},
    stats = { writes = 0, merged = 0, failures = 0, retries = 0, dropped = 0, rejected = 0 },
}

local isValidPlayer = SignalRouter.is_valid_player
local function validPlayerId(player) return Records.valid_user_id(isValidPlayer(player) and player.UserId or nil) end
local function is_finite(value) return type(value) == 'number' and value == value and math.abs(value) ~= math.huge end

local function read_now(self)
    local clock = type(self) == 'table' and self.clock or nil
    if type(clock) ~= 'table' or type(clock.now) ~= 'function' then
        error('[WorldRecords] 未注入有效时钟（需包含 clock.now）', 3)
    end
    local ok, value = pcall(clock.now)
    if ok and is_finite(value) then return value end
    print('[WorldRecords] 读取时钟失败', tostring(value))
    return nil
end

function Mgr:note_landing(player, fishId, weight)
    local function reject(detail, reason)
        self.stats.rejected = self.stats.rejected + 1
        print('[WorldRecords] 全服纪录拒收', player and player.UserId, tostring(fishId), detail, tostring(reason))
        return false, reason
    end
    if type(fishId) ~= 'string' or not GameCfg.Fish[fishId] then return reject('unknown-fish', 'fish') end
    if not validPlayerId(player) then return reject('bad-player', 'player') end
    local scaled, reason = Records.scale(weight)
    if not scaled then return reject('weight=' .. tostring(weight), reason) end
    local entry = Records.entry(scaled, player.UserId, player.Name)
    if not entry then return reject('entry', 'invalid') end

    ---@type table<string, any>
    local pending = self.pending[fishId]
    if pending and pending.entry then
        self.stats.merged = self.stats.merged + 1
        if Records.wins(entry, pending.entry) then pending.entry = entry end
        return true, 'merged'
    end
    local current = read_now(self)
    if current == nil then return false, 'clock' end
    local dueAt = current + GameCfg.Records.FlushIntervalSec
    if pending then
        pending.entry, pending.attempts, pending.dueAt = entry, 0, dueAt
    else
        self.pending[fishId] = { entry = entry, attempts = 0, dueAt = dueAt }
    end
    return true, 'queued'
end

function Mgr:update()
    local current = read_now(self); if current == nil then return end
    for fishId, pending in pairs(self.pending) do
        if pending.entry and pending.dueAt and current >= pending.dueAt then self:flush(fishId) end
    end
end

function Mgr:cache_set(fishId, entry, failed)
    local current = read_now(self); if current == nil then return false end
    self.cache[fishId] = { entry = Records.valid(entry), at = current, failed = failed }
    return true
end

function Mgr:fresh(cached)
    if type(cached) ~= 'table' or not is_finite(cached.at) then return false end
    local current = read_now(self); if current == nil then return false end
    local age = current - cached.at
    if age < 0 then return false end
    return age < ((cached.failed or not cached.entry) and GameCfg.Records.MissCacheTtlSec or GameCfg.Records.HolderCacheTtlSec)
end

function Mgr:flush(fishId)
    local pending = self.pending[fishId]
    if not pending or not pending.entry or pending.writing then return end
    local entry = pending.entry
    local cached = self.cache[fishId]
    if cached and not cached.failed and not Records.wins(entry, cached.entry) then
        pending.entry = nil
        self.pending[fishId] = nil
        return
    end
    local task = self.task_service
    if not task then return end
    pending.entry = nil
    pending.writing = true
    task:Spawn(function()
        local ok, won, saved, kind = self.adapter:submit(fishId, function(current)
            return Records.wins(entry, current) and entry or nil
        end)
        pending.writing = false
        if ok then
            self.stats.writes = self.stats.writes + (won and 1 or 0)
            pending.attempts = 0
            if saved then self:cache_set(fishId, saved, nil) end
            if not pending.entry then self.pending[fishId] = nil; return end
            local current = read_now(self)
            if current ~= nil then pending.dueAt = current + GameCfg.Records.FlushIntervalSec end
            return
        end
        self.stats.failures = self.stats.failures + 1
        pending.attempts = pending.attempts + 1
        if not pending.entry or Records.wins(entry, pending.entry) then pending.entry = entry end
        if pending.attempts > GameCfg.Records.MaxRetries then
            self.stats.dropped = self.stats.dropped + 1; self.pending[fishId] = nil
            print('[WorldRecords] 全服纪录提交放弃（重试耗尽）', fishId, entry.w, entry.u, tostring(kind))
            return
        end
        self.stats.retries = self.stats.retries + 1
        local current = read_now(self)
        if current ~= nil then pending.dueAt = current + GameCfg.Records.RetryDelaySec end
        print('[WorldRecords] 全服纪录提交失败，稍后重试', fishId, entry.w, entry.u, tostring(kind))
    end)
end

function Mgr:state(fishId)
    local cached = self.cache[fishId]
    if not cached then return { state = 'unavailable', fishId = fishId, error = 'cold' } end
    if cached.entry then
        ---@type table<string, any>
        local state = Records.state(cached.entry)
        state.fishId, state.stale = fishId, cached.failed ~= nil
        return state
    end
    if cached.failed then return { state = 'unavailable', fishId = fishId, error = cached.failed } end
    return { state = 'missing', fishId = fishId }
end

function Mgr:read(fishId, done)
    if type(fishId) ~= 'string' or not GameCfg.Fish[fishId] then
        if done then done({ state = 'unavailable', fishId = fishId, error = 'unknown-fish' }) end
        return
    end
    local cached = self.cache[fishId]
    if cached and self:fresh(cached) then
        if done then done(self:state(fishId)) end
        return
    end
    local waiting = self.reading[fishId]
    if waiting then
        if done then waiting[#waiting + 1] = done end
        return
    end
    local task = self.task_service
    if not task then
        if done then done({ state = 'unavailable', fishId = fishId, error = 'missing-task' }) end
        return
    end
    self.reading[fishId] = done and { done } or {}
    task:Spawn(function()
        local ok, entry, kind = self.adapter:read(fishId)
        local waiters = self.reading[fishId] or {}
        self.reading[fishId] = nil
        local state
        if ok then
            if self:cache_set(fishId, entry, nil) then
                state = self:state(fishId)
            else
                local valid = Records.valid(entry)
                if valid then
                    state = Records.state(valid) ---@type table
                    state.fishId, state.stale = fishId, false
                else
                    state = { state = 'missing', fishId = fishId }
                end
            end
        else
            print('[WorldRecords] 全服纪录读取失败', fishId, tostring(kind))
            local previous = self.cache[fishId]
            if self:cache_set(fishId, previous and previous.entry or nil, kind) then
                state = self:state(fishId)
            elseif previous and previous.entry then
                state = Records.state(previous.entry) ---@type table
                state.fishId, state.stale = fishId, true
            else
                state = { state = 'unavailable', fishId = fishId, error = kind }
            end
        end
        for _, callback in ipairs(waiters) do callback(state) end
    end)
end

function Mgr:on_player_removing(player)
    if isValidPlayer(player) then
        self.last_seq[player.UserId] = nil
        if self.last_seq_players then self.last_seq_players[player.UserId] = nil end
    end
end

function Mgr:handle(player, payload)
    if not validPlayerId(player) or type(payload) ~= 'table' then return end
    local fishId, seq = payload.fishId, payload.seq
    if type(seq) ~= 'number' or seq ~= math.floor(seq) or seq < 1 or seq > 2147483647 then return end
    local last = self.last_seq[player.UserId]
    local owner = self.last_seq_players and self.last_seq_players[player.UserId]
    if last and (owner == nil or owner == player) and seq <= last then return end
    self.last_seq[player.UserId] = seq
    if self.last_seq_players then self.last_seq_players[player.UserId] = player end
    self:read(fishId, function(state)
        state.seq = seq
        self:reconcile(player, state)
        local re = self.remote and self.remote:get_re(Protocol.S2C.RecordsState)
        if re then re:FireClient(player, state) end
    end)
end

function Mgr:reconcile(player, state)
    if state.state == 'unavailable' then return end
    local data = self.player_data and self.player_data:get_data_inst(player)
    local best = data and data.personal_best_scaled and data:personal_best_scaled(state.fishId)
    if not best or (state.state == 'ok' and best <= state.scaled) then return end
    self:note_landing(player, state.fishId, Records.unscale(best))
end

function Mgr.mount(scope, world, opts)
    opts = type(opts) == 'table' and opts or {}
    local clock = opts.clock or (type(world) == 'table' and world.clock or nil)
    if type(clock) ~= 'table' or type(clock.now) ~= 'function' or type(clock.on_second) ~= 'table' then
        error('[WorldRecords] mount 需要注入有效的 clock（含 now 与 on_second）', 2)
    end
    local remote = opts.remote
    local session = setmetatable({
        adapter = setmetatable({ checked = false, holder = nil }, { __index = Adapter }),
        cache = {}, pending = {}, reading = {}, last_seq = {}, last_seq_players = {},
        stats = { writes = 0, merged = 0, failures = 0, retries = 0, dropped = 0, rejected = 0 },
        player_data = opts.player_data, clock = clock, remote = remote, task_service = opts.task_service,
    }, { __index = Mgr })
    world.records = session
    local re = remote and remote:get_re(Protocol.C2S.RecordsRequest)
    if re and re.OnServerEvent then
        SignalRouter.bind_world(scope, re.OnServerEvent, session, function(player, payload)
            if remote.check_recd and remote:check_recd(player, Protocol.C2S.RecordsRequest, GameCfg.Records.RequestCooldownSec) then return end
            session:handle(player, payload)
        end)
    end
    scope:subscribe(clock.on_second, function() session:update() end)
    scope:on_cleanup(function()
        session.last_seq, session.last_seq_players = {}, {}
        if world.records == session then world.records = nil end
    end)
    return session
end

return Mgr