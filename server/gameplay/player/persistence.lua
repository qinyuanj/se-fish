-- Player 聚合根私有持久化模块（门面 server/gameplay/player.lua 专用，L2）：
-- 负责状态初始化、存档镜像回写、道具栏快照推送与离场终镜像。
local DeepCopy = require("common.rules.deep_copy")
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")
local Number = require("common.rules.number")
local Spoke = require("common.packages.spoke.api")
local PlayerProjection = require("server.gameplay.player.projection")

local State = Spoke.State

local PlayerPersistence = {}

function PlayerPersistence.tbl_or_empty(value)
  return type(value) == "table" and value or {}
end

local tbl_or_empty = PlayerPersistence.tbl_or_empty

function PlayerPersistence.deep_equal(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  for k, v in pairs(a) do
    if not PlayerPersistence.deep_equal(v, b[k]) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end

function PlayerPersistence.is_non_negative_int(value)
  return Number.is_finite_number(value) and value >= 0 and value == math.floor(value)
end

-- 手持物归一化与镜像同形，直接用投影层实现，避免两份定义漂移。
PlayerPersistence.normalize_held = PlayerProjection.normalize_held
local normalize_held = PlayerPersistence.normalize_held

function PlayerPersistence.read_raw_sections(source)
  local raw_data = tbl_or_empty(source.data)
  local raw_extra = tbl_or_empty(source.extra)
  local raw_inventory = tbl_or_empty(raw_extra.inventory)
  local raw_growth = tbl_or_empty(raw_extra.growth)
  return {
    data = raw_data,
    containers = tbl_or_empty(raw_data.containers),
    inventory = raw_inventory,
    selection = tbl_or_empty(raw_inventory.selection),
    potions = tbl_or_empty(raw_growth.potions),
    purchases = tbl_or_empty(raw_growth.purchases),
    upgrades = tbl_or_empty(raw_growth.upgrades),
    survival = tbl_or_empty(raw_extra.survival),
    cooldowns = tbl_or_empty(raw_extra.cooldowns),
  }
end

function PlayerPersistence.init_all_states(states, raw, character)
  local container_ids = GameCfg.Items.ContainerId
  states.coin = State.new("Player.coin", raw.data.coin or 0)
  states.item_bar = State.new("Player.item_bar", DeepCopy.copy(raw.containers[container_ids.ItemBar] or {}))
  states.backpack = State.new("Player.backpack", DeepCopy.copy(raw.containers[container_ids.Backpack] or {}))
  states.weapons = State.new("Player.weapons", DeepCopy.copy(raw.data.weapons or raw.inventory.weapons or {}))
  states.bait = State.new("Player.bait", DeepCopy.copy(raw.data.Bait or {}))
  states.selected_slot = State.new("Player.selected_slot",
    raw.data.selected_slot ~= nil and raw.data.selected_slot or raw.selection.slot)
  states.selected_bait = State.new("Player.selected_bait",
    raw.data.selected_bait ~= nil and raw.data.selected_bait or raw.selection.bait)
  states.selected_weapon = State.new("Player.selected_weapon",
    raw.data.selected_weapon ~= nil and raw.data.selected_weapon or raw.selection.weapon)
  states.held = State.new("Player.held", normalize_held(raw.selection.held))
  states.zone_id = State.new("Player.zone_id", raw.data.Zone or (GameCfg.Zones[1] and GameCfg.Zones[1].Id) or "fishPond")
  states.potion_big_count = State.new("Player.potion_big_count", raw.potions.item168 or 0)
  states.potion_speed_count = State.new("Player.potion_speed_count", raw.potions.item167 or 0)
  states.upgrade_level = State.new("Player.upgrade_level", raw.data.upgrade_level or 0)
  states.shop_purchases = State.new("Player.shop_purchases", DeepCopy.copy(raw.purchases))
  states.shop_upgrades = State.new("Player.shop_upgrades", DeepCopy.copy(raw.upgrades))
  states.cooldowns = State.new("Player.cooldowns", DeepCopy.copy(raw.cooldowns))
  states.save_version = State.new("Player.save_version", 0)
  states.character = State.new("Player.character", character)
  states.held_rod_retry = State.new("Player.held_rod_retry", 0)
  states.base_speed = State.new("Player.base_speed", nil)
  states.is_weak = State.new("Player.is_weak", (raw.survival.weakRemaining or 0) > 0)
  states.is_frost = State.new("Player.is_frost", false)
  states.is_paralyzed = State.new("Player.is_paralyzed", false)
  states.is_fishing = State.new("Player.is_fishing", false)
  states.health = State.new("Player.health", raw.survival.health or GameCfg.Vitals.MaxHealth)
  states.hunger = State.new("Player.hunger", raw.survival.hunger or GameCfg.Vitals.MaxHunger)
  local phase = raw.survival.dead and "dead" or (raw.survival.downed and "downed" or "alive")
  states.life_phase = State.new("Player.life_phase", phase)
  states.platform_pending = State.new("Player.platform_pending", false)
  states.gm_locks = State.new("Player.gm_locks", GmFramework.default_locks())
end

function PlayerPersistence.log_error(env, tag, err)
  local opts, player = env.opts, env.player
  if opts.logger and type(opts.logger.error) == "function" then
    pcall(opts.logger.error, opts.logger, tag .. " (uid=" .. tostring(player.UserId) .. "): " .. tostring(err)) -- logger 异常不得中断业务清理与终镜像
  else
    print(tag, player.UserId, tostring(err))
  end
end

function PlayerPersistence.sync_coin_attribute(env, coin)
  local player, opts = env.player, env.opts
  if coin == env.last_synced_coin then
    return
  end
  local ok_set = EngineRead.write_attribute(player, "Coin", coin, {
    context = "Player.sync_coin_attribute (uid=" .. tostring(player.UserId) .. ")",
    logger = opts.logger,
  })
  if not ok_set then
    return
  end
  env.last_synced_coin = coin
end

function PlayerPersistence.project_save_mirror(env)
  local data, states, container_ids = env.data, env.states, env.container_ids
  if type(data) ~= "table" then
    return
  end
  local patch = PlayerProjection.build_save_mirror({
    coin = states.coin:now(),
    zone_id = states.zone_id:now(),
    upgrade_level = states.upgrade_level:now(),
    item_bar = states.item_bar:now(),
    backpack = states.backpack:now(),
    bait = states.bait:now(),
    weapons = states.weapons:now(),
    selected_slot = states.selected_slot:now(),
    selected_bait = states.selected_bait:now(),
    selected_weapon = states.selected_weapon:now(),
    held = states.held:now(),
    potion_big_count = states.potion_big_count:now(),
    potion_speed_count = states.potion_speed_count:now(),
    shop_purchases = states.shop_purchases:now(),
    shop_upgrades = states.shop_upgrades:now(),
    cooldowns = states.cooldowns:now(),
  }, container_ids)
  for _, operation in ipairs(patch) do
    local parent = data
    local path = operation.path
    for index = 1, #path - 1 do
      local key = path[index]
      if type(parent[key]) ~= "table" then
        parent[key] = {}
      end
      parent = parent[key]
    end
    parent[path[#path]] = operation.value
  end
end

function PlayerPersistence.project_to_data(env, force_all)
  local data, states = env.data, env.states
  if type(data) ~= "table" then return end
  if force_all or env.save_mirror_dirty then
    PlayerPersistence.project_save_mirror(env)
  end
  if type(data.extra) ~= "table" then data.extra = {} end
  if type(data.extra.survival) ~= "table" then data.extra.survival = {} end
  local survival = data.extra.survival
  if force_all or env.survival_dirty then
    survival.health = states.health:now()
    survival.hunger = states.hunger:now()
    local phase = states.life_phase:now()
    survival.downed = phase == "downed" or phase == "rescuing"
    survival.dead = phase == "dead"
  end
  local handle = env.handle
  if type(handle.get_modifier_remaining) == "function" then
    local weak_rem = handle:get_modifier_remaining("weak")
    if force_all or env.weak_touched or weak_rem > 0 then
      survival.weakRemaining = weak_rem
    end
  end
end

function PlayerPersistence.has_item_bar_sink(env)
  local opts = env.opts
  local on_item_bar_state = (env.ports and env.ports.net and env.ports.net.on_item_bar_state) or (opts and opts.on_item_bar_state)
  return type(on_item_bar_state) == "function"
end

function PlayerPersistence.emit_item_bar_state(env, snapshot)
  local opts, player, handle = env.opts, env.player, env.handle
  local on_item_bar_state = (env.ports and env.ports.net and env.ports.net.on_item_bar_state) or opts.on_item_bar_state
  if type(on_item_bar_state) ~= "function" then
    return
  end
  local out = DeepCopy.copy(snapshot)
  if type(out) == "table" and out.seq == nil then
    local next_seq = math.max((env.item_bar_seq or 0) + 1, env.reserved_item_bar_seq or 0)
    env.item_bar_seq = next_seq
    if next_seq >= (env.reserved_item_bar_seq or 0) then
      env.reserved_item_bar_seq = nil
    end
    out.seq = next_seq
  end
  local ok, err = pcall(on_item_bar_state, player, out, handle) -- 隔离外围推送回调异常，防止打断树状态同步
  if not ok then
    PlayerPersistence.log_error(env, "[Player] on_item_bar_state 回调失败", err)
  end
end

function PlayerPersistence.run_finalizers(env)
  local finalizers, handle, player, data, opts = env.finalizers, env.handle, env.player, env.data, env.opts
  if env.finalized then return end
  env.finalized = true
  for _, entry in ipairs(finalizers) do
    if entry.active then
      local ok, err = pcall(entry.fn, handle, player, data) -- 隔离单个离场回调异常，保证其余终镜像与收尾继续执行
      if not ok then
        PlayerPersistence.log_error(env, "[Player] 离场终镜像回调失败", err)
      end
    end
  end
  PlayerPersistence.project_to_data(env)
  if type(opts.on_leave_finalize) == "function" then
    local ok, err = pcall(opts.on_leave_finalize, handle, player, data) -- 隔离宿主离场回调异常，避免阻断后续 dispose 协议
    if not ok then
      PlayerPersistence.log_error(env, "[Player] on_leave_finalize 失败", err)
    end
  end
end

function PlayerPersistence.refresh_character(self)
  if self:is_disposed() then return false end
  local ok_ch, ch = EngineRead.read_character(self.player, {
    context = "Player.refresh_character",
    logger = self.tree_env.opts.logger,
  })
  local next_ch = ok_ch and ch or nil
  if self.states.character:now() ~= next_ch then
    self.states.character:set(next_ch)
  end
  return true
end

function PlayerPersistence.collect_save_updates(self, source_data)
  local states = self.states
  local src = type(source_data) == "table" and source_data or self.data
  if type(src) ~= "table" then return nil end
  local raw = PlayerPersistence.read_raw_sections(src)
  local cid = self.tree_env.container_ids
  local updates, has_item_bar_update = {}, false
  local scalars = {
    { "coin", raw.data.coin or 0, true },
    { "zone_id", raw.data.Zone or states.zone_id:now(), false },
    { "upgrade_level", raw.data.upgrade_level or 0, true },
    { "selected_slot", raw.data.selected_slot, true },
    { "selected_bait", raw.data.selected_bait, true },
    { "selected_weapon", raw.data.selected_weapon, true },
    { "potion_big_count", raw.potions.item168 or 0, false },
    { "potion_speed_count", raw.potions.item167 or 0, false },
  }
  for _, item in ipairs(scalars) do
    local sig = states[item[1]]
    if sig:now() ~= item[2] then
      updates[#updates + 1] = { sig, item[2] }
      if item[3] then has_item_bar_update = true end
    end
  end
  local tables = {
    { "item_bar", raw.containers[cid.ItemBar] or {}, true, true },
    { "backpack", raw.containers[cid.Backpack] or {}, true, true },
    { "weapons", raw.data.weapons or raw.inventory.weapons or {}, true, true },
    { "bait", raw.data.Bait or {}, true, true },
    { "held", normalize_held(raw.selection.held), false, true },
    { "shop_purchases", raw.purchases, true, true },
    { "shop_upgrades", raw.upgrades, true, true },
    { "cooldowns", raw.cooldowns, true, false },
  }
  for _, item in ipairs(tables) do
    local sig = states[item[1]]
    if not PlayerPersistence.deep_equal(sig:now(), item[2]) then
      updates[#updates + 1] = { sig, item[3] and DeepCopy.copy(item[2]) or item[2] }
      if item[4] then has_item_bar_update = true end
    end
  end
  return updates, src == self.data, has_item_bar_update
end

return PlayerPersistence
