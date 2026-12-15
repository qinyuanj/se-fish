-- 自动摆渡载具引擎载体适配（L4 server.host）：
-- 封装 WorldUnit(Kinematic) + LinearMotorUnit + TriggerUnit 生命周期与双向免碰撞对。
local EngineRead = require("common.host.engine_read")
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")

local FerryVehicleRig = {}

local function log(...) print("[FerryVehicleRig]", ...) end

---@param v { x: number, y: number, z: number }
---@param ctx string
---@return any
local function to_vec3(v, ctx)
  local ok, vec = EngineRead.new_vector3(v.x, v.y, v.z, ctx)
  return ok and vec or nil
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
    local cfg = FerryVehicleRules.Config
    local start = plan.dock_start
    local ctx = "FerryVehicleRig:" .. tostring(route_id)

    local ok_deck, deck = pcall(create_unit, "WorldUnit", {
      Name = "AutoFerryDeck_" .. route_id,
      RenderMeshId = cfg.DeckMeshId,
      PhysicsMeshId = cfg.DeckMeshId,
      Position = to_vec3(start, ctx),
      Scale = to_vec3(cfg.DeckScale, ctx),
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

    local ok_hull, err_hull = pcall(create_unit, "WorldUnit", {
      Name = "AutoFerryHull_" .. route_id,
      Parent = deck,
      RenderMeshId = cfg.HullMeshId,
      Position = to_vec3({ x = start.x, y = start.y + cfg.HullYOffset, z = start.z }, ctx),
      Scale = to_vec3(cfg.HullScale, ctx),
      BodyType = body_type("None"),
      PhysicsActive = false,
      CanCollide = false,
      ModelBindParent = true,
      ModelVisible = true,
    })
    if not ok_hull then log("创建摆渡船壳失败", route_id, tostring(err_hull)) end

    local ok_trig, trigger = pcall(create_unit, "TriggerUnit", {
      Name = "AutoFerryTrigger_" .. route_id,
      Parent = deck,
      Position = to_vec3({ x = start.x, y = start.y + cfg.TriggerYOffset, z = start.z }, ctx),
      PhysicsMeshId = cfg.DeckMeshId,
      Scale = to_vec3(cfg.TriggerScale, ctx),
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
    local boat = { deck = deck, motor = motor, trigger = trigger, walls = walls }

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

    return boat, nil
  end

  return host
end

return FerryVehicleRig
