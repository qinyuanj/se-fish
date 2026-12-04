local GameCfg = require('common.rules.game_cfg')

local LotteryEligibility = {}

LotteryEligibility.premium_type = '极品食物'

-- 条目结构：必须是带字符串 itemId 的表。
local function entry_shape_ok(entry)
    if type(entry) ~= 'table' then return false end
    return type(entry.itemId) == 'string'
end

-- 件数：缺省或恰好 1 件。
local function count_ok(count)
    return count == nil or count == 1
end

-- 倍率是有限的数字（不含 NaN）。
local function mult_finite(mult)
    return type(mult) == 'number' and mult == mult
end

-- 倍率：缺省或 [1, 2] 内的有限数。
local function mult_ok(mult)
    if mult == nil then return true end
    return mult_finite(mult) and mult >= 1 and mult <= 2
end

-- 顶层 cooked 值：缺省或正有限数，非数字与越界值都视为损坏。
local function cooked_number(value)
    if value == nil then return true end
    return type(value) == 'number' and value == value and value > 0 and value < math.huge
end

-- 快照 saved 里的 cooked 标记：返回标记与是否合法（非表或非布尔标记算损坏）。
local function saved_flag(saved)
    if saved == nil then return nil, true end
    if type(saved) ~= 'table' then return nil, false end
    local flag = saved[GameCfg.Items.CookedFlag]
    if flag ~= nil and type(flag) ~= 'boolean' then return nil, false end
    return flag, true
end

local function cookedState(entry)
    if not cooked_number(entry.cooked) then return nil end
    local flag, ok = saved_flag(entry.saved)
    if not ok then return nil end
    return entry.cooked ~= nil or flag == true
end

-- 物品表判定：未知 / 非极品 / 已烤 各给一个原因，全部通过返回 nil。
local function item_reject_reason(itemId, cooked)
    local definition = GameCfg.Items.Definitions[itemId]
    if not definition then return 'bad-item' end
    if definition.Type ~= LotteryEligibility.premium_type then return 'not-premium' end
    if cooked then return 'cooked' end
    return nil
end

function LotteryEligibility.check(entry)
    if not entry_shape_ok(entry) then return false, 'malformed' end
    if not count_ok(entry.count) then return false, 'malformed' end
    if not mult_ok(entry.mult) then return false, 'malformed' end
    local cooked = cookedState(entry)
    if cooked == nil then return false, 'malformed' end
    local reason = item_reject_reason(entry.itemId, cooked)
    if reason then return false, reason end
    return true
end

return LotteryEligibility
