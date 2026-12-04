-- 服务端运行时共享辅助与宿主装配：提供运行期环境构造、修饰器路由、世界启停与信号清理（L1 server.runtime.host_wiring）。

local GameCfg = require("common.rules.game_cfg")
local EngineRead = require("common.host.engine_read")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local SpokeClock = require("common.rules.spoke_clock")
local EntityEffects = require("server.gameplay.shared.entity_effects")
local PlayerInventoryActions = require("server.gameplay.player_tree.player_inventory_actions")
local SharedWorldTree = require("server.gameplay.shared.shared_world_tree")
local WorldRecords = require("server.gameplay.shared.world_records")
local InteractionPoints = require("server.host.interaction_points")
local ModifierLeaf = require("server.host.modifier_leaf")
local WorldSignalRouter = require("server.host.world_signal_router")
local RuntimePorts = require("server.runtime.runtime_ports")

local HostWiring = {}
HostWiring.normalize_ports = RuntimePorts.normalize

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
  local carrier_host = env.ports.combat.fish_carrier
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
---@param combat table
---@param clock table
---@return table?
function HostWiring.build_entity_store(combat, clock)
  if not combat.entity_modifiers then return nil end
  local em_opts = type(combat.entity_modifiers) == "table" and combat.entity_modifiers or {}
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
  local ports = HostWiring.normalize_ports(opts)
  local initial_now = Number.is_finite_number(opts.initial_now) and opts.initial_now or 0
  local clock = opts.clock or SpokeClock.new(initial_now)
  local router = ports.net.router
  if type(router) ~= "table" or type(router.bind_re) ~= "function" then
    router = WorldSignalRouter.new({
      clock = clock,
      remote = ports.net.remote or false,
      logger = opts.logger,
    })
  end
  local env = {
    opts = opts,
    ports = ports,
    clock = clock,
    router = router,
    zone_snapshot = ports.world_query.zone_snapshot,
    player_data = ports.storage.player_data,
    save = ports.storage.save,
    platform = ports.storage.platform,
    current_players = {},
    active_players = {},
    player_trees = {},
    leaving_players = {},
    client_lost_players = {},
    ready_queue = {},
    fish_dirty = false,
    fish_state_seq = 0,
    last_fish_signature = "",
    last_weak_pose_signature = "",
    last_weak_pose_at = nil,
    carrier_died_handler = nil,
    bound_damage_listener = nil,
    bound_carrier_remote = nil,
    bound_shop_action = nil,
    bound_gm_get_tree = nil,
    entity_modifiers = nil,
    fish_host = nil,
    modifier_service = nil,
  }
  if type(router.set_leaving_guard) == "function" then
    router:set_leaving_guard(function(user_id)
      return env.leaving_players[user_id] ~= nil
    end)
  end
  env.entity_modifiers = HostWiring.build_entity_store(ports.combat, env.clock)
  env.modifier_service = HostWiring.build_modifier_service(env)
  return env
end

--- 拉起全局唯一的 SharedWorldTree 并返回（拆分前 new 体内 start 的 spawn 段）。
---@param self table
---@return table
function HostWiring.spawn_world(self)
  local env = self.runtime_env
  local opts = env.opts
  local net, storage, wq = env.ports.net, env.ports.storage, env.ports.world_query
  return SharedWorldTree.spawn({
    clock = env.clock,
    zones = wq.zones,
    zone_snapshot = env.zone_snapshot,
    logger = opts.logger,
    on_mount_zone = opts.on_mount_zone,
    on_mount_world = function(scope, world)
      WorldRecords.mount(scope, world, {
        player_data = storage.player_data,
        remote = net.remote,
        router = env.router,
        task_service = wq.task_service,
      })
      if type(opts.on_mount_world) == "function" then opts.on_mount_world(scope, world) end
    end,
    create_unit = wq.create_unit,
    remote = net.remote,
    task_service = wq.task_service,
    bait_spots = wq.bait_spots,
    player_data = storage.player_data,
    save = storage.save,
    interact = wq.interact or InteractionPoints,
    players_service = wq.players_service,
    session_epoch = storage.delivery_epoch,
    lookup_tree = function(player)
      if not HostWiring.is_valid_player(player) then return nil end
      return env.player_trees[player.UserId]
    end,
  })
end

local function guard_actor_tree(self, actor, method_name, ...)
  if not HostWiring.is_valid_player(actor) or self:is_leaving(actor.UserId) then return false end
  local tree = self.runtime_env.player_trees[actor.UserId]
  if not tree or tree.player ~= actor or type(tree[method_name]) ~= "function" then return false end
  return tree[method_name](tree, ...)
end

local function guard_world_action(self, actor, method_name, ...)
  if not HostWiring.is_valid_player(actor) or self:is_leaving(actor.UserId) then return false end
  local world = self.world
  if not world or type(world[method_name]) ~= "function" then return false end
  return world[method_name](world, actor, ...)
end

local function bind_opt_or_re(self, opt_key, re_name, bind_opts, fn, allow_re)
  local env = self.runtime_env
  local net = env.ports.net
  if type(net[opt_key]) == "function" then
    net[opt_key](function(...) return fn(true, ...) end)
  elseif allow_re then
    env.router:bind_re(re_name, bind_opts, function(...) fn(false, ...) end)
  end
end

--- 世界级动作绑定：摆渡与小队（每局只绑一次）。
---@param self table
function HostWiring.bind_world_actions(self)
  local net = self.runtime_env.ports.net
  if not self._ferry_bound then
    self._ferry_bound = true
    if type(net.bind_ferry_action) == "function" then
      net.bind_ferry_action(function(actor, payload)
        local ferry = self.world and self.world.ferry
        return ferry and ferry:handle(actor, payload) or false
      end)
    end
  end
  if not self._party_bound then
    self._party_bound = true
    if type(net.bind_party_action) == "function" then
      net.bind_party_action(function(actor, payload)
        if self:is_leaving(actor and actor.UserId) then return false end
        local squad = self.world and self.world.squad
        return squad and squad:handle(actor, payload) or false
      end)
    end
    if type(net.bind_party_state_request) == "function" then
      net.bind_party_state_request(function(actor)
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
  local net = env.ports.net
  bind_opt_or_re(self, "bind_survival_action", Protocol.C2S.SurvivalAction, nil, function(skip_cd, actor, payload)
    return guard_actor_tree(self, actor, "handle_survival_action", payload, skip_cd)
  end, true)
  local on_special_action = function(actor, ...) return guard_actor_tree(self, actor, "handle_special_item_action", ...) end
  local on_special_query = function(actor, ...) return guard_actor_tree(self, actor, "handle_special_item_query", ...) end
  if type(net.bind_special_item_action) == "function" then
    net.bind_special_item_action(on_special_action, on_special_query)
  else
    env.router:bind_re(Protocol.C2S.SpecialItemAction, nil, on_special_action)
    env.router:bind_re(Protocol.C2S.SpecialItemStateRequest, nil, on_special_query)
  end
  bind_opt_or_re(self, "bind_loot_request", Protocol.C2S.RequestLoot, nil, function(skip_cd, actor)
    return guard_world_action(self, actor, "handle_loot_request", skip_cd)
  end, true)
  local on_item_bar_action = function(actor, payload, skip_cd)
    if not HostWiring.is_valid_player(actor) or self:is_leaving(actor.UserId) then return false end
    local tree = env.player_trees[actor.UserId]
    if tree then
      if tree.player ~= actor or type(tree.dispatch_action) ~= "function" then return false end
      return tree:dispatch_action("item_bar", payload)
    end
    if env.player_data ~= nil then
      local raw = HostWiring.has_method(env.player_data, "get_raw_data") and env.player_data:get_raw_data(actor) or nil
      PlayerInventoryActions.handle_unready_payload({
        remote = net.remote, save = env.save,
        world = self.world, world_of = function() return self.world end,
      }, actor, raw, payload)
      return true
    end
    return guard_world_action(self, actor, "handle_item_bar_action", payload, skip_cd)
  end
  local on_request_item_bar = function(actor)
    if not HostWiring.is_valid_player(actor) or self:is_leaving(actor.UserId) then return false end
    self:clear_client_lost(actor)
    local tree = env.player_trees[actor.UserId]
    if tree then
      if tree.player ~= actor or type(tree.push_item_bar_state) ~= "function" then return false end
      return tree:push_item_bar_state()
    end
    if HostWiring.has_method(env.player_data, "send_item_bar") then
      return env.player_data:send_item_bar(actor, true)
    end
    return false
  end
  if type(net.bind_item_bar_action) == "function" then
    net.bind_item_bar_action(function(actor, payload)
      return on_item_bar_action(actor, payload, true)
    end, on_request_item_bar)
  elseif net.bind_item_bar_action ~= false then
    env.router:bind_re(Protocol.C2S.ItemBarAction, nil, function(actor, payload)
      on_item_bar_action(actor, payload, false)
    end)
    env.router:bind_re(Protocol.C2S.RequestItemBar, { cooldown = GameCfg.Items.ActionCooldownSec }, on_request_item_bar)
  end
end

return HostWiring
