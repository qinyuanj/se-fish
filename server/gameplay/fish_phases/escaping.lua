local GameCfg = require('common.game_cfg')
local BossPhase = require('common.boss_phase')
local FishBehaviors = require('server.fish_behaviors')
local FishBehaviorKit = require('server.fish_behaviors.kit')

---@class FishEscapingSpecies
---@field Grade string
---@field Speed? number
---@field EscapeSec number
---@field Combat? string
---@field Air? boolean
---@field CatchSource? string

---@class FishEscapingJumpParams
---@field JumpIntervalSec number

local EscapingPhase = {}
local EscapingBehavior = {}

-- 射线会命中 TriggerUnit 等不碰撞物体（V4 实测），它们和不碰撞的物体都不算墙；
-- 静态优化碰撞体被命中时 hit.Instance == nil（#408 探针①实测），视为实墙不穿透。
local function pass_through(unit)
    if not unit then return false end
    local ok, trigger = pcall(function() return unit.IsA ~= nil and unit:IsA('TriggerUnit') end)
    if ok and trigger then return true end
    local okCollide, collide = pcall(function() return unit.CanCollide end)
    return okCollide and collide == false
end

--- 鱼是否仍归属本管理器且处于指定阶段。
local function in_state(self, fish, state)
    if self.Fish[fish.Id] ~= fish then return false end
    return fish.State == state
end

--- 携带者刚体；未挂携带者时返回 nil。
local function carrier_body(fish)
    local carrier = fish.carrier
    if not carrier then return nil end
    return carrier.body
end

--- 放下点：有刚体就取刚体位置，读不到再回落到锚点。
local function drop_position(env, body, anchor)
    if not body then return anchor end
    return env.readPosition(body) or anchor
end

--- 逃脱剩余时长：鱼种缺配时按 1 秒兜底。
local function flee_deadline(species, now)
    if not species then return now + 1 end
    return now + (species.EscapeSec or 1)
end

local function carrier_host_of(self, env)
    return self.carrier or (env and env.carrier_host)
end

local function is_air_species(species)
    return species ~= nil and (species.Air == true or species.CatchSource == 'air')
end

local function disconnect_fish_conns(fish)
    for _, conn in ipairs(fish.conns or {}) do
        pcall(function() conn:Disconnect() end)
    end
    fish.conns = nil
end

--- 是否走飞行档案分支：普通/稀有鱼种一律不走。
local function wants_flight(self, species, fish_id)
    if not species or species.Grade == 'normal' or species.Grade == 'rare' then return false end
    return self:flight_profile(fish_id) ~= nil
end

--- 射线探测实体碰撞（跳过 TriggerUnit 与 CanCollide==false）；命中返回 hit。
local function raycast_solid(self, env, origin, direction)
    if not RaycastParams then return nil end
    local physics = env.service('PhysicsService')
    if not physics then return nil end
    local params = RaycastParams.New()
    local excluded = self:ray_exclusions()
    for _ = 1, env.cfg().RayRetries or 3 do
        params.FilterDescendantsInstances = excluded
        local ok, hit = pcall(physics.Raycast, physics, origin, direction, params)
        if not ok or not hit then return nil end
        if not pass_through(hit.Instance) then return hit end
        excluded[#excluded + 1] = hit.Instance
    end
    return nil
end

local function resolve_drop_ground_y(self, env, tx, start_y, tz, fallback_y, ground_height)
    local hit = raycast_solid(self, env, Vector3.New(tx, start_y, tz), Vector3.New(0, -20, 0))
    local hy = hit and hit.Position and hit.Position.y
    if type(hy) == 'number' and hy == hy then return hy + ground_height end
    return fallback_y
end

local function sync_carrier_pos(self, env, carrier, pos)
    local carrier_host = carrier_host_of(self, env)
    if carrier_host and type(carrier_host.sync_position) == 'function' then
        carrier_host:sync_position(carrier, pos)
    end
end

--- 优先重建干净刚体以根治 Lift 污染，最小假载体环境则回落原刚体重置。
local function replace_or_reset_body(self, env, fish, position)
    local body = carrier_body(fish)
    local carrier_host = carrier_host_of(self, env)
    if carrier_host and type(carrier_host.replace_body) == 'function' then
        local replaced = carrier_host:replace_body(fish.carrier, position)
        if replaced then
            self:isolate(fish)
            return replaced
        end
    end
    local world = self.World or env.service('World')
    if body then
        pcall(function() body.Parent = world end)
        if position then
            pcall(function() body.Position = Vector3.New(position.x, position.y, position.z) end)
        end
        pcall(function()
            body.BodyType = 2
            body.AngularVelocity = Vector3.New(0, 0, 0)
        end)
    end
    return body
end

function EscapingBehavior.speed(self, fish)
    local env = self.escaping_env
    local cfg = env.cfg
    local species = GameCfg.Fish[fish.fish_id]
    ---@cast species FishEscapingSpecies?
    ---@type number
    local speed = species and species.Speed or cfg().EscapeSpeed
    if self.Modifier and self.Modifier.get_move_multiplier then
        local ok, factor = pcall(self.Modifier.get_move_multiplier, self.Modifier, fish)
        if ok and type(factor) == 'number' and factor >= 0 and factor <= 1 then speed = speed * factor end
    end
    return speed
end

function EscapingBehavior.set_heading(self, fish, x, z)
    if not x then return end
    local speed = self:speed(fish)
    fish.heading = { x = x, z = z }
    fish.escape_vel = { x = x * speed, z = z * speed }
    if self.face then self:face(fish, x, z) end
    if self.ai then
        local started = self.ai:move_direction(fish, Vector3.New(x, 0, z), speed)
        fish.applied_speed = speed
        return started
    end
    local ok, err = pcall(function() fish.carrier.body.LinearVelocity = Vector3.New(x * speed, 0, z * speed) end)
    if not ok then
        print("[FishTree] 逃跑速度写入失败", fish.Id, tostring(err))
        return false, tostring(err)
    end
    fish.applied_speed = speed
    return true
end

local function head_to_water(self, fish, pos)
    self:set_heading(fish, self.escaping_env.towardWater(pos, self.zone_snapshot))
end

function EscapingBehavior.release_await_lift(self, fish, reason)
    local env = self.escaping_env
    local cfg = env.cfg
    if not in_state(self, fish, self.State.await_lift) then return false end
    local owner = fish.Owner
    disconnect_fish_conns(fish)
    fish.drop_fall = nil
    local body = carrier_body(fish)
    local pos = drop_position(env, body, fish.Anchor)
    local now = self:now()
    local species = GameCfg.Fish[fish.fish_id]
    if body then
        replace_or_reset_body(self, env, fish, pos)
    end
    self:set_state(fish, self.State.escaping)
    fish.escape_at = now
    fish.escape_by = owner
    fish.turn_at = now + cfg().TurnSec
    fish.ray_at = now
    fish.last_step_at = now
    fish.flee_at = flee_deadline(species, now)
    if reason == 'leave' then
        fish.Owner = nil
        fish.holder = nil
    end
    if pos then
        head_to_water(self, fish, pos)
    end
    self:enforce_escape_cap(owner, fish)
    if self.cast and owner then self.cast:PushState(owner) end
    return true
end

--- 放下时的刚体复位：断开监听、销毁挂点、重建干净刚体并计算地面下落起止点。
---@param self table 逃脱阶段句柄
---@param env table 逃脱阶段的环境依赖
---@param fish table 目标鱼
---@param holder table? 原持有者
---@param species FishEscapingSpecies? 鱼种配置
---@return table?, table?, table?, table? 刚体、参考原点、起点、落地点
local function release_detach_body(self, env, fish, holder, species)
    local old_body = fish.carrier.body
    local character = holder and holder.Character
    local origin = character and env.readPosition(character) or env.readPosition(old_body)
    local fx, fz
    pcall(function()
        local forward = character.Rotation:GetForward()
        fx, fz = env.flatDirection(forward.x, forward.z)
    end)
    fx, fz = fx or 0, fz or 0
    disconnect_fish_conns(fish)
    if fish.mount then pcall(function() fish.mount:Destroy() end) end
    fish.mount = nil
    local c = env.cfg()
    local use_drop_fall = (not is_air_species(species))
        and (not wants_flight(self, species, fish.fish_id))
        and origin ~= nil
    local from_pos
    if origin then
        if use_drop_fall then
            local lift_y = (c.LiftSocketOffset and c.LiftSocketOffset.y) or 1.9
            from_pos = { x = origin.x, y = origin.y + lift_y, z = origin.z }
        else
            from_pos = {
                x = origin.x + fx * c.DropOffset,
                y = origin.y + c.DropHeight,
                z = origin.z + fz * c.DropOffset,
            }
        end
    else
        from_pos = env.readPosition(old_body)
    end
    local body = replace_or_reset_body(self, env, fish, from_pos)
    local to_pos
    if use_drop_fall and origin and from_pos then
        local tx = origin.x + fx * c.DropOffset
        local tz = origin.z + fz * c.DropOffset
        local ty = resolve_drop_ground_y(self, env, tx, from_pos.y + 0.5, tz, origin.y, c.DropGroundHeight or 0)
        to_pos = { x = tx, y = ty, z = tz }
    end
    return body, origin, from_pos, to_pos
end

--- 飞行档案分支：起飞失败时回落到普通逃脱。
local function release_flight(self, _env, fish, species, pos, body, now)
    fish.flee_at = now + (species.EscapeSec or 180)
    pcall(function() body.LinearVelocity = Vector3.New(0, 0, 0) end)
    if not self:start_flight(fish, now) then
        print('[FishTree] 飞行档案或边界缺失，回落普通逃脱', fish.fish_id, 'fish=' .. tostring(fish.Id))
        head_to_water(self, fish, pos)
    end
end

--- 首领阶段分支：进战斗态并开出首领相位。
local function release_boss(self, fish, species, pos, body, now)
    self:set_state(fish, self.State.Combat)
    fish.flee_at = now + (species.EscapeSec or 300)
    fish.combat_position = pos
    fish.combat_rotation = body.Rotation
    fish.Phase = BossPhase.new(GameCfg.Ability.BossPhase, now, pos)
    fish.phase_at = now
    fish.Yaw = 0
    pcall(function() body.LinearVelocity = Vector3.New(0, 0, 0) end)
end

--- 战斗鱼种分支：进战斗态、初始化战斗参数并按需装备技能。
local function release_combat(self, fish, species, pos, body, now)
    self:set_state(fish, self.State.Combat)
    fish.flee_at = now + species.EscapeSec
    fish.combat_position = pos
    fish.combat_rotation = body.Rotation
    pcall(function() body.LinearVelocity = Vector3.New(0, 0, 0) end)
    local combat_params = GameCfg.FishCombat[species.Combat]
    ---@cast combat_params table?
    if combat_params then
        fish.bite_aim = nil
        FishBehaviors.init(fish, now, combat_params, species)
    end
    if self.Ability and GameCfg.Ability.FishAbilities[species.Combat] then
        self.Ability:equip_fish(fish)
    end
    self:publish_combat(fish)
end

--- 放下后的状态分流：飞行、首领阶段、战斗或普通逃脱。
local function release_species_phase(self, env, fish, species, pos, body, now)
    if wants_flight(self, species, fish.fish_id) then
        release_flight(self, env, fish, species, pos, body, now)
    elseif self:boss_phase_enabled(fish.fish_id) then
        release_boss(self, fish, species, pos, body, now)
    elseif species.Combat then
        release_combat(self, fish, species, pos, body, now)
    elseif not fish.drop_fall and pos then
        head_to_water(self, fish, pos)
    end
end

--- 放下时清掉持有登记。
local function release_forget_holder(self, fish, holder)
    if holder and self.held[holder.UserId] == fish then self.held[holder.UserId] = nil end
end

--- 离场：按鱼种逃生时长兜底，并解除归属。
local function release_leave(fish, species, now)
    fish.flee_at = now + (species.EscapeSec or 1)
    fish.Owner = nil
    fish.holder = nil
end

--- 'drop' 且不在水里时上报岸边掉落事实。
local function notify_drop_shore(self, env, fish, holder, pos, reason)
    if reason ~= 'drop' or not holder or not self.Quest then return end
    if pos and env.inWater(pos, self.zone_snapshot) then return end
    self.next_fact_id = (self.next_fact_id or 0) + 1
    self.Quest:notify('DropShore', holder, { itemId = fish.fish_id,
        eventId = 'drop:' .. tostring(fish.Id) .. ':' .. tostring(self.next_fact_id) })
end

function EscapingBehavior.release(self, fish, reason)
    local env = self.escaping_env
    if not in_state(self, fish, self.State.held) then return false end
    if self.ai then self.ai:custom(fish) end
    local holder = fish.holder
    release_forget_holder(self, fish, holder)
    local species = GameCfg.Fish[fish.fish_id]
    ---@cast species FishEscapingSpecies
    local body, origin, from_pos, to_pos = release_detach_body(self, env, fish, holder, species)
    local now = self:now()
    if from_pos and to_pos then
        fish.drop_fall = {
            from = { x = from_pos.x, y = from_pos.y, z = from_pos.z },
            to = { x = to_pos.x, y = to_pos.y, z = to_pos.z },
            started_at = now,
            duration = env.cfg().DropFallSec or 0.35,
        }
    else
        fish.drop_fall = nil
    end
    self:set_state(fish, self.State.escaping)
    fish.escape_at = now
    fish.escape_by = holder
    fish.turn_at = now + env.cfg().TurnSec
    fish.ray_at = now
    fish.last_step_at = now
    local land_pos = to_pos and Vector3.New(to_pos.x, to_pos.y, to_pos.z) or env.readPosition(body) or origin
    release_species_phase(self, env, fish, species, land_pos, body, now)
    if reason == 'leave' then
        release_leave(fish, species, now)
    end
    print('[FishTree] 放下', holder and holder.UserId, reason, fish.fish_id, 'fish=' .. tostring(fish.Id))
    notify_drop_shore(self, env, fish, holder, land_pos, reason)
    self:enforce_escape_cap(holder, fish)
    if self.cast and holder then self.cast:PushState(holder) end
    return true
end

--- 推进地面鱼从头顶到落点的重力加速弧线；落地瞬间恢复逃跑朝向。
function EscapingBehavior.update_drop_fall(self, fish, now)
    local df = fish.drop_fall
    if not df then return end
    if fish.Move then
        fish.drop_fall = nil
        return
    end
    local body = carrier_body(fish)
    if not body then
        fish.drop_fall = nil
        return
    end
    local env = self.escaping_env
    ---@type number
    local duration = math.max(0.01, df.duration)
    ---@type number
    local alpha = math.min(1.0, math.max(0.0, (now - df.started_at) / duration))
    local from_p, to_p = df.from, df.to
    local x = from_p.x + (to_p.x - from_p.x) * alpha
    local z = from_p.z + (to_p.z - from_p.z) * alpha
    local y = from_p.y + (to_p.y - from_p.y) * (alpha * alpha)
    local next_pos = Vector3.New(x, y, z)
    pcall(function() body.Position = next_pos end)
    sync_carrier_pos(self, env, fish.carrier, next_pos)
    if alpha >= 1 then
        fish.drop_fall = nil
        fish.last_step_at = now
        if fish.State == self.State.escaping then
            head_to_water(self, fish, to_p)
        end
    end
end

function EscapingBehavior.escaping(self)
    local list = {}
    for _, fish in pairs(self.Fish) do
        if fish.State == self.State.escaping then list[#list + 1] = fish end
    end
    table.sort(list, function(a, b)
        if a.escape_at ~= b.escape_at then return a.escape_at < b.escape_at end
        return a.Id < b.Id
    end)
    return list
end

function EscapingBehavior.ray_exclusions(self)
    local list = {}
    for _, player in ipairs(self:players()) do
        if player.Character then list[#list + 1] = player.Character end
    end
    for _, fish in pairs(self.Fish) do
        if fish.carrier then
            list[#list + 1] = fish.carrier.body
            if fish.carrier.receiver then list[#list + 1] = fish.carrier.receiver end
        end
    end
    return list
end

function EscapingBehavior.wall_ahead(self, fish, pos)
    local env = self.escaping_env
    local heading = fish.heading
    if not heading then return false end
    local distance = env.cfg().RayDistance
    local hit = raycast_solid(self, env, Vector3.New(pos.x, pos.y, pos.z),
        Vector3.New(heading.x * distance, 0, heading.z * distance))
    return hit ~= nil and (hit.Distance == nil or hit.Distance <= distance)
end

--- 到期且不直线逃离的在逃鱼移除。
local function drop_if_expired(self, fish, now)
    if fish.flee_at and now >= fish.flee_at and not fish.straight_escape then
        self:remove(fish)
        return true
    end
    return false
end

--- 坐标异常的在逃鱼移除并告警。
local function drop_bad_position(self, fish, pos)
    if pos then return false end
    print('[FishTree] 在逃的鱼坐标异常，移除', 'fish=' .. tostring(fish.Id))
    self:remove(fish)
    return true
end

--- 已逃回水里的鱼移除并记日志。
local function drop_in_water(self, fish, zone)
    if not zone then return false end
    print('[FishTree] 逃回水里', zone.Id, fish.fish_id, 'fish=' .. tostring(fish.Id))
    self:remove(fish)
    return true
end

--- 到点朝水转向与射线避障：把朝向维护收在一处。
local function steer_toward_water(self, fish, pos, now, cfg)
    if now >= fish.turn_at then
        fish.turn_at = now + cfg().TurnSec
        head_to_water(self, fish, pos)
    end
    if now >= fish.ray_at then
        fish.ray_at = now + 1 / cfg().RayHz
        if self:wall_ahead(fish, pos) then
            local h = fish.heading
            self:set_heading(fish, -h.z, h.x)
        end
    end
end

function EscapingBehavior.update_escaping(self, fish, now)
    local env = self.escaping_env
    local readPosition, inWater, cfg = env.readPosition, env.inWater, env.cfg
    if drop_if_expired(self, fish, now) then return end
    local pos = readPosition(fish.carrier.body)
    if drop_bad_position(self, fish, pos) then return end
    if drop_in_water(self, fish, inWater(pos, self.zone_snapshot)) then return end
    if fish.drop_fall then
        fish.last_step_at = now
        return
    end
    if fish.heading and fish.applied_speed ~= self:speed(fish) then
        self:set_heading(fish, fish.heading.x, fish.heading.z)
    end
    local dt = math.min(0.2, math.max(0, now - (fish.last_step_at or now)))
    fish.last_step_at = now
    local species = GameCfg.Fish[fish.fish_id]
    ---@cast species FishEscapingSpecies?
    if self.ai ~= nil and not (fish.carrier and fish.carrier.ai_owns_movement)
        and not is_air_species(species) and fish.escape_vel and dt > 0 then
        local next_pos = Vector3.New(
            pos.x + fish.escape_vel.x * dt,
            pos.y,
            pos.z + fish.escape_vel.z * dt
        )
        local ok_move = pcall(function() fish.carrier.body.Position = next_pos end)
        if ok_move then
            pos = next_pos
            sync_carrier_pos(self, env, fish.carrier, next_pos)
        end
    end
    if fish.straight_escape then return end
    steer_toward_water(self, fish, pos, now, cfg)
end

--- 把行为表挂到管理器上；方法名与签名沿用拆分前的 Mgr 方法，依赖从 mgr.escaping_env 读取。
EscapingPhase.install = FishBehaviorKit.install_behavior(EscapingBehavior,
    { 'readPosition', 'flatDirection', 'towardWater', 'inWater', 'cfg', 'service' },
    'escaping_env', 'EscapingPhase.install')

function EscapingPhase.mount(host, fish, ps)
    ps:subscribe(host:frame_clock().on_frame, function(frame)
        local now = host:begin_phase_frame(fish, frame and frame.now)
        if now then host:update_escaping(fish, now) end
    end)
    ps:on_cleanup(function()
        host:end_move(fish, host.Fish[fish.Id] == fish and 'phase' or 'gone')
    end)
end

return EscapingPhase
