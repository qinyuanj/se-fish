-- 服务端 Spoke 运行时总控与离场三步协议编排器（ADR-0032 / L1 server.server_runtime）：
-- 持有唯一 SpokeClock、SharedWorld 与在线 Player，编排离场三步协议与重进排空栅栏。
-- new 只做归一化与装配；具体细节由 HostWiring / PlayerSession / FishSnapshot 承担，共享依赖存于 runtime_env。

local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Player = require("server.gameplay.player")
local Fish = require("server.gameplay.fish")
local PkDamageFilter = require("server.gameplay.shared.pk_damage_filter")
local LifeFacade = require("server.gameplay.shared.life_facade")
local HostLifecycle = require("server.runtime.host_lifecycle")
local HostWiring = require("server.runtime.host_wiring")
local PlayerSession = require("server.runtime.player_session")
local FishSnapshot = require("server.runtime.fish_snapshot")

local ServerRuntime = {}
local RuntimeBehavior = {}
local current_runtime = nil

function ServerRuntime.current() return current_runtime end
function ServerRuntime.set_current(rt) current_runtime = rt end

local function build_fish_host(env)
  local net, wq, combat = env.ports.net, env.ports.world_query, env.ports.combat
  ---@type table<string, any>
  local fish_host = Fish.new({ clock = env.clock, zone_snapshot = env.zone_snapshot })
  fish_host.ai_projection = combat.ai
  fish_host.logger = env.opts.logger
  fish_host.get_player_tree = function(_, player)
    return HostWiring.is_valid_player(player) and env.player_trees[player.UserId] or nil
  end
  fish_host.on_state_changed = function() env.fish_dirty = true end
  fish_host.CreateUnit, fish_host.World = wq.create_unit, wq.world_service
  fish_host.physics, fish_host.players_service = wq.physics, wq.players_service
  fish_host.cast, fish_host.ai = combat.cast, combat.fish_ai
  fish_host.ability_api, fish_host.Ability = combat.ability_api, combat.fish_ability
  fish_host.Modifier, fish_host.remote = env.modifier_service, net.remote
  fish_host.now = function() return env.clock.now() end
  fish_host.players = function() return HostWiring.active_player_list(env) end
  return fish_host
end

function RuntimeBehavior.start(self)
  if self.world and not self.world:is_disposed() then return self.world end
  self.world = HostWiring.spawn_world(self)
  HostWiring.bind_world_actions(self)
  HostWiring.bind_core_actions(self)
  HostLifecycle.start_host_services(self)
  return self.world
end

function RuntimeBehavior.mark_started(self)
  local env = self.runtime_env
  self:start()
  self._started = true
  local queued = {}
  for user_id, entry in pairs(env.ready_queue) do
    queued[#queued + 1] = { user_id = user_id, entry = entry }
  end
  table.sort(queued, function(a, b) return tostring(a.user_id) < tostring(b.user_id) end)
  for _, item in ipairs(queued) do
    env.ready_queue[item.user_id] = nil
    local player = item.entry[1]
    local tree = self:on_save_ready(player, item.entry[2])
    if tree ~= nil then
      if HostWiring.has_method(env.player_data, "send_item_bar") then
        HostWiring.safe_call(env.opts.logger, "mark_started_send_item_bar", function()
          env.player_data:send_item_bar(player, true)
        end)
      elseif type(tree.push_item_bar_state) == "function" then
        HostWiring.safe_call(env.opts.logger, "mark_started_push_item_bar", function()
          tree:push_item_bar_state()
        end)
      end
    end
  end
end

function RuntimeBehavior.get_world(self) return self.world end
function RuntimeBehavior.get_player_tree(self, user_id) return self.runtime_env.player_trees[user_id] end
function RuntimeBehavior.get_entity_modifiers(self) return self.runtime_env.entity_modifiers end
function RuntimeBehavior.is_leaving(self, user_id) return self.runtime_env.leaving_players[user_id] ~= nil end
function RuntimeBehavior.is_client_lost(self, user_id) return self.runtime_env.client_lost_players[user_id] ~= nil end

function RuntimeBehavior.apply_player_growth(self, player)
  local tree = HostWiring.is_valid_player(player) and self.runtime_env.player_trees[player.UserId]
  return Player.apply_growth(tree, self.life, player)
end

function RuntimeBehavior.record_landing(self, player, event)
  if self:is_leaving(player and player.UserId) then return false, "leaving" end
  local tree = player and self.runtime_env.player_trees[player.UserId]
  local compendium = tree and tree.compendium
  if not compendium then return false, "unavailable" end
  return compendium:record_landing(player, event)
end

function RuntimeBehavior.notify_quest(self, kind, player, payload)
  if self:is_leaving(player and player.UserId) then return false end
  local tree = player and self.runtime_env.player_trees[player.UserId]
  local quest = tree and tree.quest
  return quest and quest:notify(kind, player, payload) or false
end

local function call_fishing(self, player, method, ...)
  local fishing = HostWiring.fishing_of(self, player)
  if fishing and type(fishing[method]) == "function" then
    return true, fishing[method](fishing, ...)
  end
  return false
end

function RuntimeBehavior.push_cast_state(self, player)
  return (call_fishing(self, player, "push_state"))
end

function RuntimeBehavior.abort_cast(self, player)
  local ok, res = call_fishing(self, player, "abort")
  return ok and res == true
end

function RuntimeBehavior.set_next_fish(self, player, fish_id)
  local ok, res = call_fishing(self, player, "set_next_fish", fish_id)
  return ok and res == true
end

function RuntimeBehavior.clear_client_lost(self, player)
  if not HostWiring.is_valid_player(player) then return false end
  return PlayerSession.clear_client_lost(self.runtime_env, player.UserId, true)
end

function RuntimeBehavior.dispatch_interact(self, actor, payload)
  if self:is_leaving(actor and actor.UserId) then return false end
  if type(payload) == "table" and payload.target == GameCfg.Rescue.Target then
    return self.life:rescue_action(actor, payload)
  end
  local tree = self.runtime_env.player_trees[actor and actor.UserId]
  return tree and tree:dispatch_action("interact", payload) or false
end

RuntimeBehavior.dispatch_shop = HostWiring.forward_action("shop")
RuntimeBehavior.lottery_action = HostWiring.forward_action("lottery")
RuntimeBehavior.blindbox_action = HostWiring.forward_action("blindbox")
RuntimeBehavior.lottery_state = HostWiring.forward_action("lottery_state")
RuntimeBehavior.blindbox_state = HostWiring.forward_action("blindbox_state")
RuntimeBehavior.platform_shop_action = HostWiring.forward_action("platform_shop")

RuntimeBehavior.on_player_added = PlayerSession.on_player_added
RuntimeBehavior.on_save_ready = PlayerSession.on_save_ready
RuntimeBehavior.on_player_removing = PlayerSession.on_player_removing
RuntimeBehavior.on_player_lose_client = PlayerSession.on_player_lose_client
RuntimeBehavior.on_player_relay = PlayerSession.on_player_relay

RuntimeBehavior._publish_fish = FishSnapshot.publish_fish
function RuntimeBehavior.receive_landed(self, player, catch) return FishSnapshot.receive_landed(self, player, catch) end
RuntimeBehavior.drop_fish = FishSnapshot.drop_fish
RuntimeBehavior.fish_snapshot = FishSnapshot.fish_snapshot
function RuntimeBehavior.damage_fish(self, id, amount) return FishSnapshot.damage_fish(self, id, amount) end
RuntimeBehavior.fault_fish = FishSnapshot.fault_fish

local function update_host(opts, label, host, dt)
  if not HostWiring.has_method(host, "update") then return end
  if dt == nil then
    HostWiring.safe_call(opts.logger, label, function() host:update() end)
  else
    HostWiring.safe_call(opts.logger, label, function() host:update(dt) end)
  end
end

function RuntimeBehavior.step(self, dt, now)
  if not Number.is_finite_number(dt) or dt < 0 then return end
  local env = self.runtime_env
  local opts, combat = env.opts, env.ports.combat
  env.clock:step(dt, Number.is_finite_number(now) and now or nil)
  update_host(opts, "save_update", env.save)
  update_host(opts, "platform_update", env.platform)
  update_host(opts, "fish_ability_update", combat.fish_ability, dt)
  update_host(opts, "fish_carrier_update", combat.fish_carrier, dt)
  if env.entity_modifiers then env.entity_modifiers:step(env.clock.now()) end
  env.fish_host:enforce_escape_cap(nil)
  self:_publish_fish()
end

function RuntimeBehavior.shutdown(self)
  local env = self.runtime_env
  local router = env.router or env.ports.net.router
  PlayerSession.dispose_players(env)
  for _, fish in ipairs(FishSnapshot.sorted_fish_list(env)) do
    env.fish_host:remove(fish)
  end
  HostLifecycle.dispose_connections(self)
  HostLifecycle.release_bound_handlers(self)
  if self.world then self.world:dispose() end
  if router and type(router.shutdown) == "function" then router:shutdown() end
  HostLifecycle.stop_host_services(self)
  Player.reset_gm_if_owner(env.bound_gm_get_tree)
  env.bound_gm_get_tree = nil
  HostLifecycle.reset_state(self)
  if current_runtime == self then current_runtime = nil end
end

local function wire_hooks(runtime, env)
  local net, storage, wq = env.ports.net, env.ports.storage, env.ports.world_query
  env.fish_host.Quest = {
    notify = function(_, kind, owner, fact) return runtime:notify_quest(kind, owner, fact) end,
  }
  env.bound_gm_get_tree = function(user_id) return runtime:get_player_tree(user_id) end
  Player.configure_gm({
    player_data = storage.player_data,
    save = storage.save,
    remote = net.remote,
    players_service = wq.players_service or function() return HostWiring.active_player_list(env) end,
    get_tree = env.bound_gm_get_tree,
    cast = { set_next_fish = function(_, target, fishId) return runtime:set_next_fish(target, fishId) end },
    vitals = {
      set_health = function(_, target, value) return runtime.life:set_health(target, value) end,
      set_hunger = function(_, target, value) return runtime.life:set_hunger(target, value) end,
      max_health_of = function(_, target) return runtime.life:max_health_of(target) end,
      snapshot_health = function(_, target) return runtime.life:snapshot_health(target) end,
      phase = function(_, target) return runtime.life:phase(target) end,
    },
  })
  env.fish_host.on_killed = function(killed)
    local world = runtime.world
    if world and type(world.on_carrier_killed) == "function" then world:on_carrier_killed(killed) end
  end
end

local function wire_fish_ability(runtime, env)
  local combat = env.ports.combat
  local services = {
    Vitals = runtime.life,
    Modifier = env.modifier_service,
    GM = { get_melee_damage = function(_, target, damage) return Player.get_melee_damage(target, damage) end },
    FishCarrier = combat.fish_carrier,
  }
  if combat.ability_api then
    combat.ability_api.behavior_services = services
    if type(combat.ability_api.set_cast_guard) == "function" then
      combat.ability_api.set_cast_guard(function(unit, _index) return runtime.life:can_cast(unit) end, "life")
    end
  end
  if not combat.fish_ability then return end
  combat.fish_ability.Modifier = env.modifier_service
  combat.fish_ability.ai = combat.fish_ai
  combat.fish_ability.behavior_services = services
end

local function wire_services(runtime, env)
  local wq, combat = env.ports.world_query, env.ports.combat
  local damage_filter = combat.damage_filter
  if damage_filter == nil then
    damage_filter = PkDamageFilter.make({
      squad = {
        same_squad = function(_, source, target)
          local squad = runtime.world and runtime.world.squad
          return squad and squad:same_squad(source, target) or false
        end,
      },
      zone_snapshot = env.zone_snapshot,
      zone_markers = wq.zone_markers,
      zones = wq.zones,
    })
  end
  runtime._max_health_of = combat.max_health_of
  runtime._damage_filter = function() return damage_filter end
  runtime.life = LifeFacade.new({
    player_trees = env.player_trees,
    active_players = env.active_players,
    opts = env.opts,
    ports = env.ports,
    get_max_health_of = function() return runtime._max_health_of end,
    get_damage_filter = function() return damage_filter end,
    set_damage_filter = function(filter) damage_filter = filter end,
  })
  env.fish_host.Vitals = runtime.life
  HostLifecycle.wire_hosts(runtime, env)
  wire_fish_ability(runtime, env)
end

local function build_runtime(env)
  local storage, combat = env.ports.storage, env.ports.combat
  ---@type table<string, any>
  local runtime = {
    clock = env.clock,
    world = nil,
    entity_modifiers = env.entity_modifiers,
    modifier = env.modifier_service,
    platform = storage.platform,
    fish_host = env.fish_host,
    runtime_env = env,
    _started = false,
  }
  for name, method in pairs(RuntimeBehavior) do runtime[name] = method end
  if not combat.cast then
    env.fish_host.cast = {
      PushState = function(_, player) return runtime:push_cast_state(player) end,
      abort = function(_, player) return runtime:abort_cast(player) end,
      set_next_fish = function(_, player, fish_id) return runtime:set_next_fish(player, fish_id) end,
    }
  end
  return runtime
end

function ServerRuntime.new(opts)
  opts = type(opts) == "table" and opts or {}
  local env = HostWiring.build_env(opts)
  env.fish_host = build_fish_host(env)
  local runtime = build_runtime(env)
  wire_hooks(runtime, env)
  wire_services(runtime, env)
  return runtime
end

return ServerRuntime
