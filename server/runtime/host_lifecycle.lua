-- 服务端宿主接线、生命周期启停、连接销毁与状态复位（L1 server.runtime.host_lifecycle）。

local HostWiring = require("server.runtime.host_wiring")
local SwingRegistry = require("server.rules.swing_registry")

local HostLifecycle = {}

--- 挂载玩家数据、存档与平台宿主之间的协作回调（单向回调注入，无 runtime 互挂）。
---@param runtime table
---@param env table
function HostLifecycle.wire_hosts(runtime, env)
  local net, combat = env.ports.net, env.ports.combat
  local player_data = env.player_data
  if HostWiring.has_method(player_data, "on_player_added") then
    player_data.Save = env.save
    player_data.zone_snapshot = env.zone_snapshot
    if net.remote ~= nil then player_data.remote = net.remote end
    player_data.push_item_bar = function(target_player)
      local tree = target_player and env.player_trees[target_player.UserId]
      return tree and tree:push_item_bar_state() == true or false
    end
  end
  if type(combat.fish_ai) == "table" then
    combat.fish_ai.FishUnit = env.fish_host
  end
  if type(combat.fish_carrier) == "table" then
    if net.remote ~= nil then
      env.bound_carrier_remote = net.remote
      combat.fish_carrier.remote = net.remote
    end
    if combat.fish_carrier.damage_listener == nil then
      env.bound_damage_listener = function(carrier, actual, hit)
        local fish = carrier and env.fish_host:find_by_carrier(carrier)
        local attacker = hit and hit.sourcePlayer
        if fish and attacker then env.fish_host:note_damage(fish, attacker, actual) end
      end
      combat.fish_carrier.damage_listener = env.bound_damage_listener
    end
  end
  SwingRegistry.set_clock(function() return env.clock.now() end)
  local save = env.save
  if HostWiring.has_method(save, "load_into") or HostWiring.has_method(save, "start") then
    if HostWiring.has_method(player_data, "send_item_bar") then save.player_data = player_data end
    save.clock = env.clock
    save.zone_snapshot = env.zone_snapshot
    save.get_players = function() return HostWiring.active_player_list(env) end
    save.on_ready = function(player, data) runtime:on_save_ready(player, data) end
  end
  local platform = env.platform
  if type(platform) == "table" then
    if env.router ~= nil then platform.router = env.router end
    if net.remote ~= nil then platform.remote = net.remote end
    if HostWiring.has_method(platform, "start") then
      if type(env.save) == "table" then platform.Save = env.save end
      if type(player_data) == "table" then platform.player_data = player_data end
    end
    if platform.shop_action == nil then
      env.bound_shop_action = function(actor, payload)
        return runtime:platform_shop_action(actor, payload)
      end
      platform.shop_action = env.bound_shop_action
    end
  end
  runtime._wired = true
end

--- 鱼载体死亡订阅与宿主持久化/平台/鱼能力服务启动。
---@param self table
function HostLifecycle.start_host_services(self)
  local env = self.runtime_env
  local opts = env.opts
  local combat = env.ports.combat
  if not self._wired then
    HostLifecycle.wire_hosts(self, env)
  end
  if not env.carrier_died_handler and HostWiring.has_method(combat.fish_carrier, "subscribe_died") then
    env.carrier_died_handler = function(carrier) env.fish_host:on_carrier_died(carrier) end
    combat.fish_carrier:subscribe_died(env.carrier_died_handler)
  end
  if HostWiring.has_method(env.fish_host, "start") then
    HostWiring.safe_call(opts.logger, "fish_host_start", function() env.fish_host:start() end)
  end
  for _, item in ipairs({
    { env.player_data, "player_data_start" },
    { env.save, "save_start" },
    { env.platform, "platform_start" },
    { combat.fish_ability, "fish_ability_start" },
  }) do
    local svc = item[1]
    if HostWiring.has_method(svc, "start") then
      HostWiring.safe_call(opts.logger, item[2], function() svc:start() end)
    end
  end
end

--- 按逆序停止全部 SpokeHost 与 FishHost，清理运行态单例缓存。
---@param self table
function HostLifecycle.stop_host_services(self)
  local env = self.runtime_env
  local opts = env.opts
  local combat = env.ports.combat
  if HostWiring.has_method(env.fish_host, "stop") then
    HostWiring.safe_call(opts.logger, "fish_host_stop", function() env.fish_host:stop() end)
  end
  for _, item in ipairs({
    { combat.fish_ability, "fish_ability_stop" },
    { env.platform, "platform_stop" },
    { env.save, "save_stop" },
    { env.player_data, "player_data_stop" },
  }) do
    local svc = item[1]
    if HostWiring.has_method(svc, "stop") then
      HostWiring.safe_call(opts.logger, item[2], function() svc:stop() end)
    end
  end
end

--- 复位核心及动作通道绑定标记（RemoteEvent 句柄统一由 WorldSignalRouter:shutdown 断开）。
---@param self table
function HostLifecycle.dispose_connections(self)
  self._core_re_bound = false
  self._ferry_bound = nil
  self._party_bound = nil
  self._player_actions_bound = nil
end

--- 退订鱼载体死亡、摘掉平台商店动作与施法守卫句柄。
---@param self table
function HostLifecycle.release_bound_handlers(self)
  local env = self.runtime_env
  local combat = env.ports.combat
  if env.carrier_died_handler and HostWiring.has_method(combat.fish_carrier, "unsubscribe_died") then
    combat.fish_carrier:unsubscribe_died(env.carrier_died_handler)
    env.carrier_died_handler = nil
  end
  if env.bound_damage_listener and type(combat.fish_carrier) == "table"
      and combat.fish_carrier.damage_listener == env.bound_damage_listener then
    combat.fish_carrier.damage_listener = nil
    env.bound_damage_listener = nil
  end
  if env.bound_carrier_remote and type(combat.fish_carrier) == "table"
      and combat.fish_carrier.remote == env.bound_carrier_remote then
    combat.fish_carrier.remote = nil
  end
  env.bound_carrier_remote = nil
  if type(combat.fish_ai) == "table" and combat.fish_ai.FishUnit == env.fish_host then
    combat.fish_ai.FishUnit = nil
  end
  if type(combat.ability_api) == "table" and type(combat.ability_api.set_cast_guard) == "function" then
    combat.ability_api.set_cast_guard(nil, "life")
  end
  if env.bound_shop_action and type(env.platform) == "table" and env.platform.shop_action == env.bound_shop_action then
    env.platform.shop_action = nil
    env.bound_shop_action = nil
  end
  if type(env.player_data) == "table" then
    env.player_data.push_item_bar = nil
  end
  if type(env.save) == "table" then
    env.save.on_ready = nil
    env.save.get_players = nil
  end
  self._wired = false
end

--- 复位共享状态：清空实体效果与全部玩家表，供同实例重新启动。
---@param self table
function HostLifecycle.reset_state(self)
  local env = self.runtime_env
  if env.entity_modifiers then
    env.entity_modifiers:clear_all()
  end
  env.current_players = {}
  env.active_players = {}
  env.leaving_players = {}
  env.client_lost_players = {}
  env.ready_queue = {}
  env.fish_dirty = false
  env.fish_state_seq = 0
  env.last_fish_signature = ""
  env.last_weak_pose_signature = ""
  env.last_weak_pose_at = nil
  self._started = false
end

return HostLifecycle
