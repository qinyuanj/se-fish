local FlightPath = require('common.rules.flight_path')
local GarBiteNotice = require('common.rules.gar_bite_notice')
local BossMoves = require('common.cfg.boss_moves')
local WorldQuery = require('server.host.world_query')

local BossFlight = {}

function BossFlight.flight_profile(self, fishId)
    local game_cfg = self.boss_env.game_cfg
    local species = game_cfg.Ability.Flight.Species
    local profile = species and species[fishId]
    ---@cast profile table?
    if profile then return BossMoves.combat_params(profile, fishId) end
    local fish = game_cfg.Fish[fishId]
    if fish and fish.CatchSource == 'air' and (fish.Tier == 'normal' or fish.Tier == 'rare') then
        return { Speed = fish.Speed, CruiseHeight = game_cfg.Ability.Flight.CruiseHeight, DiveIntervalSec = math.huge }
    end
end

function BossFlight.flight_bounds(self, fishId, position)
    local env = self.boss_env
    local game_cfg = env.game_cfg
    local species = game_cfg.Fish[fishId]
    local scene = species and game_cfg.zone_scene(species.ZoneId, self.zone_snapshot)
    if position and species and species.ZoneId == 'reefIsland' then
        scene = env.scene_at(position, self.zone_snapshot) or scene
    end
    local bounds = FlightPath.bounds_of(scene, game_cfg.Ability.Flight)
    if bounds then return bounds end
    local fallback = (type(self.zone_snapshot) == 'table' and self.zone_snapshot.FallbackBounds)
        or game_cfg.Ability.Flight.FallbackBounds
    return fallback and FlightPath.bounds_of({ Boundary = fallback, SafeSpot = { x = 0, y = 0, z = 0 } },
        game_cfg.Ability.Flight) or nil
end

function BossFlight.start_flight(self, fish, now)
    local env = self.boss_env
    local game_cfg = env.game_cfg
    if self.ai then self.ai:custom(fish) end
    local profile = self:flight_profile(fish.fish_id)
    local pos = env.readPosition(fish.carrier.body)
    local bounds = self:flight_bounds(fish.fish_id, pos)
    if not profile or not bounds then return false end
    fish.Flight = FlightPath.new(bounds, game_cfg.Ability.Flight, profile, pos, now)
    fish.flight_at = now
    self:set_state(fish, self.State.flying)
    fish.dive_active = false
    if fish.fish_id == 'fish55Elite' then self:start_aquatic(fish, now) end
    if game_cfg.Fish[fish.fish_id].ZoneId == 'reefIsland' then
        fish.Flight.next_dive_at = math.huge
        fish.NextReefDiveAt = now + (profile.DiveIntervalSec or math.huge)
        fish.NextThrowAt = now + (profile.ThrowIntervalSec or math.huge)
        fish.air_attacks = {}
        self:publish_combat(fish)
    end
    WorldQuery.set_body_type(fish.carrier.body, 2)
    print('[Fish] 起飞', fish.fish_id, 'fish=' .. tostring(fish.Id))
    return true
end

function BossFlight.exit_flight(self, fish, now, reason)
    local env = self.boss_env
    self:end_air_attacks(fish, reason)
    fish.Flight = nil
    fish.dive_active = false
    if self.Fish[fish.Id] ~= fish then return end
    self:set_state(fish, self.State.escaping)
    fish.straight_escape = true
    self:publish_combat(fish, true)
    fish.escape_at, fish.escape_by = now, nil
    fish.turn_at, fish.ray_at = now + env.cfg().TurnSec, now
    if fish.combat_rotation then WorldQuery.set_rotation(fish.carrier.body, fish.combat_rotation) end
    self:set_heading(fish, env.towardWater(env.readPosition(fish.carrier.body) or fish.Anchor, self.zone_snapshot))
    print('[Fish] 结束飞行', reason or '', fish.fish_id, 'fish=' .. tostring(fish.Id))
end

function BossFlight.start_air_attack(self, fish, kind, pos, now)
    local env = self.boss_env
    local flight, profile = env.game_cfg.Ability.Flight, fish.Flight.profile
    self.next_air_attack_id = (self.next_air_attack_id or 0) + 1
    local dive = kind == 'airDive'
    local dur = dive and (flight.ReefDiveWarnSec + flight.ReefDiveSec) or flight.ThrowFlightSec
    local radius = dive and flight.DiveRadius or profile.ThrowRadius
    local damage = dive and profile.DiveDamage or profile.ThrowDamage
    local b = fish.Flight.bounds
    local center = {
        x = math.max(b.MinX, math.min(b.MaxX, pos.x)),
        y = math.max(b.ground_y, math.min(b.ceiling_y, pos.y)),
        z = math.max(b.MinZ, math.min(b.MaxZ, pos.z)),
    }
    local attack = {
        Id = -self.next_air_attack_id, Kind = kind, at = now, strike_at = now + dur,
        Center = center, Origin = { x = fish.Flight.pos.x, y = fish.Flight.pos.y, z = fish.Flight.pos.z },
        Radius = radius, Damage = damage,
    }
    fish.air_attacks[kind] = attack
    local payload = GarBiteNotice.lock(attack.Id, center, 0, 1, radius, 180, dur)
    payload.shape, payload.move, payload.ownerFishId = 'circle', kind, fish.Id
    payload.flightOrigin = attack.Origin
    local row = BossMoves.get(fish.fish_id, dive and 'dive' or 'throw')
    if row and row.Delivery and row.Warning.Kind ~= 'none' then
        payload.shape = row.Warning.Kind or payload.shape
        payload.notice, payload.delivery, payload.landing = row.Warning.Notice, row.Delivery, row.Landing
        payload.landingPoint = center
    end
    env.publishBite(self, payload)
    if self.trigger_attack_anim then self:trigger_attack_anim(fish, now) end
    print('[Fish] 空战预警', fish.fish_id, kind, attack.Id, attack.Damage)
    return attack
end

function BossFlight.end_air_attacks(self, fish, reason)
    local publishBite = self.boss_env.publishBite
    for _, attack in pairs(fish.air_attacks or {}) do
        publishBite(self, GarBiteNotice.clear(attack.Id, reason or 'gone'))
    end
    fish.air_attacks = nil
end

function BossFlight.update_air_attacks(self, fish, targetPos, now)
    local env = self.boss_env
    local publishBite = env.publishBite
    local state, flight = fish.Flight, env.game_cfg.Ability.Flight
    if not fish.air_attacks then return false end
    for kind, attack in pairs(fish.air_attacks) do
        if now >= attack.strike_at - 1e-8 then
            fish.air_attacks[kind] = nil
            local hit = env.hit_players_in_radius(self, fish, attack.Center, attack.Radius, attack.Damage, kind, true)
            publishBite(self, GarBiteNotice.clear(attack.Id, hit and 'hit' or 'miss'))
            if kind == 'airDive' then
                state.pos = { x = attack.Center.x, y = attack.Center.y, z = attack.Center.z }
                state.last = { x = state.pos.x, y = state.pos.y, z = state.pos.z }
                state.Phase = 'climb'
            end
        end
    end
    if targetPos then
        if now >= (fish.NextThrowAt or math.huge) - 1e-8 then
            local throw_interval = state.profile.ThrowIntervalSec
            fish.NextThrowAt = now + (throw_interval or math.huge)
            if throw_interval and throw_interval < math.huge then
                self:start_air_attack(fish, 'airThrow', targetPos, now)
            end
        end
        if now >= (fish.NextReefDiveAt or math.huge) - 1e-8 then
            local dive_interval = state.profile.DiveIntervalSec
            fish.NextReefDiveAt = now + (dive_interval or math.huge)
            if dive_interval and dive_interval < math.huge then
                self:start_air_attack(fish, 'airDive', targetPos, now)
            end
        end
    end
    local dive = fish.air_attacks.airDive
    if not dive then return false end
    ---@type number
    local t = math.min(1, math.max(0, (now - dive.at - flight.ReefDiveWarnSec) / flight.ReefDiveSec))
    state.pos = {
        x = dive.Origin.x + (dive.Center.x - dive.Origin.x) * t,
        y = dive.Origin.y + (dive.Center.y - dive.Origin.y) * t,
        z = dive.Origin.z + (dive.Center.z - dive.Origin.z) * t,
    }
    state.last = { x = state.pos.x, y = state.pos.y, z = state.pos.z }
    state.vel = { x = 0, y = 0, z = 0 }
    return true
end

function BossFlight.update_flying(self, fish, now)
    local env = self.boss_env
    local game_cfg = env.game_cfg
    local state, body = fish.Flight, fish.carrier.body
    if not state then self:remove(fish); return end
    local pos = env.readPosition(body)
    if not pos then
        print('[Fish] 飞行鱼坐标异常，移除', fish.Id)
        self:remove(fish)
        return
    end
    if fish.fish_id == 'fish55Elite' then
        if fish.flee_at and now >= fish.flee_at then
            self:end_boss_attack(fish, 'timeout')
            self:release_carried(fish, nil, 'timeout')
            fish.Aquatic = nil
            self:exit_flight(fish, now, 'timeout')
            return
        end
        self:update_aquatic(fish, now)
        return
    end
    local exit_reason = (fish.flee_at and now >= fish.flee_at) and 'timeout' or nil
    if not exit_reason then
        local zone = env.inWater(pos, self.zone_snapshot)
        if zone and pos.y <= zone.SurfaceY then exit_reason = 'water' end
    end
    if exit_reason then self:exit_flight(fish, now, exit_reason); return end

    local flight = game_cfg.Ability.Flight
    local target, tpos = self:choose_target(fish, pos, { AggroRange = flight.AggroRange })
    FlightPath.set_target(state, tpos)
    ---@type number
    local dt = math.max(0, now - (fish.flight_at or now))
    fish.flight_at = now
    if self.ai then
        self.ai:custom(fish)
        local speed = game_cfg.Fish[fish.fish_id].Speed
        ---@cast speed number?
        if speed and speed > 0 then dt = dt * self:speed(fish) / speed end
    end
    local events = self:update_air_attacks(fish, tpos, now) and {} or FlightPath.step(state, now, dt)
    local moved, move_reason = WorldQuery.set_position(body, Vector3.New(state.pos.x, state.pos.y, state.pos.z))
    if not moved then
        print('[Fish] 飞行位置写回失败', fish.fish_id, tostring(move_reason))
        if self.ai then self:remove(fish); return end
    end
    env.carrier_host:sync_position(fish.carrier, Vector3.New(state.pos.x, state.pos.y, state.pos.z))
    self:refresh_moving_combat(fish, now)
    WorldQuery.set_velocity(body, Vector3.New(state.vel.x, state.vel.y, state.vel.z))
    if events.dive then
        fish.dive_active = true
    elseif fish.dive_active and state.Phase == 'climb' then
        fish.dive_active = false
        if target and tpos then
            local dx, dz = tpos.x - state.pos.x, tpos.z - state.pos.z
            if math.sqrt(dx * dx + dz * dz) <= flight.DiveRadius then
                self:hit(fish, target, events.diveDamage or state.profile.DiveDamage or flight.DiveDamage, 'dive')
            end
        end
    end
end

return BossFlight
