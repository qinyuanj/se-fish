local CarryMount = require('common.rules.carry_mount')
local GarBiteNotice = require('common.rules.gar_bite_notice')
local WorldQuery = require('server.host.world_query')

local BossAquatic = {}

local function move_toward(p, destination, speed, dt)
    local dx, dy, dz = destination.x - p.x, destination.y - p.y, destination.z - p.z
    local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
    ---@type number
    local t = distance > 0 and math.min(1, speed * dt / distance) or 1
    return { x = p.x + dx * t, y = p.y + dy * t, z = p.z + dz * t }
end

local function leap_still_valid(self, fish, state, phase)
    return self.Fish[fish.Id] == fish and fish.Aquatic == state and (fish.Phase and fish.Phase.Phase) == phase
end

function BossAquatic.start_aquatic(self, fish, now)
    local env = self.boss_env
    local pos = env.readPosition(fish.carrier.body)
    ---@type table?
    local scene = pos and env.scene_at(pos, self.zone_snapshot) or nil
    local water = scene and (scene.cruise_water or (scene.Waters and scene.Waters[1])) or nil
    if not water then return false end
    fish.Aquatic = { Scene = scene, Water = water, last_at = now, next_leap_at = now + env.game_cfg.Ability.Aquatic.LeapIntervalSec, Angle = 0 }
    self:publish_combat(fish)
    return true
end

function BossAquatic.update_aquatic(self, fish, now)
    local env = self.boss_env
    local game_cfg = env.game_cfg
    local state = fish.Aquatic
    if not state then return end
    if self.ai then self.ai:custom(fish) end
    local aquatic_cfg, publishBite = game_cfg.Ability.Aquatic, env.publishBite
    local body = fish.carrier.body
    local p = env.readPosition(body)
    local dt = math.min(0.25, math.max(0, now - state.last_at))
    state.last_at = now
    local speed = self:speed(fish)
    if state.head_at and now >= state.head_at then
        local center = state.head_center
        state.head_at, state.head_center = nil, nil
        self:end_boss_attack(fish, 'head')
        env.hit_players_in_radius(self, fish, center, aquatic_cfg.HeadRadius, aquatic_cfg.HeadDamage, 'head', false)
    end

    if fish.Carry then
        local w = state.Water
        p = move_toward(p, { x = w.Center.x, y = w.SurfaceY, z = w.Center.z }, speed, dt)
        WorldQuery.set_position(body, Vector3.New(p.x, p.y, p.z))
        self:update_carry(fish, now)
        if env.inWater(p, self.zone_snapshot) then self:release_carried(fish, { x = p.x, y = w.SurfaceY, z = p.z }, 'water') end
    elseif state.leap then
        local leap = state.leap
        ---@type number
        local progress = math.min(1, math.max(0, (now - leap.at - aquatic_cfg.LeapWindupSec) / aquatic_cfg.LeapSec))
        p = {
            x = leap.Origin.x + (leap.Center.x - leap.Origin.x) * progress,
            y = leap.Origin.y + (leap.Center.y - leap.Origin.y) * progress + aquatic_cfg.LeapHeight * math.sin(math.pi * progress),
            z = leap.Origin.z + (leap.Center.z - leap.Origin.z) * progress,
        }
        WorldQuery.set_position(body, Vector3.New(p.x, p.y, p.z))
        if progress >= 1 then
            local phase = fish.Phase and fish.Phase.Phase
            state.leap = nil
            self:end_boss_attack(fish, 'land')
            env.hit_players_in_radius(self, fish, p, aquatic_cfg.LeapRadius, aquatic_cfg.LeapDamage, 'leap', false)
            if not leap_still_valid(self, fish, state, phase) then return end
            local valid, cp = self:is_target_valid(leap.Target, p)
            if valid and (cp.x - p.x) ^ 2 + (cp.z - p.z) ^ 2 <= game_cfg.Ability.Carry.GrabRange ^ 2 then
                local damage = fish.Phase and game_cfg.Ability.BossPhase.Thresholds[1].BiteDamage or aquatic_cfg.GrabDamage
                self:grab_player(fish, leap.Target, now, damage)
            end
            if not leap_still_valid(self, fish, state, phase) or fish.Carry ~= nil or not self:is_target_valid(leap.Target, p) then return end
            state.head_at, state.head_center = now + aquatic_cfg.HeadWindupSec, { x = p.x, y = p.y, z = p.z }
            local n = GarBiteNotice.lock(fish.Id, p, 0, 1, aquatic_cfg.HeadRadius, 180, aquatic_cfg.HeadWindupSec)
            n.shape, n.move = 'circle', 'mosasaurHead'
            fish.boss_warn = { Target = leap.Target }
            publishBite(self, n)
        end
    elseif not state.head_at then
        local w = state.Water
        if now >= state.next_leap_at then
            local center, target, tpos, best = state.Scene.SafeSpot, nil, nil, nil
            for _, player in ipairs(self:players()) do
                local valid, cp = self:is_target_valid(player, center, { AggroRange = game_cfg.Ability.Flight.AggroRange })
                if valid then
                    local d = (cp.x - center.x) ^ 2 + (cp.z - center.z) ^ 2
                    if not best or d < best then target, tpos, best = player, cp, d end
                end
            end
            state.next_leap_at = now + aquatic_cfg.LeapIntervalSec
            if target then
                ---@cast tpos FishBossPosition
                state.leap = { at = now, Origin = { x = p.x, y = p.y, z = p.z }, Center = { x = tpos.x, y = tpos.y, z = tpos.z }, Target = target }
                fish.boss_warn = { Target = target }
                local n = GarBiteNotice.lock(fish.Id, tpos, 0, 1, aquatic_cfg.LeapRadius, 180, aquatic_cfg.LeapWindupSec + aquatic_cfg.LeapSec)
                n.shape, n.move = 'circle', 'mosasaurLeap'
                publishBite(self, n)
                if self.trigger_attack_anim then self:trigger_attack_anim(fish, now) end
            end
        else
            state.Angle = state.Angle + speed * dt / 20
            p = move_toward(p, {
                x = w.Center.x + math.cos(state.Angle) * (w.HalfX or w.HalfXZ) * 0.6,
                y = w.SurfaceY,
                z = w.Center.z + math.sin(state.Angle) * (w.HalfZ or w.HalfXZ) * 0.6,
            }, speed, dt)
        end
    end
    if not p then return end
    WorldQuery.set_position(body, Vector3.New(p.x, p.y, p.z))
    WorldQuery.set_velocity(body, Vector3.New(0, 0, 0))
    env.carrier_host:sync_position(fish.carrier, Vector3.New(p.x, p.y, p.z))
    self:refresh_moving_combat(fish, now)
end

function BossAquatic.grab_player(self, fish, target, now, damage)
    if fish.Carry then return false end
    local env = self.boss_env
    local carryCfg = env.game_cfg.Ability.Carry
    local pos = env.readPosition(fish.carrier.body)
    if not pos then return false end
    local state = CarryMount.new(carryCfg, pos, fish.Yaw or 0, now)
    state.ground_y, state.target_player, state.last_step_at = (fish.Anchor and fish.Anchor.y) or pos.y, target, now
    local at = target.Character and env.readPosition(target.Character) or pos
    local grabbed = CarryMount.attach(state, at, now)
    if not grabbed.Ok then
        print('[Fish] 叼人失败', tostring(grabbed.Reason), 'fish=' .. tostring(fish.Id))
        return false
    end
    fish.Carry = state
    self:hit(fish, target, damage or carryCfg.GrabDamage, 'bite')
    if fish.Carry ~= state or not self:is_target_valid(target, pos) then
        if fish.Carry == state then self:release_carried(fish, nil, 'gone') end
        return false
    end
    fish.contact_at = now
    local ok, attached = pcall(function()
        return env.carrier_host.attach_to_socket(self.World, nil, fish.carrier.body, carryCfg.Socket, state.Offset)
    end)
    if ok and attached and attached.Ok then fish.carry_mount = attached.mount
    else print('[Fish] 叼人挂点创建失败', 'fish=' .. tostring(fish.Id), tostring(attached)) end
    print('[Fish] 叼起玩家', target.UserId, 'fish=' .. tostring(fish.Id))
    return true
end

function BossAquatic.update_carry(self, fish, now)
    local env = self.boss_env
    local game_cfg = env.game_cfg
    local state, carryCfg = fish.Carry, game_cfg.Ability.Carry
    local pos = env.readPosition(fish.carrier.body)
    if pos then state.host = pos end
    ---@type number
    local dt = math.max(0, now - (state.last_step_at or now))
    state.last_step_at = now
    local target = state.target_player
    local tpos = target and target.Character and env.readPosition(target.Character)
    if not tpos or not self:is_target_valid(target, pos) then
        self:release_carried(fish, nil, 'gone'); return
    end
    local step = CarryMount.step(state, now, dt)
    if step.released then self:release_carried(fish, step.drop_point, step.Reason); return end
    local followed = CarryMount.follow(state, tpos, now, dt)
    if followed.released then self:release_carried(fish, followed.Position, followed.Reason); return end
    if followed.Position and target.Character then
        WorldQuery.set_position(target.Character, Vector3.New(followed.Position.x, followed.Position.y, followed.Position.z))
    end
    if not carryCfg.ContactDamage or now - (fish.contact_at or 0) < (carryCfg.ContactIntervalSec or 1) then return end
    fish.contact_at = now
    self:hit(fish, target, carryCfg.ContactDamage, 'carry')
    if fish.Aquatic then
        local contact = game_cfg.Ability.Aquatic
        env.hit_players_in_radius(self, fish, pos, contact.ContactRange, contact.ContactDamage, 'carryContact', true, target)
    end
end

function BossAquatic.release_carried(self, fish, dropPoint, reason)
    local env = self.boss_env
    local carryCfg = env.game_cfg.Ability.Carry
    local state = fish.Carry
    if not state then return false end
    local target = state.target_player
    local drop = dropPoint or CarryMount.drop_point(state.host, state.Yaw, state.ground_y, carryCfg)
    CarryMount.release(state, self:now(), reason or 'release')
    fish.Carry, fish.contact_at = nil, nil
    if fish.carry_mount then
        local ok_detach, err_detach = pcall(env.carrier_host.detach_from_socket, fish.carry_mount)
        if not ok_detach then print('[Fish] 卸载玩家挂点失败', fish.Id, tostring(err_detach)) end
        fish.carry_mount = nil
    end
    if target and target.Character and drop then
        WorldQuery.set_position(target.Character, Vector3.New(drop.x, drop.y, drop.z))
        self:hit(fish, target, carryCfg.FallDamage or 0, 'fall')
    end
    print('[Fish] 放开玩家', target and target.UserId, reason or '', 'fish=' .. tostring(fish.Id))
    return true
end

return BossAquatic
