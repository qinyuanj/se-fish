local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

local WalrusBehaviors = {}

local function init(fish, now, params)
    fish.ChargeAt = now + params.ChargeSec
end

--- 前摇期间目标失效即取消：否则冲锋会朝已经倒下的目标直线冲出去。
local function cancel_charge_if_target_gone(mgr, fish, pos, params, move)
    local valid = mgr:is_target_valid(move.Target, pos, params)
    if not valid then mgr:end_move(fish, 'cancel') end
end

--- 沿锁定朝向推进本帧冲程；引擎拒绝写 Position 时把 pcall 的失败原样交回调用方。
local function slide_along_charge(fish, pos, params, move, now)
    local facing = fish.facing or { x = 0, z = 1 }
    local progress = math.min(params.ChargeDistance, (now - move.windup_at) * params.ChargeSpeed)
    return pcall(function() -- 引擎拒绝写 Position 时透传失败给调用方处理
        fish.carrier.body.Position = Vector3.New(
            move.dash_from.x + facing.x * progress, pos.y,
            move.dash_from.z + facing.z * progress)
    end)
end

--- 单个玩家本帧是否被撞：已撞过 / 已不可命中 / 不在冲锋走廊内都不结算。
local function charge_hits_player(mgr, fish, params, move, player, actual)
    if move.hits[player] then return end
    local valid, cp = mgr:is_target_valid(player, actual, params)
    if not valid then return end
    if FishBehaviorKit.segment_distance_sq(cp.x, cp.z, move.dash_from.x, move.dash_from.z,
            actual.x, actual.z) > params.ChargeContactRange * params.ChargeContactRange then
        return
    end
    move.hits[player] = true
    mgr:hit(fish, player, params.ChargeDamage, 'charge')
end

--- 冲锋命中扫描：逐个玩家按是否落在冲锋走廊内结算，整次冲锋每人只吃一次。
local function hit_players_on_charge(mgr, fish, params, move)
    local actual = FishBehaviorKit.read_position(fish.carrier.body)
    if not actual then return end
    for _, player in ipairs(mgr:players()) do
        charge_hits_player(mgr, fish, params, move, player, actual)
    end
end

local function advance_charge(mgr, fish, now, pos, params)
    local move = fish.Move
    if now < move.windup_at - 1e-9 then
        cancel_charge_if_target_gone(mgr, fish, pos, params, move)
        return
    end
    if not move.dash_from then
        move.dash_from = { x = pos.x, y = pos.y, z = pos.z }
    end
    local moved, err = slide_along_charge(fish, pos, params, move, now)
    if not moved then
        print('[FishTree] 海象突击位移失败', 'fish=' .. tostring(fish.Id), tostring(err))
        mgr:end_move(fish, 'cancel')
        return
    end
    hit_players_on_charge(mgr, fish, params, move)
    if now >= move.strike_at - 1e-9 then
        mgr:end_move(fish, 'charge-end')
    end
end

--- 手上招式分派：返回值 true 表示本帧已收尾（甩头未收则继续走突击计时）。
local function advance_own_move(mgr, fish, now, pos, params, move)
    if move.Name == 'swing' then
        return FishBehaviorKit.advance_head_move(mgr, fish, move, now, pos, params, params.SwingDamage)
    end
    if move.Name == 'charge' then
        advance_charge(mgr, fish, now, pos, params)
    end
    return true
end

--- 突击节拍：到点先选目标起手；没有可命中目标就空转（节拍不消耗），返回 true 结束本帧。
local function start_charge_if_due(mgr, fish, now, pos, params)
    if now < (fish.ChargeAt or math.huge) then return false end
    local target, tp = mgr:choose_target(fish, pos, params)
    if not target then
        if mgr.ai then mgr.ai:custom(fish) end
        return true
    end
    fish.ChargeAt = now + params.ChargeSec
    local started = mgr:start_move(fish, 'charge', pos, target, tp, now,
        params.ChargeWindupSec + params.ChargeDistance / params.ChargeSpeed,
        params.ChargeDistance)
    if not started then return true end
    fish.Move.windup_at = now + params.ChargeWindupSec
    fish.Move.hits = {}
    return true
end

local function step(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    if fish.Move and advance_own_move(mgr, fish, now, pos, params, fish.Move) then return end
    if start_charge_if_due(mgr, fish, now, pos, params) then return end
    FishBehaviorKit.engage_or_chase(mgr, fish, now, pos, params, dt, 'swing', params.SwingCooldownSec, '海象')
end

WalrusBehaviors.walrus = { init = init, step = step }

return WalrusBehaviors
