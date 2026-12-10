-- 逻辑水域几何不变量唯一权威校验辅助（供基线守卫、区域标记契约与导出器单测共用）。
-- 统一玩法水面高度、浮点容差与全图 AABB / 重叠 / 安全落点 / 07 火山岛首领巡航水域口径，
-- 直接复用纯函数 ZoneMarkers.resolve_baked（无全局副作用）。
local GameCfg = require('common.rules.game_cfg')
local ZoneMarkers = require('common.rules.zone_markers')
local MathWaterJudge = require('common.rules.math_water_judge')

local M = {}

M.PLAY_SURFACE_Y = -0.25
M.SURFACE_TOL = 1e-4
M.BOUND_TOL = 1e-4
M.UNIT_VEC_TOL = 1e-4

local function is_finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

local function water_order(name, prefix)
    if type(name) ~= 'string' or name:sub(1, #prefix) ~= prefix then return nil end
    local suffix = name:sub(#prefix + 1)
    if suffix == '' then return 0 end
    return suffix:match('^%d+$') and tonumber(suffix) or nil
end

local function box_inside_bounds(bounds, water)
    return water.Center.x - water.HalfX >= bounds.MinX - M.BOUND_TOL
        and water.Center.x + water.HalfX <= bounds.MaxX + M.BOUND_TOL
        and water.Center.z - water.HalfZ >= bounds.MinZ - M.BOUND_TOL
        and water.Center.z + water.HalfZ <= bounds.MaxZ + M.BOUND_TOL
end

local function boxes_overlap(a, b)
    return math.abs(a.Center.x - b.Center.x) < (a.HalfX + b.HalfX)
        and math.abs(a.Center.z - b.Center.z) < (a.HalfZ + b.HalfZ)
end

function M.clone_water_geometry(src)
    local copy = { schema_version = src.schema_version, zones = {} }
    for index, rows in ipairs(src.zones) do
        local list = {}
        for i, row in ipairs(rows) do
            list[i] = { row[1], row[2], row[3], row[4], row[5], row[6], row[7] }
        end
        copy.zones[index] = list
    end
    return copy
end

--- 校验 ZoneMarkers.resolve_baked 产出的烘焙快照是否满足全部逻辑水域几何不变量。
---@param snapshot table
---@param cfg? table
---@return boolean, table|string
function M.validate_snapshot(snapshot, cfg)
    cfg = cfg or GameCfg
    if type(snapshot) ~= 'table' or snapshot.ready ~= true then
        return false, '区域标记快照未就绪'
    end
    local all_waters = snapshot.Waters
    if type(all_waters) ~= 'table' or #all_waters == 0 then
        return false, '全图逻辑水域为空'
    end

    for index, zone in ipairs(cfg.Zones) do
        local scene = snapshot.Zones and snapshot.Zones[zone.Id]
        if type(scene) ~= 'table' then
            return false, '缺少钓鱼区快照: ' .. tostring(zone.Id)
        end
        local bounds = scene.Boundary
        if type(bounds) ~= 'table'
            or not (is_finite(bounds.MinX) and is_finite(bounds.MaxX)
                and is_finite(bounds.MinZ) and is_finite(bounds.MaxZ))
            or bounds.MinX >= bounds.MaxX or bounds.MinZ >= bounds.MaxZ then
            return false, '区域边界方向非法: ' .. tostring(zone.Id)
        end
        local zone_waters = scene.Waters
        if type(zone_waters) ~= 'table' or #zone_waters == 0 then
            return false, '第 ' .. index .. ' 区逻辑水域为空'
        end
        for _, water in ipairs(zone_waters) do
            local label = water.entity_name or water.Id
            if type(water.Center) ~= 'table'
                or not (is_finite(water.Center.x) and is_finite(water.Center.y) and is_finite(water.Center.z))
                or not (is_finite(water.HalfX) and is_finite(water.HalfZ) and is_finite(water.SurfaceY))
                or water.HalfX <= 0 or water.HalfZ <= 0 then
                return false, '逻辑水域坐标或尺寸非法: ' .. tostring(label)
            end
            if math.abs(water.SurfaceY - M.PLAY_SURFACE_Y) > M.SURFACE_TOL then
                return false, '逻辑水域 SurfaceY 偏离玩法水面高度: ' .. tostring(label)
            end
            if not box_inside_bounds(bounds, water) then
                return false, '逻辑水域越出本区边界: ' .. tostring(label)
            end
            local hit = MathWaterJudge.hit_zone(all_waters, {
                x = water.Center.x, y = water.SurfaceY, z = water.Center.z,
            })
            if not hit or hit.Id ~= water.Id then
                return false, '逻辑水域中心在水面处无法命中自身: ' .. tostring(label)
            end
        end
    end

    local checked = 0
    for i = 1, #all_waters do
        for j = i + 1, #all_waters do
            if boxes_overlap(all_waters[i], all_waters[j]) then
                return false, '逻辑水域重叠: '
                    .. tostring(all_waters[i].entity_name or all_waters[i].Id)
                    .. ' / ' .. tostring(all_waters[j].entity_name or all_waters[j].Id)
            end
            checked = checked + 1
        end
    end

    -- 安全落点不落水须校验全图所有逻辑水域（不仅限本区），防止邻区溢出水域覆盖安全落点。
    for _, zone in ipairs(cfg.Zones) do
        local scene = snapshot.Zones[zone.Id]
        local safe_spot = scene.SafeSpot
        if type(safe_spot) ~= 'table'
            or not (is_finite(safe_spot.x) and is_finite(safe_spot.y) and is_finite(safe_spot.z)) then
            return false, '缺少安全落点: ' .. tostring(zone.Id)
        end
        if MathWaterJudge.hit_zone(all_waters, safe_spot) ~= nil
            or MathWaterJudge.hit_zone(all_waters, { x = safe_spot.x, y = M.PLAY_SURFACE_Y, z = safe_spot.z }) ~= nil then
            return false, '安全落点落入逻辑水域: ' .. tostring(scene.safe_spot_name or zone.Id)
        end
        local dx, dz = MathWaterJudge.toward(scene.Waters, safe_spot)
        if not (is_finite(dx) and is_finite(dz)) then
            return false, '安全落点逃脱寻水方向无效: ' .. tostring(scene.safe_spot_name or zone.Id)
        end
        local norm = math.sqrt(dx * dx + dz * dz)
        if math.abs(norm - 1) > M.UNIT_VEC_TOL then
            return false, '安全落点逃脱寻水方向非单位向量: ' .. tostring(scene.safe_spot_name or zone.Id)
        end
    end

    -- 07 火山岛首领巡航水域绑定校验：必须已绑定且指向 07 区已校验通过的首块逻辑水域。
    local z7 = snapshot.Zones[cfg.Zones[7].Id]
    local cruise_water = z7 and z7.cruise_water or nil
    if type(cruise_water) ~= 'table' or cruise_water ~= z7.Waters[1] then
        return false, '07 火山岛首领巡航水域非法'
    end

    return true, {
        total_waters = #all_waters,
        checked_pairs = checked,
        cruise_water = cruise_water,
    }
end

--- 校验只读场景几何表与独立逻辑水域真源表是否满足全部不变量。
---@param scene_geom table
---@param water_geom table
---@param cfg? table
---@return boolean, table|string
function M.validate_tables(scene_geom, water_geom, cfg)
    cfg = cfg or GameCfg
    local expected_zones = #cfg.Zones
    if type(scene_geom) ~= 'table' or type(scene_geom.zones) ~= 'table' or #scene_geom.zones ~= expected_zones then
        return false, '场景几何表钓鱼区数量必须为 ' .. expected_zones
    end
    if type(water_geom) ~= 'table' or type(water_geom.zones) ~= 'table' or #water_geom.zones ~= expected_zones then
        return false, '逻辑水域几何表钓鱼区数量必须为 ' .. expected_zones
    end

    local seen_names = {}
    for index = 1, expected_zones do
        local rows = water_geom.zones[index]
        if type(rows) ~= 'table' or #rows == 0 then
            return false, '第 ' .. index .. ' 区逻辑水域为空'
        end
        local prefix = 'Z' .. index .. '_Water'
        for _, row in ipairs(rows) do
            local name = row[1]
            if water_order(name, prefix) == nil then
                return false, '逻辑水域命名非法: ' .. tostring(name)
            end
            if seen_names[name] then
                return false, '逻辑水域重名: ' .. name
            end
            seen_names[name] = true
        end
    end

    local ok, snapshot_or_err = pcall(ZoneMarkers.resolve_baked, cfg, scene_geom, water_geom)
    if not ok then
        return false, tostring(snapshot_or_err)
    end
    return M.validate_snapshot(snapshot_or_err, cfg)
end

return M
