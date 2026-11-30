local GameCfg = require('common.game_cfg')
local Records = require('common.records')
local Adapter = require('server.data.records_adapter')
local SignalRouter = require('server.host.world_signal_router')
local is_finite ---@type fun(value: any): boolean
local read_now ---@type fun(self: table): number|nil
local resolve_read_state ---@type fun(self: table, fishId: string, ok: boolean, entry: any, kind: any): table
---@class WorldRecordsHost
---@field adapter table
---@field cache table
---@field pending table
---@field reading table
---@field last_seq table
---@field last_seq_players table
---@field stats table
---@field player_data any
local Mgr = {
    adapter = Adapter,
    cache = {},
    pending = {},
    reading = {},
    last_seq = {},
    last_seq_players = {},
    stats = { writes = 0, merged = 0, failures = 0, retries = 0, dropped = 0, rejected = 0 },
}

local function cfg() return GameCfg.Records end
local function task() return game:GetService('Task') end
-- 时钟通过 Mgr.mount 显式注入 session.clock（见文末 read_now）

local isValidPlayer = SignalRouter.is_valid_player

local function validPlayerId(player)
    local userId = isValidPlayer(player) and player.UserId or nil
    return Records.valid_user_id(userId)
end

local function reject(self, player, fishId, detail, reason)
    self.stats.rejected = self.stats.rejected + 1
    print('[WorldRecords] 全服纪录拒收', player and player.UserId, tostring(fishId), detail, tostring(reason))
    return false, reason
end

--- 校验鱼种与玩家并算出待写入条目；失败时把拒收细节一并带回。
---@return table|nil entry, string|nil detail, string|nil reason
local function scaled_entry(player, fishId, weight)
    if type(fishId) ~= 'string' or not GameCfg.Fish[fishId] then
        return nil, 'unknown-fish', 'fish'
    end
    if not validPlayerId(player) then
        return nil, 'bad-player', 'player'
    end
    local scaled, reason = Records.scale(weight)
    if not scaled then
        return nil, 'weight=' .. tostring(weight), reason
    end
    local entry = Records.entry(scaled, player.UserId, player.Name)
    if not entry then return nil, 'entry', 'invalid' end
    return entry, nil, nil
end

--- 已有待提交条目：按「更好者胜」就地合并。
local function merge_into_pending(self, pending, entry)
    self.stats.merged = self.stats.merged + 1
    if Records.wins(entry, pending.entry) then pending.entry = entry end
    return true, 'merged'
end

--- 把条目挂进待提交位（无占位则新建），并排好下一次刷新时刻。
local function queue_pending(self, fishId, entry, pending)
    local current = read_now(self)
    if current == nil then return false, 'clock' end
    local dueAt = current + cfg().FlushIntervalSec
    if pending then
        pending.entry, pending.attempts, pending.dueAt = entry, 0, dueAt
        return true, 'queued'
    end
    self.pending[fishId] = { entry = entry, attempts = 0, dueAt = dueAt }
    return true, 'queued'
end

function Mgr:note_landing(player, fishId, weight)
    local entry, detail, reason = scaled_entry(player, fishId, weight)
    if not entry then
        return reject(self, player, fishId, detail, reason)
    end
    ---@type table<string, any>
    local pending = self.pending[fishId]
    if pending and pending.entry then
        return merge_into_pending(self, pending, entry)
    end
    return queue_pending(self, fishId, entry, pending)
end

function Mgr:update()
    local current = read_now(self); if current == nil then return end
    for fishId, pending in pairs(self.pending) do if pending.entry and pending.dueAt and current >= pending.dueAt then self:flush(fishId) end end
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
    if cached.failed or not cached.entry then return age < cfg().MissCacheTtlSec end
    return age < cfg().HolderCacheTtlSec
end

--- 缓存里已有更好成绩时这次提交没必要发。
local function superseded_by_cache(self, fishId, entry)
    local cached = self.cache[fishId]
    if not cached then return false end
    if cached.failed then return false end
    return not Records.wins(entry, cached.entry)
end

--- 提交成功：累计写入数、清空重试次数、刷新缓存与下次刷新时刻。
local function on_submit_ok(self, fishId, pending, won, saved)
    self.stats.writes = self.stats.writes + (won and 1 or 0)
    pending.attempts = 0
    if saved then self:cache_set(fishId, saved, nil) end
    if not pending.entry then
        self.pending[fishId] = nil
        return
    end
    local current = read_now(self)
    if current ~= nil then pending.dueAt = current + cfg().FlushIntervalSec end
end

--- 提交失败：累计重试次数，超过上限就放弃这条纪录。
local function on_submit_fail(self, fishId, pending, entry, kind)
    self.stats.failures = self.stats.failures + 1
    pending.attempts = pending.attempts + 1
    if not pending.entry or Records.wins(entry, pending.entry) then pending.entry = entry end
    if pending.attempts > cfg().MaxRetries then
        self.stats.dropped = self.stats.dropped + 1; self.pending[fishId] = nil
        print('[WorldRecords] 全服纪录提交放弃（重试耗尽）', fishId, entry.w, entry.u, tostring(kind))
        return
    end
    self.stats.retries = self.stats.retries + 1
    local current = read_now(self); if current ~= nil then pending.dueAt = current + cfg().RetryDelaySec end
    print('[WorldRecords] 全服纪录提交失败，稍后重试', fishId, entry.w, entry.u, tostring(kind))
end

--- 真正发一次提交；回调里按成败分流出去。
local function run_submit(self, fishId, pending, entry)
    pending.writing = true
    task():Spawn(function()
        local ok, won, saved, kind = self.adapter:Submit(fishId, function(current)
            if not Records.wins(entry, current) then return nil end
            return entry
        end)
        pending.writing = false
        if ok then
            on_submit_ok(self, fishId, pending, won, saved)
            return
        end
        on_submit_fail(self, fishId, pending, entry, kind)
    end)
end

function Mgr:flush(fishId)
    local pending = self.pending[fishId]
    if not pending or not pending.entry or pending.writing then return end
    local entry = pending.entry
    pending.entry = nil
    if superseded_by_cache(self, fishId, entry) then
        if not pending.entry then self.pending[fishId] = nil end
        return
    end
    run_submit(self, fishId, pending, entry)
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

--- 只有已知鱼种才是有效读请求。
local function known_fish(fishId)
    if type(fishId) ~= 'string' then return false end
    return GameCfg.Fish[fishId] ~= nil
end

--- 有回调就回包；没有回调时只把请求丢掉。
local function deliver(done, state)
    if not done then return end
    done(state)
end

--- 缓存命中（还没过期）时可以直接用缓存回包。
local function is_fresh_cached(self, fishId)
    local cached = self.cache[fishId]
    if not cached then return false end
    return self:fresh(cached)
end

--- 起一次远端读取；同鱼种的并发请求挂到同一张等待表上。
local function fetch_remote(self, fishId, done)
    self.reading[fishId] = done and { done } or {}
    task():Spawn(function()
        local ok, entry, kind = self.adapter:read(fishId)
        local waiters = self.reading[fishId] or {}
        self.reading[fishId] = nil
        local state = resolve_read_state(self, fishId, ok, entry, kind)
        if not ok then
            print('[WorldRecords] 全服纪录读取失败', fishId, tostring(kind))
        end
        -- 若时钟失败导致 cache_set 拒绝写入，则保留原有缓存年龄
        -- 不以 0 污染缓存时间戳
        -- 同时向本次等待者返回准确状态
        -- 确保调用方不拿到误判新鲜的数据
        for _, callback in ipairs(waiters) do callback(state) end
    end)
end

function Mgr:read(fishId, done)
    if not known_fish(fishId) then
        return deliver(done, { state = 'unavailable', fishId = fishId, error = 'unknown-fish' })
    end
    if is_fresh_cached(self, fishId) then
        return deliver(done, self:state(fishId))
    end
    local waiting = self.reading[fishId]
    if waiting then
        if done then waiting[#waiting + 1] = done end
        return
    end
    fetch_remote(self, fishId, done)
end

function Mgr:on_player_removing(player)
    if isValidPlayer(player) then
        self.last_seq[player.UserId] = nil
        if self.last_seq_players then self.last_seq_players[player.UserId] = nil end
    end
end

--- 请求 seq 必须是 1..2147483647 的整数。
local function valid_seq(seq)
    if type(seq) ~= 'number' then return false end
    if seq ~= math.floor(seq) then return false end
    if seq < 1 then return false end
    return seq <= 2147483647
end

--- seq 必须比上次大；换了玩家就重新开窗。
local function accept_seq(self, player, seq)
    local last = self.last_seq[player.UserId]
    local owner = self.last_seq_players and self.last_seq_players[player.UserId]
    if not last then return true end
    if owner ~= nil and owner ~= player then return true end
    return seq > last
end

--- 记住本条请求的 seq 与属主。
local function remember_seq(self, player, seq)
    self.last_seq[player.UserId] = seq
    if self.last_seq_players then self.last_seq_players[player.UserId] = player end
end

--- 回包：先和本地个人最好对齐，再推给客户端。
local function reply_state(self, player, seq, state)
    state.seq = seq
    self:reconcile(player, state)
    local re = _G.REUtil and _G.REUtil:get_re('RecordsState')
    if re then re:FireClient(player, state) end
end

-- 读到什么回什么（含 'unavailable'），绝不回客户端臆造或本地缓存里已经过期的「确定值」。
-- seq 单调递增才受理：重放/乱序的旧包不产生第二次回包。
function Mgr:handle(player, payload)
    if not validPlayerId(player) then return end
    if type(payload) ~= 'table' then return end
    local fishId, seq = payload.fishId, payload.seq
    if not valid_seq(seq) then return end
    if not accept_seq(self, player, seq) then return end
    remember_seq(self, player, seq)
    self:read(fishId, function(state)
        reply_state(self, player, seq, state)
    end)
end

function Mgr:reconcile(player, state)
    if state.state == 'unavailable' then return end
    local data = self.player_data and self.player_data:get_data_inst(player)
    local best = data and data.PersonalBestScaled and data:PersonalBestScaled(state.fishId)
    if not best then return end
    if state.state == 'ok' and best <= state.scaled then return end
    self:note_landing(player, state.fishId, Records.unscale(best))
end

--- 归一化入参。
local function normalize_opts(opts)
    if type(opts) ~= 'table' then return {} end
    return opts
end

--- 时钟既可以从 opts 注入，也可以挂在 world 上。
local function resolve_clock(world, opts)
    local clock = opts.clock
    if clock then return clock end
    if type(world) ~= 'table' then return nil end
    return world.clock
end

--- 新会话：一份独立的缓存、队列与统计。
local function new_session(opts, clock)
    local adapter = setmetatable({ checked = false, holder = nil }, { __index = Adapter })
    return setmetatable({
        adapter = adapter, cache = {}, pending = {}, reading = {}, last_seq = {}, last_seq_players = {},
        stats = { writes = 0, merged = 0, failures = 0, retries = 0, dropped = 0, rejected = 0 },
        player_data = opts.player_data,
        clock = clock,
    }, { __index = Mgr })
end

--- 绑定客户端读纪录请求。
local function bind_requests(scope, session)
    SignalRouter.bind_world(scope, _G.REUtil:get_re('RecordsRequest').OnServerEvent, session, function(player, payload)
        if _G.REUtil:check_recd(player, 'RecordsRequest', cfg().RequestCooldownSec) then return end
        session:handle(player, payload)
    end)
end

function Mgr.mount(scope, world, opts)
    opts = normalize_opts(opts)
    local clock = resolve_clock(world, opts)
    if type(clock) ~= 'table' or type(clock.now) ~= 'function' or type(clock.on_second) ~= 'table' then
        error('[WorldRecords] mount 需要注入有效的 clock（含 now 与 on_second）', 2)
    end
    local session = new_session(opts, clock)
    world.records = session
    bind_requests(scope, session)
    scope:subscribe(clock.on_second, function() session:update() end)
    scope:on_cleanup(function()
        session.last_seq = {}
        session.last_seq_players = {}
        if world.records == session then world.records = nil end
    end)
    return session
end

is_finite = function(value)
    return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

read_now = function(self)
    local clock = type(self) == 'table' and self.clock or nil
    if type(clock) ~= 'table' or type(clock.now) ~= 'function' then
        error('[WorldRecords] 未注入有效时钟（需包含 clock.now）', 3)
    end
    local ok, value = pcall(clock.now)
    if ok and is_finite(value) then
        return value
    end
    print('[WorldRecords] 读取时钟失败', tostring(value))
    return nil
end

resolve_read_state = function(self, fishId, ok, entry, kind)
    if ok then
        if self:cache_set(fishId, entry, nil) then
            return self:state(fishId)
        end
        local valid = Records.valid(entry)
        if valid then
            local state = Records.state(valid) ---@type table
            state.fishId, state.stale = fishId, false
            return state
        end
        return { state = 'missing', fishId = fishId }
    end
    local previous = self.cache[fishId]
    if self:cache_set(fishId, previous and previous.entry or nil, kind) then
        return self:state(fishId)
    end
    if previous and previous.entry then
        local state = Records.state(previous.entry) ---@type table
        state.fishId, state.stale = fishId, true
        return state
    end
    return { state = 'unavailable', fishId = fishId, error = kind }
end

return Mgr
