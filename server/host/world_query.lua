-- L4 服务端引擎世界查询与物理执行端口（归属 L4 server.host）：
-- 集中收口 L2 玩法层所需的引擎服务访问、单位创建、物理射线、碰撞组、刚体变换写+回读确认与动画播放，
-- 所有端口统一返回 `(ok, value_or_reason)` 或 `(ok, reason)`，消除 gameplay/ 层的引擎全局查找与静默 pcall。

local EngineRead = require("common.host.engine_read")
local Number = require("common.rules.number")

local WorldQuery = {}

local fisherman_cache = setmetatable({}, { __mode = "k" })

local function log_warn(tag, detail)
  print("[WorldQuery] " .. tostring(tag) .. ": " .. tostring(detail))
end

--- 安全获取引擎服务。
---@param name string
---@return boolean ok, any service, string? reason
function WorldQuery.get_service(name)
  return EngineRead.get_service(name, "WorldQuery.get_service:" .. tostring(name))
end

--- 解析 World 服务（优先使用显式注入的服务）。
---@param world_svc? any
---@return boolean ok, any world, string? reason
function WorldQuery.get_world(world_svc)
  if world_svc ~= nil then
    return true, world_svc, nil
  end
  return WorldQuery.get_service("World")
end

--- 读取在线玩家列表。
---@param players_svc? any
---@return boolean ok, table players, string? reason
function WorldQuery.players_list(players_svc)
  local svc = players_svc
  if svc == nil then
    local ok_s, resolved, reason_s = WorldQuery.get_service("Players")
    if not ok_s or not resolved then
      return false, {}, reason_s or "missing-players-service"
    end
    svc = resolved
  end
  local ok, list, reason = EngineRead.call_method(svc, "GetPlayers", "WorldQuery.players_list")
  if not ok then
    return false, {}, reason or "read_error"
  end
  if type(list) ~= "table" then
    return false, {}, "invalid-players"
  end
  return true, list, nil
end

--- 经 Players 服务反查角色所属玩家。
---@param players_svc? any
---@param unit any
---@return boolean ok, any player, string? reason
function WorldQuery.player_from_character(players_svc, unit)
  if not EngineRead.is_object(unit) then
    return false, nil, "missing-unit"
  end
  local svc = players_svc
  if svc == nil then
    local ok_s, resolved, reason_s = WorldQuery.get_service("Players")
    if not ok_s or not resolved then
      return false, nil, reason_s or "missing-players-service"
    end
    svc = resolved
  end
  local ok, found, reason = EngineRead.call_method(
    svc, "GetPlayerFromCharacter", "WorldQuery.player_from_character", unit
  )
  if not ok then
    return false, nil, reason or "read_error"
  end
  return true, found, nil
end

--- 安全创建引擎单位。
---@param world_svc? any
---@param kind string
---@param props table
---@param create_fn? fun(kind: string, props: table): any
---@return boolean ok, any unit, string? reason
function WorldQuery.create_unit(world_svc, kind, props, create_fn)
  if type(kind) ~= "string" or kind == "" then
    return false, nil, "invalid-kind"
  end
  if type(create_fn) == "function" then
    local ok, unit = pcall(create_fn, kind, props)
    if not ok then
      log_warn("create_unit(" .. kind .. ")", unit)
      return false, nil, "create-error:" .. tostring(unit)
    end
    if not unit then
      return false, nil, "create-returned-nil"
    end
    return true, unit, nil
  end
  local ok_w, world, reason_w = WorldQuery.get_world(world_svc)
  if not ok_w or not world then
    return false, nil, reason_w or "missing-world"
  end
  local ok, unit = pcall(world.CreateUnit, world, kind, props)
  if not ok then
    log_warn("create_unit(" .. kind .. ")", unit)
    return false, nil, "create-error:" .. tostring(unit)
  end
  if not unit then
    return false, nil, "create-returned-nil"
  end
  return true, unit, nil
end

local function is_pass_through(unit)
  if not EngineRead.is_object(unit) then return false end
  local ok_isa, is_trigger = EngineRead.call_method(unit, "IsA", "WorldQuery.pass_through", "TriggerUnit")
  if ok_isa and is_trigger == true then
    return true
  end
  local ok_col, can_collide = EngineRead.read_field(unit, "CanCollide", "WorldQuery.pass_through")
  return ok_col and can_collide == false
end

--- 物理射线探测实体碰撞（跳过 TriggerUnit 与 CanCollide == false）。
---@param physics_svc? any
---@param origin any
---@param direction any
---@param excluded? table
---@param max_retries? integer
---@return boolean ok, any hit, string? reason
function WorldQuery.raycast_solid(physics_svc, origin, direction, excluded, max_retries)
  if not RaycastParams then
    return false, nil, "missing-raycast-params"
  end
  local svc = physics_svc
  if svc == nil then
    local ok_s, resolved, reason_s = WorldQuery.get_service("PhysicsService")
    if not ok_s or not resolved then
      return false, nil, reason_s or "missing-physics"
    end
    svc = resolved
  end
  local params = RaycastParams.New()
  local filter = {}
  for i, item in ipairs(excluded or {}) do
    filter[i] = item
  end
  for _ = 1, max_retries or 3 do
    params.FilterDescendantsInstances = filter
    local ok, hit, reason = EngineRead.call_method(svc, "Raycast", "WorldQuery.raycast_solid", origin, direction, params)
    if not ok then
      return false, nil, reason or "raycast-error"
    end
    if not hit then
      return false, nil, "no-hit"
    end
    if not is_pass_through(hit.Instance) then
      return true, hit, nil
    end
    filter[#filter + 1] = hit.Instance
  end
  return false, nil, "no-solid-hit"
end

--- 设置双单位互不碰撞。
---@param unit any
---@param other any
---@return boolean ok, string? reason
function WorldQuery.set_no_collision(unit, other)
  if not unit or not other or unit == other then
    return false, "invalid-pair"
  end
  local ok, _, reason = EngineRead.call_method(
    unit, "AddNoCollisionPairWithUnit", "WorldQuery.set_no_collision", other
  )
  if not ok then
    return false, reason or "write_error"
  end
  return true, nil
end

local function write_and_verify(target, field, value, context)
  local ok_w, _, reason_w = EngineRead.write_field(target, field, value, context)
  if not ok_w then
    return false, reason_w or "write_error"
  end
  local ok_r, actual, reason_r = EngineRead.read_field(target, field, context .. ".verify")
  if not ok_r and not (value == nil and reason_r == "missing") then
    return false, reason_r or "verify_read_error"
  end
  if actual ~= value then
    log_warn(context, "回读校验不一致: expected=" .. tostring(value) .. " actual=" .. tostring(actual))
    return false, "verify-failed"
  end
  return true, nil
end

--- 写控制器 LiftedEnabled 并回读确认。
---@param controller any
---@param enabled boolean
---@return boolean ok, string? reason
function WorldQuery.set_lifted_enabled(controller, enabled)
  if not EngineRead.is_object(controller) then
    return false, "missing-controller"
  end
  return write_and_verify(controller, "LiftedEnabled", enabled, "WorldQuery.set_lifted_enabled")
end

--- 写单位 Parent 并回读确认。
---@param unit any
---@param parent any
---@return boolean ok, string? reason
function WorldQuery.set_unit_parent(unit, parent)
  if not EngineRead.is_object(unit) then
    return false, "missing-unit"
  end
  return write_and_verify(unit, "Parent", parent, "WorldQuery.set_unit_parent")
end

--- 写刚体 BodyType 并回读确认。
---@param body any
---@param body_type integer
---@return boolean ok, string? reason
function WorldQuery.set_body_type(body, body_type)
  if not EngineRead.is_object(body) then
    return false, "missing-body"
  end
  return write_and_verify(body, "BodyType", body_type, "WorldQuery.set_body_type")
end

--- 安全写单位 Position。
---@param unit any
---@param pos any
---@return boolean ok, string? reason
function WorldQuery.set_position(unit, pos)
  if not EngineRead.is_object(unit) then
    return false, "missing-unit"
  end
  local ok, _, reason = EngineRead.write_field(unit, "Position", pos, "WorldQuery.set_position")
  if not ok then
    return false, reason or "write_error"
  end
  return true, nil
end

--- 安全写单位 Rotation。
---@param unit any
---@param rot any
---@return boolean ok, string? reason
function WorldQuery.set_rotation(unit, rot)
  if not EngineRead.is_object(unit) then
    return false, "missing-unit"
  end
  local ok, _, reason = EngineRead.write_field(unit, "Rotation", rot, "WorldQuery.set_rotation")
  if not ok then
    return false, reason or "write_error"
  end
  return true, nil
end

local function is_animated_unit(body)
  local ok_fn, isa_fn = pcall(function() return body.IsA end) -- 静默探测 IsA 避免无方法测试桩刷错
  if not ok_fn or type(isa_fn) ~= "function" then
    return false
  end
  local ok_isa, is_anim = pcall(isa_fn, body, "AnimatedUnit") -- 静默识别无刚体速度属性的骨骼动画单位
  return ok_isa and is_anim == true
end

--- 安全写刚体线速度与可选角速度。
---@param body any
---@param linear_vel any
---@param angular_vel? any
---@return boolean ok, string? reason
function WorldQuery.set_velocity(body, linear_vel, angular_vel)
  if not EngineRead.is_object(body) then
    return false, "missing-body"
  end
  if is_animated_unit(body) then
    return false, "animated-unit"
  end
  if linear_vel ~= nil then
    local ok_lin, _, reason_lin = EngineRead.write_field(body, "LinearVelocity", linear_vel, "WorldQuery.set_linear_velocity")
    if not ok_lin then
      return false, reason_lin or "write_error"
    end
  end
  if angular_vel ~= nil then
    local ok_ang, _, reason_ang = EngineRead.write_field(body, "AngularVelocity", angular_vel, "WorldQuery.set_angular_velocity")
    if not ok_ang then
      return false, reason_ang or "write_error"
    end
  end
  return true, nil
end

--- 安全设置角色刚体线速度（L4 窄端口：内部封装 Vector3 构造与字段判空，供玩法层零引擎全局依赖调用）。
---@param character any
---@param vx number
---@param vy number
---@param vz number
---@return boolean ok, string? reason
function WorldQuery.set_character_velocity(character, vx, vy, vz)
  if not EngineRead.is_object(character) then
    return false, "missing-character"
  end
  if not Number.is_finite_number(vx) or not Number.is_finite_number(vy) or not Number.is_finite_number(vz) then
    return false, "invalid-velocity"
  end
  local ok_v, vel, reason_v = EngineRead.new_vector3(vx, vy, vz, "WorldQuery.set_character_velocity")
  if not ok_v or vel == nil then
    return false, reason_v or "vector3-unavailable"
  end
  local ok_lv = EngineRead.read_field(character, "LinearVelocity", "WorldQuery.set_character_velocity")
  if not ok_lv then
    return false, "missing-velocity"
  end
  local ok_w, _, reason_w = EngineRead.write_field(character, "LinearVelocity", vel, "WorldQuery.set_character_velocity")
  if not ok_w then
    return false, reason_w or "write_error"
  end
  return true, nil
end

--- 调用控制器抓举动作。
---@param controller any
---@param body any
---@return boolean ok, string? reason
function WorldQuery.lift_unit(controller, body)
  if not EngineRead.is_object(controller) then
    return false, "missing-controller"
  end
  local ok, _, reason = EngineRead.call_method(controller, "Lift", "WorldQuery.lift_unit", body)
  if not ok then
    return false, reason or "lift-error"
  end
  return true, nil
end

--- 安全读取单位前向向量。
---@param unit any
---@return boolean ok, any forward, string? reason
function WorldQuery.get_forward(unit)
  if not EngineRead.is_object(unit) then
    return false, nil, "missing-unit"
  end
  local ok_r, rot, reason_r = EngineRead.read_field(unit, "Rotation", "WorldQuery.get_forward")
  if not ok_r or not EngineRead.is_object(rot) then
    return false, nil, reason_r or "missing-rotation"
  end
  local ok_f, forward, reason_f = EngineRead.call_method(rot, "GetForward", "WorldQuery.get_forward")
  if not ok_f or not forward then
    return false, nil, reason_f or "forward-error"
  end
  return true, forward, nil
end

--- 安全播放单位动画。
---@param unit any
---@param anim_id any
---@param anim_opts? table
---@return boolean ok, string? reason
function WorldQuery.play_animation(unit, anim_id, anim_opts)
  if not EngineRead.is_object(unit) then
    return false, "missing-unit"
  end
  if anim_id == nil or anim_id == "" then
    return false, "missing-anim"
  end
  local ok_fn, play_fn, reason_fn = EngineRead.read_field(unit, "PlayAnimation", "WorldQuery.play_animation")
  if not ok_fn or type(play_fn) ~= "function" then
    return false, reason_fn or "missing-play-animation"
  end
  local ok_p, err_p = pcall(play_fn, unit, anim_id, anim_opts)
  if not ok_p then
    log_warn("play_animation", err_p)
    return false, "play-error:" .. tostring(err_p)
  end
  return true, nil
end

--- 在世界中按名查找非静态钓鱼佬模型并播放进食动画。
---@param world_svc? any
---@param model_name string
---@param anim_id any
---@return boolean ok, string? reason
function WorldQuery.play_fisherman_eat(world_svc, model_name, anim_id)
  if type(model_name) ~= "string" or model_name == "" then
    return false, "missing-model"
  end
  if not anim_id or anim_id == "" then
    return false, "missing-anim"
  end
  local ok_w, world, reason_w = WorldQuery.get_world(world_svc)
  if not ok_w or not world then
    return false, reason_w or "missing-world"
  end
  local cache = fisherman_cache[world]
  if not cache then
    cache = {}
    fisherman_cache[world] = cache
  end
  local unit = cache[model_name]
  if unit ~= nil then
    local ok_d, destroyed = EngineRead.is_destroyed(unit, "WorldQuery.fisherman_cache")
    if not ok_d or destroyed then
      cache[model_name] = nil
      unit = nil
    end
  end
  if unit == nil then
    local ok_f, found, reason_f = EngineRead.call_method(
      world, "FindFirstChild", "WorldQuery.find_fisherman:" .. model_name, model_name, true
    )
    if not ok_f then
      return false, reason_f or "find-error"
    end
    if found == nil then
      return false, "not-found"
    end
    cache[model_name] = found
    unit = found
  end
  return WorldQuery.play_animation(unit, anim_id)
end

--- 安全销毁单个引擎单位。
---@param unit any
---@return boolean ok, string? reason
function WorldQuery.destroy_unit(unit)
  if unit == nil then
    return false, "missing-unit"
  end
  local ok, _, reason = EngineRead.destroy_unit(unit, "WorldQuery.destroy_unit")
  if not ok then
    return false, reason or "destroy-error"
  end
  return true, nil
end

--- 批量断开连接句柄列表。
---@param conns? table
---@return boolean ok, string? first_reason
function WorldQuery.disconnect_all(conns)
  local ok_all, first_reason = true, nil
  for _, conn in ipairs(conns or {}) do
    local ok, _, reason = EngineRead.disconnect(conn, "WorldQuery.disconnect_all")
    if not ok and ok_all then
      ok_all = false
      first_reason = reason or "disconnect-error"
    end
  end
  return ok_all, first_reason
end

return WorldQuery
