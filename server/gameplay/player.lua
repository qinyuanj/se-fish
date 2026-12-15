-- 服务端单玩家会话 Auto SpokeTree（ADR-0032 §1、§2、§3 / #295、#297-A1b）：
-- 仅在存档就绪时生成，树内按源码声明顺序排布四段因果流：
--   1. 存档与库存（SaveInventory + ItemBarSnapshot）2. 属性与效果派生（PlayerEffects）
--   3. 生存相位（Survival）4. 动作、特殊道具与设施会话（Actions）
-- 树底挂纯输出叶子、单批合并同步与离场终镜像 Reaction（含 weakRemaining）。
-- 本模块归 L2（server.gameplay），零反向依赖存量旧债务模块。
local DeepCopy = require("common.rules.deep_copy")
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Spoke = require("common.packages.spoke.api")
local ZoneMarkers = require("common.rules.zone_markers")
local PlayerPersistence = require("server.gameplay.player.persistence")
local PlayerAssembly = require("server.gameplay.player.assembly")
local PlayerGrowth = require("server.gameplay.player.growth")
local PlayerGM = require("server.gameplay.player.gm")
local Inventory = require("server.gameplay.player.inventory")

local SpokeTree = Spoke.SpokeTree
local Effect = Spoke.Effect
local State = Spoke.State
local Trigger = Spoke.Trigger

local is_non_negative_int = PlayerPersistence.is_non_negative_int
local normalize_held = PlayerPersistence.normalize_held

local Player = {}
Player.apply_growth = PlayerGrowth.apply_growth
Player.handle_unready_item_bar = Inventory.handle_unready_payload
Player.configure_gm = PlayerGM.configure

function Player.reset_gm_if_owner(get_tree)
  if get_tree ~= nil and PlayerGM.get_tree == get_tree then
    PlayerGM.configure({})
  end
end

function Player.get_melee_damage(player, base_damage)
  return PlayerGM:get_melee_damage(player, base_damage)
end

function Player.snapshot_gm_config()
  return {
    player_data = PlayerGM.player_data,
    save = PlayerGM.Save,
    cast = PlayerGM.cast,
    vitals = PlayerGM.Vitals,
    get_tree = PlayerGM.get_tree,
    remote = PlayerGM.remote,
    players_service = PlayerGM.players_service,
  }
end

local function fail_port(msg)
  error("Player.spawn: " .. msg, 3)
end

local function require_port(ports, name)
  local sub = ports[name]
  if type(sub) ~= "table" then
    fail_port("缺少窄端口 ports." .. name)
  end
  return sub
end

local function normalize_ports(opts)
  if opts.ports ~= nil then
    if type(opts.ports) ~= "table" then
      fail_port("ports 必须是 table")
    end
    local net = require_port(opts.ports, "net")
    local storage = require_port(opts.ports, "storage")
    local wq = require_port(opts.ports, "world_query")
    local combat = require_port(opts.ports, "combat")
    if net.remote ~= nil and (type(net.remote) ~= "table" or type(net.remote.get_re) ~= "function") then
      fail_port("ports.net.remote 缺少 get_re")
    end
    if storage.save ~= nil and storage.save ~= false then
      local save = storage.save
      if type(save) ~= "table"
          or (type(save.execute) ~= "function" and type(save.load_into) ~= "function"
              and type(save.resolve_request) ~= "function") then
        fail_port("ports.storage.save 缺少必需方法")
      end
    end
    if type(wq.zone_snapshot) ~= "table" then
      fail_port("ports.world_query.zone_snapshot 缺失")
    end
    return { net = net, storage = storage, world_query = wq, combat = combat }
  end
  return {
    net = {
      remote = opts.remote,
      on_item_bar_state = opts.on_item_bar_state,
    },
    storage = {
      save = opts.save,
      player_data = opts.player_data,
      platform = opts.platform,
      records = opts.records,
      delivery_epoch = opts.delivery_epoch,
      compendium = opts.compendium,
      quest = opts.quest,
    },
    world_query = {
      zone_snapshot = opts.zone_snapshot or ZoneMarkers.resolve_baked(GameCfg),
      world_service = opts.world_service,
      players_service = opts.players_service,
      physics = opts.physics,
      task_service = opts.task_service,
      archive_service = opts.archive_service,
      story_service = opts.story_service,
      create_unit = opts.create_unit,
      lottery_in_range = opts.lottery_in_range,
      fish_units = opts.fish_units,
      players = opts.players,
      lookup_tree = opts.lookup_tree,
      is_on_ferry = opts.is_on_ferry,
      random = opts.random,
    },
    combat = {
      vitals = opts.vitals,
      ability = opts.ability,
      fish_unit = opts.weapon_fish_unit or opts.fish_unit,
      fish_carrier = opts.fish_carrier,
      new_hit = opts.new_hit,
      apply_hit = opts.apply_hit,
      apply_effect = opts.apply_effect,
      damage_filter = opts.damage_filter,
      damage_context = opts.damage_context,
      speed_writer = opts.speed_writer,
      growth_writer = opts.growth_writer,
      max_health_of = opts.max_health_of,
      on_downed = opts.on_downed,
    },
  }
end

-- handle 行为表：方法名/参数/返回同拆分前；upvalue 统一从 self.tree_env 读。
local TreeBehavior = {}

-- 同形写入口生成器：列表型 set_* 深拷贝写 State，字符串型允许 nil。
local function list_setter(field)
  return function(self, value)
    if type(value) ~= "table" then
      return false
    end
    self.states[field]:set(DeepCopy.copy(value))
    return true
  end
end

local function string_setter(field)
  return function(self, value)
    if value ~= nil and type(value) ~= "string" then
      return false
    end
    self.states[field]:set(value)
    return true
  end
end

---handle 行为表与树构建段共用的上下文，由 Player.spawn 装配。
---@class PlayerEnv
---@field opts table
---@field ports table
---@field player table
---@field data table
---@field clock table
---@field mounts table
---@field container_ids table
---@field session_alive table
---@field states table<string, any>
---@field memos table<string, any>
---@field docks table<string, any>
---@field phase_slots table<string, any>
---@field handle table<string, any>
---@field finalizers table
---@field finalized boolean
---@field last_synced_coin any
---@field last_pushed_snapshot any
---@field item_bar_seq integer
---@field reserved_item_bar_seq integer|nil
---@field save_mirror_dirty boolean
---@field committing_tx boolean
---@field weak_touched boolean
---@field survival_dirty boolean

function TreeBehavior.batch(_, fn)
  if type(fn) ~= "function" then
    error("Player:batch 需要函数", 2)
  end
  return Spoke.batch(fn)
end

function TreeBehavior.set_coin(self, value)
  local states = self.states
  if not is_non_negative_int(value) then
    return false
  end
  states.coin:set(value)
  return true
end

function TreeBehavior.set_zone(self, zone_id)
  local states = self.states
  if type(zone_id) ~= "string" or zone_id == "" then
    return false
  end
  states.zone_id:set(zone_id)
  return true
end

TreeBehavior.set_item_bar = list_setter("item_bar")

TreeBehavior.set_backpack = list_setter("backpack")

TreeBehavior.set_weapons = list_setter("weapons")

TreeBehavior.set_bait = list_setter("bait")

function TreeBehavior.set_selected_slot(self, slot)
  local states = self.states
  if slot ~= nil and (not is_non_negative_int(slot) or slot < 1) then
    return false
  end
  states.selected_slot:set(slot)
  return true
end

TreeBehavior.set_selected_bait = string_setter("selected_bait")

TreeBehavior.set_selected_weapon = string_setter("selected_weapon")

function TreeBehavior.set_held(self, held)
  local states = self.states
  if held ~= nil and type(held) ~= "table" then
    return false
  end
  states.held:set(normalize_held(held))
  return true
end

function TreeBehavior.set_potion_count(self, item_id, count)
  local states = self.states
  if not is_non_negative_int(count) then
    return false
  end
  if item_id == "item168" then
    states.potion_big_count:set(count)
    return true
  end
  if item_id == "item167" then
    states.potion_speed_count:set(count)
    return true
  end
  return false
end

function TreeBehavior.set_upgrade_level(self, level)
  local states = self.states
  if not is_non_negative_int(level) or level > #GameCfg.Items.UpgradePrices then
    return false
  end
  states.upgrade_level:set(level)
  return true
end

TreeBehavior.set_shop_purchases = list_setter("shop_purchases")

TreeBehavior.set_shop_upgrades = list_setter("shop_upgrades")

function TreeBehavior.set_shop_upgrade(self, kind, level)
  local states = self.states
  local spec = type(kind) == "string" and GameCfg.Shop and GameCfg.Shop.UpgradeKinds
      and GameCfg.Shop.UpgradeKinds[kind]
  if not spec or not is_non_negative_int(level) then
    return false
  end
  ---@cast spec { MaxLevel: number }
  if level > spec.MaxLevel then
    return false
  end
  local next_upgrades = DeepCopy.copy(states.shop_upgrades:now() or {})
  next_upgrades[kind] = level
  states.shop_upgrades:set(next_upgrades)
  return true
end

function TreeBehavior.set_cooldown(self, key, expires_at)
  local states = self.states
  if type(key) ~= "string" or key == "" then
    return false
  end
  if expires_at ~= nil and not Number.is_finite_number(expires_at) then
    return false
  end
  local next_cooldowns = DeepCopy.copy(states.cooldowns:now() or {})
  next_cooldowns[key] = expires_at
  states.cooldowns:set(next_cooldowns)
  return true
end

function TreeBehavior.set_character(self, character)
  local states = self.states
  states.character:set(character)
  return true
end

function TreeBehavior.get_item_bar_snapshot(self)
  local memos = self.memos
  return DeepCopy.copy(memos.item_bar_snapshot:now())
end

function TreeBehavior.get_item_bar_seq(self)
  local env = self.tree_env
  if not env then return nil end
  local seq = math.max(env.item_bar_seq or 0, env.reserved_item_bar_seq or 0)
  return seq > 0 and seq or nil
end

function TreeBehavior.push_item_bar_state(self)
  local env = self.tree_env
  local memos, session_alive = self.memos, self.session_alive
  if self:is_disposed() or session_alive:now() == false then
    return false
  end
  local snapshot = memos.item_bar_snapshot:now()
  env.last_pushed_snapshot = snapshot
  PlayerPersistence.emit_item_bar_state(env, snapshot)
  return true
end

function TreeBehavior.flush_to_data(self, force_all)
  local env = self.tree_env
  PlayerPersistence.project_to_data(env, force_all ~= false)
end

function TreeBehavior.refresh_character(self)
  if self:is_disposed() then return false end
  return PlayerPersistence.refresh_character(self)
end

function TreeBehavior.dispatch_action(self, action, payload)
  local session_alive = self.session_alive
  if self:is_disposed() or session_alive:now() == false then return false end
  if action == "item_bar" and self.inventory_actions and type(self.inventory_actions.handle) == "function" then
    self.inventory_actions.handle(payload)
    return true
  end
  local trigger = self.actions[action]
  if not trigger then return false end
  local event = { payload = payload, result = false }
  trigger:invoke(event)
  return event.result
end

function TreeBehavior.mount_phase(self, phase_name, key, block)
  local phase_slots = self.tree_env.phase_slots
  local slot = phase_slots[phase_name]
  if not slot then
    error("Player:mount_phase 未知相位: " .. tostring(phase_name), 2)
  end
  if type(key) ~= "string" or key == "" then
    error("Player:mount_phase key 必须是非空字符串", 2)
  end
  if type(block) ~= "function" then
    error("Player:mount_phase block 必须是函数", 2)
  end
  if slot.blocks[key] == nil then
    slot.order[#slot.order + 1] = key
  end
  slot.blocks[key] = block
  if slot.active_dock and not self:is_disposed() and not self:is_faulted() then
    slot.active_dock:effect(key, block)
  end
end

function TreeBehavior.unmount_phase(self, phase_name, key)
  local phase_slots = self.tree_env.phase_slots
  local slot = phase_slots[phase_name]
  if not slot then
    error("Player:unmount_phase 未知相位: " .. tostring(phase_name), 2)
  end
  if slot.blocks[key] == nil then
    return
  end
  slot.blocks[key] = nil
  for i, existing in ipairs(slot.order) do
    if existing == key then
      table.remove(slot.order, i)
      break
    end
  end
  if slot.active_dock and not self:is_disposed() then
    slot.active_dock:drop(key)
  end
end

function TreeBehavior.register_leave_finalizer(self, fn)
  local finalizers = self.tree_env.finalizers
  if type(fn) ~= "function" then
    error("Player:register_leave_finalizer 需要函数", 2)
  end
  local entry = { fn = fn, active = true }
  finalizers[#finalizers + 1] = entry
  return function()
    entry.active = false
  end
end

-- 离场 Step 1：置 session_alive = false 触发终镜像写出与会话结算。
function TreeBehavior.begin_leave(self)
  local env = self.tree_env
  local session_alive = self.session_alive
  if self:is_disposed() then
    return
  end
  session_alive:set(false)
  -- 树此前异常进入 faulted 致 Reaction 未 flush 时，仍兜底执行离场终镜像（幂等）。
  if not env.finalized then
    PlayerPersistence.run_finalizers(env)
  end
end

-- 离场 Step 2：逆序拆除树内在场资源、相位与信号连接。
function TreeBehavior.dispose(self)
  if self.tree and not self.tree.is_detached then
    self.tree:dispose()
  end
end

function TreeBehavior.is_disposed(self)
  return self.tree ~= nil and self.tree.is_detached == true
end

function TreeBehavior.is_faulted(self)
  return self.tree ~= nil and self.tree.fault ~= nil
end

function TreeBehavior.fault(self)
  return self.tree and self.tree.fault or nil
end

--- 持久化快照回写进 Stage 1，仅变更项触发下游重算。
---@param source_data? table
---@param sync_opts? { force_push?: boolean }
function TreeBehavior.apply_save_snapshot(self, source_data, sync_opts)
  local env = self.tree_env
  if self:is_disposed() then return false end
  local updates, from_own_data, has_item_bar_update = PlayerPersistence.collect_save_updates(self, source_data)
  if updates == nil then return false end
  local prev_seq = env.item_bar_seq or 0
  local prev_pushed_snapshot = env.last_pushed_snapshot
  local prev_committing = env.committing_tx
  if from_own_data then env.committing_tx = true end
  local ok, err = pcall(Spoke.batch, function() -- 仅保证异常时恢复 committing_tx，不吞错
    for i = 1, #updates do
      updates[i][1]:set(updates[i][2])
    end
    if self._held_rod_failed then
      self.states.held_rod_retry:set(self.states.held_rod_retry:now() + 1)
    end
  end)
  env.committing_tx = prev_committing
  if not ok then error(err, 0) end
  if has_item_bar_update and (env.item_bar_seq or 0) == prev_seq
      and self.session_alive:now() ~= false and PlayerPersistence.has_item_bar_sink(env) then
    env.reserved_item_bar_seq = math.max(env.reserved_item_bar_seq or 0, prev_seq) + 1
  end
  local force_push = type(sync_opts) == "table" and sync_opts.force_push == true
  if force_push and env.last_pushed_snapshot == prev_pushed_snapshot then
    self:push_item_bar_state()
  end
  return true
end

--- 统一围绕 Player 执行 SaveHost CAS 事务：提交成功后将持久快照回写 Tree。
function TreeBehavior.execute_tx(self, save_host, operation, transform, callback)
  if self:is_disposed() then
    if type(callback) == "function" then callback(false, "disposed") end
    return false, "disposed"
  end
  return save_host:execute(self.player, self.data, operation, transform, function(written, result)
    if written and not self:is_disposed() then
      self:apply_save_snapshot(self.data)
    end
    if type(callback) == "function" then
      callback(written, result)
    end
  end)
end

---@param opts table { player: table, data: table, clock: table, world?: table, logger?: table, effects?: table, create_unit?: function, on_item_bar_state?: function, on_leave_finalize?: function, mounts?: table }
function Player.spawn(opts)
  if type(opts) ~= "table" then error("Player.spawn 需要参数表", 2) end
  local clock, player, data = opts.clock, opts.player, opts.data
  if type(clock) ~= "table" or type(clock.now) ~= "function" or type(clock.second) ~= "table"
      or type(clock.on_second) ~= "table" or type(clock.on_frame) ~= "table" then
    error("Player.spawn 需要有效的 SpokeClock 实例", 2)
  end
  if not EngineRead.is_valid_player(player, "Player.is_valid_player") then
    error("Player.spawn 需要有效的 player 对象（含 UserId）", 2)
  end
  if type(data) ~= "table" then error("Player.spawn 拒绝未就绪存档：缺少 data", 2) end
  if data.Player ~= player then error("Player.spawn 拒绝归属不匹配的存档对象", 2) end
  if data.inited ~= true or data.load_state ~= "ready" then
    error("Player.spawn 仅允许在存档就绪后生成（LoadState=" .. tostring(data.load_state) .. "）", 2)
  end

  local ports = normalize_ports(opts)
  local mounts = PlayerPersistence.tbl_or_empty(opts.mounts)
  local raw = PlayerPersistence.read_raw_sections(data)
  local ok_char, initial_character = EngineRead.read_character(player, { context = "Player.spawn", logger = opts.logger })

  local session_alive = State.new("Player.session_alive", true)
  local states = {}
  PlayerPersistence.init_all_states(states, raw, ok_char and initial_character or nil)

  local memos = {}
  local docks = {}
  local phase_slots = PlayerAssembly.make_phase_slots()

  ---@type table<string, any>
  local handle = {
    user_id = player.UserId,
    player = player,
    data = data,
    clock = clock,
    world = opts.world,
    session_alive = session_alive,
    states = states,
    memos = memos,
    docks = docks,
    actions = {
      weapon = Trigger.new("Player.weapon"),
      item_bar = Trigger.new("Player.item_bar"),
      grill = Trigger.new("Player.grill"),
      shop = Trigger.new("Player.shop"),
      interact = Trigger.new("Player.interact"),
      lottery = Trigger.new("Player.lottery"),
      lottery_state = Trigger.new("Player.lottery_state"),
      blindbox = Trigger.new("Player.blindbox"),
      blindbox_state = Trigger.new("Player.blindbox_state"),
      platform_shop = Trigger.new("Player.platform_shop"),
    },
    tree = nil,
  }

  ---@type PlayerEnv
  local env = {
    opts = opts,
    ports = ports,
    player = player,
    data = data,
    clock = clock,
    mounts = mounts,
    container_ids = GameCfg.Items.ContainerId,
    session_alive = session_alive,
    states = states,
    memos = memos,
    docks = docks,
    phase_slots = phase_slots,
    handle = handle,
    finalizers = {},
    finalized = false,
    last_synced_coin = nil,
    last_pushed_snapshot = nil,
    item_bar_seq = 0,
    reserved_item_bar_seq = nil,
    save_mirror_dirty = false,
    committing_tx = false,
    weak_touched = (raw.survival.weakRemaining or 0) > 0,
    survival_dirty = false,
  }
  handle.tree_env = env

  -- 行为表在建树前挂到 handle，确保 mount_root 同步回调与首帧事件均可安全访问 TreeBehavior。
  for name, method in pairs(TreeBehavior) do
    handle[name] = method
  end

  local services = opts.logger and { logger = opts.logger } or nil
  local root = Effect.new("PlayerRoot:" .. tostring(player.UserId), function(s)
    PlayerAssembly.mount_root(env, s)
  end)
  handle.tree = SpokeTree.spawn("Player:" .. tostring(player.UserId), root, services)

  -- 离场终镜像由 PlayerLife 在树构建期间挂接，建树返回后立即补执行。
  if type(handle._life_finish) == "function" then
    local finish = handle._life_finish
    handle._life_finish = nil
    finish()
  end

  if type(handle._pending_leave_finalizers) == "table" then
    for _, fn in ipairs(handle._pending_leave_finalizers) do
      handle:register_leave_finalizer(fn)
    end
    handle._pending_leave_finalizers = nil
  end

  return handle
end

return Player
