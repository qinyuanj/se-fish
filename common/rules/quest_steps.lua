local QuestSteps = {}

function QuestSteps.new()
    return { step = 1, count = 0, seen = {} }
end

-- 合法整数判定：步数与计数都必须是整数
local function is_whole(value)
    return type(value) == 'number' and value == math.floor(value)
end

-- 该步所需次数（配置缺 Need 时按 1）
local function step_need(steps, step)
    local row = steps[step]
    if row == nil then return 1 end
    return row.Need or 1
end

-- 存档步数是否落在可恢复区间 [1, #steps + 1]
local function valid_step(steps, step)
    return is_whole(step) and step >= 1 and step <= #steps + 1
end

-- 存档计数是否合法：非负整数且未达当前步所需次数
local function valid_count(steps, step, count)
    if not is_whole(count) or count < 0 then return false end
    return count < step_need(steps, step)
end

-- 已结算事件记录：只认字符串 id 且值为 true 的条目
local function is_seen_entry(id, seen)
    return type(id) == 'string' and seen == true
end

-- 还原去重表；非表或脏条目一律丢掉
local function restore_seen(saved)
    local state = {}
    local source = saved.seen
    if type(source) ~= 'table' then return state end
    for id, seen in pairs(source) do
        if is_seen_entry(id, seen) then state[id] = true end
    end
    return state
end

function QuestSteps.restore(steps, saved)
    if type(saved) ~= 'table' then return QuestSteps.new() end
    local step, count = saved.step, saved.count
    if not valid_step(steps, step) or not valid_count(steps, step, count) then
        return QuestSteps.new()
    end
    return { step = step, count = count, seen = restore_seen(saved) }
end

function QuestSteps.done(steps, state)
    return state.step > #steps
end

-- 可选字段约束：配置缺省（假值）表示不限，配置了就要求相等
local function option_matches(expected, actual)
    if not expected then return true end
    return expected == actual
end

-- 事实是否命中该步：Kind 必配，ItemId / Category 仅在配置时约束
local function matches_step(current, fact)
    return current.Kind == fact.kind
        and option_matches(current.ItemId, fact.itemId)
        and option_matches(current.Category, fact.category)
end

-- 单条事实推进的计数（缺省或非法按 1）
local function fact_units(fact)
    return math.max(1, math.floor(tonumber(fact.count) or 1))
end

-- 累加计数，满即前进到下一步并清零；返回该步是否完成
local function advance_step(state, current, units)
    state.count = state.count + units
    if state.count < (current.Need or 1) then return false end
    state.step = state.step + 1
    state.count = 0
    return true
end

function QuestSteps.apply(steps, state, fact)
    local eventId = fact.eventId
    if eventId == nil or state.seen[eventId] then return false end
    local current = steps[state.step]
    if not current or not matches_step(current, fact) then return false end
    state.seen[eventId] = true
    return true, advance_step(state, current, fact_units(fact))
end

function QuestSteps.text(steps, state, title, doneText)
    local current = steps[state.step]
    if not current then return doneText end
    local text = string.format('%s %d/%d：%s', title, state.step, #steps, current.Text)
    if (current.Need or 1) > 1 then
        text = text .. string.format('（%d/%d）', state.count, current.Need)
    end
    return text
end

return QuestSteps
