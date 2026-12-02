-- 鱼类展示缩放、官方占位鱼归一、Calibration 透传与极品特效缩放联动（L6 common.cfg）。
-- 纯表与纯函数，不依赖高层模块，也不反向依赖 fish_custom_assets；由 fish_custom_assets 装配并统一对外导出。

---@class ContextVisualResult
---@field mesh string
---@field sx number
---@field sy number
---@field sz number
---@field is_custom boolean
---@field yaw_offset number
---@field color? number[]

local M = {}

local function is_finite(value)
    return type(value) == 'number' and value == value
        and value ~= math.huge and value ~= -math.huge
end

local function is_positive_finite(value)
    return is_finite(value) and value > 0
end

local function clamp_scale(value, max_scale)
    if not is_positive_finite(value) then return max_scale end
    if value > max_scale then return max_scale end
    return value
end

local function species_body_factor(species)
    local weight = species and species.BaseWeight
    if not is_positive_finite(weight) or weight <= 10 then return 1 end
    return 1 + math.log(weight / 10, 10) * 0.22
end

local function mild_mult_factor(mult)
    if not is_positive_finite(mult) then return 1 end
    return 1 + (mult - 1) * 0.4
end

-- 展示静态体四上下文缩放真源（物种条目可按需覆盖）
M.Scale = {
    HeldScale = 0.75,
    HeldMaxScale = 1.25,
    GroundScale = 0.45,
    GroundMaxScale = 1.15,
    GrillScale = 0.45,
    GrillMaxScale = 1.15,
    PreviewScale = 0.75,
    PreviewMaxScale = 1.20,
}

-- 实测官方占位鱼网格归一基线（7000546 长轴 5.19m、7000552 长轴 2.60m、50227 s9_翼龙翼展偏大）
M.OfficialFishScale = {
    ['official://mesh/7000546'] = 0.30,
    ['official://mesh/7000552'] = 0.55,
    ['official://mesh/50227'] = 0.20,
}

local CONTEXT_SCALE = {
    held = { field = 'HeldScale', default_key = 'HeldScale', max_key = 'HeldMaxScale', fallback = 0.3 },
    ground = { field = 'GroundScale', default_key = 'GroundScale', max_key = 'GroundMaxScale', fallback = 0.3 },
    grill = { field = 'GrillScale', default_key = 'GrillScale', max_key = 'GrillMaxScale', fallback = 0.45 },
    preview = { field = 'PreviewScale', default_key = 'PreviewScale', max_key = 'PreviewMaxScale', fallback = 0.75 },
}

local DEFAULT_FALLBACK_MESH = 'official://mesh/7000571'
local PRIME_VFX_MIN_SCALE = 0.35
local PRIME_VFX_MAX_SCALE = 2.5

--- 将物种条目 Calibration.Scale（数字或 {x,y,z}）叠乘到三轴缩放，缺省原样返回。
---@param entry table?
---@param sx number
---@param sy number
---@param sz number
---@return number, number, number
function M.apply_calibration_scale(entry, sx, sy, sz)
    local cal = entry and entry.Calibration and entry.Calibration.Scale
    if type(cal) == 'table' then
        local cx = is_positive_finite(cal.x) and cal.x or 1
        local cy = is_positive_finite(cal.y) and cal.y or 1
        local cz = is_positive_finite(cal.z) and cal.z or 1
        return sx * cx, sy * cy, sz * cz
    end
    if type(cal) == 'number' and is_positive_finite(cal) then
        return sx * cal, sy * cal, sz * cal
    end
    return sx, sy, sz
end

--- 读取物种条目 Calibration.YawOffset（角度），缺省或非法返回 0。
---@param entry table?
---@return number
function M.calibration_yaw(entry)
    local raw = entry and entry.Calibration and entry.Calibration.YawOffset
    local yaw = tonumber(raw)
    return (type(yaw) == 'number' and is_finite(yaw)) and yaw or 0
end

--- 创建绑定到宿主资产解析器的展示缩放函数集，供 fish_custom_assets 静态重导出。
---@param host table
function M.bind(host)
    --- 按物种表或网格 URI 取官方占位鱼归一缩放基线，未命中返回 1。
    ---@param species_or_mesh string|number|table|nil
    ---@return number
    local function official_mesh_scale(species_or_mesh)
        if species_or_mesh == nil then return 1 end
        local mesh = host.resolve_mesh(species_or_mesh)
        return (mesh and M.OfficialFishScale[mesh]) or 1
    end

    --- 计算手持 / 地面 / 烧烤架 / 预览等展示静态体的三轴缩放（返回 sx, sy, sz）。
    ---@param entry table?
    ---@param species table?
    ---@param mult number?
    ---@param scale_field 'HeldScale'|'GroundScale'|'GrillScale'|'PreviewScale'
    ---@param default_scale number
    ---@param max_scale number
    ---@return number, number, number
    local function resolve_display_scale(entry, species, mult, scale_field, default_scale, max_scale)
        local raw_base = entry and entry[scale_field] or nil
        local base = is_positive_finite(raw_base) and raw_base or default_scale
        local official = entry == nil and official_mesh_scale(species) or 1
        local factor = base * mild_mult_factor(mult) * species_body_factor(species) * official
        local effective_max = entry == nil and (max_scale * official) or max_scale
        local clamped = clamp_scale(factor, effective_max)
        return M.apply_calibration_scale(entry, clamped, clamped, clamped)
    end

    --- 统一解析展示上下文视觉（支持自定义整鱼、官方占位整鱼与非整鱼物品）。
    ---@param item_id string?
    ---@param species table?
    ---@param item_def table?
    ---@param context 'held'|'ground'|'grill'|'preview'
    ---@param mult number?
    ---@return ContextVisualResult
    local function resolve_context_visual(item_id, species, item_def, context, mult)
        local ctx = CONTEXT_SCALE[context] or CONTEXT_SCALE.ground
        local default_scale = M.Scale[ctx.default_key]
        local max_scale = M.Scale[ctx.max_key]
        local entry = host.get_species_asset(species or item_id)
        if entry then
            local sx, sy, sz = resolve_display_scale(entry, species, mult, ctx.field, default_scale, max_scale)
            return {
                mesh = entry.Mesh,
                sx = sx,
                sy = sy,
                sz = sz,
                is_custom = true,
                yaw_offset = M.calibration_yaw(entry),
                color = nil,
            }
        end
        local visual = type(item_def) == 'table' and item_def.Visual or nil
        if type(species) == 'table' then
            local mesh = host.resolve_mesh(species) or (visual and visual.Mesh) or DEFAULT_FALLBACK_MESH
            local sx, sy, sz = resolve_display_scale(nil, species, mult, ctx.field, default_scale, max_scale)
            local is_custom = host.is_custom_mesh(mesh)
            return {
                mesh = mesh,
                sx = sx,
                sy = sy,
                sz = sz,
                is_custom = is_custom,
                yaw_offset = 0,
                color = (not is_custom) and species.VisualColor or nil,
            }
        end
        local mesh = (visual and visual.Mesh) or DEFAULT_FALLBACK_MESH
        local vs = visual and visual.Scale
        local sx, sy, sz
        if type(vs) == 'table' and is_positive_finite(vs.x) and is_positive_finite(vs.y) and is_positive_finite(vs.z) then
            sx, sy, sz = vs.x, vs.y, vs.z
        elseif type(vs) == 'number' and is_positive_finite(vs) then
            sx, sy, sz = vs, vs, vs
        else
            sx, sy, sz = ctx.fallback, ctx.fallback, ctx.fallback
        end
        local is_custom = host.is_custom_mesh(mesh)
        return {
            mesh = mesh,
            sx = sx,
            sy = sy,
            sz = sz,
            is_custom = is_custom,
            yaw_offset = 0,
            color = (not is_custom and type(item_def) == 'table') and item_def.IconColor or nil,
        }
    end

    --- 根据载体当前缩放联动计算极品金色特效缩放，钳位在 [0.35, 2.5]。
    ---@param context 'live'|'ground'
    ---@param sx number?
    ---@param sy number?
    ---@param sz number?
    ---@return number
    local function resolve_prime_vfx_scale(context, sx, sy, sz)
        local is_ground = context == 'ground'
        local base_vfx = is_ground and host.PrimeVfx.GroundScale or host.PrimeVfx.LiveScale
        local ref_carrier = is_ground and M.Scale.GroundScale or 1
        local ax = is_positive_finite(sx) and sx or ref_carrier
        local ay = is_positive_finite(sy) and sy or ref_carrier
        local az = is_positive_finite(sz) and sz or ref_carrier
        local ratio = ((ax + ay + az) / 3) / ref_carrier
        local scaled = base_vfx * ratio
        if scaled < PRIME_VFX_MIN_SCALE then return PRIME_VFX_MIN_SCALE end
        if scaled > PRIME_VFX_MAX_SCALE then return PRIME_VFX_MAX_SCALE end
        return scaled
    end

    --- 构造极品金色 EffectUnit 的纯数据参数表（调用方负责把 Scale 包装为 Vector3）。
    ---@param name string
    ---@param position any
    ---@param scale? number
    ---@return { Name: string, Position: any, EffectId: string, Duration: number, ForceLoop: boolean, Scale: { x: number, y: number, z: number } }
    local function build_prime_vfx_props(name, position, scale)
        local s = (type(scale) == 'number' and is_positive_finite(scale)) and scale or host.PrimeVfx.LiveScale
        return {
            Name = name,
            Position = position,
            EffectId = host.PrimeVfx.EffectId,
            Duration = host.PrimeVfx.Duration,
            ForceLoop = host.PrimeVfx.ForceLoop,
            Scale = { x = s, y = s, z = s },
        }
    end

    return {
        official_mesh_scale = official_mesh_scale,
        resolve_display_scale = resolve_display_scale,
        resolve_context_visual = resolve_context_visual,
        resolve_prime_vfx_scale = resolve_prime_vfx_scale,
        build_prime_vfx_props = build_prime_vfx_props,
    }
end

return M
