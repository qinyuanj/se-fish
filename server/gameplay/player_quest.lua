local GameCfg = require('common.game_cfg')
local Protocol = require('common.protocol')
local QuestSteps = require('common.quest_steps')
local SignalRouter = require('server.host.world_signal_router')

---@class PlayerQuestHost
---@field States table<any, any>
---@field Players table<any, any>
---@field queues table<any, any>
---@field Save any
---@field player_data any
---@field remote any
local Mgr = { States = {}, Players = {}, queues = {} }

local function cfg()
    return GameCfg.Quest
end

-- 持久业务在自己的隔离 draft 内记事实，让扣件/扣费/发货与任务进度同键落账。
function Mgr.record_fact(_self, draft, kind, payload)
    local state = QuestSteps.restore(cfg().Steps, draft.extra.quest)
    local counted, advanced = QuestSteps.apply(cfg().Steps, state, {
        kind = kind, itemId = payload.itemId, category = payload.category, count = payload.count,
        eventId = tostring(draft.save_meta.epoch) .. ':' .. payload.eventId,
    })
    if counted then draft.extra.quest = state end
    return counted, advanced
end

-- 放掉排队等着的离场回调；置空先于调用，避免回调里再进一遍。
local function release_leave(queue)
    local leave = queue.leave
    queue.leave = nil
    leave()
end

-- 队列已经排空、没在写、还有离场回调在等：可以放行。
local function leave_ready(queue)
    return queue and not queue.writing and #queue.events == 0 and queue.leave
end

-- 队列停摆：标记失败并放掉等着的离场回调。
local function suspend_queue(queue)
    queue.failed = true
    if queue.leave then release_leave(queue) end
end

-- 已落账状态变了没有：步数与计数都不变时不用刷新。
local function committed_changed(previous, restored)
    return restored.step ~= previous.step or restored.count ~= previous.count
end

-- 重算队列尾：先剔掉已落账的事实，再把剩下的事件重放到尾状态。
local function rebuild_tail(queue, restored)
    for i = #queue.events, 1, -1 do
        if restored.seen[queue.events[i].eventId] then table.remove(queue.events, i) end
    end
    local tail = QuestSteps.restore(cfg().Steps, restored)
    for _, fact in ipairs(queue.events) do QuestSteps.apply(cfg().Steps, tail, fact) end
    queue.tail = #queue.events > 0 and tail or nil
end

-- 队列里还有未落账事实时，按刷新后的状态重算尾。
local function sync_queue_tail(queue, restored)
    if not queue or queue.writing then return end
    rebuild_tail(queue, restored)
end

-- 步数前进时给一条下一步提示，否则不发提示。
local function advance_notice(previous, restored)
    if restored.step <= previous.step then return nil end
    local next_step = cfg().Steps[restored.step]
    return next_step and string.format(cfg().NextNotice, next_step.Text) or cfg().DoneText
end

function Mgr:refresh_committed(player, data)
    local previous = self:get_state(player)
    if not previous or not data or not data.inited then return end
    local restored = QuestSteps.restore(cfg().Steps, data.extra.quest)
    if not committed_changed(previous, restored) then return end
    self.States[player.UserId] = restored
    local queue = self.queues[player.UserId]
    sync_queue_tail(queue, restored)
    self:publish(player, advance_notice(previous, restored))
    if leave_ready(queue) then release_leave(queue) end
end

function Mgr:send(player, state)
    local re = self.remote and self.remote:get_re(Protocol.S2C.QuestState)
    if re then re:FireClient(player, state) end
end

function Mgr:get_state(player)
    if player and self.Players[player.UserId] == player then return self.States[player.UserId] end
end

function Mgr:publish(player, notice)
    local state = self:get_state(player)
    if not state then return end
    local c = cfg()
    local current = c.Steps[state.step]
    local text = QuestSteps.text(c.Steps, state, c.Title, c.DoneText)
    local ok, err = pcall(function()
        player:SetAttribute('QuestStep', state.step)
        player:SetAttribute('QuestText', text)
    end)
    if not ok then print('[PlayerQuest] 属性发布失败', player.UserId, tostring(err)) end
    self:send(player, {
        step = state.step, total = #c.Steps, count = state.count, need = current and current.Need or 0,
        text = text, done = current == nil, notice = notice,
    })
end

-- 事件 id 形状：非空字符串且不超过 160 字节。
local function valid_event_id(event_id)
    return type(event_id) == 'string' and #event_id >= 1 and #event_id <= 160
end

-- 落账用的玩家数据：优先实时数据，取不到时退回排队时缓存的那份。
local function fact_data(self, player, queue)
    local data = self.player_data and self.player_data:get_data_inst(player)
    if not data and queue and self.Save:status(player.UserId).loadState == 'ready'
        and queue.data.Player == player then data = queue.data end
    return data
end

-- 有 Save：事件先入队再 drain，由 drain 在隔离 draft 上落库。
local function queue_fact(self, kind, player, payload, state)
    local c = cfg()
    local queue = self.queues[player.UserId]
    if queue.leaving then return false end
    local data = fact_data(self, player, queue)
    if not data then return false end
    if not valid_event_id(payload.eventId) then return false end
    local candidate = QuestSteps.restore(c.Steps, queue.tail or state)
    local fact = { kind = kind, itemId = payload.itemId, category = payload.category,
        eventId = tostring(data.save_meta.epoch) .. ':' .. payload.eventId, count = payload.count }
    if not QuestSteps.apply(c.Steps, candidate, fact) then return false end
    queue.events[#queue.events + 1] = fact
    queue.tail = candidate
    self:drain(player)
    return true
end

-- 进度日志：完成一步打完成日志，否则打计数日志；返回要下发的 notice。
local function log_quest_progress(kind, player, payload, state, c, advanced)
    if not advanced then
        print('[PlayerQuest] 计数', player.UserId, 'step=' .. tostring(state.step), kind,
            tostring(state.count) .. '/' .. tostring(c.Steps[state.step].Need), tostring(payload.eventId))
        return nil
    end
    local finished = c.Steps[state.step - 1]
    local next_step = c.Steps[state.step]
    print('[PlayerQuest] 完成', player.UserId, 'step=' .. tostring(state.step - 1), finished.Kind, tostring(payload.eventId))
    return next_step and string.format(c.NextNotice, next_step.Text) or c.DoneText
end

-- 无 Save：直接改内存 state 并发布，不落库。
local function apply_inline(self, kind, player, payload, state, c)
    local counted, advanced = QuestSteps.apply(c.Steps, state, { kind = kind, itemId = payload.itemId,
        category = payload.category, eventId = payload.eventId, count = payload.count })
    if not counted then return false end
    local notice = log_quest_progress(kind, player, payload, state, c, advanced)
    self:publish(player, notice)
    return true
end

function Mgr:notify(kind, player, payload)
    if self.Save and self.player_data then
        self:refresh_committed(player, self.player_data:get_data_inst(player))
    end
    local state = self:get_state(player)
    if not state or type(payload) ~= 'table' then return false end
    local c = cfg()
    if self.Save then return queue_fact(self, kind, player, payload, state) end
    return apply_inline(self, kind, player, payload, state, c)
end

function Mgr:on_player_added(player)
    if not player or self.Players[player.UserId] == player then return end
    local data = self.player_data and self.player_data:get_data_inst(player)
    if self.Save and not data then return end
    self.Players[player.UserId] = player
    self.States[player.UserId] = data and QuestSteps.restore(cfg().Steps, data.extra.quest) or QuestSteps.new()
    self.queues[player.UserId] = { player = player, data = data, events = {} }
    self:publish(player)
end

function Mgr:on_player_removing(player)
    if player and self.Players[player.UserId] == player then
        self.States[player.UserId], self.Players[player.UserId], self.queues[player.UserId] = nil, nil, nil
    end
end

-- drain 的队列前置：属于该玩家、没在写、还有未落账事实。
local function drain_queue(self, player)
    local queue = player and self.queues[player.UserId]
    if not queue or queue.player ~= player then return nil end
    if queue.writing or #queue.events == 0 then return nil end
    return queue
end

-- 存档停摆（暂停或加载失败）时本轮不落账。
local function status_blocked(status)
    return status.autosavePaused or status.loadState == 'failed'
end

-- 落账前置：玩家数据与执行凭据缺一不可。
local function fact_target(self, player)
    local data = self.player_data and self.player_data:get_data_inst(player)
    if not data then return nil end
    local operation = self.Save:next_operation(player, 'quest-fact')
    if not operation then return nil end
    return data, operation
end

-- 下一步提示：只查原始表，避免走 Steps 的元表。
local function next_notice(c, restored)
    local next_step = rawget(c.Steps, restored.step)
    return next_step and string.format(c.NextNotice, next_step.Text) or c.DoneText
end

-- drain 的隔离 draft：把队首事实记进存档里的任务进度。
local function drain_transform(c, fact)
    return function(draft)
        local state = QuestSteps.restore(c.Steps, draft.extra.quest)
        local counted, advanced = QuestSteps.apply(c.Steps, state, fact)
        draft.extra.quest = state
        return { counted = counted, advanced = advanced }
    end
end

-- drain 的落账回调：出队、刷新状态、发布，然后接着排空。
local function drain_done(self, player, queue, data, fact, c)
    return function(written, result)
        if self.queues[player.UserId] ~= queue then return end
        queue.writing = false
        if not written then
            print('[PlayerQuest] 任务未落账', player.UserId, tostring(result))
            return suspend_queue(queue)
        end
        table.remove(queue.events, 1)
        local restored = QuestSteps.restore(c.Steps, data.extra.quest)
        self.States[player.UserId] = restored
        local notice
        if result.advanced then notice = next_notice(c, restored) end
        print('[PlayerQuest] 任务落账', player.UserId, 'step=' .. restored.step,
            'count=' .. restored.count, fact.eventId)
        self:publish(player, notice)
        if #queue.events == 0 then queue.tail = nil end
        self:drain(player)
        if leave_ready(queue) then release_leave(queue) end
    end
end

function Mgr:drain(player)
    local queue = drain_queue(self, player)
    if not queue then return end
    local status = self.Save:status(player.UserId)
    if status_blocked(status) then return suspend_queue(queue) end
    local data, operation = fact_target(self, player)
    if not data then return end
    local fact, c = queue.events[1], cfg()
    queue.writing = true
    local accepted = self.Save:execute(player, data, operation,
        drain_transform(c, fact), drain_done(self, player, queue, data, fact, c))
    if not accepted then queue.writing = false end
end

-- 保存已暂停：放弃未落账事实并打日志。
local function abandon_leave(player, queue)
    queue.failed = true
    queue.leave = nil
    print('[PlayerQuest] 保存已暂停，离场放弃未落账事实', player.UserId)
    return false
end

-- 离场前没得可等：没有 Save、队列不属于该玩家、失败过、没加载完或已经排空。
local function leave_blocked(self, player, queue)
    if not self.Save or not queue or queue.player ~= player or queue.failed then return true end
    if type(self.Save.status) == 'function' and self.Save:status(player.UserId).loadState ~= 'ready' then return true end
    return #queue.events == 0 and not queue.writing
end

function Mgr:flush_before_leave(player, done)
    local queue = player and self.queues[player.UserId]
    if leave_blocked(self, player, queue) then return false end
    if type(self.Save.status) == 'function' and self.Save:status(player.UserId).autosavePaused then return abandon_leave(player, queue) end
    queue.leaving, queue.leave = true, done
    self:drain(player)
    return true
end

function Mgr:update()
    for _, queue in pairs(self.queues) do self:drain(queue.player) end
end

function Mgr.mount(scope, player_tree, opts)
    local player = opts.player
    local remote = opts.remote
    local session = setmetatable({
        States = {}, Players = {}, queues = {}, player_data = opts.player_data, Save = opts.save,
        remote = remote,
    }, { __index = Mgr })
    player_tree.quest = session
    session:on_player_added(player)
    local re = remote and remote:get_re(Protocol.C2S.RequestQuest)
    if re and re.OnServerEvent then
        SignalRouter.bind_player(scope, re.OnServerEvent, player, function(actor)
            if remote.check_recd and remote:check_recd(actor, Protocol.C2S.RequestQuest, 0.5) then return end
            session:on_player_added(actor)
            session:publish(actor)
        end)
    end
    scope:subscribe(opts.clock.on_second, function() session:drain(player) end)
    scope:on_cleanup(function()
        session:on_player_removing(player)
        if player_tree.quest == session then player_tree.quest = nil end
    end)
    return session
end

return Mgr
