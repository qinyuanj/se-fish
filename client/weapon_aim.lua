-- 相机中央瞄准与投掷落点几何解析（零外部 require，L3 支撑层）：
-- 公开 CameraService:ViewportPointToRay 的 x/y 是 [0,1]，ScreenPointToRay 的 x/y 是屏幕像素，Ray.Direction 为 Vector3。
local Aim = {}

local function finite(v)
  return type(v) == "number" and v == v and math.abs(v) < math.huge
end

---@param v any
---@return { x: number, y: number, z: number }|nil
local function read_vec3(v)
  if type(v) ~= "table" and type(v) ~= "userdata" then return nil end
  ---@return any, any, any
  local function extract()
    return v.x, v.y, v.z
  end
  local ok, x, y, z = pcall(extract) -- 兼容 Vector3 userdata
  if ok and finite(x) and finite(y) and finite(z) then
    ---@cast x number
    ---@cast y number
    ---@cast z number
    return { x = x, y = y, z = z }
  end
  return nil
end

local function water_zone_at(zones, x, z)
  if type(zones) ~= "table" then return nil end
  for _, zone in ipairs(zones) do
    local center = type(zone) == "table" and zone.Center or nil
    local hx = zone and (zone.HalfX or zone.HalfXZ) or nil
    local hz = zone and (zone.HalfZ or zone.HalfXZ) or nil
    if center ~= nil and finite(center.x) and finite(center.z) and finite(hx) and finite(hz)
      and math.abs(x - center.x) <= hx and math.abs(z - center.z) <= hz then
      return zone
    end
  end
  return nil
end

function Aim:attack_payload()
  local payload = { action = "attack" }
  local camera = game:GetService("CameraService")
  if not camera then return payload end
  local ok, direction = pcall(function() return camera:ViewportPointToRay(0.5, 0.5).Direction end)
  if not ok or not direction then
    print("[WeaponAim] 读取相机瞄准失败", tostring(direction))
    return payload
  end
  payload.aim = { x = direction.x, y = direction.y, z = direction.z }
  return payload
end

--- 按最大射程钳制水平落点并贴合水区水面高度（与服务端 PlayerWeapon.resolve_landing 同口径）。
---@param target any
---@param origin_pos any
---@param max_range number|nil
---@param water_zones table|nil
---@return { x: number, y: number, z: number }|nil
function Aim.clamp_throw_landing(target, origin_pos, max_range, water_zones)
  local p = read_vec3(target)
  if p == nil then return nil end
  local tx, ty, tz = p.x, p.y, p.z
  local origin = read_vec3(origin_pos)
  if origin ~= nil and finite(max_range) then
    ---@cast max_range number
    if max_range > 0 then
      local dx, dz = tx - origin.x, tz - origin.z
      local dist = math.sqrt(dx * dx + dz * dz)
      if dist > max_range then
        local scale = max_range / dist
        tx = origin.x + dx * scale
        tz = origin.z + dz * scale
      end
    end
  end
  local zone = water_zone_at(water_zones, tx, tz)
  if zone ~= nil and finite(zone.SurfaceY) then
    ty = zone.SurfaceY
  end
  return { x = tx, y = ty, z = tz }
end

--- 对给定射线优先做物理碰撞检测；未命中时若给了地面高度 ground_y 则与该水平面求交。
---@param ray any
---@param ground_y number|nil
---@return { x: number, y: number, z: number }|nil
function Aim.raycast_target(ray, ground_y)
  if ray == nil then return nil end
  local ok_hit, target = pcall(function() -- 宿主 PhysicsService 射线检测失败时安全回退
    local origin, direction = ray.Origin, ray.Direction
    if origin == nil or direction == nil then return nil end
    ---@type any 宿主 PhysicsService 不在引擎存根里，按 any 标注
    local physics = game ~= nil and game:GetService("PhysicsService") or nil
    local hit = physics and physics.Raycast and physics:Raycast(origin, direction, nil) or nil
    local p = hit and read_vec3(hit.Position) or nil
    if p ~= nil then return p end
    if finite(ground_y) then
      ---@cast ground_y number
      local o, d = read_vec3(origin), read_vec3(direction)
      if o ~= nil and d ~= nil and d.y < -1e-4 then
        local t = (ground_y - o.y) / d.y
        if finite(t) and t > 0 then
          return { x = o.x + d.x * t, y = ground_y, z = o.z + d.z * t }
        end
      end
    end
    return nil
  end)
  if not ok_hit or type(target) ~= "table" then return nil end
  return read_vec3(target)
end

return Aim
