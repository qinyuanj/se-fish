local GameCfg = require('common.game_cfg')
local MgrFishCarrier = require('server.host.fish_carrier')
local FlightPath = require('common.flight_path')
local CarryMount = require('common.carry_mount')
local CommonBossPhase = require('common.boss_phase')
local GarBiteNotice = require('common.gar_bite_notice')
local BossMoves = require('common.cfg.boss_moves')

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

function BossBehavior.flight_profile(_, fishId)
    local species = GameCfg.Ability.Flight.Species
    local profile = species and species[fishId]
    ---@cast profile table?
    if profile then
        return BossMoves.combat_params(profile, fishId)
    end
    local fish = GameCfg.Fish[fishId]
    if fish and fish.CatchSource == 'air' and (fish.Grade == 'normal' or fish.Grade == 'rare') then
        return { Speed = fish.Speed, CruiseHeight = GameCfg.Ability.Flight.CruiseHeight,
            DiveIntervalSec = math.huge }
    end
end

function BossBehavior.boss_phase_enabled(_, fishId)
    local species = GameCfg.Ability.BossPhase.Species
    return type(species) == 'table' and species[fishId] == true
end

--- 点落在哪个区域场景的边界内；边界是轴对齐矩形，缺场景的区跳过。
---@param pos table 世界坐标
---@return table? scene 命中的区域场景
local function scene_at(pos)
    for _, zone in ipairs(GameCfg.Zones) do
        ---@cast zone FishTreeZone
        local boundary = zone.Scene and zone.Scene.Boundary
        if boundary and pos.x >= boundary.MinX and pos.x <= boundary.MaxX
            and pos.z >= boundary.MinZ and pos.z <= boundary.MaxZ then
            return zone.Scene
        end
    end
    return nil
end

--- 飞行高度区间：优先按场景边界，场景缺边界时退回配置里的兜底盒。
---@param scene table? 区域场景
---@return table? bounds 高度区间，配置里没有兜底盒时为 nil
local function scene_bounds(scene)
    local bounds = FlightPath.bounds_of(scene, GameCfg.Ability.Flight)
    if bounds then return bounds end
    local fallback = GameCfg.Ability.Flight.FallbackBounds
    if not fallback then return nil end
    return FlightPath.bounds_of({ Boundary = fallback, SafePoint = { x = 0, y = 0, z = 0 } },
        GameCfg.Ability.Flight)
end

function BossBehavior.flight_bounds(_, fishId, position)
    local species = GameCfg.Fish[fishId]
    local scene = species and GameCfg.zone_scene(species.ZoneId)
    if position and species and species.ZoneId == 'reefIsland' then
        scene = scene_at(position) or scene
    end
    return scene_bounds(scene)
end

function BossBehavior.start_flight(self, fish, now)
    local env = self.boss_env
    local readPosition = env.readPosition
    if self.ai then self.ai:custom(fish) end
    local profile = self:flight_profile(fish.fish_id)
    local pos = readPosition(fish.carrier.body)
    local bounds = self:flight_bounds(fish.fish_id, pos)
    if not profile or not bounds then return false end
    fish.Flight = FlightPath.new(bounds, GameCfg.Ability.Flight, profile, pos, now)
    fish.flight_at = now
    self:set_state(fish, self.State.flying)
    fish.dive_active = false
    if fish.fish_id == 'fish55Elite' then
        self:start_aquatic(fish, now)
    end
    if GameCfg.Fish[fish.fish_id].ZoneId == 'reefIsland' then
        fish.Flight.next_dive_at = math.huge
        fish.NextReefDiveAt = now + (profile.DiveIntervalSec or math.huge)
        fish.NextThrowAt = now + (profile.ThrowIntervalSec or math.huge)
        fish.air_attacks = {}
        self:publish_combat(fish)
    end
    pcall(function() fish.carrier.body.BodyType = 2 end)
    print('[FishTree] 起飞', fish.fish_id, 'fish=' .. tostring(fish.Id))
    return true
end

function BossBehavior.exit_flight(self, fish, now, reason)
    local env = self.boss_env
    local cfg, readPosition, towardWater = env.cfg, env.readPosition, env.towardWater
    self:end_air_attacks(fish, reason)
    fish.Flight = nil
    fish.dive_active = false
    if self.Fish[fish.Id] ~= fish then return end
    self:set_state(fish, self.State.escaping)
    fish.straight_escape = true
    self:publish_combat(fish, true)
    fish.escape_at = now
    fish.escape_by = nil
    fish.turn_at = now + cfg().TurnSec
    fish.ray_at = now
    if fish.combat_rotation then pcall(function() fish.carrier.body.Rotation = fish.combat_rotation end) end
    self:set_heading(fish, towardWater(readPosition(fish.carrier.body) or fish.Anchor))
    print('[FishTree] 结束飞行', reason or '', fish.fish_id, 'fish=' .. tostring(fish.Id))
end

--- 空战招的数值：俯冲取预警加腾空，投掷取飞行时长；半径与伤害各取自己那组。
---@param kind string 招式名
---@param flight table 飞行配置
---@param profile table 鱼种飞行数值
---@return table spec 时长 / 半径 / 伤害
local function air_attack_spec(kind, flight, profile)
    if kind == 'airDive' then
        return { Duration = flight.ReefDiveWarnSec + flight.ReefDiveSec,
            Radius = flight.DiveRadius, Damage = profile.DiveDamage }
    end
    return { Duration = flight.ThrowFlightSec, Radius = profile.ThrowRadius,
        Damage = profile.ThrowDamage }
end

--- 落点夹进飞行围栏：x/z 进矩形，y 进地面与天花板之间。
---@param center table 落点（就地改写）
---@param b table 飞行围栏
---@return table center 夹好的落点
local function clamp_to_flight_bounds(center, b)
    center.x = math.max(b.MinX,math.min(b.MaxX,center.x))
    center.z = math.max(b.MinZ,math.min(b.MaxZ,center.z))
    center.y = math.max(b.ground_y,math.min(b.ceiling_y,center.y))
    return center
end

--- 逐招表里这一招的广播覆盖：有行且带投放方式、且不是 none 才改写。
---@return boolean 是否覆盖过载荷
local function apply_move_row(payload, row, landing)
    if not (row and row.Delivery) or row.Warning.Kind == 'none' then return false end
    payload.shape = row.Warning.Kind or payload.shape
    payload.notice, payload.delivery, payload.landing = row.Warning.Notice, row.Delivery, row.Landing
    payload.landingPoint = landing
    return true
end

function BossBehavior.start_air_attack(self, fish, kind, pos, now)
    local env = self.boss_env
    local publishBite = env.publishBite
    local flight, profile = GameCfg.Ability.Flight, fish.Flight.profile
    self.next_air_attack_id = (self.next_air_attack_id or 0) + 1
    local dive = kind == 'airDive'
    local spec = air_attack_spec(kind, flight, profile)
    local attack = { Id = -self.next_air_attack_id, Kind = kind, at = now, strike_at = now + spec.Duration,
        Center = clamp_to_flight_bounds({ x = pos.x, y = pos.y, z = pos.z }, fish.Flight.bounds),
        Origin = { x = fish.Flight.pos.x, y = fish.Flight.pos.y, z = fish.Flight.pos.z },
        Radius = spec.Radius, Damage = spec.Damage }
    fish.air_attacks[kind] = attack
    local payload = GarBiteNotice.lock(attack.Id, attack.Center, 0, 1, attack.Radius, 180, spec.Duration)
    payload.shape, payload.move, payload.ownerFishId = 'circle', kind, fish.Id
    payload.flightOrigin = attack.Origin
    apply_move_row(payload, BossMoves.get(fish.fish_id, dive and 'dive' or 'throw'), attack.Center)
    publishBite(self, payload)
    print('[FishTree] 空战预警', fish.fish_id, kind, attack.Id, attack.Damage)
    return attack
end

function BossBehavior.end_air_attacks(self, fish, reason)
    local env = self.boss_env
    local publishBite = env.publishBite
    for _, attack in pairs(fish.air_attacks or {}) do
        publishBite(self, GarBiteNotice.clear(attack.Id, reason or 'gone'))
    end
    fish.air_attacks = nil
end

--- 空战落地结算：半径内的玩家各吃一次伤害，广播按有没有命中收尾。
local function strike_air_attack(self, fish, kind, attack, publishBite)
    local hit = false
    for _, player in ipairs(self:players()) do
        local valid, cp = self:is_target_valid(player, attack.Center)
        if valid and (cp.x-attack.Center.x)^2 + (cp.z-attack.Center.z)^2 <= attack.Radius^2
            and math.abs(cp.y-attack.Center.y) <= attack.Radius then
            hit = self:hit(fish, player, attack.Damage, kind) or hit
        end
    end
    publishBite(self, GarBiteNotice.clear(attack.Id, hit and 'hit' or 'miss'))
end

--- 到点的空战招：投掷与俯冲各按自己的间隔排下一发。
local function schedule_air_attacks(self, fish, state, targetPos, now)
    if now >= (fish.NextThrowAt or math.huge) - 1e-8 then
        fish.NextThrowAt = now + state.profile.ThrowIntervalSec
        self:start_air_attack(fish, 'airThrow', targetPos, now)
    end
    if now >= (fish.NextReefDiveAt or math.huge) - 1e-8 then
        fish.NextReefDiveAt = now + state.profile.DiveIntervalSec
        self:start_air_attack(fish, 'airDive', targetPos, now)
    end
end

--- 俯冲进行中的位置：从起点匀速插值到落点。
local function dive_progress(state, dive, flight, now)
    ---@type number
    local t = math.min(1, math.max(0, (now-dive.at-flight.ReefDiveWarnSec)/flight.ReefDiveSec))
    state.pos = { x=dive.Origin.x+(dive.Center.x-dive.Origin.x)*t,
        y=dive.Origin.y+(dive.Center.y-dive.Origin.y)*t,
        z=dive.Origin.z+(dive.Center.z-dive.Origin.z)*t }
    state.last = {x=state.pos.x,y=state.pos.y,z=state.pos.z}
    state.vel = {x=0,y=0,z=0}
end

function BossBehavior.update_air_attacks(self, fish, targetPos, now)
    local env = self.boss_env
    local publishBite = env.publishBite
    local state, flight = fish.Flight, GameCfg.Ability.Flight
    if not fish.air_attacks then return false end
    for kind, attack in pairs(fish.air_attacks) do
        if now >= attack.strike_at - 1e-8 then
            fish.air_attacks[kind] = nil
            strike_air_attack(self, fish, kind, attack, publishBite)
            if kind == 'airDive' then
                state.pos = {x=attack.Center.x,y=attack.Center.y,z=attack.Center.z}
                state.last = {x=state.pos.x,y=state.pos.y,z=state.pos.z}
                state.Phase = 'climb'
            end
        end
    end
    if targetPos then schedule_air_attacks(self, fish, state, targetPos, now) end
    local dive = fish.air_attacks.airDive
    if not dive then return false end
    dive_progress(state, dive, flight, now)
    return true
end

-- 飞行鱼该不该退出空中阶段：逃逸时刻优先，其次落到水面。
local function flight_exit_reason(fish, pos, now, inWater)
    if fish.flee_at and now >= fish.flee_at then return 'timeout' end
    local zone = inWater(pos)
    if zone and pos.y <= zone.SurfaceY then return 'water' end
    return nil
end

-- 把航线解算出的位置/速度写回单位；写位置失败且由 AI 驱动时移除这只鱼。
local function commit_flight_position(self, fish, body, state, now)
    local moved, moveErr = pcall(function()
        body.Position = Vector3.New(state.pos.x, state.pos.y, state.pos.z)
    end)
    if not moved then
        print('[FishTree] 飞行位置写回失败', fish.fish_id, tostring(moveErr))
        if self.ai then
            self:remove(fish)
            return false
        end
    end
    MgrFishCarrier:sync_position(fish.carrier, Vector3.New(state.pos.x, state.pos.y, state.pos.z))
    self:refresh_moving_combat(fish, now)
    pcall(function()
        body.LinearVelocity = Vector3.New(state.vel.x, state.vel.y, state.vel.z)
    end)
    return true
end

-- 俯冲结算：进入俯冲标记 active，爬升收尾时按半径决定是否砸中当前目标。
local function resolve_dive(self, fish, target, tpos, events, state, flight)
    if events.dive then
        fish.dive_active = true
        return
    end
    if not (fish.dive_active and state.Phase == 'climb') then return end
    fish.dive_active = false
    if not (target and tpos) then return end
    local dx, dz = tpos.x - state.pos.x, tpos.z - state.pos.z
    if math.sqrt(dx * dx + dz * dz) <= flight.DiveRadius then
        self:hit(fish, target, events.diveDamage or state.profile.DiveDamage or flight.DiveDamage, 'dive')
    end
end

-- 精英飞行鱼（fish55Elite）的空中阶段：逃逸时刻到点就超时退场，否则继续走水生追咬。
local function update_elite_flight(self, fish, now)
    if fish.flee_at and now >= fish.flee_at then
        self:end_boss_attack(fish, 'timeout')
        self:release_carried(fish, nil, 'timeout')
        fish.Aquatic = nil
        self:exit_flight(fish, now, 'timeout')
        return
    end
    self:update_aquatic(fish, now)
end

--- 本帧步长：墙钟差按配置速度折算，只有 AI 驱动时才折算。
local function scaled_dt(self, fish, now)
    ---@type number
    local dt = math.max(0, now - (fish.flight_at or now))
    fish.flight_at = now
    if not self.ai then return dt end
    self.ai:custom(fish)
    local speed = GameCfg.Fish[fish.fish_id].Speed
    ---@cast speed number?
    if speed and speed > 0 then return dt * self:speed(fish) / speed end
    return dt
end

--- 航线的一帧：推进位置、写回单位、结算俯冲。
local function fly_step(self, fish, body, state, target, tpos, now)
    local dt = scaled_dt(self, fish, now)
    local diving = self:update_air_attacks(fish, tpos, now)
    local events = diving and {} or FlightPath.step(state, now, dt)
    if not commit_flight_position(self, fish, body, state, now) then return end
    resolve_dive(self, fish, target, tpos, events, state, GameCfg.Ability.Flight)
end

function BossBehavior.update_flying(self, fish, now)
    local env = self.boss_env
    local readPosition, inWater = env.readPosition, env.inWater
    local state = fish.Flight
    local body = fish.carrier.body
    if not state then
        self:remove(fish)
        return
    end
    local pos = readPosition(body)
    if not pos then
        print('[FishTree] 飞行鱼坐标异常，移除', fish.Id)
        self:remove(fish)
        return
    end
    if fish.fish_id == 'fish55Elite' then
        update_elite_flight(self, fish, now)
        return
    end
    local exit_reason = flight_exit_reason(fish, pos, now, inWater)
    if exit_reason then
        self:exit_flight(fish, now, exit_reason)
        return
    end
    local flight = GameCfg.Ability.Flight
    local target, tpos = self:choose_target(fish, pos, { AggroRange = flight.AggroRange })
    FlightPath.set_target(state, tpos)
    fly_step(self, fish, body, state, target, tpos, now)
end

function BossBehavior.hit(self, fish, target, damage, kind, log_label)
    if not target or not self.Vitals or type(damage) ~= 'number' or damage <= 0 then return false end
    local hit = self.Vitals:new_hit(fish, 'fishAttack')
    local applied = self.Vitals:apply_hit(hit, target, damage)
    if applied then
        if log_label then
            print('[FishTree] ' .. log_label, fish.fish_id, damage, 'fish=' .. tostring(fish.Id))
        else
            print('[FishTree] 命中', kind or 'attack', fish.fish_id, damage, 'fish=' .. tostring(fish.Id))
        end
    end
    return applied == true
end

--- 预警广播的形状：逐招表里有行就按行覆盖，没有就退回踩踏的默认形状。
local function boss_warn_shape(notice, row, attackCfg)
    if not row then
        notice.move, notice.shape, notice.width = 'bossStomp', 'circle', attackCfg.Width
        return
    end
    notice.move = row.Warning.Notice or 'bossStomp'
    notice.shape = row.Warning.Kind or 'circle'
    notice.width = row.Warning.Width or attackCfg.Width
end

local function warn_boss_attack(self, fish, state, pos, target, tpos)
    local env = self.boss_env
    local publishBite, flatDirection = env.publishBite, env.flatDirection
    local fx, fz = flatDirection(tpos.x-pos.x,tpos.z-pos.z)
    fx, fz = fx or 0, fz or 1
    self:face(fish,fx,fz)
    local attackCfg = GameCfg.Ability.BossPhase.Attacks[state.pending.Name]
    ---@cast attackCfg FishBossAttackConfig
    local row = BossMoves.get(BossMoves.key_of(GameCfg.Fish[fish.fish_id], fish.fish_id),
        state.pending.Name)
    fish.boss_warn = { Origin = {x=pos.x,y=pos.y,z=pos.z}, facing = {x=fx,z=fz}, Target = target }
    if row and row.Warning.Kind == 'none' then return end
    local notice = GarBiteNotice.lock(fish.Id,pos,fx,fz,attackCfg.Range,0,attackCfg.WindupSec)
    boss_warn_shape(notice, row, attackCfg)
    publishBite(self,notice)
end

local function strike_stomp(self, fish, attack)
    local warn = fish.boss_warn
    self:end_boss_attack(fish,'stomp')
    if not warn then return end
    local radius=GameCfg.Ability.BossPhase.Attacks.stomp.Range
    for _, player in ipairs(self:players()) do
        local valid,cp=self:is_target_valid(player,warn.Origin)
        if valid and (cp.x-warn.Origin.x)^2+(cp.z-warn.Origin.z)^2<=radius^2
            and math.abs(cp.y-warn.Origin.y)<=radius then
            self:hit(fish,player,attack.Damage,'stomp')
        end
    end
end

local function strike_breath(self, fish)
    local warn = fish.boss_warn
    self:end_boss_attack(fish,'strike')
    if not warn then return end
    local breath = GameCfg.Ability.BossPhase.Attacks.breath
    ---@cast breath FishBossAttackConfig
    for _, player in ipairs(self:players()) do
        local valid, cp = self:is_target_valid(player,warn.Origin)
        if valid then
            local dx,dz = cp.x-warn.Origin.x,cp.z-warn.Origin.z
            local along = dx*warn.facing.x+dz*warn.facing.z
            local across = math.abs(dx*warn.facing.z-dz*warn.facing.x)
            if along >= 0 and along <= breath.Range and across <= breath.Width/2
                and math.abs(cp.y-warn.Origin.y) <= GameCfg.Ability.BossPhase.Chase.BiteRange then
                self:hit(fish,player,player.Character.Controller.Health,'breath')
            end
        end
    end
end

--- 追咬参数：该鱼有独立数值就用它，没有退回首领阶段的通用追咬。
local function boss_phase_params(fish)
    local params = GameCfg.FishCombat and GameCfg.FishCombat[fish.Fight]
    return params or GameCfg.Ability.BossPhase.Chase
end

--- 阶段切换的收尾：清掉叼人/空战/招式，按目标阶段入水或留在陆上。
local function switch_boss_phase(self, fish, events, now)
    self:release_carried(fish,nil,'phase')
    self:end_air_attacks(fish,'phase')
    self:end_move(fish,'phase')
    fish.Aquatic=nil
    if events.to == 'water' then
        self:start_aquatic(fish,now)
    else
        local p=fish.combat_position
        fish.carrier.body.Position=Vector3.New(p.x,p.y,p.z)
        MgrFishCarrier:sync_position(fish.carrier,Vector3.New(p.x,p.y,p.z))
    end
    self:publish_combat(fish)
    print('[FishTree] 首领阶段',fish.fish_id,events.to,events.Percent)
end

--- 抓取半径判定：没有目标位置、或目标落在抓取半径外，都不算咬中。
local function in_grab_range(fish, tpos, pos, now)
    if not tpos then return false end
    return CarryMount.in_range(CarryMount.new(GameCfg.Ability.Carry, pos, fish.Yaw or 0, now), tpos)
end

--- 一次出招：踩踏、致命吐息、抓取各有分支，其余按普通命中结算。
local function strike_boss_attack(self, fish, target, tpos, attack, pos, now)
    if attack.Name == 'stomp' then
        strike_stomp(self, fish, attack)
        return
    end
    if attack.lethal then
        strike_breath(self, fish)
        return
    end
    if attack.Name == 'bite' and target and in_grab_range(fish, tpos, pos, now) then
        self:grab_player(fish, target, now, attack.Damage)
        return
    end
    if target then self:hit(fish, target, attack.Damage, attack.Name) end
end

--- 阶段态的一帧：先预警，叼着人时走叼人推进，否则出招。
local function advance_boss_frame(self, fish, state, target, tpos, pos, events, now)
    if state.Phase == 'water' then self:update_aquatic(fish,now); return end
    if state.pending and not fish.boss_warn then
        warn_boss_attack(self, fish, state, pos, target, tpos)
    end
    if fish.Carry then self:update_carry(fish,now); return end
    if not events.Attack then return end
    strike_boss_attack(self, fish, target, tpos, events.Attack, pos, now)
end

--- 帧步长：首帧没有基准时间，按 0 秒推进并把基准挪到本帧。
local function boss_frame_step(fish, now)
    ---@type number
    local dt = math.max(0, now - (fish.phase_at or now))
    fish.phase_at = now
    return dt
end

--- 阶段机输入快照：载具血量与目标位置。
local function boss_frame_input(fish, tpos, pos)
    return { Health = fish.carrier.Health, MaxHealth = fish.carrier.MaxHealth,
        alive = not fish.carrier.dead, Target = tpos, pos = pos }
end

--- 预警是否该收起：阶段切换、被打断，或阶段已不在存活态。
local function boss_warn_should_clear(fish, state, events)
    if not fish.boss_warn then return false end
    if events.phase_changed then return true end
    if events.interrupted then return true end
    return not state.alive
end

--- 收起预警的原因串：优先阶段去向，其次打断原因，最后按目标消失处理。
local function boss_warn_reason(events)
    return events.to or events.Reason or 'gone'
end

function BossBehavior.update_boss_phase(self, fish, now, pos)
    if self.ai then self.ai:custom(fish) end
    local state = fish.Phase
    if not state then
        self:remove(fish)
        return
    end
    local target, tpos = self:choose_target(fish, pos, boss_phase_params(fish))
    local dt = boss_frame_step(fish, now)
    pcall(function() fish.carrier.body.LinearVelocity = Vector3.New(0, 0, 0) end)
    local events = CommonBossPhase.update(state, now, dt, boss_frame_input(fish, tpos, pos))
    if boss_warn_should_clear(fish, state, events) then
        self:end_boss_attack(fish, boss_warn_reason(events))
    end
    if events.phase_changed then
        switch_boss_phase(self, fish, events, now)
        return
    end
    advance_boss_frame(self, fish, state, target, tpos, pos, events, now)
end

function BossBehavior.end_boss_attack(self, fish, reason)
    local env = self.boss_env
    local publishBite = env.publishBite
    if not fish.boss_warn then return end
    fish.boss_warn = nil
    if fish.Phase then fish.Phase.pending = nil end
    publishBite(self,GarBiteNotice.clear(fish.Id,reason or 'gone'))
end

function BossBehavior.start_aquatic(self, fish, now)
    local pos = self.boss_env.readPosition(fish.carrier.body)
    -- 区域命中与 flight_bounds 共用 scene_at：缺场景或缺边界的区会被跳过，
    -- 不会再像拆分前那样裸取 zone.Scene.Boundary 命中 nil 而报错。
    local scene = pos and scene_at(pos) or nil
    local water = scene and (scene.cruise_water or (scene.Waters and scene.Waters[1])) or nil
    if not water then return false end
    fish.Aquatic={ Scene=scene, Water=water, last_at=now,
        next_leap_at=now+GameCfg.Ability.Aquatic.LeapIntervalSec, Angle=0 }
    self:publish_combat(fish)
    return true
end

local function move_toward(p, destination, speed, dt)
    local dx,dy,dz=destination.x-p.x,destination.y-p.y,destination.z-p.z
    local distance=math.sqrt(dx*dx+dy*dy+dz*dz)
    ---@type number
    local t=distance>0 and math.min(1,speed*dt/distance) or 1
    return {x=p.x+dx*t,y=p.y+dy*t,z=p.z+dz*t}
end

--- 巡航时的下一个扑击目标：安全点附近仇恨范围内的最近玩家。
---@param self table 首领句柄
---@param state table 水生状态
---@return table?, table? 目标玩家与位置
local function aquatic_leap_target(self, state)
    local center=state.Scene.SafePoint
    local target, tpos, best
    for _, player in ipairs(self:players()) do
        local valid,cp=self:is_target_valid(player,center,{AggroRange=GameCfg.Ability.Flight.AggroRange})
        if valid then
            local d=(cp.x-center.x)^2+(cp.z-center.z)^2
            if not best or d<best then target,tpos,best=player,cp,d end
        end
    end
    return target, tpos
end

--- 抬头预警：广播 mosasaurHead 形状的咬击预警，并记下预警目标。
local function leap_head_warn(self, fish, state, leap, p, now, aquatic_cfg, publishBite)
    state.head_at=now+aquatic_cfg.HeadWindupSec
    state.head_center={x=p.x,y=p.y,z=p.z}
    local n=GarBiteNotice.lock(fish.Id,p,0,1,aquatic_cfg.HeadRadius,180,aquatic_cfg.HeadWindupSec)
    n.shape,n.move='circle','mosasaurHead'
    fish.boss_warn={Target=leap.Target}
    publishBite(self,n)
end

--- 落地溅射：落点半径内的玩家各吃一次扑击伤害。
local function leap_splash(self, fish, p, aquatic_cfg)
    for _, player in ipairs(self:players()) do
        local valid,cp=self:is_target_valid(player,p)
        if valid and (cp.x-p.x)^2+(cp.z-p.z)^2<=aquatic_cfg.LeapRadius^2 then
            self:hit(fish,player,aquatic_cfg.LeapDamage,'leap')
        end
    end
end

--- 落地后这条鱼还在不在原来的水生：被移除、水生态被换、阶段被换都算失效。
local function leap_still_valid(self, fish, state, phase)
    if self.Fish[fish.Id] ~= fish or fish.Aquatic ~= state then return false end
    return (fish.Phase and fish.Phase.Phase) == phase
end

--- 落地抓取：落点里有被抓的人且还在抓取距离内才抓。
local function leap_grab(self, fish, leap, p, now, aquatic_cfg)
    local valid,cp=self:is_target_valid(leap.Target,p)
    if not (valid and (cp.x-p.x)^2+(cp.z-p.z)^2<=GameCfg.Ability.Carry.GrabRange^2) then return end
    local damage=fish.Phase and GameCfg.Ability.BossPhase.Thresholds[1].BiteDamage or aquatic_cfg.GrabDamage
    self:grab_player(fish,leap.Target,now,damage)
end

--- 扑击落地：范围伤害、抓取与头部攻击预警。
---@param self table 首领句柄
---@param fish table 首领鱼
---@param state table 水生状态
---@param p table 落点
---@param leap table 扑击记录
---@param now number 当前时间
---@param aquatic_cfg table 水生能力配置
---@param publishBite function 预警广播
---@return boolean 是否继续本帧
local function aquatic_leap_land(self, fish, state, p, leap, now, aquatic_cfg, publishBite)
    local phase = fish.Phase and fish.Phase.Phase
    state.leap=nil
    self:end_boss_attack(fish,'land')
    leap_splash(self, fish, p, aquatic_cfg)
    if not leap_still_valid(self, fish, state, phase) then return false end
    leap_grab(self, fish, leap, p, now, aquatic_cfg)
    if not leap_still_valid(self, fish, state, phase) then return false end
    if not self:is_target_valid(leap.Target,p) then return false end
    leap_head_warn(self, fish, state, leap, p, now, aquatic_cfg, publishBite)
    return true
end

--- 扑击推进：按进度更新落点，落地后结算。
---@param self table 首领句柄
---@param fish table 首领鱼
---@param state table 水生状态
---@param p table 当前位置
---@param now number 当前时间
---@param aquatic_cfg table 水生能力配置
---@param publishBite function 预警广播
---@return table, boolean 新位置、是否继续本帧
local function aquatic_leap(self, fish, state, p, now, aquatic_cfg, publishBite)
    local leap=state.leap
    ---@type number
    local progress=math.min(1,math.max(0,(now-leap.at-aquatic_cfg.LeapWindupSec)/aquatic_cfg.LeapSec))
    p={x=leap.Origin.x+(leap.Center.x-leap.Origin.x)*progress,
        y=leap.Origin.y+(leap.Center.y-leap.Origin.y)*progress+aquatic_cfg.LeapHeight*math.sin(math.pi*progress),
        z=leap.Origin.z+(leap.Center.z-leap.Origin.z)*progress}
    fish.carrier.body.Position=Vector3.New(p.x,p.y,p.z)
    if progress>=1 then
        return p, aquatic_leap_land(self, fish, state, p, leap, now, aquatic_cfg, publishBite)
    end
    return p, true
end

--- 携带玩家：贴着水面移动，入水即放下。
---@param self table 首领句柄
---@param env table 首领环境
---@param fish table 首领鱼
---@param state table 水生状态
---@param p table 当前位置
---@param now number 当前时间
---@param speed number 移动速度
---@param dt number 帧间隔
---@return table 新位置
local function aquatic_carry(self, env, fish, state, p, now, speed, dt)
    local w=state.Water
    p = move_toward(p, {x=w.Center.x,y=w.SurfaceY,z=w.Center.z}, speed, dt)
    fish.carrier.body.Position=Vector3.New(p.x,p.y,p.z)
    self:update_carry(fish,now)
    if env.inWater(p) then
        self:release_carried(fish,{x=p.x,y=w.SurfaceY,z=p.z},'water')
    end
    return p
end

--- 无扑击时的巡航：按间隔起扑击，否则绕场巡游。
---@param self table 首领句柄
---@param fish table 首领鱼
---@param state table 水生状态
---@param p table 当前位置
---@param now number 当前时间
---@param speed number 移动速度
---@param dt number 帧间隔
---@param aquatic_cfg table 水生能力配置
---@param publishBite function 预警广播
---@return table 新位置
local function aquatic_idle(self, fish, state, p, now, speed, dt, aquatic_cfg, publishBite)
    local w=state.Water
    if now>=state.next_leap_at then
        local target, tpos = aquatic_leap_target(self, state)
        state.next_leap_at=now+aquatic_cfg.LeapIntervalSec
        if target then
            ---@cast tpos FishBossPosition
            state.leap={at=now,Origin={x=p.x,y=p.y,z=p.z},Center={x=tpos.x,y=tpos.y,z=tpos.z},Target=target}
            fish.boss_warn={Target=target}
            local n=GarBiteNotice.lock(fish.Id,tpos,0,1,aquatic_cfg.LeapRadius,180,aquatic_cfg.LeapWindupSec+aquatic_cfg.LeapSec)
            n.shape,n.move='circle','mosasaurLeap'
            publishBite(self,n)
        end
    else
        state.Angle=state.Angle+speed*dt/20
        p = move_toward(p, {x=w.Center.x+math.cos(state.Angle)*(w.HalfX or w.HalfXZ)*0.6,
            y=w.SurfaceY,z=w.Center.z+math.sin(state.Angle)*(w.HalfZ or w.HalfXZ)*0.6}, speed, dt)
    end
    return p
end

--- 抬头一击：中心半径内的玩家各吃一次头击伤害。
local function strike_aquatic_head(self, fish, center, aquatic_cfg)
    for _, player in ipairs(self:players()) do
        local valid,cp=self:is_target_valid(player,center)
        if valid and (cp.x-center.x)^2+(cp.z-center.z)^2<=aquatic_cfg.HeadRadius^2 then
            self:hit(fish,player,aquatic_cfg.HeadDamage,'head')
        end
    end
end

--- 水生一帧的位移推进：叼人、扑击、巡游三选一。
---@return table? p 推进后的位置；扑击落地被判失效时返回 nil，本帧不再写位置
local function advance_aquatic(self, fish, state, p, now, speed, dt)
    local aquatic_cfg, publishBite = GameCfg.Ability.Aquatic, self.boss_env.publishBite
    if fish.Carry then
        return aquatic_carry(self, self.boss_env, fish, state, p, now, speed, dt)
    end
    if state.leap then
        local next_p, ok = aquatic_leap(self, fish, state, p, now, aquatic_cfg, publishBite)
        if not ok then return nil end
        return next_p
    end
    if state.head_at then return p end
    return aquatic_idle(self, fish, state, p, now, speed, dt, aquatic_cfg, publishBite)
end

function BossBehavior.update_aquatic(self, fish, now)
    local env = self.boss_env
    local state=fish.Aquatic
    if not state then return end
    if self.ai then self.ai:custom(fish) end
    local aquatic_cfg=GameCfg.Ability.Aquatic
    local body=fish.carrier.body
    local p=env.readPosition(body)
    local dt=math.min(0.25,math.max(0,now-state.last_at))
    state.last_at=now
    local speed=self:speed(fish)
    if state.head_at and now>=state.head_at then
        local center=state.head_center
        state.head_at,state.head_center=nil,nil
        self:end_boss_attack(fish,'head')
        strike_aquatic_head(self, fish, center, aquatic_cfg)
    end
    p = advance_aquatic(self, fish, state, p, now, speed, dt)
    if not p then return end
    body.Position=Vector3.New(p.x,p.y,p.z)
    body.LinearVelocity=Vector3.New(0,0,0)
    MgrFishCarrier:sync_position(fish.carrier, Vector3.New(p.x,p.y,p.z))
    self:refresh_moving_combat(fish,now)
end

--- 建好叼人状态并挂上被抓的人；挂不上只打日志并返回 nil。
local function new_carry_state(self, fish, target, pos, now)
    local carryCfg = GameCfg.Ability.Carry
    local state = CarryMount.new(carryCfg, pos, fish.Yaw or 0, now)
    state.ground_y = (fish.Anchor and fish.Anchor.y) or pos.y
    state.target_player = target
    state.last_step_at = now
    local at = target.Character and self.boss_env.readPosition(target.Character) or pos
    local grabbed = CarryMount.attach(state, at, now)
    if grabbed.Ok then return state end
    print('[FishTree] 叼人失败', tostring(grabbed.Reason), 'fish=' .. tostring(fish.Id))
    return nil
end

--- 叼人挂点：建出来就记在鱼身上；建不出来只打日志，叼人本身不受影响。
local function attach_carry_socket(self, fish, state)
    local ok, attached = pcall(function()
        return MgrFishCarrier.attach_to_socket(self.World, nil, fish.carrier.body,
            GameCfg.Ability.Carry.Socket, state.Offset)
    end)
    if ok and attached and attached.Ok then
        fish.carry_mount = attached.mount
        return true
    end
    print('[FishTree] 叼人挂点创建失败', 'fish=' .. tostring(fish.Id), tostring(attached))
    return false
end

function BossBehavior.grab_player(self, fish, target, now, damage)
    if fish.Carry then return false end
    local carryCfg = GameCfg.Ability.Carry
    local pos = self.boss_env.readPosition(fish.carrier.body)
    if not pos then return false end
    local state = new_carry_state(self, fish, target, pos, now)
    if not state then return false end
    fish.Carry = state
    self:hit(fish, target, damage or carryCfg.GrabDamage, 'bite')
    if fish.Carry ~= state or not self:is_target_valid(target, pos) then
        if fish.Carry == state then self:release_carried(fish, nil, 'gone') end
        return false
    end
    fish.contact_at = now
    attach_carry_socket(self, fish, state)
    print('[FishTree] 叼起玩家', target.UserId, 'fish=' .. tostring(fish.Id))
    return true
end

--- 每帧先对齐叼人状态：宿主位置、帧间隔、被抓的人及其位置。
---@return table? pos 宿主位置
---@return table? target 被抓的人
---@return table? tpos 被抓的人的位置
---@return number dt 帧间隔
local function carry_frame(self, fish, state, now)
    local pos = self.boss_env.readPosition(fish.carrier.body)
    if pos then state.host = pos end
    ---@type number
    local dt = math.max(0, now - (state.last_step_at or now))
    state.last_step_at = now
    local target = state.target_player
    return pos, target, target and target.Character and self.boss_env.readPosition(target.Character), dt
end

--- 推进一步叼人：先走 step（含计时释放），再走 follow（含跟随释放）。
---@return table followed 未释放时是跟随结果；已释放时是带 released/drop/reason 的表
local function carry_step(state, tpos, now, dt)
    local step = CarryMount.step(state, now, dt)
    if step.released then return { released = true, drop = step.drop_point, reason = step.Reason } end
    local followed = CarryMount.follow(state, tpos, now, dt)
    if followed.released then return { released = true, drop = followed.Position, reason = followed.Reason } end
    return followed
end

--- 把人摆到跟随点；写不进去就跳过，不影响本帧其它逻辑。
local function place_followed(target, followed)
    if not (followed.Position and target.Character) then return end
    pcall(function()
        target.Character.Position = Vector3.New(followed.Position.x, followed.Position.y, followed.Position.z)
    end)
end

--- 贴身接触伤害是否到点：开关开着、且距上次接触够一个间隔。
local function contact_ready(fish, now, carryCfg)
    if not carryCfg.ContactDamage then return false end
    return now - (fish.contact_at or 0) >= (carryCfg.ContactIntervalSec or 1)
end

--- 水生时贴身接触还会波及被抓者周围一圈玩家。
local function carry_splash(self, fish, target, pos)
    local contact=GameCfg.Ability.Aquatic
    for _, player in ipairs(self:players()) do
        local valid,cp=self:is_target_valid(player,pos)
        if player~=target and valid
            and (cp.x-pos.x)^2+(cp.z-pos.z)^2<=contact.ContactRange^2
            and math.abs(cp.y-pos.y)<=contact.ContactRange then
            self:hit(fish,player,contact.ContactDamage,'carryContact')
        end
    end
end

function BossBehavior.update_carry(self, fish, now)
    local state = fish.Carry
    local carryCfg = GameCfg.Ability.Carry
    local pos, target, tpos, dt = carry_frame(self, fish, state, now)
    if not tpos or not self:is_target_valid(target, pos) then
        self:release_carried(fish, nil, 'gone')
        return
    end
    local followed = carry_step(state, tpos, now, dt)
    if followed.released then
        self:release_carried(fish, followed.drop, followed.reason)
        return
    end
    place_followed(target, followed)
    if not contact_ready(fish, now, carryCfg) then return end
    fish.contact_at = now
    self:hit(fish, target, carryCfg.ContactDamage, 'carry')
    if fish.Aquatic then carry_splash(self, fish, target, pos) end
end

--- 落点：调用方没给就按当前朝向与地面高度现算一个。
local function resolved_drop_point(state, dropPoint)
    if dropPoint then return dropPoint end
    return CarryMount.drop_point(state.host, state.Yaw, state.ground_y, GameCfg.Ability.Carry)
end

--- 真正放下：解挂点、把人摆到落点、结算摔伤并打日志。
local function drop_player_at(self, fish, state, dropPoint, reason)
    local now = self:now()
    local target = state.target_player
    local drop = resolved_drop_point(state, dropPoint)
    CarryMount.release(state, now, reason or 'release')
    fish.Carry = nil
    fish.contact_at = nil
    if fish.carry_mount then
        pcall(MgrFishCarrier.detach_from_socket, fish.carry_mount)
        fish.carry_mount = nil
    end
    if target and target.Character and drop then
        pcall(function() target.Character.Position = Vector3.New(drop.x, drop.y, drop.z) end)
        self:hit(fish, target, GameCfg.Ability.Carry.FallDamage or 0, 'fall')
    end
    print('[FishTree] 放开玩家', target and target.UserId, reason or '', 'fish=' .. tostring(fish.Id))
end

function BossBehavior.release_carried(self, fish, dropPoint, reason)
    if not fish.Carry then return false end
    drop_player_at(self, fish, fish.Carry, dropPoint, reason)
    return true
end

--- 把行为表挂到管理器上；方法名与签名沿用拆分前的 Mgr 方法，依赖从 mgr.boss_env 读取。
function BossPhase.install(Mgr, context)
    for _, key in ipairs({ 'cfg', 'readPosition', 'flatDirection', 'towardWater', 'inWater', 'publishBite' }) do
        assert(type(context[key]) == 'function', 'BossPhase.install: context.' .. key .. ' 必须是函数')
    end
    Mgr.boss_env = context
    for name, method in pairs(BossBehavior) do
        Mgr[name] = method
    end
end

return BossPhase
