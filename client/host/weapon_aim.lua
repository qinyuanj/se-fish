-- 相机中央瞄准：SE 实测 ViewportPointToRay 吃物理像素而非 [0,1]，(0.5,0.5) 指向左上角；
-- 优先读 (LiveCamera or MainCamera).Rotation:GetForward()，并结合相机位置→玩家枪口做 TPS 视差收敛，
-- 避免高空第三人称俯角相机方向直接平移到胸口高度导致子弹 2m 扎地。
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")

local Aim = {}

local function finite(n) return type(n) == "number" and n == n and math.abs(n) < math.huge end

local function read_vec(v, has_z)
  if not EngineRead.is_object(v) then return nil end
  local ok, r = pcall(function() return { v.x, v.y, has_z and v.z or 0 } end) -- 兼容引擎 FVector2/FVector3 仅暴露小写或大写分量
  if not ok or r[1] == nil or r[2] == nil or (has_z and r[3] == nil) then
    ok, r = pcall(function() return { v.X, v.Y, has_z and v.Z or 0 } end) -- 兼容引擎 FVector2/FVector3 仅暴露大写分量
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
  end) -- 兼容相机对象缺少 LiveCamera/MainCamera 或 Position 属性时跳过视差收敛
  local cpos = ok_cam and read_vec(raw_cpos, true) or nil
  if not cpos or game == nil then return dir end

  local ok_ch, ch_info = pcall(function()
    ---@type any
    local players = game:GetService("Players")
    local lp = players and players.LocalPlayer
    local char = lp and lp.Character
    return char and { char = char, pos = char.Position } or nil
  end) -- 兼容 Players/LocalPlayer/Character 未就绪或缺少 Position 时跳过视差收敛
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
      local ok_rp, rp = pcall(RaycastParams.New) -- 兼容无 RaycastParams.New 构造器的测试环境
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
  end) -- 宿主 PhysicsService 射线检测不可用时回退相机前向延长点
  if ok_hit and raw_hit ~= nil then
    local ok_p, hp = pcall(function() return raw_hit.Position end) -- 兼容射线命中对象缺少 Position 属性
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
  end) -- 优先读取 LiveCamera/MainCamera 前向矢量，不可用时降级屏幕投影探测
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
  end) -- WorldToScreenPoint 不可用时降级 ViewportPointToRay 兜底
  dir = ok_w and read_vec(wdir, true) or nil
  if dir then return dir end

  local ok_v, vdir = pcall(function()
    local ray = camera:ViewportPointToRay(0.5, 0.5)
    return ray and ray.Direction or nil
  end) -- 兜底射线探测失败时返回错误供调用方 attack_payload 打印日志
  if not ok_v then return nil, vdir end
  return read_vec(vdir, true)
end

local RAYCAST_MAX_DIST = 200

local function read_opt_service(opts, key, service_name)
  if type(opts) == "table" and opts[key] ~= nil then return opts[key] end
  if game == nil or type(game.GetService) ~= "function" then return nil end
  local ok, svc = pcall(function() return game:GetService(service_name) end) -- 宿主服务未就绪时安全降级
  return ok and svc or nil
end

local function clamp_throw_landing(target, origin_pos, range)
  local p = read_vec(target, true)
  if p == nil then return nil end
  local tx, ty, tz = p.x, p.y, p.z
  local origin = read_vec(origin_pos, true)
  if origin ~= nil and finite(range) and range > 0 then
    local dx, dz = tx - origin.x, tz - origin.z
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist > range then
      local scale = range / dist
      tx, tz = origin.x + dx * scale, origin.z + dz * scale
    end
  end
  return { x = tx, y = ty, z = tz }
end

local function raycast_target(ray, ground_y, opts)
  if ray == nil then return nil end
  local ok, target = pcall(function()
    local origin, direction = ray.Origin, ray.Direction
    if origin == nil or direction == nil then return nil end
    local d = read_vec(direction, true)
    ---@type any
    local physics = read_opt_service(opts, "physics_service", "PhysicsService")
    if physics ~= nil and physics.Raycast and d ~= nil then
      local len = math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
      if finite(len) and len > 1e-6 then
        local scale = RAYCAST_MAX_DIST / len
        local hit = physics:Raycast(origin, make_vec3(d.x * scale, d.y * scale, d.z * scale), nil) or nil
        local pos = hit ~= nil and read_vec(hit.Position, true) or nil
        if pos ~= nil then return pos end
      end
    end
    if not finite(ground_y) then return nil end
    ---@cast ground_y number
    local o = read_vec(origin, true)
    if o == nil or d == nil or d.y >= -1e-4 then return nil end
    local t = (ground_y - o.y) / d.y
    if not finite(t) or t <= 0 then return nil end
    return { x = o.x + d.x * t, y = ground_y, z = o.z + d.z * t }
  end) -- 宿主 PhysicsService 射线检测失败时安全回退
  return (ok and type(target) == "table") and read_vec(target, true) or nil
end

---@param camera any
---@return any, any
local function read_live_camera_pose(camera)
  if camera == nil then return nil, nil end
  local ok, pose = pcall(function()
    local live = camera.LiveCamera or camera.MainCamera
    if live == nil then return nil end
    return { pos = live.Position, dir = live.Rotation and live.Rotation:GetForward() or nil }
  end) -- 宿主 LiveCamera/MainCamera 姿态不可读时安全回退
  if not ok or type(pose) ~= "table" or read_vec(pose.pos, true) == nil or read_vec(pose.dir, true) == nil then
    return nil, nil
  end
  return pose.pos, pose.dir
end

local function read_viewport_size(camera)
  local raw_pos, raw_dir = read_live_camera_pose(camera)
  local p, f = read_vec(raw_pos, true), read_vec(raw_dir, true)
  if p == nil or f == nil then return nil end
  local ok, sp = pcall(function()
    return camera:WorldToScreenPoint(make_vec3(p.x + f.x * 10, p.y + f.y * 10, p.z + f.z * 10))
  end) -- 宿主 WorldToScreenPoint 不可用时安全回退
  local center = ok and read_vec(sp, false) or nil
  if center == nil or center.x <= 0 or center.y <= 0 then return nil end
  return { x = center.x * 2, y = center.y * 2 }
end

local function read_eui_size(opts)
  local ok, size = pcall(function()
    local game_ui = (type(opts) == "table" and opts.game_ui) or rawget(_G, "GameUI")
    local root = (type(game_ui) == "table" and type(game_ui.get_ui_root) == "function")
      and game_ui:get_ui_root() or nil
    if root == nil then
      ---@type any
      local players = read_opt_service(opts, "players", "Players")
      local lp = players and players.LocalPlayer or nil
      local pg = lp and lp.PlayerGui or nil
      local mgr = pg and pg.EuiManager or nil
      root = mgr and mgr:GetRootNode() or nil
    end
    return root and root.Size or nil
  end) -- 宿主 EUI 根节点尺寸不可读时安全回退
  local sz = ok and read_vec(size, false) or nil
  if sz == nil or sz.x <= 0 or sz.y <= 0 then return nil end
  return sz
end

local function landing_from_horizontal_direction(origin, direction, range)
  local dir = read_vec(direction, true)
  if dir == nil then return nil end
  local hlen = math.sqrt(dir.x * dir.x + dir.z * dir.z)
  if not finite(hlen) or hlen < 1e-6 then return nil end
  return clamp_throw_landing({
    x = origin.x + (dir.x / hlen) * range, y = origin.y, z = origin.z + (dir.z / hlen) * range,
  }, origin, range)
end

--- 将屏幕/EUI 坐标换算为物理射线并探测 3D 落点坐标。
---@param pos any
---@param ground_y number|nil
---@param opts table|nil
---@return { x: number, y: number, z: number }|nil
function Aim.resolve_aim_target(pos, ground_y, opts)
  local p = read_vec(pos, false)
  if p == nil then return nil end
  local ok_ray, ray = pcall(function() -- 宿主 CameraService 未就绪或射线转换失败时安全回退
    ---@type any
    local camera = read_opt_service(opts, "camera_service", "CameraService")
    if camera == nil then return nil end
    local x_px, y_px = p.x, p.y
    local vp, eui = read_viewport_size(camera), read_eui_size(opts)
    if vp ~= nil and eui ~= nil then
      x_px = p.x * (vp.x / eui.x)
      y_px = (eui.y - p.y) * (vp.y / eui.y)
    end
    return camera:ScreenPointToRay(x_px, y_px, 0)
  end)
  if not ok_ray or ray == nil then return nil end
  return raycast_target(ray, ground_y, opts)
end

--- 未拖动选点时，沿相机前向射线（或角色水平朝向）计算默认投掷落点。
---@param origin_pos any
---@param range number
---@param opts table|nil
---@return { x: number, y: number, z: number }|nil
function Aim.resolve_fallback_throw_target(origin_pos, range, opts)
  local origin = read_vec(origin_pos, true)
  if origin == nil then return nil end
  local ok_cam, cam_ray = pcall(function()
    ---@type any
    local camera = read_opt_service(opts, "camera_service", "CameraService")
    if camera == nil then return nil end
    local live_pos, live_dir = read_live_camera_pose(camera)
    if live_pos ~= nil and live_dir ~= nil then return { Origin = live_pos, Direction = live_dir } end
    return camera:ViewportPointToRay(0.5, 0.5)
  end) -- 宿主 CameraService 默认射线探测失败时安全回退
  if ok_cam and cam_ray ~= nil then
    local hit = raycast_target(cam_ray, origin.y, opts)
    if hit ~= nil then return clamp_throw_landing(hit, origin, range) end
    local from_ray = landing_from_horizontal_direction(origin, cam_ray.Direction, range)
    if from_ray ~= nil then return from_ray end
  end
  local character = type(opts) == "table" and opts.character or nil
  if character == nil then
    local players = read_opt_service(opts, "players", "Players")
    local ok_ch, ch = pcall(function() return players and players.LocalPlayer and players.LocalPlayer.Character or nil end) -- 读取本地角色失败时安全回退 nil
    if ok_ch then character = ch end
  end
  local ok_fwd, raw_fwd = pcall(function() -- 角色朝向不可读时安全回退 nil
    return character and character.Rotation and character.Rotation:GetForward() or nil
  end)
  return landing_from_horizontal_direction(origin, ok_fwd and read_vec(raw_fwd, true) or nil, range)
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
