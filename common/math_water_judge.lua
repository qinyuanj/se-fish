-- 水圈 CanQuery=true 但没有可命中几何：垂直射线只能命中鱼触发器或地板，不能依赖射线判水。
-- 改用 (x,z) 轴对齐矩形判定，pos.y <= SurfaceY 算入水。配置见 GameCfg.Water.Zones。
local MathWaterJudge = {}

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

local function positive_number(value)
    return type(value) == 'number' and value > 0
end

local function checkZone(index, zone)
    local where = "MathWaterJudge.Build: 第 " .. index .. " 个水区"
    if type(zone) ~= "table" then error(where .. "不是 table") end
    if type(zone.Id) ~= "string" or zone.Id == "" then
        error(where .. "缺 Id（判定结果要能溯源到是哪个水区）")
    end
    local center = zone.Center
    if type(center) ~= "table" or type(center.x) ~= "number" or type(center.z) ~= "number" then
        error(where .. "（" .. zone.Id .. "）的 Center 必须是含数字 x/z 的 table")
    end
    if zone.HalfX ~= nil or zone.HalfZ ~= nil then
        if not positive_number(zone.HalfX) or not positive_number(zone.HalfZ) then
            error(where .. "（" .. zone.Id .. "）的 HalfX/HalfZ 必须同时为正数")
        end
    elseif not positive_number(zone.HalfXZ) then
        error(where .. "（" .. zone.Id .. "）的 HalfXZ 必须是正数")
    end
    if type(zone.SurfaceY) ~= "number" then
        error(where .. "（" .. zone.Id .. "）的 SurfaceY 必须是数字")
    end
    if not finite(center.x) or not finite(center.z) or not finite(zone.SurfaceY)
        or not finite(zone.HalfX or zone.HalfXZ) or not finite(zone.HalfZ or zone.HalfXZ) then
        error(where .. '（' .. zone.Id .. '）的坐标与尺寸必须是有限数字')
    end
end

function MathWaterJudge.in_zone(zone, pos)
    local center = zone.Center
    return math.abs(pos.x - center.x) <= (zone.HalfX or zone.HalfXZ)
        and math.abs(pos.z - center.z) <= (zone.HalfZ or zone.HalfXZ)
        and pos.y <= zone.SurfaceY
end

function MathWaterJudge.hit_zone(zones, pos)
    for i = 1, #zones do
        if MathWaterJudge.in_zone(zones[i], pos) then return zones[i] end
    end
    return nil
end

function MathWaterJudge.build(zones)
    if type(zones) ~= "table" or #zones == 0 then
        error("MathWaterJudge.Build: 水区配置为空")
    end
    local ids = {}
    for i = 1, #zones do
        checkZone(i, zones[i])
        if ids[zones[i].Id] then error('MathWaterJudge.Build: 重复水域 ' .. zones[i].Id) end
        ids[zones[i].Id] = true
    end
    return function(pos) return MathWaterJudge.hit_zone(zones, pos) end
end

function MathWaterJudge.toward(zones, pos)
    local best, bestX, bestZ
    for _, zone in ipairs(zones) do
        local halfX, halfZ = zone.HalfX or zone.HalfXZ, zone.HalfZ or zone.HalfXZ
        local nearX = math.max(zone.Center.x - halfX, math.min(pos.x, zone.Center.x + halfX))
        local nearZ = math.max(zone.Center.z - halfZ, math.min(pos.z, zone.Center.z + halfZ))
        local dx, dz = nearX - pos.x, nearZ - pos.z
        local distance = dx * dx + dz * dz
        if not best or distance < best then best, bestX, bestZ = distance, dx, dz end
    end
    if not best or best < 1e-4 or not bestX or not bestZ then return nil end
    ---@cast best number
    local length = math.sqrt(best)
    return bestX / length, bestZ / length
end

local function axis_ok(actual, expected)
    if not actual then return false end
    for _, axis in ipairs({ 'x', 'y', 'z' }) do
        if not finite(actual[axis]) or not finite(expected[axis])
            or math.abs(actual[axis] - expected[axis]) > 0.1 then
            return false
        end
    end
    return true
end

function MathWaterJudge.inspect_scene(zones, snapshot, zone_snapshot)
    local byName = {}
    for _, entity in ipairs(snapshot) do
        local matches = byName[entity.Name] or {}
        matches[#matches + 1] = entity
        byName[entity.Name] = matches
    end
    local report = { entities_match = true, issues = {}, pending_zones = {}, verification = {
        saved = 'unverified', synced = 'unverified', collision = 'unverified', playtested = 'unverified',
    } }
    local scenes = type(zone_snapshot) == 'table' and (zone_snapshot.Zones or zone_snapshot) or nil
    for _, zone in ipairs(zones) do
        local scene = (scenes and scenes[zone.Id]) or zone.Scene
        if not scene or scene.State ~= 'resolved' then
            report.pending_zones[#report.pending_zones + 1] = zone.Id
        end
        for _, expected in ipairs(scene and scene.Entities or {}) do
            local matches = byName[expected.Name] or {}
            local code = #matches == 0 and 'missing' or (#matches > 1 and 'duplicate' or nil)
            if not code and expected.Position and matches[1] ~= nil and not axis_ok(matches[1].Position, expected.Position) then
                code = 'position'
            end
            if code then
                report.issues[#report.issues + 1] = {
                    ZoneId = zone.Id, zone_name = zone.Name, Name = expected.Name, code = code,
                }
            end
        end
    end
    report.entities_match = #report.issues == 0
    return report
end

return MathWaterJudge
