local GameCfg = require('common.rules.game_cfg')

local LotteryDraw = {}

local function rngOf(rng)
    return type(rng) == 'function' and rng or math.random
end

local function patterns()
    return GameCfg.Lottery.Patterns
end

-- 抽到的数必须是整值：抽签与选武器共用这一条判定。
local function is_whole_number(value)
    return type(value) == 'number' and value == math.floor(value)
end

function LotteryDraw.roll_axis(rng)
    local list = patterns()
    local total = 0
    for _, pattern in ipairs(list) do total = total + pattern.weight end
    local roll = rngOf(rng)(total)
    if type(roll) ~= 'number' or roll ~= math.floor(roll) or roll < 1 or roll > total then return nil end
    local cursor = 0
    for _, pattern in ipairs(list) do
        cursor = cursor + pattern.weight
        if roll <= cursor then return pattern.number end
    end
    return nil
end

function LotteryDraw.roll_axes(rng)
    local source = rngOf(rng)
    local axes = {}
    for axis = 1, 3 do
        local number = LotteryDraw.roll_axis(source)
        if not number then return nil end
        axes[axis] = number
    end
    return axes
end

-- 后两条轴是否有缺失：任意一条没抽到就按未中奖处理。
local function tail_missing(b, c)
    return b == nil or c == nil
end

function LotteryDraw.evaluate(axes)
    if type(axes) ~= 'table' then return { outcome = 'none' } end
    local a, b, c = axes[1], axes[2], axes[3]
    if a == nil or tail_missing(b, c) then return { outcome = 'none' } end
    if a == b and b == c then return { outcome = 'triple', pattern = a } end
    if a == b then return { outcome = 'pair', pattern = a } end
    if b == c then return { outcome = 'pair', pattern = b } end
    if a == c then return { outcome = 'pair', pattern = a } end
    return { outcome = 'none' }
end

function LotteryDraw.choose_weapon(pattern, rng)
    local reward = type(pattern) == 'table' and pattern.tripleReward
    if type(reward) ~= 'table' or reward.kind ~= 'weaponChoice' then return nil end
    local keys = reward.itemKeys
    if type(keys) ~= 'table' or #keys < 1 then return nil end
    local pick = rngOf(rng)(#keys)
    if not is_whole_number(pick) or pick < 1 or pick > #keys then return nil end
    return keys[pick]
end

return LotteryDraw
