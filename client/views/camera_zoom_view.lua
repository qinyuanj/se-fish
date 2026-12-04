-- Spoke 相机距离投影视图（ADR-0032 / #297-B，归属 L2 client.views，取代旧 client/LocalAttr.lua）。

local Spoke = require("common.packages.spoke.api")
local BodyScale = require("common.rules.body_scale")
local ClientHostAdapter = require("client.host.host_adapter")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State
local CameraZoomView = {}

local function is_pos_num(value)
  return Number.is_finite_number(value) and value > 0
end

local function read_camera_distance(camera)
  if camera == nil then return nil end
  local ok, distance = pcall(function() return camera.Distance end)
  if not ok then return nil end
  ---@cast distance number
  return distance
end

local function resolve_target_distance(character, preset_distance, read_distance_fn)
  if is_pos_num(preset_distance) then return preset_distance end
  local raw = (read_distance_fn or ClientHostAdapter.read_camera_distance)(character)
  if not is_pos_num(raw) then return nil end
  ---@cast raw number
  local base = GameCfg.Ability.BodyScale.CameraDistance
  if not is_pos_num(base) then return nil end
  return BodyScale.derive(BodyScale.sanitize(raw / base)).CameraDistance
end

---@class CameraZoomController: table<string, any>
---@field camera any
---@field character any
---@field last_distance number|nil
---@field original_distance number|nil
---@field yielded boolean|nil

--- 创建纯相机投影控制器（无引擎全局耦合，可独立测试与挂载于 Spoke 作用域）。
---@param options table|nil { read_camera_distance?: fun(character: any): number|nil }
function CameraZoomView.new_controller(options)
  local read_distance_fn = type(options) == "table" and options.read_camera_distance or nil
  ---@type CameraZoomController
  local ctrl = { camera = nil, character = nil, last_distance = nil, original_distance = nil, yielded = nil }

  function ctrl:release()
    local camera = self.camera
    if camera ~= nil and self.last_distance ~= nil and read_camera_distance(camera) == self.last_distance then
      pcall(function() camera.Distance = self.original_distance end) -- 视图卸载恢复原距时忽略已销毁相机异常
    end
    self.camera, self.character, self.last_distance, self.original_distance, self.yielded = nil, nil, nil, nil, nil
  end

  function ctrl:refresh(character, camera, preset_distance)
    if camera ~= self.camera or character ~= self.character then
      self:release()
      self.camera, self.character, self.original_distance = camera, character, read_camera_distance(camera)
    end
    if character == nil or camera == nil or self.yielded then return false end
    if camera.TrackingUnit ~= nil and camera.TrackingUnit ~= character then return false end
    if self.last_distance ~= nil and camera.Distance ~= self.last_distance then
      self.yielded = true
      return false
    end
    local target = resolve_target_distance(character, preset_distance, read_distance_fn)
    if target == nil then return false end
    if self.last_distance ~= target then
      camera.Distance = target
      self.last_distance = target
    end
    return true
  end

  return ctrl
end

--- 挂载到 RootView / Spoke 作用域：响应角色与目标距离变化，并在活跃 Phase 内检测手动改距让权；清理时恢复原始距离。
---@param s table EffectBuilder
---@param ctx table { store, clock, services?, ... }
---@param options table|nil { get_camera?: fun(): any }
function CameraZoomView.mount(s, ctx, options)
  options = options or {}
  local services = type(ctx) == "table" and ctx.services or nil
  local get_camera = options.get_camera
    or (services and services.get_main_camera)
    or function()
      local cs = services and services.camera_service
      if cs ~= nil then return cs.MainCamera end
      return ClientHostAdapter.get_main_camera()
    end
  local ctrl = CameraZoomView.new_controller({
    read_camera_distance = services and services.read_camera_distance or nil,
  })
  local yielded_state = State.new("CameraZoomView.yielded", false)
  local error_state = { text = nil }

  local function sync(character, distance)
    local ok, err = pcall(function() ctrl:refresh(character, get_camera(), distance) end)
    if ok then
      error_state.text = nil
    else
      local text = tostring(err)
      if error_state.text ~= text then error_state.text = text; print("[CameraZoomView] 相机刷新失败", text) end
    end
    local next_yielded = ctrl.yielded == true
    if yielded_state:now() ~= next_yielded then yielded_state:set(next_yielded) end
  end

  s:effect("CameraZoomProjection", function(es)
    sync(es:d(ctx.store.local_character), es:d(ctx.store.camera_distance))
  end)

  local watch_active = s:memo("CameraZoomWatchActive", function(ms)
    local hud_visible = ctx.store.hud_visible == nil or ms:d(ctx.store.hud_visible) ~= false
    return hud_visible and ms:d(ctx.store.local_character) ~= nil and ms:d(yielded_state) ~= true
  end)

  s:phase("CameraZoomWatchPhase", watch_active, function(ps)
    if ctx.clock == nil or ctx.clock.on_frame == nil then return end
    ps:subscribe(ctx.clock.on_frame, function()
      sync(ctx.store.local_character:now(), ctx.store.camera_distance:now())
    end)
  end)

  s:on_cleanup(function() ctrl:release() end)
  return ctrl
end

--- 返回可供 RootView.mount({ hud = { ... } }) 直接注册的 HUD spec。
function CameraZoomView.spec(options)
  return ViewUtil.hud_spec("CameraZoom", CameraZoomView.mount, options)
end

return CameraZoomView
