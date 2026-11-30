-- 服务端 modifier_system 官方包单向输出叶子投影层（ADR-0032 §3 / #297-A2）：
--   1. 订阅 PlayerEffects 暴露的槽位/效果信号单向调用 AddModifier（强制 removeMode = 0），
--      禁用包内 DurationFinish / ModifierLoss 业务计时驱动，所有计时与层数主权归 PlayerEffects + SpokeClock；
--   2. 在同作用域 s:on_cleanup 中对称调用 RemoveModifier，角色重建与树销毁零残留；
--   3. 提供独立轻量的活鱼 / 非玩家实体效果施加与清理辅助接口（create_entity_store），
--      同样遵循 removeMode = 0 与业务时钟主权，供淘汰 MgrModifier 时无缝承接活鱼受击。
-- 本模块归属 L4（server.host），零反向依赖存量旧债务模块。

local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")

local ModifierLeaf = {}

local ALL_KINDS = { "poison", "burn", "frost", "paralyze", "weak" }
local VALID_KINDS = {
  poison = true,
  burn = true,
  frost = true,
  paralyze = true,
  weak = true,
}

local function default_modifier_api()
  return require("server.packages.modifier_system.api")
end

local function report_error(opts, tag, msg)
  if type(opts.on_error) == "function" then
    opts.on_error(tag .. ": " .. tostring(msg))
  else
    print("[ModifierLeaf]", tag, tostring(msg))
  end
end

local function resolve_source_unit(source)
  if not EngineRead.is_object(source) then
    return nil
  end
  local ok, ch = pcall(function() return source.Character end) -- 兼容引擎 userdata 玩家对象读取 Character
  if ok and EngineRead.is_object(ch) then
    return ch
  end
  return source
end

local function preset_for(kind, opts)
  local presets = (type(opts) == "table" and opts.presets) or GameCfg.Ability.ModifierPresets or {}
  local preset = presets[kind]
  if type(preset) ~= "string" or preset == "" then
    return nil
  end
  return preset
end

--- 构造 AddModifier 配置表（强制 removeMode = 0）。
function ModifierLeaf.build_add_config(kind, duration, source)
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
  local raw_max = cfg and cfg.MaxStacks
  local max_stacks = (raw_max ~= nil and Number.is_finite_number(raw_max) and raw_max > 0)
      and math.floor(raw_max) or 1
  local stack_count_mode = max_stacks > 1 and 2 or 0
  return {
    duration = duration,
    stackable = true,
    maxStackCount = max_stacks,
    stackCountStep = 1,
    stackCountMode = stack_count_mode,
    stackDurationMode = 1,
    sameSourceStack = false,
    removeMode = 0, -- 强制禁用引擎死亡信号私自清理效果（ADR-0032 / #177）
    source = resolve_source_unit(source),
    attrConfigs = {},
    obtainPerformanceList = {},
    lostPerformanceList = {},
  }
end

local function is_add_ok(modifier_api, result)
  local enum = modifier_api.Enums and modifier_api.Enums.CreateResult
  if type(enum) == "table" then
    return result == enum.Added or result == enum.Reobtained
  end
  return result == "Added" or result == "Reobtained" or result == true
end

local function safe_remove_entity(modifier_api, entity)
  if entity == nil then
    return
  end
  pcall(modifier_api.RemoveModifier, entity) -- 角色或载体已销毁时官方包实体可能已失效
end

-- 时长校验：非有限数或非正数一律拒绝。
local function duration_ok(duration)
  return Number.is_finite_number(duration) and duration > 0
end

-- 从官方包按预设取回的单位效果列表里取刚施加的实体；取不到时返回 nil。
local function first_modifier_entity(ok_get, list)
  if not ok_get or type(list) ~= "table" then return nil end
  return list[1]
end

--- 单向施加一次效果，返回官方包实体（entity, err）。
function ModifierLeaf.push_modifier(modifier_api, owner, kind, duration, source, opts)
  if not EngineRead.is_object(owner) then
    return nil, "no-owner"
  end
  local preset = preset_for(kind, opts)
  if not preset then
    return nil, "modifier-preset-missing:" .. tostring(kind)
  end
  if not duration_ok(duration) then
    return nil, "invalid-duration"
  end
  local add_cfg = ModifierLeaf.build_add_config(kind, duration, source)
  local ok_add, result = pcall(modifier_api.AddModifier, owner, preset, add_cfg)
  if not ok_add then
    return nil, tostring(result)
  end
  if not is_add_ok(modifier_api, result) then
    return nil, tostring(result)
  end
  local ok_get, list = pcall(modifier_api.GetUnitModifiers, owner, preset)
  local entity = first_modifier_entity(ok_get, list)
  if not entity then
    return nil, "modifier-instance-missing"
  end
  return entity, nil
end

-- 活跃判定：快照是表、未暂停且剩余时长仍为正。
local function snapshot_active(snap)
  if type(snap) ~= "table" then return false end
  if snap.paused then return false end
  return (snap.remaining or 0) > 0
end

-- 生效时长：优先用剩余时长，其次回落到快照总时长。
local function snapshot_duration(snap)
  if Number.is_finite_number(snap.remaining) and snap.remaining > 0 then
    return snap.remaining
  end
  return snap.duration
end

-- 按一次快照推一次官方包实体；失败时按 tag 报错并返回 nil。
local function push_snapshot(modifier_api, character, kind, snap, opts, tag)
  local entity, err = ModifierLeaf.push_modifier(modifier_api, character, kind,
    snapshot_duration(snap), snap.source, opts)
  if not entity then
    report_error(opts, tag .. "(" .. kind .. ")", err)
    return nil
  end
  return entity
end

-- 刷新反应：快照换期后单向刷新官方包实体；失败只报错，不拆已生效的实体。
local function refresh_modifier_sink(rs, modifier_api, character, kind, mod_sig, state, opts)
  local next_snap = rs:d(mod_sig)
  if type(next_snap) ~= "table" or next_snap.paused then return end
  if next_snap.revision == state.revision then return end
  state.revision = next_snap.revision
  local updated = push_snapshot(modifier_api, character, kind, next_snap, opts, "RefreshModifier")
  if updated then state.entity = updated end
end

-- 单个槽位 sink 打开：校验角色与快照后推一次实体，并挂接清理与刷新反应。
-- state = { revision, entity } 由刷新反应原地回写，避免闭包里再分支。
local function open_modifier_sink(ls, modifier_api, kind, char_sig, mod_sig, is_active, opts)
  local character = ls:d(char_sig)
  if not EngineRead.is_object(character) or not is_active then
    return
  end
  local snap = mod_sig:now()
  if type(snap) ~= "table" or snap.paused then
    return
  end
  local state = {
    revision = snap.revision,
    entity = push_snapshot(modifier_api, character, kind, snap, opts, "AddModifier"),
  }
  if not state.entity then
    return
  end

  ls:on_cleanup(function()
    safe_remove_entity(modifier_api, state.entity)
    state.entity = nil
  end)

  -- 同一角色与活跃周期内叠层/刷新：仅单向同步刷新官方包实体，不重走清理-重建导致层数闪烁。
  ls:reaction("SyncModifierSink:" .. kind, function(rs)
    refresh_modifier_sink(rs, modifier_api, character, kind, mod_sig, state, opts)
  end, { mod_sig })
end

-- 取角色信号与效果信号；任一缺失时返回 nil。
local function slot_signals(player_tree, kind)
  local char_sig = player_tree.states and player_tree.states.character
  local mod_sig = player_tree.modifier_signals and player_tree.modifier_signals[kind]
  if not char_sig or not mod_sig then return nil end
  return char_sig, mod_sig
end

-- 归一化注入选项并解析 modifier_api。
local function slot_opts(opts)
  local norm = type(opts) == "table" and opts or {}
  return norm, norm.modifier_api or default_modifier_api()
end

--- 把单个槽位投影到官方包（PlayerEffects.mount 的 on_mount_modifier_leaf 用）。
function ModifierLeaf.mount_slot(es, player_tree, kind, _entry, opts)
  if not VALID_KINDS[kind] then
    return
  end
  local char_sig, mod_sig = slot_signals(player_tree, kind)
  if not char_sig then
    return
  end
  local norm, modifier_api = slot_opts(opts)

  local active_memo = es:memo("ModifierLeafActive:" .. kind, function(ms)
    return snapshot_active(ms:d(mod_sig))
  end)

  return es:effect("Leaf:ModifierSink:" .. kind, function(ls)
    open_modifier_sink(ls, modifier_api, kind, char_sig, mod_sig, ls:d(active_memo), norm)
  end)
end

--- 返回可注入 PlayerEffects.mount({ on_mount_modifier_leaf = ... }) 的挂点回调。
function ModifierLeaf.make_slot_mounter(opts)
  return function(es, player_tree, kind, entry)
    return ModifierLeaf.mount_slot(es, player_tree, kind, entry, opts)
  end
end

--- 一次性为全部 5 类效果挂载叶子投影。
function ModifierLeaf.mount(s, player_tree, opts)
  for _, kind in ipairs(ALL_KINDS) do
    ModifierLeaf.mount_slot(s, player_tree, kind, nil, opts)
  end
end

-- 活鱼 / 非玩家实体效果存储（承接 A3 淘汰 MgrModifier）。

local function resolve_entity_owner(target, allow_dead)
  if not EngineRead.is_object(target) then
    return nil, nil, nil
  end
  local ok_carrier, carrier = pcall(function() return target.carrier end) -- 兼容引擎 userdata 直接作为非玩家目标
  if ok_carrier and EngineRead.is_object(carrier) then
    local ok_dead, dead = pcall(function() return carrier.dead end) -- 兼容只读载体字段
    if not allow_dead and ok_dead and dead then
      return nil, nil, carrier
    end
    local owner = carrier.receiver or carrier.body
    return carrier, owner, carrier
  end
  return target, target, nil
end

local function max_stacks_for(kind)
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
  local raw_max = cfg and cfg.MaxStacks
  if raw_max ~= nil and Number.is_finite_number(raw_max) and raw_max > 0 then
    return math.floor(raw_max)
  end
  return 1
end

---@return { TickSec: number, DamagePerStack: number }?
local function dot_cfg_for(kind)
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
  if cfg and Number.is_finite_number(cfg.TickSec) and cfg.TickSec > 0 and Number.is_finite_number(cfg.DamagePerStack) then
    return cfg --[[@as { TickSec: number, DamagePerStack: number }]]
  end
  return nil
end

-- EntityStoreBehavior：store 方法表，签名与拆分前一致，upvalue 收在 store.store_env。

--- 摘除槽位并清理官方包实体。
local function remove_entry_kind(env, record, kind)
  local st = record.effects[kind]
  if not st then
    return false
  end
  record.effects[kind] = nil
  safe_remove_entity(env.modifier_api, st.entity)
  if next(record.effects) == nil and env.records[record.key] == record then
    env.records[record.key] = nil
  end
  return true
end

-- 下一次 DOT 跳点是否已到期且未过期。
local function dot_tick_due(st, now)
  return st.next_tick_at ~= nil and st.next_tick_at <= now
      and st.next_tick_at <= st.expires_at + 1e-9
end

-- 该跳是否仍合法：载体存活且记录/槽位仍是持有者。
local function dot_tick_valid(env, record, kind, st)
  if record.carrier and record.carrier.dead then return false end
  return env.records[record.key] == record and record.effects[kind] == st
end

--- 结算到期的持续伤害跳数。
local function drain_entry_dot(env, record, kind, st, now)
  local cfg = dot_cfg_for(kind)
  if not cfg then
    return
  end
  while dot_tick_due(st, now) do
    if not dot_tick_valid(env, record, kind, st) then
      return
    end
    st.next_tick_at = st.next_tick_at + cfg.TickSec
    if type(env.opts.on_dot_tick) == "function" then
      env.opts.on_dot_tick(record.target, kind, st.stacks * cfg.DamagePerStack, st.source, st.stacks)
    end
  end
end

local EntityStoreBehavior = {}

-- 解析效果宿主；不是引擎对象时返回 nil。
local function check_owner(target)
  local key, owner, carrier = resolve_entity_owner(target)
  if not key or not EngineRead.is_object(owner) then return nil end
  return { key = key, owner = owner, carrier = carrier }
end

-- 取或建目标记录：owner 换了先清掉目标再重建。
local function ensure_record(self, env, target, owner_ref)
  local record = env.records[owner_ref.key]
  if record and record.owner ~= owner_ref.owner then
    self:clear_target(target)
    record = nil
  end
  if not record then
    record = { key = owner_ref.key, target = target, owner = owner_ref.owner,
      carrier = owner_ref.carrier, effects = {} }
    env.records[owner_ref.key] = record
  end
  return record
end

-- 过期槽位先结算 DOT 再移除，返回仍有效的槽位。
local function expire_entry(env, record, kind, now)
  local existing = record.effects[kind]
  if not existing or now < existing.expires_at - 1e-9 then return existing end
  drain_entry_dot(env, record, kind, existing, now)
  remove_entry_kind(env, record, kind)
  if env.records[record.key] == nil then env.records[record.key] = record end
  return nil
end

-- 推一次引擎 modifier；失败时回收空记录并报错。
local function push_entity(env, record, kind, duration, source)
  local entity, err = ModifierLeaf.push_modifier(env.modifier_api, record.owner, kind, duration, source, env.opts)
  if entity then return entity end
  if next(record.effects) == nil then env.records[record.key] = nil end
  report_error(env.opts, "EntityAddModifier(" .. kind .. ")", err)
  return nil, err
end

-- 续层或新建一条效果记录：层数上限由 max_stacks 限制。
local function store_entry(record, kind, entity, source, existing, now, duration)
  local max_stacks = max_stacks_for(kind)
  if existing then
    existing.entity = entity
    existing.source = source
    existing.stacks = max_stacks > 1 and math.min(max_stacks, existing.stacks + 1) or 1
    existing.expires_at = now + duration
    return
  end
  local dot_cfg = dot_cfg_for(kind)
  record.effects[kind] = {
    entity = entity,
    source = source,
    stacks = 1,
    expires_at = now + duration,
    next_tick_at = dot_cfg and (now + dot_cfg.TickSec) or nil,
  }
end

function EntityStoreBehavior.apply(self, source, target, kind, duration_override)
  local env = self.store_env
  if not VALID_KINDS[kind] then
    return false, "invalid-modifier-kind"
  end
  local owner_ref = check_owner(target)
  if not owner_ref then
    return false, "no-effect-owner"
  end
  local duration = duration_override ~= nil and duration_override or GameCfg.status_duration(kind)
  if not Number.is_finite_number(duration) or duration <= 0 then
    return false, "invalid-duration"
  end
  local record = ensure_record(self, env, target, owner_ref)
  local now = env.get_now()
  local existing = expire_entry(env, record, kind, now)
  local entity, err = push_entity(env, record, kind, duration, source)
  if not entity then return false, err end
  store_entry(record, kind, entity, source, existing, now, duration)
  return true, nil
end

function EntityStoreBehavior.apply_weapon_effect(self, source, target, effect)
  return self:apply(source, target, type(effect) == "table" and effect.Kind or nil)
end

-- 槽位是否仍被这条记录持有且已到期。
local function entry_expired(env, record, kind, st, now)
  return env.records[record.key] == record and record.effects[kind] == st
      and now >= st.expires_at - 1e-9
end

-- 逐槽位结算：先 DOT，再摘除到期槽位。
local function step_record_kinds(env, record, now)
  for _, kind in ipairs(ALL_KINDS) do
    local st = record.effects[kind]
    if st then
      drain_entry_dot(env, record, kind, st, now)
      if entry_expired(env, record, kind, st, now) then
        remove_entry_kind(env, record, kind)
      end
    end
  end
end

-- 单条记录一帧：载体已死整条清掉，否则逐槽位结算。
local function step_record(self, env, record, now)
  if record.carrier and record.carrier.dead then
    self:clear_target(record.target)
    return
  end
  step_record_kinds(env, record, now)
end

function EntityStoreBehavior.step(self, now_override)
  local env = self.store_env
  local now = now_override ~= nil and now_override or env.get_now()
  local snapshot = {}
  for _, record in pairs(env.records) do
    snapshot[#snapshot + 1] = record
  end
  for _, record in ipairs(snapshot) do
    if env.records[record.key] == record then
      step_record(self, env, record, now)
    end
  end
end

function EntityStoreBehavior.get_remaining(self, target, kind)
  local env = self.store_env
  local key = resolve_entity_owner(target)
  local record = key and env.records[key]
  local st = record and record.effects[kind]
  if not st then
    return 0
  end
  return math.max(0, st.expires_at - env.get_now())
end

function EntityStoreBehavior.is_controlled(self, target)
  return self:get_remaining(target, "paralyze") > 0
end

function EntityStoreBehavior.get_move_multiplier(self, target)
  if self:is_controlled(target) then
    return 0
  end
  local mult = self:get_remaining(target, "weak") > 0 and GameCfg.Survival.WeakSpeedScale or 1
  if self:get_remaining(target, "frost") > 0 then
    local frost_cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects.frost
    local slow_pct = frost_cfg and frost_cfg.SlowPercent or 30
    mult = mult * (1 - slow_pct / 100)
  end
  return mult
end

function EntityStoreBehavior.clear(self, target, kind)
  local env = self.store_env
  local key = resolve_entity_owner(target, true)
  local record = key and env.records[key]
  if not record then
    return false
  end
  return remove_entry_kind(env, record, kind)
end

function EntityStoreBehavior.clear_target(self, target)
  local env = self.store_env
  local key = resolve_entity_owner(target, true)
  local record = key and env.records[key]
  if not record then
    return
  end
  for _, kind in ipairs(ALL_KINDS) do
    remove_entry_kind(env, record, kind)
  end
  env.records[key] = nil
end

function EntityStoreBehavior.clear_by_source(self, source)
  local env = self.store_env
  if source == nil then
    return
  end
  local snapshot = {}
  for _, record in pairs(env.records) do
    snapshot[#snapshot + 1] = record
  end
  for _, record in ipairs(snapshot) do
    if env.records[record.key] == record then
      for _, kind in ipairs(ALL_KINDS) do
        local st = record.effects[kind]
        if st and st.source == source then
          remove_entry_kind(env, record, kind)
        end
      end
    end
  end
end

function EntityStoreBehavior.clear_all(self)
  local env = self.store_env
  local snapshot = {}
  for _, record in pairs(env.records) do
    snapshot[#snapshot + 1] = record
  end
  for _, record in ipairs(snapshot) do
    for _, kind in ipairs(ALL_KINDS) do
      remove_entry_kind(env, record, kind)
    end
    env.records[record.key] = nil
  end
end

--- 创建非玩家实体效果存储（opts: modifier_api/presets/now/on_dot_tick/on_error）。
function ModifierLeaf.create_entity_store(opts)
  opts = type(opts) == "table" and opts or {}
  ---@type table
  local modifier_api = opts.modifier_api or default_modifier_api()
  if type(opts.now) ~= "function" then
    error("[ModifierLeaf] create_entity_store 需要注入有效的 now 时钟函数", 2)
  end
  ---@type table<string, any>
  local store = {
    store_env = {
      opts = opts,
      modifier_api = modifier_api,
      get_now = opts.now,
      records = {},
    },
  }
  for name, method in pairs(EntityStoreBehavior) do
    store[name] = method
  end
  return store
end

return ModifierLeaf
