-- 统一引擎对象读写适配层（L3 支撑层，ADR-0012 / ADR-0033 / ADR-0034）：
-- 所有原语统一返回 `ok, value, reason`（true/value/nil，或 false/nil/"missing"|"destroyed"|"read_error"|"write_error"）。
-- 内部原语在 common.host.engine_read_core（拆分见 #414）。
local Number = require("common.rules.number")
local Core = require("common.host.engine_read_core")

local EngineRead = {
  is_object = Core.is_object,
  make_color = Core.make_color,
  make_yaw_rotation = Core.make_yaw_rotation,
}

local log_error = Core.log_error
local is_destroyed_error = Core.is_destroyed_error
local is_nonempty_str = Core.is_nonempty_str
local guard_object = Core.guard_object
local fail_access = Core.fail_access
local read_field_impl = Core.read_field_impl
local read_object_field_impl = Core.read_object_field_impl
local write_field_impl = Core.write_field_impl
local invoke_action_impl = Core.invoke_action_impl
local invoke_method_impl = Core.invoke_method_impl
local read_member_impl = Core.read_member_impl
local MISSING_SENTINEL = Core.MISSING_SENTINEL

---@param target any
---@param context? string|table
---@return boolean, boolean?, string?
function EngineRead.is_destroyed(target, context)
  if not EngineRead.is_object(target) then return false, nil, "missing" end
  local ok, flag = pcall(function() return target.Destroyed end)
  if ok then return true, flag == true, nil end
  if is_destroyed_error(flag) then return true, true, nil end
  -- 严格测试替身未声明 Destroyed 成员时会报缺成员错，此时视为未销毁；其余异常上报 read_error。
  if tostring(flag or ""):find("没有成员", 1, true) ~= nil then return true, false, nil end
  log_error("is_destroyed", "read_error", context, flag)
  return false, nil, "read_error"
end

---@param target any
---@param field string
---@param context? string|table
---@return boolean, any, string?
function EngineRead.read_field(target, field, context)
  return read_field_impl(target, field, context, "read_field:" .. tostring(field))
end

---@param target any
---@param field string
---@param value any
---@param context? string|table
---@return boolean, any, string?
function EngineRead.write_field(target, field, value, context)
  return write_field_impl(target, field, value, context, "write_field:" .. tostring(field))
end

---@param player any
---@param context? string|table
---@return boolean, any, string?
function EngineRead.read_user_id(player, context)
  return read_field_impl(player, "UserId", context, "read_user_id")
end

---@param player any
---@param context? string|table
---@return boolean
function EngineRead.is_valid_player(player, context)
  local ok = EngineRead.read_user_id(player, context)
  return ok
end

---@param player any
---@param context? string|table
---@return boolean, any, string?
function EngineRead.read_character(player, context)
  return read_object_field_impl(player, "Character", context, "read_character")
end

---@param player any
---@param context? string|table
---@return boolean, any, string?
function EngineRead.read_controller(player, context)
  local ok_ch, character, reason_ch = EngineRead.read_character(player, context)
  if not ok_ch then return false, nil, reason_ch end
  return read_object_field_impl(character, "Controller", context, "read_controller")
end

---@param player any
---@param context? string|table
---@return boolean, number?, string?
function EngineRead.read_health(player, context)
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_controller(player, context)
  if not ok_ctrl or controller == nil then return false, nil, reason_ctrl or "missing" end
  local ok_h, health, reason_h = read_field_impl(controller, "Health", context, "read_health")
  if not ok_h then return false, nil, reason_h end
  if not Number.is_finite_number(health) then
    log_error("read_health", "read_error", context, "non-finite health: " .. tostring(health))
    return false, nil, "read_error"
  end
  return true, health, nil
end

---@param player any
---@param value number
---@param context? string|table
---@return boolean, number?, string?
function EngineRead.write_health(player, value, context)
  if not Number.is_finite_number(value) then
    log_error("write_health", "write_error", context, "non-finite health: " .. tostring(value))
    return false, nil, "write_error"
  end
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_controller(player, context)
  if not ok_ctrl then return false, nil, reason_ctrl end
  return write_field_impl(controller, "Health", value, context, "write_health")
end

local function read_vec_fields(v, is_3d)
  if is_3d then return v.x, v.y, v.z end
  return v.x, v.y
end

local function read_vec(value, context, is_3d)
  local op = is_3d and "read_vec3" or "read_vec2"
  local err = guard_object(value)
  if err then return false, nil, err end
  local ok, x, y, z = pcall(read_vec_fields, value, is_3d)
  if not ok then return fail_access(value, "read_error", context, op, x) end
  if x == nil or y == nil or (is_3d and z == nil) then return false, nil, "missing" end
  if not Number.is_finite_number(x) or not Number.is_finite_number(y)
    or (is_3d and not Number.is_finite_number(z)) then
    log_error(op, "read_error", context, is_3d and "non-finite vec3 component" or "non-finite vec2 component")
    return false, nil, "read_error"
  end
  return true, is_3d and { x = x, y = y, z = z } or { x = x, y = y }, nil
end

---@param value any
---@param context? string|table
---@return boolean, { x: number, y: number }?, string?
function EngineRead.read_vec2(value, context)
  local ok, vec, reason = read_vec(value, context, false)
  ---@cast vec { x: number, y: number }?
  return ok, vec, reason
end

---@param value any
---@param context? string|table
---@return boolean, { x: number, y: number, z: number }?, string?
function EngineRead.read_vec3(value, context)
  local ok, vec, reason = read_vec(value, context, true)
  ---@cast vec { x: number, y: number, z: number }?
  return ok, vec, reason
end

---@param target any
---@param context? string|table
---@return boolean, { x: number, y: number, z: number }?, string?
function EngineRead.read_position(target, context)
  local ok, pos, reason = read_field_impl(target, "Position", context, "read_position")
  if not ok then return false, nil, reason end
  return EngineRead.read_vec3(pos, context)
end

---@param player any
---@param context? string|table
---@return boolean, { x: number, y: number, z: number }?, string?
function EngineRead.read_player_position(player, context)
  local ok_ch, character, reason_ch = EngineRead.read_character(player, context)
  if not ok_ch then return false, nil, reason_ch end
  return EngineRead.read_position(character, context)
end

--- 使用引擎 Vector3.New 构造三维向量；缺失或抛错时不退回普通 Lua table。
---@param x number
---@param y number
---@param z number
---@param context? string|table
---@return boolean, any, string?
function EngineRead.new_vector3(x, y, z, context)
  if not Number.is_finite_number(x) or not Number.is_finite_number(y) or not Number.is_finite_number(z) then
    log_error("new_vector3", "write_error", context, "non-finite coordinates")
    return false, nil, "write_error"
  end
  if Vector3 == nil or type(Vector3.New) ~= "function" then
    log_error("new_vector3", "missing", context, "Vector3.New unavailable")
    return false, nil, "missing"
  end
  local ok, vec = pcall(Vector3.New, x, y, z)
  if not ok or vec == nil then
    log_error("new_vector3", "write_error", context, vec)
    return false, nil, "write_error"
  end
  return true, vec, nil
end

---@param target any
---@param key string
---@param context? string|table
---@return boolean, any, string?
function EngineRead.read_attribute(target, key, context)
  return read_member_impl(target, "GetAttribute", key, context, "read_attribute")
end

---@param target any
---@param key string
---@param value any
---@param context? string|table
---@return boolean, any, string?
function EngineRead.write_attribute(target, key, value, context)
  if not is_nonempty_str(key) then return false, nil, "missing" end
  local ok, _, reason = invoke_method_impl(
    target, "SetAttribute", "write_error", context, "write_attribute:" .. key, key, value
  )
  if not ok then return false, nil, reason end
  return true, value, nil
end

---@param name string
---@param context? string|table
---@return boolean, any, string?
function EngineRead.get_service(name, context)
  if not is_nonempty_str(name) or game == nil then return false, nil, "missing" end
  return read_member_impl(game, "GetService", name, context, "get_service")
end

--- 读取服务器时刻：host.World 作为可注入的 World 服务缓存，缺省时取引擎服务。
---@param host table
---@return number
function EngineRead.server_time(host)
  if host.World == nil then host.World = game:GetService("World") end
  return host.World:GetServerTime()
end

---@param target any
---@param method_name string
---@param context? string|table
---@param ... any
---@return boolean, any, string?
function EngineRead.call_method(target, method_name, context, ...)
  return invoke_method_impl(target, method_name, "read_error", context, "call_method:" .. tostring(method_name), ...)
end

local function run_void_action(target, context, operation, fn)
  local ok, _, reason = invoke_action_impl(target, "write_error", context, operation, fn)
  if not ok then return false, nil, reason end
  return true, true, nil
end

---@param unit any
---@param context? string|table
---@return boolean, boolean?, string?
function EngineRead.destroy_unit(unit, context)
  return run_void_action(unit, context, "destroy_unit", function(u)
    if type(u.Destroy) ~= "function" then return MISSING_SENTINEL end
    u:Destroy()
    return true
  end)
end

---@param conn any
---@param context? string|table
---@return boolean, boolean?, string?
function EngineRead.disconnect(conn, context)
  return run_void_action(conn, context, "disconnect", function(c)
    if type(c.Disconnect) ~= "function" then return MISSING_SENTINEL end
    c:Disconnect()
    return true
  end)
end

return EngineRead
