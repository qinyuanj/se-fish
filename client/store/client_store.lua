-- 客户端只读响应式状态仓库（ADR-0032 / #296，归属 L3 client.store）：
-- 外围宿主入口持有 writer，将服务端下行 RemoteEvent 与本地角色位置/钓鱼区传感器归一化写入纯 Spoke State/Trigger；
-- 视图层与旧界面仅持有只读 store，只能通过 s:d / s:subscribe 订阅，无法反向修改仓库内部写入入口。

local Spoke = require("common.packages.spoke.api")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local SpokeClock = require("common.spoke_clock")
local BodyScale = require("common.body_scale")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local ZoneMarkers = require("common.zone_markers")
local EngineRead = require("common.engine_read")

local State = Spoke.State
local Trigger = Spoke.Trigger

local ClientStore = {}

local VALID_SURVIVAL_PHASES = { alive = true, downed = true, rescuing = true, dead = true }

local DEFAULT_CHANNELS = {
  "ItemBarState", "SurvivalState", "PartyState", "CastState", "SpecialItemState",
  "FishCombatState", "LootState", "QuestState", "StoryState", "FerryState",
  "GrillState", "CompendiumState", "RecordsState",
  "ItemBarResult", "SurvivalResult", "PartyResult", "SpecialItemResult",
  "WeaponResult", "LootResult", "InteractResult", "ShopResult",
  "FerryResult", "GrillResult", "LotteryResult", "BlindboxResult",
  "PlatformResult", "GMResult", "DamageNotice", "GarBiteNotice",
  "StoryNotice", "ReelInRE", "CloseReelIn", "OpenScreenRE", "CloseScreenRE",
}

local function freeze_snapshot(value, depth, label)
  if type(value) ~= "table" then return value end
  if depth > 8 then return nil end
  local copy = {}
  for k, v in pairs(value) do
    copy[k] = freeze_snapshot(v, depth + 1, label)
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

local function freeze_table(fields, label)
  return setmetatable({}, {
    __index = fields,
    __newindex = function(_, key)
      error(label .. " 为只读对象，禁止写入字段: " .. tostring(key), 2)
    end,
    __pairs = function() return pairs(fields) end,
    __metatable = false,
  })
end

local function readonly_subscribable(target, label, with_now)
  local fields = {
    subscribe = function(_, fn) return target:subscribe(fn) end,
    unsubscribe = function(_, fn) return target:unsubscribe(fn) end,
  }
  if with_now then
    fields.now = function() return target:now() end
  end
  return freeze_table(fields, label)
end

local function finite_or(value, fallback)
  if Number.is_finite_number(value) then return value end
  return fallback
end

local function position_equals(a, b)
  if a == b then return true end
  local ta, tb = type(a), type(b)
  if (ta ~= "table" and ta ~= "userdata") or (tb ~= "table" and tb ~= "userdata") then return false end
  return a.x == b.x and a.y == b.y and a.z == b.z
end

local function vitals_equals(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  return a.health == b.health and a.max_health == b.max_health
    and a.hunger == b.hunger and a.max_hunger == b.max_hunger
end

local function default_vitals()
  local c = GameCfg.Vitals
  return freeze_snapshot({
    health = c.MaxHealth, max_health = c.MaxHealth,
    hunger = c.MaxHunger, max_hunger = c.MaxHunger,
  }, 0, "ClientStore.vitals")
end

local function default_shop()
  return freeze_snapshot({ purchases = {}, upgrade_levels = {}, upgrade_level = 0 }, 0, "ClientStore.shop")
end

local function normalize_camera_distance(raw)
  local base = GameCfg.Ability.BodyScale.CameraDistance
  if not Number.is_finite_number(raw) or raw <= 0 or not Number.is_finite_number(base) or base <= 0 then
    return nil
  end
  return BodyScale.derive(BodyScale.sanitize(raw / base)).CameraDistance
end

local function sanitize_position(pos)
  if pos == nil then return nil, true end
  local ok, vec = EngineRead.read_vec3(pos, "ClientStore.sanitize_position")
  if not ok or vec == nil then return nil, false end
  return freeze_snapshot({ x = vec.x, y = vec.y, z = vec.z }, 0, "ClientStore.position"), true
end

local ZONE_BOUND_KEYS = { "MinX", "MaxX", "MinZ", "MaxZ" }

local function resolve_zone(pos, zones)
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

local function normalize_survival(payload)
  if type(payload) ~= "table" then return nil end
  local phase = payload.phase
  if type(phase) ~= "string" or not VALID_SURVIVAL_PHASES[phase] then return nil end
  return freeze_snapshot({
    phase = phase,
    endsAt = finite_or(payload.endsAt),
    weakUntil = finite_or(payload.weakUntil),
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
  if type(phase) ~= "string" or not VALID_SURVIVAL_PHASES[phase] then return nil end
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

local function normalize_party(payload)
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
  return freeze_snapshot({
    state = payload.state, partyId = payload.partyId,
    members = members, invite = invite,
    notice = type(payload.notice) == "string" and payload.notice or nil,
  }, 0, "ClientStore.party")
end

local function normalize_table_snapshot(payload)
  if type(payload) ~= "table" then return nil end
  return freeze_snapshot(payload, 0, "ClientStore.Snapshot")
end

local function ok_or_nil(ok, value)
  if ok then return value end
  return nil
end

local function default_host()
  local REUtil = require("common.re_util")
  local Players = game:GetService("Players")
  ---@type any
  local RunService = game:GetService("RunService")
  local World = game:GetService("World")
  return {
    get_re = function(name) return REUtil:get_re(name) end,
    heartbeat = RunService.Heartbeat,
    get_server_time = function()
      local ok, now = EngineRead.call_method(World, "GetServerTime", "ClientStore.default_host.get_server_time")
      return ok and finite_or(now) or nil
    end,
    get_local_player = function()
      return ok_or_nil(EngineRead.read_field(Players, "LocalPlayer", "ClientStore.default_host.get_local_player"))
    end,
    get_local_character = function()
      local ok_p, player = EngineRead.read_field(Players, "LocalPlayer", "ClientStore.default_host.get_local_character")
      if not ok_p then return nil end
      return ok_or_nil(EngineRead.read_character(player, "ClientStore.default_host.get_local_character"))
    end,
    get_local_position = function()
      local ok_p, player = EngineRead.read_field(Players, "LocalPlayer", "ClientStore.default_host.get_local_position")
      if not ok_p then return nil end
      return ok_or_nil(EngineRead.read_player_position(player, "ClientStore.default_host.get_local_position"))
    end,
    read_player_attr = function(player, key)
      return ok_or_nil(EngineRead.read_attribute(player, key, "ClientStore.default_host.read_player_attr"))
    end,
    read_char_attr = function(character, key)
      return ok_or_nil(EngineRead.read_attribute(character, key, "ClientStore.default_host.read_char_attr"))
    end,
    get_player_attr_signal = function(player, key)
      return ok_or_nil(EngineRead.call_method(player, "GetAttributeChangedSignal",
        "ClientStore.default_host.get_player_attr_signal", key))
    end,
    get_zones = function() return ZoneMarkers.Zones end,
  }
end

function ClientStore.default_channels()
  local copy = {}
  for i = 1, #DEFAULT_CHANNELS do copy[i] = DEFAULT_CHANNELS[i] end
  return copy
end

local NIL_STATE_KEYS = {
  "item_bar", "cast", "special_item", "fish_combat", "quest", "story", "ferry", "grill",
  "lottery_result", "blindbox_result", "platform_result", "compendium", "records", "message",
  "gm_result", "zone_id", "zone_name", "local_character", "camera_distance", "active_modal", "modal_payload",
}

local function initial_state_values()
  return {
    connected = false,
    survival = freeze_snapshot({ phase = "alive" }, 0, "ClientStore.survival"),
    party = freeze_snapshot({ state = "none", members = {} }, 0, "ClientStore.party"),
    world_warnings = freeze_snapshot({}, 0, "ClientStore.world_warnings"),
    loot = freeze_snapshot({}, 0, "ClientStore.loot"),
    vitals = default_vitals(),
    coin = 0,
    shop = default_shop(),
    hud_visible = true,
    overlays = freeze_snapshot({}, 0, "ClientStore.overlays"),
  }
end

local function create_states()
  local states = {
    position = State.new("ClientStore.position", nil, position_equals),
    vitals = State.new("ClientStore.vitals", default_vitals(), vitals_equals),
  }
  for key, val in pairs(initial_state_values()) do
    if not states[key] then
      states[key] = State.new("ClientStore." .. key, val)
    end
  end
  for _, key in ipairs(NIL_STATE_KEYS) do
    states[key] = State.new("ClientStore." .. key, nil)
  end
  return states
end

---@param payload any
---@return table|nil
local function normalize_compendium(payload)
  if type(payload) ~= "table" then return nil end
  for _, key in ipairs({ "unlocked", "weights", "catches" }) do
    if payload[key] ~= nil and type(payload[key]) ~= "table" then return nil end
  end
  if payload.total ~= nil and not Number.is_finite_number(payload.total) then return nil end
  return normalize_table_snapshot(payload)
end

---@param payload any
---@return table|nil
local function normalize_records(payload)
  if type(payload) ~= "table" or type(payload.fishId) ~= "string" or payload.fishId == "" then return nil end
  return normalize_table_snapshot(payload)
end

---@param states table<string, table>
---@param normalized table
local function apply_quest_snapshot(states, normalized)
  if type(normalized.notice) == "string" and normalized.notice ~= "" then
    states.message:set(freeze_snapshot({ text = normalized.notice }, 0, "ClientStore.message"))
  end
end

---@param states table<string, table>
---@param normalized table
local function apply_story_snapshot(states, normalized)
  if normalized.read == true and states.active_modal:now() == "story" then
    local current = states.modal_payload:now()
    if type(current) ~= "table" or current.read_key == nil or current.read_key == normalized.read_key then
      states.active_modal:set(nil)
      states.modal_payload:set(nil)
    end
  end
end

---@param states table<string, table>
---@param _ table
---@param payload any
local function apply_item_bar_snapshot(states, _, payload)
  if type(payload) == "table" and Number.is_finite_number(payload.coin) then
    states.coin:set(math.floor(payload.coin))
  end
end

---@param states table<string, table>
---@param cloned any
local function apply_story_notice(states, cloned)
  if type(cloned) ~= "table" then return end
  local story = freeze_snapshot(cloned, 0, "ClientStore.story")
  states.story:set(story)
  states.active_modal:set("story")
  states.modal_payload:set(story)
end

---@param states table<string, table>
---@param _ any
---@param payload any
local function apply_shop_result(states, _, payload)
  if type(payload) ~= "table" then return end
  local previous = states.shop:now()
  local purchases, upgrade_levels = {}, {}
  for k, v in pairs(previous.purchases or {}) do purchases[k] = v end
  for k, v in pairs(previous.upgrade_levels or {}) do upgrade_levels[k] = v end
  local upgrade_level = previous.upgrade_level or 0
  if payload.ok then
    if payload.number then purchases[payload.number] = (purchases[payload.number] or 0) + 1 end
    if payload.kind and payload.level then
      upgrade_levels[payload.kind] = math.max(upgrade_levels[payload.kind] or 0, payload.level)
    end
    if payload.action == "UpgradeStorage" and payload.level then upgrade_level = payload.level end
  end
  states.shop:set(freeze_snapshot({
    purchases = purchases, upgrade_levels = upgrade_levels, upgrade_level = upgrade_level,
  }, 0, "ClientStore.shop"))
  if Number.is_finite_number(payload.coinAfter) then
    states.coin:set(math.floor(payload.coinAfter))
  end
end

local function clone_vec3(v)
  if type(v) == "table" and Number.is_finite_number(v.x) and Number.is_finite_number(v.y) and Number.is_finite_number(v.z) then
    return { x = v.x, y = v.y, z = v.z }
  end
end

local TABLE_SNAPSHOTS = {
  CastState = "cast", SpecialItemState = "special_item", FishCombatState = "fish_combat",
  LootState = "loot", FerryState = "ferry", GrillState = "grill",
  LotteryResult = "lottery_result", BlindboxResult = "blindbox_result",
  PlatformResult = "platform_result", GMResult = "gm_result",
}

local function snapshot_handlers_of(states)
  local map = {
    ItemBarState = { state = states.item_bar, normalize = normalize_table_snapshot, after = apply_item_bar_snapshot },
    SurvivalState = { state = states.survival, normalize = normalize_survival },
    PartyState = { state = states.party, normalize = normalize_party },
    QuestState = { state = states.quest, normalize = normalize_table_snapshot, after = apply_quest_snapshot },
    StoryState = { state = states.story, normalize = normalize_table_snapshot, after = apply_story_snapshot },
    CompendiumState = { state = states.compendium, normalize = normalize_compendium, ordered_seq = true },
    RecordsState = { state = states.records, normalize = normalize_records, ordered_seq = true },
  }
  for channel, key in pairs(TABLE_SNAPSHOTS) do
    map[channel] = { state = states[key], normalize = normalize_table_snapshot }
  end
  return map
end

local function valid_positive(value)
  return Number.is_finite_number(value) and value > 0
end

local function valid_notice(p)
  if type(p) ~= "table" or not Number.is_finite_number(p.fishId)
      or p.fishId == 0 or p.fishId ~= math.floor(p.fishId) then
    return false
  end
  if p.kind == "clear" then return true end
  if p.kind ~= "lock" or (p.width ~= nil and not valid_positive(p.width)) then return false end
  return clone_vec3(p.position) ~= nil and Number.is_finite_number(p.yaw)
    and valid_positive(p.range) and valid_positive(p.duration)
end

local function notice_expired(entry, now)
  return type(entry) ~= "table" or not Number.is_finite_number(entry.expires_at)
    or (Number.is_finite_number(now) and now >= entry.expires_at - 1e-9)
end

local function pruned_warnings(cur, now, exclude_key)
  local next_map = {}
  for k, v in pairs(cur) do
    if k ~= exclude_key and not notice_expired(v, now) then next_map[k] = v end
  end
  return next_map
end

local function apply_gar_bite_notice(states, _, payload, now)
  if not valid_notice(payload) then return end
  local cur = states.world_warnings:now()
  local key = tostring(payload.fishId)
  if payload.kind == "clear" and cur[key] == nil then return end
  local next_map = pruned_warnings(cur, now, key)
  if payload.kind == "lock" then
    local started_at = finite_or(now, 0)
    local function str(v) return type(v) == "string" and v or nil end
    next_map[key] = {
      id = payload.fishId, fishId = payload.fishId, kind = "lock",
      position = clone_vec3(payload.position), yaw = payload.yaw, range = payload.range,
      halfAngleDeg = finite_or(payload.halfAngleDeg), duration = payload.duration,
      shape = str(payload.shape), width = finite_or(payload.width),
      move = str(payload.move), notice = str(payload.notice),
      landingPoint = clone_vec3(payload.landingPoint), flightOrigin = clone_vec3(payload.flightOrigin),
      started_at = started_at, expires_at = started_at + payload.duration,
    }
  end
  states.world_warnings:set(freeze_snapshot(next_map, 0, "ClientStore.world_warnings"))
end

local DISCRETE_HANDLERS = {
  GarBiteNotice = apply_gar_bite_notice,
  StoryNotice = apply_story_notice,
  ShopResult = apply_shop_result,
}

---@param states table<string, table>
---@param clock table
---@param on_server_event table
---@param on_reconnect table
---@return table
local function build_store(states, clock, on_server_event, on_reconnect)
  local fields = {
    clock = freeze_table({
      second = readonly_subscribable(clock.second, "ClientStore.clock.second", true),
      on_second = readonly_subscribable(clock.on_second, "ClientStore.clock.on_second", false),
      on_frame = readonly_subscribable(clock.on_frame, "ClientStore.clock.on_frame", false),
      now = clock.now,
    }, "ClientStore.clock"),
    on_server_event = readonly_subscribable(on_server_event, "ClientStore.on_server_event", false),
    on_reconnect = readonly_subscribable(on_reconnect, "ClientStore.on_reconnect", false),
  }
  for key, state in pairs(states) do
    fields[key] = readonly_subscribable(state, "ClientStore." .. key, true)
  end
  return freeze_table(fields, "ClientStore")
end

---@class ClientStoreBinding: table<string, any>
---@type ClientStoreBinding
local BindingBehavior = {}

---@param self ClientStoreBinding
function BindingBehavior.connect_channels(self)
  local get_re = self.resolved.get_re
  if type(get_re) ~= "function" then return end
  local writer = self.writer
  for _, channel in ipairs(self.channels) do
    local re = get_re(channel)
    local signal = re and re.OnClientEvent
    if signal and type(signal.Connect) == "function" then
      local channel_name = channel
      local conn = signal:Connect(function(payload)
        if not self.disposed then writer:ingest_event(channel_name, payload) end
      end)
      self.connections[#self.connections + 1] = conn
    end
  end
end

local function disconnect_all(list)
  for i = #list, 1, -1 do
    local conn = list[i]
    list[i] = nil
    if conn and type(conn.Disconnect) == "function" then conn:Disconnect() end
  end
end

---@param self ClientStoreBinding
function BindingBehavior.clear_player_attr_conns(self)
  disconnect_all(self.player_attr_conns)
  self.bound_player = nil
end

local function read_attr_number(read_player_attr, player, key)
  if type(read_player_attr) ~= "function" then return nil end
  local v = read_player_attr(player, key)
  return tonumber(v)
end

---@param self ClientStoreBinding
---@param player any
---@param include_coin any
function BindingBehavior.sync_player_vitals(self, player, include_coin)
  local read_player_attr = self.read_player_attr
  if player == nil or type(read_player_attr) ~= "function" then return end
  local c = GameCfg.Vitals
  self.writer:update_vitals({
    health = finite_or(read_attr_number(read_player_attr, player, "Health"), c.MaxHealth),
    max_health = finite_or(read_attr_number(read_player_attr, player, "MaxHealth"), c.MaxHealth),
    hunger = finite_or(read_attr_number(read_player_attr, player, "Hunger"), c.MaxHunger),
    max_hunger = finite_or(read_attr_number(read_player_attr, player, "MaxHunger"), c.MaxHunger),
    coin = include_coin and finite_or(read_attr_number(read_player_attr, player, "FishCoin")) or nil,
  })
end

local VITAL_ATTR_KEYS = { "Health", "MaxHealth", "Hunger", "MaxHunger" }

function BindingBehavior.ensure_player_bound(self, player)
  if player == self.bound_player then return end
  self:clear_player_attr_conns()
  if player == nil then return end
  self.bound_player = player
  if type(self.get_player_attr_signal) == "function" then
    local coin_sig = self.get_player_attr_signal(player, "FishCoin")
    if coin_sig ~= nil and type(coin_sig.Connect) == "function" then
      local conn = coin_sig:Connect(function()
        if self.disposed or self.bound_player ~= player then return end
        local raw = read_attr_number(self.read_player_attr, player, "FishCoin")
        if Number.is_finite_number(raw) then self.writer:set_coin(raw) end
      end)
      self.player_attr_conns[#self.player_attr_conns + 1] = conn
    end
    for _, key in ipairs(VITAL_ATTR_KEYS) do
      local signal = self.get_player_attr_signal(player, key)
      if signal ~= nil and type(signal.Connect) == "function" then
        local conn = signal:Connect(function()
          if not self.disposed and self.bound_player == player then self:sync_player_vitals(player, false) end
        end)
        self.player_attr_conns[#self.player_attr_conns + 1] = conn
      end
    end
  end
  self:sync_player_vitals(player, true)
end

---@param self ClientStoreBinding
function BindingBehavior.connect_heartbeat(self)
  local heartbeat = self.resolved.heartbeat
  if not heartbeat or type(heartbeat.Connect) ~= "function" then return end
  local hb_conn = heartbeat:Connect(function(dt)
    if self.disposed then return end
    if type(self.get_local_player) == "function" then
      self:ensure_player_bound(self.get_local_player())
    end
    local resolved = self.resolved
    local now = type(resolved.get_server_time) == "function" and resolved.get_server_time() or nil
    self.writer:step_clock(dt, now)
    SpokeRuntime.batch(function()
      if type(resolved.get_local_position) == "function" then
        local zones = type(resolved.get_zones) == "function" and resolved.get_zones() or nil
        self.writer:update_spatial(resolved.get_local_position(), zones)
      end
      if type(resolved.get_local_character) == "function" then
        local character = resolved.get_local_character()
        local dist = (character ~= nil and type(resolved.read_char_attr) == "function")
          and (resolved.read_char_attr(character, "CameraDistance") or nil) or nil
        self.writer:update_camera_target(character, dist)
      end
    end)
  end)
  self.connections[#self.connections + 1] = hb_conn
end

---@param self ClientStoreBinding
function BindingBehavior.dispose(self)
  if self.disposed then return end
  self.disposed = true
  if self.writer.active_binding == self then self.writer.active_binding = nil end
  self:clear_player_attr_conns()
  disconnect_all(self.connections)
end

---@class ClientStoreHandle: table<string, any>
---@type ClientStoreHandle
local WriterBehavior = {}

---@param self ClientStoreHandle
---@param flag any
function WriterBehavior.set_connected(self, flag)
  self.states.connected:set(flag == true)
end

local function prune_world_warnings(self)
  local cur, now = self.states.world_warnings:now(), self.clock.now()
  if type(cur) ~= "table" or not Number.is_finite_number(now) then return end
  for _, v in pairs(cur) do
    if notice_expired(v, now) then
      self.states.world_warnings:set(freeze_snapshot(pruned_warnings(cur, now), 0, "ClientStore.world_warnings"))
      return
    end
  end
end

---@param self ClientStoreHandle
---@param dt any
---@param now any
function WriterBehavior.step_clock(self, dt, now)
  local safe_dt = (Number.is_finite_number(dt) and dt >= 0) and dt or 0
  local safe_now = Number.is_finite_number(now) and now or nil
  self.clock:step(safe_dt, safe_now)
  prune_world_warnings(self)
end

---@param self ClientStoreHandle
---@param seconds any
function WriterBehavior.advance_clock(self, seconds)
  self.clock:advance(seconds)
  prune_world_warnings(self)
end

---@param self ClientStoreHandle
---@param channel any
---@param payload any
---@return boolean
function WriterBehavior.ingest_event(self, channel, payload)
  if type(channel) ~= "string" or channel == "" then return false end
  local states = self.states
  local entry = self.snapshot_handlers[channel]
  if entry ~= nil then
    local seq = type(payload) == "table" and finite_or(payload.seq) or nil
    local last = self.snapshot_seq[channel]
    if entry.ordered_seq and seq ~= nil and Number.is_finite_number(last) and seq <= last then
      return false
    end
    local normalized = entry.normalize(payload)
    if normalized == nil then return false end
    if seq ~= nil then self.snapshot_seq[channel] = seq end
    SpokeRuntime.batch(function()
      states.connected:set(true)
      entry.state:set(normalized)
      if entry.after ~= nil then entry.after(states, normalized, payload) end
      self.on_server_event:invoke({ channel = channel, payload = normalized })
    end)
    return true
  end
  local cloned = freeze_snapshot(payload, 0, "ClientStore.Snapshot")
  local discrete = DISCRETE_HANDLERS[channel]
  SpokeRuntime.batch(function()
    states.connected:set(true)
    if discrete ~= nil then discrete(states, cloned, payload, self.clock.now()) end
    self.on_server_event:invoke({ channel = channel, payload = cloned })
  end)
  return true
end

---@param self ClientStoreHandle
---@param position any
---@param zones any
---@return boolean
function WriterBehavior.update_spatial(self, position, zones)
  local clean_pos, valid = sanitize_position(position)
  if not valid then return false end
  local zone_id, zone_name = resolve_zone(clean_pos, zones)
  local states = self.states
  SpokeRuntime.batch(function()
    states.position:set(clean_pos)
    states.zone_id:set(zone_id)
    states.zone_name:set(zone_name)
  end)
  return true
end

---@param self ClientStoreHandle
---@param value any
---@return boolean
function WriterBehavior.set_coin(self, value)
  if not Number.is_finite_number(value) then return false end
  self.states.coin:set(math.floor(value))
  return true
end

---@param self ClientStoreHandle
---@param input any
---@return boolean
function WriterBehavior.update_vitals(self, input)
  if type(input) ~= "table" then return false end
  local states = self.states
  local cur = states.vitals:now()
  local function field(raw, fallback)
    return Number.is_finite_number(raw) and math.floor(raw) or fallback
  end
  local next_vitals = freeze_snapshot({
    health = field(input.health, cur.health),
    max_health = field(input.max_health, cur.max_health),
    hunger = field(input.hunger, cur.hunger),
    max_hunger = field(input.max_hunger, cur.max_hunger),
  }, 0, "ClientStore.vitals")
  SpokeRuntime.batch(function()
    states.vitals:set(next_vitals)
    if Number.is_finite_number(input.coin) then states.coin:set(math.floor(input.coin)) end
  end)
  return true
end

---@param self ClientStoreHandle
---@param character any
---@param raw_distance any
---@return boolean
function WriterBehavior.update_camera_target(self, character, raw_distance)
  local states = self.states
  local normalized = character ~= nil and normalize_camera_distance(raw_distance) or nil
  SpokeRuntime.batch(function()
    states.local_character:set(character)
    states.camera_distance:set(normalized)
  end)
  return true
end

---@param self ClientStoreHandle
---@param flag any
function WriterBehavior.set_hud_visible(self, flag)
  self.states.hud_visible:set(flag == true)
end

---@param self ClientStoreHandle
---@param modal_id any
---@param payload any
function WriterBehavior.open_modal(self, modal_id, payload)
  if type(modal_id) ~= "string" or modal_id == "" then
    error("ClientStore writer:open_modal 需要非空字符串 modal_id", 2)
  end
  local states = self.states
  local cloned = freeze_snapshot(payload, 0, "ClientStore.Snapshot")
  SpokeRuntime.batch(function()
    states.active_modal:set(modal_id)
    states.modal_payload:set(cloned)
  end)
end

---@param self ClientStoreHandle
---@param text any
function WriterBehavior.show_notice(self, text)
  self.states.message:set(freeze_snapshot({ text = text == nil and "" or tostring(text) }, 0, "ClientStore.message"))
end

---@param self ClientStoreHandle
---@param expected_id any
function WriterBehavior.close_modal(self, expected_id)
  local states = self.states
  if expected_id ~= nil and states.active_modal:now() ~= expected_id then return end
  SpokeRuntime.batch(function()
    states.active_modal:set(nil)
    states.modal_payload:set(nil)
  end)
end

---@param self ClientStoreHandle
---@param overlay_id any
---@param active any
function WriterBehavior.set_overlay(self, overlay_id, active)
  if type(overlay_id) ~= "string" or overlay_id == "" then
    error("ClientStore writer:set_overlay 需要非空字符串 overlay_id", 2)
  end
  local flag = active == true
  local current = self.states.overlays:now()
  if (current[overlay_id] == true) == flag then return end
  local next_overlays = {}
  for k, v in pairs(current) do
    if v == true then next_overlays[k] = true end
  end
  next_overlays[overlay_id] = flag and true or nil
  self.states.overlays:set(freeze_snapshot(next_overlays, 0, "ClientStore.overlays"))
end

function WriterBehavior.reset_session(self, reason)
  local states = self.states
  SpokeRuntime.batch(function()
    self.snapshot_seq = {}
    for _, k in ipairs(NIL_STATE_KEYS) do states[k]:set(nil) end
    states.position:set(nil)
    for key, val in pairs(initial_state_values()) do states[key]:set(val) end
    self.on_reconnect:invoke({ reason = reason or "reset" })
  end)
end

---@param self ClientStoreHandle
function WriterBehavior.unbind_host(self)
  local current = self.active_binding
  if current ~= nil then
    self.active_binding = nil
    current:dispose()
  end
end

---@param self ClientStoreHandle
---@param host table|nil
---@return ClientStoreBinding binding
function WriterBehavior.bind_host(self, host)
  self:unbind_host()
  local resolved = host or default_host()
  ---@type ClientStoreBinding
  local binding = {
    writer = self,
    resolved = resolved,
    channels = resolved.channels or DEFAULT_CHANNELS,
    connections = {},
    disposed = false,
    player_attr_conns = {},
    bound_player = nil,
    read_player_attr = resolved.read_player_attr,
    get_player_attr_signal = resolved.get_player_attr_signal,
    get_local_player = resolved.get_local_player,
  }
  for name, method in pairs(BindingBehavior) do binding[name] = method end
  binding:connect_channels()
  if type(resolved.get_local_player) == "function" then
    binding:ensure_player_bound(resolved.get_local_player())
  end
  binding:connect_heartbeat()
  self.active_binding = binding
  return binding
end

---@param options table|nil { clock?: table, initial_now?: number }
---@return table store 只读响应式状态面
---@return table writer 写侧句柄（仅 L1 宿主入口持有）
function ClientStore.new(options)
  options = options or {}
  local clock = options.clock or SpokeClock.new(options.initial_now)
  local states = create_states()
  local on_server_event = Trigger.new("ClientStore.on_server_event")
  local on_reconnect = Trigger.new("ClientStore.on_reconnect")
  local store = build_store(states, clock, on_server_event, on_reconnect)
  ---@type ClientStoreHandle
  local writer = {
    states = states,
    clock = clock,
    snapshot_handlers = snapshot_handlers_of(states),
    snapshot_seq = {},
    active_binding = nil,
    on_server_event = on_server_event,
    on_reconnect = on_reconnect,
  }
  for name, method in pairs(WriterBehavior) do writer[name] = method end
  return store, writer
end

return ClientStore
