local GameCfg = require('common.rules.game_cfg')
local FishCatch = require('common.rules.fish_catch')
local MathWaterJudge = require('common.rules.math_water_judge')
local MgrFishCarrier = require('server.host.fish_carrier')
local WorldQuery = require('server.host.world_query')
local WildPhase = require('server.gameplay.fish.phases.wild')
local LiftedPhase = require('server.gameplay.fish.phases.lifted')
local EscapingPhase = require('server.gameplay.fish.phases.escaping')
local CombatPhase = require('server.gameplay.fish.phases.combat')
local BossPhase = require('server.gameplay.fish.phases.boss')
local FishLifecycle = require('server.gameplay.fish.lifecycle')
local Spoke = require('common.packages.spoke.api')
local SpokeTree, Effect, State = Spoke.SpokeTree, Spoke.Effect, Spoke.State; local validate_clock ---@type fun(clock: any, caller?: string): table
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

---@class FishZone
---@field Id string
---@field Scene? FishScene

---@class FishScene
---@field Boundary? FishBoundary
---@field Waters? table

---@class FishBoundary
---@field MinX number
---@field MaxX number
---@field MinZ number
---@field MaxZ number

---@class FishHost
---@field Fish table<integer, table>
---@field next_id integer
---@field held table
---@field links table
---@field clock table
---@field World? table
---@field zone_snapshot? table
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
---@field update_drop_fall function
---@field end_air_attacks function
---@field end_boss_attack function
---@field release_carried function
---@field end_bite function
---@field end_move function
---@field publish_bite function
---@field publish_combat function
---@field start_combat_channel function
---@field enforce_escape_cap function
---@field take_killed function
---@field cleanup_fish function
---@field on_carrier_died function
---@field start function
---@field clear_links function
---@field stop function
---@field on_died function
---@field watch_character function
---@field on_player_added function
---@field on_player_removing function
---@field ai_controlled function
---@field damage_fish function
---@field set_anim_state function
---@field sync_anim_for_state function
---@field trigger_attack_anim function
---@field lifecycle_env? table
local Mgr = { Fish = {}, next_id = 0, held = {}, links = {} }

local function createUnit(self, kind, props)
    if self.CreateUnit then return self.CreateUnit(kind, props) end
    local ok, unit, reason = WorldQuery.create_unit(self.World, kind, props)
    if not ok then return nil, reason end
    return unit
end

Mgr.State = {
    await_lift = 'awaitLift', held = 'held', escaping = 'escaping',
    Combat = 'combat', attacking = 'attacking', sleeping = 'sleeping', wild = 'wild', flying = 'flying',
}

local function cfg() return GameCfg.FishUnit end
local distanceSq = FishBehaviorKit.distance_sq
local readPosition = FishBehaviorKit.read_position
local flatDirection = FishBehaviorKit.flat_direction

function Mgr:now()
    local clock = rawget(self, 'clock')
    if type(clock) == 'table' and type(clock.now) == 'function' then return clock.now() end
    local ok_w, world = WorldQuery.get_world(self.World)
    if not ok_w or not world or type(world.GetServerTime) ~= 'function' then error('Fish:now 缺少注入时钟或 World', 2) end
    return world:GetServerTime()
end

local function towardWater(pos, zone_snapshot)
    local snap = zone_snapshot or Mgr.zone_snapshot
    local waters = (type(snap) == 'table' and snap.Waters) or GameCfg.Water.Zones
    local scenes = type(snap) == 'table' and snap.Zones or nil
    for _, zone in ipairs(GameCfg.Zones) do
        ---@cast zone FishZone
        local scene = (scenes and scenes[zone.Id]) or zone.Scene
        local bounds = scene and scene.Boundary
        if scene and bounds and scene.Waters and #scene.Waters > 0
            and pos.x > bounds.MinX and pos.x < bounds.MaxX and pos.z > bounds.MinZ and pos.z < bounds.MaxZ then
            waters = scene.Waters
            break
        end
    end
    return MathWaterJudge.toward(waters, pos)
end

local function inWater(pos, zone_snapshot)
    local snap = zone_snapshot or Mgr.zone_snapshot
    for _, zone in ipairs((type(snap) == 'table' and snap.Waters) or GameCfg.Water.Zones) do
        if MathWaterJudge.in_zone(zone, { x = pos.x, y = zone.SurfaceY, z = pos.z }) then return zone end
    end
end

local function publishBite(self, payload)
    local ok, err = pcall(self.publish_bite, self, payload)
    if not ok then print('[Fish] 首领咬预警推送失败', payload.kind, 'fish=' .. tostring(payload.fishId), tostring(err)) end
end

LiftedPhase.install(Mgr, { cfg = cfg, world_query = WorldQuery, createUnit = createUnit, readPosition = readPosition })
EscapingPhase.install(Mgr, {
    cfg = cfg, world_query = WorldQuery, readPosition = readPosition, distanceSq = distanceSq,
    flatDirection = flatDirection, towardWater = towardWater, inWater = inWater,
    carrier_host = MgrFishCarrier,
})
CombatPhase.install(Mgr, {
    distanceSq = distanceSq, readPosition = readPosition, flatDirection = flatDirection,
    towardWater = towardWater, inWater = inWater, publishBite = publishBite,
})

local function noCollide(unit, other)
    WorldQuery.set_no_collision(unit, other)
end

function Mgr:isolate(fish)
    local body = fish.carrier.body
    local receiver = fish.carrier.receiver
    for _, player in ipairs(self:players()) do
        noCollide(body, player.Character)
        noCollide(receiver, player.Character)
    end
    for _, other in pairs(self.Fish) do
        if other ~= fish and other.carrier then
            noCollide(body, other.carrier.body)
            noCollide(body, other.carrier.receiver)
            noCollide(other.carrier.body, receiver)
            noCollide(receiver, other.carrier.receiver)
        end
    end
end

function Mgr:isolate_character(character)
    for _, fish in pairs(self.Fish) do
        if fish.carrier then
            noCollide(fish.carrier.body, character)
            noCollide(fish.carrier.receiver, character)
        end
    end
end

function Mgr.players(self)
    local players_svc = type(self) == 'table' and rawget(self, 'players_service') or nil
    local _, list = WorldQuery.players_list(players_svc)
    return list
end

local DEFAULT_ANIM_STATE = { IDLE = 'idle', LIFTED = 'lifted', MOVE = 'move', STUN = 'stun' }

local function safe_now(self)
    local ok, value = pcall(self.now, self) -- 未注入时钟且 World 缺 GetServerTime 时返回 nil 降级动画时钟
    return ok and type(value) == 'number' and value or nil
end

local function semantic_anim_state(state)
    local anim = MgrFishCarrier.ANIM_STATE or DEFAULT_ANIM_STATE
    if state == Mgr.State.await_lift or state == Mgr.State.wild then
        return anim.IDLE
    end
    if state == Mgr.State.held then
        return anim.LIFTED or anim.IDLE
    end
    if state == Mgr.State.escaping or state == Mgr.State.flying or state == Mgr.State.Combat then
        return anim.MOVE
    end
    if state == Mgr.State.sleeping or state == 'stunned' then
        return anim.STUN
    end
    return anim.IDLE
end

function Mgr:set_anim_state(fish, anim_state, now)
    if not (fish and fish.carrier) or type(MgrFishCarrier.set_anim_state) ~= 'function' then return false end
    return MgrFishCarrier:set_anim_state(fish.carrier, anim_state, now or safe_now(self))
end

function Mgr:sync_anim_for_state(fish, now)
    if not fish then return false end
    return self:set_anim_state(fish, semantic_anim_state(fish.State), now)
end

function Mgr:trigger_attack_anim(fish, now)
    if not (fish and fish.carrier) or type(MgrFishCarrier.trigger_attack_anim) ~= 'function' then return false end
    return MgrFishCarrier:trigger_attack_anim(fish.carrier, now or safe_now(self))
end

function Mgr:set_state(fish, value)
    fish.State = value
    if fish.state_signal and fish.state_signal:now() ~= value then fish.state_signal:set(value) end
    self:set_anim_state(fish, semantic_anim_state(value))
    if type(self.on_state_changed) == 'function' then self.on_state_changed(fish) end
end

function Mgr:frame_clock()
    return validate_clock(rawget(self, 'clock'), 'Fish:frame_clock')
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
    if fish.drop_fall and self.update_drop_fall then
        self:update_drop_fall(fish, now)
    end
    if self.ai then
        if not MgrFishCarrier:sync_ai_position(fish.carrier) then self:remove(fish); return nil end
        if type(self.ai.tick) == 'function' then self.ai:tick(fish) end
    end
    local controlled = self:ai_controlled(fish, now)
    local dt = fish.anim_at and math.max(0, now - fish.anim_at) or 0
    fish.anim_at = now
    if type(MgrFishCarrier.update_animation) == 'function' then
        MgrFishCarrier:update_animation(fish.carrier, now, dt)
    end
    if controlled and not (fish.flee_at ~= nil and now >= fish.flee_at) then return nil end
    return now
end

BossPhase.install(Mgr, {
    cfg = cfg, readPosition = readPosition, flatDirection = flatDirection,
    towardWater = towardWater, inWater = inWater, publishBite = publishBite,
    carrier_host = MgrFishCarrier, game_cfg = GameCfg,
})
FishLifecycle.install(Mgr, {
    cfg = cfg, world_query = WorldQuery, readPosition = readPosition, publishBite = publishBite,
    carrier_host = MgrFishCarrier, game_cfg = GameCfg,
})

local function projection_log(self, operation, fish, err)
    local logger = self.logger
    local msg, label = '[Fish] operation=' .. operation, 'fish=' .. tostring(fish.Id)
    if logger and type(logger.error) == 'function' then logger.error(msg, label, tostring(err))
    else print(msg, label, tostring(err)) end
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
        local started = false
        local function start()
            if started or self.Fish[fish.Id] ~= fish then return end
            local ok, result = pcall(projection.start, projection, fish.Id)
            if ok and result == true then started = true; return end
            projection_log(self, 'AiStart', fish, ok and 'start returned false' or result)
        end
        start()
        es:subscribe(self:frame_clock().on_frame, start)
        es:on_cleanup(function()
            if not started or type(projection.stop) ~= 'function' then return end
            local ok, err = pcall(projection.stop, projection, fish.Id)
            if not ok then projection_log(self, 'AiStop', fish, err) end
        end)
    end)
end

local TREE_PHASES = {
    { key = 'lifted', memo = 'IsLifted', name = 'LiftedPhase', mod = LiftedPhase },
    { key = 'combat', memo = 'IsCombat', name = 'CombatPhase', mod = CombatPhase },
    { key = 'escaping', memo = 'IsEscaping', name = 'EscapingPhase', mod = EscapingPhase },
    { key = 'wild', memo = 'IsWild', name = 'WildPhase', mod = WildPhase },
}

function Mgr:spawn_tree(fish)
    fish.state_signal = State.new('FishState:' .. tostring(fish.Id), fish.State)
    fish.holder_tree_state = State.new('HolderTree:' .. tostring(fish.Id), fish.holder_tree)
    local host = self
    local root = Effect.new('Fish:' .. tostring(fish.Id), function(s)
        s:on_cleanup(function() host:cleanup_fish(fish) end)
        local phase = s:memo('FishLifePhase', function(ms) return lifePhase(ms:d(fish.state_signal)) end)
        for _, entry in ipairs(TREE_PHASES) do
            local flag = s:memo(entry.memo, function(ms) return ms:d(phase) == entry.key end)
            s:phase(entry.name, flag, function(ps) entry.mod.mount(host, fish, ps) end)
        end
        fish.fault_dock = s:dock('FaultDock:' .. tostring(fish.Id))
        host:mount_ai_projection(fish, s, phase)
    end)
    fish.tree = SpokeTree.spawn('Fish:' .. tostring(fish.Id), root, self.logger and { logger = self.logger } or nil)
    return fish.tree
end

local function spawn_fish_entry(self, fish_id, species, mult, position, player, state_name, extra, create_unit)
    local c = cfg()
    local spawn_now = safe_now(self)
    local carrier, err = MgrFishCarrier:spawn({
        CreateUnit = create_unit, Position = position, fish_id = fish_id, mult = mult,
        MaxHealth = species.Health, model_id = species.Model, Player = player,
        GravityEnabled = false, LinearDamping = c.LinearDamping, AngularDamping = c.AngularDamping,
        now = spawn_now,
    })
    if not carrier then return nil, err end
    self.next_id = self.next_id + 1
    local fish = {
        Id = self.next_id, Owner = player, fish_id = fish_id, mult = mult,
        carrier = carrier, State = state_name, Anchor = position, threat = {},
        anim_at = spawn_now,
    }
    if extra then for k, v in pairs(extra) do fish[k] = v end end
    self.Fish[fish.Id] = fish
    if carrier.receiver and carrier.receiver.Controller then
        WorldQuery.set_lifted_enabled(carrier.receiver.Controller, false)
    end
    self:set_anim_state(fish, semantic_anim_state(state_name), spawn_now)
    self:isolate(fish)
    self:spawn_tree(fish)
    return fish
end

function Mgr:spawn_landed(player, catch, position)
    local species = catch and GameCfg.Fish[catch.fishId]
    if not (player and species and type(catch.mult) == 'number') then return nil, 'bad-catch' end
    local fish, err = spawn_fish_entry(self, catch.fishId, species, catch.mult, position, player, Mgr.State.await_lift, {
        LiftAttempts = 0, await_lift_at = safe_now(self),
        holder_tree = self.get_player_tree and self:get_player_tree(player) or nil,
    }, self.CreateUnit)
    if not fish then return nil, err end
    local body = fish.carrier.body
    if body and body.OnLiftedBegin then
        fish.conns = { body.OnLiftedBegin:Connect(function(liftunit) self:on_lifted(fish, liftunit) end) }
        if body.OnLiftedEnd then
            fish.conns[#fish.conns + 1] = body.OnLiftedEnd:Connect(function() self:release(fish, 'liftEnd') end)
        end
    end
    if not self:request_lift(fish) then
        print('[Fish] 上岸抓举首次请求未受理', player.UserId, 'fish=' .. tostring(fish.Id))
    end
    if type(self.on_state_changed) == 'function' then self.on_state_changed(fish) end
    return fish
end

function Mgr:spawn_blast_fish(fishId, mult, position, owner)
    local species = GameCfg.Fish[fishId]
    if not species or type(mult) ~= 'number' or not position then return nil, 'bad-fish' end
    local ttl = (GameCfg.Ability.Throw and GameCfg.Ability.Throw.FishTtlSec) or 60
    local fish, err = spawn_fish_entry(self, fishId, species, mult, position, owner, Mgr.State.wild, {
        wild_until = self:now() + ttl,
    }, self.CreateUnit)
    if not fish then return nil, err end
    if type(self.on_state_changed) == 'function' then self.on_state_changed(fish) end
    return fish
end

function Mgr:find_by_carrier(carrier)
    for _, fish in pairs(self.Fish) do
        if fish.carrier == carrier then return fish end
    end
end

function Mgr:get_fish(player)
    local list = {}
    for _, fish in pairs(self.Fish) do
        if fish.Owner == player then list[#list + 1] = fish end
    end
    table.sort(list, function(a, b) return a.Id < b.Id end)
    return list
end

function Mgr.weight(_, fish) return FishCatch.weight(GameCfg.Fish[fish.fish_id], fish.mult) end
function Mgr.price(_, fish) return FishCatch.price(GameCfg.Fish[fish.fish_id], fish.mult) end

function Mgr:remove(fish)
    if not fish or fish.cleaned then return end
    self.Fish[fish.Id] = nil
    if fish.tree and fish.tree.is_detached ~= true then fish.tree:dispose() end
    self:cleanup_fish(fish)
    if type(self.on_state_changed) == 'function' then self.on_state_changed(fish) end
end

function Mgr:update()
    self:frame_clock().on_frame:invoke({ dt = 0, now = self:now() })
    self:enforce_escape_cap(nil)
end

function Mgr.new(opts)
    local clock = type(opts) == 'table' and opts.clock or nil
    validate_clock(clock, 'Fish.new')
    return setmetatable({
        Fish = {}, next_id = 0, held = {}, links = {}, clock = clock,
        zone_snapshot = type(opts) == 'table' and opts.zone_snapshot or nil,
    }, { __index = Mgr })
end

function Mgr:fault(fish, reason)
    if type(fish) ~= 'table' or self.Fish[fish.Id] ~= fish then return false end
    if not fish.fault_dock or not fish.tree or fish.tree.is_detached == true then return false end
    fish.fault_dock:effect('fault', function() error(tostring(reason or 'fish'), 0) end)
    return fish.tree.fault ~= nil
end

validate_clock = function(clock, caller)
    if type(clock) ~= 'table' or type(clock.now) ~= 'function' or type(clock.on_frame) ~= 'table' then
        error(tostring(caller or 'Fish') .. ' 缺少有效的注入时钟（需包含 now 与 on_frame）', 3)
    end
    return clock
end

return Mgr