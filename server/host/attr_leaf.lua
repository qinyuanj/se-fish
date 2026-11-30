-- 服务端 attr_rule 官方包单向输出叶子投影层（ADR-0032 §3 / #297-A2）：
-- 仅作为纯输出 Leaf Sink 挂载在 PlayerTree 树底：
--   1. 校验 GetAttrConfig，拒绝地图 Min/Max 钳制配置；
--   2. 角色作用域内 GetAttrUnit / EnsureAttrUnit，仅在新建（existing == nil）时于 on_cleanup 对称销毁；
--   3. 单向写入 PlayerBodyScale / PlayerMaxHealth / PlayerWalkSpeed / PlayerHunger
--      及 PlayerWeaponDamage_<melee|ranged|explosive> 四分量（Base/BaseExtra/Ratio/Bonus）；
--   4. 单向投影角色 SetScale、CameraDistance / InteractRange / BodyScaleCapped 与 character.Controller.WalkSpeed。
-- 本模块归属 L4（server.host），零反向依赖存量旧债务模块。

local EngineRead = require("common.engine_read")
local BodyScale = require("common.body_scale")
local LeafReport = require("server.host.leaf_report")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")

local AttrLeaf = {}
local AttrBehavior = {}

local COMPONENT_NAMES = { "Base", "BaseExtra", "Ratio", "Bonus" }
local WEAPON_KINDS = { "melee", "ranged", "explosive" }

local function make_vec3(x, y, z)
  return Vector3.New(x, y, z)
end

local function default_attr_api()
  return require("server.packages.attr_rule.api")
end

--- 校验属性键未被地图配置 Min/Max 钳制。
---@param attr_api table
---@param key string
---@return boolean ok, string|nil err
function AttrLeaf.validate_config(attr_api, key)
  if type(attr_api) ~= "table" or type(attr_api.Funcs) ~= "table" then
    return false, "attr-api-invalid"
  end
  local get_cfg = attr_api.Funcs.GetAttrConfig
  if type(get_cfg) == "function" then
    local ok, config = pcall(get_cfg, key)
    if not ok then
      return false, "get-attr-config-failed:" .. tostring(config)
    end
    if config and (config.Min ~= nil or config.Max ~= nil) then
      return false, "业务属性键不允许地图钳制配置: " .. tostring(key)
    end
  end
  return true, nil
end

--- 取属性分量枚举表；缺失或非法时返回 nil。
---@param attr_api table
---@return table|nil
local function component_types(attr_api)
  local enums = attr_api.Enums
  local comp_types = enums and enums.AttrComponentType
  if type(comp_types) ~= "table" then
    return nil
  end
  return comp_types
end

--- 逐分量写入 SetAttrComponent；首个失败即返回。
---@param funcs table
---@param comp_types table
---@param character any
---@param key string
---@param components table
---@return boolean ok, string|nil err
local function apply_components(funcs, comp_types, character, key, components)
  for _, name in ipairs(COMPONENT_NAMES) do
    local ok_call, ok_set, err = pcall(
      funcs.SetAttrComponent,
      character,
      key,
      comp_types[name],
      components[name]
    )
    if not ok_call then
      return false, tostring(ok_set)
    end
    if not ok_set then
      return false, tostring(err)
    end
  end
  return true, nil
end

--- 单向写入单个业务属性键的四分量并返回投影后的最终值。
---@param attr_api table
---@param character any
---@param key string
---@param components table
---@return boolean ok, number|string|nil value_or_err
function AttrLeaf.project_components(attr_api, character, key, components)
  if not EngineRead.is_object(character) then
    return false, "no-character"
  end
  if type(components) ~= "table" then
    return false, "invalid-components:" .. tostring(key)
  end
  local cfg_ok, cfg_err = AttrLeaf.validate_config(attr_api, key)
  if not cfg_ok then
    return false, cfg_err or "invalid-attr-config"
  end
  local comp_types = component_types(attr_api)
  if comp_types == nil then
    return false, "attr-component-enum-missing"
  end
  local applied, apply_err = apply_components(attr_api.Funcs, comp_types, character, key, components)
  if not applied then
    return false, apply_err
  end
  local ok_get, value = pcall(attr_api.Funcs.GetAttr, character, key)
  if not ok_get then
    return false, tostring(value)
  end
  return true, value
end

--- 单向投影角色体型缩放与派生属性（CameraDistance / InteractRange / BodyScaleCapped）。
---@param character any
---@param scale number
---@param capped boolean
---@return boolean ok, table|string derived_or_err
function AttrLeaf.apply_body_presentation(character, scale, capped)
  if not EngineRead.is_object(character) then
    return false, "no-character"
  end
  local sanitized = BodyScale.sanitize(scale)
  local derived = BodyScale.derive(sanitized)
  local ok, err = pcall(function()
    character:SetScale(make_vec3(sanitized, sanitized, sanitized))
    character:SetAttribute("CameraDistance", derived.CameraDistance)
    character:SetAttribute("InteractRange", derived.InteractRange)
    character:SetAttribute("BodyScaleCapped", capped == true)
  end)
  if not ok then
    return false, tostring(err)
  end
  return true, derived
end

--- 单向投影角色控制器移速（character.Controller.WalkSpeed）。
---@param character any
---@param speed number
---@return boolean ok, string|nil err
function AttrLeaf.apply_walk_speed(character, speed)
  if not EngineRead.is_object(character) then
    return false, "no-character"
  end
  local ok_ctrl, controller = pcall(function() return character.Controller end) -- 兼容引擎 userdata 角色未就绪时读取 Controller 异常
  if not ok_ctrl or not EngineRead.is_object(controller) then
    return false, "no-controller"
  end
  local clamped = Number.is_finite_number(speed) and math.max(0, speed) or 0
  local ok_write, err = pcall(function()
    controller.WalkSpeed = clamped
  end)
  if not ok_write then
    return false, tostring(err)
  end
  return true, nil
end

--- 单向投影角色控制器血量上限（character.Controller.MaxHealth）。
---@param character any
---@param max_hp number
---@return boolean ok, string|nil err
function AttrLeaf.apply_max_health(character, max_hp)
  if not EngineRead.is_object(character) then
    return false, "no-character"
  end
  local ok_ctrl, controller = pcall(function() return character.Controller end) -- 兼容引擎 userdata 角色未就绪时读取 Controller 异常
  if not ok_ctrl or not EngineRead.is_object(controller) then
    return false, "no-controller"
  end
  local clamped = Number.is_finite_number(max_hp) and math.max(1, math.floor(max_hp)) or GameCfg.Vitals.MaxHealth
  local ok_write, err = pcall(function()
    controller.MaxHealth = clamped
    if Number.is_finite_number(controller.Health) and controller.Health > clamped then
      controller.Health = clamped
    end
  end)
  if not ok_write then
    return false, tostring(err)
  end
  return true, nil
end

-- ===== attr_rule 叶子投影：拆分前 AttrLeaf.mount 体内的闭包 =====
-- AttrBehavior 是挂载实例的方法表，方法名与参数顺序沿用拆分前的闭包；
-- 拆分前从 mount 的 upvalue 读取的依赖统一放进 attr.attr_env。

--- 记录一条投影错误并把 summary 标成失败（拆分前 Leaf:AttrProjection 体内的 record_err）。
---@param env table
---@param summary table
---@param key any
---@param err any
local function record_projection_error(env, summary, key, err)
  summary.ok = false
  local msg = tostring(key) .. ": " .. tostring(err)
  summary.errors[#summary.errors + 1] = msg
  LeafReport.report_error(env.opts, "AttrLeaf", env.user_id, msg)
end

--- 1. 体型缩放（PlayerBodyScale）及角色视觉/交互范围投影。
function AttrBehavior.project_body(self, character, attrs, summary, attr_plan)
  local env = self.attr_env
  if not attrs.PlayerBodyScale then return end
  local ok, scale = AttrLeaf.project_components(env.attr_api, character, "PlayerBodyScale", attrs.PlayerBodyScale)
  if not ok then
    record_projection_error(env, summary, "PlayerBodyScale", scale)
    return
  end
  local sanitized = BodyScale.sanitize(scale)
  summary.values.PlayerBodyScale = sanitized
  local capped = type(attr_plan.body) == "table" and attr_plan.body.capped == true
  local ok_pres, derived_or_err = AttrLeaf.apply_body_presentation(character, sanitized, capped)
  if not ok_pres then
    record_projection_error(env, summary, "BodyPresentation", derived_or_err)
    return
  end
  summary.body_derived = derived_or_err
end

--- 2. 血量上限（PlayerMaxHealth）及 character.Controller.MaxHealth 投影。
function AttrBehavior.project_health(self, character, attrs, summary)
  if not attrs.PlayerMaxHealth then return end
  local ok, max_hp = AttrLeaf.project_components(self.attr_env.attr_api, character, "PlayerMaxHealth", attrs.PlayerMaxHealth)
  if not ok then
    record_projection_error(self.attr_env, summary, "PlayerMaxHealth", max_hp)
    return
  end
  ---@cast max_hp number
  local clamped_max = math.max(1, math.min(GameCfg.Ability.BodyScale.HealthMax, max_hp))
  summary.values.PlayerMaxHealth = clamped_max
  local ok_mh, mh_err = AttrLeaf.apply_max_health(character, clamped_max)
  if not ok_mh and mh_err ~= "no-controller" then
    record_projection_error(self.attr_env, summary, "MaxHealth", mh_err)
  end
end

--- 读 character.Controller 与当前 WalkSpeed（无控制器或读取异常时值为 nil）。
---@param character any
---@return any controller, any prior_speed
local function read_controller_speed(character)
  local controller = character.Controller
  if not controller then
    return nil, nil
  end
  local ok_prior, current = pcall(function() return controller.WalkSpeed end)
  if not ok_prior then
    return controller, nil
  end
  return controller, current
end

--- 投影被拒：标记拒绝并把 WalkSpeed 回滚到先前值。
---@param env table
---@param controller any
---@param prior_speed number|nil
local function revert_walk_speed(env, controller, prior_speed)
  env.player_tree.walk_projection_rejected = true
  if controller ~= nil and prior_speed ~= nil then
    pcall(function() controller.WalkSpeed = prior_speed end)
  end
end

--- 归一化移速：非有限数记 0，负值钳到 0。
---@param walk_speed any
---@return number
local function clamp_walk_speed(walk_speed)
  if not Number.is_finite_number(walk_speed) then
    return 0
  end
  return math.max(0, walk_speed)
end

--- 3. 移速（PlayerWalkSpeed）及 character.Controller.WalkSpeed 投影。
function AttrBehavior.project_walk(self, character, attrs, summary)
  local env = self.attr_env
  if not attrs.PlayerWalkSpeed then return end
  local controller, prior_speed = read_controller_speed(character)
  local ok, walk_speed = AttrLeaf.project_components(env.attr_api, character, "PlayerWalkSpeed", attrs.PlayerWalkSpeed)
  if not ok then
    record_projection_error(env, summary, "PlayerWalkSpeed", walk_speed)
    revert_walk_speed(env, controller, prior_speed)
    return
  end
  env.player_tree.walk_projection_rejected = false
  ---@cast walk_speed number
  local clamped_speed = clamp_walk_speed(walk_speed)
  summary.values.PlayerWalkSpeed = clamped_speed
  local ok_spd, spd_err = AttrLeaf.apply_walk_speed(character, clamped_speed)
  if not ok_spd then
    record_projection_error(env, summary, "WalkSpeed", spd_err)
  end
end

--- 4. 饥饿度（PlayerHunger）。
function AttrBehavior.project_hunger(self, character, attrs, summary)
  if not attrs.PlayerHunger then return end
  local ok, hunger = AttrLeaf.project_components(self.attr_env.attr_api, character, "PlayerHunger", attrs.PlayerHunger)
  if not ok then
    record_projection_error(self.attr_env, summary, "PlayerHunger", hunger)
    return
  end
  ---@cast hunger number
  summary.values.PlayerHunger = math.max(0, math.min(GameCfg.Vitals.MaxHunger, math.floor(hunger)))
end

--- 5. 三类武器伤害倍率（PlayerWeaponDamage_<kind>）。
function AttrBehavior.project_weapons(self, character, weapon_comps, summary)
  local env = self.attr_env
  if type(weapon_comps) ~= "table" then return end
  for _, kind in ipairs(WEAPON_KINDS) do
    local comp = weapon_comps[kind]
    if type(comp) == "table" then
      local key = "PlayerWeaponDamage_" .. kind
      local ok, value = AttrLeaf.project_components(env.attr_api, character, key, comp)
      if not ok then
        record_projection_error(env, summary, key, value)
      else
        summary.values[key] = value
      end
    end
  end
end

--- 全量投影：汇总各属性键并回调 opts.on_projected（拆分前 Leaf:AttrProjection 的 effect 体）。
---@param self table
---@param character any
---@param ps any
function AttrBehavior.project(self, character, ps)
  local env = self.attr_env
  local memos = env.player_tree.memos or {}
  local attr_plan = memos.attr_plan and ps:d(memos.attr_plan)
  local weapon_comps = memos.weapon_damage_components and ps:d(memos.weapon_damage_components)
  if type(attr_plan) ~= "table" or type(attr_plan.attributes) ~= "table" then
    return
  end
  local attrs = attr_plan.attributes
  local summary = {
    ok = true,
    errors = {},
    values = {},
  }
  self:project_body(character, attrs, summary, attr_plan)
  self:project_health(character, attrs, summary)
  self:project_walk(character, attrs, summary)
  self:project_hunger(character, attrs, summary)
  self:project_weapons(character, weapon_comps, summary)
  if type(env.opts.on_projected) == "function" then
    env.opts.on_projected(summary)
  end
end

--- 解析角色作用域签名对应的角色对象；签名缺失或对象非法时返回 nil。
---@param env table
---@param cs any
---@return any|nil character
local function resolve_scope_character(env, cs)
  local states = env.player_tree.states
  local char_sig = states and states.character
  if not char_sig then
    return nil
  end
  local character = cs:d(char_sig)
  if not EngineRead.is_object(character) then
    return nil
  end
  return character
end

--- GetAttrUnit / EnsureAttrUnit 取属性单元；任一失败即上报错误并返回 nil。
---@param env table
---@param character any
---@return any|nil unit, boolean? owned
local function ensure_scope_unit(env, character)
  local funcs = env.attr_api.Funcs
  local ok_existing, existing = pcall(funcs.GetAttrUnit, character)
  if not ok_existing then
    LeafReport.report_error(env.opts, "AttrLeaf", env.user_id, "GetAttrUnit 失败: " .. tostring(existing))
    return nil
  end
  local ok_ensure, unit, ensure_err = pcall(funcs.EnsureAttrUnit, character)
  if not ok_ensure or not unit then
    LeafReport.report_error(env.opts, "AttrLeaf", env.user_id, "EnsureAttrUnit 失败: " .. tostring(ok_ensure and ensure_err or unit))
    return nil
  end
  return unit, existing == nil
end

--- 角色作用域：GetAttrUnit / EnsureAttrUnit 后挂载投影 effect（拆分前 Leaf:AttrUnitScope 的 effect 体）。
---@param self table
---@param cs any
function AttrBehavior.open_scope(self, cs)
  local env = self.attr_env
  local character = resolve_scope_character(env, cs)
  if character == nil then
    return
  end
  local unit, owned = ensure_scope_unit(env, character)
  if unit == nil then
    return
  end
  if owned then
    cs:on_cleanup(function()
      EngineRead.destroy_unit(unit, "AttrLeaf.attr_scope")
    end)
  end
  cs:effect("Leaf:AttrProjection", function(ps)
    return self:project(character, ps)
  end)
end

--- 在 PlayerTree 树底挂载 attr_rule 纯输出叶子投影；本函数只做依赖归一化与装配。
---@param s table EffectBuilder
---@param player_tree table
---@param opts? { attr_api?: table, on_error?: fun(msg: string), on_projected?: fun(summary: table) }
function AttrLeaf.mount(s, player_tree, opts)
  opts = type(opts) == "table" and opts or {}
  ---@type table<string, any>
  local attr = {
    attr_env = {
      attr_api = opts.attr_api or default_attr_api(),
      player_tree = player_tree,
      user_id = player_tree and player_tree.user_id,
      opts = opts,
    },
  }
  for name, method in pairs(AttrBehavior) do
    attr[name] = method
  end
  return s:effect("Leaf:AttrUnitScope", function(cs) return attr:open_scope(cs) end)
end

return AttrLeaf
