local GameCfg=require('common.rules.game_cfg')
---@class PlayerAchievementsHost
---@field retry_at table<any, number>
---@field busy table<any, boolean>
---@field player_data any
---@field Save any
---@field Players any
---@field World any
---@field archive any
local Mgr={retry_at={},busy={}}

local function positiveId(value)
    return type(value)=='number' and value>0 and value==math.floor(value) and value or nil
end

local function target(definition)
    local real=positiveId(definition and definition.PlatformId)
    if real then return real,false end
    local placeholder=positiveId(definition and definition.PlaceholderId)
    if placeholder then return placeholder,true end
    return nil,false
end

local function debugEnabled()
    local debug=GameCfg.Debug
    return debug~=nil and debug.Enabled==true
end

-- 本地落账：直接写已交付标记（无 Save 服务时）。
local function mark_delivered(data,key)
    data.extra.achievementDelivered=data.extra.achievementDelivered or {}
    data.extra.achievementDelivered[key]=true
end

-- execute 草稿改写：未解锁则拒绝落账。
local function apply_confirm(draft,key)
    if not draft.extra.achievements[key] then return nil,'not-completed' end
    mark_delivered(draft,key)
    return {ok=true,achievement=key}
end

-- execute 完成回调：清 busy，失败时留日志。
local function on_confirm_done(self,player,data,key,ok,result)
    if self.player_data:get_data_inst(player)~=data then return end
    self.busy[player.UserId]=nil
    if not ok then print('[PlayerAchievements] 平台确认落账失败',player.UserId,key,tostring(result)) end
end

function Mgr:confirm(player,data,key)
    if self.player_data:get_data_inst(player)~=data or self.busy[player.UserId] then return end
    if not self.Save then
        mark_delivered(data,key)
        data:update_data(function() end,true)
        return
    end
    local operation=self.Save:next_operation(player,'achievement-confirm')
    if not operation then return end
    self.busy[player.UserId]=true
    local accepted,reason=self.Save:execute(player,data,operation,
        function(draft) return apply_confirm(draft,key) end,
        function(ok,result) on_confirm_done(self,player,data,key,ok,result) end)
    if not accepted and self.player_data:get_data_inst(player)==data then
        self.busy[player.UserId]=nil
        print('[PlayerAchievements] 平台确认暂不能落账，保留补交',player.UserId,key,tostring(reason))
    end
end

-- 已交付标记：data.extra.achievementDelivered[key]。
local function delivered(data,key)
    return data.extra.achievementDelivered and data.extra.achievementDelivered[key]
end

-- 该成就已解锁且尚未交付。
local function undelivered(data,key)
    if not (data.extra.achievements and data.extra.achievements[key]) then return false end
    return not delivered(data,key)
end

-- 单玩家本轮可扫描：数据已初始化、未在落账中、补交冷却已过。
local function scannable(self,player,data,now)
    if not (data and data.inited) then return false end
    if self.busy[player.UserId] then return false end
    return now>=(self.retry_at[player.UserId] or 0)
end

-- 单条投递：查平台已完成后落账，未完成则补交一次。
local function deliver(self,player,data,key,id,placeholder)
    if not self.archive then return end
    local ok,done=pcall(self.archive.IsAchievementCompleted,self.archive,player,id)
    if not ok then
        print('[PlayerAchievements] 平台查询失败，保留补交',player.UserId,key,tostring(done))
    elseif done==true then
        if not placeholder then self:confirm(player,data,key) end
    elseif done==false then
        local sent,err=pcall(self.archive.SetAchievementProgress,self.archive,player,id,1)
        if not sent then print('[PlayerAchievements] 平台提交失败，保留补交',player.UserId,key,tostring(err)) end
    end
end

-- 扫描单个玩家的成就表并逐条投递。
local function scan_player(self,player,data,now)
    for key,definition in pairs(GameCfg.Achievements) do
        local id,placeholder=target(definition)
        if placeholder and not debugEnabled() then id=nil end
        if id and undelivered(data,key) then
            self.retry_at[player.UserId]=now+GameCfg.AchievementDelivery.RetrySec
            deliver(self,player,data,key,id,placeholder)
        end
    end
end

function Mgr:update()
    if not self.player_data or not self.Players or not self.World then return end
    local now=self.World:GetServerTime()
    for _, player in ipairs(self.Players:GetPlayers()) do
        local data=self.player_data:get_data_inst(player)
        if scannable(self,player,data,now) then
            scan_player(self,player,data,now)
        end
    end
end

function Mgr:on_player_removing(player)
    if not player or player.UserId == nil then return end
    self.retry_at[player.UserId],self.busy[player.UserId]=nil,nil
end

function Mgr.mount(scope, player_tree, opts)
    local player = opts.player
    local archive = opts.archive_service
    if type(archive) == 'function' then archive = archive() end
    local session = setmetatable({
        busy = {}, retry_at = {}, player_data = opts.player_data, Save = opts.save,
        Players = { GetPlayers = function() return { player } end },
        World = { GetServerTime = function() return opts.clock.now() end },
        archive = archive,
    }, { __index = Mgr })
    player_tree.achievements = session
    scope:subscribe(opts.clock.on_second, function() session:update() end)
    scope:on_cleanup(function()
        session:on_player_removing(player)
        if player_tree.achievements == session then player_tree.achievements = nil end
    end)
    session:update()
    return session
end

return Mgr
