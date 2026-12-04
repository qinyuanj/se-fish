local GameCfg = require('common.rules.game_cfg')
local Number = require('common.rules.number')

local M = {}

local function isBadNumber(v)
    return not Number.is_finite_number(v)
end

local function isPoint(p)
    local t = type(p)
    if t ~= 'table' and t ~= 'userdata' and t ~= 'FVector3' then return false end
    return not isBadNumber(p.x) and not isBadNumber(p.y) and not isBadNumber(p.z)
end

local function vec3_of(p)
    return { x = p.x, y = p.y, z = p.z }
end

local now_ = Number.or_zero

local function phase_index(bossCfg, phase)
    if phase == 'normal' then return 1, { Phase = 'normal' } end
    for index, entry in ipairs(bossCfg.Thresholds) do
        if entry.Phase == phase then return index + 1, entry end
    end
    return 1, { Phase = 'normal' }
end

local function intervalOf(state, name)
    local _, entry = phase_index(state.cfg, state.Phase)
    if name == 'breath' and entry and not isBadNumber(entry.BreathIntervalSec) then
        return entry.BreathIntervalSec
    end
    local attack = state.cfg.Attacks[name]
    return (attack and not isBadNumber(attack.IntervalSec)) and attack.IntervalSec or 1
end

local function damageOf(state, name)
    local _, entry = phase_index(state.cfg, state.Phase)
    local attack = state.cfg.Attacks[name] or {}
    local damage = (name == 'bite' and entry and not isBadNumber(entry.BiteDamage)) and entry.BiteDamage or attack.Damage
    if isBadNumber(damage) then damage = 0 end
    if entry and not isBadNumber(entry.DamageBonusPercent) then
        damage = damage * (1 + entry.DamageBonusPercent / 100)
    end
    return damage
end

local function resetCooldowns(state, now)
    state.cooldown = {}
    local set = (state.cfg.AttackSets and state.cfg.AttackSets[state.Phase]) or state.cfg.AttackSets.normal
    for _, name in ipairs(set) do
        state.cooldown[name] = now + intervalOf(state, name)
    end
    state.pending = nil
end

local function withinRange(state, name)
    local attack = state.cfg.Attacks[name]
    if not attack or isBadNumber(attack.Range) then return true end
    if not state.Target then return false end
    local dx, dz = state.Target.x - state.pos.x, state.Target.z - state.pos.z
    return math.sqrt(dx * dx + dz * dz) <= attack.Range
end

local function interrupt_pending(state, now, events, reason)
    if not state.pending then return end
    local name = state.pending.Name
    state.pending = nil
    events.interrupted = true
    events.Reason = reason
    state.stats.interrupts = state.stats.interrupts + 1
    if reason == 'lostTarget' then
        state.cooldown[name] = now + intervalOf(state, name)
    end
    state.Log[#state.Log + 1] = { at = now, Kind = 'interrupt', Reason = reason, Attack = name }
end

---@param bossCfg? table
---@param now? number
---@param pos? table 首领位置（吐息射程判定用）
function M.new(bossCfg, now, pos)
    local state = {
        cfg = bossCfg or GameCfg.Ability.BossPhase, Phase = 'normal', alive = true, Target = nil, pending = nil,
        Percent = 100, pos = pos and vec3_of(pos) or { x = 0, y = 0, z = 0 },
        cooldown = {}, Log = {}, attack_log = {},
        stats = { frames = 0, transitions = 0, skipped = 0, Attacks = 0, interrupts = 0 },
    }
    resetCooldowns(state, now_(now))
    return state
end

---血量百分比；MaxHealth 非法时返回 nil（本帧不做阶段判定，也不清空已有阶段）
function M.percent_of(health, max_health)
    if isBadNumber(health) or isBadNumber(max_health) or max_health <= 0 then return nil end
    local percent = health / max_health * 100
    return math.max(0, math.min(100, percent))
end

local function advance_phase(state, now, events, percent)
    state.Percent = percent
    local target = 1
    for index, threshold in ipairs(state.cfg.Thresholds) do
        if percent < threshold.Percent then target = index + 1 end
    end
    local current = phase_index(state.cfg, state.Phase)
    if target <= current then return end
    local target_entry = state.cfg.Thresholds[target - 1]
    if not target_entry then return end
    local skipped = {}
    for index = current + 1, target - 1 do
        local step = state.cfg.Thresholds[index - 1]
        if step then skipped[#skipped + 1] = step.Phase end
    end
    events.phase_changed, events.From, events.to, events.skipped = true, state.Phase, target_entry.Phase, skipped
    state.Phase = target_entry.Phase
    state.stats.transitions = state.stats.transitions + 1
    state.stats.skipped = state.stats.skipped + #skipped
    state.Log[#state.Log + 1] = { at = now, Kind = 'phase', From = events.From, to = events.to, Percent = percent, skipped = skipped }
    resetCooldowns(state, now)
end

---@param state table
---@param now number
---@param _dt number
---@param input table { Health, MaxHealth, Alive, Target, Pos? }
---@return table events { Phase, PhaseChanged?, From?, To?, Skipped?, Percent, Attack?, Interrupted?, Reason? }
function M.update(state, now, _dt, input)
    now = now_(now)
    input = input or {}
    state.stats.frames = state.stats.frames + 1
    local events = { Phase = state.Phase, Percent = state.Percent, interrupted = false }
    if input.alive == false then
        state.alive = false
        interrupt_pending(state, now, events, 'death')
        return events
    end
    state.alive = true
    state.Target = isPoint(input.Target) and vec3_of(input.Target) or nil
    if isPoint(input.pos) then state.pos = vec3_of(input.pos) end
    local percent = M.percent_of(input.Health, input.MaxHealth)
    if percent then advance_phase(state, now, events, percent) end
    events.Phase, events.Percent = state.Phase, state.Percent
    if not state.Target then
        interrupt_pending(state, now, events, 'lostTarget')
        return events
    end
    if state.pending then
        if now >= state.pending.ready_at then
            local pending = state.pending
            state.pending = nil
            state.cooldown[pending.Name] = now + intervalOf(state, pending.Name)
            events.Attack = M.land(state, now, pending)
        end
        return events
    end
    local set = (state.cfg.AttackSets and state.cfg.AttackSets[state.Phase]) or state.cfg.AttackSets.normal
    for _, name in ipairs(set) do
        if now >= (state.cooldown[name] or 0) and withinRange(state, name) then
            local attack = state.cfg.Attacks[name] or {}
            if not isBadNumber(attack.WindupSec) and attack.WindupSec > 0 then
                state.pending = { Name = name, ready_at = now + attack.WindupSec,
                    Damage = damageOf(state, name), lethal = attack.OneShot == true }
            else
                state.cooldown[name] = now + intervalOf(state, name)
                events.Attack = M.land(state, now, { Name = name, Damage = damageOf(state, name), lethal = attack.OneShot == true })
            end
            return events
        end
    end
    return events
end

function M.land(state, now, attack)
    local landed = { at = now, Name = attack.Name, Damage = attack.Damage, lethal = attack.lethal == true }
    state.stats.Attacks = state.stats.Attacks + 1
    if #state.attack_log < 64 then state.attack_log[#state.attack_log + 1] = landed end
    return landed
end

function M.winding(state)
    return state.pending ~= nil
end

return M
