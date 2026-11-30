local DamageNotice = {}

-- 有效数值：类型正确、非 NaN、非正负无穷（拆分前 from_health 的六个 or 条件）。
local function validNumber(value)
    return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

-- 展示高度：非数字、非正数、非有限数一律当作没有高度。
local function validHeight(height)
    if type(height) == 'number' and height > 0 and height < math.huge then return height end
    return nil
end

function DamageNotice.publish(payload)
    require('common.re_util'):get_re('DamageNotice'):FireAllClients(payload)
end

function DamageNotice.from_health(target_id, previous, current, position, critical, target_type, height)
    if not validNumber(previous) or not validNumber(current)
        or type(target_id) ~= 'number' or not position then return nil end
    local amount = math.max(0, previous) - math.max(0, current)
    if amount <= 0 then return nil end
    return {
        target_type = target_type or 'fish', target_id = target_id, amount = amount,
        position = { x = position.x, y = position.y, z = position.z },
        height = validHeight(height),
        critical = critical == true,
    }
end

return DamageNotice
