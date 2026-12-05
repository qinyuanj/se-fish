local GameCfg = require('common.rules.game_cfg')
local FishCatch = require('common.rules.fish_catch')
local Protocol = require('common.rules.protocol')
local Records = require('common.rules.records')
local RemoteSend = require('server.host.remote_send')
local SignalRouter = require('server.host.world_signal_router')

---@class PlayerCompendiumHost
---@field queues table<any, any>
---@field last_seq table<any, any>
---@field KIND string
---@field max_queue integer
---@field player_data any
---@field Save any
---@field Quest any
---@field Records any
---@field remote any
local Mgr = { queues = {}, last_seq = {}, KIND = 'compendium-land', max_queue = 16 }
local isValidPlayer = SignalRouter.is_valid_player

local function shallow_copy(value)
    local out = {}
    for k, v in pairs(value or {}) do out[k] = v end
    return out
end

local function compendium_entry(extra)
    local entry = extra.compendium
    entry.weights = entry.weights or {}
    entry.unlocked = entry.unlocked or {}
    entry.catches = entry.catches or {}
    entry.total = entry.total or 0
    return entry
end

--- 玩家的存档实例；未注入 player_data 时为 nil。
local function player_data_of(self, player)
    local player_data = self.player_data
    if not player_data then return nil end
    return player_data:get_data_inst(player)
end

--- 图鉴容器；存档未就绪时为 nil。
local function compendium_of(data)
    if not data then return nil end
    local extra = data.extra
    if not extra then return nil end
    return extra.compendium
end

--- 存档未就绪时的对外状态：加载中与不可用分开。
local function pending_state(data)
    if data and data.load_state == 'loading' then return 'loading' end
    return 'unavailable'
end

--- 全图鉴完成标记；无 achievements 时保持 nil，与旧实现一致。
local function completed_of(extra)
    local achievements = extra and extra.achievements
    if not achievements then return nil end
    return achievements.final == true
end

function Mgr:snapshot(player)
    local data = player_data_of(self, player)
    local entry = compendium_of(data)
    if not data or not entry or data.load_state ~= 'ready' then
        return { state = pending_state(data), unlocked = {}, catches = {}, weights = {}, total = 0 }
    end
    ---@type table<string, any>
    local extra = data.extra
    return { unlocked = shallow_copy(entry.unlocked), catches = shallow_copy(entry.catches),
        weights = shallow_copy(entry.weights), total = entry.total or 0, state = 'ready',
        completed = completed_of(extra) }
end

--- 请求 seq 必须是 1..2147483647 的整数。
local function valid_seq(seq)
    if type(seq) ~= 'number' then return false end
    if seq ~= math.floor(seq) then return false end
    if seq < 1 then return false end
    return seq <= 2147483647
end

--- 同一玩家在同一会话内 seq 必须单调递增；换人重建会话时重新开窗。
local function accept_seq(self, player, seq)
    local last = self.last_seq[player.UserId]
    if not last then return true end
    if last.player ~= player then return true end
    return seq > last.seq
end

function Mgr:handle(player, payload)
    if not isValidPlayer(player) or not Records.valid_user_id(player.UserId) then return end
    if type(payload) ~= 'table' then return end
    local seq = payload.seq
    if not valid_seq(seq) then return end
    if not accept_seq(self, player, seq) then return end
    self.last_seq[player.UserId] = { player = player, seq = seq }
    ---@type table<string, any>
    local state = self:snapshot(player)
    state.seq = seq
    RemoteSend.fire_client(self.remote, Protocol.S2C.CompendiumState, player, state, 'PlayerCompendium.handle')
end

function Mgr.weight(_self, fishId, mult)
    local species = GameCfg.Fish[fishId]
    return species and FishCatch.weight(species, mult) or nil
end

local function apply(draft, event, weight)
    local entry = compendium_entry(draft.extra)
    local previous = entry.weights[event.fishId]
    local record = previous == nil or weight > previous
    entry.unlocked[event.fishId] = true
    entry.catches[event.fishId] = (entry.catches[event.fishId] or 0) + 1
    if record then entry.weights[event.fishId] = weight end
    entry.total = entry.total + 1
    return { fishId = event.fishId, weight = weight, best = entry.weights[event.fishId],
        record = record, count = entry.catches[event.fishId], total = entry.total }
end

--- reelSerial 必须是 >= 1 的整数（与落账事件的幂等键一致）。
local function valid_reel_serial(serial)
    if type(serial) ~= 'number' then return false end
    if serial ~= math.floor(serial) then return false end
    return serial >= 1
end

--- 该轮次是否已经在队列里。
local function queued_duplicate(queue, reelSerial)
    for _, queued in ipairs(queue.events) do
        if queued.reelSerial == reelSerial then return true end
    end
    return false
end

--- 取玩家队列；缺失或换了玩家时重建（旧队列随旧会话一起丢弃）。
local function player_queue(self, player)
    local queue = self.queues[player.UserId]
    if queue and queue.player == player then return queue end
    queue = { player = player, events = {} }
    self.queues[player.UserId] = queue
    return queue
end

--- 入队；返回拒绝原因，成功时回 nil。
local function enqueue_landing(queue, event, max_queue)
    if queued_duplicate(queue, event.reelSerial) then return 'duplicate' end
    if #queue.events >= max_queue then return 'busy' end
    queue.events[#queue.events + 1] = { reelSerial = event.reelSerial,
        fishId = event.fishId, mult = event.mult }
    return nil
end

--- 入队后立刻尝试落账；重放与非法请求要把拒绝原因回给调用方。
local function settle_drain(self, player)
    local mode = self:drain(player)
    if mode == 'replay' or mode == 'invalid' then return false, mode end
    return true
end

function Mgr:record_landing(player, event)
    if not player or type(event) ~= 'table' then return false, 'invalid' end
    local weight = self:weight(event.fishId, event.mult)
    if not weight then return false, 'invalid' end
    if not valid_reel_serial(event.reelSerial) then return false, 'invalid' end
    local rejection = enqueue_landing(player_queue(self, player), event, self.max_queue)
    if rejection then return false, rejection end
    return settle_drain(self, player)
end

local function finish_leave(queue)
    if queue and queue.leaving and not queue.writing and #queue.events == 0 then
        local done = queue.leave
        queue.leave = nil
        if done then done() end
    end
end

function Mgr:flush_before_leave(player, done)
    local queue = player and self.queues[player.UserId]
    if not queue or queue.player ~= player or (#queue.events == 0 and not queue.writing) then return false end
    queue.leaving, queue.leave = true, done
    self:drain(player)
    finish_leave(queue)
    return true
end

--- 可继续落账的队列：玩家一致且当前不在写入中。
local function writable_queue(self, player)
    local queue = self.queues[player.UserId]
    if not queue then return nil end
    if queue.player ~= player then return nil end
    if queue.writing then return nil end
    return queue
end

--- 只有「本轮唯一事件」才把拒绝原因回给调用方，避免批量入队时误报。
local function settle_result(onlyEvent, mode)
    return onlyEvent and mode or nil
end

--- 提交成功后通知任务系统刷新已落账进度。
local function notify_committed(self, player, data)
    local quest = self.Quest
    if not (quest and quest.refresh_committed) then return end
    quest:refresh_committed(player, data)
end

--- 提交成功后把全服纪录联动出去。
local function note_record(self, player, result)
    if not result.record then return end
    local records = self.Records
    if not records then return end
    records:note_landing(player, result.fishId, result.weight)
end

--- 落账草稿里记一笔「钓到」事实，供任务推进。
local function record_quest_fact(self, draft, event)
    local quest = self.Quest
    if not (quest and quest.record_fact) then return end
    quest:record_fact(draft, 'Land', { itemId = event.fishId,
        eventId = 'reel:' .. tostring(event.reelSerial) })
end

--- 落账回调收尾：失败只报不推进；成功则联动任务与全服纪录并续跑队列。
local function after_write(self, player, data, queue, event, written, result)
    queue.writing = false
    if not written then
        finish_leave(queue)
        print('[PlayerCompendium] 图鉴未落账', player.UserId, event.fishId, tostring(result))
        return
    end
    print('[PlayerCompendium] 图鉴', player.UserId, result.fishId,
        'weight=' .. tostring(result.weight), 'best=' .. tostring(result.best),
        'count=' .. tostring(result.count), 'total=' .. tostring(result.total))
    notify_committed(self, player, data)
    note_record(self, player, result)
    if #queue.events > 0 then
        self:drain(player)
    end
    finish_leave(queue)
end

--- 取权重并提交落账；写入期间占住队列，回调里再解锁。
local function begin_write(self, player, data, operation, event, queue)
    local weight = self:weight(event.fishId, event.mult)
    queue.writing = true
    self.Save:execute(player, data, operation, function(draft)
        record_quest_fact(self, draft, event)
        return apply(draft, event, weight)
    end, function(written, result)
        after_write(self, player, data, queue, event, written, result)
    end)
end

function Mgr:drain(player)
    local queue = writable_queue(self, player)
    if not queue then return end
    if #queue.events == 0 then finish_leave(queue) return end
    local data = player_data_of(self, player)
    if not data then return end
    local onlyEvent = #queue.events == 1
    local event = queue.events[1]
    local operation, mode = self.Save:resolve_request(player, data, self.KIND, event.reelSerial)
    if not operation then
        if mode == 'pending' then return end
        table.remove(queue.events, 1)
        finish_leave(queue)
        return settle_result(onlyEvent, mode)
    end
    table.remove(queue.events, 1)
    if mode == 'replay' then
        finish_leave(queue)
        return settle_result(onlyEvent, 'replay')
    end
    begin_write(self, player, data, operation, event, queue)
end

function Mgr:update()
    for _, queue in pairs(self.queues) do self:drain(queue.player) end
end

function Mgr:on_player_removing(player)
    if not isValidPlayer(player) then return end
    local queue = self.queues[player.UserId]
    if queue and queue.player == player then self.queues[player.UserId] = nil end
    local request = self.last_seq[player.UserId]
    if request and request.player == player then self.last_seq[player.UserId] = nil end
end

function Mgr.mount(scope, player_tree, opts)
    local player = opts.player
    local remote = opts.remote
    local session = setmetatable({
        queues = {}, last_seq = {}, player_data = opts.player_data, Save = opts.save,
        Quest = player_tree.quest, Records = opts.records, remote = remote,
    }, { __index = Mgr })
    player_tree.compendium = session
    SignalRouter.bind_re(scope, Protocol.C2S.CompendiumRequest, {
        remote = remote,
        router = opts.router,
        player = player,
        cooldown = GameCfg.Compendium.RequestCooldownSec,
    }, function(actor, payload)
        session:handle(actor, payload)
    end)
    scope:subscribe(opts.clock.on_second, function() session:drain(player) end)
    scope:on_cleanup(function()
        session:on_player_removing(player)
        if session.Records and type(session.Records.on_player_removing) == 'function' then
            session.Records:on_player_removing(player)
        end
        if player_tree.compendium == session then player_tree.compendium = nil end
    end)
    return session
end

return Mgr
