-- ClientStore 纯归一化与只读快照原语（归属 L3 client.store，由 client_store 单向引用）。

local BodyScale = require("common.body_scale")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local EngineRead = require("common.engine_read")

local ClientStoreSanitize = {}

ClientStoreSanitize.VALID_SURVIVAL_PHASES = {
  alive = true,
  downed = true,
  rescuing = true,
  dead = true,
}

ClientStoreSanitize.VALID_MENU_TABS = {
  backpack = true,
  compendium = true,
  mall = true,
  squad = true,
  settings = true,
}

---@return table
function ClientStoreSanitize.default_red_dots()
  return ClientStoreSanitize.freeze_snapshot({
    backpack = false,
    compendium = false,
  }, 0, "ClientStore.red_dots")
end

local ZONE_BOUND_KEYS = { "MinX", "MaxX", "MinZ", "MaxZ" }

---@param value any
---@param depth number
---@param label? string
---@return any
function ClientStoreSanitize.freeze_snapshot(value, depth, label)
  if type(value) ~= "table" then return value end
  if depth > 8 then return nil end
  local copy = {}
  for k, v in pairs(value) do
    copy[k] = ClientStoreSanitize.freeze_snapshot(v, depth + 1, label)
  end
  return setmetatable({}, {
    __index = copy,
    __newindex = function(_, key)
      error((label or "ClientStore.Snapshot") .. " 为只读快照，禁止修改字段: " .. tostring(key), 2)
    end,
    __pairs = function() return pairs(copy) end,
    __len = function() return #copy end,
    __metatable = false,
  })
end

---@param fields table<string, any>
---@param label string
---@return table
function ClientStoreSanitize.freeze_table(fields, label)
  return setmetatable({}, {
    __index = fields,
    __newindex = function(_, key)
      error(label .. " 为只读对象，禁止写入字段: " .. tostring(key), 2)
    end,
    __pairs = function() return pairs(fields) end,
    __metatable = false,
  })
end

---@param target table
---@param label string
---@param with_now boolean
---@return table
function ClientStoreSanitize.readonly_subscribable(target, label, with_now)
  local fields = {
    subscribe = function(_, fn) return target:subscribe(fn) end,
    unsubscribe = function(_, fn) return target:unsubscribe(fn) end,
  }
  if with_now then
    fields.now = function() return target:now() end
  end
  return ClientStoreSanitize.freeze_table(fields, label)
end

---@param value any
---@param fallback? any
---@return any
function ClientStoreSanitize.finite_or(value, fallback)
  if Number.is_finite_number(value) then return value end
  return fallback
end

---@param a any
---@param b any
---@return boolean
function ClientStoreSanitize.position_equals(a, b)
  if a == b then return true end
  if not EngineRead.is_object(a) or not EngineRead.is_object(b) then return false end
  return a.x == b.x and a.y == b.y and a.z == b.z
end

---@param a any
---@param b any
---@return boolean
function ClientStoreSanitize.vitals_equals(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  return a.health == b.health and a.max_health == b.max_health
    and a.hunger == b.hunger and a.max_hunger == b.max_hunger
end

---@return table
function ClientStoreSanitize.default_vitals()
  local c = GameCfg.Vitals
  return ClientStoreSanitize.freeze_snapshot({
    health = c.MaxHealth, max_health = c.MaxHealth,
    hunger = c.MaxHunger, max_hunger = c.MaxHunger,
  }, 0, "ClientStore.vitals")
end

---@return table
function ClientStoreSanitize.default_shop()
  return ClientStoreSanitize.freeze_snapshot({
    purchases = {}, upgrade_levels = {}, upgrade_level = 0,
  }, 0, "ClientStore.shop")
end

---@param raw any
---@return number|nil
function ClientStoreSanitize.normalize_camera_distance(raw)
  local base = GameCfg.Ability.BodyScale.CameraDistance
  if not Number.is_finite_number(raw) or raw <= 0 or not Number.is_finite_number(base) or base <= 0 then
    return nil
  end
  return BodyScale.derive(BodyScale.sanitize(raw / base)).CameraDistance
end

---@param pos any
---@return table|nil, boolean
function ClientStoreSanitize.sanitize_position(pos)
  if pos == nil then return nil, true end
  local ok, vec = EngineRead.read_vec3(pos, "ClientStore.sanitize_position")
  if not ok or vec == nil then return nil, false end
  return ClientStoreSanitize.freeze_snapshot({ x = vec.x, y = vec.y, z = vec.z }, 0, "ClientStore.position"), true
end

---@param pos table|nil
---@param zones any
---@return string|nil, string|nil
function ClientStoreSanitize.resolve_zone(pos, zones)
  if pos == nil or type(zones) ~= "table" then return nil, nil end
  for _, zone in ipairs(GameCfg.Zones) do
    local scene = zones[zone.Id]
    local bounds = scene and scene.Boundary
    if type(bounds) == "table" then
      local usable = true
      for _, key in ipairs(ZONE_BOUND_KEYS) do
        if not Number.is_finite_number(bounds[key]) then usable = false break end
      end
      if usable and pos.x >= bounds.MinX and pos.x <= bounds.MaxX
          and pos.z >= bounds.MinZ and pos.z <= bounds.MaxZ then
        return zone.Id, zone.Name
      end
    end
  end
  return nil, nil
end

---@param payload any
---@return table|nil
function ClientStoreSanitize.normalize_survival(payload)
  if type(payload) ~= "table" then return nil end
  local phase = payload.phase
  if type(phase) ~= "string" or not ClientStoreSanitize.VALID_SURVIVAL_PHASES[phase] then return nil end
  return ClientStoreSanitize.freeze_snapshot({
    phase = phase,
    endsAt = ClientStoreSanitize.finite_or(payload.endsAt),
    weakUntil = ClientStoreSanitize.finite_or(payload.weakUntil),
    platformPending = payload.platformPending and true or nil,
  }, 0, "ClientStore.survival")
end

---@param member any
---@return table|nil
local function normalize_party_member(member)
  if type(member) ~= "table"
      or not Number.is_finite_number(member.userId)
      or type(member.name) ~= "string" then
    return nil
  end
  if (member.health ~= nil and not Number.is_finite_number(member.health))
      or (member.max_health ~= nil and not Number.is_finite_number(member.max_health)) then
    return nil
  end
  local phase = member.phase == nil and "alive" or member.phase
  if type(phase) ~= "string" or not ClientStoreSanitize.VALID_SURVIVAL_PHASES[phase] then return nil end
  return {
    userId = member.userId, name = member.name,
    health = member.health, max_health = member.max_health,
    phase = phase, self = member.self == true and true or nil,
  }
end

---@param raw any
---@return table|nil, boolean
local function normalize_party_invite(raw)
  if raw == nil then return nil, true end
  if type(raw) ~= "table"
      or not Number.is_finite_number(raw.fromUserId)
      or not Number.is_finite_number(raw.expiresInSec)
      or raw.expiresInSec < 0
      or (raw.expiresAt ~= nil and not Number.is_finite_number(raw.expiresAt)) then
    return nil, false
  end
  return {
    fromUserId = raw.fromUserId,
    fromName = type(raw.fromName) == "string" and raw.fromName or nil,
    expiresInSec = raw.expiresInSec,
    expiresAt = raw.expiresAt,
  }, true
end

---@param payload any
---@return table|nil
function ClientStoreSanitize.normalize_party(payload)
  if type(payload) ~= "table"
      or (payload.state ~= "none" and payload.state ~= "party")
      or type(payload.members) ~= "table" then
    return nil
  end
  local members = {}
  for i, member in ipairs(payload.members) do
    local normalized = normalize_party_member(member)
    if normalized == nil then return nil end
    members[i] = normalized
  end
  if payload.state == "party" and (not Number.is_finite_number(payload.partyId) or #members < 1) then
    return nil
  end
  local invite, invite_ok = normalize_party_invite(payload.invite)
  if not invite_ok then return nil end
  return ClientStoreSanitize.freeze_snapshot({
    state = payload.state, partyId = payload.partyId,
    members = members, invite = invite,
    notice = type(payload.notice) == "string" and payload.notice or nil,
  }, 0, "ClientStore.party")
end

---@param payload any
---@return table|nil
function ClientStoreSanitize.normalize_table_snapshot(payload)
  if type(payload) ~= "table" then return nil end
  return ClientStoreSanitize.freeze_snapshot(payload, 0, "ClientStore.Snapshot")
end

---@param payload any
---@return table|nil
function ClientStoreSanitize.normalize_compendium(payload)
  if type(payload) ~= "table" then return nil end
  for _, key in ipairs({ "unlocked", "weights", "catches" }) do
    if payload[key] ~= nil and type(payload[key]) ~= "table" then return nil end
  end
  if payload.total ~= nil and not Number.is_finite_number(payload.total) then return nil end
  return ClientStoreSanitize.normalize_table_snapshot(payload)
end

---@param payload any
---@return table|nil
function ClientStoreSanitize.normalize_records(payload)
  if type(payload) ~= "table" or type(payload.fishId) ~= "string" or payload.fishId == "" then return nil end
  return ClientStoreSanitize.normalize_table_snapshot(payload)
end

---@param v any
---@return table|nil
function ClientStoreSanitize.clone_vec3(v)
  if type(v) == "table" and Number.is_finite_number(v.x) and Number.is_finite_number(v.y) and Number.is_finite_number(v.z) then
    return { x = v.x, y = v.y, z = v.z }
  end
  return nil
end

local function valid_positive(value)
  return Number.is_finite_number(value) and value > 0
end

---@param p any
---@return boolean
function ClientStoreSanitize.valid_notice(p)
  if type(p) ~= "table" or not Number.is_finite_number(p.fishId)
      or p.fishId == 0 or p.fishId ~= math.floor(p.fishId) then
    return false
  end
  if p.kind == "clear" then return true end
  if p.kind ~= "lock" or (p.width ~= nil and not valid_positive(p.width)) then return false end
  return ClientStoreSanitize.clone_vec3(p.position) ~= nil and Number.is_finite_number(p.yaw)
    and valid_positive(p.range) and valid_positive(p.duration)
end

---@param entry any
---@param now any
---@return boolean
function ClientStoreSanitize.notice_expired(entry, now)
  return type(entry) ~= "table" or not Number.is_finite_number(entry.expires_at)
    or (Number.is_finite_number(now) and now >= entry.expires_at - 1e-9)
end

---@param cur table
---@param now any
---@param exclude_key? string
---@return table
function ClientStoreSanitize.pruned_warnings(cur, now, exclude_key)
  local next_map = {}
  for k, v in pairs(cur) do
    if k ~= exclude_key and not ClientStoreSanitize.notice_expired(v, now) then next_map[k] = v end
  end
  return next_map
end

return ClientStoreSanitize
