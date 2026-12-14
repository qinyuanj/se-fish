-- 鱼类展示缩放、官方占位鱼归一、Calibration 透传与极品特效缩放联动（L5 common.cfg）。
-- 纯表与纯函数，不反向依赖 fish_custom_assets；由 fish_custom_assets 装配并统一对外导出。

---@class ContextVisualResult
---@field mesh string
---@field sx number
---@field sy number
---@field sz number
---@field is_custom boolean
---@field yaw_offset number
---@field color? number[]

local M = {}

local function is_finite(v)
    return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

local function is_pos(v)
    return is_finite(v) and v > 0
end

local function clamp_scale(v, max_scale)
    return (not is_pos(v) or v > max_scale) and max_scale or v
end

local function species_body_factor(species)
    local weight = species and species.BaseWeight
    if not is_pos(weight) or weight <= 10 then return 1 end
    return 1 + math.log(weight / 10, 10) * 0.22
end

local function mild_mult_factor(mult)
    return is_pos(mult) and (1 + (mult - 1) * 0.4) or 1
end

local function make_visual(mesh, sx, sy, sz, is_custom, yaw_offset, color)
    return {
        mesh = mesh, sx = sx, sy = sy, sz = sz,
        is_custom = is_custom, yaw_offset = yaw_offset, color = color,
    }
end

-- 活体与展示静态体统一缩放真源（醒目大件档；物种条目可按需覆盖）
M.Scale = {
    LiveScale = 2.0, LiveEliteScale = 2.4, LiveBossScale = 2.8, LiveMaxScale = 3.5,
    HeldScale = 1.60, HeldMaxScale = 2.80,
    GroundScale = 1.10, GroundMaxScale = 2.60,
    GrillScale = 1.10, GrillMaxScale = 2.60,
    PreviewScale = 1.60, PreviewMaxScale = 2.70,
}

-- 实测官方占位鱼网格归一基线（7000546 长轴 5.19m、7000552 长轴 2.60m、50227 s9_翼龙翼展偏大）
M.OfficialFishScale = {
    ['official://mesh/7000546'] = 0.30,
    ['official://mesh/7000552'] = 0.55,
    ['official://mesh/50227'] = 0.20,
}

local CONTEXT_SCALE = {
    held = { field = 'HeldScale', max_key = 'HeldMaxScale', fallback = 0.70 },
    ground = { field = 'GroundScale', max_key = 'GroundMaxScale', fallback = 0.70 },
    grill = { field = 'GrillScale', max_key = 'GrillMaxScale', fallback = 1.00 },
    preview = { field = 'PreviewScale', max_key = 'PreviewMaxScale', fallback = 1.50 },
}

local DEFAULT_FALLBACK_MESH = 'official://mesh/7000571'
local PRIME_VFX_MIN_SCALE, PRIME_VFX_MAX_SCALE = 0.35, 3.5

--- 将物种条目 Calibration.Scale（数字或 {x,y,z}）叠乘到三轴缩放，缺省原样返回。
---@param entry table?
---@param sx number
---@param sy number
---@param sz number
---@return number, number, number
function M.apply_calibration_scale(entry, sx, sy, sz)
    local cal = entry and entry.Calibration and entry.Calibration.Scale
    if type(cal) == 'table' then
        return sx * (is_pos(cal.x) and cal.x or 1),
            sy * (is_pos(cal.y) and cal.y or 1),
            sz * (is_pos(cal.z) and cal.z or 1)
    end
    if type(cal) == 'number' and is_pos(cal) then return sx * cal, sy * cal, sz * cal end
    return sx, sy, sz
end

--- 读取物种条目 Calibration.YawOffset（角度），缺省或非法返回 0。
---@param entry table?
---@return number
function M.calibration_yaw(entry)
    local yaw = tonumber(entry and entry.Calibration and entry.Calibration.YawOffset)
    return (type(yaw) == 'number' and is_finite(yaw)) and yaw or 0
end

--- 创建绑定到宿主资产解析器的展示缩放函数集，供 fish_custom_assets 静态重导出。
---@param host table
function M.bind(host)
    ---@param species_or_mesh string|number|table|nil
    ---@return number
    local function official_mesh_scale(species_or_mesh)
        if species_or_mesh == nil then return 1 end
        local mesh = host.resolve_mesh(species_or_mesh)
        return (mesh and M.OfficialFishScale[mesh]) or 1
    end

    local function compute_scaled(entry, species, mesh_key, mult, scale_field, default_scale, max_scale)
        local raw_base = entry and entry[scale_field] or nil
        local base = is_pos(raw_base) and raw_base or default_scale
        local official = entry == nil and official_mesh_scale(mesh_key) or 1
        local factor = base * mild_mult_factor(mult) * species_body_factor(species) * official
        local clamped = clamp_scale(factor, entry == nil and (max_scale * official) or max_scale)
        return M.apply_calibration_scale(entry, clamped, clamped, clamped)
    end

    ---@param entry table?
    ---@param species table?
    ---@param mult number?
    ---@param scale_field 'HeldScale'|'GroundScale'|'GrillScale'|'PreviewScale'
    ---@param default_scale number
    ---@param max_scale number
    ---@return number, number, number
    local function resolve_display_scale(entry, species, mult, scale_field, default_scale, max_scale)
        return compute_scaled(entry, species, species, mult, scale_field, default_scale, max_scale)
    end

    ---@param item_id string?
    ---@param species table?
    ---@param item_def table?
    ---@param context 'held'|'ground'|'grill'|'preview'
    ---@param mult number?
    ---@return ContextVisualResult
    local function resolve_context_visual(item_id, species, item_def, context, mult)
        local ctx = CONTEXT_SCALE[context] or CONTEXT_SCALE.ground
        local default_scale, max_scale = M.Scale[ctx.field], M.Scale[ctx.max_key]
        local entry = host.get_species_asset(species or item_id)
        if entry then
            local sx, sy, sz = resolve_display_scale(entry, species, mult, ctx.field, default_scale, max_scale)
            return make_visual(entry.Mesh, sx, sy, sz, true, M.calibration_yaw(entry), nil)
        end
        local visual = type(item_def) == 'table' and item_def.Visual or nil
        if type(species) == 'table' then
            local mesh = host.resolve_mesh(species) or (visual and visual.Mesh) or DEFAULT_FALLBACK_MESH
            local sx, sy, sz = resolve_display_scale(nil, species, mult, ctx.field, default_scale, max_scale)
            local is_custom = host.is_custom_mesh(mesh)
            return make_visual(mesh, sx, sy, sz, is_custom, 0, (not is_custom) and species.VisualColor or nil)
        end
        local mesh = (visual and visual.Mesh) or DEFAULT_FALLBACK_MESH
        local vs = visual and visual.Scale
        local sx, sy, sz = ctx.fallback, ctx.fallback, ctx.fallback
        if type(vs) == 'table' and is_pos(vs.x) and is_pos(vs.y) and is_pos(vs.z) then
            sx, sy, sz = vs.x, vs.y, vs.z
        elseif type(vs) == 'number' and is_pos(vs) then
            sx, sy, sz = vs, vs, vs
        end
        local is_custom = host.is_custom_mesh(mesh)
        return make_visual(mesh, sx, sy, sz, is_custom, 0,
            (not is_custom and type(item_def) == 'table') and item_def.IconColor or nil)
    end

    ---@param species_or_id table|string|nil
    ---@param mult? number
    ---@return number, number, number
    local function resolve_live_scale(species_or_id, mult)
        local species = type(species_or_id) == 'table' and species_or_id or nil
        local entry = host.get_species_asset(species_or_id)
        local tier = species and species.Tier or nil
        local default_scale = tier == 'boss' and M.Scale.LiveBossScale
            or (tier == 'elite' and M.Scale.LiveEliteScale or M.Scale.LiveScale)
        return compute_scaled(entry, species, species_or_id, mult, 'LiveScale', default_scale, M.Scale.LiveMaxScale)
    end

    ---@param context 'live'|'ground'
    ---@param sx number?
    ---@param sy number?
    ---@param sz number?
    ---@return number
    local function resolve_prime_vfx_scale(context, sx, sy, sz)
        local is_ground = context == 'ground'
        local base_vfx = is_ground and host.PrimeVfx.GroundScale or host.PrimeVfx.LiveScale
        local ref = is_ground and M.Scale.GroundScale or 1
        local ax, ay, az = is_pos(sx) and sx or ref, is_pos(sy) and sy or ref, is_pos(sz) and sz or ref
        local scaled = base_vfx * (((ax + ay + az) / 3) / ref)
        return math.max(PRIME_VFX_MIN_SCALE, math.min(PRIME_VFX_MAX_SCALE, scaled))
    end

    ---@param name string
    ---@param position any
    ---@param scale? number
    ---@return { Name: string, Position: any, EffectId: string, Duration: number, ForceLoop: boolean, Scale: { x: number, y: number, z: number } }
    local function build_prime_vfx_props(name, position, scale)
        local s = (type(scale) == 'number' and is_pos(scale)) and scale or host.PrimeVfx.LiveScale
        local vfx = host.PrimeVfx
        return {
            Name = name, Position = position, EffectId = vfx.EffectId,
            Duration = vfx.Duration, ForceLoop = vfx.ForceLoop,
            Scale = { x = s, y = s, z = s },
        }
    end

    return {
        official_mesh_scale = official_mesh_scale,
        resolve_display_scale = resolve_display_scale,
        resolve_context_visual = resolve_context_visual,
        resolve_live_scale = resolve_live_scale,
        resolve_prime_vfx_scale = resolve_prime_vfx_scale,
        build_prime_vfx_props = build_prime_vfx_props,
    }
end

return M
