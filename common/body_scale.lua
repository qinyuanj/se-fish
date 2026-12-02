local GameCfg = require('common.game_cfg')
local Number = require('common.number')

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

function M.interaction_radius(character, baseRadius)
    if not character or not character.GetAttribute then return baseRadius end
    local range = character:GetAttribute('InteractRange')
    if isBadNumber(range) or range <= 0 or cfg().InteractRange <= 0 then return baseRadius end
    return baseRadius * M.sanitize(range / cfg().InteractRange)
end

local function read_attr(character, key)
    local ok, val = pcall(function() -- 引擎 userdata 缺失 GetAttribute 或已销毁时访问抛错
        if type(character.GetAttribute) == 'function' then
            return character:GetAttribute(key)
        end
    end)
    if ok and not isBadNumber(val) and val > 0 then
        return val
    end
    return nil
end

local function read_scale_x(character)
    local ok, sx = pcall(function() -- 引擎 userdata 缺失 Scale 或已销毁时读取抛错
        local scale = character.Scale
        return scale and scale.x or nil
    end)
    if ok and not isBadNumber(sx) and sx > 0 then
        return sx
    end
    return nil
end

--- 安全读取角色当前体型倍率，按 PlayerBodyScale -> InteractRange -> Scale.x -> Base 回退并钳位 [1, 3]。
---@param character any
---@return number
function M.scale_of(character)
    local c = cfg()
    if character == nil then return c.Base end
    local attr_scale = read_attr(character, 'PlayerBodyScale')
    if attr_scale then return M.sanitize(attr_scale) end
    local interact = read_attr(character, 'InteractRange')
    if interact and c.InteractRange > 0 then
        return M.sanitize(interact / c.InteractRange)
    end
    local sx = read_scale_x(character)
    if sx then return M.sanitize(sx) end
    return c.Base
end

--- 优先读 Spoke memos.body_scale 快照，缺失时回退角色属性读取。
---@param memos any
---@param character any
---@return number
function M.read_memo_or_character(memos, character)
    local sig = type(memos) == 'table' and memos.body_scale or nil
    if sig and type(sig.now) == 'function' then
        return M.sanitize(sig:now())
    end
    return M.scale_of(character)
end

local function finite_or_zero(v)
    return isBadNumber(v) and 0 or v
end

--- 按体型倍率缩放三维挂点偏移（保留负号，支持后背等负分量偏移）。
---@param offset any
---@param scale any
---@return { x: number, y: number, z: number }
function M.scale_offset(offset, scale)
    local factor = M.sanitize(scale)
    if offset == nil then
        return { x = 0, y = 0, z = 0 }
    end
    local ok, ox, oy, oz = pcall(function() return offset.x, offset.y, offset.z end) -- 兼容引擎 Vector3 userdata 与普通表，非法对象抛错时退回零向量
    if not ok then
        return { x = 0, y = 0, z = 0 }
    end
    return {
        x = finite_or_zero(ox) * factor,
        y = finite_or_zero(oy) * factor,
        z = finite_or_zero(oz) * factor,
    }
end

--- 按体型倍率等比缩放三维向量（表/userdata）或正标量。
---@param vec any
---@param scale any
---@return { x: number, y: number, z: number }
function M.scale_vec(vec, scale)
    local factor = M.sanitize(scale)
    if not isBadNumber(vec) and vec > 0 then
        local s = vec * factor
        return { x = s, y = s, z = s }
    end
    if vec ~= nil and type(vec) ~= 'number' then
        local ok, vx, vy, vz = pcall(function() return vec.x, vec.y, vec.z end) -- 兼容引擎 Vector3 userdata 与普通表，非法对象抛错时按单位向量缩放
        if ok then
            local x = (not isBadNumber(vx) and vx > 0) and vx or 1
            local y = (not isBadNumber(vy) and vy > 0) and vy or 1
            local z = (not isBadNumber(vz) and vz > 0) and vz or 1
            return { x = x * factor, y = y * factor, z = z * factor }
        end
    end
    return { x = factor, y = factor, z = factor }
end
return M
