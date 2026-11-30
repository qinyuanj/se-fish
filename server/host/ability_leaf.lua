-- 服务端 ability_system 官方包单向输出叶子投影层（ADR-0032 §3 / #297-A2）：
--   1. 角色就绪时单向创建并挂载能力管理器（ManagerPreset），装配 InitialAbilities
--      （CdTime / CastTime / 锚点预设与属性覆盖，经可选回调 attach_anchor 挂接）；
--   2. 将 PlayerTree 的 can_act 守卫以回调形式注入施法门控（零反向依赖 server.ability_api）；
--   3. 角色更换或树销毁时在 s:on_cleanup 中对称停止全部已装配技能并销毁能力管理器；
--   4. 若管理器脚本首帧尚未就绪，依托 SpokeClock.on_frame 托管重试（随 on_cleanup 自动退订，零协程泄漏）。
-- 本模块归属 L4（server.host），零反向依赖存量旧债务模块，零新增 CreateUnit 建点。

local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local LeafReport = require("server.host.leaf_report")

local AbilityLeaf = {}
local AbilityBehavior = {}

local DEFAULT_RETRY_INTERVAL = 0.1
local DEFAULT_RETRY_COUNT = 50

local function make_vec3(v)
  return Vector3.New(v.x or 0, v.y or 0, v.z or 0)
end

local function default_ability_api()
  return require("server.packages.ability_system.api")
end

local function default_create_asset(preset_key)
  local world = game:GetService("World")
  return world:CreateAsset(preset_key)
end

local function character_readable(character)
  if not EngineRead.is_object(character) then
    return false
  end
  local ok = pcall(function() return character:GetChildren() end) -- 兼容引擎 userdata 角色销毁后不可读
  return ok
end

-- 非表参数一律退回空表。
local function normalize_opts(opts)
  if type(opts) == "table" then
    return opts
  end
  return {}
end

-- 函数型依赖：不是函数就用默认实现。
local function or_function(value, fallback)
  if type(value) == "function" then
    return value
  end
  return fallback
end

-- 玩家 id：树不是表时 nil。
local function read_user_id(player_tree)
  if type(player_tree) == "table" then
    return player_tree.user_id
  end
  return nil
end

-- 预设首个产物：创建失败、返回值非表或首项缺失都给 nil。
local function first_asset(create_asset, preset_key)
  local ok_create, assets = pcall(create_asset, preset_key)
  if ok_create and type(assets) == "table" then
    return assets[1]
  end
  return nil
end

-- 挂到父节点：失败先销毁再上报，与拆分前同序。
local function parent_to(asset, parent, opts, user_id, destroy_tag, message)
  local ok_parent, parent_err = pcall(function() asset.Parent = parent end)
  if ok_parent then
    return true
  end
  EngineRead.destroy_unit(asset, destroy_tag)
  LeafReport.report_error(opts, "AbilityLeaf", user_id, message .. tostring(parent_err))
  return false
end

-- 角色信号的当前值：无信号时 nil。
local function current_character(player_tree)
  local char_sig = player_tree.states and player_tree.states.character
  if not char_sig then
    return nil
  end
  return char_sig:now()
end

-- 读取单位 UserId：引擎 userdata 单位读不到一律 nil。
local function read_unit_user_id(unit)
  local ok_uid, uid = pcall(function() return unit.UserId end) -- 兼容引擎 userdata 单位读取 UserId
  if ok_uid then
    return uid
  end
  return nil
end

-- 记录已装配技能下标：nil 下标不记。
local function record_equipped(session, index)
  if index == nil then
    return
  end
  session.equipped_indices[#session.equipped_indices + 1] = index
end

-- 时钟当前值：缺时钟时 0。
local function clock_now(player_tree)
  if player_tree.clock then
    return player_tree.clock.now()
  end
  return 0
end

-- 帧时间戳：帧对象缺失时退回时钟。
local function frame_now(frame, player_tree)
  if frame and frame.now then
    return frame.now
  end
  return clock_now(player_tree)
end

-- 设置技能脚本属性：失败只上报，不影响后续装配。
local function set_script_attribute(script, key, value, opts, user_id)
  local ok_set, err_set = pcall(script.SetAttribute, script, key, value)
  if ok_set then
    return
  end
  LeafReport.report_error(opts, "AbilityLeaf", user_id, "设置 " .. key .. " 失败: " .. tostring(err_set))
end

-- 挂接锚点行为：非函数式回调视为不需要挂接；失败先销毁再上报。
local function attach_anchor_behavior(anchor, entry, opts, user_id)
  if type(opts.attach_anchor) ~= "function" then
    return true
  end
  local ok_attach, attached = pcall(opts.attach_anchor, anchor, entry.AnchorBehavior)
  if ok_attach and attached ~= false then
    return true
  end
  EngineRead.destroy_unit(anchor, "AbilityLeaf.create_and_attach_anchor")
  LeafReport.report_error(opts, "AbilityLeaf", user_id, "锚点行为挂接失败: " .. tostring(ok_attach and entry.AnchorBehavior or attached))
  return false
end

local function apply_anchor_attributes(anchor, attrs, preset_key, opts, user_id)
  if type(attrs) ~= "table" then
    return true
  end
  for key, value in pairs(attrs) do
    local written_val = value
    if type(value) == "table" then
      written_val = make_vec3(value)
    end
    local ok, err = pcall(anchor.SetAttribute, anchor, key, written_val)
    if not ok then
      LeafReport.report_error(opts, "AbilityLeaf", user_id, "锚点属性覆盖失败: " .. tostring(preset_key) .. " " .. tostring(key) .. " " .. tostring(err))
      return false
    end
  end
  return true
end

local function create_and_attach_anchor(ability_script, entry, create_asset, opts, user_id)
  local anchor = first_asset(create_asset, entry.Anchor)
  if not anchor then
    LeafReport.report_error(opts, "AbilityLeaf", user_id, "锚点预设创建失败: " .. tostring(entry.Anchor))
    return nil
  end
  if not parent_to(anchor, ability_script, opts, user_id, "AbilityLeaf.create_and_attach_anchor", "锚点挂载失败: ") then
    return nil
  end
  if not apply_anchor_attributes(anchor, entry.AnchorAttributes, entry.Anchor, opts, user_id) then
    EngineRead.destroy_unit(anchor, "AbilityLeaf.create_and_attach_anchor")
    return nil
  end
  if not attach_anchor_behavior(anchor, entry, opts, user_id) then
    return nil
  end
  return anchor
end

local function try_equip_entry(ability_api, character, entry, create_asset, opts, user_id)
  if not character_readable(character) then
    return false, "character-unreadable"
  end
  local ok_add, ability_script = pcall(ability_api.AddAbility, character, entry.AssetId, entry.Index)
  if not ok_add or not ability_script then
    return false, "not-ready"
  end
  if entry.CdSec ~= nil then
    set_script_attribute(ability_script, "CdTime", entry.CdSec, opts, user_id)
  end
  if entry.CastSec ~= nil then
    set_script_attribute(ability_script, "CastTime", entry.CastSec, opts, user_id)
  end
  local anchor = nil
  if entry.Anchor and entry.Anchor ~= "" then
    anchor = create_and_attach_anchor(ability_script, entry, create_asset, opts, user_id)
  end
  return true, ability_script, anchor
end

--- 读取 PlayerTree 的 can_act 守卫结果（树已销毁时一律拒绝施法）。
---@param player_tree table
---@return boolean
function AbilityLeaf.can_act_for(player_tree)
  if type(player_tree) ~= "table" then
    return false
  end
  if type(player_tree.is_disposed) == "function" and player_tree:is_disposed() then
    return false
  end
  local can_act = player_tree.memos and player_tree.memos.can_act
  if can_act and type(can_act.now) == "function" then
    return can_act:now() == true
  end
  return true
end

local function unit_matches_player_tree(unit, player_tree)
  if not EngineRead.is_object(unit) or type(player_tree) ~= "table" then
    return false
  end
  if unit == player_tree.player then
    return true
  end
  local cur_char = current_character(player_tree)
  if cur_char ~= nil and unit == cur_char then
    return true
  end
  local uid = read_unit_user_id(unit)
  if uid ~= nil and uid == player_tree.user_id then
    return true
  end
  return false
end

--- 生成可注入外部施法门控的 can_act 守卫函数（仅拦截归属该玩家树的角色/玩家）。
---@param player_tree table
---@return fun(unit: any, ability_index?: number): boolean
function AbilityLeaf.make_cast_guard(player_tree)
  return function(unit, _ability_index)
    if unit == nil or unit_matches_player_tree(unit, player_tree) then
      return AbilityLeaf.can_act_for(player_tree)
    end
    return true
  end
end

--- 受 can_act 守卫门控的单向施法辅助入口。
---@param player_tree table
---@param ability_index number
---@param release_point? any
---@param release_dir? any
---@param release_target? any
---@param opts? { ability_api?: table }
---@return boolean ok, string|nil err
function AbilityLeaf.cast_ability(player_tree, ability_index, release_point, release_dir, release_target, opts)
  opts = normalize_opts(opts)
  if not AbilityLeaf.can_act_for(player_tree) then
    return false, "cannot-act"
  end
  local character = current_character(player_tree)
  if not EngineRead.is_object(character) then
    return false, "no-character"
  end
  local ability_api = opts.ability_api or default_ability_api()
  local ok, result, err = pcall(ability_api.CastAbility, character, ability_index, release_point, release_dir, release_target)
  if not ok then
    return false, tostring(result)
  end
  return result == true, err
end

-- ===== ability_system 叶子投影：拆分前 AbilityLeaf.mount 体内的闭包 =====
-- AbilityBehavior 是挂载实例的方法表，方法名与参数顺序沿用拆分前的闭包；
-- 拆分前从 mount 的 upvalue 读取的依赖统一放进 ability.ability_env。

-- 树销毁时反注册注入的守卫：外部容器可能已随服关闭释放，一律 pcall 兜底。
local function make_unregister_cleanup(opts, guard, unregister)
  return function()
    if type(unregister) == "function" then
      pcall(unregister) -- 外部守卫容器可能已随服关闭释放
      return
    end
    if type(opts.unregister_cast_guard) == "function" then
      pcall(opts.unregister_cast_guard, guard) -- 外部守卫容器可能已随服关闭释放
    end
  end
end

--- 1. 注入 can_act 施法守卫，并在树销毁时对称反注册（拆分前 Leaf:AbilityScope 的 effect 体）。
---@param self table
---@param ability_scope any
function AbilityBehavior.open_scope(self, ability_scope)
  local env = self.ability_env
  local opts = env.opts
  if type(opts.register_cast_guard) == "function" then
    local unregister = opts.register_cast_guard(env.guard)
    ability_scope:on_cleanup(make_unregister_cleanup(opts, env.guard, unregister))
  end

  -- 2. 角色作用域：挂载技能管理器 + 装配初始技能 + 角色更换/树销毁对称停止并销毁。
  ability_scope:effect("Leaf:AbilityManagerScope", function(cs) return self:open_manager_scope(cs) end)
end

--- 装配初始技能：装配成功记 Index，首帧未就绪的放进 session.pending（拆分前 mount 内的 for 循环）。
---@param self table
---@param session table
function AbilityBehavior.equip_initial(self, session)
  local env = self.ability_env
  local player_tree = env.player_tree
  for _, entry in ipairs(env.initial_abilities) do
    if type(entry) == "table" and type(entry.AssetId) == "string" and entry.AssetId ~= "" then
      local ok_eq = try_equip_entry(env.ability_api, session.character, entry, env.create_asset, env.opts, env.user_id)
      if ok_eq then
        record_equipped(session, entry.Index)
      else
        session.pending[#session.pending + 1] = {
          entry = entry,
          attempts = 1,
          next_at = clock_now(player_tree) + env.retry_interval,
        }
      end
    end
  end
end

--- 首帧未就绪技能的重试（拆分前 mount 内 clock.on_frame 的订阅体）。
---@param env table
---@param session table
---@param item table
---@param now number
local function retry_one(env, session, item, now)
  item.attempts = item.attempts + 1
  if try_equip_entry(env.ability_api, session.character, item.entry, env.create_asset, env.opts, env.user_id) then
    record_equipped(session, item.entry.Index)
    return true
  end
  if item.attempts >= env.retry_count then
    LeafReport.report_error(env.opts, "AbilityLeaf", env.user_id, "装备技能超时: " .. tostring(item.entry.AssetId))
    return true
  end
  item.next_at = now + env.retry_interval
  return false
end

--- 首帧未就绪技能的重试（拆分前 mount 内 clock.on_frame 的订阅体）。
---@param self table
---@param session table
---@param frame any
function AbilityBehavior.retry_pending(self, session, frame)
  local env = self.ability_env
  if session.cancelled or #session.pending == 0 then
    return
  end
  local now = frame_now(frame, env.player_tree)
  for i = #session.pending, 1, -1 do
    local item = session.pending[i]
    if now >= item.next_at - 1e-9 and retry_one(env, session, item, now) then
      table.remove(session.pending, i)
    end
  end
end

--- 角色更换或树销毁时对称收尾（拆分前 mount 内 cs:on_cleanup 的闭包体）。
---@param self table
---@param session table
function AbilityBehavior.stop_manager(self, session)
  local env = self.ability_env
  session.cancelled = true
  session.pending = {}
  for _, index in ipairs(session.equipped_indices) do
    if type(env.ability_api.StopAbility) == "function" then
      pcall(env.ability_api.StopAbility, session.character, index) -- 角色已销毁时官方包可能已先行反注册管理器
    end
  end
  EngineRead.destroy_unit(session.manager, "AbilityLeaf.manager_scope")
end

-- 角色作用域取当前角色：信号或对象缺失一律 nil。
local function scope_character(cs, player_tree)
  local char_sig = player_tree.states and player_tree.states.character
  if not char_sig then
    return nil
  end
  local character = cs:d(char_sig)
  if not EngineRead.is_object(character) then
    return nil
  end
  return character
end

-- 管理器 session：字段与拆分前同形。
local function make_session(character, manager)
  return { character = character, manager = manager, equipped_indices = {}, pending = {}, cancelled = false }
end

--- 角色作用域：挂载技能管理器并装配初始技能（拆分前 Leaf:AbilityManagerScope 的 effect 体）。
---@param self table
---@param cs any
function AbilityBehavior.open_manager_scope(self, cs)
  local env = self.ability_env
  local player_tree = env.player_tree
  local character = scope_character(cs, player_tree)
  if not character then
    return
  end

  local manager = first_asset(env.create_asset, env.manager_preset)
  if not manager then
    LeafReport.report_error(env.opts, "AbilityLeaf", env.user_id, "技能管理器预设创建失败: " .. tostring(env.manager_preset))
    return
  end

  if not parent_to(manager, character, env.opts, env.user_id, "AbilityLeaf.manager_scope", "技能管理器挂载失败: ") then
    return
  end

  local session = make_session(character, manager)
  self:equip_initial(session)

  -- 首帧未就绪的技能：通过 SpokeClock.on_frame 托管重试，角色离开或树销毁时自动退订。
  if #session.pending > 0 and player_tree.clock and player_tree.clock.on_frame then
    cs:subscribe(player_tree.clock.on_frame, function(frame)
      return self:retry_pending(session, frame)
    end)
  end

  cs:on_cleanup(function()
    self:stop_manager(session)
  end)
end

--- 在 PlayerTree 树底挂载 ability_system 纯输出叶子投影；本函数只做依赖归一化与装配。
---@param player_tree table
---@param opts table { ability_api?: table, create_asset?: function, attach_anchor?: function, register_cast_guard?: function, unregister_cast_guard?: function, manager_preset?: string, initial_abilities?: table[], retry_interval?: number, retry_count?: number, on_error?: function }
-- 依赖归一化：可选依赖缺省即退回默认实现。
local function build_ability_env(player_tree, opts)
  return {
    ability_api = opts.ability_api or default_ability_api(),
    create_asset = or_function(opts.create_asset, default_create_asset),
    manager_preset = opts.manager_preset or GameCfg.Ability.ManagerPreset,
    initial_abilities = opts.initial_abilities or GameCfg.Ability.InitialAbilities or {},
    retry_interval = opts.retry_interval or DEFAULT_RETRY_INTERVAL,
    retry_count = opts.retry_count or DEFAULT_RETRY_COUNT,
    user_id = read_user_id(player_tree),
    player_tree = player_tree,
    opts = opts,
    guard = AbilityLeaf.make_cast_guard(player_tree),
  }
end

function AbilityLeaf.mount(s, player_tree, opts)
  opts = normalize_opts(opts)
  ---@type table<string, any>
  local ability = { ability_env = build_ability_env(player_tree, opts) }
  for name, method in pairs(AbilityBehavior) do
    ability[name] = method
  end
  return s:effect("Leaf:AbilityScope", function(as) return ability:open_scope(as) end)
end

return AbilityLeaf
