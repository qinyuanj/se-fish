-- 活鱼 / 非玩家实体持续效果状态模型（L2 server.gameplay）：
-- 统一持有非玩家实体的效果状态、叠层、业务时钟计时、DoT 触发与移速乘子计算，
-- 通过注入的无状态投影函数（push_modifier / remove_modifier，默认指向 L3 ModifierProjection）
-- 单向驱动官方 modifier_system 包（传 duration = 0，消除双计时器）。

local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local ModifierProjection = require("server.host.modifier_projection")

local EntityEffects = {}
local EntityEffectsBehavior = {}

local ALL_KINDS = { "poison", "burn", "frost", "paralyze", "weak" }
local VALID_KINDS = { poison = true, burn = true, frost = true, paralyze = true, weak = true }

---@param opts table
---@param tag string
---@param msg any
local function report_error(opts, tag, msg)
  if type(opts.on_error) == "function" then
    opts.on_error(tag .. ": " .. tostring(msg))
  else
    print("[EntityEffects]", tag, tostring(msg))
  end
end

---@param kind string
---@return integer
local function max_stacks_for(kind)
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
  local raw_max = cfg and cfg.MaxStacks
  return (raw_max ~= nil and Number.is_finite_number(raw_max) and raw_max > 0) and math.floor(raw_max) or 1
end

---@param target any
---@param allow_dead? boolean
---@return any, any, any
local function resolve_entity_owner(target, allow_dead)
  if not EngineRead.is_object(target) then return nil, nil, nil end
  local ok_carrier, carrier = pcall(function() return target.carrier end) -- 兼容引擎 userdata 直接作为非玩家目标
  if ok_carrier and EngineRead.is_object(carrier) then
    local ok_dead, dead = pcall(function() return carrier.dead end) -- 兼容只读载体字段
    if not allow_dead and ok_dead and dead then return nil, nil, carrier end
    ---@type any
    local carrier_any = carrier
    return carrier, carrier_any.receiver or carrier_any.body, carrier
  end
  return target, target, nil
end

---@param kind string
---@return { TickSec: number, DamagePerStack: number }?
local function dot_cfg_for(kind)
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
  if cfg and Number.is_finite_number(cfg.TickSec) and cfg.TickSec > 0 and Number.is_finite_number(cfg.DamagePerStack) then
    return cfg --[[@as { TickSec: number, DamagePerStack: number }]]
  end
  return nil
end

---@param env table
---@param record table
---@param kind string
---@return boolean
local function remove_entry_kind(env, record, kind)
  local st = record.effects[kind]
  if not st then return false end
  record.effects[kind] = nil
  if st.entity ~= nil then
    env.remove_modifier(env.modifier_api, st.entity)
  end
  if next(record.effects) == nil and env.records[record.key] == record then
    env.records[record.key] = nil
  end
  return true
end

---@param env table
---@param record table
---@param kind string
---@param st table
---@param now number
local function drain_entry_dot(env, record, kind, st, now)
  local cfg = dot_cfg_for(kind)
  if not cfg then return end
  while st.next_tick_at ~= nil and st.next_tick_at <= now
    and (st.expires_at == nil or st.next_tick_at <= st.expires_at + 1e-9) do
    if (record.carrier and record.carrier.dead) or env.records[record.key] ~= record or record.effects[kind] ~= st then
      return
    end
    st.next_tick_at = st.next_tick_at + cfg.TickSec
    if type(env.opts.on_dot_tick) == "function" then
      env.opts.on_dot_tick(record.target, kind, st.stacks * cfg.DamagePerStack, st.source, st.stacks)
    end
  end
end

---@param env table
---@return table[]
local function records_snapshot(env)
  local snapshot = {}
  for _, record in pairs(env.records) do snapshot[#snapshot + 1] = record end
  return snapshot
end

---@param self table
---@param source any
---@param target any
---@param kind string?
---@param duration_override? number
---@return boolean, string?
function EntityEffectsBehavior.apply(self, source, target, kind, duration_override)
  local env = self.store_env
  if type(kind) ~= "string" or not VALID_KINDS[kind] then return false, "invalid-modifier-kind" end
  local key, owner, carrier = resolve_entity_owner(target)
  if not key or not EngineRead.is_object(owner) then return false, "no-effect-owner" end
  local duration = duration_override ~= nil and duration_override or GameCfg.status_duration(kind)
  if not Number.is_finite_number(duration) or duration < 0 then return false, "invalid-duration" end

  local record = env.records[key]
  if record and record.owner ~= owner then
    self:clear_target(target)
    record = nil
  end
  if not record then
    record = { key = key, target = target, owner = owner, carrier = carrier, effects = {} }
    env.records[key] = record
  end

  local now = env.get_now()
  local existing = record.effects[kind]
  if existing and existing.expires_at ~= nil and now >= existing.expires_at - 1e-9 then
    drain_entry_dot(env, record, kind, existing, now)
    remove_entry_kind(env, record, kind)
    if env.records[record.key] == nil then env.records[record.key] = record end
    existing = nil
  end

  local push_opts = existing ~= nil
    and { presets = env.opts.presets, on_error = env.opts.on_error, preferred_entity = existing.entity }
    or env.opts
  -- 向官方包投影传 duration = 0，由 EntityEffects 独占计时与 DoT 主权，消除双计时器。
  local entity, err = env.push_modifier(env.modifier_api, record.owner, kind, 0, source, push_opts)
  if not entity then
    if next(record.effects) == nil then env.records[record.key] = nil end
    report_error(env.opts, "EntityAddModifier(target=" .. tostring(record.key) .. "," .. kind .. ")", err)
    return false, err
  end

  local expires_at
  if duration > 0 then expires_at = now + duration end
  local max_stacks = max_stacks_for(kind)
  if existing then
    existing.entity = entity
    existing.source = source
    existing.stacks = max_stacks > 1 and math.min(max_stacks, existing.stacks + 1) or 1
    existing.expires_at = expires_at
  else
    local dot_cfg = dot_cfg_for(kind)
    record.effects[kind] = {
      entity = entity,
      source = source,
      stacks = 1,
      expires_at = expires_at,
      next_tick_at = dot_cfg and (now + dot_cfg.TickSec) or nil,
    }
  end
  return true, nil
end

---@param self table
---@param source any
---@param target any
---@param effect? table
---@return boolean, string?
function EntityEffectsBehavior.apply_weapon_effect(self, source, target, effect)
  return self:apply(source, target, type(effect) == "table" and effect.Kind or nil)
end

---@param self table
---@param now_override? number
function EntityEffectsBehavior.step(self, now_override)
  local env = self.store_env
  local now = now_override ~= nil and now_override or env.get_now()
  for _, record in ipairs(records_snapshot(env)) do
    if env.records[record.key] == record then
      if record.carrier and record.carrier.dead then
        self:clear_target(record.target)
      else
        for _, kind in ipairs(ALL_KINDS) do
          local st = record.effects[kind]
          if st then
            drain_entry_dot(env, record, kind, st, now)
            if env.records[record.key] == record and record.effects[kind] == st
              and st.expires_at ~= nil and now >= st.expires_at - 1e-9 then
              remove_entry_kind(env, record, kind)
            end
          end
        end
      end
    end
  end
end

---@param self table
---@param target any
---@param kind string
---@return number
function EntityEffectsBehavior.get_remaining(self, target, kind)
  local env = self.store_env
  local key = resolve_entity_owner(target)
  local record = key and env.records[key]
  local st = record and record.effects[kind]
  if not st then return 0 end
  if st.expires_at == nil then return math.huge end
  return math.max(0, st.expires_at - env.get_now())
end

---@param self table
---@param target any
---@param kind string
---@return integer
function EntityEffectsBehavior.get_stacks(self, target, kind)
  local env = self.store_env
  local key = resolve_entity_owner(target)
  local record = key and env.records[key]
  local st = record and record.effects[kind]
  return st and st.stacks or 0
end

---@param self table
---@param target any
---@return boolean
function EntityEffectsBehavior.is_controlled(self, target)
  return self:get_remaining(target, "paralyze") > 0
end

---@param self table
---@param target any
---@return number
function EntityEffectsBehavior.get_move_multiplier(self, target)
  if self:is_controlled(target) then return 0 end
  local mult = self:get_remaining(target, "weak") > 0 and GameCfg.Survival.WeakSpeedScale or 1
  if self:get_remaining(target, "frost") > 0 then
    local frost_cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects.frost
    mult = mult * (1 - (frost_cfg and frost_cfg.SlowPercent or 30) / 100)
  end
  return mult
end

---@param self table
---@param target any
---@param kind string
---@return boolean
function EntityEffectsBehavior.clear(self, target, kind)
  local env = self.store_env
  local key = resolve_entity_owner(target, true)
  local record = key and env.records[key]
  return record ~= nil and remove_entry_kind(env, record, kind) or false
end

---@param self table
---@param target any
function EntityEffectsBehavior.clear_target(self, target)
  local env = self.store_env
  local key = resolve_entity_owner(target, true)
  local record = key and env.records[key]
  if not record then return end
  for _, kind in ipairs(ALL_KINDS) do remove_entry_kind(env, record, kind) end
  env.records[key] = nil
end

---@param self table
---@param source any
function EntityEffectsBehavior.clear_by_source(self, source)
  local env = self.store_env
  if source == nil then return end
  for _, record in ipairs(records_snapshot(env)) do
    if env.records[record.key] == record then
      for _, kind in ipairs(ALL_KINDS) do
        local st = record.effects[kind]
        if st and st.source == source then remove_entry_kind(env, record, kind) end
      end
    end
  end
end

---@param self table
function EntityEffectsBehavior.clear_all(self)
  local env = self.store_env
  for _, record in ipairs(records_snapshot(env)) do
    for _, kind in ipairs(ALL_KINDS) do remove_entry_kind(env, record, kind) end
    env.records[record.key] = nil
  end
end

--- 创建非玩家实体效果存储（opts: modifier_api/presets/now/on_dot_tick/on_error/push_modifier/remove_modifier）。
---@param opts? table
---@return table
function EntityEffects.create(opts)
  opts = type(opts) == "table" and opts or {}
  if type(opts.now) ~= "function" then
    error("[EntityEffects] create 需要注入有效的 now 时钟函数", 2)
  end
  local push_modifier = type(opts.push_modifier) == "function" and opts.push_modifier or ModifierProjection.push_modifier
  local remove_modifier = type(opts.remove_modifier) == "function" and opts.remove_modifier or ModifierProjection.remove_modifier
  -- L2 不直接 require 官方包 api：opts.modifier_api 缺省时交由 L3 ModifierProjection 兜底解析。
  ---@type any
  local modifier_api = opts.modifier_api
  ---@type table<string, any>
  local store = {
    store_env = {
      opts = opts,
      modifier_api = modifier_api,
      push_modifier = push_modifier,
      remove_modifier = remove_modifier,
      get_now = opts.now,
      records = {},
    },
  }
  for name, method in pairs(EntityEffectsBehavior) do
    store[name] = method
  end
  return store
end

return EntityEffects
