-- 自动摆渡载具纯规则与航线几何推导（L5 common.rules，零引擎依赖）。
local FerryRoutePlan = require("common.rules.ferry_route_plan")
local FerryVehicleSpecs = require("common.cfg.ferry_vehicle_specs")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")

local FerryVehicleRules = {}

FerryVehicleRules.VehicleKind = FerryVehicleSpecs.VehicleKind
FerryVehicleRules.VehicleSpecs = FerryVehicleSpecs.Specs
FerryVehicleRules.WaterBerthOffsets = FerryVehicleSpecs.WaterBerthOffsets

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
  DeckHalfX = 3.9,
  DeckHalfZ = 3.3,
  DeckBoardMargin = 1.2,
  DeckMinYOffset = -0.8,
  DeckMaxYOffset = 4.2,
  EmbarkStandYOffset = 1.4,
  EmbarkRange = 10.0,
  ActionCooldownSec = 0.3,
  AlightDebounceSec = 0.35,
  TurnGraceSec = 0.6,
  TurnGraceMargin = 3.5,
  TurnInsetX = 0.6,
  TurnInsetZ = 1.0,
  TurnMinStandYOffset = 0.58,
  CruiseSpeed = 24.0,
  ReturnSpeed = 48.0,
  UnloadHoldSec = 3.0,
  WatchdogSlackSec = 8.0,
  FallRecoverY = -4.0,
  WallClearance = 22.0,
  BoundaryInset = 18.0,
  MinSegmentDist = 0.5,
}

---@param route_or_id table|string|nil
---@return "cart"|"boat"
function FerryVehicleRules.resolve_vehicle_kind(route_or_id)
  if type(route_or_id) == "table" then
    if route_or_id.VehicleKind == "cart" or route_or_id.VehicleKind == "boat" then
      return route_or_id.VehicleKind
    end
    route_or_id = route_or_id.Id or route_or_id.route_id
  end
  if type(route_or_id) == "string" then
    local route = GameCfg.Ferry and GameCfg.Ferry.route and GameCfg.Ferry.route(route_or_id)
    if route and (route.VehicleKind == "cart" or route.VehicleKind == "boat") then
      return route.VehicleKind
    end
    if FerryVehicleSpecs.LandRouteIds[route_or_id] then return "cart" end
  end
  return "boat"
end

---@param kind_or_route table|string|nil
---@return table
function FerryVehicleRules.get_vehicle_spec(kind_or_route)
  local kind
  if kind_or_route == "cart" or kind_or_route == "boat" then
    kind = kind_or_route
  else
    kind = FerryVehicleRules.resolve_vehicle_kind(kind_or_route)
  end
  return FerryVehicleRules.VehicleSpecs[kind] or FerryVehicleRules.VehicleSpecs.boat
end

---@param v any
---@return boolean
function FerryVehicleRules.is_valid_vec3(v)
  return type(v) == "table"
    and Number.is_finite_number(v.x)
    and Number.is_finite_number(v.y)
    and Number.is_finite_number(v.z)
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

--- 根据水平速度向量计算以本地 +Z 为车头/船头前向的绕 Y 轴偏航角（弧度）。
---@param vx number?
---@param vz number?
---@return number?
function FerryVehicleRules.compute_yaw(vx, vz)
  if type(vx) ~= "number" or type(vz) ~= "number"
      or not Number.is_finite_number(vx) or not Number.is_finite_number(vz) then
    return nil
  end
  if (vx * vx + vz * vz) <= 1e-6 then return nil end
  return math.atan(vx, vz)
end

--- 将偏航角（弧度）转为纯 Y 轴旋转四元数分量 (x, y, z, w)。
---@param yaw number?
---@return number? x, number? y, number? z, number? w
function FerryVehicleRules.yaw_to_quat_parts(yaw)
  if type(yaw) ~= "number" or not Number.is_finite_number(yaw) then return nil end
  local half = yaw * 0.5
  return 0, math.sin(half), 0, math.cos(half)
end

---@param deck_pos table?
---@param char_pos table?
---@param margin number?
---@param spec table?
---@param yaw number?
---@return boolean
function FerryVehicleRules.is_on_deck(deck_pos, char_pos, margin, spec, yaw)
  if deck_pos == nil or char_pos == nil
      or not FerryVehicleRules.is_valid_vec3(deck_pos)
      or not FerryVehicleRules.is_valid_vec3(char_pos) then
    return false
  end
  local cfg = FerryVehicleRules.Config
  local has_spec = type(spec) == "table"
  local half_x = (has_spec and Number.is_finite_number(spec.deck_half_x)) and spec.deck_half_x or cfg.DeckHalfX
  local half_z = (has_spec and Number.is_finite_number(spec.deck_half_z)) and spec.deck_half_z or cfg.DeckHalfZ
  local base_margin = (has_spec and Number.is_finite_number(spec.deck_board_margin)) and spec.deck_board_margin or cfg.DeckBoardMargin
  local min_y = (has_spec and Number.is_finite_number(spec.deck_min_y_offset)) and spec.deck_min_y_offset or cfg.DeckMinYOffset
  local max_y = (has_spec and Number.is_finite_number(spec.deck_max_y_offset)) and spec.deck_max_y_offset or cfg.DeckMaxYOffset
  local m = Number.is_finite_number(margin) and margin or base_margin
  local dx = char_pos.x - deck_pos.x
  local dz = char_pos.z - deck_pos.z
  local local_x, local_z = dx, dz
  if type(yaw) == "number" and Number.is_finite_number(yaw) and yaw ~= 0 then
    local c, s = math.cos(yaw), math.sin(yaw)
    local_x = dx * c - dz * s
    local_z = dx * s + dz * c
  end
  local dy = char_pos.y - deck_pos.y
  return math.abs(local_x) <= (half_x + m)
    and math.abs(local_z) <= (half_z + m)
    and dy >= min_y
    and dy <= max_y
end

---@param deck_pos { x: number, y: number, z: number }
---@param spec table?
---@return { x: number, y: number, z: number }
function FerryVehicleRules.compute_embark_pos(deck_pos, spec)
  local stand_y = (type(spec) == "table" and Number.is_finite_number(spec.embark_stand_y_offset))
    and spec.embark_stand_y_offset
    or FerryVehicleRules.Config.EmbarkStandYOffset
  return {
    x = deck_pos.x,
    y = deck_pos.y + stand_y,
    z = deck_pos.z,
  }
end

--- 航段折点转向时将乘客当前世界坐标按旧偏航转入甲板局部坐标、夹紧至安全内缩区，再按新偏航映射回世界坐标。
--- 高度下限贴近甲板承重表面（约 deck_pos.y + 0.58m，实测站立高 +0.59m），绝不用高空登乘高度向上抛飞已站稳乘客。
---@param deck_pos { x: number, y: number, z: number }
---@param char_pos { x: number, y: number, z: number }|nil
---@param old_yaw number|nil
---@param new_yaw number|nil
---@param spec table|nil
---@return { x: number, y: number, z: number }
function FerryVehicleRules.reanchor_on_turn(deck_pos, char_pos, old_yaw, new_yaw, spec)
  local cfg = FerryVehicleRules.Config
  local has_spec = type(spec) == "table"
  -- 承重甲板为 official://mesh/50242（原高 3m），半厚 = 1.5 * deck_scale.y（默认 0.30m），叠加角色脚底质心偏移 0.28m 得贴地站立下限 0.58m。
  local min_stand_offset = cfg.TurnMinStandYOffset
  if has_spec and Number.is_finite_number(spec.turn_min_stand_y_offset) then
    min_stand_offset = spec.turn_min_stand_y_offset
  elseif has_spec and type(spec.deck_scale) == "table" and Number.is_finite_number(spec.deck_scale.y) then
    min_stand_offset = spec.deck_scale.y * 1.5 + 0.28
  end
  local min_stand_y = deck_pos.y + min_stand_offset
  if not FerryVehicleRules.is_valid_vec3(char_pos) then
    return { x = deck_pos.x, y = min_stand_y, z = deck_pos.z }
  end
  ---@cast char_pos { x: number, y: number, z: number }
  local half_x = (has_spec and Number.is_finite_number(spec.deck_half_x)) and spec.deck_half_x or cfg.DeckHalfX
  local half_z = (has_spec and Number.is_finite_number(spec.deck_half_z)) and spec.deck_half_z or cfg.DeckHalfZ
  local max_y = (has_spec and Number.is_finite_number(spec.deck_max_y_offset)) and spec.deck_max_y_offset or cfg.DeckMaxYOffset
  local safe_x = math.max(0.5, half_x - cfg.TurnInsetX)
  local safe_z = math.max(0.5, half_z - cfg.TurnInsetZ)

  local dx = char_pos.x - deck_pos.x
  local dz = char_pos.z - deck_pos.z
  local oy = (type(old_yaw) == "number" and Number.is_finite_number(old_yaw)) and old_yaw or 0
  local ny = (type(new_yaw) == "number" and Number.is_finite_number(new_yaw)) and new_yaw or oy
  local oc, os = math.cos(oy), math.sin(oy)
  local local_x = dx * oc - dz * os
  local local_z = dx * os + dz * oc

  if local_x < -safe_x then local_x = -safe_x elseif local_x > safe_x then local_x = safe_x end
  -- 切段启动新直线运动器会再次引入约 1.6m 沿车尾（-local_z）起步滞后；
  -- 将位于后半段的乘客纵向归中至 local_z >= 0，消除上一段累积滞后，避免短车身（如陆路车）或多段折线滑出车尾。
  if local_z < 0 then local_z = 0 elseif local_z > safe_z then local_z = safe_z end

  local nc, ns = math.cos(ny), math.sin(ny)
  local world_x = deck_pos.x + local_x * nc + local_z * ns
  local world_z = deck_pos.z - local_x * ns + local_z * nc
  local world_y = (char_pos.y >= min_stand_y and char_pos.y <= deck_pos.y + max_y) and char_pos.y or min_stand_y
  return { x = world_x, y = world_y, z = world_z }
end

---@param phase string|nil
---@return boolean
function FerryVehicleRules.is_outbound_prompt_hidden(phase)
  local P = FerryVehicleRules.Phase
  return phase == P.Departing or phase == P.Sailing or phase == P.Docking
    or phase == P.Unloading or phase == P.ReturningEmpty
end

---@param phase string|nil
---@return boolean
function FerryVehicleRules.is_hitchhike_phase(phase)
  local P = FerryVehicleRules.Phase
  return phase == P.Countdown or phase == P.Waiting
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

---@param waypoints { x: number, y: number, z: number }[]
---@param speed number
---@return { from: table, to: table, velocity: table, yaw: number, distance: number, duration: number }[] segments, number total_duration
function FerryVehicleRules.build_segments(waypoints, speed)
  return FerryRoutePlan.build_segments(FerryVehicleRules, waypoints, speed)
end

--- 从 route 配置与 zone_snapshot 推导单条去程航线的完整实体载具运行计划。
---@param route table
---@param zone_snapshot table?
---@return table? plan, string? err
function FerryVehicleRules.build_route_plan(route, zone_snapshot)
  return FerryRoutePlan.build_route_plan(FerryVehicleRules, route, zone_snapshot)
end

return FerryVehicleRules
