local EngineRead = require('common.engine_read')
local Number = require('common.number')
local GarBiteNotice = require('common.gar_bite_notice')
local FishBehaviorKit = require('server.fish_behaviors.kit')

local FishTreeLifecycle = {}
local LifecycleBehavior = {}

local CONTROLLED_CLOCK_KEYS = {
    'ActiveUntil', 'SpecialAt', 'JabAt', 'PinchAt', 'ChargeAt', 'JumpAt', 'RoarAt',
    'TailAt', 'ClawAt', 'NextDischargeAt', 'WakeAt', 'NextReefDiveAt', 'NextThrowAt',
}

local function trim_oldest(self, list, extra, keep, why)
    for _, fish in ipairs(list) do
        if extra <= 0 then return end
        if fish ~= keep then
            print('[FishTree] 在逃超出' .. why .. '，清最旧', 'fish=' .. tostring(fish.Id))
            self:remove(fish)
            extra = extra - 1
        end
    end
end

function LifecycleBehavior.enforce_escape_cap(self, trigger, keep)
    local c = self.lifecycle_env.cfg()
    if trigger then
        local own = {}
        for _, fish in ipairs(self:escaping()) do
            if fish.escape_by == trigger then own[#own + 1] = fish end
        end
        trim_oldest(self, own, #own - c.PerPlayerEscapeCap, keep, '每人上限')
    end
    local list = self:escaping()
    trim_oldest(self, list, #list - #self:players() * c.GlobalEscapePerPlayer, keep, '全局上限')
end

function LifecycleBehavior.take_killed(self, fish)
    if not fish or self.Fish[fish.Id] ~= fish then return nil end
    local readPosition = self.lifecycle_env.readPosition
    local holder = fish.State == self.State.held and fish.holder or nil
    local pos = (holder and holder.Character and readPosition(holder.Character)) or readPosition(fish.carrier.body) or fish.Anchor
    self:remove(fish)
    print('[FishTree] 被打死', fish.fish_id, fish.mult,
        holder and ('held by ' .. tostring(holder.UserId)) or fish.State, 'fish=' .. tostring(fish.Id))
    if holder and self.cast then self.cast:PushState(holder) end
    if fish.Owner and self.Quest then
        self.Quest:notify('Kill', fish.Owner, { itemId = fish.fish_id, eventId = 'kill:' .. tostring(fish.Id) })
    end
    return { fishId = fish.fish_id, mult = fish.mult, position = pos }
end

function LifecycleBehavior.cleanup_fish(self, fish)
    if not fish or fish.cleaned then return end
    local env = self.lifecycle_env
    fish.cleaned = true
    self:end_boss_attack(fish, 'gone')
    self:end_air_attacks(fish, 'gone')
    if self.ai then self.ai:remove(fish) end
    if fish.Carry then self:release_carried(fish, nil, 'died') end
    self:end_bite(fish, 'gone')
    if fish.discharge_at then env.publishBite(self, GarBiteNotice.clear(fish.Id, 'gone')) end
    self:end_move(fish, 'gone')
    fish.wake_at, fish.MoveName = nil, nil
    self.Fish[fish.Id] = nil
    self:publish_combat(fish, true)
    if self.Ability then self.Ability:remove_fish(fish) end
    for _, conn in ipairs(fish.conns or {}) do conn:Disconnect() end
    fish.conns = nil
    if fish.holder and self.held[fish.holder.UserId] == fish then self.held[fish.holder.UserId] = nil end
    env.carrier_host:despawn(fish.carrier)
    if fish.mount then pcall(function() fish.mount:Destroy() end) end
    fish.mount = nil
end

function LifecycleBehavior.on_carrier_died(self, carrier)
    local fish = self:find_by_carrier(carrier)
    if not fish then return false end
    local killed = self:take_killed(fish)
    local game_cfg = self.lifecycle_env.game_cfg
    if killed and type(self.on_killed) == 'function' then
        self.on_killed({
            fishId = killed.fishId, mult = killed.mult,
            zoneId = game_cfg.Fish[killed.fishId] and game_cfg.Fish[killed.fishId].ZoneId or nil,
            position = killed.position,
        })
    end
    return killed ~= nil
end

function LifecycleBehavior.start(self)
    local env = self.lifecycle_env
    if self.ai then self.ai:start() end
    self.World = env.service('World')
    local now = self:now()
    for _, fish in pairs(self.Fish) do
        if fish.Flight and not fish.air_attacks and env.game_cfg.Fish[fish.fish_id].ZoneId == 'reefIsland' then
            local profile = fish.Flight.profile
            fish.air_attacks = {}
            fish.NextReefDiveAt = now + (profile.DiveIntervalSec or math.huge)
            fish.NextThrowAt = now + (profile.ThrowIntervalSec or math.huge)
            fish.flight_at = now
        end
    end
    self:start_combat_channel()
end

local function disconnect_links(links)
    if links.Added then links.Added:Disconnect() end
    if links.Died then links.Died:Disconnect() end
end

function LifecycleBehavior.clear_links(self, player)
    local links = self.links[player.UserId]
    if not links then return end
    disconnect_links(links)
    self.links[player.UserId] = nil
end

function LifecycleBehavior.stop(self)
    for _, fish in pairs(self.Fish) do
        self:end_air_attacks(fish, 'stop')
        self:end_boss_attack(fish, 'stop')
        if fish.Aquatic then fish.Aquatic.leap, fish.Aquatic.head_at = nil, nil end
        if fish.Carry then self:release_carried(fish, nil, 'stop') end
    end
    if self.ai then
        self.ai:stop()
        for _, fish in pairs(self.Fish) do
            self:end_bite(fish, 'stop')
            self:end_move(fish, 'stop')
            if fish.Carry then self:release_carried(fish, nil, 'stop') end
        end
    end
    for _, links in pairs(self.links) do disconnect_links(links) end
    self.links = {}
    if self.combat_request_conn then self.combat_request_conn:Disconnect() end
    self.combat_request_conn = nil
end

function LifecycleBehavior.on_died(self, player)
    for _, fish in pairs(self.Fish) do
        if fish.boss_warn and fish.boss_warn.Target == player then
            self:end_boss_attack(fish, 'gone')
            if fish.Aquatic then fish.Aquatic.leap, fish.Aquatic.head_at = nil, nil end
        end
        if fish.Carry and fish.Carry.target_player == player then self:release_carried(fish, nil, 'gone') end
    end
    if self.ai then
        for _, current in pairs(self.Fish) do
            self.ai:custom(current)
            if current.heading then self:set_heading(current, current.heading.x, current.heading.z) end
            if current.Carry and current.Carry.target_player == player then self:release_carried(current, nil, 'gone') end
            if current.bite_aim and current.bite_aim.Target == player then self:end_bite(current, 'gone') end
            if current.Move and current.Move.Target == player then self:end_move(current, 'gone') end
        end
    end
    if self.cast and self.cast.abort then self.cast:abort(player) end
end

function LifecycleBehavior.watch_character(self, player, character)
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

function LifecycleBehavior.on_player_added(self, player)
    self:clear_links(player)
    local links = {}
    self.links[player.UserId] = links
    links.Added = player.CharacterAdded:Connect(function(character) self:watch_character(player, character) end)
    self:watch_character(player, player.Character)
end

function LifecycleBehavior.on_player_removing(self, player)
    local game_cfg = self.lifecycle_env.game_cfg
    self:clear_links(player)
    for _, fish in pairs(self.Fish) do
        if self.ai then
            self.ai:custom(fish)
            if fish.heading then self:set_heading(fish, fish.heading.x, fish.heading.z) end
        end
        if fish.Carry and fish.Carry.target_player == player then self:release_carried(fish, nil, 'gone') end
        if fish.boss_warn and fish.boss_warn.Target == player then
            self:end_boss_attack(fish, 'gone')
            if fish.Aquatic then fish.Aquatic.leap, fish.Aquatic.head_at = nil, nil end
        end
        if fish.bite_aim and fish.bite_aim.Target == player then self:end_bite(fish, 'gone') end
        if fish.Move and fish.Move.Target == player then self:end_move(fish, 'gone') end
        if fish.threat then fish.threat[player] = nil end
        if fish.target_override == player then fish.target_override = nil end
    end
    for _, fish in ipairs(self:get_fish(player)) do
        if fish.State == self.State.await_lift then
            local species = game_cfg.Fish[fish.fish_id]
            self:set_state(fish, self.State.escaping)
            fish.escape_at = self:now()
            fish.flee_at = self:now() + (species and species.EscapeSec or 1)
            fish.Owner, fish.holder = nil, nil
        end
    end
end

local function read_controlled(self, fish)
    local controlled = self.ai.Stopped == true
    if not (self.Modifier and self.Modifier.is_controlled) then return controlled end
    local ok, value = pcall(self.Modifier.is_controlled, self.Modifier, fish)
    if not ok then print('[FishTree] 控制读取失败', fish.Id, tostring(value)); return true end
    return controlled or value == true
end

function LifecycleBehavior.ai_controlled(self, fish, now)
    if not self.ai then return false end
    if read_controlled(self, fish) then
        if not fish.control_at then
            fish.control_at = now
            fish.official_roll_from, fish.roll_from = nil, nil
            if fish.Phase then fish.Phase.pending = nil end
            self:end_boss_attack(fish, 'controlled')
            if fish.Aquatic then
                fish.Aquatic.leap, fish.Aquatic.head_at, fish.Aquatic.head_center = nil, nil, nil
                fish.Aquatic.last_at = now
            end
            if fish.Flight then fish.Flight.Phase = 'cruise'; fish.dive_active = false end
            self:end_bite(fish, 'controlled')
            self:end_move(fish, 'controlled')
            self:end_air_attacks(fish, 'controlled')
            if fish.Flight then fish.air_attacks = {} end
            if fish.Carry then self:release_carried(fish, nil, 'controlled') end
        end
        self.ai:pause(fish, true)
        fish.carrier.body.LinearVelocity = Vector3.New(0, 0, 0)
        fish.combat_step_at, fish.flight_at, fish.phase_at = now, now, now
        if self.set_anim_state then self:set_anim_state(fish, 'stun', now) end
        return true
    end
    if fish.control_at then
        local elapsed = now - fish.control_at
        for _, key in ipairs(CONTROLLED_CLOCK_KEYS) do
            if fish[key] then fish[key] = fish[key] + elapsed end
        end
        if fish.Phase then
            for key, at in pairs(fish.Phase.cooldown) do fish.Phase.cooldown[key] = at + elapsed end
        end
        if fish.Flight then fish.Flight.next_dive_at = fish.Flight.next_dive_at + elapsed end
        if fish.Aquatic then
            fish.Aquatic.next_leap_at = fish.Aquatic.next_leap_at + elapsed
            fish.Aquatic.last_at = now
        end
        fish.control_at = nil
        self.ai:pause(fish, false)
        if fish.heading then self:set_heading(fish, fish.heading.x, fish.heading.z) end
        if self.sync_anim_for_state then self:sync_anim_for_state(fish, now) end
    end
    return false
end

function LifecycleBehavior.damage_fish(self, fish, amount)
    if type(fish) ~= 'table' or self.Fish[fish.Id] ~= fish then return false, 'invalid-fish' end
    if not Number.is_finite_number(amount) or amount <= 0 then return false, 'invalid-amount' end
    local carrier = fish.carrier
    if not carrier then return false, 'missing-carrier' end

    local logger = rawget(self, 'logger')
    local ctx = { context = 'FishTree.damage_fish (fish=' .. tostring(fish.Id) .. ')', logger = logger }
    local function log_fail(stage, err)
        local msg = string.format('[FishTree] damage_fish %s失败 fish=%s error=%s', stage, tostring(fish.Id), tostring(err))
        if logger and type(logger.error) == 'function' then pcall(logger.error, logger, msg) else print(msg) end
    end

    local ok_cur, cur_health, reason_cur = EngineRead.read_field(carrier, 'Health', ctx)
    if not ok_cur then
        if reason_cur ~= 'missing' then log_fail('读取载体血量', reason_cur); return false, reason_cur end
        cur_health = 0
    elseif not Number.is_finite_number(cur_health) then
        log_fail('读取载体血量', 'non-finite:' .. tostring(cur_health)); return false, 'invalid-health'
    end

    local health = math.max(0, cur_health - amount)
    local ok_ctrl, controller, reason_ctrl = EngineRead.read_field(carrier, 'Controller', ctx)
    if not ok_ctrl and reason_ctrl ~= 'missing' then log_fail('读取控制器', reason_ctrl); return false, reason_ctrl end
    local prev_health
    if ok_ctrl and controller then
        local ok_ch, ch_val = EngineRead.read_field(controller, 'Health', ctx)
        if ok_ch then prev_health = ch_val end
        local ok_cw, _, reason_cw = EngineRead.write_field(controller, 'Health', health, ctx)
        if not ok_cw then log_fail('写入控制器血量', reason_cw); return false, reason_cw end
    end

    local ok_hw, _, reason_hw = EngineRead.write_field(carrier, 'Health', health, ctx)
    if not ok_hw then
        if controller and prev_health ~= nil then EngineRead.write_field(controller, 'Health', prev_health, ctx) end
        log_fail('写入载体血量', reason_hw)
        return false, reason_hw
    end

    if health <= 0 then
        local ok_died, died_res = pcall(self.on_carrier_died, self, carrier)
        if ok_died and died_res ~= false then return true end
        local err = not ok_died and tostring(died_res) or 'on-carrier-died-failed'
        log_fail('写入击杀状态', err)
        return false, err
    end
    local on_state_changed = rawget(self, 'on_state_changed')
    if type(on_state_changed) == 'function' then
        local ok_chg, chg_err = pcall(on_state_changed, fish)
        if not ok_chg then log_fail('通知状态变更', chg_err); return false, tostring(chg_err) end
    end
    return true
end

local install_base = FishBehaviorKit.install_behavior(
    LifecycleBehavior,
    { 'cfg', 'service', 'readPosition', 'publishBite' },
    'lifecycle_env',
    'FishTreeLifecycle.install'
)

function FishTreeLifecycle.install(Mgr, context)
    assert(type(context.carrier_host) == 'table', 'FishTreeLifecycle.install: context.carrier_host 必须是表')
    assert(type(context.game_cfg) == 'table', 'FishTreeLifecycle.install: context.game_cfg 必须是表')
    install_base(Mgr, context)
end

return FishTreeLifecycle
