-- 服务端 modifier_system 官方包无状态单向投影层（ADR-0032 §3 / #297-A2，L3 server.host）：
--   1. 订阅 PlayerEffects 暴露的槽位/效果信号单向调用 AddModifier（强制 removeMode = 0、默认 duration = 0），
--      由 Spoke 独占计时与层数主权，官方包仅作纯表现执行器（消除双计时器）；
--   2. 暂停/恢复走官方包 Pause / Resume 原语，不在暂停态调用 RemoveModifier；
--   3. 仅在效果真正结束、角色切换或作用域销毁时由 on_cleanup 对称调用 remove_modifier，零残留；
--   4. 提供无状态投影原语（push_modifier / remove_modifier / pause_modifier / resume_modifier），
--      供 L2 PlayerEffects 与 EntityEffects 单向驱动官方包。

local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")

local ModifierProjection = {}

local ALL_KINDS = { "poison", "burn", "frost", "paralyze", "weak" }
local VALID_KINDS = { poison = true, burn = true, frost = true, paralyze = true, weak = true }

---@param opts table
---@param tag string
---@param msg any
local function report_error(opts, tag, msg)
  if type(opts.on_error) == "function" then
    opts.on_error(tag .. ": " .. tostring(msg))
  else
    print("[ModifierProjection]", tag, tostring(msg))
  end
end

---@param kind string
---@return integer
local function max_stacks_for(kind)
  local cfg = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
  local raw_max = cfg and cfg.MaxStacks
  return (raw_max ~= nil and Number.is_finite_number(raw_max) and raw_max > 0) and math.floor(raw_max) or 1
end

---@param source any
---@return any
local function resolve_source_unit(source)
  if not EngineRead.is_object(source) then return nil end
  local ok, ch = pcall(function() return source.Character end) -- 兼容引擎 userdata 玩家对象读取 Character
  if ok and EngineRead.is_object(ch) then return ch end
  return source
end

---@param kind string
---@param opts? table
---@return string?, string?
local function resolve_preset(kind, opts)
  local presets = (type(opts) == "table" and opts.presets) or GameCfg.Ability.ModifierPresets or {}
  local preset = presets[kind]
  if type(preset) ~= "string" or preset == "" then
    return nil, "modifier-preset-missing:" .. tostring(kind)
  end
  return preset, nil
end

---@param entity any
---@return boolean
local function is_valid_entity(entity)
  if entity == nil then return false end
  local ok_destroyed, destroyed = pcall(function() return entity.destroyed end) -- 兼容引擎 userdata 读取字段
  if ok_destroyed and destroyed == true then return false end
  return true
end

---@param entity any
---@return any
local function read_unit_id(entity)
  if entity == nil then return nil end
  local ok, uid = pcall(function() return entity.UnitId end) -- 兼容引擎 userdata 读取 UnitId
  return ok and uid or nil
end

--- 从 GetUnitModifiers 返回列表中选取有效实例：优先匹配当前已知实例，否则取末尾最新有效实例。
---@param list any
---@param preferred_entity any
---@return any
local function pick_modifier_entity(list, preferred_entity)
  if type(list) ~= "table" or #list == 0 then return nil end
  if preferred_entity ~= nil then
    local preferred_id = read_unit_id(preferred_entity)
    for i = #list, 1, -1 do
      local candidate = list[i]
      if is_valid_entity(candidate) then
        if candidate == preferred_entity then return candidate end
        if preferred_id ~= nil and read_unit_id(candidate) == preferred_id then return candidate end
      end
    end
  end
  for i = #list, 1, -1 do
    if is_valid_entity(list[i]) then return list[i] end
  end
  return nil
end

--- 构造 AddModifier 配置表（强制 removeMode = 0，默认 duration = 0 永久态，不覆盖预设的表现与属性配置）。
---@param kind string
---@param duration? number
---@param source? any
---@return table
function ModifierProjection.build_add_config(kind, duration, source)
  local max_stacks = max_stacks_for(kind)
  local resolved_duration = duration == nil and 0 or duration
  return {
    duration = resolved_duration,
    stackable = true,
    maxStackCount = max_stacks,
    stackCountStep = 1,
    stackCountMode = max_stacks > 1 and 2 or 0,
    stackDurationMode = 1,
    sameSourceStack = false,
    removeMode = 0, -- 强制禁用引擎死亡信号私自清理效果（ADR-0032 / #177）
    source = resolve_source_unit(source),
  }
end

---@param modifier_api table
---@param result any
---@return boolean
local function is_add_ok(modifier_api, result)
  local enum = modifier_api.Enums and modifier_api.Enums.CreateResult
  if type(enum) == "table" then return result == enum.Added or result == enum.Reobtained end
  return result == "added" or result == "reobtain" or result == true
end

---@param modifier_api? table
---@return table
local function resolve_modifier_api(modifier_api)
  if type(modifier_api) == "table" then return modifier_api end
  return require("server.packages.modifier_system.api")
end

--- 单向移除官方包效果实例。
---@param modifier_api? table
---@param entity any
---@return boolean
function ModifierProjection.remove_modifier(modifier_api, entity)
  if entity == nil then return false end
  local api = resolve_modifier_api(modifier_api)
  if type(api) ~= "table" or type(api.RemoveModifier) ~= "function" then
    return false
  end
  local ok, removed = pcall(api.RemoveModifier, entity) -- 角色或载体已销毁时官方包实体可能已失效
  return ok and removed ~= false
end

---@param api_fn any
---@param missing_err string
---@param owner any
---@param kind string
---@param entity? any
---@param opts? table
---@return boolean, string?
local function toggle_pause(api_fn, missing_err, owner, kind, entity, opts)
  if not EngineRead.is_object(owner) then return false, "no-owner" end
  if type(api_fn) ~= "function" then return false, missing_err end
  local preset, preset_err = resolve_preset(kind, opts)
  if not preset then return false, preset_err end
  local unit_id = read_unit_id(entity)
  local ok, result = pcall(api_fn, owner, preset, unit_id)
  if not ok or result == false then return false, tostring(result) end
  return true, nil
end

--- 单向暂停官方包效果实例（调用 modifier_api.Pause）。
---@param modifier_api? table
---@param owner any
---@param kind string
---@param entity? any
---@param opts? table
---@return boolean, string?
function ModifierProjection.pause_modifier(modifier_api, owner, kind, entity, opts)
  local api = resolve_modifier_api(modifier_api)
  return toggle_pause(type(api) == "table" and api.Pause or nil, "pause-api-missing", owner, kind, entity, opts)
end

--- 单向恢复官方包效果实例（调用 modifier_api.Resume）。
---@param modifier_api? table
---@param owner any
---@param kind string
---@param entity? any
---@param opts? table
---@return boolean, string?
function ModifierProjection.resume_modifier(modifier_api, owner, kind, entity, opts)
  local api = resolve_modifier_api(modifier_api)
  return toggle_pause(type(api) == "table" and api.Resume or nil, "resume-api-missing", owner, kind, entity, opts)
end

--- 单向施加一次效果，返回官方包实体（entity, err）。
--- duration 缺省为 0（由 Spoke 独占计时主权，官方包不启内部定时器）；允许 duration >= 0。
---@param modifier_api? table
---@param owner any
---@param kind string
---@param duration? number
---@param source? any
---@param opts? table
---@return any, string?
function ModifierProjection.push_modifier(modifier_api, owner, kind, duration, source, opts)
  if not EngineRead.is_object(owner) then return nil, "no-owner" end
  local api = resolve_modifier_api(modifier_api)
  local preset, preset_err = resolve_preset(kind, opts)
  if not preset then return nil, preset_err end
  local resolved_duration = duration == nil and 0 or duration
  if not Number.is_finite_number(resolved_duration) or resolved_duration < 0 then
    return nil, "invalid-duration"
  end
  local add_cfg = ModifierProjection.build_add_config(kind, resolved_duration, source)
  local ok_add, result = pcall(api.AddModifier, owner, preset, add_cfg)
  if not ok_add or not is_add_ok(api, result) then
    report_error(type(opts) == "table" and opts or {}, "AddModifier(" .. tostring(kind) .. ")", result)
    return nil, tostring(result)
  end
  local ok_get, list = pcall(api.GetUnitModifiers, owner, preset)
  if not ok_get then
    report_error(type(opts) == "table" and opts or {}, "GetUnitModifiers(" .. tostring(kind) .. ")", list)
    return nil, tostring(list)
  end
  local preferred = type(opts) == "table" and opts.preferred_entity or nil
  local entity = pick_modifier_entity(list, preferred)
  if not entity then return nil, "modifier-instance-missing" end
  return entity, nil
end

---@param modifier_api table
---@param character any
---@param kind string
---@param snap table
---@param opts table
---@param tag string
---@param preferred_entity? any
---@return any
local function push_snapshot(modifier_api, character, kind, snap, opts, tag, preferred_entity)
  local push_opts = preferred_entity ~= nil
    and { presets = opts.presets, on_error = opts.on_error, preferred_entity = preferred_entity }
    or opts
  local entity, err = ModifierProjection.push_modifier(modifier_api, character, kind, 0, snap.source, push_opts)
  if not entity then
    report_error(opts, tag .. "(" .. kind .. ")", err)
    return nil
  end
  return entity
end

--- 把单个槽位投影到官方包（PlayerEffects.mount 的 on_mount_modifier_leaf 用）。
---@param es table
---@param player_ctx table
---@param kind string
---@param _entry? table
---@param opts? table
---@return any
function ModifierProjection.mount_slot(es, player_ctx, kind, _entry, opts)
  if not VALID_KINDS[kind] then return end
  local char_sig = player_ctx.states and player_ctx.states.character
  local mod_sig = player_ctx.modifier_signals and player_ctx.modifier_signals[kind]
  if not char_sig or not mod_sig then return end
  local norm = type(opts) == "table" and opts or {}
  local modifier_api = resolve_modifier_api(norm.modifier_api)
  local user_id = player_ctx.user_id

  -- 活跃判定不含 snap.paused：暂停态保留官方包实例并走 Pause/Resume，仅在结束或角色切换时移除。
  local active_memo = es:memo("ModifierSyncActive:" .. kind, function(ms)
    local snap = ms:d(mod_sig)
    return type(snap) == "table" and ((snap.remaining or 0) > 0 or snap.duration == 0)
  end)

  return es:effect("Leaf:ModifierSink:" .. kind, function(ls)
    local character = ls:d(char_sig)
    if not EngineRead.is_object(character) or not ls:d(active_memo) then return end
    local snap = mod_sig:now()
    if type(snap) ~= "table" then return end
    local entity = push_snapshot(modifier_api, character, kind, snap, norm, "AddModifier(user=" .. tostring(user_id) .. ")")
    if not entity then return end

    local state = {
      revision = snap.revision,
      stacks = snap.stacks,
      paused = false,
      entity = entity,
    }
    local function sync_pause(want_paused)
      if want_paused then
        local ok_pause, pause_err = ModifierProjection.pause_modifier(modifier_api, character, kind, state.entity, norm)
        if not ok_pause then
          report_error(norm, "PauseModifier(user=" .. tostring(user_id) .. "," .. kind .. ")", pause_err)
        end
      else
        local ok_resume, resume_err = ModifierProjection.resume_modifier(modifier_api, character, kind, state.entity, norm)
        if not ok_resume then
          report_error(norm, "ResumeModifier(user=" .. tostring(user_id) .. "," .. kind .. ")", resume_err)
        end
      end
      state.paused = want_paused
    end
    if snap.paused == true then sync_pause(true) end

    ls:on_cleanup(function()
      ModifierProjection.remove_modifier(modifier_api, state.entity)
      state.entity = nil
    end)

    -- 同一角色与活跃周期内：暂停/恢复走 Pause/Resume，叠层/刷新单向同步官方包实体。
    ls:reaction("SyncModifierSink:" .. kind, function(rs)
      local next_snap = rs:d(mod_sig)
      if type(next_snap) ~= "table" then return end
      local next_paused = next_snap.paused == true
      local pause_changed = next_paused ~= state.paused
      if pause_changed then sync_pause(next_paused) end
      if next_snap.revision == state.revision then return end
      local stacks_changed = next_snap.stacks ~= state.stacks
      state.revision = next_snap.revision
      state.stacks = next_snap.stacks
      if pause_changed and not stacks_changed then return end
      local updated = push_snapshot(modifier_api, character, kind, next_snap, norm, "RefreshModifier", state.entity)
      if updated then state.entity = updated end
    end, { mod_sig })
  end)
end

--- 返回可注入 PlayerEffects.mount({ on_mount_modifier_leaf = ... }) 的挂点回调。
---@param opts? table
---@return fun(es: table, player_ctx: table, kind: string, entry?: table): any
function ModifierProjection.make_slot_mounter(opts)
  return function(es, player_ctx, kind, entry)
    return ModifierProjection.mount_slot(es, player_ctx, kind, entry, opts)
  end
end

--- 一次性为全部 5 类效果挂载单向投影。
---@param s table
---@param player_ctx table
---@param opts? table
function ModifierProjection.mount(s, player_ctx, opts)
  for _, kind in ipairs(ALL_KINDS) do
    ModifierProjection.mount_slot(s, player_ctx, kind, nil, opts)
  end
end

return ModifierProjection
