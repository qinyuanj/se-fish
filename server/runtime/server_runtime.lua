-- 服务端 Spoke 运行时总控与离场三步协议编排器（ADR-0032 / L1 server.server_runtime）：
-- 持有唯一 SpokeClock、SharedWorldTree 与在线 PlayerTree，编排离场三步协议与重进排空栅栏。
-- new 只做归一化与装配；具体细节由 HostWiring / PlayerSession / FishSnapshot 承担，共享依赖存于 runtime_env。

local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local PlayerGrowth = require("server.gameplay.player_tree.player_growth")
local FishTree = require("server.gameplay.fish.fish_tree")
local PkDamageFilter = require("server.gameplay.shared.pk_damage_filter")
local PlayerGM = require("server.gameplay.player_tree.player_gm")
local LifeFacade = require("server.gameplay.shared.life_facade")
local HostLifecycle = require("server.runtime.host_lifecycle")
local HostWiring = require("server.runtime.host_wiring")
local PlayerSession = require("server.runtime.player_session")
local FishSnapshot = require("server.runtime.fish_snapshot")

local ServerRuntime = {}
local RuntimeBehavior = {}
local current_runtime = nil

function ServerRuntime.current()
  return current_runtime
end

function ServerRuntime.set_current(rt)
  current_runtime = rt
end

--- 鱼宿主：注入时钟、投影、日志与玩家查询钩子；钩子经 env 读取运行期状态，不直接捕获 runtime。
---@param env table
---@return table
local function build_fish_host(env)
  local opts = env.opts
  local net, wq, combat = env.ports.net, env.ports.world_query, env.ports.combat
  ---@type table<string, any>
  local fish_host = FishTree.new({ clock = env.clock, zone_snapshot = env.zone_snapshot })
  -- clock 已在构造期显式注入
  fish_host.ai_projection = combat.ai
  fish_host.logger = opts.logger
  fish_host.get_player_tree = function(_, player)
    return HostWiring.is_valid_player(player) and env.player_trees[player.UserId] or nil
  end
  fish_host.on_state_changed = function()
    env.fish_dirty = true
  end
  fish_host.CreateUnit = wq.create_unit
  fish_host.World = wq.world_service
  fish_host.physics = wq.physics
  fish_host.players_service = wq.players_service
  fish_host.cast = combat.cast
  fish_host.ai = combat.fish_ai
  fish_host.ability_api = combat.ability_api
  fish_host.Ability = combat.fish_ability
  fish_host.Modifier = env.modifier_service
  fish_host.remote = net.remote
  fish_host.now = function() return env.clock.now() end
  fish_host.players = function() return HostWiring.active_player_list(env) end
  return fish_host
end

--- 启动世界、绑定宿主动作通道、启动各宿主服务；重复调用返回同一个 world。
---@param self table
---@return table
function RuntimeBehavior.start(self)
  if self.world and not self.world:is_disposed() then
    return self.world
  end
  self.world = HostWiring.spawn_world(self)
  HostWiring.bind_world_actions(self)
  HostWiring.bind_core_actions(self)
  HostLifecycle.start_host_services(self)
  return self.world
end

--- 标记启动完成，并按 UserId 顺序补放启动前积压的就绪存档。
---@param self table
function RuntimeBehavior.mark_started(self)
  local env = self.runtime_env
  self:start()
  self._started = true
  local queued = {}
  for user_id, entry in pairs(env.ready_queue) do
    queued[#queued + 1] = { user_id = user_id, entry = entry }
  end
  table.sort(queued, function(a, b)
    return tostring(a.user_id) < tostring(b.user_id)
  end)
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

---@param self table
---@return table?
function RuntimeBehavior.get_world(self)
  return self.world
end

---@param self table
---@param user_id any
---@return table?
function RuntimeBehavior.get_player_tree(self, user_id)
  return self.runtime_env.player_trees[user_id]
end

--- 读取 PlayerTree 并单向投影体型、血量上限与移速。
---@param self table
---@param player any
---@return table
function RuntimeBehavior.apply_player_growth(self, player)
  local env = self.runtime_env
  local tree = HostWiring.is_valid_player(player) and env.player_trees[player.UserId]
  return PlayerGrowth.apply_growth(tree, self.life, player)
end

--- 记录一次上鱼事件，交图鉴结算。
---@param self table
---@param player any
---@param event any
function RuntimeBehavior.record_landing(self, player, event)
  if self:is_leaving(player and player.UserId) then return false, "leaving" end
  local tree = player and self.runtime_env.player_trees[player.UserId]
  local compendium = tree and tree.compendium
  if not compendium then return false, "unavailable" end
  return compendium:record_landing(player, event)
end

--- 任务事实通知。
---@param self table
---@param kind string
---@param player any
---@param payload any
function RuntimeBehavior.notify_quest(self, kind, player, payload)
  if self:is_leaving(player and player.UserId) then return false end
  local tree = player and self.runtime_env.player_trees[player.UserId]
  local quest = tree and tree.quest
  return quest and quest:notify(kind, player, payload) or false
end

---@param self table
---@param player any
---@return boolean
function RuntimeBehavior.push_cast_state(self, player)
  local fishing = HostWiring.fishing_of(self, player)
  if fishing and type(fishing.push_state) == "function" then
    fishing:push_state()
    return true
  end
  return false
end

---@param self table
---@param player any
---@return boolean
function RuntimeBehavior.abort_cast(self, player)
  local fishing = HostWiring.fishing_of(self, player)
  if fishing and type(fishing.abort) == "function" then return fishing:abort() == true end
  return false
end

---@param self table
---@param player any
---@param fish_id any
---@return boolean
function RuntimeBehavior.set_next_fish(self, player, fish_id)
  local fishing = HostWiring.fishing_of(self, player)
  if fishing and type(fishing.set_next_fish) == "function" then
    return fishing:set_next_fish(fish_id) == true
  end
  return false
end

---@param self table
---@return table?
function RuntimeBehavior.get_entity_modifiers(self)
  return self.runtime_env.entity_modifiers
end

---@param self table
---@param user_id any
---@return boolean
function RuntimeBehavior.is_leaving(self, user_id)
  return self.runtime_env.leaving_players[user_id] ~= nil
end

---@param self table
---@param user_id any
---@return boolean
function RuntimeBehavior.is_client_lost(self, user_id)
  return self.runtime_env.client_lost_players[user_id] ~= nil
end

--- 玩家客户端掉线/失联（LoseClient）：标记失联态并暂停自动存盘窗口。
---@param self table
---@param player any
---@return boolean
function RuntimeBehavior.on_player_lose_client(self, player)
  return PlayerSession.on_player_lose_client(self, player)
end

--- 清理掉线标记并按需恢复自动存盘窗口。
---@param self table
---@param player any
---@return boolean
function RuntimeBehavior.clear_client_lost(self, player)
  if not HostWiring.is_valid_player(player) then return false end
  return PlayerSession.clear_client_lost(self.runtime_env, player.UserId, true)
end

--- 玩家原地重连/顶号就绪（OnRelay）：清除失联标记、恢复 autosave 并强制下发全量 ItemBarState 快照。
---@param self table
---@param player any
---@return boolean
function RuntimeBehavior.on_player_relay(self, player)
  return PlayerSession.on_player_relay(self, player)
end

--- 交互动作：救援目标转生命门面，其余交玩家树的分发器。
---@param self table
---@param actor any
---@param payload any
function RuntimeBehavior.dispatch_interact(self, actor, payload)
  if self:is_leaving(actor and actor.UserId) then return false end
  if type(payload) == "table" and payload.target == GameCfg.Rescue.Target then
    return self.life:rescue_action(actor, payload)
  end
  local tree = self.runtime_env.player_trees[actor and actor.UserId]
  return tree and tree:dispatch_action("interact", payload) or false
end

---@type fun(self: table, actor: any, payload: any): any
RuntimeBehavior.dispatch_shop = HostWiring.forward_action("shop")

--- 帧内时钟取值：非法或缺失时交回时钟自身累计。
---@param now number?
---@return number?
local function resolve_now(now)
  if Number.is_finite_number(now) then return now end
  return nil
end

--- 推进单个宿主的 update：宿主没有该方法时静默跳过。
---@param opts table
---@param label string
---@param host any
---@param dt number?
local function update_host(opts, label, host, dt)
  if not HostWiring.has_method(host, "update") then return end
  if dt == nil then
    HostWiring.safe_call(opts.logger, label, function() host:update() end)
    return
  end
  HostWiring.safe_call(opts.logger, label, function() host:update(dt) end)
end

--- 帧泵入口：推进时钟与各宿主 update，再推一次鱼战斗状态。
---@param self table
---@param dt number
---@param now number?
function RuntimeBehavior.step(self, dt, now)
  if not Number.is_finite_number(dt) or dt < 0 then
    return
  end
  local env = self.runtime_env
  local opts = env.opts
  local combat = env.ports.combat
  env.clock:step(dt, resolve_now(now))
  update_host(opts, "save_update", env.save)
  update_host(opts, "platform_update", env.platform)
  update_host(opts, "fish_ability_update", combat.fish_ability, dt)
  update_host(opts, "fish_carrier_update", combat.fish_carrier, dt)
  if env.entity_modifiers then
    env.entity_modifiers:step(env.clock.now())
  end
  env.fish_host:enforce_escape_cap(nil)
  self:_publish_fish()
end

--- 玩家入场：离场栅栏中的玩家只登记等待，其余进入在场表并联手宿主。
---@param self table
---@param player any
function RuntimeBehavior.on_player_added(self, player)
  PlayerSession.on_player_added(self, player)
end

--- 存档就绪：前置校验 → 积压或就绪队列 → 建 PlayerTree 并挂玩家态绑定。
---@param self table
---@param player any
---@param data any
---@return table?
function RuntimeBehavior.on_save_ready(self, player, data)
  return PlayerSession.on_save_ready(self, player, data)
end

--- 玩家离场入口：登记离场栅栏并发起三步协议。
---@param self table
---@param player any
function RuntimeBehavior.on_player_removing(self, player)
  PlayerSession.on_player_removing(self, player)
end

--- 把鱼战斗状态推给客户端；签名未变化时跳过发送。
---@param self table
---@return boolean
function RuntimeBehavior._publish_fish(self)
  return FishSnapshot.publish_fish(self)
end

---@type fun(self: table, player: any, payload: any): any
RuntimeBehavior.lottery_action = HostWiring.forward_action("lottery")

---@type fun(self: table, player: any, payload: any): any
RuntimeBehavior.blindbox_action = HostWiring.forward_action("blindbox")

---@type fun(self: table, player: any): any
RuntimeBehavior.lottery_state = HostWiring.forward_action("lottery_state")

---@type fun(self: table, player: any): any
RuntimeBehavior.blindbox_state = HostWiring.forward_action("blindbox_state")

---@type fun(self: table, player: any, payload: any): any
RuntimeBehavior.platform_shop_action = HostWiring.forward_action("platform_shop")

--- 客户端上报上鱼：落成落水鱼并入鱼宿主。
---@param self table
---@param player any
---@param catch any
function RuntimeBehavior.receive_landed(self, player, catch)
  return FishSnapshot.receive_landed(self, player, catch)
end

---@param self table
---@param player any
---@return boolean
function RuntimeBehavior.drop_fish(self, player)
  return FishSnapshot.drop_fish(self, player)
end

---@param self table
---@param user_id any
---@return table
function RuntimeBehavior.fish_snapshot(self, user_id)
  return FishSnapshot.fish_snapshot(self, user_id)
end

---@param self table
---@param id any
---@param amount number
---@return boolean, any
function RuntimeBehavior.damage_fish(self, id, amount)
  return FishSnapshot.damage_fish(self, id, amount)
end

---@param self table
---@param id any
---@param reason any
---@return boolean
function RuntimeBehavior.fault_fish(self, id, reason)
  return FishSnapshot.fault_fish(self, id, reason)
end

--- 收摊：按逆序拆玩家树、鱼、信号句柄与宿主服务，再复位共享状态。
---@param self table
function RuntimeBehavior.shutdown(self)
  local env = self.runtime_env
  local router = env.router or env.ports.net.router
  PlayerSession.dispose_players(env)
  for _, fish in ipairs(FishSnapshot.sorted_fish_list(env)) do
    env.fish_host:remove(fish)
  end
  HostLifecycle.dispose_connections(self)
  HostLifecycle.release_bound_handlers(self)
  if self.world then
    self.world:dispose()
  end
  if router and type(router.shutdown) == "function" then
    router:shutdown()
  end
  HostLifecycle.stop_host_services(self)
  if env.bound_gm_get_tree ~= nil and PlayerGM.get_tree == env.bound_gm_get_tree then
    PlayerGM.configure({})
  end
  env.bound_gm_get_tree = nil
  HostLifecycle.reset_state(self)
  if current_runtime == self then
    current_runtime = nil
  end
end

-- ===== 装配：runtime 表、宿主协作钩子与服务接线 =====

--- 鱼宿主与 GM 的协作钩子（拆分前 new 体内的 Quest / PlayerGM / on_killed 装配）。
---@param runtime table
---@param env table
local function wire_hooks(runtime, env)
  local net, storage, wq = env.ports.net, env.ports.storage, env.ports.world_query
  env.fish_host.Quest = {
    notify = function(_, kind, owner, fact) return runtime:notify_quest(kind, owner, fact) end,
  }
  env.bound_gm_get_tree = function(user_id) return runtime:get_player_tree(user_id) end
  PlayerGM.configure({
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
    if world and type(world.on_carrier_killed) == "function" then
      world:on_carrier_killed(killed)
    end
  end
end

--- 技能行为服务与施法守卫装配：直接挂载到 AbilityAPI，同时向 FishAbility 注入 Modifier 与 ai。
---@param runtime table
---@param env table
local function wire_fish_ability(runtime, env)
  local combat = env.ports.combat
  local services = {
    Vitals = runtime.life,
    Modifier = env.modifier_service,
    GM = PlayerGM,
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

--- 尾部服务接线（拆分前 new 体内的伤害过滤、生命门面与宿主挂载），顺序与拆分前一致。
---@param runtime table
---@param env table
local function wire_services(runtime, env)
  local opts = env.opts
  local wq, combat = env.ports.world_query, env.ports.combat
  local damage_filter = combat.damage_filter
  if damage_filter == nil then
    damage_filter = PkDamageFilter.make({
      party = {
        same_party = function(_, source, target)
          local squad = runtime.world and runtime.world.squad
          return squad and squad:same_party(source, target) or false
        end,
      },
      zone_snapshot = env.zone_snapshot,
      zone_markers = wq.zone_markers,
      zones = wq.zones,
    })
  end
  runtime._max_health_of = combat.max_health_of
  runtime._damage_filter = function()
    return damage_filter
  end
  runtime.life = LifeFacade.new({
    player_trees = env.player_trees,
    active_players = env.active_players,
    opts = opts,
    ports = env.ports,
    get_max_health_of = function() return runtime._max_health_of end,
    get_damage_filter = function() return damage_filter end,
    set_damage_filter = function(filter) damage_filter = filter end,
  })
  env.fish_host.Vitals = runtime.life
  HostLifecycle.wire_hosts(runtime, env)
  wire_fish_ability(runtime, env)
end

--- 装配 runtime 表并挂载 RuntimeBehavior 方法。
---@param env table
---@return table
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
  for name, method in pairs(RuntimeBehavior) do
    runtime[name] = method
  end
  if not combat.cast then
    env.fish_host.cast = {
      PushState = function(_, player) return runtime:push_cast_state(player) end,
      abort = function(_, player) return runtime:abort_cast(player) end,
      set_next_fish = function(_, player, fish_id) return runtime:set_next_fish(player, fish_id) end,
    }
  end
  return runtime
end

--- 装配一个新的服务端运行时；本函数只做归一化与装配，行为在 RuntimeBehavior。
---@param opts? table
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
