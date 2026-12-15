-- Player 聚合根私有装配模块（门面 server/gameplay/player.lua 专用，L2）：
-- 严格按 ADR-0032 §1 声明顺序装配库存与进度、属性与效果、生存相位、设施会话与持久化同步。
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Spoke = require("common.packages.spoke.api")
local PlayerEffects = require("server.gameplay.player.effects")
local Life = require("server.gameplay.player.life")
local PlayerProjection = require("server.gameplay.player.projection")
local SpecialItemPhase = require("server.gameplay.player.special_item")
local FishingPhase = require("server.gameplay.player.fishing_phase")
local HeldItemProjection = require("server.host.held_item_projection")
local PlayerCompendium = require("server.gameplay.player.compendium")
local PlayerQuest = require("server.gameplay.player.quest")
local PlayerStory = require("server.gameplay.player.story")
local PlayerAchievements = require("server.gameplay.player.achievements")
local PlayerGM = require("server.gameplay.player.gm")
local PlayerWeapon = require("server.gameplay.player.weapon")
local PlayerGrill = require("server.gameplay.player.grill")
local PlayerShop = require("server.gameplay.player.shop")
local PlayerFisherman = require("server.gameplay.player.fisherman")
local Inventory = require("server.gameplay.player.inventory")
local PlayerLottery = require("server.gameplay.player.lottery")
local PlayerBlindbox = require("server.gameplay.player.blindbox")
local PlayerPlatformShop = require("server.gameplay.player.platform_shop")
local PlayerPersistence = require("server.gameplay.player.persistence")

local State = Spoke.State

local PlayerAssembly = {}

local PHASE_NAMES = {
  alive = true,
  downed = true,
  downed_countdown = true,
  dead = true,
  dead_countdown = true,
}

function PlayerAssembly.make_phase_slots()
  local slots = {}
  for name in pairs(PHASE_NAMES) do
    slots[name] = { order = {}, blocks = {}, active_dock = nil }
  end
  return slots
end

local function mount_phase_dock(ps, slot, label)
  local dock = ps:dock("PhaseDock:" .. label)
  slot.active_dock = dock
  for _, key in ipairs(slot.order) do
    local block = slot.blocks[key]
    if block then dock:effect(key, block) end
  end
  ps:on_cleanup(function()
    if slot.active_dock == dock then slot.active_dock = nil end
  end)
end

-- 生存倒计时相位（Downed / Dead）同形：外层挂主相位 dock，内层按 countdown_active 挂倒计时 dock
local function countdown_phase(kind, phase_name)
  return function(env, ps)
    local memos, phase_slots = env.memos, env.phase_slots
    mount_phase_dock(ps, phase_slots[kind], kind)
    ps:phase(phase_name, memos.countdown_active, function(cs)
      mount_phase_dock(cs, phase_slots[kind .. "_countdown"], kind .. "_countdown")
    end)
  end
end

-- 托管玩家角色生命周期信号（CharacterAdded / CharacterRemoving），树销毁时对称断开。
local function bind_character_signal(env, s, signal_name, on_fire)
  local player, opts = env.player, env.opts
  local ok_sig, sig = EngineRead.read_field(player, signal_name, {
    context = "Player." .. signal_name,
    logger = opts.logger,
  })
  if not ok_sig or sig == nil then
    return
  end
  local ok_conn, conn = EngineRead.call_method(sig, "Connect", {
    context = "Player." .. signal_name .. ".Connect",
    logger = opts.logger,
  }, on_fire)
  if ok_conn and conn ~= nil then
    s:on_cleanup(function()
      EngineRead.disconnect(conn, { context = "Player." .. signal_name .. ".cleanup", logger = opts.logger })
    end)
  end
end

function PlayerAssembly.mount_alive_phase(env, ps)
  local handle, phase_slots = env.handle, env.phase_slots
  local net, storage, wq, combat = env.ports.net, env.ports.storage, env.ports.world_query, env.ports.combat
  mount_phase_dock(ps, phase_slots.alive, "alive")
  SpecialItemPhase.mount(ps, handle, {
    remote = net.remote,
    create_unit = wq.create_unit,
    players = wq.players,
    fish_units = wq.fish_units,
    fish_carrier = combat.fish_carrier,
    zone_snapshot = wq.zone_snapshot,
    is_on_ferry = wq.is_on_ferry,
  })
  handle.fishing = FishingPhase.mount(ps, handle, {
    remote = net.remote,
    world = wq.world_service,
    create_unit = wq.create_unit,
    fish_unit = combat.fish_unit,
    compendium = storage.compendium or handle.compendium,
    quest = storage.quest or handle.quest,
    random = wq.random,
    zone_snapshot = wq.zone_snapshot,
  })
  ---@type any
  local weapon = PlayerWeapon.mount(ps, handle, {
    remote = net.remote,
    save = storage.save,
    physics = wq.physics,
    players_service = wq.players_service,
    ability = combat.ability,
    fish_unit = combat.fish_unit,
    fish_carrier = combat.fish_carrier,
    world = wq.world_service,
    random = wq.random,
    new_hit = combat.new_hit,
    apply_hit = combat.apply_hit,
    apply_effect = combat.apply_effect,
    zone_snapshot = wq.zone_snapshot,
  })
  local weapon_guard = function(unit, index) return weapon:guard(unit, index) end
  handle.weapon_cast_guard = weapon_guard
  ps:on_cleanup(function()
    if handle.weapon_cast_guard == weapon_guard then handle.weapon_cast_guard = nil end
  end)
  PlayerGrill.mount(ps, handle, {
    remote = net.remote,
    save = storage.save,
    world = wq.world_service,
    create_unit = wq.create_unit,
    players = wq.players,
    new_hit = combat.new_hit,
    apply_hit = combat.apply_hit,
    zone_snapshot = wq.zone_snapshot,
  })
  PlayerShop.mount(ps, handle, {
    remote = net.remote,
    save = storage.save,
    quest = handle.quest or storage.quest,
  })
  PlayerFisherman.mount(ps, handle, {
    remote = net.remote,
    save = storage.save,
    world = wq.world_service,
    quest = handle.quest or storage.quest,
  })
  PlayerLottery.mount(ps, handle, {
    remote = net.remote,
    save = storage.save,
    random = wq.random,
    in_range = wq.lottery_in_range,
  })
end

PlayerAssembly.mount_downed_phase = countdown_phase("downed", "DownedCountdown")
PlayerAssembly.mount_dead_phase = countdown_phase("dead", "DeadCountdown")

function PlayerAssembly.mount_inventory_and_progress(env, s1)
  local mounts, handle = env.mounts, env.handle
  local states, memos, docks = env.states, env.memos, env.docks
  local player, clock = env.player, env.clock
  memos.item_bar_capacity = s1:memo("ItemBarCapacity", function(ms)
    local raw_lvl = ms:d(states.upgrade_level)
    return GameCfg.Items.InitialItemBarSlots + (PlayerPersistence.is_non_negative_int(raw_lvl) and raw_lvl or 0)
  end)

  memos.backpack_capacity = s1:memo("BackpackCapacity", function(ms)
    local raw_lvl = ms:d(states.upgrade_level)
    local level = PlayerPersistence.is_non_negative_int(raw_lvl) and raw_lvl or 0
    if level >= #GameCfg.Items.UpgradePrices then return GameCfg.Items.MaxBackpackSlots end
    return GameCfg.Items.InitialBackpackSlots + level * GameCfg.Items.BackpackSlotsPerUpgrade
  end)

  memos.held_visual_item_id = s1:memo("HeldVisualItemId", function(ms)
    return HeldItemProjection.resolve_visual_item_id(
      ms:d(states.held),
      ms:d(states.selected_slot),
      ms:d(states.item_bar),
      ms:d(states.selected_weapon)
    )
  end)

  memos.item_bar_snapshot = s1:memo("ItemBarSnapshot", function(ms)
    return PlayerProjection.build_item_bar_snapshot({
      item_bar = ms:d(states.item_bar),
      slot_count = ms:d(memos.item_bar_capacity),
      backpack = ms:d(states.backpack),
      backpack_count = ms:d(memos.backpack_capacity),
      upgrade_level = ms:d(states.upgrade_level),
      bait = ms:d(states.bait),
      coin = ms:d(states.coin),
      selected_slot = ms:d(states.selected_slot),
      selected_bait = ms:d(states.selected_bait),
      weapons = ms:d(states.weapons),
      selected_weapon = ms:d(states.selected_weapon),
      held = ms:d(states.held),
      shop_purchases = ms:d(states.shop_purchases),
      shop_upgrades = ms:d(states.shop_upgrades),
    })
  end)

  docks.save_inventory = s1:dock("SaveInventoryDock")
  local net, storage, wq = env.ports.net, env.ports.storage, env.ports.world_query
  if storage.save and storage.player_data then
    local session_opts = {
      player = player, clock = clock, save = storage.save, player_data = storage.player_data,
      records = storage.records, remote = net.remote, router = net.router,
      archive_service = wq.archive_service, story_service = wq.story_service,
      task_service = wq.task_service, players_service = wq.players_service or wq.players,
    }
    PlayerQuest.mount(s1, handle, session_opts)
    PlayerCompendium.mount(s1, handle, session_opts)
    PlayerStory.mount(s1, handle, session_opts)
    PlayerAchievements.mount(s1, handle, session_opts)
    PlayerGM.mount(s1, handle, session_opts)
  end
  if type(mounts.save_inventory) == "function" then
    mounts.save_inventory(s1, handle)
  end
end

function PlayerAssembly.mount_attributes_and_effects(env, s2)
  local opts, mounts, handle, states, docks = env.opts, env.mounts, env.handle, env.states, env.docks
  docks.modifiers = s2:dock("ModifierDock")

  local builtin_effects_dock = s2:dock("BuiltinEffectsDock")
  builtin_effects_dock:effect("default", function(es)
    PlayerEffects.mount(es, handle, opts.effects)
  end)
  local builtin_apply_modifier = handle.apply_modifier

  docks.attributes = s2:dock("AttributesDock")
  if type(mounts.attributes) == "function" then
    mounts.attributes(s2, handle)
    -- mounts.attributes 显式挂了自定义 PlayerEffects 时拆内置实例，避免双份监听。
    if handle.apply_modifier ~= builtin_apply_modifier then
      builtin_effects_dock:drop("default")
      Spoke.batch(function()
        states.is_weak:set(handle:get_modifier_remaining("weak") > 0)
        states.is_frost:set(handle:get_modifier_remaining("frost") > 0)
        states.is_paralyzed:set(handle:get_modifier_remaining("paralyze") > 0)
      end)
    end
  end
end

function PlayerAssembly.mount_survival(env, s3)
  local mounts, handle = env.mounts, env.handle
  local memos, docks, states = env.memos, env.docks, env.states
  memos.is_alive = s3:memo("IsAlive", function(ms)
    return ms:d(states.life_phase) == "alive"
  end)
  memos.is_downed = s3:memo("IsDowned", function(ms)
    local phase = ms:d(states.life_phase)
    return phase == "downed" or phase == "rescuing"
  end)
  memos.is_dead = s3:memo("IsDead", function(ms)
    return ms:d(states.life_phase) == "dead"
  end)
  memos.can_act = s3:memo("CanAct", function(ms)
    return ms:d(memos.is_alive) and not ms:d(states.is_paralyzed)
  end)
  memos.countdown_active = s3:memo("CountdownActive", function(ms)
    return not ms:d(states.platform_pending)
  end)

  -- 外层存活相位：仅跟随 is_alive，麻痹不退出此相位。
  s3:phase("AlivePhase", memos.is_alive, function(ps)
    PlayerAssembly.mount_alive_phase(env, ps)
  end)

  -- 濒死相位：内嵌 platform_pending 门控的倒计时子相位。
  s3:phase("DownedPhase", memos.is_downed, function(ps)
    PlayerAssembly.mount_downed_phase(env, ps)
  end)

  -- 死亡相位：内嵌 platform_pending 门控的倒计时子相位。
  s3:phase("DeadPhase", memos.is_dead, function(ps)
    PlayerAssembly.mount_dead_phase(env, ps)
  end)

  local net, storage, wq, combat = env.ports.net, env.ports.storage, env.ports.world_query, env.ports.combat
  Life.mount(s3, handle, {
    remote = net.remote,
    save = storage.save,
    player_data = storage.player_data,
    platform = storage.platform,
    fish_carrier = combat.fish_carrier,
    damage_filter = combat.damage_filter,
    damage_context = combat.damage_context,
    lookup_tree = wq.lookup_tree,
    players = wq.players,
    speed_writer = combat.speed_writer,
    growth_writer = combat.growth_writer,
    max_health_of = combat.max_health_of,
    on_downed = combat.on_downed,
  })

  docks.survival = s3:dock("SurvivalDock")
  if type(mounts.survival) == "function" then
    mounts.survival(s3, handle)
  end
end

function PlayerAssembly.mount_actions_and_facilities(env, s4)
  local opts, mounts, handle, docks = env.opts, env.mounts, env.handle, env.docks
  docks.actions = s4:dock("ActionsDock")
  docks.special_items = s4:dock("SpecialItemsDock")
  docks.facilities = s4:dock("FacilitiesDock")
  if type(mounts.actions) == "function" then
    mounts.actions(s4, handle)
  end
  local net, storage, wq, combat = env.ports.net, env.ports.storage, env.ports.world_query, env.ports.combat
  Inventory.mount(s4, handle, {
    remote = net.remote,
    save = storage.save,
    vitals = combat.vitals,
    quest = storage.quest,
    world_of = function() return handle.world or opts.world end,
    apply_growth = combat.growth_writer,
  })
  local delivery_epoch = storage.delivery_epoch or tostring(opts.world)
  PlayerBlindbox.mount(s4, handle, {
    remote = net.remote, state = State,
    save = storage.save,
    platform = storage.platform,
    world = opts.world,
    random = wq.random,
    delivery_epoch = delivery_epoch,
  })
  PlayerPlatformShop.mount(s4, handle, {
    remote = net.remote, state = State,
    save = storage.save,
    platform = storage.platform,
    world = opts.world,
    delivery_epoch = delivery_epoch,
  })
end

function PlayerAssembly.mount_persistence(env, sb)
  local states, memos, session_alive = env.states, env.memos, env.session_alive
  PlayerPersistence.sync_coin_attribute(env, states.coin:now())
  env.last_pushed_snapshot = memos.item_bar_snapshot:now()

  sb:reaction("StatePersistAndPush", function()
    if session_alive:now() == false then
      return
    end
    PlayerPersistence.sync_coin_attribute(env, states.coin:now())
    if not env.committing_tx then
      env.save_mirror_dirty = true
      PlayerPersistence.project_save_mirror(env)
    end
    states.save_version:set(states.save_version:now() + 1)

    local snapshot = memos.item_bar_snapshot:now()
    if snapshot ~= env.last_pushed_snapshot then
      env.last_pushed_snapshot = snapshot
      PlayerPersistence.emit_item_bar_state(env, snapshot)
    end
  end, {
    memos.item_bar_snapshot,
    states.potion_big_count,
    states.potion_speed_count,
    states.shop_purchases,
    states.shop_upgrades,
    states.cooldowns,
    states.zone_id,
  })

  sb:reaction("TrackWeakAndSurvivalDirty", function()
    if states.is_weak:now() then
      env.weak_touched = true
    end
  end, { states.is_weak })

  sb:reaction("TrackSurvivalDirty", function()
    env.survival_dirty = true
  end, { states.health, states.hunger, states.life_phase })
end

function PlayerAssembly.mount_root(env, s)
  local opts, player, data, clock = env.opts, env.player, env.data, env.clock
  local session_alive, handle, states, mounts = env.session_alive, env.handle, env.states, env.mounts
  s:export("clock", clock)
  s:export("player", player)
  s:export("data", data)
  s:export("session_alive", session_alive)
  s:export("player_tree", handle)
  if opts.world ~= nil then
    s:export("world", opts.world)
  end

  bind_character_signal(env, s, "CharacterAdded", function(character)
    if not handle:is_disposed() then
      states.character:set(character)
    end
  end)

  bind_character_signal(env, s, "CharacterRemoving", function(character)
    if not handle:is_disposed() then
      if character == nil or states.character:now() == character then
        states.character:set(nil)
      end
    end
  end)

  -- 1. 存档与库存（SaveInventory）
  s:effect("Stage1:SaveInventory", function(s1)
    PlayerAssembly.mount_inventory_and_progress(env, s1)
  end)

  -- 2. 属性与持续效果派生（Attributes）
  s:effect("Stage2:Attributes", function(s2)
    PlayerAssembly.mount_attributes_and_effects(env, s2)
  end)

  -- 3. 生命与生存相位（Survival）
  s:effect("Stage3:Survival", function(s3)
    PlayerAssembly.mount_survival(env, s3)
  end)

  -- 4. 动作、特殊道具与设施会话相位（Actions）
  s:effect("Stage4:Actions", function(s4)
    PlayerAssembly.mount_actions_and_facilities(env, s4)
  end)

  -- 手持物品视觉单向投影（create_unit 保持建点台账）。
  HeldItemProjection.mount(s, handle, {
    create_unit = env.ports.world_query.create_unit,
    on_error = function(msg)
      PlayerPersistence.log_error(env, "[Player]", msg)
    end,
  })

  -- 宿主投影扩展挂点（ServerRuntime 挂 BodyProjection / AbilityAdapter 等）。
  if type(mounts.leaves) == "function" then
    mounts.leaves(s, handle)
  end

  -- 单批合并持久化与快照同步节点。
  s:effect("Stage5:StateSync", function(sb)
    PlayerAssembly.mount_persistence(env, sb)
  end)

  -- 离场终镜像 Reaction（session_alive 翻转时同步运行，位于 dispose 之前）。
  s:reaction("LeaveFinalize", function()
    if session_alive:now() == false then
      PlayerPersistence.run_finalizers(env)
    end
  end, { session_alive })
end

return PlayerAssembly
