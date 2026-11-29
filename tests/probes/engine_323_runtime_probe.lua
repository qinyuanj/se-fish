-- #323 引擎待验证行为运行时探针（纯 Lua 5.4，零外部 require / 零文件 I/O，符合 ADR 0035 exec 沙盒约束）。
--
-- 覆盖范围：
--   1. EggyUnit:SetScale(Vector3.New(3, 3, 3)) 前后碰撞胶囊体、Attachment / SkeletalSocketMount 挂点、
--      相机属性与角色自定义派生属性的采样对比，结束后精确恢复原缩放并清理全部临时节点。
--   2. AnimatedUnit 与 WorldUnit / BasePart / SpaceUnit 的运行时 IsA 继承链、Controller 缺席核实、
--      Liftable 读写与 OnLiftedBegin / OnLiftedEnd 信号连接、动画接口可调用性，以及与 SkeletalSocketMount
--      的双向挂接兼容性探测。
--
-- 复跑方式（试玩态）：
--   服务端完整探测（创建临时挂点与 AnimatedUnit、采样 1x -> 3x -> 还原）：
--     editor-cli exec --platform server --file tests/probes/engine_323_runtime_probe.lua --json
--   客户端相机与本地角色只读采样（对比服务端 SetScale 期间客户端 CurrentCamera 表现）：
--     editor-cli exec --platform client --file tests/probes/engine_323_runtime_probe.lua --json
--   日志收集：
--     editor-cli log grep "PROBE_323:" --play-session <play_session> --max-matches 200

local PREFIX = "PROBE_323:"

local function emit(...)
  local parts = { PREFIX }
  local count = select("#", ...)
  for i = 1, count do
    parts[#parts + 1] = tostring(select(i, ...))
  end
  print(table.concat(parts, " "))
end

local host_game = rawget(_G, "game")
if host_game == nil then
  emit("ABORT", "reason=no_engine_game_global")
  return
end

local function safe_service(name)
  local ok, svc = pcall(function()
    return host_game:GetService(name)
  end)
  if ok then
    return svc
  end
  return nil
end

local function safe_get(obj, key)
  if obj == nil then
    return nil, "nil_object"
  end
  local ok, val = pcall(function()
    return obj[key]
  end)
  if ok then
    return val, nil
  end
  return nil, tostring(val)
end

local function safe_set(obj, key, val)
  if obj == nil then
    return false, "nil_object"
  end
  local ok, err = pcall(function()
    obj[key] = val
  end)
  if ok then
    return true, nil
  end
  return false, tostring(err)
end

local function safe_call(obj, method_name, ...)
  if obj == nil then
    return false, "nil_object"
  end
  local ok_fn, fn = pcall(function()
    return obj[method_name]
  end)
  if not ok_fn or type(fn) ~= "function" then
    return false, "missing_method:" .. tostring(method_name)
  end
  local args = { ... }
  local argc = select("#", ...)
  local ok, r1, r2 = pcall(function()
    return fn(obj, table.unpack(args, 1, argc))
  end)
  if not ok then
    return false, tostring(r1)
  end
  return true, r1, r2
end

local function new_vec3(x, y, z)
  local v3 = rawget(_G, "Vector3")
  if type(v3) == "table" and type(v3.New) == "function" then
    return v3.New(x, y, z)
  elseif type(v3) == "table" and type(v3.new) == "function" then
    return v3.new(x, y, z)
  elseif type(v3) == "function" then
    return v3(x, y, z)
  end
  return { x = x, y = y, z = z }
end

local function read_xyz(v)
  if v == nil then
    return nil
  end
  local x = safe_get(v, "x")
  local y = safe_get(v, "y")
  local z = safe_get(v, "z")
  if type(x) == "number" and type(y) == "number" and type(z) == "number" then
    return x, y, z
  end
  local x1 = safe_get(v, 1)
  local y2 = safe_get(v, 2)
  local z3 = safe_get(v, 3)
  if type(x1) == "number" and type(y2) == "number" and type(z3) == "number" then
    return x1, y2, z3
  end
  return nil
end

local function fmt_vec3(v)
  local x, y, z = read_xyz(v)
  if x == nil then
    return "nil"
  end
  return string.format("(%.3f,%.3f,%.3f)", x, y, z)
end

local function fmt_scalar(v)
  if type(v) == "number" then
    return string.format("%.3f", v)
  end
  return tostring(v)
end

local function read_unit_pos(u)
  local ok, pos = safe_call(u, "GetPosition")
  if ok and pos ~= nil then
    return pos
  end
  return (safe_get(u, "Position"))
end

local function read_unit_scale(u)
  local ok, sc = safe_call(u, "GetScale")
  if ok and sc ~= nil then
    return sc
  end
  return (safe_get(u, "Scale"))
end

local function sample_camera(world, tag)
  local cam = safe_get(world, "CurrentCamera")
  if cam == nil then
    emit("CAMERA", "stage=" .. tag, "present=false")
    return
  end
  local dist = safe_get(cam, "Distance")
  local fov = safe_get(cam, "FieldOfView")
  local mode = safe_get(cam, "Mode")
  local cam_type = safe_get(cam, "CameraType")
  local pos = read_unit_pos(cam)
  local char_beh = safe_get(cam, "CharacterBehaviour")
  emit(
    "CAMERA",
    "stage=" .. tag,
    "present=true",
    "distance=" .. fmt_scalar(dist),
    "fov=" .. fmt_scalar(fov),
    "mode=" .. tostring(mode),
    "camera_type=" .. tostring(cam_type),
    "pos=" .. fmt_vec3(pos),
    "char_behaviour=" .. tostring(char_beh ~= nil)
  )
end

local run_service = safe_service("RunService")
local world = safe_service("World")
local players = safe_service("Players")
local task_svc = safe_service("Task")

if world == nil then
  emit("ABORT", "reason=no_world_service")
  return
end

local ok_is_server, is_server = safe_call(run_service, "IsServer")
if not ok_is_server then
  is_server = true
end

-- 客户端只读分支：采样 LocalPlayer 角色当前缩放与客户端 CurrentCamera 真实参数。
if not is_server then
  local lp = safe_get(players, "LocalPlayer")
  local ch = safe_get(lp, "Character")
  local uid = safe_get(lp, "UserId")
  local sc = read_unit_scale(ch)
  local pos = read_unit_pos(ch)
  local ok_rp, rpos = safe_call(ch, "GetRenderPosition")
  local ok_cd, attr_cd = safe_call(ch, "GetAttribute", "CameraDistance")
  local ok_ir, attr_ir = safe_call(ch, "GetAttribute", "InteractRange")
  emit(
    "CLIENT_CHARACTER",
    "uid=" .. tostring(uid),
    "present=" .. tostring(ch ~= nil),
    "scale=" .. fmt_vec3(sc),
    "pos=" .. fmt_vec3(pos),
    "render_pos=" .. fmt_vec3(ok_rp and rpos or nil),
    "attr_cam_dist=" .. tostring(ok_cd and attr_cd or nil),
    "attr_interact_range=" .. tostring(ok_ir and attr_ir or nil)
  )
  sample_camera(world, "client_snapshot")
  emit("SUMMARY", "realm=client", "status=ok")
  return
end

-- 服务端完整探测分支：所有临时节点与角色缩放修改一律进 cleanups 逆序恢复。
local cleanups = {}
local function push_cleanup(label, fn)
  cleanups[#cleanups + 1] = { label = label, fn = fn }
end

local function run_cleanups()
  for i = #cleanups, 1, -1 do
    local item = cleanups[i]
    local ok, err = pcall(item.fn)
    if not ok then
      emit("CLEANUP_WARN", "step=" .. tostring(item.label), "err=" .. tostring(err))
    end
  end
  cleanups = {}
end

local function create_temp_unit(unit_type, props, label)
  local ok, unit = safe_call(world, "CreateUnit", unit_type, props)
  if not ok or unit == nil then
    emit("CREATE_FAIL", "type=" .. tostring(unit_type), "label=" .. tostring(label), "err=" .. tostring(unit))
    return nil
  end
  push_cleanup("destroy_" .. tostring(label or unit_type), function()
    safe_call(unit, "Destroy")
  end)
  return unit
end

local function wait_step(sec)
  if task_svc ~= nil then
    safe_call(task_svc, "Wait", sec)
  end
end

local function probe_eggy_scale()
  local target = nil
  local target_source = "none"
  local ok_list, list = safe_call(players, "GetPlayers")
  if ok_list and type(list) == "table" and list[1] ~= nil then
    local ch = safe_get(list[1], "Character")
    if ch ~= nil then
      target = ch
      target_source = "player_character"
    end
  end

  if target == nil then
    target = create_temp_unit("EggyUnit", {
      Name = "Probe323_TempEggy",
      Position = new_vec3(0, 25, 0),
      EnableController = true,
      Visible = false,
    }, "temp_eggy")
    target_source = target ~= nil and "temp_eggy_unit" or "none"
  end

  if target == nil then
    emit("EGGY_SCALE", "status=skipped", "reason=no_eggy_unit_available")
    return false
  end

  local orig_scale = read_unit_scale(target)
  local ox, oy, oz = read_xyz(orig_scale)
  ox = ox or 1.0
  oy = oy or 1.0
  oz = oz or 1.0

  push_cleanup("restore_eggy_scale", function()
    safe_call(target, "SetScale", new_vec3(ox, oy, oz))
  end)

  local attach = create_temp_unit("Attachment", {
    Name = "Probe323_Attachment",
    Parent = target,
    Position = new_vec3(0, 1.0, 1.0),
  }, "eggy_attachment")

  local socket_mount = create_temp_unit("SkeletalSocketMount", {
    Name = "Probe323_SocketMount",
    Parent = target,
    SocketName = "origin",
    SocketOffset = new_vec3(0, 1.9, 0),
  }, "eggy_socket_mount")

  local mounted_box = nil
  if socket_mount ~= nil then
    mounted_box = create_temp_unit("WorldUnit", {
      Name = "Probe323_MountedBox",
      Parent = socket_mount,
      RenderMeshId = "official://mesh/7000571",
      PhysicsActive = false,
      GravityEnabled = false,
      CanCollide = false,
      Liftable = false,
    }, "eggy_mounted_box")
  end

  local function sample_eggy(stage)
    local sc = read_unit_scale(target)
    local prop_sc = safe_get(target, "Scale")
    local pos = read_unit_pos(target)
    local size = safe_get(target, "Size")
    local ctrl = safe_get(target, "Controller")
    local cap_h = safe_get(ctrl, "CapsuleHeight")
    local cap_r = safe_get(ctrl, "CapsuleRadius")
    local walk_spd = safe_get(ctrl, "WalkSpeed")
    local ok_cd, attr_cd = safe_call(target, "GetAttribute", "CameraDistance")
    local ok_ir, attr_ir = safe_call(target, "GetAttribute", "InteractRange")
    local att_local = safe_get(attach, "Position")
    local att_world = safe_get(attach, "WorldPosition")
    local sock_off = safe_get(socket_mount, "SocketOffset")
    local box_pos = read_unit_pos(mounted_box)
    emit(
      "EGGY_SCALE",
      "stage=" .. stage,
      "source=" .. target_source,
      "get_scale=" .. fmt_vec3(sc),
      "prop_scale=" .. fmt_vec3(prop_sc),
      "pos=" .. fmt_vec3(pos),
      "size=" .. fmt_vec3(size),
      "capsule_h=" .. fmt_scalar(cap_h),
      "capsule_r=" .. fmt_scalar(cap_r),
      "walk_speed=" .. fmt_scalar(walk_spd),
      "attr_cam_dist=" .. tostring(ok_cd and attr_cd or nil),
      "attr_interact_range=" .. tostring(ok_ir and attr_ir or nil),
      "attach_local=" .. fmt_vec3(att_local),
      "attach_world=" .. fmt_vec3(att_world),
      "socket_offset=" .. fmt_vec3(sock_off),
      "mounted_box_pos=" .. fmt_vec3(box_pos)
    )
    sample_camera(world, "eggy_" .. stage)
  end

  wait_step(0.05)
  sample_eggy("before_1x")

  local ok_set3, set3_err = safe_call(target, "SetScale", new_vec3(3.0, 3.0, 3.0))
  emit("EGGY_SET_SCALE_CALL", "target=3.0", "ok=" .. tostring(ok_set3), "err=" .. tostring(not ok_set3 and set3_err or nil))
  sample_eggy("after_3x_immediate")
  wait_step(0.1)
  sample_eggy("after_3x_stepped")

  local ok_restore, restore_err = safe_call(target, "SetScale", new_vec3(ox, oy, oz))
  emit("EGGY_RESTORE_CALL", "orig=" .. fmt_vec3(orig_scale), "ok=" .. tostring(ok_restore), "err=" .. tostring(not ok_restore and restore_err or nil))
  wait_step(0.05)
  sample_eggy("restored")
  return ok_set3 and ok_restore
end

local function probe_animated_unit()
  local anchor_pos = new_vec3(4, 25, 0)
  local ok_list, list = safe_call(players, "GetPlayers")
  local first_player = (ok_list and type(list) == "table") and list[1] or nil
  local first_char = safe_get(first_player, "Character")
  local char_pos = read_unit_pos(first_char)
  local cx, cy, cz = read_xyz(char_pos)
  if cx ~= nil then
    anchor_pos = new_vec3(cx + 3.0, cy + 1.5, cz)
  end

  local anim_fish = create_temp_unit("AnimatedUnit", {
    Name = "Probe323_AnimFish",
    Position = anchor_pos,
    RenderMeshId = "official://mesh/7000557",
    BodyType = 4,
    PhysicsActive = true,
    Liftable = true,
    Mass = 10,
    GravityEnabled = false,
    CanCollide = false,
  }, "animated_fish")

  if anim_fish == nil then
    emit("ANIMATED_UNIT", "status=failed", "reason=create_unit_returned_nil")
    return false
  end

  local _, isa_anim = safe_call(anim_fish, "IsA", "AnimatedUnit")
  local _, isa_world = safe_call(anim_fish, "IsA", "WorldUnit")
  local _, isa_base = safe_call(anim_fish, "IsA", "BasePart")
  local _, isa_space = safe_call(anim_fish, "IsA", "SpaceUnit")
  local _, isa_eggy = safe_call(anim_fish, "IsA", "EggyUnit")
  local ctrl = safe_get(anim_fish, "Controller")

  local liftable_init = safe_get(anim_fish, "Liftable")
  local ok_w_false = safe_set(anim_fish, "Liftable", false)
  local liftable_after_false = safe_get(anim_fish, "Liftable")
  local ok_w_true = safe_set(anim_fish, "Liftable", true)
  local liftable_after_true = safe_get(anim_fish, "Liftable")

  local body_type = safe_get(anim_fish, "BodyType")
  local phys_active = safe_get(anim_fish, "PhysicsActive")
  local size = safe_get(anim_fish, "Size")

  local sig_begin = safe_get(anim_fish, "OnLiftedBegin")
  local sig_end = safe_get(anim_fish, "OnLiftedEnd")
  local conn_ok = false
  if sig_begin ~= nil then
    local ok_c, conn = safe_call(sig_begin, "Connect", function() end)
    if ok_c and conn ~= nil then
      conn_ok = true
      safe_call(conn, "Disconnect")
    end
  end

  local has_play = type((safe_get(anim_fish, "PlayAnimation"))) == "function"
  local has_stop = type((safe_get(anim_fish, "StopAnimation"))) == "function"
  local ok_state, anim_state = safe_call(anim_fish, "GetAnimationState")
  local is_playing = type(anim_state) == "table" and anim_state.isPlaying or nil

  emit(
    "ANIMATED_UNIT_META",
    "isa_animated=" .. tostring(isa_anim),
    "isa_world=" .. tostring(isa_world),
    "isa_basepart=" .. tostring(isa_base),
    "isa_space=" .. tostring(isa_space),
    "isa_eggy=" .. tostring(isa_eggy),
    "controller=" .. tostring(ctrl),
    "body_type=" .. tostring(body_type),
    "physics_active=" .. tostring(phys_active),
    "size=" .. fmt_vec3(size),
    "liftable_init=" .. tostring(liftable_init),
    "liftable_toggle=" .. tostring(ok_w_false and liftable_after_false == false and ok_w_true and liftable_after_true == true),
    "on_lifted_begin=" .. tostring(sig_begin ~= nil),
    "on_lifted_end=" .. tostring(sig_end ~= nil),
    "signal_connect_ok=" .. tostring(conn_ok),
    "play_fn=" .. tostring(has_play),
    "stop_fn=" .. tostring(has_stop),
    "get_state_ok=" .. tostring(ok_state),
    "is_playing=" .. tostring(is_playing)
  )

  -- 挂点探测 A：在宿主下建 SkeletalSocketMount，把 AnimatedUnit 挂为子级（模拟 FishTree 举鱼挂载）。
  local host_unit = first_char or create_temp_unit("EggyUnit", {
    Name = "Probe323_MountHost",
    Position = anchor_pos,
    EnableController = true,
    Visible = false,
  }, "mount_host")

  local parent_mount_ok = false
  if host_unit ~= nil then
    local host_mount = create_temp_unit("SkeletalSocketMount", {
      Name = "Probe323_FishCarryMount",
      Parent = host_unit,
      SocketName = "origin",
      SocketOffset = new_vec3(0, 1.9, 0),
    }, "fish_carry_mount")
    if host_mount ~= nil then
      local set_p_ok, set_p_err = safe_set(anim_fish, "Parent", host_mount)
      wait_step(0.05)
      local cur_parent = safe_get(anim_fish, "Parent")
      local mounted_pos = read_unit_pos(anim_fish)
      parent_mount_ok = set_p_ok and (cur_parent == host_mount)
      emit(
        "ANIMATED_UNIT_MOUNT_AS_CHILD",
        "set_parent_ok=" .. tostring(set_p_ok),
        "parent_matched=" .. tostring(cur_parent == host_mount),
        "mounted_pos=" .. fmt_vec3(mounted_pos),
        "err=" .. tostring(set_p_err)
      )
      safe_set(anim_fish, "Parent", world)
    end
  end

  -- 挂点探测 B：在 AnimatedUnit 自身下挂 Attachment 与 SkeletalSocketMount。
  local self_attach = create_temp_unit("Attachment", {
    Name = "Probe323_FishSelfAttach",
    Parent = anim_fish,
    Position = new_vec3(0, 0.5, 0),
  }, "fish_self_attach")
  local self_socket = create_temp_unit("SkeletalSocketMount", {
    Name = "Probe323_FishSelfSocket",
    Parent = anim_fish,
    SocketName = "origin",
    SocketOffset = new_vec3(0, 0.5, 0),
  }, "fish_self_socket")
  emit(
    "ANIMATED_UNIT_SELF_MOUNTS",
    "attachment_created=" .. tostring(self_attach ~= nil),
    "attachment_world=" .. fmt_vec3(safe_get(self_attach, "WorldPosition")),
    "socket_mount_created=" .. tostring(self_socket ~= nil)
  )

  -- 可选主动抓举探测：仅当显式置 _G.PROBE_323_ACTIVE_LIFT = true 且存在角色 Controller 时触发。
  if rawget(_G, "PROBE_323_ACTIVE_LIFT") == true and first_char ~= nil then
    local char_ctrl = safe_get(first_char, "Controller")
    if char_ctrl ~= nil then
      local lifted_fired = false
      local ok_c, lift_conn = safe_call(sig_begin, "Connect", function()
        lifted_fired = true
      end)
      if ok_c and lift_conn ~= nil then
        push_cleanup("disconnect_active_lift", function()
          safe_call(lift_conn, "Disconnect")
        end)
      end
      if cx ~= nil then
        safe_set(anim_fish, "Position", new_vec3(cx, cy + 0.5, cz + 1.5))
      end
      safe_set(anim_fish, "CanCollide", true)
      local ok_lift, lift_err = safe_call(char_ctrl, "Lift", anim_fish)
      wait_step(0.25)
      safe_call(char_ctrl, "Throw")
      emit(
        "ANIMATED_UNIT_ACTIVE_LIFT",
        "lift_call_ok=" .. tostring(ok_lift),
        "on_lifted_begin_fired=" .. tostring(lifted_fired),
        "err=" .. tostring(not ok_lift and lift_err or nil)
      )
    end
  end

  return isa_anim == true and isa_world == true and parent_mount_ok
end

local function run_server_suite()
  emit("START", "realm=server")
  local ok_suite, suite_err = xpcall(function()
    local scale_ok = probe_eggy_scale()
    local anim_ok = probe_animated_unit()
    emit(
      "SUMMARY",
      "realm=server",
      "status=ok",
      "eggy_scale_probe=" .. tostring(scale_ok),
      "animated_unit_probe=" .. tostring(anim_ok)
    )
  end, function(err)
    return tostring(err)
  end)
  run_cleanups()
  if not ok_suite then
    emit("SUMMARY", "realm=server", "status=error", "err=" .. tostring(suite_err))
  end
end

if task_svc ~= nil and type((safe_get(task_svc, "Spawn"))) == "function" then
  safe_call(task_svc, "Spawn", run_server_suite)
else
  run_server_suite()
end
