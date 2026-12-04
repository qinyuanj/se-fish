local GameCfg = require('common.rules.game_cfg')
local MgrFishCarrier = require('server.host.fish_carrier')
local CarryMount = require('common.rules.carry_mount')
local CommonBossPhase = require('common.rules.boss_phase')
local GarBiteNotice = require('common.rules.gar_bite_notice')
local BossMoves = require('common.cfg.boss_moves')
local BossFlight = require('server.gameplay.fish.phases.boss_flight')
local BossAquatic = require('server.gameplay.fish.phases.boss_aquatic')
local WorldQuery = require('server.host.world_query')

---@class FishBossAttackConfig
---@field Range number
---@field WindupSec number
---@field Width number

---@class FishBossAttackEvent
---@field Name string
---@field Damage number
---@field lethal? boolean

---@class FishBossPosition
---@field x number
---@field y number
---@field z number

---@class FishBossReadyZone
---@field Scene FishBossReadyScene

---@class FishBossReadyScene
---@field Boundary FishTreeBoundary
---@field Waters table

local BossPhase = {}
local BossBehavior = {}

local function scene_at(pos, game_cfg, zone_snapshot)
    local scenes = type(zone_snapshot) == 'table' and (zone_snapshot.Zones or zone_snapshot) or nil
    for _, zone in ipairs((game_cfg or GameCfg).Zones) do
        ---@cast zone FishTreeZone
        local scene = (scenes and scenes[zone.Id]) or zone.Scene
        local boundary = scene and scene.Boundary
        if boundary and pos.x >= boundary.MinX and pos.x <= boundary.MaxX
            and pos.z >= boundary.MinZ and pos.z <= boundary.MaxZ then
            return scene
        end
    end
    return nil
end

local function hit_players_in_radius(self, fish, center, radius, damage, kind, check_y, skip_player)
    local hit = false
    for _, player in ipairs(self:players()) do
        if player ~= skip_player then
            local valid, cp = self:is_target_valid(player, center)
            if valid and (cp.x - center.x) ^ 2 + (cp.z - center.z) ^ 2 <= radius ^ 2
                and (not check_y or math.abs(cp.y - center.y) <= radius) then
                hit = self:hit(fish, player, damage, kind) or hit
            end
        end
    end
    return hit
end

function BossBehavior.boss_phase_enabled(self, fishId)
    local game_cfg = self.boss_env and self.boss_env.game_cfg or GameCfg
    local species = game_cfg.Ability.BossPhase.Species
    return type(species) == 'table' and species[fishId] == true
end

function BossBehavior.hit(self, fish, target, damage, kind, log_label)
    if not target or not self.Vitals or type(damage) ~= 'number' or damage <= 0 then return false end
    local applied = self.Vitals:apply_hit(self.Vitals:new_hit(fish, 'fishAttack'), target, damage)
    if applied then
        if log_label then
            print('[FishTree] ' .. log_label, fish.fish_id, damage, 'fish=' .. tostring(fish.Id))
        else
            print('[FishTree] 命中', kind or 'attack', fish.fish_id, damage, 'fish=' .. tostring(fish.Id))
        end
    end
    return applied == true
end

function BossBehavior.update_boss_phase(self, fish, now, pos)
    local env = self.boss_env
    local game_cfg = env.game_cfg
    local carrier_host = env.carrier_host
    if self.ai then self.ai:custom(fish) end
    local state = fish.Phase
    if not state then self:remove(fish); return end
    local params = (game_cfg.FishCombat and game_cfg.FishCombat[fish.Fight]) or game_cfg.Ability.BossPhase.Chase
    local target, tpos = self:choose_target(fish, pos, params)
    ---@type number
    local dt = math.max(0, now - (fish.phase_at or now))
    fish.phase_at = now
    WorldQuery.set_velocity(fish.carrier.body, Vector3.New(0, 0, 0))
    local events = CommonBossPhase.update(state, now, dt, {
        Health = fish.carrier.Health, MaxHealth = fish.carrier.MaxHealth,
        alive = not fish.carrier.dead, Target = tpos, pos = pos,
    })
    if fish.boss_warn and (events.phase_changed or events.interrupted or not state.alive) then
        self:end_boss_attack(fish, events.to or events.Reason or 'gone')
    end
    if events.phase_changed then
        self:release_carried(fish, nil, 'phase')
        self:end_air_attacks(fish, 'phase')
        self:end_move(fish, 'phase')
        fish.Aquatic = nil
        if events.to == 'water' then
            self:start_aquatic(fish, now)
        else
            local p = fish.combat_position
            fish.carrier.body.Position = Vector3.New(p.x, p.y, p.z)
            carrier_host:sync_position(fish.carrier, Vector3.New(p.x, p.y, p.z))
        end
        self:publish_combat(fish)
        print('[FishTree] 首领阶段', fish.fish_id, events.to, events.Percent)
        return
    end
    if state.Phase == 'water' then self:update_aquatic(fish, now); return end
    if state.pending and not fish.boss_warn then
        local fx, fz = env.flatDirection(tpos.x - pos.x, tpos.z - pos.z)
        fx, fz = fx or 0, fz or 1
        self:face(fish, fx, fz)
        local attackCfg = game_cfg.Ability.BossPhase.Attacks[state.pending.Name]
        ---@cast attackCfg FishBossAttackConfig
        local row = BossMoves.get(BossMoves.key_of(game_cfg.Fish[fish.fish_id], fish.fish_id), state.pending.Name)
        fish.boss_warn = { Origin = { x = pos.x, y = pos.y, z = pos.z }, facing = { x = fx, z = fz }, Target = target }
        if self.trigger_attack_anim then self:trigger_attack_anim(fish, now) end
        if not (row and row.Warning.Kind == 'none') then
            local notice = GarBiteNotice.lock(fish.Id, pos, fx, fz, attackCfg.Range, 0, attackCfg.WindupSec)
            notice.move = row and (row.Warning.Notice or 'bossStomp') or 'bossStomp'
            notice.shape = row and (row.Warning.Kind or 'circle') or 'circle'
            notice.width = row and (row.Warning.Width or attackCfg.Width) or attackCfg.Width
            env.publishBite(self, notice)
        end
    end
    if fish.Carry then self:update_carry(fish, now); return end
    local attack = events.Attack
    if not attack then return end
    if attack.Name == 'stomp' then
        local warn = fish.boss_warn
        self:end_boss_attack(fish, 'stomp')
        if warn then hit_players_in_radius(self, fish, warn.Origin, game_cfg.Ability.BossPhase.Attacks.stomp.Range, attack.Damage, 'stomp', true) end
    elseif attack.lethal then
        local warn = fish.boss_warn
        self:end_boss_attack(fish, 'strike')
        if not warn then return end
        local breath = game_cfg.Ability.BossPhase.Attacks.breath
        ---@cast breath FishBossAttackConfig
        for _, player in ipairs(self:players()) do
            local valid, cp = self:is_target_valid(player, warn.Origin)
            if valid then
                local dx, dz = cp.x - warn.Origin.x, cp.z - warn.Origin.z
                local along = dx * warn.facing.x + dz * warn.facing.z
                local across = math.abs(dx * warn.facing.z - dz * warn.facing.x)
                if along >= 0 and along <= breath.Range and across <= breath.Width / 2
                    and math.abs(cp.y - warn.Origin.y) <= game_cfg.Ability.BossPhase.Chase.BiteRange then
                    self:hit(fish, player, player.Character.Controller.Health, 'breath')
                end
            end
        end
    elseif attack.Name == 'bite' and target and tpos and CarryMount.in_range(CarryMount.new(game_cfg.Ability.Carry, pos, fish.Yaw or 0, now), tpos) then
        self:grab_player(fish, target, now, attack.Damage)
    elseif target then
        self:hit(fish, target, attack.Damage, attack.Name)
    end
end

function BossBehavior.end_boss_attack(self, fish, reason)
    if not fish.boss_warn then return end
    fish.boss_warn = nil
    if fish.Phase then fish.Phase.pending = nil end
    self.boss_env.publishBite(self, GarBiteNotice.clear(fish.Id, reason or 'gone'))
end

function BossPhase.install(Mgr, context)
    local env = {}
    for key, value in pairs(context) do env[key] = value end
    for _, key in ipairs({ 'cfg', 'readPosition', 'flatDirection', 'towardWater', 'inWater', 'publishBite' }) do
        assert(type(env[key]) == 'function', 'BossPhase.install: context.' .. key .. ' 必须是函数')
    end
    env.carrier_host = env.carrier_host or MgrFishCarrier
    env.game_cfg = env.game_cfg or GameCfg
    env.scene_at = function(pos, zone_snapshot) return scene_at(pos, env.game_cfg, zone_snapshot) end
    env.hit_players_in_radius = hit_players_in_radius
    Mgr.boss_env = env
    for _, behavior in ipairs({ BossBehavior, BossFlight, BossAquatic }) do
        for name, method in pairs(behavior) do Mgr[name] = method end
    end
end

return BossPhase
