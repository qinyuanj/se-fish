-- 自动摆渡载具引擎载体适配（L4 server.host）：
-- 封装 WorldUnit(Kinematic) + LinearMotorUnit + TriggerUnit 生命周期与双向免碰撞对。
local EngineRead = require("common.host.engine_read")
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
local Number = require("common.rules.number")

local FerryVehicleRig = {}

local function log(...) print("[FerryVehicleRig]", ...) end

---@param v { x: number, y: number, z: number }
---@param ctx string
---@return any
local function to_vec3(v, ctx)
  local ok, vec = EngineRead.new_vector3(v.x, v.y, v.z, ctx)
  return ok and vec or nil
end

---@param yaw number
---@param ctx string
---@return any
local function to_yaw_quat(yaw, ctx)
  local qx, qy, qz, qw = FerryVehicleRules.yaw_to_quat_parts(yaw)
  if qx == nil then return nil end
  local quat = rawget(_G, "Quaternion")
  if type(quat) == "table" then
    if type(quat.New) == "function" then
      local ok, q = pcall(quat.New, qx, qy, qz, qw)
      if ok and q ~= nil then return q end
      if not ok then log("Quaternion.New 构造偏航四元数失败", ctx, tostring(q)) end
    end
    if type(quat.FromEulerAngles) == "function" then
      local ok, q = pcall(quat.FromEulerAngles, 0, yaw, 0)
      if ok and q ~= nil then return q end
      if not ok then log("Quaternion.FromEulerAngles 构造偏航四元数失败", ctx, tostring(q)) end
    end
  end
  return nil
end

---@param name string
---@return any
local function body_type(name)
  if type(Enums) == "table" and type(Enums.BodyType) == "table" and Enums.BodyType[name] ~= nil then
    return Enums.BodyType[name]
  end
  if name == "Kinematic" then return 2 end
  return 0
end

---@param unit any
---@param method string
---@param arg any
---@param ctx string
---@return boolean
local function pair_call(unit, method, arg, ctx)
  if not EngineRead.is_object(unit) or not EngineRead.is_object(arg) then return false end
  local ok = EngineRead.call_method(unit, method, ctx, arg)
  return ok == true
end

---@param world_service any
---@param wall_names string[]
---@param resolved_by_name table<string, any>
---@param walls any[]
---@param deck any
---@param ctx string
---@param warn_missing boolean
local function sync_walls(world_service, wall_names, resolved_by_name, walls, deck, ctx, warn_missing)
  if not EngineRead.is_object(world_service) or type(wall_names) ~= "table" then return end
  if #walls >= #wall_names then return end
  for _, name in ipairs(wall_names) do
    if resolved_by_name[name] == nil then
      local ok, wall = EngineRead.call_method(world_service, "FindFirstChild", "FerryVehicleRig.wall", name, true)
      if ok and wall ~= nil then
        resolved_by_name[name] = wall
        walls[#walls + 1] = wall
        if EngineRead.is_object(deck) then
          pair_call(wall, "AddNoCollisionPairWithUnit", deck, ctx)
        end
      elseif warn_missing then
        log("未找到航线空气墙", name)
      end
    end
  end
end

---@param opts? { world_service?: any, create_unit?: fun(unit_type: string, props: table): any }
---@return table
function FerryVehicleRig.new(opts)
  local cfg_opts = type(opts) == "table" and opts or {}
  local world_service = cfg_opts.world_service
  local create_unit = cfg_opts.create_unit

  local host = {}

  ---@param route_id string
  ---@param plan table
  ---@param callbacks? { on_trigger_enter?: fun(unit: any), on_trigger_exit?: fun(unit: any) }
  ---@return table? boat, string? err
  function host.spawn_boat(_, route_id, plan, callbacks)
    if type(create_unit) ~= "function" then
      log("缺少建点工厂 create_unit", route_id)
      return nil, "missing-create-unit"
    end
    callbacks = type(callbacks) == "table" and callbacks or {}
    local spec = type(plan.vehicle_spec) == "table"
      and plan.vehicle_spec
      or FerryVehicleRules.get_vehicle_spec(plan.vehicle_kind or route_id)
    local start = plan.dock_start
    local ctx = "FerryVehicleRig:" .. tostring(route_id)

    local ok_deck, deck = pcall(create_unit, "WorldUnit", {
      Name = "AutoFerryDeck_" .. route_id,
      RenderMeshId = spec.deck_mesh_id,
      PhysicsMeshId = spec.deck_mesh_id,
      Position = to_vec3(start, ctx),
      Scale = to_vec3(spec.deck_scale, ctx),
      BodyType = body_type("Kinematic"),
      PhysicsActive = true,
      CanCollide = true,
      CanTouch = true,
      ModelVisible = false,
    })
    if not ok_deck or deck == nil then
      log("创建摆渡甲板失败", route_id, tostring(deck))
      return nil, "spawn-deck"
    end

    local hull_props = {
      Name = "AutoFerryHull_" .. route_id,
      Parent = deck,
      RenderMeshId = spec.hull_mesh_id,
      Position = to_vec3({ x = start.x, y = start.y + spec.hull_y_offset, z = start.z }, ctx),
      Scale = to_vec3(spec.hull_scale, ctx),
      BodyType = body_type("None"),
      PhysicsActive = false,
      CanCollide = false,
      CanQuery = false,
      ModelBindParent = true,
      ModelVisible = true,
    }
    if type(spec.hull_skin_id) == "string" and spec.hull_skin_id ~= "" then
      hull_props.SkinId = spec.hull_skin_id
    end
    -- 仅对本地前向与甲板 +Z 存在固定夹角的模型（如摆渡船尖船头朝 -Z）在父甲板零旋转时预补偿 visual_yaw_offset
    if type(spec.visual_yaw_offset) == "number"
        and Number.is_finite_number(spec.visual_yaw_offset)
        and spec.visual_yaw_offset ~= 0 then
      local hull_rot = to_yaw_quat(spec.visual_yaw_offset, ctx)
      if hull_rot ~= nil then hull_props.Rotation = hull_rot end
    end
    local ok_hull, hull = pcall(create_unit, "WorldUnit", hull_props)
    if not ok_hull then
      log("创建摆渡载具外观失败", route_id, tostring(hull))
      hull = nil
    elseif hull ~= nil and type(spec.hull_skin_id) == "string" and spec.hull_skin_id ~= "" then
      local ok_skin, cur_skin = EngineRead.read_field(hull, "SkinId", ctx)
      if not ok_skin or cur_skin ~= spec.hull_skin_id then
        EngineRead.write_field(hull, "SkinId", spec.hull_skin_id, ctx)
      end
    end

    local ok_trig, trigger = pcall(create_unit, "TriggerUnit", {
      Name = "AutoFerryTrigger_" .. route_id,
      Parent = deck,
      Position = to_vec3({ x = start.x, y = start.y + spec.trigger_y_offset, z = start.z }, ctx),
      PhysicsMeshId = spec.deck_mesh_id,
      Scale = to_vec3(spec.trigger_scale, ctx),
      PhysicsActive = true,
      ModelBindParent = true,
      CanTouch = true,
    })
    local conns = {}
    if not ok_trig then
      log("创建摆渡触发器失败", route_id, tostring(trigger))
    elseif trigger ~= nil then
      EngineRead.call_method(trigger, "AddCollisionWithGroup", ctx, "Character")
      if type(callbacks.on_trigger_enter) == "function" then
        local ok_sig, sig = EngineRead.read_field(trigger, "OnTriggerEnter", ctx)
        if ok_sig and sig ~= nil then
          local ok_c, conn = EngineRead.call_method(sig, "Connect", ctx, callbacks.on_trigger_enter)
          if ok_c and conn ~= nil then conns[#conns + 1] = conn end
        end
      end
      if type(callbacks.on_trigger_exit) == "function" then
        local ok_sig, sig = EngineRead.read_field(trigger, "OnTriggerExit", ctx)
        if ok_sig and sig ~= nil then
          local ok_c, conn = EngineRead.call_method(sig, "Connect", ctx, callbacks.on_trigger_exit)
          if ok_c and conn ~= nil then conns[#conns + 1] = conn end
        end
      end
    end

    local ok_motor, motor = pcall(create_unit, "LinearMotorUnit", {
      Name = "AutoFerryMotor_" .. route_id,
      Parent = deck,
      LinearVelocity = to_vec3({ x = 0, y = 0, z = 0 }, ctx),
      Duration = 0.05,
      IsCycle = false,
      BackTracking = false,
    })
    if not ok_motor or motor == nil then
      log("创建摆渡运动器失败", route_id, tostring(motor))
      for _, c in ipairs(conns) do EngineRead.disconnect(c, ctx) end
      EngineRead.destroy_unit(deck, ctx)
      return nil, "spawn-motor"
    end

    local wall_names = type(plan.wall_names) == "table" and plan.wall_names or {}
    local resolved_by_name = {}
    local walls = {}
    -- 启动期场景实体可能尚未完成流式加载，此处先静默尝试，发船与授墙前再惰性补全。
    sync_walls(world_service, wall_names, resolved_by_name, walls, deck, ctx, false)

    local disposed = false
    local current_yaw = 0
    local boat = { deck = deck, hull = hull, motor = motor, trigger = trigger, walls = walls }

    local function ensure_walls(warn_missing)
      if disposed then return end
      sync_walls(world_service, wall_names, resolved_by_name, walls, deck, ctx, warn_missing)
    end

    function boat:is_alive()
      if disposed then return false end
      return self:get_position() ~= nil
    end

    function boat.get_position(_)
      if disposed then return nil end
      local ok_p, pos = EngineRead.read_position(deck, ctx)
      return ok_p and pos or nil
    end

    function boat.set_position(_, pos)
      if disposed or not FerryVehicleRules.is_valid_vec3(pos) then return false end
      local vec = to_vec3(pos, ctx)
      if not vec then return false end
      if type(deck.SetPosition) == "function" then
        return EngineRead.call_method(deck, "SetPosition", ctx, vec) == true
      end
      return EngineRead.write_field(deck, "Position", vec, ctx) == true
    end

    function boat.get_yaw(_)
      return current_yaw
    end

    function boat.set_yaw(_, yaw)
      if disposed or not Number.is_finite_number(yaw) then return false end
      current_yaw = yaw
      local quat = to_yaw_quat(yaw, ctx)
      if quat == nil then return true end
      if type(deck.SetRotation) == "function" then
        return EngineRead.call_method(deck, "SetRotation", ctx, quat) == true
      end
      return EngineRead.write_field(deck, "Rotation", quat, ctx) == true
    end

    function boat.start_segment(_, velocity, duration)
      if disposed or not FerryVehicleRules.is_valid_vec3(velocity) then return false end
      ensure_walls(false)
      local vec = to_vec3(velocity, ctx)
      if not vec then return false end
      EngineRead.call_method(motor, "Stop", ctx)
      local ok_v = EngineRead.write_field(motor, "LinearVelocity", vec, ctx)
      local ok_d = EngineRead.write_field(motor, "Duration", math.max(0.05, duration), ctx)
      local ok_s = EngineRead.call_method(motor, "Start", ctx)
      return ok_v == true and ok_d == true and ok_s == true
    end

    function boat.stop_motion(_)
      if disposed then return false end
      return EngineRead.call_method(motor, "Stop", ctx) == true
    end

    function boat.is_floor_deck(_, character)
      if disposed or not EngineRead.is_object(character) then return false end
      local ok_c, ctrl = EngineRead.read_field(character, "Controller", ctx)
      if not ok_c or not EngineRead.is_object(ctrl) then return false end
      local ok_f, floor = EngineRead.call_method(ctrl, "GetFloor", ctx)
      return ok_f and floor == deck
    end

    function boat.grant_wall_pass(_, character)
      local granted = {}
      if disposed or not EngineRead.is_object(character) then return granted end
      ensure_walls(true)
      for _, wall in ipairs(walls) do
        pair_call(wall, "AddNoCollisionPairWithUnit", character, ctx)
        pair_call(character, "AddNoCollisionPairWithUnit", wall, ctx)
        granted[#granted + 1] = wall
      end
      return granted
    end

    function boat.revoke_wall_pass(_, character, granted_walls)
      if not EngineRead.is_object(character) then return end
      local list = type(granted_walls) == "table" and granted_walls or walls
      for _, wall in ipairs(list) do
        pair_call(wall, "RemoveNoCollisionPairWithUnit", character, ctx)
        pair_call(character, "RemoveNoCollisionPairWithUnit", wall, ctx)
      end
    end

    function boat.destroy(_)
      if disposed then return end
      disposed = true
      for i = #conns, 1, -1 do
        EngineRead.disconnect(conns[i], ctx)
      end
      conns = {}
      for _, wall in ipairs(walls) do
        pair_call(wall, "RemoveNoCollisionPairWithUnit", deck, ctx)
      end
      EngineRead.call_method(motor, "Stop", ctx)
      EngineRead.destroy_unit(deck, ctx)
    end

    -- 子壳与触发器均挂接完成后再统一写入初始停泊朝向，保证 ModelBindParent 零相对旋转偏置。
    if Number.is_finite_number(plan.dock_yaw) then
      boat:set_yaw(plan.dock_yaw)
    end

    return boat, nil
  end

  return host
end

return FerryVehicleRig
