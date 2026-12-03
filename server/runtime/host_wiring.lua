-- 服务端运行时共享辅助与宿主装配：提供运行期环境构造、修饰器路由、世界启停与信号清理（L1 server.runtime.host_wiring）。

local GameCfg = require("common.game_cfg")
local EngineRead = require("common.engine_read")
local ZoneMarkers = require("common.zone_markers")
local Number = require("common.number")
local Protocol = require("common.protocol")
local SpokeClock = require("common.spoke_clock")
local EntityEffects = require("server.gameplay.entity_effects")
local SharedWorldTree = require("server.gameplay.shared_world_tree")
local WorldRecords = require("server.gameplay.world_records")
local ModifierLeaf = require("server.host.modifier_leaf")
local SwingRegistry = require("server.swing_registry")

local HostWiring = {}

---@param player any
---@return boolean
function HostWiring.is_valid_player(player)
  return EngineRead.is_valid_player(player, "ServerRuntime.is_valid_player")
end

---@param target any
---@param name string
---@return boolean
function HostWiring.has_method(target, name)
  return type(target) == "table" and type(target[name]) == "function"
end

---@param env table
---@return table
function HostWiring.active_player_list(env)
  local list = {}
  for _, active in pairs(env.active_players) do list[#list + 1] = active end
  return list
end

---@param logger any
---@param label string
---@param fn any
---@return any, any
function HostWiring.safe_call(logger, label, fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, r1, r2 = pcall(fn, ...)
  if ok then return r1, r2 end
  if logger and type(logger.error) == "function" then
    pcall(logger.error, logger, label .. ": " .. tostring(r1)) -- logger 异常不得中断业务回调调度
  else
    print("[ServerRuntime]", label, tostring(r1))
  end
  return nil
end

--- 玩家树转发方法的生成器：除交互（含救援分支）外，动作与状态查询都是
--- 「离场拦截 → 取玩家树 → dispatch_action」的同形样板，只有动作名不同；payload 缺省为 nil。
---@param action string
---@return fun(self: table, player: any, payload?: any): any
function HostWiring.forward_action(action)
  return function(self, player, payload)
    if self:is_leaving(player and player.UserId) then return false end
    local tree = self.runtime_env.player_trees[player and player.UserId]
    return tree and tree:dispatch_action(action, payload) or false
  end
end

---@param self table
---@param player any
---@return table?
function HostWiring.fishing_of(self, player)
  local tree = player and self.runtime_env.player_trees[player.UserId]
  return tree and tree.fishing or nil
end

local function modifier_player_tree(env, target)
  if not EngineRead.is_object(target) then return nil end
  local ok_uid, uid = EngineRead.read_user_id(target, { context = "ServerRuntime.player_tree_of", logger = env.opts.logger })
  if ok_uid and uid ~= nil then
    local found = env.player_trees[uid]
    if type(found) == "table" and not found:is_disposed() then return found end
  end
  for _, candidate in pairs(env.player_trees) do
    if candidate and not candidate:is_disposed() then
      if candidate.player == target then return candidate end
      local ok_ch, ch = EngineRead.read_character(candidate.player, "ServerRuntime.read_character")
      if ok_ch and ch == target then return candidate end
    end
  end
  return nil
end

local function modifier_entity_target(env, target)
  if not target then return nil end
  local ok_carrier, carrier = EngineRead.read_field(target, "carrier", {
    context = "ServerRuntime.entity_target", logger = env.opts.logger,
  })
  if ok_carrier and carrier then return target end
  local carrier_host = env.opts.fish_carrier
  return (carrier_host and carrier_host.resolve_carrier and carrier_host:resolve_carrier(target)) or target
end

--- 状态服务：玩家实体与活鱼/非玩家实体的效果归属解析，方法名与签名沿用拆分前的 modifier_service。
---@param env table
---@return table
function HostWiring.build_modifier_service(env)
  local service = {}
  local function route(target)
    local tree = modifier_player_tree(env, target)
    if tree then return tree, nil end
    if env.entity_modifiers then return nil, modifier_entity_target(env, target) end
    return nil, nil
  end
  service.apply = function(_, source, target, kind, seconds)
    local tree, et = route(target)
    if tree then return tree:apply_modifier(kind, { duration = seconds, source = source }) end
    if env.entity_modifiers then return env.entity_modifiers:apply(source, et, kind, seconds) end
    return false, "no-effect-owner"
  end
  function service:apply_weapon_effect(source, target, effect)
    return self:apply(source, target, type(effect) == "table" and effect.Kind or nil)
  end
  service.get_remaining = function(_, target, kind)
    local tree, et = route(target)
    if tree then return tree:get_modifier_remaining(kind) end
    return env.entity_modifiers and env.entity_modifiers:get_remaining(et, kind) or 0
  end
  service.is_controlled = function(_, target)
    local tree, et = route(target)
    if tree then return tree.states.is_paralyzed:now() == true end
    return env.entity_modifiers and env.entity_modifiers:is_controlled(et) or false
  end
  service.get_move_multiplier = function(_, target)
    local tree, et = route(target)
    if tree then return tree.memos.move_multiplier:now() end
    return env.entity_modifiers and env.entity_modifiers:get_move_multiplier(et) or 1
  end
  service.clear = function(_, target, kind)
    local tree, et = route(target)
    if tree then return tree:clear_modifier(kind) end
    return env.entity_modifiers and env.entity_modifiers:clear(et, kind) or false
  end
  service.clear_target = function(_, target, keepWeak)
    local tree, et = route(target)
    if tree then tree:clear_all_modifiers(keepWeak) return end
    if env.entity_modifiers then env.entity_modifiers:clear_target(et) end
  end
  service.update = function(_)
    if env.entity_modifiers then env.entity_modifiers:step(env.clock.now()) end
  end
  return service
end

--- 实体状态存储：宿主未开启时不建（拆分前 new 体内的 entity_modifiers 装配）。
---@param opts table
---@param clock table
---@return table?
function HostWiring.build_entity_store(opts, clock)
  if not opts.entity_modifiers then return nil end
  local em_opts = type(opts.entity_modifiers) == "table" and opts.entity_modifiers or {}
  return EntityEffects.create({
    modifier_api = em_opts.modifier_api,
    presets = em_opts.presets,
    now = function()
      return clock.now()
    end,
    on_dot_tick = em_opts.on_dot_tick,
    on_error = em_opts.on_error,
    push_modifier = em_opts.push_modifier or ModifierLeaf.push_modifier,
    remove_modifier = em_opts.remove_modifier or ModifierLeaf.remove_modifier,
  })
end

--- 装配期共享依赖：拆分前 new 体内的全部 upvalue，按原名存放，行为不变。
---@param opts table
---@return table
function HostWiring.build_env(opts)
  local initial_now = Number.is_finite_number(opts.initial_now) and opts.initial_now or 0
  local env = {
    opts = opts,
    clock = opts.clock or SpokeClock.new(initial_now),
    zone_snapshot = opts.zone_snapshot or ZoneMarkers.resolve_baked(GameCfg),
    player_data = opts.player_data,
    save = opts.save,
    platform = opts.platform,
    current_players = {},
    active_players = {},
    player_trees = {},
    leaving_players = {},
    client_lost_players = {},
    ready_queue = {},
    re_conns = {},
    fish_dirty = false,
    fish_state_seq = 0,
    last_fish_signature = "",
    last_weak_pose_signature = "",
    last_weak_pose_at = nil,
    carrier_died_handler = nil,
    bound_shop_action = nil,
    entity_modifiers = nil,
    fish_host = nil,
    modifier_service = nil,
  }
  env.entity_modifiers = HostWiring.build_entity_store(opts, env.clock)
  env.modifier_service = HostWiring.build_modifier_service(env)
  return env
end

--- 拉起全局唯一的 SharedWorldTree 并返回（拆分前 new 体内 start 的 spawn 段）。
---@param self table
---@return table
function HostWiring.spawn_world(self)
  local env = self.runtime_env
  local opts = env.opts
  return SharedWorldTree.spawn({
    clock = env.clock,
    zones = opts.zones,
    zone_snapshot = env.zone_snapshot,
    logger = opts.logger,
    on_mount_zone = opts.on_mount_zone,
    on_mount_world = function(scope, world)
      WorldRecords.mount(scope, world, {
        player_data = opts.player_data,
        remote = opts.remote,
        task_service = opts.task_service,
      })
      if type(opts.on_mount_world) == "function" then opts.on_mount_world(scope, world) end
    end,
    create_unit = opts.create_unit,
    remote = opts.remote,
    task_service = opts.task_service,
    bait_spots = opts.bait_spots,
    player_data = opts.player_data,
    save = opts.save,
    interact = opts.interact,
    players_service = opts.players_service,
    session_epoch = opts.session_epoch or opts.delivery_epoch,
    lookup_tree = function(player)
      if not HostWiring.is_valid_player(player) then return nil end
      return env.player_trees[player.UserId]
    end,
  })
end

--- 连接一个服务端 RemoteEvent 并保存句柄供 shutdown 断开；宿主未提供 remote 时跳过。
---@param self table
---@param channel string
---@param handler function
function HostWiring.connect_re(self, channel, handler)
  local env = self.runtime_env
  local remote = env.opts.remote
  if type(remote) ~= "table" or type(remote.get_re) ~= "function" then return end
  local ok, event = EngineRead.call_method(remote, "get_re", { context = "ServerRuntime.connect_re:" .. tostring(channel), logger = env.opts.logger }, channel)
  if ok and event and event.OnServerEvent and type(event.OnServerEvent.Connect) == "function" then
    local conn = event.OnServerEvent:Connect(handler)
    if conn then env.re_conns[#env.re_conns + 1] = conn end
  end
end

local function guard_actor_tree(self, actor, method_name, ...)
  if not HostWiring.is_valid_player(actor) or self:is_leaving(actor.UserId) then return false end
  local tree = self.runtime_env.player_trees[actor.UserId]
  if not tree or type(tree[method_name]) ~= "function" then return false end
  return tree[method_name](tree, ...)
end

local function guard_world_action(self, actor, method_name, ...)
  if not HostWiring.is_valid_player(actor) or self:is_leaving(actor.UserId) then return false end
  local world = self.world
  if not world or type(world[method_name]) ~= "function" then return false end
  return world[method_name](world, actor, ...)
end

local function bind_opt_or_re(self, opt_key, re_name, fn, allow_re)
  local opts = self.runtime_env.opts
  if type(opts[opt_key]) == "function" then
    opts[opt_key](function(...) return fn(true, ...) end)
  elseif allow_re then
    HostWiring.connect_re(self, re_name, function(...) fn(false, ...) end)
  end
end

--- 世界级动作绑定：摆渡与小队（每局只绑一次）。
---@param self table
function HostWiring.bind_world_actions(self)
  local opts = self.runtime_env.opts
  if not self._ferry_bound then
    self._ferry_bound = true
    if type(opts.bind_ferry_action) == "function" then
      opts.bind_ferry_action(function(actor, payload)
        local ferry = self.world and self.world.ferry
        return ferry and ferry:handle(actor, payload) or false
      end)
    end
  end
  if not self._party_bound then
    self._party_bound = true
    if type(opts.bind_party_action) == "function" then
      opts.bind_party_action(function(actor, payload)
        if self:is_leaving(actor and actor.UserId) then return false end
        local squad = self.world and self.world.squad
        return squad and squad:handle(actor, payload) or false
      end)
    end
    if type(opts.bind_party_state_request) == "function" then
      opts.bind_party_state_request(function(actor)
        local squad = self.world and self.world.squad
        if squad and squad.online[actor and actor.UserId] == actor then squad:push(actor) end
      end)
    end
  end
end

--- 核心请求通道绑定：生存、特殊道具、拾取、道具栏（可随 shutdown 复位重绑）。
---@param self table
function HostWiring.bind_core_actions(self)
  if self._core_re_bound then return end
  self._core_re_bound = true
  local env = self.runtime_env
  local opts = env.opts
  bind_opt_or_re(self, "bind_survival_action", Protocol.C2S.SurvivalAction, function(skip_cd, actor, payload)
    return guard_actor_tree(self, actor, "handle_survival_action", payload, skip_cd)
  end, true)
  local on_special_action = function(actor, ...) return guard_actor_tree(self, actor, "handle_special_item_action", ...) end
  local on_special_query = function(actor, ...) return guard_actor_tree(self, actor, "handle_special_item_query", ...) end
  if type(opts.bind_special_item_action) == "function" then
    opts.bind_special_item_action(on_special_action, on_special_query)
  else
    HostWiring.connect_re(self, Protocol.C2S.SpecialItemAction, on_special_action)
    HostWiring.connect_re(self, Protocol.C2S.SpecialItemStateRequest, on_special_query)
  end
  bind_opt_or_re(self, "bind_loot_request", Protocol.C2S.RequestLoot, function(skip_cd, actor)
    return guard_world_action(self, actor, "handle_loot_request", skip_cd)
  end, true)
  bind_opt_or_re(self, "bind_item_bar_action", Protocol.C2S.ItemBarAction, function(skip_cd, actor, payload)
    return guard_world_action(self, actor, "handle_item_bar_action", payload, skip_cd)
  end, opts.bind_item_bar_action ~= false and not HostWiring.has_method(env.player_data, "start"))
end

--- 鱼载体死亡订阅与宿主持久化/平台/鱼能力服务启动。
---@param self table
function HostWiring.start_host_services(self)
  local env = self.runtime_env
  local opts = env.opts
  if not env.carrier_died_handler and HostWiring.has_method(opts.fish_carrier, "subscribe_died") then
    env.carrier_died_handler = function(carrier) env.fish_host:on_carrier_died(carrier) end
    opts.fish_carrier:subscribe_died(env.carrier_died_handler)
  end
  for _, item in ipairs({
    { env.player_data, "player_data_start" },
    { env.save, "save_start" },
    { env.platform, "platform_start" },
    { opts.fish_ability, "fish_ability_start" },
  }) do
    local svc = item[1]
    if HostWiring.has_method(svc, "start") then
      HostWiring.safe_call(opts.logger, item[2], function() svc:start() end)
    end
  end
end

--- 逆序断开所有 RemoteEvent 连接，并复位核心通道绑定标记。
---@param self table
function HostWiring.dispose_connections(self)
  local env = self.runtime_env
  for i = #env.re_conns, 1, -1 do
    local conn = env.re_conns[i]
    env.re_conns[i] = nil
    if conn ~= nil then
      EngineRead.disconnect(conn, { context = "ServerRuntime.shutdown", logger = env.opts.logger })
    end
  end
  self._core_re_bound = false
end

--- 退订鱼载体死亡、摘掉平台商店动作句柄。
---@param self table
function HostWiring.release_bound_handlers(self)
  local env = self.runtime_env
  local opts = env.opts
  if env.carrier_died_handler and HostWiring.has_method(opts.fish_carrier, "unsubscribe_died") then
    opts.fish_carrier:unsubscribe_died(env.carrier_died_handler)
    env.carrier_died_handler = nil
  end
  if env.bound_shop_action and type(env.platform) == "table" and env.platform.shop_action == env.bound_shop_action then
    env.platform.shop_action = nil
    env.bound_shop_action = nil
  end
end

--- 复位共享状态：清空实体效果与全部玩家表，供同实例重新启动。
---@param self table
function HostWiring.reset_state(self)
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

--- 挂载玩家数据、存档与平台宿主之间的协作回调；顺序与拆分前一致。
---@param runtime table
---@param env table
function HostWiring.wire_hosts(runtime, env)
  local player_data = env.player_data
  if HostWiring.has_method(player_data, "on_player_added") then
    player_data.runtime = runtime
    player_data.Save = env.save
    player_data.Vitals = runtime.life
    if env.opts.remote ~= nil then player_data.remote = env.opts.remote end
    player_data.Quest = { notify = function(_, kind, owner, fact) return runtime:notify_quest(kind, owner, fact) end }
  end
  if type(env.opts.fish_carrier) == "table" and env.opts.remote ~= nil then
    env.opts.fish_carrier.remote = env.opts.remote
  end
  SwingRegistry.set_clock(function() return env.clock.now() end)
  local save = env.save
  if HostWiring.has_method(save, "load_into") or HostWiring.has_method(save, "start") then
    if HostWiring.has_method(player_data, "send_item_bar") then save.player_data = player_data end
    save.clock = env.clock
    save.get_players = function() return HostWiring.active_player_list(env) end
    save.on_ready = function(player, data) runtime:on_save_ready(player, data) end
  end
  local platform = env.platform
  if type(platform) == "table" then
    if env.opts.remote ~= nil then platform.remote = env.opts.remote end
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
end

return HostWiring
