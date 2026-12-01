-- 相机中央瞄准：SE 实测 ViewportPointToRay 吃物理像素而非 [0,1]，(0.5,0.5) 指向左上角；
-- 优先读 (LiveCamera or MainCamera).Rotation:GetForward()，并结合相机位置→玩家枪口做 TPS 视差收敛，
-- 避免高空第三人称俯角相机方向直接平移到胸口高度导致子弹 2m 扎地。
local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")

local Aim = {}

local function finite(n) return type(n) == "number" and n == n and math.abs(n) < math.huge end

local function read_vec(v, has_z)
  if not EngineRead.is_object(v) then return nil end
  local ok, r = pcall(function() return { v.x, v.y, has_z and v.z or 0 } end)
  if not ok or r[1] == nil or r[2] == nil or (has_z and r[3] == nil) then
    ok, r = pcall(function() return { v.X, v.Y, has_z and v.Z or 0 } end)
  end
  if not ok or not (finite(r[1]) and finite(r[2]) and finite(r[3])) then return nil end
  return has_z and { x = r[1], y = r[2], z = r[3] } or { x = r[1], y = r[2] }
end

local function make_vec3(x, y, z)
  return (Vector3 ~= nil and type(Vector3.New) == "function") and Vector3.New(x, y, z) or { x = x, y = y, z = z }
end

local function converge_tps_dir(camera, dir)
  local ok_cam, raw_cpos = pcall(function()
    local live = camera.LiveCamera or camera.MainCamera
    return live and live.Position or nil
  end)
  local cpos = ok_cam and read_vec(raw_cpos, true) or nil
  if not cpos or game == nil then return dir end

  local ok_ch, ch_info = pcall(function()
    ---@type any
    local players = game:GetService("Players")
    local lp = players and players.LocalPlayer
    local char = lp and lp.Character
    return char and { char = char, pos = char.Position } or nil
  end)
  local ch = ok_ch and type(ch_info) == "table" and ch_info.char or nil
  local chpos = ok_ch and type(ch_info) == "table" and read_vec(ch_info.pos, true) or nil
  if not chpos then return dir end

  local range = (GameCfg.Ability and GameCfg.Ability.GunShared and GameCfg.Ability.GunShared.Range) or 30
  local cam_dist = math.sqrt((chpos.x - cpos.x) ^ 2 + (chpos.y - cpos.y) ^ 2 + (chpos.z - cpos.z) ^ 2)
  local ray_len = cam_dist + range

  local aim_pt = nil
  local ok_hit, raw_hit = pcall(function()
    ---@type any
    local physics = game:GetService("PhysicsService")
    if not physics or type(physics.Raycast) ~= "function" then return nil end
    local params
    if RaycastParams ~= nil and type(RaycastParams.New) == "function" then
      local ok_rp, rp = pcall(RaycastParams.New)
      if ok_rp and rp then
        ---@type any
        local filter_list = { ch }
        rp.FilterDescendantsInstances = filter_list
        params = rp
      end
    end
    return physics:Raycast(
      make_vec3(cpos.x, cpos.y, cpos.z),
      make_vec3(dir.x * ray_len, dir.y * ray_len, dir.z * ray_len),
      params
    )
  end)
  if ok_hit and raw_hit ~= nil then
    local ok_p, hp = pcall(function() return raw_hit.Position end)
    if ok_p then aim_pt = read_vec(hp, true) end
  end
  if not aim_pt then
    aim_pt = {
      x = cpos.x + dir.x * ray_len,
      y = cpos.y + dir.y * ray_len,
      z = cpos.z + dir.z * ray_len,
    }
  end

  local mx, my, mz = chpos.x, chpos.y + 1, chpos.z
  local dx, dy, dz = aim_pt.x - mx, aim_pt.y - my, aim_pt.z - mz
  local len = math.sqrt(dx * dx + dy * dy + dz * dz)
  if not finite(len) or len < 0.25 then return dir end
  -- 防止相机射线打在玩家背后遮挡物时子弹反身射向后方
  if (dx * dir.x + dy * dir.y + dz * dir.z) <= 0 then return dir end
  return { x = dx / len, y = dy / len, z = dz / len }
end

local function resolve_dir(camera)
  local ok_l, ldir = pcall(function()
    local live = camera.LiveCamera or camera.MainCamera
    return live and live.Rotation and live.Rotation:GetForward() or nil
  end)
  local dir = ok_l and read_vec(ldir, true) or nil
  if dir then return converge_tps_dir(camera, dir) end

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
