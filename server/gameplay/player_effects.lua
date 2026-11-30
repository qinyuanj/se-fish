-- 服务端玩家属性派生与持续效果主权模块（ADR-0032 §1、§3 / #297-A1），挂在 PlayerTree Stage 2（Attributes）：
-- 接管 weak/poison/burn/frost/paralyze 的剩余时间、层数、末次来源与 DoT，派生 AttrModel/BodyScale/weapon 数值。
-- 为 A2 叶子投影预留 on_mount_modifier_leaf 挂点；归属 L2（server.gameplay），零反向依赖旧债务模块。

local GameCfg = require("common.game_cfg")
local AttrModel = require("common.attr_model")
local BodyScale = require("common.body_scale")
local Number = require("common.number")
local Spoke = require("common.packages.spoke.api")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")

local State = Spoke.State

local PlayerEffects = {}
-- 效果行为表：依赖统一从树上 effects_env 读取。
local EffectsBehavior = {}

local ALL_KINDS = { "poison", "burn", "frost", "paralyze", "weak" }
local VALID_KINDS = {
  poison = true,
  burn = true,
  frost = true,
  paralyze = true,
  weak = true,
}

local function finite_positive(value)
  return Number.is_finite_number(value) and value > 0
end

local function read_walk_speed(character)
  if character == nil then
    return nil
  end
  local ok, speed = pcall(function()
    local controller = character.Controller
    return controller and controller.WalkSpeed
  end) -- 兼容引擎 userdata 角色
  if ok and finite_positive(speed) then
    return speed
  end
  return nil
end

local function max_stacks_of(kind)
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
  local raw_max = cfg and cfg.MaxStacks
  if raw_max ~= nil and finite_positive(raw_max) then
    return math.floor(raw_max)
  end
  return 1
end

local function dot_cfg_of(kind)
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
  if cfg and finite_positive(cfg.TickSec) and Number.is_finite_number(cfg.DamagePerStack) then
    return cfg
  end
  return nil
end

-- 效果快照：对外只读，不暴露计时相位。
local function make_snapshot(entry, now)
  if not entry then
    return nil
  end
  local remaining
  if entry.paused_remaining ~= nil then
    remaining = math.max(0, entry.paused_remaining)
  else
    remaining = math.max(0, entry.expires_at - now)
  end
  return {
    kind = entry.kind,
    stacks = entry.stacks,
    duration = entry.duration,
    remaining = remaining,
    expires_at = entry.expires_at,
    source = entry.source,
    paused = entry.paused_remaining ~= nil,
    revision = entry.revision,
  }
end

local function remaining_of(entry, now)
  if not entry then
    return 0
  end
  if entry.paused_remaining ~= nil then
    return math.max(0, entry.paused_remaining)
  end
  return math.max(0, entry.expires_at - now)
end

local function read_player_character(player_tree)
  local ok, ch = pcall(function()
    return player_tree.player and player_tree.player.Character
  end) -- 兼容引擎 userdata 玩家
  return ok and ch or nil
end

local function ensure_state(states, key, state_name, initial)
  if states[key] == nil then
    states[key] = State.new(state_name, initial)
  end
end

local function read_initial_shop_upgrades(player_tree)
  local data = player_tree.data
  if type(data) ~= "table" or type(data.extra) ~= "table" or type(data.extra.growth) ~= "table" then
    return {}
  end
  local upgrades = data.extra.growth.upgrades
  if type(upgrades) ~= "table" then
    return {}
  end
  return upgrades
end

-- 存档里的 weak 剩余秒，无存档按 0。
local function read_initial_weak(tree)
  local data = tree.data
  if type(data) ~= "table" or type(data.extra) ~= "table" or type(data.extra.survival) ~= "table" then
    return 0
  end
  return data.extra.survival.weakRemaining or 0
end

-- 过期未清的效果先补跳 DoT。
local function drop_expired_entry(self, kind, now)
  local existing = self.effects_env.active_effects[kind]
  if existing and existing.paused_remaining == nil and now >= existing.expires_at - 1e-9 then
    EffectsBehavior.drain_dot(self, existing, now)
    EffectsBehavior.clear_kind(self, kind)
    return nil
  end
  return existing
end

local function new_entry(kind, duration, now, dot_cfg, source, paused_remaining)
  return {
    kind = kind,
    stacks = 1,
    duration = duration,
    applied_at = now,
    expires_at = now + duration,
    next_tick_at = dot_cfg and (now + dot_cfg.TickSec) or nil,
    source = source,
    paused_remaining = paused_remaining,
    revision = 1,
  }
end

local function weak_pause_remaining(kind, apply_opts, states, duration)
  if kind == "weak" and apply_opts.pause_when_no_character ~= false and states.character:now() == nil then
    return duration
  end
  return nil
end

-- 刷新：保留 DoT 跳伤相位，叠层按上限钳制。
local function refresh_entry(self, kind, existing, duration, source, max_stacks, now)
  if max_stacks > 1 then
    existing.stacks = math.min(max_stacks, existing.stacks + 1)
  else
    existing.stacks = 1
  end
  existing.duration = duration
  existing.source = source
  existing.revision = existing.revision + 1
  if existing.paused_remaining ~= nil then
    existing.paused_remaining = duration
  else
    existing.expires_at = now + duration
  end
  SpokeRuntime.batch(function()
    EffectsBehavior.sync_flag(self, kind, true)
    EffectsBehavior.emit_signal(self, kind)
  end)
end

local function build_weapon_components(ms, states)
  local upgrades = ms:d(states.shop_upgrades) or {}
  return {
    melee = AttrModel.weapon_components("melee", upgrades.melee or 0),
    ranged = AttrModel.weapon_components("ranged", upgrades.ranged or 0),
    explosive = AttrModel.weapon_components("explosive", upgrades.explosive or 0),
  }
end

local function frost_slow_percent()
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects.frost
  return cfg and cfg.SlowPercent or 30
end

local function compute_move_multiplier(ms, states)
  if ms:d(states.is_paralyzed) then
    return 0
  end
  local mult = ms:d(states.is_weak) and GameCfg.Survival.WeakSpeedScale or 1
  if ms:d(states.is_frost) then
    mult = mult * (1 - frost_slow_percent() / 100)
  end
  return mult
end

-- ===== 环境与行为表 =====

-- 建效果环境：依赖全收进 env。
function EffectsBehavior.new_env(player_tree, opts)
  local states = player_tree.states
  ensure_state(states, "character", "PlayerTree.character", read_player_character(player_tree))
  ensure_state(states, "base_speed", "PlayerTree.base_speed", nil)
  ensure_state(states, "is_frost", "PlayerTree.is_frost", false)
  if states.shop_upgrades == nil then
    states.shop_upgrades = State.new("PlayerTree.shop_upgrades", read_initial_shop_upgrades(player_tree))
  end

  local modifier_signals = {}
  for _, kind in ipairs(ALL_KINDS) do
    modifier_signals[kind] = State.new("PlayerEffects." .. kind, nil)
  end
  player_tree.modifier_signals = modifier_signals

  local env = {
    player_tree = player_tree,
    opts = type(opts) == "table" and opts or {},
    clock = player_tree.clock,
    states = states,
    memos = player_tree.memos,
    modifier_dock = player_tree.docks.modifiers,
    modifier_signals = modifier_signals,
    active_effects = {},
    last_character = states.character:now(),
  }
  player_tree.effects_env = env
  -- 挂载时已有角色先捕获一次基准移速（顺序与拆分前一致）。
  if env.last_character ~= nil then
    EffectsBehavior.capture_base_speed(player_tree, env.last_character)
  end
  return env
end

function EffectsBehavior.is_tree_disposed(self)
  local tree = self.effects_env.player_tree.tree
  return tree ~= nil and tree.is_detached == true
end

function EffectsBehavior.sync_flag(self, kind, is_active)
  local states = self.effects_env.states
  if kind == "weak" then
    states.is_weak:set(is_active)
  elseif kind == "frost" then
    states.is_frost:set(is_active)
  elseif kind == "paralyze" then
    states.is_paralyzed:set(is_active)
  end
end

function EffectsBehavior.emit_signal(self, kind)
  local env = self.effects_env
  local entry = env.active_effects[kind]
  env.modifier_signals[kind]:set(make_snapshot(entry, env.clock.now()))
end

function EffectsBehavior.clear_kind(self, kind)
  local env = self.effects_env
  local active_effects, modifier_signals = env.active_effects, env.modifier_signals
  if not VALID_KINDS[kind] then
    return false
  end
  local existing = active_effects[kind]
  if not existing then
    EffectsBehavior.sync_flag(self, kind, false)
    modifier_signals[kind]:set(nil)
    return false
  end
  active_effects[kind] = nil
  SpokeRuntime.batch(function()
    EffectsBehavior.sync_flag(self, kind, false)
    modifier_signals[kind]:set(nil)
    if not EffectsBehavior.is_tree_disposed(self) then
      env.modifier_dock:drop(kind)
    end
  end)
  return true
end

function EffectsBehavior.drain_dot(self, entry, now)
  local env = self.effects_env
  local cfg = dot_cfg_of(entry.kind)
  if not cfg or entry.paused_remaining ~= nil then
    return
  end
  while entry.next_tick_at and entry.next_tick_at <= now and entry.next_tick_at <= entry.expires_at + 1e-9 do
    if env.active_effects[entry.kind] ~= entry or EffectsBehavior.is_tree_disposed(self) then
      return
    end
    entry.next_tick_at = entry.next_tick_at + cfg.TickSec
    local damage = entry.stacks * cfg.DamagePerStack
    if type(env.opts.on_dot_tick) == "function" then
      env.opts.on_dot_tick(env.player_tree, entry.kind, damage, entry.source, entry.stacks)
    end
  end
end

function EffectsBehavior.check_advance(self, entry, now)
  local active_effects = self.effects_env.active_effects
  if active_effects[entry.kind] ~= entry then
    return
  end
  if entry.paused_remaining ~= nil then
    return
  end
  EffectsBehavior.drain_dot(self, entry, now)
  if active_effects[entry.kind] ~= entry then
    return
  end
  if now >= entry.expires_at - 1e-9 then
    EffectsBehavior.clear_kind(self, entry.kind)
  end
end

function EffectsBehavior.mount_slot(self, kind, entry)
  local env = self.effects_env
  local clock = env.clock
  env.modifier_dock:effect(kind, "ModifierSlot:" .. kind, function(es)
    if kind == "paralyze" then
      -- 亚秒麻痹（0.5s）只在活跃槽位内订阅 on_frame。
      es:subscribe(clock.on_frame, function(frame)
        EffectsBehavior.check_advance(self, entry, frame.now)
      end)
    elseif kind == "weak" then
      -- 长寿命虚弱（60s）走 1 Hz。
      es:subscribe(clock.on_second, function(sec)
        EffectsBehavior.check_advance(self, entry, sec)
      end)
    else
      -- 短寿命 DoT：on_second 结算整秒，on_frame 对齐亚秒过期。
      es:subscribe(clock.on_second, function(sec)
        EffectsBehavior.check_advance(self, entry, sec)
      end)
      es:subscribe(clock.on_frame, function(frame)
        EffectsBehavior.check_advance(self, entry, frame.now)
      end)
    end

    if type(env.opts.on_mount_modifier_leaf) == "function" then
      env.opts.on_mount_modifier_leaf(es, env.player_tree, kind, entry)
    end

    es:on_cleanup(function()
      if env.active_effects[kind] == entry then
        env.active_effects[kind] = nil
        EffectsBehavior.sync_flag(self, kind, false)
        env.modifier_signals[kind]:set(nil)
      end
    end)
  end)
end

function EffectsBehavior.apply_modifier(self, kind, apply_opts)
  local env = self.effects_env
  local active_effects, states, clock = env.active_effects, env.states, env.clock
  if not VALID_KINDS[kind] or EffectsBehavior.is_tree_disposed(self) then
    return false, "invalid-modifier-kind"
  end
  apply_opts = type(apply_opts) == "table" and apply_opts or {}
  local duration = apply_opts.duration
  if duration == nil then
    duration = GameCfg.status_duration(kind)
  end
  if not finite_positive(duration) then
    return false, "invalid-duration"
  end

  local now = clock.now()
  local existing = drop_expired_entry(self, kind, now)
  local source = apply_opts.source
  local max_stacks = max_stacks_of(kind)
  local dot_cfg = dot_cfg_of(kind)

  if existing then
    refresh_entry(self, kind, existing, duration, source, max_stacks, now)
    return true
  end

  local entry = new_entry(kind, duration, now, dot_cfg, source,
    weak_pause_remaining(kind, apply_opts, states, duration))
  active_effects[kind] = entry

  SpokeRuntime.batch(function()
    EffectsBehavior.sync_flag(self, kind, true)
    EffectsBehavior.emit_signal(self, kind)
    EffectsBehavior.mount_slot(self, kind, entry)
  end)
  return true
end

function EffectsBehavior.clear_modifier(self, kind)
  return EffectsBehavior.clear_kind(self, kind)
end

function EffectsBehavior.clear_all(self, keep_weak)
  SpokeRuntime.batch(function()
    for _, kind in ipairs(ALL_KINDS) do
      if not (keep_weak and kind == "weak") then
        EffectsBehavior.clear_kind(self, kind)
      end
    end
  end)
end

function EffectsBehavior.clear_all_modifiers(self, keep_weak)
  EffectsBehavior.clear_all(self, keep_weak)
end

function EffectsBehavior.clear_by_source(self, source)
  local env = self.effects_env
  if source == nil then
    return
  end
  SpokeRuntime.batch(function()
    for _, kind in ipairs(ALL_KINDS) do
      local entry = env.active_effects[kind]
      if entry and entry.source == source then
        EffectsBehavior.clear_kind(self, kind)
      end
    end
  end)
end

function EffectsBehavior.clear_modifiers_by_source(self, source)
  EffectsBehavior.clear_by_source(self, source)
end

function EffectsBehavior.capture_base_speed(self, character)
  local states = self.effects_env.states
  local target = character ~= nil and character or states.character:now()
  local speed = read_walk_speed(target)
  if speed ~= nil and states.base_speed:now() == nil then
    states.base_speed:set(speed)
    return speed
  end
  return states.base_speed:now()
end

function EffectsBehavior.get_modifier_remaining(self, kind)
  local env = self.effects_env
  return remaining_of(env.active_effects[kind], env.clock.now())
end

function EffectsBehavior.get_modifier_stacks(self, kind)
  local entry = self.effects_env.active_effects[kind]
  return entry and entry.stacks or 0
end

function EffectsBehavior.get_modifier_state(self, kind)
  local env = self.effects_env
  return make_snapshot(env.active_effects[kind], env.clock.now())
end

-- ===== 装配 =====

-- 挂回玩家树的方法：名字与签名沿用拆分前接口。
local TREE_METHODS = {
  "apply_modifier",
  "clear_modifier",
  "clear_all_modifiers",
  "clear_modifiers_by_source",
  "get_modifier_remaining",
  "get_modifier_stacks",
  "get_modifier_state",
  "capture_base_speed",
}

-- 把行为表挂到玩家树上。
function EffectsBehavior.install(tree)
  for _, name in ipairs(TREE_METHODS) do
    tree[name] = EffectsBehavior[name]
  end
end

-- weak 计时：无角色冻结剩余秒，换人按新角色续算。
local function sync_weak_window(tree, weak, character, prev_character)
  local env = tree.effects_env
  local now = env.clock.now()
  if character == nil then
    if weak.paused_remaining == nil then
      weak.paused_remaining = math.max(0, weak.expires_at - now)
      weak.revision = weak.revision + 1
      EffectsBehavior.emit_signal(tree, "weak")
    end
    return
  end
  if weak.paused_remaining ~= nil then
    local rem = math.max(0, weak.paused_remaining)
    weak.paused_remaining = nil
    if rem <= 0 then
      EffectsBehavior.clear_kind(tree, "weak")
    else
      weak.duration = rem
      weak.expires_at = now + rem
      weak.revision = weak.revision + 1
      EffectsBehavior.emit_signal(tree, "weak")
    end
    return
  end
  if prev_character ~= nil then
    ---@type number
    local rem = math.max(0, weak.expires_at - now)
    if rem <= 0 then
      EffectsBehavior.clear_kind(tree, "weak")
    else
      weak.duration = rem
      weak.expires_at = now + rem
      weak.revision = weak.revision + 1
      EffectsBehavior.emit_signal(tree, "weak")
    end
  end
end

-- 角色切换联动：重置基准速、清理非 weak 效果、续算 weak。
local function on_character_bridge(tree, rs, env, states, active_effects)
  local character = rs:d(states.character)
  if character == env.last_character then
    return
  end
  local prev_character = env.last_character
  env.last_character = character
  SpokeRuntime.batch(function()
    states.base_speed:set(nil)
    if character ~= nil then
      EffectsBehavior.capture_base_speed(tree, character)
    end
    for _, kind in ipairs(ALL_KINDS) do
      if kind ~= "weak" and active_effects[kind] then
        EffectsBehavior.clear_kind(tree, kind)
      end
    end
    local weak = active_effects.weak
    if weak then
      sync_weak_window(tree, weak, character, prev_character)
    end
  end)
end

function EffectsBehavior.wire(s2, tree)
  local env = tree.effects_env
  local states, memos = env.states, env.memos
  local active_effects = env.active_effects

  s2:reaction("CharacterEffectsBridge", function(rs)
    on_character_bridge(tree, rs, env, states, active_effects)
  end, { states.character })

  -- 存档历史 weakRemaining 载入即纳入计时主权。
  local initial_weak = read_initial_weak(tree)
  if finite_positive(initial_weak) then
    local clamped = math.min(GameCfg.Survival.WeakSec, initial_weak)
    EffectsBehavior.apply_modifier(tree, "weak", { duration = clamped })
  end

  memos.move_multiplier = s2:memo("MoveMultiplier", function(ms)
    return compute_move_multiplier(ms, states)
  end)

  memos.attr_plan = s2:memo("AttrPlan", function(ms)
    return AttrModel.plan({
      bodyPotions = ms:d(states.potion_big_count),
      speedPotions = ms:d(states.potion_speed_count),
      baseSpeed = ms:d(states.base_speed),
      moveMultiplier = ms:d(memos.move_multiplier),
      hunger = ms:d(states.hunger),
    })
  end)

  memos.max_health = s2:memo("MaxHealth", function(ms)
    return ms:d(memos.attr_plan).body.Health
  end)

  memos.body_scale = s2:memo("BodyScale", function(ms)
    return ms:d(memos.attr_plan).body.Scale
  end)

  memos.body_scale_capped = s2:memo("BodyScaleCapped", function(ms)
    return ms:d(memos.attr_plan).body.capped == true
  end)

  memos.body_derived = s2:memo("BodyDerived", function(ms)
    return BodyScale.derive(ms:d(memos.body_scale))
  end)

  memos.move_speed_scale = s2:memo("MoveSpeedScale", function(ms)
    return 1 + ms:d(memos.attr_plan).attributes.PlayerWalkSpeed.Ratio
  end)

  memos.walk_speed = s2:memo("WalkSpeed", function(ms)
    local comp = ms:d(memos.attr_plan).attributes.PlayerWalkSpeed
    return math.max(0, (comp.Base + comp.BaseExtra) * (1 + comp.Ratio) + comp.Bonus)
  end)

  memos.weapon_damage_components = s2:memo("WeaponDamageComponents", function(ms)
    return build_weapon_components(ms, states)
  end)

  memos.weapon_damage_scales = s2:memo("WeaponDamageScales", function(ms)
    local comps = ms:d(memos.weapon_damage_components)
    local function eval(c)
      return (c.Base + c.BaseExtra) * (1 + c.Ratio) + c.Bonus
    end
    return {
      melee = eval(comps.melee),
      ranged = eval(comps.ranged),
      explosive = eval(comps.explosive),
    }
  end)
end

-- 挂载：建环境 → 装行为表 → 接角色桥/历史 weak/派生 memo。
---@param s2 table Stage 2 EffectBuilder
---@param player_tree table
---@param opts? table
function PlayerEffects.mount(s2, player_tree, opts)
  EffectsBehavior.new_env(player_tree, opts)
  EffectsBehavior.install(player_tree)
  EffectsBehavior.wire(s2, player_tree)
end

return PlayerEffects
