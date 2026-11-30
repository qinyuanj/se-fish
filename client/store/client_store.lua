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

local VALID_SURVIVAL_PHASES = {
  alive = true,
  downed = true,
  rescuing = true,
  dead = true,
}

local DEFAULT_CHANNELS = {
  -- 服务端状态快照频道
  "ItemBarState",
  "SurvivalState",
  "PartyState",
  "CastState",
  "SpecialItemState",
  "FishCombatState",
  "LootState",
  "QuestState",
  "StoryState",
  "FerryState",
  "GrillState",
  "CompendiumState",
  "RecordsState",
  -- 离散回执与通知频道
  "ItemBarResult",
  "SurvivalResult",
  "PartyResult",
  "SpecialItemResult",
  "WeaponResult",
  "LootResult",
  "InteractResult",
  "ShopResult",
  "FerryResult",
  "GrillResult",
  "LotteryResult",
  "BlindboxResult",
  "PlatformResult",
  "GMResult",
  "DamageNotice",
  "GarBiteNotice",
  "StoryNotice",
  "ReelInRE",
  "CloseReelIn",
  "OpenScreenRE",
  "CloseScreenRE",
}

local function freeze_snapshot(value, depth, label)
  if type(value) ~= "table" then
    return value
  end
  if depth > 8 then
    return nil
  end
  local copy = {}
  for k, v in pairs(value) do
    copy[k] = freeze_snapshot(v, depth + 1, label)
  end
  return setmetatable({}, {
    __index = copy,
    __newindex = function(_, key)
      error((label or "ClientStore.Snapshot") .. " 为只读快照，禁止修改字段: " .. tostring(key), 2)
    end,
    __pairs = function()
      return pairs(copy)
    end,
    __len = function()
      return #copy
    end,
    __metatable = false,
  })
end

local function clone_value(value, depth)
  return freeze_snapshot(value, depth or 0, "ClientStore.Snapshot")
end

local function freeze_table(fields, label)
  return setmetatable({}, {
    __index = fields,
    __newindex = function(_, key)
      error(label .. " 为只读对象，禁止写入字段: " .. tostring(key), 2)
    end,
    __pairs = function()
      return pairs(fields)
    end,
    __metatable = false,
  })
end

local function readonly_signal(state, label)
  return freeze_table({
    now = function()
      return state:now()
    end,
    subscribe = function(_, fn)
      return state:subscribe(fn)
    end,
    unsubscribe = function(_, fn)
      state:unsubscribe(fn)
    end,
  }, label or "ReadOnlySignal")
end

local function readonly_trigger(trigger, label)
  return freeze_table({
    subscribe = function(_, fn)
      return trigger:subscribe(fn)
    end,
    unsubscribe = function(_, fn)
      trigger:unsubscribe(fn)
    end,
  }, label or "ReadOnlyTrigger")
end

local function readonly_clock(clock)
  return freeze_table({
    second = readonly_signal(clock.second, "ClientStore.clock.second"),
    on_second = readonly_trigger(clock.on_second, "ClientStore.clock.on_second"),
    on_frame = readonly_trigger(clock.on_frame, "ClientStore.clock.on_frame"),
    now = clock.now,
  }, "ClientStore.clock")
end

local function position_equals(a, b)
  if a == b then
    return true
  end
  local ta, tb = type(a), type(b)
  if (ta ~= "table" and ta ~= "userdata") or (tb ~= "table" and tb ~= "userdata") then
    return false
  end
  return a.x == b.x and a.y == b.y and a.z == b.z
end

local function vitals_equals(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  return a.health == b.health
    and a.max_health == b.max_health
    and a.hunger == b.hunger
    and a.max_hunger == b.max_hunger
end

local function default_vitals()
  local c = GameCfg.Vitals
  return freeze_snapshot({
    health = c.MaxHealth,
    max_health = c.MaxHealth,
    hunger = c.MaxHunger,
    max_hunger = c.MaxHunger,
  }, 0, "ClientStore.vitals")
end

local function sanitize_vital_field(raw, fallback)
  if Number.is_finite_number(raw) then
    return math.floor(raw)
  end
  return fallback
end

local function normalize_camera_distance(raw)
  if not Number.is_finite_number(raw) or raw <= 0 then
    return nil
  end
  local base = GameCfg.Ability.BodyScale.CameraDistance
  if not Number.is_finite_number(base) or base <= 0 then
    return nil
  end
  return BodyScale.derive(BodyScale.sanitize(raw / base)).CameraDistance
end

local function sanitize_position(pos)
  if pos == nil then
    return nil, true
  end
  local ok, vec = EngineRead.read_vec3(
    pos,
    "ClientStore.sanitize_position"
  )
  if not ok or vec == nil then
    return nil, false
  end
  return freeze_snapshot({
    x = vec.x,
    y = vec.y,
    z = vec.z,
  }, 0, "ClientStore.position"), true
end

--- 有限数才保留，否则退化成 nil（可选字段用）。
local function finite_or_nil(value)
  if Number.is_finite_number(value) then return value end
end

--- 有限数才保留，否则用兜底值。
local function finite_or(value, fallback)
  if Number.is_finite_number(value) then return value end
  return fallback
end

--- 字符串才保留，否则退化成 nil（可选字段用）。
local function string_or_nil(value)
  if type(value) == "string" then return value end
end

--- true 才保留，其余退化成 nil。
local function true_or_nil(value)
  if value == true then return true end
end

--- 场景边界四个角都必须是有限数，否则这块几何不可用。
local ZONE_BOUND_KEYS = { "MinX", "MaxX", "MinZ", "MaxZ" }

local function bounds_usable(bounds)
  if type(bounds) ~= "table" then return false end
  for _, key in ipairs(ZONE_BOUND_KEYS) do
    if not Number.is_finite_number(bounds[key]) then return false end
  end
  return true
end

--- 读场景边界：场景缺失或几何不完整都算读不到。
local function zone_bounds_of(zones, zone_id)
  local scene = zones[zone_id]
  local bounds = scene and scene.Boundary
  if not bounds_usable(bounds) then return nil end
  return bounds
end

--- 点是否落在该边界内。
local function bounds_contain(bounds, pos)
  return pos.x >= bounds.MinX and pos.x <= bounds.MaxX
    and pos.z >= bounds.MinZ and pos.z <= bounds.MaxZ
end

--- 命中判定：边界可用且包含该点。
local function zone_contains(zones, zone, pos)
  local bounds = zone_bounds_of(zones, zone.Id)
  return bounds ~= nil and bounds_contain(bounds, pos)
end

local function resolve_zone(pos, zones)
  if pos == nil or type(zones) ~= "table" then
    return nil, nil
  end
  for _, zone in ipairs(GameCfg.Zones) do
    if zone_contains(zones, zone, pos) then
      return zone.Id, zone.Name
    end
  end
  return nil, nil
end

local function normalize_survival(payload)
  if type(payload) ~= "table" then
    return nil
  end
  local phase = payload.phase
  if type(phase) ~= "string" or not VALID_SURVIVAL_PHASES[phase] then
    return nil
  end
  return freeze_snapshot({
    phase = phase,
    endsAt = finite_or_nil(payload.endsAt),
    weakUntil = finite_or_nil(payload.weakUntil),
    platformPending = payload.platformPending and true or nil,
  }, 0, "ClientStore.survival")
end

--- 可选数值字段：缺省合法，给了就必须是有限数。
local function optional_finite(value)
  return value == nil or Number.is_finite_number(value)
end

--- 成员身份字段：userId 必须是有限数，name 必须是字符串。
local function valid_member_head(member)
  return Number.is_finite_number(member.userId) and type(member.name) == "string"
end

--- 阶段字段：缺省当作活着，给了就必须是已知阶段。
local function member_phase(phase)
  if phase == nil then return "alive" end
  if type(phase) ~= "string" or not VALID_SURVIVAL_PHASES[phase] then return nil end
  return phase
end

--- 归一化一名队友：字段非法返回 nil 表示整条快照丢弃。
---@param member any
---@return table|nil
local function normalize_party_member(member)
  if type(member) ~= "table" or not valid_member_head(member) then
    return nil
  end
  if not optional_finite(member.health) or not optional_finite(member.max_health) then
    return nil
  end
  local phase = member_phase(member.phase)
  if phase == nil then
    return nil
  end
  return {
    userId = member.userId,
    name = member.name,
    health = member.health,
    max_health = member.max_health,
    phase = phase,
    self = true_or_nil(member.self),
  }
end

--- 邀请载荷的字段校验：时间戳必须是有限数、倒计时不得为负。
---@param raw any
---@return boolean
local function party_invite_fields_ok(raw)
  if type(raw) ~= "table"
      or not Number.is_finite_number(raw.fromUserId)
      or not Number.is_finite_number(raw.expiresInSec)
      or raw.expiresInSec < 0 then
    return false
  end
  if raw.expiresAt ~= nil and not Number.is_finite_number(raw.expiresAt) then
    return false
  end
  return true
end

--- 归一化组队邀请；返回 (邀请表或 nil, 载荷是否合法)。
---@param raw any
---@return table|nil, boolean
local function normalize_party_invite(raw)
  if raw == nil then
    return nil, true
  end
  if not party_invite_fields_ok(raw) then
    return nil, false
  end
  return {
    fromUserId = raw.fromUserId,
    fromName = type(raw.fromName) == "string" and raw.fromName or nil,
    expiresInSec = raw.expiresInSec,
    expiresAt = raw.expiresAt,
  }, true
end

--- 状态只有两种取值。
local function party_state_ok(state)
  return state == "none" or state == "party"
end

--- 成员表逐条归一化；任意一人非法就整条丢弃。
local function normalize_party_members(list)
  local members = {}
  for i, member in ipairs(list) do
    local normalized = normalize_party_member(member)
    if normalized == nil then
      return nil
    end
    members[i] = normalized
  end
  return members
end

--- 成员表与状态自洽：成队时必须有 partyId 且至少一名成员。
local function party_members_ok(payload, members)
  if members == nil then
    return false
  end
  if payload.state ~= "party" then
    return true
  end
  return Number.is_finite_number(payload.partyId) and #members >= 1
end

local function normalize_party(payload)
  if type(payload) ~= "table" then
    return nil
  end
  if not party_state_ok(payload.state) then
    return nil
  end
  if type(payload.members) ~= "table" then
    return nil
  end
  local members = normalize_party_members(payload.members)
  if not party_members_ok(payload, members) then
    return nil
  end
  local invite, invite_ok = normalize_party_invite(payload.invite)
  if not invite_ok then
    return nil
  end
  return freeze_snapshot({
    state = payload.state,
    partyId = payload.partyId,
    members = members,
    invite = invite,
    notice = string_or_nil(payload.notice),
  }, 0, "ClientStore.party")
end

local function default_shop()
  return freeze_snapshot({
    purchases = {},
    upgrade_levels = {},
    upgrade_level = 0,
  }, 0, "ClientStore.shop")
end

local function normalize_table_snapshot(payload)
  if type(payload) ~= "table" then
    return nil
  end
  return clone_value(payload, 0)
end

--- 宿主时钟：未就绪或异常时安全降级为 nil，心跳改用 dt 步进。
local function host_server_time(World)
  local ok, now = EngineRead.call_method(World, "GetServerTime", "ClientStore.default_host.get_server_time")
  if not ok then return nil end
  return finite_or_nil(now)
end

local function host_local_player(Players)
  local ok, player = EngineRead.read_field(Players, "LocalPlayer", "ClientStore.default_host.get_local_player")
  if not ok then return nil end
  return player
end

local function host_local_character(Players)
  local ok_player, player = EngineRead.read_field(Players, "LocalPlayer", "ClientStore.default_host.get_local_character")
  if not ok_player then return nil end
  local ok_character, character = EngineRead.read_character(player, "ClientStore.default_host.get_local_character")
  if not ok_character then return nil end
  return character
end

local function host_local_position(Players)
  local ok_player, player = EngineRead.read_field(Players, "LocalPlayer", "ClientStore.default_host.get_local_position")
  if not ok_player then return nil end
  local ok_position, pos = EngineRead.read_player_position(player, "ClientStore.default_host.get_local_position")
  if not ok_position then return nil end
  return pos
end

local function host_read_attr(target, key, label)
  local ok, value = EngineRead.read_attribute(target, key, label)
  if not ok then return nil end
  return value
end

local function host_attr_signal(player, key)
  local ok, signal = EngineRead.call_method(player, "GetAttributeChangedSignal",
    "ClientStore.default_host.get_player_attr_signal", key)
  if not ok then return nil end
  return signal
end

local function default_host()
  local REUtil = require("common.re_util")
  local Players = game:GetService("Players")
  ---@type any
  local RunService = game:GetService("RunService")
  local World = game:GetService("World")
  return {
    get_re = function(name)
      return REUtil:get_re(name)
    end,
    heartbeat = RunService.Heartbeat,
    get_server_time = function() return host_server_time(World) end,
    get_local_player = function() return host_local_player(Players) end,
    get_local_character = function() return host_local_character(Players) end,
    get_local_position = function() return host_local_position(Players) end,
    read_player_attr = function(player, key)
      return host_read_attr(player, key, "ClientStore.default_host.read_player_attr")
    end,
    read_char_attr = function(character, key)
      return host_read_attr(character, key, "ClientStore.default_host.read_char_attr")
    end,
    get_player_attr_signal = function(player, key) return host_attr_signal(player, key) end,
    get_zones = function()
      return ZoneMarkers.Zones
    end,
  }
end

function ClientStore.default_channels()
  local copy = {}
  for i = 1, #DEFAULT_CHANNELS do
    copy[i] = DEFAULT_CHANNELS[i]
  end
  return copy
end

local NIL_STATE_KEYS = {
  "item_bar", "cast", "special_item", "fish_combat", "quest", "story", "ferry", "grill",
  "lottery_result", "blindbox_result", "platform_result", "compendium", "records", "message",
  "gm_result", "zone_id", "zone_name", "local_character", "camera_distance", "active_modal", "modal_payload",
}

local function create_states()
  local states = {
    connected = State.new("ClientStore.connected", false),
    survival = State.new("ClientStore.survival", freeze_snapshot({ phase = "alive" }, 0, "ClientStore.survival")),
    party = State.new("ClientStore.party", freeze_snapshot({ state = "none", members = {} }, 0, "ClientStore.party")),
    world_warnings = State.new("ClientStore.world_warnings", freeze_snapshot({}, 0, "ClientStore.world_warnings")),
    loot = State.new("ClientStore.loot", freeze_snapshot({}, 0, "ClientStore.loot")),
    position = State.new("ClientStore.position", nil, position_equals),
    vitals = State.new("ClientStore.vitals", default_vitals(), vitals_equals),
    coin = State.new("ClientStore.coin", 0),
    shop = State.new("ClientStore.shop", default_shop()),
    hud_visible = State.new("ClientStore.hud_visible", true),
    overlays = State.new("ClientStore.overlays", freeze_snapshot({}, 0, "ClientStore.overlays")),
  }
  for _, key in ipairs(NIL_STATE_KEYS) do
    states[key] = State.new("ClientStore." .. key, nil)
  end
  return states
end

--- 图鉴快照：三个集合字段必须是表，总数必须是有限数。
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

--- 纪录快照：必须带非空 fishId。
---@param payload any
---@return table|nil
local function normalize_records(payload)
  if type(payload) ~= "table" or type(payload.fishId) ~= "string" or payload.fishId == "" then return nil end
  return normalize_table_snapshot(payload)
end

--- 任务快照落地后把通知文案转成一条 message。
---@param states table<string, table>
---@param normalized table
local function apply_quest_snapshot(states, normalized)
  if type(normalized.notice) == "string" and normalized.notice ~= "" then
    states.message:set(freeze_snapshot({ text = normalized.notice }, 0, "ClientStore.message"))
  end
end

--- 剧情快照落地后：读过的那条剧情要把剧情弹窗关掉。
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

--- 道具栏快照落地后顺带同步金币。
---@param states table<string, table>
---@param _ table 归一化后的快照（本动作不用）
---@param payload any
local function apply_item_bar_snapshot(states, _, payload)
  if type(payload) == "table" and Number.is_finite_number(payload.coin) then
    states.coin:set(math.floor(payload.coin))
  end
end

--- 剧情通知：写剧情状态并打开剧情弹窗。
---@param states table<string, table>
---@param cloned any
local function apply_story_notice(states, cloned)
  if type(cloned) ~= "table" then
    return
  end
  local story = freeze_snapshot(cloned, 0, "ClientStore.story")
  states.story:set(story)
  states.active_modal:set("story")
  states.modal_payload:set(story)
end

--- 一次成功购买：同编号计数累加。
local function merge_shop_purchase(purchases, payload)
  if payload.number then
    purchases[payload.number] = (purchases[payload.number] or 0) + 1
  end
end

--- 一次成功升级：同类等级只涨不跌。
local function merge_shop_upgrade(upgrade_levels, payload)
  if payload.kind and payload.level then
    upgrade_levels[payload.kind] = math.max(upgrade_levels[payload.kind] or 0, payload.level)
  end
end

--- 仓库扩容回执顺带抬高仓库等级。
local function next_storage_level(upgrade_level, payload)
  if payload.action == "UpgradeStorage" and payload.level then
    return payload.level
  end
  return upgrade_level
end

--- 在上一份商店进度上叠加本次回执。
--- 浅拷贝一张表：缺省当空表。
local function copy_pairs(source)
  local out = {}
  for key, value in pairs(source or {}) do out[key] = value end
  return out
end

local function shop_progress(previous, payload)
  local purchases = copy_pairs(previous.purchases)
  local upgrade_levels = copy_pairs(previous.upgrade_levels)
  local upgrade_level = previous.upgrade_level or 0
  if payload.ok then
    merge_shop_purchase(purchases, payload)
    merge_shop_upgrade(upgrade_levels, payload)
    upgrade_level = next_storage_level(upgrade_level, payload)
  end
  return {
    purchases = purchases, upgrade_levels = upgrade_levels, upgrade_level = upgrade_level,
  }
end

--- 商店回执：合并购买与升级进度，并同步金币。
---@param states table<string, table>
---@param _ any 克隆载荷（本动作不用）
---@param payload any
local function apply_shop_result(states, _, payload)
  if type(payload) ~= "table" then
    return
  end
  states.shop:set(freeze_snapshot(shop_progress(states.shop:now(), payload), 0, "ClientStore.shop"))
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

--- 正数判定：宽度、射程、时长共用。
local function valid_positive(value)
  return Number.is_finite_number(value) and value > 0
end

--- 鱼 id 必须是正的安全整数。
local function valid_notice_fish_id(p)
  if not Number.is_finite_number(p.fishId) or p.fishId == 0 then return false end
  return p.fishId == math.floor(p.fishId)
end

--- 可选宽度：缺省合法，给了就必须是正数。
local function valid_notice_width(p)
  if p.width == nil then return true end
  return valid_positive(p.width)
end

--- 锁定告警的几何字段：落点、朝向、射程、时长都得齐。
local function valid_lock_geometry(p)
  if clone_vec3(p.position) == nil or not Number.is_finite_number(p.yaw) then return false end
  return valid_positive(p.range) and valid_positive(p.duration)
end

local function valid_notice(p)
  if type(p) ~= "table" or not valid_notice_fish_id(p) then
    return false
  end
  if p.kind == "clear" then return true end
  if p.kind ~= "lock" or not valid_notice_width(p) then
    return false
  end
  return valid_lock_geometry(p)
end

local function notice_expired(entry, now)
  return type(entry) ~= "table" or not Number.is_finite_number(entry.expires_at)
    or (Number.is_finite_number(now) and now >= entry.expires_at - 1e-9)
end

--- 由载荷拼一条锁定告警快照。
local function warning_entry(payload, now)
  local started_at = finite_or(now, 0)
  return {
    id = payload.fishId, fishId = payload.fishId, kind = "lock",
    position = clone_vec3(payload.position), yaw = payload.yaw, range = payload.range,
    halfAngleDeg = finite_or_nil(payload.halfAngleDeg),
    duration = payload.duration, shape = string_or_nil(payload.shape),
    width = finite_or_nil(payload.width),
    move = string_or_nil(payload.move),
    notice = string_or_nil(payload.notice),
    landingPoint = clone_vec3(payload.landingPoint),
    flightOrigin = clone_vec3(payload.flightOrigin),
    started_at = started_at, expires_at = started_at + payload.duration,
  }
end

--- 丢掉已过期与同名的旧告警，其余原样保留。
local function pruned_warnings(cur, key, now)
  local next_map = {}
  for k, v in pairs(cur) do
    if k ~= key and not notice_expired(v, now) then next_map[k] = v end
  end
  return next_map
end

local function apply_gar_bite_notice(states, _, payload, now)
  if not valid_notice(payload) then return end
  local cur = states.world_warnings:now()
  local key = tostring(payload.fishId)
  if payload.kind == "clear" and cur[key] == nil then return end
  local next_map = pruned_warnings(cur, key, now)
  if payload.kind == "lock" then next_map[key] = warning_entry(payload, now) end
  states.world_warnings:set(freeze_snapshot(next_map, 0, "ClientStore.world_warnings"))
end

--- 离散回执频道。
local DISCRETE_HANDLERS = {
  GarBiteNotice = apply_gar_bite_notice,
  StoryNotice = apply_story_notice,
  ShopResult = apply_shop_result,
}

--- 组装只读状态面：每个字段都套上 readonly 包装。
---@param states table<string, table>
---@param clock table
---@param on_server_event table
---@param on_reconnect table
---@return table
local function build_store(states, clock, on_server_event, on_reconnect)
  local fields = {
    clock = readonly_clock(clock),
    on_server_event = readonly_trigger(on_server_event, "ClientStore.on_server_event"),
    on_reconnect = readonly_trigger(on_reconnect, "ClientStore.on_reconnect"),
  }
  for key, state in pairs(states) do
    fields[key] = readonly_signal(state, "ClientStore." .. key)
  end
  return freeze_table(fields, "ClientStore")
end

-- 宿主绑定句柄：连接表、已绑玩家与销毁标记都留在绑定句柄上；
-- 方法名沿用拆分前的局部函数名，bind_host 只做装配。
---@class ClientStoreBinding: table<string, any>
---@type ClientStoreBinding
local BindingBehavior = {}

--- 订阅全部下行频道：每个回调转发给写侧句柄的 ingest_event。
---@param self ClientStoreBinding
function BindingBehavior.connect_channels(self)
  local get_re = self.resolved.get_re
  if type(get_re) ~= "function" then
    return
  end
  local writer = self.writer
  for _, channel in ipairs(self.channels) do
    local re = get_re(channel)
    local signal = re and re.OnClientEvent
    if signal and type(signal.Connect) == "function" then
      local channel_name = channel
      local conn = signal:Connect(function(payload)
        if self.disposed then
          return
        end
        writer:ingest_event(channel_name, payload)
      end)
      self.connections[#self.connections + 1] = conn
    end
  end
end

--- 断开并清空玩家属性连接。
---@param self ClientStoreBinding
function BindingBehavior.clear_player_attr_conns(self)
  local conns = self.player_attr_conns
  for i = #conns, 1, -1 do
    local conn = conns[i]
    conns[i] = nil
    if conn and type(conn.Disconnect) == "function" then
      conn:Disconnect()
    end
  end
  self.bound_player = nil
end

--- 读一项属性并转成数：读不到就当没有。
local function read_attr_number(read_player_attr, player, key)
  if type(read_player_attr) ~= "function" then return nil end
  return tonumber(read_player_attr(player, key))
end

--- 生命与饥饿四项：缺失或非有限数一律回落到配置上限。
local function vitals_snapshot(raw)
  local c = GameCfg.Vitals
  return {
    health = finite_or(raw.health, c.MaxHealth),
    max_health = finite_or(raw.max_health, c.MaxHealth),
    hunger = finite_or(raw.hunger, c.MaxHunger),
    max_hunger = finite_or(raw.max_hunger, c.MaxHunger),
    coin = finite_or_nil(raw.coin),
  }
end

--- 读玩家属性同步生命与饥饿，可选同步金币。
---@param self ClientStoreBinding
---@param player any
---@param include_coin any
function BindingBehavior.sync_player_vitals(self, player, include_coin)
  local read_player_attr = self.read_player_attr
  if player == nil or type(read_player_attr) ~= "function" then
    return
  end
  self.writer:update_vitals(vitals_snapshot({
    health = read_attr_number(read_player_attr, player, "Health"),
    max_health = read_attr_number(read_player_attr, player, "MaxHealth"),
    hunger = read_attr_number(read_player_attr, player, "Hunger"),
    max_hunger = read_attr_number(read_player_attr, player, "MaxHunger"),
    coin = include_coin and read_attr_number(read_player_attr, player, "FishCoin") or nil,
  }))
end

--- 绑定玩家：换玩家先断上一轮属性信号，再订阅金币与四项生命属性。
---@param self ClientStoreBinding
---@param player any
--- 属性信号回调仍然有效：没解绑且玩家没换人。
local function attr_conn_alive(self, player)
  return not self.disposed and self.bound_player == player
end

--- 订阅金币变化。
local function bind_coin_signal(self, player)
  local signal = self.get_player_attr_signal(player, "FishCoin")
  if signal == nil or type(signal.Connect) ~= "function" then return end
  local conn = signal:Connect(function()
    if not attr_conn_alive(self, player) then return end
    local raw = read_attr_number(self.read_player_attr, player, "FishCoin")
    if Number.is_finite_number(raw) then
      self.writer:set_coin(raw)
    end
  end)
  self.player_attr_conns[#self.player_attr_conns + 1] = conn
end

--- 订阅生命与饥饿四项。
local VITAL_ATTR_KEYS = { "Health", "MaxHealth", "Hunger", "MaxHunger" }

local function bind_vital_signals(self, player)
  for _, key in ipairs(VITAL_ATTR_KEYS) do
    local signal = self.get_player_attr_signal(player, key)
    if signal ~= nil and type(signal.Connect) == "function" then
      local conn = signal:Connect(function()
        if not attr_conn_alive(self, player) then return end
        self:sync_player_vitals(player, false)
      end)
      self.player_attr_conns[#self.player_attr_conns + 1] = conn
    end
  end
end

function BindingBehavior.ensure_player_bound(self, player)
  if player == self.bound_player then
    return
  end
  self:clear_player_attr_conns()
  if player == nil then
    return
  end
  self.bound_player = player
  if type(self.get_player_attr_signal) == "function" then
    bind_coin_signal(self, player)
    bind_vital_signals(self, player)
  end
  self:sync_player_vitals(player, true)
end

--- 相机距离属性：角色缺失或读取器不可用就当没有。
local function camera_distance_of(character, read_char_attr)
  if character == nil or type(read_char_attr) ~= "function" then return nil end
  return read_char_attr(character, "CameraDistance") or nil
end

--- 空间传感：当前位置与场景边界。
local function heartbeat_spatial(writer, get_local_position, get_zones)
  if type(get_local_position) ~= "function" then return end
  local pos = get_local_position()
  local zones = type(get_zones) == "function" and get_zones() or nil
  writer:update_spatial(pos, zones)
end

--- 相机传感：本地角色与相机距离。
local function heartbeat_camera(writer, get_local_character, read_char_attr)
  if type(get_local_character) ~= "function" then return end
  local character = get_local_character()
  writer:update_camera_target(character, camera_distance_of(character, read_char_attr))
end

--- 一拍心跳：先独立步进时钟，再在同一 batch 内更新空间与相机传感状态。
local function heartbeat_tick(self, dt)
  local resolved = self.resolved
  local get_server_time = resolved.get_server_time
  local now = type(get_server_time) == "function" and get_server_time() or nil
  -- 先独立步进时钟（保留跨多秒时 SpokeClock 逐秒 batch 排空语义），再原子更新空间与相机传感状态
  self.writer:step_clock(dt, now)
  SpokeRuntime.batch(function()
    heartbeat_spatial(self.writer, resolved.get_local_position, resolved.get_zones)
    heartbeat_camera(self.writer, resolved.get_local_character, resolved.read_char_attr)
  end)
end

--- 心跳：步进时钟并在同一 batch 内更新空间与相机传感状态。
---@param self ClientStoreBinding
function BindingBehavior.connect_heartbeat(self)
  local heartbeat = self.resolved.heartbeat
  if not heartbeat or type(heartbeat.Connect) ~= "function" then
    return
  end
  local hb_conn = heartbeat:Connect(function(dt)
    if self.disposed then
      return
    end
    if type(self.get_local_player) == "function" then
      self:ensure_player_bound(self.get_local_player())
    end
    heartbeat_tick(self, dt)
  end)
  self.connections[#self.connections + 1] = hb_conn
end

--- 解绑：断频道与玩家属性连接；重复调用无副作用。
---@param self ClientStoreBinding
function BindingBehavior.dispose(self)
  if self.disposed then
    return
  end
  self.disposed = true
  if self.writer.active_binding == self then
    self.writer.active_binding = nil
  end
  self:clear_player_attr_conns()
  local connections = self.connections
  for i = #connections, 1, -1 do
    local conn = connections[i]
    connections[i] = nil
    if conn and type(conn.Disconnect) == "function" then
      conn:Disconnect()
    end
  end
end

-- 写侧句柄：状态表、clock、快照序号与当前宿主绑定都留在句柄上；
-- 方法名沿用拆分前的 writer 方法名，ClientStore.new 只做装配。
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
  local dirty = false
  for _, v in pairs(cur) do
    if notice_expired(v, now) then dirty = true break end
  end
  if not dirty then return end
  local next_map = {}
  for k, v in pairs(cur) do
    if not notice_expired(v, now) then next_map[k] = v end
  end
  self.states.world_warnings:set(freeze_snapshot(next_map, 0, "ClientStore.world_warnings"))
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

--- 快照序号：只有载荷是表且带有限序号时才算数。
local function snapshot_seq_of(payload)
  if type(payload) ~= "table" then return nil end
  return finite_or_nil(payload.seq)
end

--- 有序频道：序号不比已落地的更新就丢掉这份旧快照。
local function snapshot_is_stale(self, channel, payload, entry)
  if not entry.ordered_seq then return false end
  local seq = snapshot_seq_of(payload)
  local last = self.snapshot_seq[channel]
  if seq == nil or not Number.is_finite_number(last) then return false end
  return seq <= last
end

--- 有序频道记下落地的序号。
local function remember_snapshot_seq(self, channel, payload)
  local seq = snapshot_seq_of(payload)
  if seq == nil then return end
  self.snapshot_seq[channel] = seq
end

--- 快照落地：状态、附带副作用与下行事件在同一 batch 内完成。
local function ingest_snapshot(self, channel, payload, entry)
  local normalized = entry.normalize(payload)
  if normalized == nil then return false end
  remember_snapshot_seq(self, channel, payload)
  local states = self.states
  SpokeRuntime.batch(function()
    states.connected:set(true)
    entry.state:set(normalized)
    if entry.after ~= nil then
      entry.after(states, normalized, payload)
    end
    self.on_server_event:invoke({ channel = channel, payload = normalized })
  end)
  return true
end

--- 离散回执落地。
local function ingest_discrete(self, channel, payload)
  local states = self.states
  local cloned = clone_value(payload, 0)
  local discrete = DISCRETE_HANDLERS[channel]
  SpokeRuntime.batch(function()
    states.connected:set(true)
    if discrete ~= nil then
      discrete(states, cloned, payload, self.clock.now())
    end
    self.on_server_event:invoke({ channel = channel, payload = cloned })
  end)
  return true
end

--- 一条下行事件：登记表频道走快照落地，其余走离散回执。
---@param self ClientStoreHandle
---@param channel any
---@param payload any
---@return boolean
function WriterBehavior.ingest_event(self, channel, payload)
  if type(channel) ~= "string" or channel == "" then
    return false
  end
  local entry = self.snapshot_handlers[channel]
  if entry ~= nil then
    if snapshot_is_stale(self, channel, payload, entry) then
      return false
    end
    return ingest_snapshot(self, channel, payload, entry)
  end
  return ingest_discrete(self, channel, payload)
end

---@param self ClientStoreHandle
---@param position any
---@param zones any
---@return boolean
function WriterBehavior.update_spatial(self, position, zones)
  local states = self.states
  local clean_pos, valid = sanitize_position(position)
  if not valid then
    return false
  end
  local zone_id, zone_name = resolve_zone(clean_pos, zones)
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
  if not Number.is_finite_number(value) then
    return false
  end
  self.states.coin:set(math.floor(value))
  return true
end

---@param self ClientStoreHandle
---@param input any
---@return boolean
function WriterBehavior.update_vitals(self, input)
  local states = self.states
  if type(input) ~= "table" then
    return false
  end
  local cur = states.vitals:now()
  local next_vitals = freeze_snapshot({
    health = sanitize_vital_field(input.health, cur.health),
    max_health = sanitize_vital_field(input.max_health, cur.max_health),
    hunger = sanitize_vital_field(input.hunger, cur.hunger),
    max_hunger = sanitize_vital_field(input.max_hunger, cur.max_hunger),
  }, 0, "ClientStore.vitals")
  SpokeRuntime.batch(function()
    states.vitals:set(next_vitals)
    if Number.is_finite_number(input.coin) then
      states.coin:set(math.floor(input.coin))
    end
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
  local cloned = clone_value(payload, 0)
  SpokeRuntime.batch(function()
    states.active_modal:set(modal_id)
    states.modal_payload:set(cloned)
  end)
end

---@param self ClientStoreHandle
---@param text any
function WriterBehavior.show_notice(self, text)
  local value = text == nil and "" or tostring(text)
  self.states.message:set(freeze_snapshot({ text = value }, 0, "ClientStore.message"))
end

---@param self ClientStoreHandle
---@param expected_id any
function WriterBehavior.close_modal(self, expected_id)
  local states = self.states
  if expected_id ~= nil and states.active_modal:now() ~= expected_id then
    return
  end
  SpokeRuntime.batch(function()
    states.active_modal:set(nil)
    states.modal_payload:set(nil)
  end)
end

---@param self ClientStoreHandle
---@param overlay_id any
---@param active any
function WriterBehavior.set_overlay(self, overlay_id, active)
  local states = self.states
  if type(overlay_id) ~= "string" or overlay_id == "" then
    error("ClientStore writer:set_overlay 需要非空字符串 overlay_id", 2)
  end
  local flag = active == true
  local current = states.overlays:now()
  if (current[overlay_id] == true) == flag then
    return
  end
  local next_overlays = {}
  for k, v in pairs(current) do
    if v == true then
      next_overlays[k] = true
    end
  end
  next_overlays[overlay_id] = flag and true or nil
  states.overlays:set(freeze_snapshot(next_overlays, 0, "ClientStore.overlays"))
end

function WriterBehavior.reset_session(self, reason)
  local states = self.states
  SpokeRuntime.batch(function()
    states.connected:set(false)
    self.snapshot_seq = {}
    for _, k in ipairs(NIL_STATE_KEYS) do states[k]:set(nil) end
    states.position:set(nil)
    states.survival:set(freeze_snapshot({ phase = "alive" }, 0, "ClientStore.survival"))
    states.party:set(freeze_snapshot({ state = "none", members = {} }, 0, "ClientStore.party"))
    states.world_warnings:set(freeze_snapshot({}, 0, "ClientStore.world_warnings"))
    states.loot:set(freeze_snapshot({}, 0, "ClientStore.loot"))
    states.vitals:set(default_vitals())
    states.coin:set(0)
    states.shop:set(default_shop())
    states.hud_visible:set(true)
    states.overlays:set(freeze_snapshot({}, 0, "ClientStore.overlays"))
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

--- 绑宿主：先解上一轮绑定，再依次接频道、玩家属性与心跳。
---@param self ClientStoreHandle
---@param host table|nil
---@return ClientStoreBinding binding
function WriterBehavior.bind_host(self, host)
  self:unbind_host()
  local resolved = host or default_host()
  local channels = resolved.channels or DEFAULT_CHANNELS
  ---@type ClientStoreBinding
  local binding = {
    writer = self,
    resolved = resolved,
    channels = channels,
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

  local get_local_player = resolved.get_local_player
  if type(get_local_player) == "function" then
    binding:ensure_player_bound(get_local_player())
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
