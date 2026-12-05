-- ClientStore 宿主环境绑定与传感器生命周期（归属 L3 client.store，由 client_store 单向引用）。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local ClientStoreSanitize = require("client.store.client_store.sanitize")

local ClientStoreBinding = {}

local function disconnect_all(list)
  for i = #list, 1, -1 do
    local conn = list[i]
    list[i] = nil
    if conn and type(conn.Disconnect) == "function" then conn:Disconnect() end
  end
end

local function read_attr_number(read_player_attr, player, key)
  if type(read_player_attr) ~= "function" then return nil end
  local v = read_player_attr(player, key)
  return tonumber(v)
end

local VITAL_ATTR_KEYS = { "Health", "MaxHealth", "Hunger", "MaxHunger" }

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

---@param self ClientStoreBinding
function BindingBehavior.clear_player_attr_conns(self)
  disconnect_all(self.player_attr_conns)
  self.bound_player = nil
end

---@param self ClientStoreBinding
---@param player any
---@param include_coin any
function BindingBehavior.sync_player_vitals(self, player, include_coin)
  local read_player_attr = self.read_player_attr
  if player == nil or type(read_player_attr) ~= "function" then return end
  local c = GameCfg.Vitals
  self.writer:update_vitals({
    health = ClientStoreSanitize.finite_or(read_attr_number(read_player_attr, player, "Health"), c.MaxHealth),
    max_health = ClientStoreSanitize.finite_or(read_attr_number(read_player_attr, player, "MaxHealth"), c.MaxHealth),
    hunger = ClientStoreSanitize.finite_or(read_attr_number(read_player_attr, player, "Hunger"), c.MaxHunger),
    max_hunger = ClientStoreSanitize.finite_or(read_attr_number(read_player_attr, player, "MaxHunger"), c.MaxHunger),
    coin = include_coin and ClientStoreSanitize.finite_or(read_attr_number(read_player_attr, player, "FishCoin")) or nil,
  })
end

---@param self ClientStoreBinding
---@return boolean
function BindingBehavior.on_relay(self)
  if self.disposed then return false end
  self.writer:reset_session("relay")
  if type(self.resolved.on_relay) == "function" then
    self.resolved.on_relay()
  elseif type(self.resolved.get_re) == "function" then
    local re = self.resolved.get_re(Protocol.C2S.RequestItemBar)
    if re ~= nil and type(re.FireServer) == "function" then
      re:FireServer()
    end
  end
  return true
end

---@param self ClientStoreBinding
---@param player any
function BindingBehavior.ensure_player_bound(self, player)
  if player == self.bound_player then return end
  self:clear_player_attr_conns()
  if player == nil then return end
  self.bound_player = player
  local relay_sig = nil
  if type(self.resolved.get_player_relay_signal) == "function" then
    relay_sig = self.resolved.get_player_relay_signal(player)
  elseif type(player) == "table" then
    relay_sig = player.OnRelay
  else
    local ok_sig, sig = pcall(function() return player.OnRelay end) -- 探测宿主 Player.OnRelay 信号（非表 userdata）
    if ok_sig then relay_sig = sig end
  end
  if relay_sig ~= nil and type(relay_sig.Connect) == "function" then
    local conn = relay_sig:Connect(function()
      if self.disposed or self.bound_player ~= player then return end
      self:on_relay()
    end)
    if conn ~= nil then self.player_attr_conns[#self.player_attr_conns + 1] = conn end
  end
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
    Spoke.batch(function()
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

---@param writer table
---@param host table
---@param default_channels string[]
---@return ClientStoreBinding binding
function ClientStoreBinding.bind_host(writer, host, default_channels)
  if type(host) ~= "table" then
    error("ClientStoreBinding.bind_host 需要显式传入 host 表", 2)
  end
  local resolved = host
  ---@type ClientStoreBinding
  local binding = {
    writer = writer,
    resolved = resolved,
    channels = resolved.channels or default_channels,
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
  writer.active_binding = binding
  return binding
end

return ClientStoreBinding
