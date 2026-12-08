-- 服务端玩家技能适配器（L3 server.host）：
--   1. 角色就绪时向 AbilityAPI 同步装配 InitialAbilities 槽位（零资产预设与异步重试）；
--   2. 将 Player 的 can_act 守卫以回调形式注入施法门控；
--   3. 角色更换或作用域销毁时在 on_cleanup 中成对停止技能并清理单位槽位。

local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local DefaultAbilityAPI = require("server.host.ability_api")

local AbilityAdapter = {}
local AbilityBehavior = {}

local function report_error(opts, user_id, msg)
  if type(opts.on_error) == "function" then
    opts.on_error(msg)
  else
    print("[AbilityAdapter]", user_id, msg)
  end
end

local function current_character(player_ctx)
  local char_sig = player_ctx.states and player_ctx.states.character
  return char_sig and char_sig:now() or nil
end

--- 读取 Player 的 can_act 守卫结果（作用域已销毁时一律拒绝施法）。
---@param player_ctx table
---@return boolean
function AbilityAdapter.can_act_for(player_ctx)
  if type(player_ctx) ~= "table" then
    return false
  end
  if type(player_ctx.is_disposed) == "function" and player_ctx:is_disposed() then
    return false
  end
  local can_act = player_ctx.memos and player_ctx.memos.can_act
  if can_act and type(can_act.now) == "function" then
    return can_act:now() == true
  end
  return true
end

local function unit_matches_player_ctx(unit, player_ctx)
  if not EngineRead.is_object(unit) or type(player_ctx) ~= "table" then return false end
  if unit == player_ctx.player then return true end
  local cur_char = current_character(player_ctx)
  if cur_char ~= nil and unit == cur_char then return true end
  local ok_uid, uid = pcall(function() return unit.UserId end) -- 兼容引擎 userdata 单位读取 UserId
  return ok_uid and uid ~= nil and uid == player_ctx.user_id
end

--- 生成可注入外部施法门控的 can_act 守卫函数（仅拦截归属该玩家的角色/玩家）。
---@param player_ctx table
---@return fun(unit: any, ability_index?: number): boolean
function AbilityAdapter.make_cast_guard(player_ctx)
  return function(unit, _ability_index)
    if unit == nil or unit_matches_player_ctx(unit, player_ctx) then
      return AbilityAdapter.can_act_for(player_ctx)
    end
    return true
  end
end

--- 受 can_act 守卫门控的单向施法辅助入口。
---@param player_ctx table
---@param ability_index number
---@param release_point? any
---@param release_dir? any
---@param release_target? any
---@param opts? { ability_api?: table }
---@return boolean ok, string|nil err
function AbilityAdapter.cast_ability(player_ctx, ability_index, release_point, release_dir, release_target, opts)
  opts = type(opts) == "table" and opts or {}
  if not AbilityAdapter.can_act_for(player_ctx) then return false, "cannot-act" end
  local character = current_character(player_ctx)
  if not EngineRead.is_object(character) then return false, "no-character" end
  local ability_api = opts.ability_api or DefaultAbilityAPI
  local cast_fn = ability_api.cast_ability
  if type(cast_fn) ~= "function" then return false, "no-cast-api" end
  local ok, result, err = pcall(cast_fn, character, ability_index, release_point, release_dir, release_target)
  if not ok then return false, tostring(result) end
  return result == true, err
end

--- 注入 can_act 施法守卫，并在树销毁时对称反注册。
---@param self table
---@param ability_scope any
function AbilityBehavior.open_scope(self, ability_scope)
  local env = self.ability_env
  local opts = env.opts
  if type(opts.register_cast_guard) == "function" then
    local unregister = opts.register_cast_guard(env.guard)
    ability_scope:on_cleanup(function()
      if type(unregister) == "function" then
        pcall(unregister) -- 外部守卫容器可能已随服关闭释放
      elseif type(opts.unregister_cast_guard) == "function" then
        pcall(opts.unregister_cast_guard, env.guard) -- 外部守卫容器可能已随服关闭释放
      end
    end)
  end
  ability_scope:effect("Leaf:AbilityManagerScope", function(cs) return self:open_manager_scope(cs) end)
end

--- 角色更换或树销毁时对称停止已装配技能并清理单位槽位。
---@param self table
---@param session table
function AbilityBehavior.stop_manager(self, session)
  local api = self.ability_env.ability_api
  for _, index in ipairs(session.equipped_indices) do
    if type(api.stop_ability) == "function" then
      pcall(api.stop_ability, session.character, index) -- 角色已销毁时兜底清理
    end
  end
  if type(api.clear_unit) == "function" then
    pcall(api.clear_unit, session.character) -- 角色已销毁时兜底清理槽位
  end
end

--- 角色作用域：同步装配初始技能槽位。
---@param self table
---@param cs any
function AbilityBehavior.open_manager_scope(self, cs)
  local env = self.ability_env
  local player_ctx = env.player_ctx
  local char_sig = player_ctx.states and player_ctx.states.character
  local character = char_sig and cs:d(char_sig) or nil
  if not EngineRead.is_object(character) then return end

  local api = env.ability_api
  local session = { character = character, equipped_indices = {} }
  for _, entry in ipairs(env.initial_abilities) do
    if type(entry) == "table" and entry.Index ~= nil and type(api.equip_slot) == "function" then
      local ok = api.equip_slot(character, entry.Index, {
        behavior = entry.AnchorBehavior,
        cast_sec = entry.CastSec or 0,
        cd_sec = entry.CdSec or 0,
        params = entry.AnchorAttributes,
      })
      if ok then
        session.equipped_indices[#session.equipped_indices + 1] = entry.Index
      else
        report_error(env.opts, env.user_id, "装配技能失败: index=" .. tostring(entry.Index))
      end
    end
  end
  cs:on_cleanup(function() self:stop_manager(session) end)
end

function AbilityAdapter.mount(s, player_ctx, opts)
  opts = type(opts) == "table" and opts or {}
  ---@type table<string, any>
  local ability = {
    ability_env = {
      ability_api = opts.ability_api or DefaultAbilityAPI,
      initial_abilities = opts.initial_abilities or GameCfg.Ability.InitialAbilities or {},
      user_id = type(player_ctx) == "table" and player_ctx.user_id or nil,
      player_ctx = player_ctx,
      opts = opts,
      guard = AbilityAdapter.make_cast_guard(player_ctx),
    },
  }
  for name, method in pairs(AbilityBehavior) do ability[name] = method end
  return s:effect("Leaf:AbilityScope", function(as) return ability:open_scope(as) end)
end

return AbilityAdapter
