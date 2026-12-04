-- 服务端角色体型与三维向量 L4 读取适配器（归属 L4 server.host）：
-- 封装引擎对象属性（InteractRange / Scale）与 Vector3 userdata 归一化，供 L2/L4 消费后转交 L5 BodyScale 纯计算。

local BodyScale = require("common.rules.body_scale")
local EngineRead = require("common.host.engine_read")
local Number = require("common.rules.number")

local BodyRead = {}

local function positive_finite(v)
  return Number.is_finite_number(v) and v > 0 and v or nil
end

--- 安全读取角色属性 InteractRange（仅返回正有限数，否则 nil）。
---@param character any
---@return number|nil
function BodyRead.read_interact_range(character)
  if character == nil then return nil end
  local ok, val = EngineRead.read_attribute(character, "InteractRange", "BodyRead.interact_range")
  if not ok then return nil end
  return positive_finite(val)
end

--- 安全读取角色 Scale.x（仅返回正有限数，否则 nil）。
---@param character any
---@return number|nil
function BodyRead.read_scale_x(character)
  if character == nil then return nil end
  local ok_s, scale = EngineRead.read_field(character, "Scale", "BodyRead.scale")
  if not ok_s or not EngineRead.is_object(scale) then return nil end
  local ok_x, sx = EngineRead.read_field(scale, "x", "BodyRead.scale_x")
  if not ok_x then return nil end
  return positive_finite(sx)
end

--- 安全读取三维向量或部分分量表，归一化为纯 `{ x, y, z }` 表。
---@param value any
---@param context? string
---@return { x?: number, y?: number, z?: number }|nil
function BodyRead.vec3_to_xyz(value, context)
  if not EngineRead.is_object(value) then return nil end
  local tag = context or "BodyRead.vec3_to_xyz"
  local ok, vec, reason = EngineRead.read_vec3(value, tag)
  if ok and vec ~= nil then
    return vec
  end
  if reason ~= "missing" then
    return nil
  end
  local out, any_field = {}, false
  for _, axis in ipairs({ "x", "y", "z" }) do
    local ok_a, v = EngineRead.read_field(value, axis, tag)
    if ok_a and Number.is_finite_number(v) then
      out[axis] = v
      any_field = true
    end
  end
  return any_field and out or nil
end

--- 构造渲染用 Vector3（无引擎 Vector3 时退回纯 `{ x, y, z }` 表）。
---@param x number
---@param y number
---@param z number
---@return any
function BodyRead.make_vec3(x, y, z)
  if Vector3 ~= nil and type(Vector3.New) == "function" then
    return Vector3.New(x, y, z)
  end
  return { x = x, y = y, z = z }
end

--- 安全读取角色当前体型倍率，按 InteractRange -> Scale.x -> Base 回退并钳位。
---@param character any
---@return number
function BodyRead.scale_of(character)
  if character == nil then
    return BodyScale.resolve_scale(nil, nil)
  end
  local interact_range = BodyRead.read_interact_range(character)
  local scale_x = interact_range == nil and BodyRead.read_scale_x(character) or nil
  return BodyScale.resolve_scale(interact_range, scale_x)
end

--- 根据角色当前 InteractRange 计算缩放后的交互半径。
---@param character any
---@param base_radius number
---@return number
function BodyRead.interaction_radius(character, base_radius)
  if character == nil then return base_radius end
  return BodyScale.interaction_radius_from_range(BodyRead.read_interact_range(character), base_radius)
end

--- 优先读 Spoke memos.body_scale 快照，缺失时回退角色属性读取。
---@param memos any
---@param character any
---@return number
function BodyRead.read_memo_or_character(memos, character)
  local sig = type(memos) == "table" and memos.body_scale or nil
  if sig and type(sig.now) == "function" then
    return BodyScale.sanitize(sig:now())
  end
  return BodyRead.scale_of(character)
end

--- 归一化偏移对象（含 Vector3 userdata）并按体型倍率缩放。
---@param offset any
---@param scale any
---@return { x: number, y: number, z: number }
function BodyRead.scale_offset(offset, scale)
  return BodyScale.scale_offset(BodyRead.vec3_to_xyz(offset, "BodyRead.scale_offset"), scale)
end

--- 归一化向量对象（含 Vector3 userdata）或正标量并按体型倍率缩放。
---@param vec any
---@param scale any
---@return { x: number, y: number, z: number }
function BodyRead.scale_vec(vec, scale)
  if Number.is_finite_number(vec) and vec > 0 then
    return BodyScale.scale_vec(vec, scale)
  end
  return BodyScale.scale_vec(BodyRead.vec3_to_xyz(vec, "BodyRead.scale_vec"), scale)
end

return BodyRead
