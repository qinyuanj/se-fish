-- 相机中央瞄准：SE 实测 ViewportPointToRay 吃物理像素而非 [0,1]，(0.5,0.5) 指向左上角；
-- 优先读 (LiveCamera or MainCamera).Rotation:GetForward()，缺失时回退 WorldToScreenPoint 与 ViewportPointToRay(0.5,0.5)。
local Aim = {}

local function finite(n) return type(n) == "number" and n == n and math.abs(n) < math.huge end

local function read_vec(v, has_z)
  if type(v) ~= "table" and type(v) ~= "userdata" then return nil end
  local ok, r = pcall(function() return { v.x, v.y, has_z and v.z or 0 } end)
  if not ok or r[1] == nil or r[2] == nil or (has_z and r[3] == nil) then
    ok, r = pcall(function() return { v.X, v.Y, has_z and v.Z or 0 } end)
  end
  if not ok or not (finite(r[1]) and finite(r[2]) and finite(r[3])) then return nil end
  return has_z and { x = r[1], y = r[2], z = r[3] } or { x = r[1], y = r[2] }
end

local function resolve_dir(camera)
  local ok_l, ldir = pcall(function()
    local live = camera.LiveCamera or camera.MainCamera
    return live and live.Rotation and live.Rotation:GetForward() or nil
  end)
  local dir = ok_l and read_vec(ldir, true) or nil
  if dir then return dir end

  local ok_w, wdir = pcall(function()
    local pt = (Vector3 ~= nil and type(Vector3.New) == "function") and Vector3.New(0, 0, 0) or { x = 0, y = 0, z = 0 }
    local sp, on = camera:WorldToScreenPoint(pt)
    if on == false then return nil end
    local c = read_vec(sp, false)
    if not c or c.x <= 0 or c.y <= 0 then return nil end
    local ray = camera:ViewportPointToRay(c.x, c.y)
    return ray and ray.Direction or nil
  end)
  dir = ok_w and read_vec(wdir, true) or nil
  if dir then return dir end

  local ok_v, vdir = pcall(function()
    local ray = camera:ViewportPointToRay(0.5, 0.5)
    return ray and ray.Direction or nil
  end)
  if not ok_v then return nil, vdir end
  return read_vec(vdir, true)
end

function Aim.attack_payload(_)
  local payload = { action = "attack" }
  local camera = game ~= nil and game:GetService("CameraService") or nil
  ---@cast camera CameraService?
  if not camera then return payload end
  local dir, err = resolve_dir(camera)
  if not dir then
    print("[WeaponAim] 读取相机瞄准失败", tostring(err))
    return payload
  end
  payload.aim = dir
  return payload
end

return Aim
