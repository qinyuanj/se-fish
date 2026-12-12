local EngineRead = require('common.host.engine_read')
local GameCfg = require('common.rules.game_cfg')
local Protocol = require('common.rules.protocol')
local RemoteSend = require('server.host.remote_send')
local SignalRouter = require('server.host.world_signal_router')

---@class PlayerStoryHost
---@field States table<any, any>
---@field requested table<any, any>
---@field player_data any
---@field Save any
---@field service any
---@field remote any
---@field task_service any
---@field players_service any
local Mgr = { States = {}, requested = {} }
local isValidPlayer = SignalRouter.is_valid_player

local function cfg()
    return GameCfg.Story
end

local function fire_client(self, channel, player, payload)
    RemoteSend.fire_client(self.remote, channel, player, payload, 'PlayerStory.fire_client')
end

function Mgr:fallback(player, state, reason)
    if state.phase ~= 'pending' then return end
    state.phase = 'fallback'
    state.deadline = nil
    print('[PlayerStory] 降级 开场剧情', player.UserId, '原因=' .. tostring(reason),
        '影响=展示可读对话，正式剧情表现留待资源验收')
    self:send_fallback(player)
end

function Mgr:send_fallback(player)
    fire_client(self, Protocol.S2C.StoryNotice, player, {
        text = cfg().FallbackText, lines = cfg().Lines or { cfg().FallbackText },
        read_key = cfg().ReadKey or 'opening', title = cfg().Title or '欢迎来到钓场',
    })
end

--- 取玩家存档实例；没有存档管理器或读不到实例时返回 nil。
local function story_save_data(self, player)
    if not self.player_data then return nil end
    return self.player_data:get_data_inst(player)
end

--- 配了存档管理器却读不到实例时开场直接放弃（begin 的存档短路）。
local function story_blocked(self, player)
    return self.Save ~= nil and story_save_data(self, player) == nil
end

--- 账上是否已记过这条读键；没有存档实例或没有读表都不算已读（begin 的已读短路）。
local function story_already_read(data, read_key)
    if not data then return false end
    local story = data.extra and data.extra.story
    local read = story and story.read
    if not read then return false end
    return read[read_key] and true or false
end

--- 同一玩家已有会话时复用：降级相位补发一次兜底对话，其余只当已在开场（begin 的复用段）。
local function story_reuse(self, player)
    local previous = self.States[player.UserId]
    if not (previous and previous.player == player) then return false end
    if previous.phase == 'fallback' then self:send_fallback(player) end
    return true
end

--- 向引擎发起正式剧情播放；配置缺失、服务缺失或调用报错都转兜底对话（begin 的启动段）。
local function story_start(self, player, state)
    local story_id = cfg().StoryId
    if story_id == nil or story_id == '' then return self:fallback(player, state, '未配置 storyID') end
    if not self.service then return self:fallback(player, state, 'StoryService 不可用') end
    local ok, err = pcall(function() self.service:StartStory(player, story_id) end)
    if not ok then
        print('[PlayerStory] StartStory 失败', player.UserId, tostring(err))
        return self:fallback(player, state, 'StartStory 报错 ' .. tostring(err))
    end
    print('[PlayerStory] StartStory', player.UserId, story_id)
    if state.phase == 'pending' then state.deadline = EngineRead.server_time(self) + cfg().StartTimeoutSec end
end

function Mgr:begin(player)
    if not player then return end
    self.requested[player.UserId] = player
    if story_blocked(self, player) then return end
    local read_key = cfg().ReadKey or 'opening'
    if story_already_read(story_save_data(self, player), read_key) then
        self.requested[player.UserId] = nil
        return
    end
    if story_reuse(self, player) then return end
    local state = { player = player, phase = 'pending', read_key = read_key, started_at = EngineRead.server_time(self) }
    self.States[player.UserId] = state
    story_start(self, player, state)
end

--- 信号是否属于本会话的这条剧情：会话不在册、玩家不符或剧情 ID 不是配置值都返回 false。
local function signal_matches(_self, state, player, story_id)
    if not state or state.player ~= player then return false end
    return story_id ~= nil and story_id == cfg().StoryId
end

--- 开始信号：仍在开始前相位时推进到播放中并撤掉超时。
local function signal_start(state)
    if state.phase ~= 'pending' then return end
    state.phase = 'started'
    state.deadline = nil
end

--- 结束/跳过信号：本会话还停在开始前或播放中时把已读落账，其余相位忽略。
local function signal_finish(self, player, state, name)
    if state.phase ~= 'started' and state.phase ~= 'pending' then return end
    self:complete(player, state.read_key, name == 'OnStorySkip' and 'skip' or 'end')
end

function Mgr:on_signal(name, player, story_id)
    local state = player and self.States[player.UserId]
    print('[PlayerStory]', name, player and player.UserId, tostring(story_id), state and state.phase)
    if not signal_matches(self, state, player, story_id) then return end
    if name == 'OnStoryStart' then return signal_start(state) end
    if name == 'OnStoryEnd' or name == 'OnStorySkip' then signal_finish(self, player, state, name) end
end

--- 来源是否与当前相位相容：read 只认降级相位，end/skip 只认这两个来源（complete 的来源校验）。
local function complete_source_ok(state, source)
    if source == 'read' then return state.phase == 'fallback' end
    return source == 'end' or source == 'skip'
end

--- 相位是否还接受落账：已读与落账中都不再收重复请求（complete 的相位校验）。
local function complete_phase_ok(state)
    return state.phase ~= 'read' and state.phase ~= 'saving'
end

function Mgr:complete(player, read_key, source)
    local state = player and self.States[player.UserId]
    if not state or state.player ~= player or read_key ~= state.read_key then return false end
    if not complete_source_ok(state, source) or not complete_phase_ok(state) then return false end
    state.completeSource = source
    return self:persist_read(player, state)
end

--- 取出并清空离场回调后调用，保证离场只放行一次（失败时顺带记上失败位）。
---@param state table
---@param failed boolean
local function release_leave(state, failed)
    local leave = state.leave
    state.leave = nil
    if failed then state.failed = true end
    if leave then leave() end
end

--- 离场存档被暂停或载入失败时提前收场并放行离场回调；返回 true 表示已中止落账。
local function save_blocked(self, player, state)
    if not (self.Save and state.leave) then return false end
    if type(self.Save.status) ~= 'function' then return false end
    local status = self.Save:status(player.UserId)
    if not (status.autosavePaused or status.loadState == 'failed') then return false end
    release_leave(state, true)
    return true
end

--- 没有存档管理器时只在内存里标记已读并下发（persist_read 的无存档段）。
local function story_persist_memory(self, player, state)
    state.phase = 'read'
    fire_client(self, Protocol.S2C.StoryState, player, { read = true, read_key = state.read_key })
    return true
end

--- 落账失败：相位回滚、标记失败、下发未落账提示并放行离场（persist_read 的失败段）。
local function story_persist_failed(self, player, state, previous_phase, result)
    state.phase = previous_phase
    print('[PlayerStory] 已读未落账', player.UserId, tostring(result))
    fire_client(self, Protocol.S2C.StoryState, player, {
        read = false, read_key = state.read_key, text = '已读尚未保存，请稍后重进再试。',
    })
    release_leave(state, true)
end

--- 落账成功：相位推进到已读、清掉待落账来源并下发（persist_read 的成功段）。
local function story_persist_written(self, player, state, result)
    state.phase, state.completeSource, state.deadline = 'read', nil, nil
    print('[PlayerStory] 已读落账', player.UserId, state.read_key)
    fire_client(self, Protocol.S2C.StoryState, player, result)
    release_leave(state, false)
end

--- 落账回调：会话已被替换就丢弃，否则按写入结果分流成功与失败。
local function story_persist_callback(self, player, state, previous_phase)
    return function(written, result)
        if self.States[player.UserId] ~= state then return end
        if not written then return story_persist_failed(self, player, state, previous_phase, result) end
        story_persist_written(self, player, state, result)
    end
end

function Mgr:persist_read(player, state)
    if save_blocked(self, player, state) then return false end
    if not self.Save then return story_persist_memory(self, player, state) end
    local data = story_save_data(self, player)
    if not data then return false end
    local operation = self.Save:next_operation(player, 'story-read')
    if not operation then return false end
    local previous_phase = state.phase
    state.phase = 'saving'
    local accepted = self.Save:execute(player, data, operation, function(draft)
        draft.extra = draft.extra or {}
        draft.extra.story = draft.extra.story or {}
        draft.extra.story.read = draft.extra.story.read or {}
        draft.extra.story.read[state.read_key] = true
        return { read = true, read_key = state.read_key }
    end, story_persist_callback(self, player, state, previous_phase))
    if not accepted then state.phase = previous_phase end
    return accepted
end

--- 离场重试是否还有意义：会话仍在册、还挂着离场回调、且不在落账中。
local function flush_pending(self, player, state)
    if self.States[player.UserId] ~= state then return false end
    return state.leave ~= nil and state.phase ~= 'saving'
end

---@type fun(self: PlayerStoryHost, player: any, state: table)
local flush_attempt

--- 排一次离场重试；每次会话只排一次，避免 Task 里自旋。
local function flush_retry(self, player, state)
    if state.retrying then return end
    local task = self.task_service
    if not task then return end
    state.retrying = true
    task:Spawn(function() flush_attempt(self, player, state) end)
end

function flush_attempt(self, player, state)
    state.retrying = nil
    if not flush_pending(self, player, state) then return end
    if self:persist_read(player, state) or state.failed or not state.leave then return end
    flush_retry(self, player, state)
end

--- 离场前置：会话在册、未失败、有完整来源且存档已就绪。
local function flush_ready(self, player, state)
    if not state or state.player ~= player or state.failed or not state.completeSource then return false end
    if type(self.Save.status) ~= 'function' then return false end
    return self.Save:status(player.UserId).loadState == 'ready'
end

function Mgr:flush_before_leave(player, done)
    if not self.Save then return false end
    local state = player and self.States[player.UserId]
    if not flush_ready(self, player, state) then return false end
    if self.Save:status(player.UserId).autosavePaused then
        state.failed, state.leave = true, nil
        print('[PlayerStory] 保存已暂停，离场保留未读', player.UserId)
        return false
    end
    state.leave = done
    flush_attempt(self, player, state)
    return true
end

function Mgr:on_player_added(player)
    if self.requested[player.UserId] == player then self:begin(player) end
end

--- 还没建会话的请求玩家补建会话（update 的补建段）。
local function update_begin_requested(self)
    for _, player in pairs(self.requested) do
        if not self.States[player.UserId] then self:begin(player) end
    end
end

--- 按 UserId 在在线玩家表里找玩家；找不到返回 nil（update 的超时降级段）。
local function online_player_by_user_id(self, user_id)
    local players = self.players_service
    if not players then return nil end
    local list
    if type(players) == 'function' then
        list = players()
    elseif type(players.GetPlayers) == 'function' then
        list = players:GetPlayers()
    end
    if type(list) ~= 'table' then return nil end
    for _, player in ipairs(list) do
        if player.UserId == user_id then return player end
    end
    return nil
end

--- 到点仍未收到开始信号就降级；玩家已不在线时只撤掉超时。
local function update_deadline(self, user_id, state, now)
    if not state.deadline or now < state.deadline then return end
    local player = online_player_by_user_id(self, user_id)
    if not player then
        state.deadline = nil
        return
    end
    self:fallback(player, state, cfg().StartTimeoutSec .. ' 秒内未收到 OnStoryStart（剧情配表里可能没有这条剧情）')
end

function Mgr:update()
    update_begin_requested(self)
    local now
    for user_id, state in pairs(self.States) do
        if state.completeSource and state.phase ~= 'saving' then self:persist_read(state.player, state) end
        if state.deadline then
            now = now or EngineRead.server_time(self)
            update_deadline(self, user_id, state, now)
        end
    end
end

function Mgr:on_player_removing(player)
    if isValidPlayer(player) then
        if self.requested[player.UserId] == player then self.requested[player.UserId] = nil end
        local state = self.States[player.UserId]
        if state and state.player == player then self.States[player.UserId] = nil end
    end
end

--- 建剧情会话：States/requested 独立，存档、服务与时钟按 mount 入参接上（mount 的装配段）。
local function new_session(opts)
    local svc = opts.story_service
    if type(svc) == 'function' then svc = svc() end
    return setmetatable({
        States = {}, requested = {}, player_data = opts.player_data, Save = opts.save,
        remote = opts.remote, router = opts.router, task_service = opts.task_service, players_service = opts.players_service,
        service = svc,
        World = { GetServerTime = function() return opts.clock.now() end },
    }, { __index = Mgr })
end

--- 把开始/结束/跳过三个剧情信号接到会话上，缺失的信号跳过（mount 的信号段）。
local function mount_story_signals(scope, player, session)
    for _, name in ipairs({ 'OnStoryStart', 'OnStoryEnd', 'OnStorySkip' }) do
        local signal = session.service[name]
        if signal then
            SignalRouter.bind_player(scope, signal, player, function(actor, story_id)
                session:on_signal(name, actor, story_id)
            end)
        end
    end
end

--- 校验 StoryRead 载荷（mount 的读请求段）。
local function story_read_payload(payload)
    if type(payload) ~= 'table' or payload.action ~= 'read' then return nil end
    if type(payload.read_key) ~= 'string' then return nil end
    return payload
end

--- 接 RequestStory 与 StoryRead 两条遥控（mount 的入口段）。
local function mount_read_signals(scope, player, session)
    local remote = session.remote
    SignalRouter.bind_re(scope, Protocol.C2S.RequestStory, {
        remote = remote,
        router = session.router,
        player = player,
        cooldown = 0.5,
    }, function(actor)
        session:begin(actor)
    end)
    SignalRouter.bind_re(scope, Protocol.C2S.StoryRead, {
        remote = remote,
        router = session.router,
        player = player,
        cooldown = 0.5,
        require_table = true,
    }, function(actor, payload)
        local request = story_read_payload(payload)
        if not request then return end
        local st = session.States[actor.UserId]
        local t0 = st and st.started_at or nil
        if session:complete(actor, request.read_key, 'read') and t0 then
            local states = session.tree and session.tree.states
            if states and states.life_phase and states.life_phase:now() == 'alive' and states.hunger then
                local elapsed = math.max(0, math.min(120, math.floor(EngineRead.server_time(session) - t0)))
                if elapsed > 0 then
                    local next_h = math.min(GameCfg.Vitals.MaxHunger, states.hunger:now() + elapsed)
                    states.hunger:set(next_h)
                    EngineRead.write_attribute(actor, 'Hunger', next_h, 'PlayerStory.refund_hunger')
                end
            end
        end
    end)
end

function Mgr.mount(scope, player_tree, opts)
    local player = opts.player
    local session = new_session(opts)
    session.tree = player_tree
    player_tree.story = session
    if session.service then mount_story_signals(scope, player, session) end
    mount_read_signals(scope, player, session)
    scope:subscribe(opts.clock.on_second, function() session:update() end)
    session:begin(player)
    scope:on_cleanup(function()
        session:on_player_removing(player)
        if player_tree.story == session then player_tree.story = nil end
    end)
    return session
end

return Mgr
