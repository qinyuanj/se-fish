-- Spoke 相机距离投影视图（ADR-0032 / #297-B，归属 L2 client.views，取代旧 client/LocalAttr.lua）：
-- 订阅只读 ClientStore 的本地角色与归一化 CameraDistance，按角色体型缩放更新 MainCamera.Distance；
-- 若检测到玩家或其它系统手动修改过相机距离则自动让权，角色更换或作用域清理时恢复初始距离。

local Spoke = require("common.packages.spoke.api")
local BodyScale = require("common.body_scale")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State

local CameraZoomView = {}

--- 正有限数值判据：非数字、NaN / ±inf 或非正数一律视为缺失。
---@param value any
---@return boolean
local function is_positive_number(value)
  if not Number.is_finite_number(value) then
    return false
  end
  return value > 0
end

--- 角色自身的归一化相机距离原始值：角色缺失、读取抛错或数值非法一律返回 nil。
---@param character any
---@return number|nil
local function read_character_distance(character)
  if character == nil then
    return nil
  end
  local ok, raw = pcall(function() return character:GetAttribute("CameraDistance") end) -- 角色销毁瞬态读取属性可能抛错，安全忽略
  if not ok or not is_positive_number(raw) then
    return nil
  end
  ---@cast raw number
  return raw
end

--- 目标距离：注入的 preset 优先，其次按角色属性与体型基准换算；任一步缺失返回 nil。
---@param character any
---@param preset_distance any
---@return number|nil
local function resolve_target_distance(character, preset_distance)
  if is_positive_number(preset_distance) then
    return preset_distance
  end
  local raw = read_character_distance(character)
  if raw == nil then
    return nil
  end
  local base = GameCfg.Ability.BodyScale.CameraDistance
  if not is_positive_number(base) then
    return nil
  end
  return BodyScale.derive(BodyScale.sanitize(raw / base)).CameraDistance
end

local function default_get_camera()
  local ok, camera = pcall(function() -- 相机服务未就绪或切换瞬态可能抛错，安全忽略等待下一帧
    local camera_service = game:GetService("CameraService")
    return camera_service and camera_service.MainCamera or nil
  end)
  return ok and camera or nil
end

--- 清空控制器记住的相机 / 角色 / 距离与让权标记。
---@param ctrl table
local function reset_controller(ctrl)
  ctrl.camera = nil
  ctrl.character = nil
  ctrl.last_distance = nil
  ctrl.original_distance = nil
  ctrl.yielded = nil
end

--- 读取相机当前距离：相机缺失或读取抛错返回 nil。
---@param camera any
---@return number|nil
local function read_camera_distance(camera)
  if camera == nil then
    return nil
  end
  local ok, distance = pcall(function() return camera.Distance end) -- 相机销毁瞬态读取可能抛错，安全忽略
  if not ok then
    return nil
  end
  ---@cast distance number
  return distance
end

--- 恢复原始距离后清空字段：只有相机距离仍是本控制器写下的值时才恢复，避免覆盖玩家手动改距。
---@param ctrl table
local function release_controller(ctrl)
  local camera = ctrl.camera
  if camera ~= nil and ctrl.last_distance ~= nil then
    if read_camera_distance(camera) == ctrl.last_distance then
      pcall(function() camera.Distance = ctrl.original_distance end) -- 相机已销毁时恢复距离允许安全忽略
    end
  end
  reset_controller(ctrl)
end

--- 相机或角色变化时重新绑定，并把换绑瞬间的相机距离记为恢复基准。
---@param ctrl table
---@param character any
---@param camera any
---@return boolean rebound 是否发生了换绑
local function rebind_controller(ctrl, character, camera)
  if camera == ctrl.camera and character == ctrl.character then
    return false
  end
  release_controller(ctrl)
  ctrl.camera = camera
  ctrl.character = character
  ctrl.original_distance = read_camera_distance(camera)
  return true
end

--- 归属判据：相机没有跟踪单位，或跟踪的正是本角色。
---@param character any
---@param camera any
---@return boolean
local function owns_character(character, camera)
  if camera.TrackingUnit == nil then
    return true
  end
  return camera.TrackingUnit == character
end

--- 检测玩家或其它系统手动改距：发现即让权，本帧起不再覆写。
---@param ctrl table
---@param camera any
---@return boolean overridden
local function detect_manual_override(ctrl, camera)
  if ctrl.last_distance == nil then
    return false
  end
  if camera.Distance == ctrl.last_distance then
    return false
  end
  ctrl.yielded = true
  return true
end

--- 允许写入距离的前提：角色 / 相机齐全、未让权、归属本角色且未被手动改距。
---@param ctrl table
---@param character any
---@param camera any
---@return boolean
local function can_project(ctrl, character, camera)
  if character == nil or camera == nil then
    return false
  end
  if ctrl.yielded then
    return false
  end
  if not owns_character(character, camera) then
    return false
  end
  return not detect_manual_override(ctrl, camera)
end

--- 写入目标距离并记住写下值；target 缺失时返回 false。
---@param ctrl table
---@param camera any
---@param target number|nil
---@return boolean
local function apply_target_distance(ctrl, camera, target)
  if target == nil then
    return false
  end
  if ctrl.last_distance ~= target then
    camera.Distance = target
    ctrl.last_distance = target
  end
  return true
end

--- 一次刷新：先按相机 / 角色变化换绑，再在允许写入时套用体型缩放后的距离。
---@param ctrl table
---@param character any
---@param camera any
---@param preset_distance any
---@return boolean applied
local function refresh_controller(ctrl, character, camera, preset_distance)
  rebind_controller(ctrl, character, camera)
  if not can_project(ctrl, character, camera) then
    return false
  end
  return apply_target_distance(ctrl, camera, resolve_target_distance(character, preset_distance))
end

--- 创建纯相机投影控制器（无引擎全局耦合，可独立测试与挂载于 Spoke 作用域）。
function CameraZoomView.new_controller()
  local ctrl = {
    camera = nil,
    character = nil,
    last_distance = nil,
    original_distance = nil,
    yielded = nil,
  }

  function ctrl:release()
    release_controller(self)
  end

  function ctrl:refresh(character, camera, preset_distance)
    return refresh_controller(self, character, camera, preset_distance)
  end

  return ctrl
end

--- 同一错误文本只打印一次，恢复成功后清空记录，避免逐帧刷屏。
---@param error_state table { text: string|nil }
---@param err any
local function report_sync_error(error_state, err)
  local text = tostring(err)
  if error_state.text == text then
    return
  end
  error_state.text = text
  print("[CameraZoomView] 相机刷新失败", text)
end

--- 执行一次刷新：捕获异常、按需去重打印，并把让权状态同步进 Spoke.State。
---@param ctrl table
---@param get_camera function
---@param yielded_state table
---@param error_state table
---@param character any
---@param distance any
local function sync_camera(ctrl, get_camera, yielded_state, error_state, character, distance)
  local ok, err = pcall(function()
    ctrl:refresh(character, get_camera(), distance)
  end)
  if ok then
    error_state.text = nil
  else
    report_sync_error(error_state, err)
  end
  local next_yielded = ctrl.yielded == true
  if yielded_state:now() ~= next_yielded then
    yielded_state:set(next_yielded)
  end
end

--- 活跃判据：主界面可见、存在本地角色且尚未让权。
---@param ctx table
---@param ms table MemoScope
---@param yielded_state table
---@return boolean
local function watch_active_now(ctx, ms, yielded_state)
  local hud_visible = ctx.store.hud_visible == nil or ms:d(ctx.store.hud_visible) ~= false
  local character = ms:d(ctx.store.local_character)
  return hud_visible and character ~= nil and ms:d(yielded_state) ~= true
end

--- 活跃期内按帧刷新；没有注入时钟就不订阅，避免根作用域常驻空转。
---@param ps table PhaseScope
---@param ctx table
---@param sync function
local function subscribe_watch(ps, ctx, sync)
  if ctx.clock == nil or ctx.clock.on_frame == nil then
    return
  end
  ps:subscribe(ctx.clock.on_frame, function()
    sync(ctx.store.local_character:now(), ctx.store.camera_distance:now())
  end)
end

--- 挂载到 RootView / Spoke 作用域：响应角色与目标距离变化，并在活跃 Phase 内检测手动改距让权；清理时恢复原始距离。
---@param s table EffectBuilder
---@param ctx table { store, clock, ... }
---@param options table|nil { get_camera?: fun(): any }
function CameraZoomView.mount(s, ctx, options)
  options = options or {}
  local get_camera = options.get_camera or default_get_camera
  local ctrl = CameraZoomView.new_controller()
  local yielded_state = State.new("CameraZoomView.yielded", false)
  local error_state = { text = nil }

  local function sync(character, distance)
    sync_camera(ctrl, get_camera, yielded_state, error_state, character, distance)
  end

  s:effect("CameraZoomProjection", function(es)
    sync(es:d(ctx.store.local_character), es:d(ctx.store.camera_distance))
  end)

  -- 仅在主界面可见、存在本地角色且尚未让权的活跃 Phase 内按需订阅 on_frame，避免根作用域常驻空转
  local watch_active = s:memo("CameraZoomWatchActive", function(ms)
    return watch_active_now(ctx, ms, yielded_state)
  end)

  s:phase("CameraZoomWatchPhase", watch_active, function(ps)
    subscribe_watch(ps, ctx, sync)
  end)

  s:on_cleanup(function()
    ctrl:release()
  end)

  return ctrl
end

--- 返回可供 RootView.mount({ hud = { ... } }) 直接注册的 HUD spec。
function CameraZoomView.spec(options)
  return ViewUtil.hud_spec("CameraZoom", CameraZoomView.mount, options)
end

return CameraZoomView
