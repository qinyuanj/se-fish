-- 自动摆渡载具纯规则与航线几何推导（L5 common.rules，零引擎依赖）。
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")

local FerryVehicleRules = {}

FerryVehicleRules.Phase = {
  Docked = "docked",
  Countdown = "countdown",
  Waiting = "waiting",
  Departing = "departing",
  Sailing = "sailing",
  Docking = "docking",
  Unloading = "unloading",
  ReturningEmpty = "returning_empty",
  FaultRecovering = "fault_recovering",
}

FerryVehicleRules.Config = {
  DeckMeshId = "official://mesh/50242",
  HullMeshId = "official://mesh/56705",
  DeckScale = { x = 2.6, y = 0.25, z = 2.2 }, -- 7.8m x 0.75m x 6.6m 甲板
  HullScale = { x = 0.72, y = 0.55, z = 0.72 },
  HullYOffset = -2.4,
  TriggerScale = { x = 2.5, y = 1.2, z = 2.1 },
  TriggerYOffset = 1.5,
  DeckHalfX = 3.9,
  DeckHalfZ = 3.3,
  DeckBoardMargin = 1.2,
  DeckMinYOffset = -0.8,
  DeckMaxYOffset = 4.2,
  EmbarkStandYOffset = 1.4,
  EmbarkRange = 10.0,
  ActionCooldownSec = 0.3,
  AlightDebounceSec = 0.35,
  CruiseSpeed = 24.0,
  ReturnSpeed = 48.0,
  UnloadHoldSec = 3.0,
  WatchdogSlackSec = 8.0,
  FallRecoverY = -4.0,
  WallClearance = 22.0,
  BoundaryInset = 18.0,
  MinDeckY = 1.15,
  MinSegmentDist = 0.5,
}

---@param v any
---@return boolean
function FerryVehicleRules.is_valid_vec3(v)
  return type(v) == "table"
    and Number.is_finite_number(v.x)
    and Number.is_finite_number(v.y)
    and Number.is_finite_number(v.z)
end

---@param v { x: number, y: number, z: number }
---@return { x: number, y: number, z: number }
local function copy_vec3(v)
  return { x = v.x, y = v.y, z = v.z }
end

---@param a { x: number, y: number, z: number }
---@param b { x: number, y: number, z: number }
---@return number
function FerryVehicleRules.distance_3d(a, b)
  if not FerryVehicleRules.is_valid_vec3(a) or not FerryVehicleRules.is_valid_vec3(b) then
    return math.huge
  end
  local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

---@param bounds table?
---@param pos table?
---@param inset number?
---@return boolean
function FerryVehicleRules.is_inside_bounds(bounds, pos, inset)
  if type(bounds) ~= "table" or pos == nil or not FerryVehicleRules.is_valid_vec3(pos) then return false end
  local m = Number.is_finite_number(inset) and inset or 0
  return pos.x >= bounds.MinX + m and pos.x <= bounds.MaxX - m
    and pos.z >= bounds.MinZ + m and pos.z <= bounds.MaxZ - m
end

---@param deck_pos table?
---@param char_pos table?
---@param margin number?
---@return boolean
function FerryVehicleRules.is_on_deck(deck_pos, char_pos, margin)
  if deck_pos == nil or char_pos == nil
      or not FerryVehicleRules.is_valid_vec3(deck_pos)
      or not FerryVehicleRules.is_valid_vec3(char_pos) then
    return false
  end
  local cfg = FerryVehicleRules.Config
  local m = Number.is_finite_number(margin) and margin or cfg.DeckBoardMargin
  local dx = math.abs(char_pos.x - deck_pos.x)
  local dz = math.abs(char_pos.z - deck_pos.z)
  local dy = char_pos.y - deck_pos.y
  return dx <= (cfg.DeckHalfX + m)
    and dz <= (cfg.DeckHalfZ + m)
    and dy >= cfg.DeckMinYOffset
    and dy <= cfg.DeckMaxYOffset
end

---@param deck_pos { x: number, y: number, z: number }
---@return { x: number, y: number, z: number }
function FerryVehicleRules.compute_embark_pos(deck_pos)
  return {
    x = deck_pos.x,
    y = deck_pos.y + FerryVehicleRules.Config.EmbarkStandYOffset,
    z = deck_pos.z,
  }
end

---@param phase string
---@return boolean
function FerryVehicleRules.state_grants_wall_pass(phase)
  local P = FerryVehicleRules.Phase
  return phase == P.Departing or phase == P.Sailing or phase == P.Docking
end

---@param phase string
---@return boolean
function FerryVehicleRules.state_forbids_special_item(phase)
  local P = FerryVehicleRules.Phase
  return phase == P.Departing or phase == P.Sailing or phase == P.Docking
end

---@param phase string
---@return boolean
function FerryVehicleRules.state_accepts_boarding(phase)
  local P = FerryVehicleRules.Phase
  return phase == P.Docked or phase == P.Countdown or phase == P.Waiting
end

---@param phase string
---@return boolean
function FerryVehicleRules.is_in_transit(phase)
  local P = FerryVehicleRules.Phase
  return phase == P.Departing or phase == P.Sailing or phase == P.Docking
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

---@param scene table?
---@param anchor_name string
---@return { x: number, y: number, z: number }?
local function find_entity_pos(scene, anchor_name)
  if type(scene) ~= "table" or type(scene.Entities) ~= "table" then return nil end
  for _, entity in ipairs(scene.Entities) do
    if entity.Name == anchor_name and FerryVehicleRules.is_valid_vec3(entity.Position) then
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

---@param waypoints { x: number, y: number, z: number }[]
---@param speed number
---@return { from: table, to: table, velocity: table, distance: number, duration: number }[] segments, number total_duration
function FerryVehicleRules.build_segments(waypoints, speed)
  local segments = {}
  ---@type number
  local total = 0.0
  if type(waypoints) ~= "table" or #waypoints < 2 then return segments, 0 end
  local v = (Number.is_finite_number(speed) and speed > 0) and speed or FerryVehicleRules.Config.CruiseSpeed
  local min_dist = FerryVehicleRules.Config.MinSegmentDist
  for i = 1, #waypoints - 1 do
    local a, b = waypoints[i], waypoints[i + 1]
    if a ~= nil and b ~= nil then
      local dist = FerryVehicleRules.distance_3d(a, b)
      if Number.is_finite_number(dist) and dist >= min_dist then
        local dur = dist / v
        segments[#segments + 1] = {
          from = copy_vec3(a),
          to = copy_vec3(b),
          velocity = {
            x = (b.x - a.x) / dur,
            y = (b.y - a.y) / dur,
            z = (b.z - a.z) / dur,
          },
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
---@param route table
---@param zone_snapshot table?
---@return table? plan, string? err
function FerryVehicleRules.build_route_plan(route, zone_snapshot)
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

  local cfg = FerryVehicleRules.Config
  local out_anchor = find_entity_pos(from_scene, route.Outbound.AnchorName)
    or (zone_snapshot.AnchorPositions and zone_snapshot.AnchorPositions[route.Outbound.AnchorName])
  if not FerryVehicleRules.is_valid_vec3(out_anchor) then return nil, "missing-outbound-anchor" end

  local from_safe = FerryVehicleRules.is_valid_vec3(from_scene.SafeSpot) and copy_vec3(from_scene.SafeSpot) or copy_vec3(out_anchor)
  local to_safe = FerryVehicleRules.is_valid_vec3(to_scene.SafeSpot) and copy_vec3(to_scene.SafeSpot) or nil
  if not to_safe then return nil, "missing-dest-safe" end

  local axis, sign, from_wall, to_wall = resolve_crossing(from_idx, to_idx, from_bounds, to_bounds)
  local dock_start = { x = out_anchor.x, y = math.max(out_anchor.y, cfg.MinDeckY), z = out_anchor.z }

  -- 穿墙中继点：沿主航向穿过两面空气墙并深入目的区 WallClearance，侧向夹紧在目的区安全界内
  local gate_x, gate_z
  if axis == "x" then
    gate_x = sign > 0 and (to_bounds.MinX + cfg.WallClearance) or (to_bounds.MaxX - cfg.WallClearance)
    gate_z = clamp(dock_start.z, to_bounds.MinZ + cfg.BoundaryInset, to_bounds.MaxZ - cfg.BoundaryInset)
  else
    gate_x = clamp(dock_start.x, to_bounds.MinX + cfg.BoundaryInset, to_bounds.MaxX - cfg.BoundaryInset)
    gate_z = sign > 0 and (to_bounds.MinZ + cfg.WallClearance) or (to_bounds.MaxZ - cfg.WallClearance)
  end

  local ret_anchor = route.Return and find_entity_pos(to_scene, route.Return.AnchorName) or nil
  local dest_y = math.max(ret_anchor and ret_anchor.y or to_safe.y, cfg.MinDeckY)
  local gate_pos = { x = gate_x, y = (dock_start.y + dest_y) * 0.5, z = gate_z }

  -- 目的停泊点：优先选用位于入口侧 70% 跨度内的目的区返程锚点（偏离锚点 4m 防压住返程交互），
  -- 否则停靠在入口安全中继点内侧，确保不穿核心建筑且完全在目的区边界内。
  local dock_dest = { x = gate_pos.x, y = dest_y, z = gate_pos.z }
  if ret_anchor then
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
  if FerryVehicleRules.distance_3d(gate_pos, dock_dest) >= 4.0 then
    outbound_waypoints[#outbound_waypoints + 1] = copy_vec3(dock_dest)
  else
    outbound_waypoints[#outbound_waypoints] = copy_vec3(dock_dest)
  end

  local return_waypoints = {}
  for i = #outbound_waypoints, 1, -1 do
    return_waypoints[#return_waypoints + 1] = copy_vec3(outbound_waypoints[i])
  end

  local outbound_segments, outbound_duration = FerryVehicleRules.build_segments(outbound_waypoints, cfg.CruiseSpeed)
  local return_segments, return_duration = FerryVehicleRules.build_segments(return_waypoints, cfg.ReturnSpeed)

  return {
    route_id = route.Id,
    from_zone_id = route.FromZoneId,
    to_zone_id = route.ToZoneId,
    axis = axis,
    sign = sign,
    wall_names = { from_wall, to_wall },
    dock_start = dock_start,
    dock_dest = dock_dest,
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

return FerryVehicleRules
