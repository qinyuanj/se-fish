-- 自动摆渡航线几何与航段规划（L5 common.rules，零引擎依赖；由 FerryVehicleRules 委托调用）。
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")

local FerryRoutePlan = {}

---@param v { x: number, y: number, z: number }
---@return { x: number, y: number, z: number }
local function copy_vec3(v)
  return { x = v.x, y = v.y, z = v.z }
end

---@param val number
---@param lo number
---@param hi number
---@return number
local function clamp(val, lo, hi)
  if lo > hi then return (lo + hi) * 0.5 end
  if val < lo then return lo end
  if val > hi then return hi end
  return val
end

---@param zone_id string
---@return integer?
local function find_zone_index(zone_id)
  for index, z in ipairs(GameCfg.Zones) do
    if z.Id == zone_id then return index end
  end
  return nil
end

---@param rules table
---@param scene table?
---@param anchor_name string
---@return { x: number, y: number, z: number }?
local function find_entity_pos(rules, scene, anchor_name)
  if type(scene) ~= "table" or type(scene.Entities) ~= "table" then return nil end
  for _, entity in ipairs(scene.Entities) do
    if entity.Name == anchor_name and rules.is_valid_vec3(entity.Position) then
      return copy_vec3(entity.Position)
    end
  end
  return nil
end

--- 根据两个相邻钓鱼区的边界几何推导穿墙方向与两面必经空气墙名称。
---@param from_idx integer
---@param to_idx integer
---@param from_bounds table
---@param to_bounds table
---@return string axis, number sign, string from_wall, string to_wall
local function resolve_crossing(from_idx, to_idx, from_bounds, to_bounds)
  local fp, tp = "Z" .. from_idx .. "_Boundary", "Z" .. to_idx .. "_Boundary"
  if to_bounds.MinX > from_bounds.MaxX then
    return "x", 1, fp .. "East", tp .. "West"
  elseif to_bounds.MaxX < from_bounds.MinX then
    return "x", -1, fp .. "West", tp .. "East"
  elseif to_bounds.MinZ > from_bounds.MaxZ then
    return "z", 1, fp .. "North", tp .. "South"
  elseif to_bounds.MaxZ < from_bounds.MinZ then
    return "z", -1, fp .. "South", tp .. "North"
  end
  -- 兜底按中心主轴差推导
  local fx = (from_bounds.MinX + from_bounds.MaxX) * 0.5
  local fz = (from_bounds.MinZ + from_bounds.MaxZ) * 0.5
  local tx = (to_bounds.MinX + to_bounds.MaxX) * 0.5
  local tz = (to_bounds.MinZ + to_bounds.MaxZ) * 0.5
  if math.abs(tx - fx) >= math.abs(tz - fz) then
    if tx >= fx then return "x", 1, fp .. "East", tp .. "West" end
    return "x", -1, fp .. "West", tp .. "East"
  end
  if tz >= fz then return "z", 1, fp .. "North", tp .. "South" end
  return "z", -1, fp .. "South", tp .. "North"
end

---@param rules table
---@param waypoints { x: number, y: number, z: number }[]
---@param speed number
---@return { from: table, to: table, velocity: table, yaw: number, distance: number, duration: number }[] segments, number total_duration
function FerryRoutePlan.build_segments(rules, waypoints, speed)
  local segments = {}
  ---@type number
  local total = 0.0
  if type(waypoints) ~= "table" or #waypoints < 2 then return segments, 0 end
  local v = (Number.is_finite_number(speed) and speed > 0) and speed or rules.Config.CruiseSpeed
  local min_dist = rules.Config.MinSegmentDist
  for i = 1, #waypoints - 1 do
    local a, b = waypoints[i], waypoints[i + 1]
    if a ~= nil and b ~= nil then
      local dist = rules.distance_3d(a, b)
      if Number.is_finite_number(dist) and dist >= min_dist then
        local dur = dist / v
        local vx, vy, vz = (b.x - a.x) / dur, (b.y - a.y) / dur, (b.z - a.z) / dur
        segments[#segments + 1] = {
          from = copy_vec3(a),
          to = copy_vec3(b),
          velocity = { x = vx, y = vy, z = vz },
          yaw = rules.compute_yaw(vx, vz) or 0,
          distance = dist,
          duration = dur,
        }
        total = total + dur
      end
    end
  end
  return segments, total
end

--- 从 route 配置与 zone_snapshot 推导单条去程航线的完整实体载具运行计划。
---@param rules table
---@param route table
---@param zone_snapshot table?
---@return table? plan, string? err
function FerryRoutePlan.build_route_plan(rules, route, zone_snapshot)
  if type(route) ~= "table" or type(zone_snapshot) ~= "table" or type(zone_snapshot.Zones) ~= "table" then
    return nil, "invalid-args"
  end
  local from_scene = zone_snapshot.Zones[route.FromZoneId]
  local to_scene = zone_snapshot.Zones[route.ToZoneId]
  if type(from_scene) ~= "table" or type(to_scene) ~= "table" then return nil, "missing-zone" end
  local from_bounds, to_bounds = from_scene.Boundary, to_scene.Boundary
  if type(from_bounds) ~= "table" or type(to_bounds) ~= "table" then return nil, "missing-boundary" end

  local from_idx = find_zone_index(route.FromZoneId)
  local to_idx = find_zone_index(route.ToZoneId)
  if not from_idx or not to_idx then return nil, "missing-zone-index" end

  local cfg = rules.Config
  local out_anchor = find_entity_pos(rules, from_scene, route.Outbound.AnchorName)
    or (zone_snapshot.AnchorPositions and zone_snapshot.AnchorPositions[route.Outbound.AnchorName])
  if not rules.is_valid_vec3(out_anchor) then return nil, "missing-outbound-anchor" end

  local from_safe = rules.is_valid_vec3(from_scene.SafeSpot) and copy_vec3(from_scene.SafeSpot) or copy_vec3(out_anchor)
  local to_safe = rules.is_valid_vec3(to_scene.SafeSpot) and copy_vec3(to_scene.SafeSpot) or nil
  if not to_safe then return nil, "missing-dest-safe" end

  local vehicle_kind = rules.resolve_vehicle_kind(route)
  local vehicle_spec = rules.get_vehicle_spec(vehicle_kind)
  local berth_offsets = rules.WaterBerthOffsets[route.Id]
  local axis, sign, from_wall, to_wall = resolve_crossing(from_idx, to_idx, from_bounds, to_bounds)
  local deck_y = vehicle_spec.deck_y
  local start_off = berth_offsets and berth_offsets.start or nil
  local dock_start = {
    x = clamp(out_anchor.x + (start_off and start_off.dx or 0), from_bounds.MinX + 2, from_bounds.MaxX - 2),
    y = deck_y,
    z = clamp(out_anchor.z + (start_off and start_off.dz or 0), from_bounds.MinZ + 2, from_bounds.MaxZ - 2),
  }

  -- 发车/开船前岸边下车站位由载具规格 shore_spot_offset 统一驱动（位于交互圈内且在停泊甲板外）
  local shore_off = vehicle_spec.shore_spot_offset
  local base_y = (shore_off and Number.is_finite_number(shore_off.min_base_y))
    and math.max(out_anchor.y, shore_off.min_base_y)
    or out_anchor.y
  local outbound_shore_spot = {
    x = out_anchor.x + (shore_off and shore_off.dx or 0),
    y = base_y + (shore_off and shore_off.dy or 0.5),
    z = out_anchor.z + (shore_off and shore_off.dz or 0),
  }

  -- 穿墙中继点：沿主航向穿过两面空气墙并深入目的区 WallClearance，侧向夹紧在目的区安全界内
  local gate_x, gate_z
  if axis == "x" then
    gate_x = sign > 0 and (to_bounds.MinX + cfg.WallClearance) or (to_bounds.MaxX - cfg.WallClearance)
    gate_z = clamp(dock_start.z, to_bounds.MinZ + cfg.BoundaryInset, to_bounds.MaxZ - cfg.BoundaryInset)
  else
    gate_x = clamp(dock_start.x, to_bounds.MinX + cfg.BoundaryInset, to_bounds.MaxX - cfg.BoundaryInset)
    gate_z = sign > 0 and (to_bounds.MinZ + cfg.WallClearance) or (to_bounds.MaxZ - cfg.WallClearance)
  end

  local ret_anchor = route.Return and find_entity_pos(rules, to_scene, route.Return.AnchorName) or nil
  local dest_y = deck_y
  local gate_pos = { x = gate_x, y = (dock_start.y + dest_y) * 0.5, z = gate_z }

  -- 目的停泊点：水路航线直接按显式临海外推偏移定位（不再叠加 -sign*4 造成双重偏移）；
  -- 陆路航线沿用位于入口侧 70% 跨度内的目的区返程锚点并后退 4m 防压住返程交互。
  local dock_dest = { x = gate_pos.x, y = dest_y, z = gate_pos.z }
  local dest_off = berth_offsets and berth_offsets.dest or nil
  if ret_anchor and dest_off then
    dock_dest = {
      x = clamp(ret_anchor.x + dest_off.dx, to_bounds.MinX + cfg.BoundaryInset, to_bounds.MaxX - cfg.BoundaryInset),
      y = dest_y,
      z = clamp(ret_anchor.z + dest_off.dz, to_bounds.MinZ + cfg.BoundaryInset, to_bounds.MaxZ - cfg.BoundaryInset),
    }
  elseif ret_anchor then
    local span = axis == "x" and (to_bounds.MaxX - to_bounds.MinX) or (to_bounds.MaxZ - to_bounds.MinZ)
    local depth
    if axis == "x" then
      depth = sign > 0 and (ret_anchor.x - to_bounds.MinX) or (to_bounds.MaxX - ret_anchor.x)
    else
      depth = sign > 0 and (ret_anchor.z - to_bounds.MinZ) or (to_bounds.MaxZ - ret_anchor.z)
    end
    if span > 0 and depth >= cfg.BoundaryInset and depth <= span * 0.7 then
      local offset_x = axis == "x" and (-sign * 4.0) or 0
      local offset_z = axis == "z" and (-sign * 4.0) or 0
      dock_dest = {
        x = clamp(ret_anchor.x + offset_x, to_bounds.MinX + cfg.BoundaryInset, to_bounds.MaxX - cfg.BoundaryInset),
        y = dest_y,
        z = clamp(ret_anchor.z + offset_z, to_bounds.MinZ + cfg.BoundaryInset, to_bounds.MaxZ - cfg.BoundaryInset),
      }
    end
  end

  local outbound_waypoints = { copy_vec3(dock_start), copy_vec3(gate_pos) }
  if rules.distance_3d(gate_pos, dock_dest) >= 4.0 then
    outbound_waypoints[#outbound_waypoints + 1] = copy_vec3(dock_dest)
  else
    outbound_waypoints[#outbound_waypoints] = copy_vec3(dock_dest)
  end

  local return_waypoints = {}
  for i = #outbound_waypoints, 1, -1 do
    return_waypoints[#return_waypoints + 1] = copy_vec3(outbound_waypoints[i])
  end

  local outbound_segments, outbound_duration = FerryRoutePlan.build_segments(rules, outbound_waypoints, cfg.CruiseSpeed)
  local return_segments, return_duration = FerryRoutePlan.build_segments(rules, return_waypoints, cfg.ReturnSpeed)
  local dock_yaw = (outbound_segments[1] and outbound_segments[1].yaw) or 0

  return {
    route_id = route.Id,
    from_zone_id = route.FromZoneId,
    to_zone_id = route.ToZoneId,
    vehicle_kind = vehicle_kind,
    vehicle_spec = vehicle_spec,
    axis = axis,
    sign = sign,
    wall_names = { from_wall, to_wall },
    dock_start = dock_start,
    dock_dest = dock_dest,
    dock_yaw = dock_yaw,
    outbound_anchor = copy_vec3(out_anchor),
    outbound_shore_spot = outbound_shore_spot,
    outbound_waypoints = outbound_waypoints,
    return_waypoints = return_waypoints,
    outbound_segments = outbound_segments,
    outbound_duration = outbound_duration,
    return_segments = return_segments,
    return_duration = return_duration,
    from_safe_spot = from_safe,
    to_safe_spot = to_safe,
    from_bounds = from_bounds,
    to_bounds = to_bounds,
  }, nil
end

return FerryRoutePlan
