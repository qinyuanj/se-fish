local GameCfg = require('common.rules.game_cfg')
local Number = require('common.rules.number')

local M = {}

local function cfg()
    return GameCfg.Ability.BodyScale
end

local function isBadNumber(v)
    return not Number.is_finite_number(v)
end

local function potionCount(potions, maxPotions)
    if isBadNumber(potions) or potions < 0 then return 0 end
    local whole = math.floor(potions)
    if whole > maxPotions then return maxPotions end
    return whole
end

---@param potions any 变大药水个数（非法值按 0 处理）
---@return table { Scale, Health, Potions, Capped, MaxScale, MaxHealth }
function M.plan(potions)
    local c = cfg()
    local stepsByScale = math.floor((c.Max - c.Base) / c.Step + 1e-9)
    local maxPotions = math.min(c.MaxPotions, stepsByScale)
    local count = potionCount(potions, maxPotions)
    local scale = c.Base + c.Step * count
    if scale > c.Max then scale = c.Max end
    local health = c.HealthBase + c.HealthBase * c.HealthStepPercent / 100 * count
    if health > c.HealthMax then health = c.HealthMax end
    return {
        Scale = scale, Health = health, potions = count,
        capped = count >= maxPotions,
        max_scale = c.Max, MaxHealth = c.HealthMax,
    }
end

---@param scale any
---@return number
function M.sanitize(scale)
    local c = cfg()
    if isBadNumber(scale) or scale <= 0 then return c.Base end
    if scale < c.Base then return c.Base end
    if scale > c.Max then return c.Max end
    return scale
end

local function positiveOrZero(v)
    if isBadNumber(v) or v < 0 then return 0 end
    return v
end

---@param base? table { CapsuleHeight, CameraDistance, InteractRange, SocketOffset={x,y,z} }
---@return table { Scale, CapsuleHeight, CameraDistance, InteractRange, SocketOffset? }
function M.derive(scale, base)
    local c = cfg()
    base = base or c
    local factor = M.sanitize(scale)
    local derived = {
        Scale = factor,
        CapsuleHeight = positiveOrZero(base.CapsuleHeight) * factor,
        CameraDistance = positiveOrZero(base.CameraDistance) * factor,
        InteractRange = positiveOrZero(base.InteractRange) * factor,
    }
    local offset = base.SocketOffset
    if type(offset) == 'table' then
        derived.SocketOffset = {
            x = positiveOrZero(offset.x) * factor,
            y = positiveOrZero(offset.y) * factor,
            z = positiveOrZero(offset.z) * factor,
        }
    end
    return derived
end

---@param interact_range any
---@param base_radius number
---@return number
function M.interaction_radius_from_range(interact_range, base_radius)
    local base_range = cfg().InteractRange
    if isBadNumber(interact_range) or interact_range <= 0 or isBadNumber(base_range) or base_range <= 0 then
        return base_radius
    end
    return base_radius * M.sanitize(interact_range / base_range)
end

--- 根据交互半径或模型 X 轴缩放解析体型倍率，按 InteractRange -> Scale.x -> Base 回退并钳位 [Base, Max]。
---@param interact_range any
---@param scale_x any
---@return number
function M.resolve_scale(interact_range, scale_x)
    local c = cfg()
    if not isBadNumber(interact_range) and interact_range > 0 and c.InteractRange > 0 then
        return M.sanitize(interact_range / c.InteractRange)
    end
    if not isBadNumber(scale_x) and scale_x > 0 then
        return M.sanitize(scale_x)
    end
    return c.Base
end

local function finite_or_zero(v)
    return isBadNumber(v) and 0 or v
end

--- 按体型倍率缩放三维挂点偏移（仅接受 {x,y,z} 纯表或 nil，保留负号）。
---@param offset? { x?: number, y?: number, z?: number }
---@param scale any
---@return { x: number, y: number, z: number }
function M.scale_offset(offset, scale)
    local factor = M.sanitize(scale)
    if type(offset) ~= 'table' then
        return { x = 0, y = 0, z = 0 }
    end
    return {
        x = finite_or_zero(offset.x) * factor,
        y = finite_or_zero(offset.y) * factor,
        z = finite_or_zero(offset.z) * factor,
    }
end

--- 按体型倍率等比缩放三维向量（仅接受 {x,y,z} 纯表或正标量）。
---@param vec? number|{ x?: number, y?: number, z?: number }
---@param scale any
---@return { x: number, y: number, z: number }
function M.scale_vec(vec, scale)
    local factor = M.sanitize(scale)
    if type(vec) == 'number' and not isBadNumber(vec) and vec > 0 then
        local s = vec * factor
        return { x = s, y = s, z = s }
    end
    if type(vec) == 'table' then
        local x = (not isBadNumber(vec.x) and vec.x > 0) and vec.x or 1
        local y = (not isBadNumber(vec.y) and vec.y > 0) and vec.y or 1
        local z = (not isBadNumber(vec.z) and vec.z > 0) and vec.z or 1
        return { x = x * factor, y = y * factor, z = z * factor }
    end
    return { x = factor, y = factor, z = factor }
end
return M
