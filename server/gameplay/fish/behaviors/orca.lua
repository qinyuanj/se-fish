local BossMoves = require('common.cfg.boss_moves')
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

local OrcaBehaviors = {}

local function init(fish, now, combat_params, species)
    local params = BossMoves.combat_params(combat_params, BossMoves.key_of(species, fish.fish_id))
    fish.JumpAt = now + params.JumpIntervalSec
    fish.RoarAt = now + params.RoarSec
    fish.TailAt = now + params.TailSec
    fish.ClawAt = -1
end

-- 一次已起手的攻击动作推进：起手未到点就校验目标，到点按 jump / claw / roar / tail 各自结算。
-- 四个结算分支各自独立成函数，由 ATTACK_SETTLERS 按 move.Name 分派。

-- 鲸跃全程交给 mgr 推进（含落点与落地伤害），不参与起手窗口判定。
local function settle_jump(mgr, fish, now, pos, params)
    mgr:advance_jump(fish, now, pos, params)
end

local function settle_claw(mgr, fish, pos, params, move)
    mgr:end_move(fish, 'claw')
    local valid, tp = mgr:is_target_valid(move.Target, pos, params)
    if valid and FishBehaviorKit.within_bite(pos, tp, params)
        and FishBehaviorKit.in_head_zone(pos, fish.facing, tp, params) then
        mgr:hit(fish, move.Target, params.ClawDamage, 'claw')
    end
end

local function settle_roar(mgr, fish, pos, params, move)
    mgr:end_move(fish, 'roar')
    local valid, tp = mgr:is_target_valid(move.Target, pos, params)
    if valid and (tp.x - pos.x)^2 + (tp.z - pos.z)^2 <= params.RoarRange * params.RoarRange then
        mgr:hit(fish, move.Target, params.RoarDamage, 'roar')
    end
end

-- 甩尾的单个玩家结算：半径内且在朝向反侧才算命中。
local function tail_hit(mgr, fish, pos, params, player, facing)
    local valid, cp = mgr:is_target_valid(player, pos, params)
    if valid and (cp.x - pos.x)^2 + (cp.z - pos.z)^2 <= params.TailRadius * params.TailRadius then
        local dx, dz = cp.x - pos.x, cp.z - pos.z
        if dx * facing.x + dz * facing.z < 0 then
            mgr:hit(fish, player, params.TailDamage, 'tail')
        end
    end
end

local function settle_tail(mgr, fish, pos, params, _move)
    mgr:end_move(fish, 'tail')
    local facing = fish.facing or { x = 0, z = 1 }
    for _, player in ipairs(mgr:players()) do
        tail_hit(mgr, fish, pos, params, player, facing)
    end
end

local ATTACK_SETTLERS = {
    claw = settle_claw,
    roar = settle_roar,
    tail = settle_tail,
}

local function step_attack_move(mgr, fish, now, pos, params)
    local move = fish.Move
    if move == nil then return end
    if move.Name == 'jump' then
        settle_jump(mgr, fish, now, pos, params)
        return
    end
    if now < move.strike_at - 1e-9 then
        local valid = mgr:is_target_valid(move.Target, pos, params)
        if not valid then mgr:end_move(fish, 'cancel') end
        return
    end
    local settle = ATTACK_SETTLERS[move.Name]
    if settle ~= nil then
        settle(mgr, fish, pos, params, move)
    end
end

-- 鲸跃起手：冷却到点就起跳，返回 true 表示本帧已被鲸跃占用。
local function start_jump(mgr, fish, now, pos, params)
    if now < (fish.JumpAt or math.huge) then return false end
    mgr:start_jump(fish, now, pos, params)
    return true
end

-- 怒吼起手：冷却到点就进圆形预警（半径 RoarRange）。
local function start_roar(mgr, fish, now, pos, params, target, tp)
    if now < (fish.RoarAt or math.huge) then return false end
    fish.RoarAt = now + params.RoarSec
    mgr:start_move(fish, 'roar', pos, target, tp, now, params.RoarWindupSec, params.RoarRange, 'circle')
    return true
end

-- 甩尾起手：冷却到点就进圆形预警（半径 TailRadius）。
local function start_tail(mgr, fish, now, pos, params, target, tp)
    if now < (fish.TailAt or math.huge) then return false end
    fish.TailAt = now + params.TailSec
    mgr:start_move(fish, 'tail', pos, target, tp, now, params.TailWindupSec, params.TailRadius, 'circle')
    return true
end

-- 撕咬起手：冷却到点且目标已在咬合区内才出手。
local function start_claw(mgr, fish, now, pos, params, target, tp)
    if now < (fish.ClawAt or 0) then return false end
    if not FishBehaviorKit.within_bite(pos, tp, params) then return false end
    fish.ClawAt = now + params.ClawCooldownSec
    mgr:start_move(fish, 'claw', pos, target, tp, now, params.ClawWindupSec, params.BiteRange)
    return true
end

-- 三个技能按「怒吼 -> 甩尾 -> 撕咬」的优先级取第一个到点的。
local function step_ranged_move(mgr, fish, now, pos, params, target, tp)
    return start_roar(mgr, fish, now, pos, params, target, tp)
        or start_tail(mgr, fish, now, pos, params, target, tp)
        or start_claw(mgr, fish, now, pos, params, target, tp)
end

-- 无攻击动作时的选招与追击；dt 是本帧步进时长。
local function step_idle(mgr, fish, now, pos, params, dt)
    local target, tp = mgr:choose_target(fish, pos, params)
    if not target then
        if mgr.ai then mgr.ai:custom(fish) end
        if mgr.set_anim_state then mgr:set_anim_state(fish, 'idle', now) end
        return
    end
    if step_ranged_move(mgr, fish, now, pos, params, target, tp) then return end
    if not FishBehaviorKit.within_bite(pos, tp, params) then
        FishBehaviorKit.chase_step(mgr, fish, pos, tp, dt, params, '虎鲸')
    end
end

local function step(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    if fish.Move then
        step_attack_move(mgr, fish, now, pos, params)
        return
    end
    if start_jump(mgr, fish, now, pos, params) then return end
    step_idle(mgr, fish, now, pos, params, dt)
end

OrcaBehaviors.orca = {
    init = init,
    step = step,
}

return OrcaBehaviors
