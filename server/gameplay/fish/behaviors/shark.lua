local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')

local SharkBehaviors = {}

---起跳窗口到了（未配 JumpAt 的鱼永不起跳）
local function jump_due(fish, now)
    return now >= (fish.JumpAt or math.huge)
end

---招式段推进：起跳段与扫头段各自收口，返回本帧是否已被招式处理
local function advance_move(mgr, fish, now, pos, params)
    local move = fish.Move
    if not move then return false end
    if move.Name == 'jump' then
        mgr:advance_jump(fish, now, pos, params)
        return true
    end
    return FishBehaviorKit.advance_head_move(mgr, fish, move, now, pos, params, params.SweepDamage)
end

---翻滚接触的判定基准：AI 接管时用出生点，否则沿用调用方给的 pos
local function roll_origin(mgr, fish, pos)
    return (mgr.ai and fish.roll_from) or pos
end

---鱼没挪窝就不结算接触
local function unmoved(actual, origin)
    return actual.x == origin.x and actual.z == origin.z
end

---读实际位置与判定基准；任一缺失或没挪窝返回 nil
local function read_roll_origin(mgr, fish, pos)
    local actual = FishBehaviorKit.read_position(fish.carrier.body)
    if not actual then return nil end
    local origin = roll_origin(mgr, fish, pos)
    if not origin then return nil end
    if unmoved(actual, origin) then return nil end
    return actual, origin
end

---单个玩家的翻滚接触（同秒槽内每名玩家至多一次）
local function roll_hit(mgr, fish, player, actual, origin, params)
    local valid, cp = mgr:is_target_valid(player, actual, params)
    if not valid or fish.roll_hits[player] then return end
    if FishBehaviorKit.segment_distance_sq(cp.x, cp.z, origin.x, origin.z, actual.x, actual.z) > params.BiteRange ^ 2 then
        return
    end
    fish.roll_hits[player] = true
    mgr:hit(fish, player, params.RollDamage, 'roll')
end

---翻滚接触结算：每整秒换一个槽，槽内每名玩家只吃一次
local function settle_roll(mgr, fish, now, actual, origin, params)
    local slot = math.floor(now)
    if fish.roll_slot ~= slot then fish.roll_slot, fish.roll_hits = slot, {} end
    for _, player in ipairs(mgr:players()) do
        roll_hit(mgr, fish, player, actual, origin, params)
    end
end

local function step(mgr, fish, now, pos, params)
    local dt = FishBehaviorKit.begin_combat_frame(fish, now)
    if advance_move(mgr, fish, now, pos, params) then return end
    if jump_due(fish, now) then
        mgr:start_jump(fish, now, pos, params)
        return
    end
    if not FishBehaviorKit.engage_or_chase(mgr, fish, now, pos, params, dt,
        'sweep', params.SweepCooldownSec, '三头鲨', true) then
        return
    end
    local actual, origin = read_roll_origin(mgr, fish, pos)
    if not actual then return end
    settle_roll(mgr, fish, now, actual, origin, params)
end

SharkBehaviors.shark = { init = FishBehaviorKit.init_jump_cycle, step = step }

return SharkBehaviors
