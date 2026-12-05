-- 天使之翼特殊道具模块（L2 server.gameplay）：翅膀外观挂接、重力控制与飞行步进。
local EngineRead = require("common.host.engine_read")
local FlightPath = require("common.rules.flight_path")
local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local SpecialItem = require("common.rules.special_item")
local SpecialItemShared = require("server.gameplay.player_tree.special_item_shared")

local SpecialItemWings = {}

local character_of = SpecialItemShared.character_of
local engine_call = SpecialItemShared.engine_call
local fail = SpecialItemShared.fail
local publish = SpecialItemShared.publish
local rate_limited = SpecialItemShared.rate_limited
local read_position = SpecialItemShared.read_position

--- 切换角色控制器重力开关，并追踪挂起中的重力关闭角色。
---@param env SpecialItemEnv
---@param enabled boolean
---@return boolean
function SpecialItemWings.set_gravity(env, enabled)
  local character = env.gravity_character or character_of(env)
  local ok = engine_call(env, "gravity", character, function()
    local controller = character and character.Controller
    if not controller then error("no-controller") end
    controller.GravityEnabled = enabled
    return true
  end)
  if ok then
    env.gravity_off = not enabled
    env.gravity_character = not enabled and character or nil
  end
  return ok
end

--- 在角色骨骼挂点绑定天使之翼外观。
---@param env SpecialItemEnv
---@param appearance any
---@return boolean
function SpecialItemWings.bind_appearance(env, appearance)
  local wings = GameCfg.Ability.SpecialItem.Wings
  local call_ok, bind_id = engine_call(env, "bind", appearance, function()
    return appearance:BindAppearance(
      wings.AppearanceAssetId,
      Enums.SkeletalSocketType[wings.Socket],
      Vector3.New(wings.Offset.x, wings.Offset.y, wings.Offset.z),
      Quaternion.Identity(),
      Vector3.New(1, 1, 1)
    )
  end)
  local ok = call_ok and type(bind_id) == "number"
  if ok then
    env.wing_bind_id = bind_id
    env.appearance = appearance
  end
  return ok
end

--- 卸载角色上的天使之翼外观挂点。
---@param env SpecialItemEnv
---@param appearance any
function SpecialItemWings.unbind_appearance(env, appearance)
  if not (env.wing_bind_id and appearance) then return end
  local bind_id = env.wing_bind_id
  if engine_call(env, "unbind", appearance, function() return appearance:UnbindAppearance(bind_id) end) then
    env.wing_bind_id = nil
  end
end

--- 推进单次子步的翅膀飞行高度与水平边界裁剪。
---@param env SpecialItemEnv
---@param dt number
function SpecialItemWings.update_flight(env, dt)
  if env.effect ~= "wings" or env.restoring then return end
  local character = character_of(env)
  local pos = read_position(character)
  if not pos then return end
  local wings = GameCfg.Ability.SpecialItem.Wings
  if env.airborne and not env.holding and env.flight_y and pos.y > env.flight_y + wings.LandEpsilon then
    env.airborne = false
  end
  if not env.holding and not env.airborne then
    if env.gravity_off then SpecialItemWings.set_gravity(env, true) end
    env.flight_y, env.flight_ground_y = nil, nil
    publish(env)
    return
  end
  local scene = GameCfg.zone_scene(env.states.zone_id:now(), env.zone_snapshot)
  local bounds = scene and FlightPath.bounds_of(scene, GameCfg.Ability.Flight)
  if not bounds then return end
  if not env.flight_ground_y then env.flight_ground_y = pos.y end
  bounds.ground_y = env.flight_ground_y
  bounds.ceiling_y = math.min(bounds.ceiling_y, env.flight_ground_y + bounds.MaxHeight)
  if not SpecialItemWings.set_gravity(env, false) then return end
  local y, next_airborne = SpecialItem.step_flight_y(wings, { Y = env.flight_y or pos.y, airborne = env.airborne }, env.holding, dt, bounds)
  local x, z = SpecialItem.clamp_xz(bounds, pos.x, pos.z)
  local ok_vec, pos_vec = EngineRead.new_vector3(x, y, z, "SpecialItemPhase.write_position")
  if not (ok_vec and EngineRead.write_field(character, "Position", pos_vec, "SpecialItemPhase.write_position")) then return end
  env.flight_y, env.airborne = y, next_airborne
  if not next_airborne then
    SpecialItemWings.set_gravity(env, true)
    env.flight_y, env.flight_ground_y = nil, nil
  end
  publish(env)
end

--- 按最大子步长切片推进帧内翅膀飞行。
---@param env SpecialItemEnv
---@param dt number
function SpecialItemWings.step_frame(env, dt)
  local step = dt or 0
  local max_step = GameCfg.Ability.SpecialItem.Wings.MaxStepSec
  while step > 1e-9 do
    local slice = math.min(step, max_step)
    SpecialItemWings.update_flight(env, slice)
    step = step - slice
  end
end

--- 处理客户端发起的飞行按住/松开指令。
---@param env SpecialItemEnv
---@param payload table<string, any>
---@return boolean|nil
function SpecialItemWings.handle_fly(env, payload)
  local release = payload.holding ~= true
  if not release and rate_limited(env, Protocol.C2S.SpecialItemAction) then return nil end
  if env.restoring or env.effect ~= "wings" or env.memos.can_act:now() ~= true then
    env.holding = false
    return fail(env, "fly", "not-wings")
  end
  env.holding = payload.holding == true
  return true
end

return SpecialItemWings
