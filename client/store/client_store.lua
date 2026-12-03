-- 客户端只读响应式状态仓库（ADR-0032 / #296，归属 L3 client.store）：
-- 外围宿主入口持有 writer，将服务端下行 RemoteEvent 与本地角色位置/钓鱼区传感器归一化写入纯 Spoke State/Trigger；
-- 视图层与旧界面仅持有只读 store，只能通过 s:d / s:subscribe 订阅，无法反向修改仓库内部写入入口。

local Spoke = require("common.packages.spoke.api")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local SpokeClock = require("common.spoke_clock")
local Number = require("common.number")
local ClientStoreSanitize = require("client.store.client_store_sanitize")
local ClientStoreInbound = require("client.store.client_store_inbound")
local ClientStoreBinding = require("client.store.client_store_binding")

local State = Spoke.State
local Trigger = Spoke.Trigger

local ClientStore = {}

local NIL_STATE_KEYS = {
  "item_bar", "cast", "special_item", "fish_combat", "quest", "story", "ferry", "grill",
  "lottery_result", "blindbox_result", "platform_result", "compendium", "records", "message",
  "gm_result", "zone_id", "zone_name", "local_character", "camera_distance", "active_modal", "modal_payload",
}

local function initial_state_values()
  return {
    connected = false,
    survival = ClientStoreSanitize.freeze_snapshot({ phase = "alive" }, 0, "ClientStore.survival"),
    party = ClientStoreSanitize.freeze_snapshot({ state = "none", members = {} }, 0, "ClientStore.party"),
    world_warnings = ClientStoreSanitize.freeze_snapshot({}, 0, "ClientStore.world_warnings"),
    loot = ClientStoreSanitize.freeze_snapshot({}, 0, "ClientStore.loot"),
    vitals = ClientStoreSanitize.default_vitals(),
    coin = 0,
    shop = ClientStoreSanitize.default_shop(),
    hud_visible = true,
    overlays = ClientStoreSanitize.freeze_snapshot({}, 0, "ClientStore.overlays"),
    menu_tab = "backpack",
    red_dots = ClientStoreSanitize.default_red_dots(),
  }
end

local function create_states()
  local states = {
    position = State.new("ClientStore.position", nil, ClientStoreSanitize.position_equals),
    vitals = State.new("ClientStore.vitals", ClientStoreSanitize.default_vitals(), ClientStoreSanitize.vitals_equals),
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

---@param states table<string, table>
---@param clock table
---@param on_server_event table
---@param on_reconnect table
---@return table
local function build_store(states, clock, on_server_event, on_reconnect)
  local fields = {
    clock = ClientStoreSanitize.freeze_table({
      second = ClientStoreSanitize.readonly_subscribable(clock.second, "ClientStore.clock.second", true),
      on_second = ClientStoreSanitize.readonly_subscribable(clock.on_second, "ClientStore.clock.on_second", false),
      on_frame = ClientStoreSanitize.readonly_subscribable(clock.on_frame, "ClientStore.clock.on_frame", false),
      now = clock.now,
    }, "ClientStore.clock"),
    on_server_event = ClientStoreSanitize.readonly_subscribable(on_server_event, "ClientStore.on_server_event", false),
    on_reconnect = ClientStoreSanitize.readonly_subscribable(on_reconnect, "ClientStore.on_reconnect", false),
  }
  for key, state in pairs(states) do
    fields[key] = ClientStoreSanitize.readonly_subscribable(state, "ClientStore." .. key, true)
  end
  return ClientStoreSanitize.freeze_table(fields, "ClientStore")
end

---@return string[]
function ClientStore.default_channels()
  return ClientStoreInbound.copy_default_channels()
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
    if ClientStoreSanitize.notice_expired(v, now) then
      local pruned = ClientStoreSanitize.pruned_warnings(cur, now)
      self.states.world_warnings:set(ClientStoreSanitize.freeze_snapshot(pruned, 0, "ClientStore.world_warnings"))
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
    local seq = type(payload) == "table" and ClientStoreSanitize.finite_or(payload.seq) or nil
    local last = self.snapshot_seq[channel]
    if entry.ordered_seq and seq ~= nil and Number.is_finite_number(last) and seq <= last then
      return false
    end
    local normalized = entry.normalize(payload)
    if normalized == nil then return false end
    if seq ~= nil then self.snapshot_seq[channel] = seq end
    local prev = entry.state:now()
    SpokeRuntime.batch(function()
      states.connected:set(true)
      entry.state:set(normalized)
      if entry.after ~= nil then entry.after(states, normalized, payload, prev) end
      self.on_server_event:invoke({ channel = channel, payload = normalized })
    end)
    return true
  end
  local cloned = ClientStoreSanitize.freeze_snapshot(payload, 0, "ClientStore.Snapshot")
  local discrete = ClientStoreInbound.DISCRETE_HANDLERS[channel]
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
  local clean_pos, valid = ClientStoreSanitize.sanitize_position(position)
  if not valid then return false end
  local zone_id, zone_name = ClientStoreSanitize.resolve_zone(clean_pos, zones)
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
  local next_vitals = ClientStoreSanitize.freeze_snapshot({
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
  local normalized = character ~= nil and ClientStoreSanitize.normalize_camera_distance(raw_distance) or nil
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

local MENU_MODAL_REDIRECTS = {
  compendium = { tab = "compendium" },
  blindbox = { tab = "mall", mall_sub_tab = "blindbox" },
  platform = { tab = "mall", mall_sub_tab = "platform" },
  platform_shop = { tab = "mall", mall_sub_tab = "platform" },
  squad = { tab = "squad" },
  settings = { tab = "settings" },
  help = { tab = "settings" },
}

local function update_red_dot(states, key, flag)
  if key ~= "backpack" and key ~= "compendium" then return end
  local cur = states.red_dots:now()
  local cur_flag = type(cur) == "table" and cur[key] == true or false
  local next_flag = flag == true
  if cur_flag == next_flag then return end
  local next_dots = {
    backpack = type(cur) == "table" and cur.backpack == true or false,
    compendium = type(cur) == "table" and cur.compendium == true or false,
  }
  next_dots[key] = next_flag
  states.red_dots:set(ClientStoreSanitize.freeze_snapshot(next_dots, 0, "ClientStore.red_dots"))
end

---@param self ClientStoreHandle
---@param key any
---@param flag any
function WriterBehavior.set_red_dot(self, key, flag)
  update_red_dot(self.states, key, flag == true)
end

---@param self ClientStoreHandle
---@param key any
function WriterBehavior.clear_red_dot(self, key)
  update_red_dot(self.states, key, false)
end

---@param self ClientStoreHandle
---@param tab any
---@return boolean
function WriterBehavior.set_menu_tab(self, tab)
  if type(tab) ~= "string" or not ClientStoreSanitize.VALID_MENU_TABS[tab] then return false end
  local states = self.states
  SpokeRuntime.batch(function()
    states.menu_tab:set(tab)
    update_red_dot(states, tab, false)
  end)
  return true
end

---@param self ClientStoreHandle
---@param modal_id any
---@param payload any
function WriterBehavior.open_modal(self, modal_id, payload)
  if type(modal_id) ~= "string" or modal_id == "" then
    error("ClientStore writer:open_modal 需要非空字符串 modal_id", 2)
  end
  local states = self.states
  local redirect = MENU_MODAL_REDIRECTS[modal_id]
  if redirect ~= nil then
    local merged = {}
    if type(payload) == "table" then
      for k, v in pairs(payload) do merged[k] = v end
    end
    merged.tab = redirect.tab
    if redirect.mall_sub_tab ~= nil and merged.mall_sub_tab == nil then
      merged.mall_sub_tab = redirect.mall_sub_tab
    end
    merged.redirect_from = modal_id
    local cloned = ClientStoreSanitize.freeze_snapshot(merged, 0, "ClientStore.Snapshot")
    SpokeRuntime.batch(function()
      states.menu_tab:set(redirect.tab)
      update_red_dot(states, redirect.tab, false)
      states.active_modal:set("menu")
      states.modal_payload:set(cloned)
    end)
    return
  end
  if modal_id == "menu" then
    local requested_tab = type(payload) == "table" and payload.tab or nil
    local target_tab = (type(requested_tab) == "string" and ClientStoreSanitize.VALID_MENU_TABS[requested_tab])
      and requested_tab or states.menu_tab:now()
    local cloned = ClientStoreSanitize.freeze_snapshot(payload, 0, "ClientStore.Snapshot")
    SpokeRuntime.batch(function()
      states.menu_tab:set(target_tab)
      update_red_dot(states, target_tab, false)
      states.active_modal:set("menu")
      states.modal_payload:set(cloned)
    end)
    return
  end
  local cloned = ClientStoreSanitize.freeze_snapshot(payload, 0, "ClientStore.Snapshot")
  SpokeRuntime.batch(function()
    states.active_modal:set(modal_id)
    states.modal_payload:set(cloned)
  end)
end

---@param self ClientStoreHandle
---@param text any
function WriterBehavior.show_notice(self, text)
  local snapshot = ClientStoreSanitize.freeze_snapshot(
    { text = text == nil and "" or tostring(text) }, 0, "ClientStore.message")
  self.states.message:set(snapshot)
end

---@param self ClientStoreHandle
---@param expected_id any
function WriterBehavior.close_modal(self, expected_id)
  local states = self.states
  if expected_id ~= nil then
    local current = states.active_modal:now()
    if current ~= expected_id and not (current == "menu" and MENU_MODAL_REDIRECTS[expected_id] ~= nil) then
      return
    end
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
  self.states.overlays:set(ClientStoreSanitize.freeze_snapshot(next_overlays, 0, "ClientStore.overlays"))
end

---@param self ClientStoreHandle
---@param reason? string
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
---@return table binding
function WriterBehavior.bind_host(self, host)
  self:unbind_host()
  return ClientStoreBinding.bind_host(self, host, ClientStoreInbound.DEFAULT_CHANNELS)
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
    snapshot_handlers = ClientStoreInbound.snapshot_handlers_of(states),
    snapshot_seq = {},
    active_binding = nil,
    on_server_event = on_server_event,
    on_reconnect = on_reconnect,
  }
  for name, method in pairs(WriterBehavior) do writer[name] = method end
  return store, writer
end

return ClientStore
