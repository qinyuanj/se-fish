local EngineRead = require('common.engine_read'); local GameCfg = require('common.game_cfg')
local Number = require('common.number')
local FishCatch = require('common.fish_catch')
local MathWaterJudge = require('common.math_water_judge')
local MgrFishCarrier = require('server.host.fish_carrier')
local GarBiteNotice = require('common.gar_bite_notice')
local WildPhase = require('server.gameplay.fish_phases.wild')
local LiftedPhase = require('server.gameplay.fish_phases.lifted')
local EscapingPhase = require('server.gameplay.fish_phases.escaping')
local CombatPhase = require('server.gameplay.fish_phases.combat')
local BossPhase = require('server.gameplay.fish_phases.boss')
local Spoke = require('common.packages.spoke.api')
local SpokeTree, Effect, State = Spoke.SpokeTree, Spoke.Effect, Spoke.State; local validate_clock ---@type fun(clock: any, caller?: string): table
local FishBehaviorKit = require('server.fish_behaviors.kit')

---@class FishTreeZone
---@field Id string
---@field Scene? FishTreeScene

---@class FishTreeScene
---@field Boundary? FishTreeBoundary
---@field Waters? table

---@class FishTreeBoundary
---@field MinX number
---@field MaxX number
---@field MinZ number
---@field MaxZ number

---@class FishTreeHost
---@field Fish table<integer, table>
---@field next_id integer
---@field held table
---@field links table
---@field clock table
---@field World? table
---@field CreateUnit? function
---@field ability_api? table
---@field ai? table
---@field ai_projection? table
---@field logger? table
---@field Ability? table
---@field Modifier? table
---@field Quest? table
---@field cast? table
---@field combat_request_conn? table
---@field get_player_tree? function
---@field on_state_changed? function
---@field on_killed? function
---@field request_lift function
---@field on_lifted function
---@field release function
---@field escaping function
---@field set_heading function
---@field end_air_attacks function
---@field end_boss_attack function
---@field release_carried function
---@field end_bite function
---@field end_move function
---@field publish_bite function
---@field publish_combat function
---@field start_combat_channel function
local Mgr = { Fish = {}, next_id = 0, held = {}, links = {} }

local function service(name)
    local host = rawget(_G, 'game')
    if not host then return nil end
    return host:GetService(name)
end

local function createUnit(self, kind, props)
    if self.CreateUnit then return self.CreateUnit(kind, props) end
    local world = self.World or service('World')
    if not world then return nil end
    return world:CreateUnit(kind, props)
end

Mgr.State = { await_lift = 'awaitLift', held = 'held', escaping = 'escaping',
    Combat = 'combat', attacking = 'attacking', sleeping = 'sleeping', wild = 'wild',
    flying = 'flying' }

local function cfg()
    return GameCfg.FishUnit
end

local distanceSq = FishBehaviorKit.distance_sq

function Mgr:now()
    local clock = rawget(self, 'clock')
    if type(clock) == 'table' and type(clock.now) == 'function' then return clock.now() end
    local world = self.World or service('World'); if not world or type(world.GetServerTime) ~= 'function' then error('FishTree:now 缺少注入时钟或 World', 2) end; return world:GetServerTime()
end

local readPosition = FishBehaviorKit.read_position
local flatDirection = FishBehaviorKit.flat_direction

-- 点是否落在区域边界内（只判水平两轴，y 不参与：岸上鱼的 y 高于水面）。
local function zone_holds_pos(bounds, pos)
    return pos.x > bounds.MinX and pos.x < bounds.MaxX
        and pos.z > bounds.MinZ and pos.z < bounds.MaxZ
end

local function towardWater(pos)
    local waters = GameCfg.Water.Zones
    for _, zone in ipairs(GameCfg.Zones) do
        ---@cast zone FishTreeZone
        local scene = zone.Scene
        local bounds = scene and scene.Boundary
        if scene and bounds and scene.Waters and #scene.Waters > 0 and zone_holds_pos(bounds, pos) then
            waters = scene.Waters
            break
        end
    end
    return MathWaterJudge.toward(waters, pos)
end

-- 入水只看 (x,z)：岸上鱼的 y 高于水面（V4 实测 2.15 > SurfaceY），按 y 判会永远判不进
local function inWater(pos)
    for _, zone in ipairs(GameCfg.Water.Zones) do
        if MathWaterJudge.in_zone(zone, { x = pos.x, y = zone.SurfaceY, z = pos.z }) then return zone end
    end
end


local function publishBite(self, payload)
    local ok, err = pcall(self.publish_bite, self, payload)
    if not ok then print('[FishTree] 首领咬预警推送失败', payload.kind, 'fish=' .. tostring(payload.fishId), tostring(err)) end
end

LiftedPhase.install(Mgr, {
    cfg = cfg, service = service, createUnit = createUnit, readPosition = readPosition,
})
EscapingPhase.install(Mgr, {
    cfg = cfg, service = service, readPosition = readPosition, distanceSq = distanceSq,
    flatDirection = flatDirection, towardWater = towardWater, inWater = inWater,
})
CombatPhase.install(Mgr, {
    distanceSq = distanceSq,
    readPosition = readPosition,
    flatDirection = flatDirection,
    towardWater = towardWater,
    inWater = inWater,
    publishBite = publishBite,
})

local function noCollide(unit, other)
    if unit and other and unit ~= other and unit.AddNoCollisionPairWithUnit then
        pcall(unit.AddNoCollisionPairWithUnit, unit, other)
    end
end

function Mgr:isolate(fish)
    local body = fish.carrier.body
    for _, player in ipairs(self:players()) do noCollide(body, player.Character) end
    for _, other in pairs(self.Fish) do
        if other ~= fish and other.carrier then
            noCollide(body, other.carrier.body)
            noCollide(body, other.carrier.receiver)
            noCollide(other.carrier.body, fish.carrier.receiver)
        end
    end
end

function Mgr:isolate_character(character)
    for _, fish in pairs(self.Fish) do
        if fish.carrier then noCollide(fish.carrier.body, character) end
    end
end

function Mgr.players(_)
    local players = service('Players')
    return players and players:GetPlayers() or {}
end

function Mgr:set_state(fish, value)
    fish.State = value
    if fish.state_signal and fish.state_signal:now() ~= value then
        fish.state_signal:set(value)
    end
    if type(self.on_state_changed) == 'function' then
        self.on_state_changed(fish)
    end
end

function Mgr:frame_clock()
    -- 时钟须显式注入
    -- 禁止隐式创建共享 Trigger
    local clock = rawget(self, 'clock')
    return validate_clock(clock, 'FishTree:frame_clock')
end

local function lifePhase(state)
    if state == Mgr.State.await_lift or state == Mgr.State.held then return 'lifted' end
    if state == Mgr.State.escaping then return 'escaping' end
    if state == Mgr.State.wild then return 'wild' end
    return 'combat'
end

function Mgr:begin_phase_frame(fish, now)
    if self.Fish[fish.Id] ~= fish then return nil end
    now = now or self:now()
    if self.ai and not MgrFishCarrier:sync_ai_position(fish.carrier) then
        self:remove(fish)
        return nil
    end
    local controlled = self:ai_controlled(fish, now)
    local canUpdate = not controlled or (fish.flee_at ~= nil and now >= fish.flee_at)
    if not canUpdate then return nil end
    return now
end

BossPhase.install(Mgr, {
    cfg = cfg,
    readPosition = readPosition,
    flatDirection = flatDirection,
    towardWater = towardWater,
    inWater = inWater,
    publishBite = publishBite,
})

-- AI 投影失败日志：优先注入的 logger.error，否则 print。
local function projection_log(self, operation, fish, err)
    local logger = self.logger
    local message = '[FishTree] operation=' .. operation
    local fish_label = 'fish=' .. tostring(fish.Id)
    if logger and type(logger.error) == 'function' then
        logger.error(message, fish_label, tostring(err))
    else
        print(message, fish_label, tostring(err))
    end
end

-- 启动 AI 投影：已启动或鱼已离场就不再试，失败留给下一帧重试。
local function start_projection(self, projection, fish, state)
    if state.started or self.Fish[fish.Id] ~= fish then return end
    local ok, result = pcall(projection.start, projection, fish.Id)
    if ok and result == true then
        state.started = true
        return
    end
    projection_log(self, 'AiStart', fish, ok and 'start returned false' or result)
end

-- 停止 AI 投影：只停启动过、且投影支持 stop 的鱼。
local function stop_projection(self, projection, fish, state)
    if not state.started or type(projection.stop) ~= 'function' then return end
    local ok, err = pcall(projection.stop, projection, fish.Id)
    if not ok then projection_log(self, 'AiStop', fish, err) end
end

function Mgr:mount_ai_projection(fish, s, phase)
    local projection = self.ai_projection
    if not projection then return end
    local active = s:memo('OfficialAiActive', function(ms)
        local value = ms:d(phase)
        return value == 'combat' or value == 'escaping'
    end)
    s:effect('OfficialAiLeaf', function(es)
        if not es:d(active) then return end
        -- started 要同时给 start 闭包和 on_cleanup 用，放进 state 表共享。
        local state = { started = false }
        local function start() start_projection(self, projection, fish, state) end
        start()
        es:subscribe(self:frame_clock().on_frame, start)
        es:on_cleanup(function() stop_projection(self, projection, fish, state) end)
    end)
end

function Mgr:spawn_tree(fish)
    fish.state_signal = State.new('FishState:' .. tostring(fish.Id), fish.State)
    fish.holder_tree_state = State.new('HolderTree:' .. tostring(fish.Id), fish.holder_tree)
    local host = self
    local root = Effect.new('FishTree:' .. tostring(fish.Id), function(s)
        -- 根清理最先声明、最后执行：相位与 AI 叶子拆完后，再统一回收载体和宿主信号。
        s:on_cleanup(function() host:cleanup_fish(fish) end)
        local phase = s:memo('FishLifePhase', function(ms)
            return lifePhase(ms:d(fish.state_signal))
        end)
        local lifted = s:memo('IsLifted', function(ms) return ms:d(phase) == 'lifted' end)
        local combat = s:memo('IsCombat', function(ms) return ms:d(phase) == 'combat' end)
        local escaping = s:memo('IsEscaping', function(ms) return ms:d(phase) == 'escaping' end)
        local wild = s:memo('IsWild', function(ms) return ms:d(phase) == 'wild' end)

        s:phase('LiftedPhase', lifted, function(ps)
            LiftedPhase.mount(host, fish, ps)
        end)
        s:phase('CombatPhase', combat, function(ps)
            CombatPhase.mount(host, fish, ps)
        end)
        s:phase('EscapingPhase', escaping, function(ps)
            EscapingPhase.mount(host, fish, ps)
        end)
        s:phase('WildPhase', wild, function(ps)
            WildPhase.mount(host, fish, ps)
        end)
        fish.fault_dock = s:dock('FaultDock:' .. tostring(fish.Id))
        host:mount_ai_projection(fish, s, phase)
    end)
    local services = self.logger and { logger = self.logger } or nil
    fish.tree = SpokeTree.spawn('FishTree:' .. tostring(fish.Id), root, services)
    return fish.tree
end

-- 提鱼禁用：载体控制器存在时关掉玩家自己抬鱼（落地鱼与爆炸鱼共用）。
local function disable_carrier_lift(carrier)
    if not (carrier.receiver and carrier.receiver.Controller) then return end
    pcall(function() carrier.receiver.Controller.LiftedEnabled = false end)
end

-- 落地捕获校验：玩家、鱼种与倍率齐全才继续（catch 可能为 nil，故倍率放在最后判）。
local function landed_catch_ok(player, catch, species)
    return player and species and type(catch.mult) == 'number'
end

-- 绑定提鱼事件：抬头开始接走鱼，抬头结束放回岸边。
local function bind_lift_events(self, fish)
    local body = fish.carrier.body
    if not (body and body.OnLiftedBegin) then return end
    fish.conns = { body.OnLiftedBegin:Connect(function(liftunit) self:on_lifted(fish, liftunit) end) }
    if body.OnLiftedEnd then
        fish.conns[#fish.conns + 1] = body.OnLiftedEnd:Connect(function() self:release(fish, 'liftEnd') end)
    end
end

function Mgr:spawn_landed(player, catch, position)
    local species = catch and GameCfg.Fish[catch.fishId]
    if not landed_catch_ok(player, catch, species) then return nil, 'bad-catch' end
    local carrier, err = MgrFishCarrier:spawn({
        CreateUnit = self.CreateUnit,
        Position = position,
        fish_id = catch.fishId,
        MaxHealth = species.Health,
        model_id = species.Model,
        Player = player,
        GravityEnabled = false,
        LinearDamping = cfg().LinearDamping,
        AngularDamping = cfg().AngularDamping,
    })
    if not carrier then return nil, err end
    self.next_id = self.next_id + 1
    local holder_tree = self.get_player_tree and self:get_player_tree(player) or nil
    local fish = { Id = self.next_id, Owner = player, fish_id = catch.fishId, mult = catch.mult,
        carrier = carrier, State = Mgr.State.await_lift, Anchor = position, LiftAttempts = 0,
        threat = {}, holder_tree = holder_tree }
    self.Fish[fish.Id] = fish
    disable_carrier_lift(carrier)
    self:isolate(fish)
    self:spawn_tree(fish)
    bind_lift_events(self, fish)
    self:request_lift(fish)
    if type(self.on_state_changed) == 'function' then self.on_state_changed(fish) end
    return fish
end

function Mgr:spawn_blast_fish(fishId, mult, position, owner)
    local species = GameCfg.Fish[fishId]
    if not species or type(mult) ~= 'number' or not position then return nil, 'bad-fish' end
    local carrier, err = MgrFishCarrier:spawn({
        CreateUnit = self.CreateUnit,
        Position = position,
        fish_id = fishId,
        MaxHealth = species.Health,
        model_id = species.Model,
        Player = owner,
        GravityEnabled = false,
        LinearDamping = cfg().LinearDamping,
        AngularDamping = cfg().AngularDamping,
    })
    if not carrier then return nil, err end
    self.next_id = self.next_id + 1
    local ttl = (GameCfg.Ability.Throw and GameCfg.Ability.Throw.FishTtlSec) or 60
    local fish = { Id = self.next_id, Owner = owner, fish_id = fishId, mult = mult,
        carrier = carrier, State = Mgr.State.wild, Anchor = position,
        wild_until = self:now() + ttl, threat = {} }
    self.Fish[fish.Id] = fish
    disable_carrier_lift(carrier)
    self:isolate(fish)
    self:spawn_tree(fish)
    if type(self.on_state_changed) == 'function' then self.on_state_changed(fish) end
    return fish
end

local function trimOldest(self, list, extra, keep, why)
    for _, fish in ipairs(list) do
        if extra <= 0 then return end
        if fish ~= keep then
            print('[FishTree] 在逃超出' .. why .. '，清最旧', 'fish=' .. tostring(fish.Id))
            self:remove(fish)
            extra = extra - 1
        end
    end
end

function Mgr:enforce_escape_cap(trigger, keep)
    local c = cfg()
    if trigger then
        local own = {}
        for _, fish in ipairs(self:escaping()) do
            if fish.escape_by == trigger then own[#own + 1] = fish end
        end
        trimOldest(self, own, #own - c.PerPlayerEscapeCap, keep, '每人上限')
    end
    local list = self:escaping()
    trimOldest(self, list, #list - #self:players() * c.GlobalEscapePerPlayer, keep, '全局上限')
end

function Mgr:find_by_carrier(carrier)
    for _, fish in pairs(self.Fish) do
        if fish.carrier == carrier then return fish end
    end
end

-- 击杀落点：优先持鱼玩家脚下，其次鱼身位置，最后投放落点。
local function killed_position(fish, holder)
    local held = holder and holder.Character and readPosition(holder.Character)
    return held or readPosition(fish.carrier.body) or fish.Anchor
end

-- 击杀日志里的归属描述：持鱼玩家或鱼当前状态。
local function killed_holder_label(holder, fish)
    return holder and ('held by ' .. tostring(holder.UserId)) or fish.State
end

-- 击杀后的归属更新：持鱼玩家的持有状态与任务击杀计数。
local function apply_kill_result(self, fish, holder)
    if holder and self.cast then self.cast:PushState(holder) end
    if fish.Owner and self.Quest then
        self.Quest:notify('Kill', fish.Owner, { itemId = fish.fish_id, eventId = 'kill:' .. tostring(fish.Id) })
    end
end

function Mgr:take_killed(fish)
    if not fish or self.Fish[fish.Id] ~= fish then return nil end
    local holder = fish.State == Mgr.State.held and fish.holder or nil
    local pos = killed_position(fish, holder)
    self:remove(fish)
    print('[FishTree] 被打死', fish.fish_id, fish.mult, killed_holder_label(holder, fish),
        'fish=' .. tostring(fish.Id))
    apply_kill_result(self, fish, holder)
    return { fishId = fish.fish_id, mult = fish.mult, position = pos }
end

function Mgr:get_fish(player)
    local list = {}
    for _, fish in pairs(self.Fish) do
        if fish.Owner == player then list[#list + 1] = fish end
    end
    table.sort(list, function(a, b) return a.Id < b.Id end)
    return list
end

function Mgr.weight(_, fish)
    return FishCatch.weight(GameCfg.Fish[fish.fish_id], fish.mult)
end

function Mgr.Price(_, fish)
    return FishCatch.Price(GameCfg.Fish[fish.fish_id], fish.mult)
end

-- 收鱼第一段：停掉攻击、AI、携带与咬移动，并清掉唤醒计时。
local function cleanup_fish_attacks(self, fish)
    self:end_boss_attack(fish, 'gone')
    self:end_air_attacks(fish, 'gone')
    if self.ai then self.ai:remove(fish) end
    if fish.Carry then self:release_carried(fish, nil, 'died') end
    self:end_bite(fish, 'gone')
    if fish.discharge_at then publishBite(self, GarBiteNotice.clear(fish.Id, 'gone')) end
    self:end_move(fish, 'gone')
    fish.wake_at, fish.MoveName = nil, nil
end

-- 收鱼第二段：回收技能、连接、持有登记、载体与挂点。
local function cleanup_fish_assets(self, fish)
    if self.Ability then self.Ability:remove_fish(fish) end
    for _, conn in ipairs(fish.conns or {}) do conn:Disconnect() end
    fish.conns = nil
    if fish.holder and self.held[fish.holder.UserId] == fish then self.held[fish.holder.UserId] = nil end
    MgrFishCarrier:despawn(fish.carrier)
    if fish.mount then pcall(function() fish.mount:Destroy() end) end
    fish.mount = nil
end

function Mgr:cleanup_fish(fish)
    if not fish or fish.cleaned then return end
    fish.cleaned = true
    cleanup_fish_attacks(self, fish)
    self.Fish[fish.Id] = nil
    self:publish_combat(fish, true)
    cleanup_fish_assets(self, fish)
end

function Mgr:on_carrier_died(carrier)
    local fish = self:find_by_carrier(carrier)
    if not fish then return false end
    local killed = self:take_killed(fish)
    if killed and type(self.on_killed) == 'function' then
        self.on_killed({
            fishId = killed.fishId,
            mult = killed.mult,
            zoneId = GameCfg.Fish[killed.fishId] and GameCfg.Fish[killed.fishId].ZoneId or nil,
            position = killed.position,
        })
    end
    return killed ~= nil
end

function Mgr:remove(fish)
    if not fish or fish.cleaned then return end
    self.Fish[fish.Id] = nil
    if fish.tree and fish.tree.is_detached ~= true then fish.tree:dispose() end
    self:cleanup_fish(fish)
    if type(self.on_state_changed) == 'function' then self.on_state_changed(fish) end
end

function Mgr:start()
    if self.ai then self.ai:start() end
    self.World = service('World')
    local now = self:now()
    for _, fish in pairs(self.Fish) do
        if fish.Flight and not fish.air_attacks and GameCfg.Fish[fish.fish_id].ZoneId == 'reefIsland' then
            local profile = fish.Flight.profile
            fish.air_attacks = {}
            fish.NextReefDiveAt = now + (profile.DiveIntervalSec or math.huge)
            fish.NextThrowAt = now + (profile.ThrowIntervalSec or math.huge)
            fish.flight_at = now
        end
    end
    self:start_combat_channel()
end

-- 断开一条玩家事件连接（Added/Died 可能只建了其中一个）。
local function disconnect_links(links)
    if links.Added then links.Added:Disconnect() end
    if links.Died then links.Died:Disconnect() end
end

-- 停机第一段：停鱼身上的攻击、水面腾跃状态与携带。
local function stop_fish_attacks(self, fish)
    self:end_air_attacks(fish, 'stop')
    self:end_boss_attack(fish, 'stop')
    if fish.Aquatic then fish.Aquatic.leap=nil; fish.Aquatic.head_at=nil end
    if fish.Carry then self:release_carried(fish, nil, 'stop') end
end

-- 停机第二段：停 AI 侧对这条鱼的咬与移动。
local function stop_fish_ai(self, fish)
    self:end_bite(fish, 'stop')
    self:end_move(fish, 'stop')
    if fish.Carry then self:release_carried(fish, nil, 'stop') end
end

function Mgr:clear_links(player)
    local links = self.links[player.UserId]
    if not links then return end
    disconnect_links(links)
    self.links[player.UserId] = nil
end

function Mgr:stop()
    for _, fish in pairs(self.Fish) do stop_fish_attacks(self, fish) end
    if self.ai then
        self.ai:stop()
        for _, fish in pairs(self.Fish) do stop_fish_ai(self, fish) end
    end
    for _, links in pairs(self.links) do disconnect_links(links) end
    self.links = {}
    if self.combat_request_conn then self.combat_request_conn:Disconnect() end
    self.combat_request_conn = nil
end

-- 玩家死亡：清掉指向他的首领预警（连同水面腾跃状态）。
local function end_died_boss_warn(self, fish, player)
    if not (fish.boss_warn and fish.boss_warn.Target == player) then return end
    self:end_boss_attack(fish, 'gone')
    if fish.Aquatic then fish.Aquatic.leap=nil; fish.Aquatic.head_at=nil end
end

-- 玩家死亡：放开指向他的携带。
local function release_died_carry(self, fish, player)
    if fish.Carry and fish.Carry.target_player == player then self:release_carried(fish, nil, 'gone') end
end

-- 玩家死亡：清掉指向他的咬与移动目标。
local function drop_died_bite_move(self, fish, player)
    if fish.bite_aim and fish.bite_aim.Target == player then self:end_bite(fish, 'gone') end
    if fish.Move and fish.Move.Target == player then self:end_move(fish, 'gone') end
end

function Mgr:on_died(player)
    for _, fish in pairs(self.Fish) do
        end_died_boss_warn(self, fish, player)
        release_died_carry(self, fish, player)
    end
    if self.ai then
        for _, current in pairs(self.Fish) do
            self.ai:custom(current)
            if current.heading then self:set_heading(current, current.heading.x, current.heading.z) end
            release_died_carry(self, current, player)
            drop_died_bite_move(self, current, player)
        end
    end
    if self.cast and self.cast.abort then self.cast:abort(player) end
end

function Mgr:watch_character(player, character)
    local links = self.links[player.UserId]
    if links.Died then links.Died:Disconnect() end
    links.Died = nil
    if not character then return end
    self:isolate_character(character)
    local controller = character.Controller
    if controller and controller.Died then
        links.Died = controller.Died:Connect(function() self:on_died(player) end)
    end
end

function Mgr:on_player_added(player)
    self:clear_links(player)
    local links = {}
    self.links[player.UserId] = links
    links.Added = player.CharacterAdded:Connect(function(character)
        self:watch_character(player, character)
    end)
    self:watch_character(player, player.Character)
end

-- 玩家离场：把 AI 交回自动，并按当前朝向定住。
local function release_ai_fish(self, fish)
    if not self.ai then return end
    self.ai:custom(fish)
    if fish.heading then self:set_heading(fish, fish.heading.x, fish.heading.z) end
end

-- 玩家离场：放开指向他的携带、首领预警与水面腾跃状态。
local function drop_player_holds(self, fish, player)
    if fish.Carry and fish.Carry.target_player == player then self:release_carried(fish, nil, 'gone') end
    if fish.boss_warn and fish.boss_warn.Target == player then
        self:end_boss_attack(fish, 'gone')
        if fish.Aquatic then fish.Aquatic.leap=nil; fish.Aquatic.head_at=nil end
    end
end

-- 玩家离场：清掉指向他的咬、移动、仇恨表与目标覆盖。
local function drop_player_aims(self, fish, player)
    if fish.bite_aim and fish.bite_aim.Target == player then self:end_bite(fish, 'gone') end
    if fish.Move and fish.Move.Target == player then self:end_move(fish, 'gone') end
    if fish.threat then fish.threat[player] = nil end
    if fish.target_override == player then fish.target_override = nil end
end

-- 玩家离场：把他的待提鱼改成在逃（没鱼种配置时按 1 秒）。
local function drop_awaited_fish(self, fish)
    if fish.State ~= Mgr.State.await_lift then return end
    local species = GameCfg.Fish[fish.fish_id]
    self:set_state(fish, Mgr.State.escaping)
    fish.escape_at = self:now()
    fish.flee_at = self:now() + (species and species.EscapeSec or 1)
    fish.Owner = nil
    fish.holder = nil
end

function Mgr:on_player_removing(player)
    self:clear_links(player)
    for _, fish in pairs(self.Fish) do
        release_ai_fish(self, fish)
        drop_player_holds(self, fish, player)
        drop_player_aims(self, fish, player)
    end
    for _, fish in ipairs(self:get_fish(player)) do
        drop_awaited_fish(self, fish)
    end
end

-- 受控期间要整体后移的计时字段（退出受控时按冻结时长补齐）。
local CONTROLLED_CLOCK_KEYS = { 'ActiveUntil', 'SpecialAt', 'JabAt', 'PinchAt', 'ChargeAt',
    'JumpAt', 'RoarAt', 'TailAt', 'ClawAt', 'NextDischargeAt', 'WakeAt',
    'NextReefDiveAt', 'NextThrowAt' }

-- 读 AI 控制状态：AI 停摆或外部控制接口返回 true 即为受控（读失败按受控处理）。
local function read_controlled(self, fish)
    local controlled = self.ai.Stopped == true
    if not (self.Modifier and self.Modifier.is_controlled) then return controlled end
    local ok, value = pcall(self.Modifier.is_controlled, self.Modifier, fish)
    if not ok then print('[FishTree] 控制读取失败', fish.Id, tostring(value)); return true end
    return controlled or value == true
end

-- 刚进入受控：清掉相位、攻击、咬、移动与携带，把 AI 停在原地。
local function enter_controlled(self, fish, now)
    fish.control_at = now
    fish.official_roll_from, fish.roll_from = nil, nil
    if fish.Phase then fish.Phase.pending = nil end
    self:end_boss_attack(fish, 'controlled')
    if fish.Aquatic then
        fish.Aquatic.leap,fish.Aquatic.head_at,fish.Aquatic.head_center=nil,nil,nil
        fish.Aquatic.last_at=now
    end
    if fish.Flight then fish.Flight.Phase = 'cruise'; fish.dive_active = false end
    self:end_bite(fish, 'controlled')
    self:end_move(fish, 'controlled')
    self:end_air_attacks(fish, 'controlled')
    if fish.Flight then fish.air_attacks = {} end
    if fish.Carry then self:release_carried(fish, nil, 'controlled') end
end

-- 退出受控：把冻结期间的各类计时按 elapsed 整体后移。
local function shift_controlled_clocks(_self, fish, now)
    local elapsed = now - fish.control_at
    for _, key in ipairs(CONTROLLED_CLOCK_KEYS) do
        if fish[key] then fish[key] = fish[key] + elapsed end
    end
    if fish.Phase then
        for key, at in pairs(fish.Phase.cooldown) do fish.Phase.cooldown[key] = at + elapsed end
    end
    if fish.Flight then fish.Flight.next_dive_at = fish.Flight.next_dive_at + elapsed end
    if fish.Aquatic then
        fish.Aquatic.next_leap_at=fish.Aquatic.next_leap_at+elapsed
        fish.Aquatic.last_at=now
    end
    fish.control_at = nil
end

function Mgr:ai_controlled(fish, now)
    if not self.ai then return false end
    if read_controlled(self, fish) then
        if not fish.control_at then enter_controlled(self, fish, now) end
        self.ai:pause(fish, true)
        fish.carrier.body.LinearVelocity = Vector3.New(0, 0, 0)
        fish.combat_step_at, fish.flight_at, fish.phase_at = now, now, now
        return true
    end
    if fish.control_at then
        shift_controlled_clocks(self, fish, now)
        self.ai:pause(fish, false)
        if fish.heading then self:set_heading(fish, fish.heading.x, fish.heading.z) end
    end
    return false
end

function Mgr:update()
    self:frame_clock().on_frame:invoke({ dt = 0, now = self:now() })
    self:enforce_escape_cap(nil)
end

function Mgr.new(opts)
  local clock = type(opts) == 'table' and opts.clock or nil; validate_clock(clock, 'FishTree.new')
  return setmetatable({ Fish = {}, next_id = 0, held = {}, links = {}, clock = clock }, { __index = Mgr })
end

-- 失败日志上下文：优先走注入的 logger.error，否则 print。
local function damage_fail_logger(self, fish)
  local logger = rawget(self, 'logger')
  local ctx = { context = 'FishTree.damage_fish (fish=' .. tostring(fish.Id) .. ')', logger = logger }
  local function log_fail(stage, err)
    local msg = string.format('[FishTree] damage_fish %s失败 fish=%s error=%s', stage, tostring(fish.Id), tostring(err))
    if logger and type(logger.error) == 'function' then
      pcall(logger.error, logger, msg)
    else
      print(msg)
    end
  end
  return ctx, log_fail
end

-- 读载体当前血量：missing 视为 0，其它读失败返回 nil 与原因。
local function read_carrier_health(carrier, ctx, log_fail)
  local ok_cur, cur_health, reason_cur = EngineRead.read_field(carrier, 'Health', ctx)
  if not ok_cur then
    if reason_cur ~= 'missing' then
      log_fail('读取载体血量', reason_cur)
      return nil, reason_cur
    end
    return 0
  end
  if not Number.is_finite_number(cur_health) then
    log_fail('读取载体血量', 'non-finite:' .. tostring(cur_health))
    return nil, 'invalid-health'
  end
  return cur_health
end

-- 把新血量写到控制器（存在时）：返回控制器、原血量与失败原因。
local function write_controller_health(carrier, health, ctx, log_fail)
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_field(carrier, 'Controller', ctx)
  if not ok_ctrl and reason_ctrl ~= 'missing' then
    log_fail('读取控制器', reason_ctrl)
    return nil, nil, reason_ctrl
  end
  local prev_health = nil
  if ok_ctrl and controller then
    local ok_ch, ch_val = EngineRead.read_field(controller, 'Health', ctx)
    if ok_ch then prev_health = ch_val end
    local ok_cw, _, reason_cw = EngineRead.write_field(controller, 'Health', health, ctx)
    if not ok_cw then
      log_fail('写入控制器血量', reason_cw)
      return nil, nil, reason_cw
    end
  end
  return controller, prev_health
end

-- 击杀或状态变更通知：返回 true 或 false 与失败原因。
local function notify_health_change(self, fish, carrier, health, log_fail)
  local on_state_changed = rawget(self, 'on_state_changed')
  if health <= 0 then
    local ok_died, died_res = pcall(self.on_carrier_died, self, carrier)
    if ok_died and died_res ~= false then return true end
    local err = not ok_died and tostring(died_res) or 'on-carrier-died-failed'
    log_fail('写入击杀状态', err)
    return false, err
  end
  if type(on_state_changed) ~= 'function' then return true end
  local ok_chg, chg_err = pcall(on_state_changed, fish)
  if ok_chg then return true end
  log_fail('通知状态变更', chg_err)
  return false, tostring(chg_err)
end

-- 受伤前置校验：鱼在场且伤害是正数。
local function damage_args_ok(self, fish, amount)
  if type(fish) ~= 'table' or self.Fish[fish.Id] ~= fish then return false, 'invalid-fish' end
  if not Number.is_finite_number(amount) or amount <= 0 then return false, 'invalid-amount' end
  return true
end

-- 载体血量写失败时，把先前写进去的控制器血量回滚。
local function rollback_controller_health(controller, prev_ctrl_health, ctx)
  if controller and prev_ctrl_health ~= nil then
    EngineRead.write_field(controller, 'Health', prev_ctrl_health, ctx)
  end
end

function Mgr:damage_fish(fish, amount)
  local args_ok, args_reason = damage_args_ok(self, fish, amount)
  if not args_ok then return false, args_reason end
  local carrier = fish.carrier
  if not carrier then return false, 'missing-carrier' end
  local ctx, log_fail = damage_fail_logger(self, fish)
  local cur_health, reason = read_carrier_health(carrier, ctx, log_fail)
  if not cur_health then return false, reason end
  local health = cur_health - amount
  if health < 0 then health = 0 end
  local controller, prev_ctrl_health, ctrl_reason = write_controller_health(carrier, health, ctx, log_fail)
  if ctrl_reason then return false, ctrl_reason end
  local ok_hw, _, reason_hw = EngineRead.write_field(carrier, 'Health', health, ctx)
  if not ok_hw then
    rollback_controller_health(controller, prev_ctrl_health, ctx)
    log_fail('写入载体血量', reason_hw)
    return false, reason_hw
  end
  return notify_health_change(self, fish, carrier, health, log_fail)
end

function Mgr:fault(fish, reason)
  if type(fish) ~= 'table' or self.Fish[fish.Id] ~= fish then return false end
  if not fish.fault_dock or not fish.tree or fish.tree.is_detached == true then return false end
  fish.fault_dock:effect('fault', function()
    error(tostring(reason or 'fish'), 0)
  end)
  return fish.tree.fault ~= nil
end

validate_clock = function(clock, caller)
  if type(clock) ~= 'table' or type(clock.now) ~= 'function' or type(clock.on_frame) ~= 'table' then
    error(tostring(caller or 'FishTree') .. ' 缺少有效的注入时钟（需包含 now 与 on_frame）', 3)
  end
  return clock
end

return Mgr
