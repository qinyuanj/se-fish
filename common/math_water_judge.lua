-- 水圈 CanQuery=true 但没有可命中几何：垂直射线只能命中鱼触发器或地板，不能依赖射线判水。
-- 改用 (x,z) 轴对齐矩形判定，pos.y <= SurfaceY 算入水；300 次调用 0.12 ms，射线方案 6.21 ms。
-- 配置见 GameCfg.Water.Zones。HalfXZ 直接写运行时该水区的半边尺寸：运行时读到的 Size 已含
-- Scale，配置时再乘缩放会翻倍（#12 W-4）。取值与溯源见 issue #25 的 M0 模块线台账（评论 9862）。

local MathWaterJudge = {}

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

--- 正数判定：半边尺寸只接受 > 0 的数字。
---@param value any 待判定的值
---@return boolean
local function positive_number(value)
    return type(value) == 'number' and value > 0
end

--- 校验水区 Id 能溯源：判定结果要能指回是哪个水区。
---@param zone table 水区配置
---@param where string 报错前缀
local function check_id(zone, where)
    if type(zone.Id) ~= "string" or zone.Id == "" then
        error(where .. "缺 Id（判定结果要能溯源到是哪个水区）")
    end
end

--- 校验 Center 是含数字 x/z 的表，并把 Center 还给调用方复用。
---@param zone table 水区配置
---@param where string 报错前缀
---@return table
local function check_center(zone, where)
    local center = zone.Center
    if type(center) ~= "table" or type(center.x) ~= "number" or type(center.z) ~= "number" then
        error(where .. "（" .. zone.Id .. "）的 Center 必须是含数字 x/z 的 table")
    end
    return center
end

--- 长方形水区：HalfX/HalfZ 必须成对为正数。
---@param zone table 水区配置
---@param where string 报错前缀
local function check_half_pair(zone, where)
    if not positive_number(zone.HalfX) or not positive_number(zone.HalfZ) then
        error(where .. "（" .. zone.Id .. "）的 HalfX/HalfZ 必须同时为正数")
    end
end

--- 尺寸校验：给了 HalfX/HalfZ 走长方形口径，否则要求正方形 HalfXZ。
---@param zone table 水区配置
---@param where string 报错前缀
local function check_half(zone, where)
    if zone.HalfX ~= nil or zone.HalfZ ~= nil then
        return check_half_pair(zone, where)
    end
    if not positive_number(zone.HalfXZ) then
        error(where .. "（" .. zone.Id .. "）的 HalfXZ 必须是正数")
    end
end

--- 水面高度必须是数字（NaN/inf 由有限性检查兜底）。
---@param zone table 水区配置
---@param where string 报错前缀
local function check_surface(zone, where)
    if type(zone.SurfaceY) ~= "number" then
        error(where .. "（" .. zone.Id .. "）的 SurfaceY 必须是数字")
    end
end

--- 坐标与尺寸必须是有限数字：无穷值与 NaN 会让判定静默失效。
---@param zone table 水区配置
---@param center table 已校验过的中心点
---@param where string 报错前缀
local function check_finite(zone, center, where)
    if not finite(center.x) or not finite(center.z) or not finite(zone.SurfaceY)
        or not finite(zone.HalfX or zone.HalfXZ) or not finite(zone.HalfZ or zone.HalfXZ) then
        error(where .. '（' .. zone.Id .. '）的坐标与尺寸必须是有限数字')
    end
end

--- 单个水区的建点校验：Id、中心、尺寸、水面高度、有限性逐项过一遍，报错文案不变。
---@param index number 水区序号（1 起，写进报错前缀）
---@param zone table 水区配置
local function checkZone(index, zone)
    local where = "MathWaterJudge.Build: 第 " .. index .. " 个水区"
    if type(zone) ~= "table" then
        error(where .. "不是 table")
    end
    check_id(zone, where)
    local center = check_center(zone, where)
    check_half(zone, where)
    check_surface(zone, where)
    check_finite(zone, center, where)
end

function MathWaterJudge.in_zone(zone, pos)
    local center = zone.Center
    return math.abs(pos.x - center.x) <= (zone.HalfX or zone.HalfXZ)
        and math.abs(pos.z - center.z) <= (zone.HalfZ or zone.HalfXZ)
        and pos.y <= zone.SurfaceY
end

function MathWaterJudge.hit_zone(zones, pos)
    for i = 1, #zones do
        if MathWaterJudge.in_zone(zones[i], pos) then
            return zones[i]
        end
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

    return function(pos)
        return MathWaterJudge.hit_zone(zones, pos)
    end
end

--- 最近点已经贴合到没有方向可言（或压根没量到）。
---@param best number? 最近点的平方距离
---@return boolean
local function no_direction(best)
    return not best or best < 1e-4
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
    if no_direction(best) or not bestX or not bestZ then return nil end
    -- 判定收进了 no_direction，这里把 best 的类型收回来。
    ---@cast best number
    local length = math.sqrt(best)
    return bestX / length, bestZ / length
end

--- 按名字把快照实体分桶，供逐名比对。
---@param snapshot table[] 场景快照实体
---@return table<string, table[]>
local function group_by_name(snapshot)
    local byName = {}
    for _, entity in ipairs(snapshot) do
        local matches = byName[entity.Name] or {}
        matches[#matches + 1] = entity
        byName[entity.Name] = matches
    end
    return byName
end

--- 三个轴是否都在 0.1 容差内；缺值一律算错位。
---@param actual table? 快照实体位置
---@param expected table 期望位置
---@return boolean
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

--- 单个期望实体的诊断码：缺失 / 重名 / 错位，对得上返回 nil。
---@param expected table 期望实体
---@param matches table[] 同名快照实体
---@return string?
local function entity_issue_code(expected, matches)
    if #matches == 0 then return 'missing' end
    if #matches > 1 then return 'duplicate' end
    local only = matches[1]
    if expected.Position and only ~= nil and not axis_ok(only.Position, expected.Position) then
        return 'position'
    end
    return nil
end

--- 场景是否还没落定：没配 Scene 或 State 不是 resolved 都算待办。
---@param scene table? 水区场景
---@return boolean
local function zone_pending(scene)
    return not scene or scene.State ~= 'resolved'
end

--- 收集一个水区的问题：未落定的区进 pending，期望实体逐个比对进 issues。
---@param report table 诊断报告
---@param zone table 水区配置
---@param byName table<string, table[]> 快照实体分桶
local function collect_zone_issues(report, zone, byName)
    local scene = zone.Scene
    if zone_pending(scene) then
        report.pending_zones[#report.pending_zones + 1] = zone.Id
    end
    for _, expected in ipairs(scene and scene.Entities or {}) do
        local code = entity_issue_code(expected, byName[expected.Name] or {})
        if code then
            report.issues[#report.issues + 1] = {
                ZoneId = zone.Id, zone_name = zone.Name, Name = expected.Name, code = code,
            }
        end
    end
end

function MathWaterJudge.inspect_scene(zones, snapshot)
    local byName = group_by_name(snapshot)
    local report = { entities_match = true, issues = {}, pending_zones = {}, verification = {
        saved = 'unverified', synced = 'unverified', collision = 'unverified', playtested = 'unverified',
    } }
    for _, zone in ipairs(zones) do
        collect_zone_issues(report, zone, byName)
    end
    report.entities_match = #report.issues == 0
    return report
end

return MathWaterJudge
