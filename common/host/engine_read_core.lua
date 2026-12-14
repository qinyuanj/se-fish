-- common.engine_read 的内部原语层（L3 支撑层，ADR-0012 / ADR-0033 / ADR-0034，拆分见 #414）：
-- 日志与错误分类、宿主对象判定、字段读写与方法/动作调用的 pcall 安全边界；仅由 common.host.engine_read 依赖。

local NON_OBJECT_TYPES = {
  ["nil"] = true, boolean = true, number = true, string = true, ["function"] = true, thread = true,
}
local MISSING_SENTINEL = {}

local function is_nonempty_str(value)
  return type(value) == "string" and value ~= ""
end

local function parse_context(context)
  if type(context) == "string" then return context, nil end
  if type(context) == "table" then
    local label = context.context or context.tag or ""
    return type(label) == "string" and label or tostring(label), context.logger
  end
  return "", nil
end

local function log_error(operation, reason, context, err)
  local label, logger = parse_context(context)
  local suffix = label ~= "" and (" context=" .. label) or ""
  local message = string.format(
    "[EngineRead] operation=%s reason=%s%s error=%s",
    tostring(operation), tostring(reason), suffix, tostring(err)
  )
  if logger and type(logger.error) == "function" then
    pcall(logger.error, logger, message)
  else
    print(message)
  end
end

local function is_missing_member_error(err)
  local raw = tostring(err or "")
  local lower = raw:lower()
  return raw:find("没有成员", 1, true) ~= nil
    or lower:find("not a valid member", 1, true) ~= nil
    or lower:find("no member", 1, true) ~= nil
end

local function is_destroyed_error(err)
  if is_missing_member_error(err) then return false end
  local raw = tostring(err or "")
  return raw:lower():find("destroyed", 1, true) ~= nil or raw:find("已销毁", 1, true) ~= nil
end

--- 判断值是否为可索引的宿主对象（table、userdata 或 SE 运行时自定义对象类型）。
---@param value any
---@return boolean
local function is_object(value)
  return not NON_OBJECT_TYPES[type(value)]
end

local function check_destroyed_flag(target)
  if not is_object(target) then return false end
  local ok, flag = pcall(function() return target.Destroyed end)
  if ok then return flag == true end
  return is_destroyed_error(flag)
end

local function guard_object(target)
  if not is_object(target) then return "missing" end
  if check_destroyed_flag(target) then return "destroyed" end
  return nil
end

local function fail_access(target, error_reason, context, operation, err)
  if check_destroyed_flag(target) or is_destroyed_error(err) then
    return false, nil, "destroyed"
  end
  log_error(operation, error_reason, context, err)
  return false, nil, error_reason
end

local function read_field_impl(target, field, context, operation)
  if not is_object(target) or not is_nonempty_str(field) then return false, nil, "missing" end
  local ok, value = pcall(function() return target[field] end)
  if not ok then return fail_access(target, "read_error", context, operation, value) end
  if check_destroyed_flag(target) then return false, nil, "destroyed" end
  if value == nil then return false, nil, "missing" end
  return true, value, nil
end

local function read_object_field_impl(target, field, context, operation)
  local ok, value, reason = read_field_impl(target, field, context, operation)
  if not ok then return false, nil, reason end
  local err = guard_object(value)
  if err then return false, nil, err end
  return true, value, nil
end

local function write_field_impl(target, field, value, context, operation)
  if not is_nonempty_str(field) then return false, nil, "missing" end
  local err = guard_object(target)
  if err then return false, nil, err end
  local ok, write_err = pcall(function() target[field] = value end)
  if not ok then return fail_access(target, "write_error", context, operation, write_err) end
  return true, value, nil
end

local function invoke_action_impl(target, error_reason, context, operation, fn)
  local err = guard_object(target)
  if err then return false, nil, err end
  local ok, res = pcall(fn, target)
  if not ok then return fail_access(target, error_reason, context, operation, res) end
  if res == MISSING_SENTINEL then return false, nil, "missing" end
  return true, res, nil
end

local function invoke_method_impl(target, method_name, error_reason, context, operation, ...)
  if not is_nonempty_str(method_name) then return false, nil, "missing" end
  local err = guard_object(target)
  if err then return false, nil, err end
  local ok_fn, fn, reason_fn = read_field_impl(target, method_name, context, operation)
  if not ok_fn then return false, nil, reason_fn end
  if type(fn) ~= "function" then return false, nil, "missing" end
  local ok, res = pcall(fn, target, ...)
  if ok then return true, res, nil end
  return fail_access(target, error_reason, context, operation, res)
end

local function read_member_impl(target, method_name, member_name, context, operation)
  if not is_nonempty_str(member_name) then return false, nil, "missing" end
  local ok, value, reason = invoke_method_impl(
    target, method_name, "read_error", context, operation .. ":" .. member_name, member_name
  )
  if not ok then return false, nil, reason end
  if value == nil then return false, nil, "missing" end
  return true, value, nil
end

local function make_color(rgba)
  if type(rgba) ~= "table" then return nil end
  local color_ctor = rawget(_G, "Color")
  if type(color_ctor) == "table" and type(color_ctor.New) == "function" then
    return color_ctor.New(rgba[1], rgba[2], rgba[3], rgba[4])
  end
  return nil
end

local function make_yaw_rotation(yaw_deg)
  if type(yaw_deg) ~= "number" or yaw_deg == 0 then return nil end
  local quat = rawget(_G, "Quaternion")
  if type(quat) == "table" and type(quat.FromEulerAngles) == "function" then
    return quat.FromEulerAngles(0, math.rad(yaw_deg), 0)
  end
  return nil
end

local EngineReadCore = {
  is_object = is_object,
  is_nonempty_str = is_nonempty_str,
  make_color = make_color,
  make_yaw_rotation = make_yaw_rotation,
  log_error = log_error,
  is_destroyed_error = is_destroyed_error,
  check_destroyed_flag = check_destroyed_flag,
  guard_object = guard_object,
  fail_access = fail_access,
  read_field_impl = read_field_impl,
  read_object_field_impl = read_object_field_impl,
  write_field_impl = write_field_impl,
  invoke_action_impl = invoke_action_impl,
  invoke_method_impl = invoke_method_impl,
  read_member_impl = read_member_impl,
  MISSING_SENTINEL = MISSING_SENTINEL,
}

return EngineReadCore
