-- 服务端玩家会话与离场三步协议编排：负责玩家入场登记、存档就绪建树、玩家态动作绑定与离场排空重进放行（L1 server.runtime.player_session）。

local EngineRead = require("common.host.engine_read")
local Player = require("server.gameplay.player")
local BodyProjection = require("server.host.body_projection")
local ModifierProjection = require("server.host.modifier_projection")
local AbilityAdapter = require("server.host.ability_adapter")
local SwingRegistry = require("server.rules.swing_registry")
local HostWiring = require("server.runtime.host_wiring")

local PlayerSession = {}

local function is_ready_data(player, data)
  return type(data) == "table"
      and data.Player == player
      and data.inited == true
      and data.load_state == "ready"
end

--- 存档就绪前置校验：必须是在场当前玩家、且仍是该玩家当前代次的数据。
---@param env table
---@param player any
---@param data any
---@return boolean
function PlayerSession.accept_ready_data(env, player, data)
  local user_id = player.UserId
  if env.current_players[user_id] ~= player or env.leaving_players[user_id] then return false end
  local opts = env.opts
  if type(opts.is_player_data_current) == "function" then
    if not HostWiring.safe_call(opts.logger, "is_player_data_current", opts.is_player_data_current, player, data) then
      return false
    end
    return true
  end
  if HostWiring.has_method(env.player_data, "on_player_added") and HostWiring.has_method(env.player_data, "get_data_inst")
      and env.player_data:get_data_inst(player) ~= data then
    return false
  end
  return true
end

--- 玩家树的效果挂载参数：宿主效果表 + 槽位修饰叶挂载器。
---@param combat table
---@return table?
function PlayerSession.build_effects_opts(combat)
  if type(combat.player_effects) ~= "table" and not combat.modifier_leaf then return nil end
  local effects_opts = {}
  if type(combat.player_effects) == "table" then
    for k, v in pairs(combat.player_effects) do
      effects_opts[k] = v
    end
  end
  if combat.modifier_leaf and effects_opts.on_mount_modifier_leaf == nil then
    local ml_opts = type(combat.modifier_leaf) == "table" and combat.modifier_leaf or nil
    effects_opts.on_mount_modifier_leaf = ModifierProjection.make_slot_mounter(ml_opts)
  end
  return effects_opts
end

---@param opts table
---@param combat table
---@return table
function PlayerSession.build_mounts(opts, combat)
  local mounts = {}
  local base = type(opts.player_mounts) == "table" and opts.player_mounts or nil
  if base then
    for k, v in pairs(base) do mounts[k] = v end
  end
  local base_leaves = base and base.leaves
  mounts.leaves = function(s, pt)
    BodyProjection.mount(s, pt, type(combat.body_leaf) == "table" and combat.body_leaf or nil)
    if combat.ability_leaf then AbilityAdapter.mount(s, pt, type(combat.ability_leaf) == "table" and combat.ability_leaf or nil) end
    if type(base_leaves) == "function" then base_leaves(s, pt) end
  end
  return mounts
end

--- 取玩家树上绑定的存档实例，取不到时退回原始 data。
---@param storage table
---@param player any
---@param data any
---@param logger any
---@return table
function PlayerSession.resolve_tree_data(storage, player, data, logger)
  local tree_data = data
  if storage.player_data and type(storage.player_data.get_data_inst) == "function" then
    local inst = HostWiring.safe_call(logger, "resolve_tree_data", storage.player_data.get_data_inst, storage.player_data, player)
    if type(inst) == "table" then tree_data = inst end
  end
  return tree_data
end

--- 玩家态动作绑定（武器/施法/收线/交互/商店/抽奖/盲盒/烧烤，每局只绑一次）。
---@param self table
function PlayerSession.bind_player_actions(self)
  if self._player_actions_bound then return end
  self._player_actions_bound = true
  local env = self.runtime_env
  local net, combat = env.ports.net, env.ports.combat
  local grill_handler = HostWiring.forward_action("grill")
  local bindings = {
    bind_weapon_action = function(actor, payload)
      if self:is_leaving(actor and actor.UserId) then return false end
      return self.life:weapon_action(actor, payload)
    end,
    bind_cast_action = function(actor, payload)
      if self:is_leaving(actor and actor.UserId) then return false end
      local fishing = HostWiring.fishing_of(self, actor)
      if not fishing then return false end
      return fishing:cast(payload)
    end,
    bind_reel_action = function(actor, kind, payload)
      if self:is_leaving(actor and actor.UserId) then return false end
      local fishing = HostWiring.fishing_of(self, actor)
      if not fishing then return false end
      return fishing:reel(kind, payload)
    end,
    bind_interact_action = function(actor, payload) return self:dispatch_interact(actor, payload) end,
    bind_shop_action = function(actor, payload) return self:dispatch_shop(actor, payload) end,
    bind_lottery_action = function(actor, payload) return self:lottery_action(actor, payload) end,
    bind_blindbox_action = function(actor, payload) return self:blindbox_action(actor, payload) end,
    bind_grill_action = function(actor, payload) return grill_handler(self, actor, payload) end,
  }
  for key, fn in pairs(bindings) do
    if type(net[key]) == "function" then net[key](fn) end
  end
  if type(combat.register_cast_guard) == "function" then
    combat.register_cast_guard(function(unit, index) return self.life:weapon_cast_guard(unit, index) end)
  end
end

--- 为就绪玩家建 Player，登记在场表并挂全部玩家态动作绑定。
---@param self table
---@param player any
---@param data any
---@param world table
---@param effects_opts table?
---@param mounts table
---@return table
function PlayerSession.spawn_player_tree(self, player, data, world, effects_opts, mounts)
  local env = self.runtime_env
  local opts = env.opts
  local net, storage, wq, combat = env.ports.net, env.ports.storage, env.ports.world_query, env.ports.combat
  local user_id = player.UserId
  local growth_writer = combat.growth_writer
  if growth_writer == nil then
    growth_writer = function(target_player) return self:apply_player_growth(target_player) end
  end
  local player_tree = Player.spawn({
    player = player,
    data = PlayerSession.resolve_tree_data(storage, player, data, opts.logger),
    clock = env.clock,
    logger = opts.logger,
    world = world,
    effects = effects_opts,
    mounts = mounts,
    on_leave_finalize = opts.on_leave_finalize,
    ports = {
      net = {
        remote = net.remote,
        router = env.router,
        on_item_bar_state = net.on_item_bar_state,
      },
      storage = {
        save = storage.save,
        player_data = storage.player_data,
        platform = storage.platform,
        records = world and world.records,
        delivery_epoch = storage.delivery_epoch,
        compendium = storage.compendium,
        quest = storage.quest,
      },
      world_query = {
        zone_snapshot = env.zone_snapshot,
        world_service = wq.world_service,
        players_service = wq.players_service,
        physics = wq.physics,
        task_service = wq.task_service,
        archive_service = wq.archive_service,
        story_service = wq.story_service,
        create_unit = wq.create_unit,
        lottery_in_range = wq.lottery_in_range,
        fish_units = wq.fish_units,
        players = function() return HostWiring.active_player_list(env) end,
        lookup_tree = function(target_user_id) return env.player_trees[target_user_id] end,
        random = opts.random,
      },
      combat = {
        vitals = self.life,
        ability = combat.ability,
        fish_unit = combat.fish_unit or env.fish_host,
        fish_carrier = combat.fish_carrier,
        new_hit = function(source, category) return self.life:new_hit(source, category) end,
        apply_hit = function(hit, target, amount) return self.life:apply_hit(hit, target, amount) end,
        apply_effect = function(source, target, kind) return env.modifier_service:apply(source, target, kind) end,
        damage_filter = self._damage_filter,
        damage_context = function() return self.life end,
        speed_writer = combat.speed_writer,
        growth_writer = growth_writer,
        max_health_of = function(target_player) return self._max_health_of and self._max_health_of(target_player) end,
        on_downed = function(target_player)
          local fish_host = env.fish_host
          if fish_host and type(fish_host.on_died) == "function" then
            local ok_d, err_d = pcall(fish_host.on_died, fish_host, target_player)
            if not ok_d then
              print("[PlayerSession] operation=fish_host.on_died", "player=" .. tostring(target_player and target_player.UserId), tostring(err_d))
            end
          end
          if type(combat.on_player_downed) == "function" then combat.on_player_downed(target_player) end
        end,
      },
    },
  })
  env.active_players[user_id] = player
  env.player_trees[user_id] = player_tree
  if world and world.squad then world.squad:on_player_added(player) end
  SwingRegistry.set_clock(function() return env.clock.now() end)
  if player_tree.set_damage_filter and self._damage_filter then
    player_tree:set_damage_filter(self._damage_filter())
  end
  HostWiring.safe_call(opts.logger, "on_player_ready", opts.on_player_ready, player, data, player_tree)
  PlayerSession.bind_player_actions(self)
  return player_tree
end

--- 离场栅栏条目：cleaned 表示 Step 1/2 已完成，waiting 是排空期间等待同账号重进的玩家。
---@class LeavingEntry
---@field cleaned boolean
---@field waiting any

--- 离场前排空的持久化 owner：顺序固定为图鉴 → 任务 → 剧情。
local FLUSH_OWNERS = { "compendium", "quest", "story" }

--- 前置异步脏写：图鉴/任务/剧情各自落盘，未完成时返回 true 表示继续等待。
---@param self table
---@param player any
---@param leaving LeavingEntry
---@return boolean
function PlayerSession.flush_before_leave(self, player, leaving)
  local progress_tree = self.runtime_env.player_trees[player.UserId]
  if not progress_tree then return false end
  local expected, finished, collecting = 0, 0, true
  local function one_done()
    finished = finished + 1
    if not collecting and expected > 0 and finished >= expected then
      PlayerSession.continue_removing(self, player, leaving)
    end
  end
  for _, key in ipairs(FLUSH_OWNERS) do
    local owner = progress_tree[key]
    if owner and owner:flush_before_leave(player, one_done) then
      expected = expected + 1
    end
  end
  collecting = false
  return expected > 0 and finished ~= expected
end

--- 离场 Step 1/2：终镜像 + 逆序 dispose，并清理该玩家施加的持续效果；返回其是否在场。
---@param self table
---@param player any
---@param user_id any
---@return boolean
function PlayerSession.dispose_leaving_tree(self, player, user_id)
  local env = self.runtime_env
  local world = self.world
  if world and world.squad then
    HostWiring.safe_call(env.opts.logger, "小队离场退队", function() world.squad:on_player_removing(player) end)
  end
  local was_active = env.active_players[user_id] == player
  if was_active then env.active_players[user_id] = nil end

  local player_tree = env.player_trees[user_id]
  if not player_tree or player_tree.player ~= player then
    player_tree = nil
  else
    env.player_trees[user_id] = nil
  end

  if player_tree then
    -- 离场三步协议 Step 1/2：终镜像写出 + 同步逆序 dispose
    player_tree:begin_leave()
    player_tree:dispose()
  end
  self:_publish_fish()
  for _, other_tree in pairs(env.player_trees) do
    if other_tree and type(other_tree.clear_modifiers_by_source) == "function" then
      other_tree:clear_modifiers_by_source(player)
    end
  end
  if env.entity_modifiers then env.entity_modifiers:clear_by_source(player) end
  return was_active
end

--- 离场 Step 3：宿主持久化回调 + 异步排空栅栏，等落盘完成再放同账号重进。
---@param self table
---@param player any
---@param leaving LeavingEntry
---@param user_id any
---@param was_active boolean
function PlayerSession.handoff_leaving(self, player, leaving, user_id, was_active)
  local env = self.runtime_env
  local opts = env.opts
  local router = env.ports.net.router
  if self.world and type(self.world.clear_player_undo) == "function" then
    HostWiring.safe_call(opts.logger, "clear_player_undo", function() self.world:clear_player_undo(user_id) end)
  end
  if type(opts.on_player_removing) == "function" then
    HostWiring.safe_call(opts.logger, "on_player_removing", opts.on_player_removing, player, was_active)
  else
    if HostWiring.has_method(env.player_data, "on_player_removing") then
      HostWiring.safe_call(opts.logger, "player_data_removing", function() env.player_data:on_player_removing(player) end)
    end
    if HostWiring.has_method(env.platform, "on_player_removing") then
      HostWiring.safe_call(opts.logger, "platform_removing", function() env.platform:on_player_removing(player) end)
    end
  end
  if HostWiring.has_method(router, "on_player_removing") then
    HostWiring.safe_call(opts.logger, "router_removing", function() router:on_player_removing(player) end)
  end

  local function finish_drain()
    if env.leaving_players[user_id] ~= leaving then
      return
    end
    env.leaving_players[user_id] = nil
    env.current_players[user_id] = nil
    local waiting = leaving.waiting
    leaving.waiting = nil
    if waiting then
      self:on_player_added(waiting)
    end
  end

  if type(opts.after_idle) == "function" then
    opts.after_idle(user_id, finish_drain)
  elseif HostWiring.has_method(env.save, "after_idle") then
    env.save:after_idle(user_id, finish_drain)
  else
    finish_drain()
  end
end

--- 离场三步协议的驱动：脏写前置 → 终镜像与 dispose → 宿主持久化与排空栅栏。
---@param self table
---@param player any
---@param leaving LeavingEntry
function PlayerSession.continue_removing(self, player, leaving)
  local env = self.runtime_env
  local user_id = player.UserId
  if env.leaving_players[user_id] ~= leaving or leaving.cleaned then
    return
  end
  if PlayerSession.flush_before_leave(self, player, leaving) then return end
  local opts = env.opts
  if type(opts.flush_before_leave) == "function" then
    local waiting_flush = HostWiring.safe_call(opts.logger, "flush_before_leave", opts.flush_before_leave, player,
      function() PlayerSession.continue_removing(self, player, leaving) end)
    if waiting_flush then
      return
    end
  end

  leaving.cleaned = true
  local was_active = PlayerSession.dispose_leaving_tree(self, player, user_id)
  PlayerSession.handoff_leaving(self, player, leaving, user_id, was_active)
end

--- 按 id 顺序 dispose 全部玩家树。
---@param env table
function PlayerSession.dispose_players(env)
  local ids = {}
  for user_id in pairs(env.player_trees) do
    ids[#ids + 1] = user_id
  end
  table.sort(ids, function(a, b)
    return tostring(a) < tostring(b)
  end)
  for _, user_id in ipairs(ids) do
    local pt = env.player_trees[user_id]
    env.player_trees[user_id] = nil
    if pt then
      pt:dispose()
    end
  end
end

--- 玩家入场：离场栅栏中的玩家只登记等待，其余进入在场表并联手宿主。
---@param self table
---@param player any
function PlayerSession.on_player_added(self, player)
  local env = self.runtime_env
  if not HostWiring.is_valid_player(player) then
    return
  end
  local user_id = player.UserId
  local leaving = env.leaving_players[user_id]
  if leaving then
    leaving.waiting = player
    EngineRead.write_attribute(
      player, "SaveState",
      "pending",
      {
        context = "ServerRuntime.on_player_added (uid=" .. tostring(user_id) .. ")",
        logger = env.opts.logger,
      }
    )
    return
  end
  env.current_players[user_id] = player
  if self.world and self.world.ferry then self.world.ferry:on_player_added(player) end
  if type(env.opts.on_player_join_start) == "function" then
    HostWiring.safe_call(env.opts.logger, "on_player_join_start", env.opts.on_player_join_start, player)
  elseif HostWiring.has_method(env.player_data, "on_player_added") then
    HostWiring.safe_call(env.opts.logger, "player_data_added", function() env.player_data:on_player_added(player) end)
  end
end

--- 存档就绪：前置校验 → 积压或就绪队列 → 建 Player 并挂玩家态绑定。
---@param self table
---@param player any
---@param data any
---@return table?
function PlayerSession.on_save_ready(self, player, data)
  local env = self.runtime_env
  if not HostWiring.is_valid_player(player) then
    return nil
  end
  local user_id = player.UserId
  if not PlayerSession.accept_ready_data(env, player, data) then
    return nil
  end
  if env.active_players[user_id] == player then
    return env.player_trees[user_id]
  end
  if not is_ready_data(player, data) then
    return nil
  end
  if not self._started then
    env.ready_queue[user_id] = { player, data }
    return nil
  end

  local world = self:start()
  local effects_opts = PlayerSession.build_effects_opts(env.ports.combat)
  local mounts = PlayerSession.build_mounts(env.opts, env.ports.combat)
  return PlayerSession.spawn_player_tree(self, player, data, world, effects_opts, mounts)
end

local function active_session_uid(self, player)
  local env = self.runtime_env
  if not HostWiring.is_valid_player(player) then return nil end
  local uid = player.UserId
  if env.current_players[uid] ~= player or self:is_leaving(uid) then return nil end
  return uid
end

local function call_obj(env, label, obj, method, ...)
  if not HostWiring.has_method(obj, method) then return false, nil end
  local args = table.pack(...)
  return true, HostWiring.safe_call(env.opts.logger, label, function()
    return obj[method](obj, table.unpack(args, 1, args.n))
  end)
end

function PlayerSession.clear_client_lost(env, user_id, restore_autosave)
  local entry = user_id ~= nil and env.client_lost_players[user_id] or nil
  if entry == nil then return false end
  env.client_lost_players[user_id] = nil
  if restore_autosave ~= false and entry.paused_set and not entry.prev_paused then
    call_obj(env, "restore_autosave_on_reconnect", env.save, "set_autosave_paused", user_id, false)
  end
  return true
end

function PlayerSession.on_player_lose_client(self, player)
  local uid = active_session_uid(self, player)
  if uid == nil then return false end
  local env = self.runtime_env
  if env.client_lost_players[uid] ~= nil then return true end
  local has_st, st = call_obj(env, "lose_client_save_status", env.save, "status", uid)
  local prev_paused = has_st and type(st) == "table" and st.autosavePaused == true
  local has_set, ok = call_obj(env, "lose_client_pause_autosave", env.save, "set_autosave_paused", uid, true)
  env.client_lost_players[uid] = { prev_paused = prev_paused, paused_set = has_set and ok == true }
  return true
end

function PlayerSession.on_player_relay(self, player)
  local uid = active_session_uid(self, player)
  if uid == nil then return false end
  local env = self.runtime_env
  PlayerSession.clear_client_lost(env, uid, true)
  local tree = env.player_trees[uid]
  if tree == nil then return true end
  if not call_obj(env, "relay_push_item_bar", tree, "push_item_bar_state") then
    call_obj(env, "relay_send_item_bar", env.player_data, "send_item_bar", player, true)
  end
  return true
end

--- 玩家离场入口：登记离场栅栏并发起三步协议。
---@param self table
---@param player any
function PlayerSession.on_player_removing(self, player)
  local env = self.runtime_env
  if not HostWiring.is_valid_player(player) then
    return
  end
  local user_id = player.UserId
  local existing = env.leaving_players[user_id]
  if existing then
    if existing.waiting == player then
      existing.waiting = nil
    end
    return
  end
  if env.current_players[user_id] ~= player then
    return
  end
  PlayerSession.clear_client_lost(env, user_id, true)
  ---@type LeavingEntry
  local leaving = { cleaned = false, waiting = nil }
  env.leaving_players[user_id] = leaving
  if self.world and self.world.ferry then self.world.ferry:on_player_removing(player) end
  local queued = env.ready_queue[user_id]
  if queued and queued[1] == player then
    env.ready_queue[user_id] = nil
  end
  PlayerSession.continue_removing(self, player, leaving)
end

return PlayerSession
