--- 战斗预警范围的纯几何换算（circle / line / cone -> 世界边界点集）：自包含、零 I/O、不依赖任何模块。
local Geometry = {}

local function is_finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function pos_num(value, fallback)
  return (is_finite(value) and value > 0) and value or fallback
end

local function point(x, y, z)
  return { x = x, y = y, z = z }
end

local function is_vec3(value)
  return type(value) == "table" and is_finite(value.x) and is_finite(value.y) and is_finite(value.z)
end

-- 沿圆弧等角补 steps + 1 个点。
local function arc_points(out, cx, oy, cz, radius, start_a, end_a, steps)
  for i = 0, steps do
    local angle = start_a + (end_a - start_a) * (i / steps)
    out[#out + 1] = point(cx + math.sin(angle) * radius, oy, cz + math.cos(angle) * radius)
  end
  return out
end

-- 线段：有落点按落点定向定长，落点过近或无落点时回落到传入朝向与射程。
local function line(item, pos, oy, range, fx, fz)
  local hx, hz, len = fx, fz, range
  if is_vec3(item.landingPoint) then
    local dx, dz = item.landingPoint.x - pos.x, item.landingPoint.z - pos.z
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist > 1e-4 then hx, hz, len = dx / dist, dz / dist, dist end
  end
  local half_w = pos_num(item.width, 2)
  local edges, steps = {}, math.max(3, math.min(6, math.ceil(len / 5) + 1))
  for i = 0, steps - 1 do
    local ratio = i / (steps - 1)
    local bx, bz = pos.x + hx * len * ratio, pos.z + hz * len * ratio
    edges[#edges + 1] = point(bx - hz * half_w, oy, bz + hx * half_w)
    edges[#edges + 1] = point(bx + hz * half_w, oy, bz - hx * half_w)
    if i == 0 or i == steps - 1 then edges[#edges + 1] = point(bx, oy, bz) end
  end
  return { shape = "line", edges = edges, center = point(pos.x + hx * len * 0.5, oy, pos.z + hz * len * 0.5) }
end

-- 扇形：两条边射线加中心圆弧。
local function cone(item, pos, oy, range, yaw, fx, fz)
  local half_rad = math.rad(pos_num(item.halfAngleDeg, 60))
  local left_a = yaw - half_rad
  local edges = {
    point(pos.x + math.sin(left_a) * range * 0.5, oy, pos.z + math.cos(left_a) * range * 0.5),
    point(pos.x + math.sin(yaw + half_rad) * range * 0.5, oy, pos.z + math.cos(yaw + half_rad) * range * 0.5),
  }
  arc_points(edges, pos.x, oy, pos.z, range, left_a, yaw + half_rad, 4)
  return { shape = "cone", edges = edges, center = point(pos.x + fx * range * 0.55, oy, pos.z + fz * range * 0.55) }
end

--- 单条预警记录 -> 边界几何；缺少合法位置时返回 nil。
function Geometry.warn(item, shape)
  if type(item) ~= "table" or not is_vec3(item.position) then return nil end
  local pos = item.position
  local oy, range = pos.y + 0.1, pos_num(item.range, 3)
  local yaw = is_finite(item.yaw) and item.yaw or 0
  local fx, fz = math.sin(yaw), math.cos(yaw)
  if shape == "circle" then
    return { shape = "circle", center = point(pos.x, oy, pos.z),
      edges = arc_points({}, pos.x, oy, pos.z, range, 0, math.pi * 7 / 4, 7) }
  end
  if shape == "line" then return line(item, pos, oy, range, fx, fz) end
  return cone(item, pos, oy, range, yaw, fx, fz)
end

--- 弱点边界几何（头部咬击区 / 后身弱点中心与双弧边点）；缺少合法位置时返回 nil。
function Geometry.weak_zone(row)
  local pos = type(row) == "table" and row.position or nil
  if not is_vec3(pos) then return end
  local oy = pos.y + (is_finite(row.ground_offset) and row.ground_offset or 0.1)
  local radius = pos_num(row.range, 2.5)
  local yaw = is_finite(row.yaw) and row.yaw or 0
  local half_deg = pos_num(row.halfAngleDeg, 90)
  local fx, fz = math.sin(yaw), math.cos(yaw)
  local half_rad, back_span = math.rad(half_deg), math.rad(math.max(45, 180 - half_deg) * 0.65)
  return point(pos.x + fx * radius * 0.65, oy, pos.z + fz * radius * 0.65),
    point(pos.x - fx * radius * 0.65, oy, pos.z - fz * radius * 0.65),
    arc_points({}, pos.x, oy, pos.z, radius, yaw - half_rad, yaw + half_rad, 4),
    arc_points({}, pos.x, oy, pos.z, radius, yaw + math.pi - back_span, yaw + math.pi + back_span, 2)
end

return Geometry
