-- 服务端开发 GM 扩展操作与属性锁控制（L2 server.gameplay.player.gm 私有子模块，从 gm.lua 拆出控制单文件体积）：
-- 负责属性锁权威读写、满状态恢复、自杀、清包、存档预设应用与统一回包元数据拼装。

local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")
local Number = require("common.rules.number")
local Life = require("server.gameplay.player.life")

local GmOps = {}

local is_finite = Number.is_finite_number

local function is_non_neg_int(value)
  return is_finite(value) and value >= 0 and value == math.floor(value)
end

local function is_live_tree(tree, target)
  if type(tree) ~= "table" then return false end
  if target ~= nil and tree.player ~= nil and tree.player ~= target then return false end
  if type(tree.is_disposed) == "function" and tree:is_disposed() then return false end
  return true
end

--- 解析目标玩家的活 Player（优先登记表，其次运行时注入的 get_tree）。
---@param mgr table
---@param active_trees table
---@param target any
---@return table|nil
function GmOps.resolve_tree(mgr, active_trees, target)
  local uid = type(target) == "table" and target.UserId or nil
  if uid == nil then
    local ok, read_uid = pcall(function() return target and target.UserId end) -- 兼容引擎 userdata 玩家
    if ok then uid = read_uid end
  end
  if uid == nil then return nil end
  local tree = active_trees and active_trees[uid] or nil
  if is_live_tree(tree, target) then return tree end
  if type(mgr.get_tree) == "function" then
    local fetched = mgr.get_tree(uid)
    if is_live_tree(fetched, target) then return fetched end
  end
  return nil
end

--- 安全读取玩家树上的 gm_locks，无树或未初始化时返回默认关闭锁表。
---@param tree table|nil
---@return GmLocks
function GmOps.read_locks(tree)
  local states = type(tree) == "table" and tree.states or nil
  local sig = type(states) == "table" and states.gm_locks or nil
  if type(sig) == "table" and type(sig.now) == "function" then
    return GmFramework.normalize_locks(sig:now())
  end
  return GmFramework.default_locks()
end

local function read_max_health(mgr, tree, target)
  if type(tree) == "table" and tree.life_env then
    local cap = Life.max_health(tree)
    if type(cap) == "number" and is_finite(cap) and cap >= 1 then return math.floor(cap) end
  end
  if type(tree) == "table" and type(tree.memos) == "table" and tree.memos.max_health then
    local cap = tree.memos.max_health:now()
    if type(cap) == "number" and is_finite(cap) and cap >= 1 then return math.floor(cap) end
  end
  if mgr.Vitals and type(mgr.Vitals.max_health_of) == "function" and target then
    local cap = mgr.Vitals:max_health_of(target)
    if type(cap) == "number" and is_finite(cap) and cap >= 1 then return math.floor(cap) end
  end
  return GameCfg.Vitals.MaxHealth
end

--- 读取玩家当前生命/饱食/相位/移速快照；无可读取来源时返回 nil。
---@param mgr table
---@param tree table|nil
---@param target any
---@return table|nil
function GmOps.read_vitals(mgr, tree, target)
  if type(tree) ~= "table" then return nil end
  local states = type(tree.states) == "table" and tree.states or nil
  if not states or not states.health or not states.hunger then return nil end
  local health = states.health:now()
  local hunger = states.hunger:now()
  local max_health = read_max_health(mgr, tree, target)
  local phase = states.life_phase and states.life_phase:now() or "alive"
  local walk_speed = type(tree.memos) == "table" and tree.memos.walk_speed and tree.memos.walk_speed:now() or nil
  return {
    health = is_finite(health) and math.max(0, math.floor(health)) or 0,
    maxHealth = max_health,
    hunger = is_finite(hunger) and math.max(0, math.floor(hunger)) or 0,
    maxHunger = GameCfg.Vitals.MaxHunger,
    phase = phase,
    walkSpeed = walk_speed,
  }
end

--- 统一为 GMResult 回包附加 locks、attackBonus 与可读取时的 vitals。
---@param mgr table
---@param active_trees table
---@param target any
---@param reply_payload table
---@return table
function GmOps.attach_meta(mgr, active_trees, target, reply_payload)
  local tree = GmOps.resolve_tree(mgr, active_trees, target)
  local uid
  if target ~= nil then
    local ok, read_uid = pcall(function() return target.UserId end) -- 兼容引擎 userdata 玩家
    if ok then uid = read_uid end
  end
  reply_payload.locks = GmOps.read_locks(tree)
  reply_payload.attackBonus = (uid ~= nil and mgr.attack_bonuses[uid]) or 0
  local vitals = GmOps.read_vitals(mgr, tree, target)
  if vitals ~= nil then reply_payload.vitals = vitals end
  return reply_payload
end

local function apply_health_value(mgr, tree, target, value)
  if mgr.Vitals and type(mgr.Vitals.set_health) == "function" then
    if mgr.Vitals:set_health(target, value) then return true end
  end
  if type(tree) == "table" and tree.life_env then
    if Life.set_controller_health(tree, value) then
      Life.write_vitals(tree)
      return true
    end
  end
  if type(tree) == "table" and type(tree.states) == "table" and tree.states.health then
    tree.states.health:set(value)
    return true
  end
  return false
end

local function apply_hunger_value(mgr, tree, target, value)
  local clamped = math.max(0, math.min(GameCfg.Vitals.MaxHunger, math.floor(value)))
  if mgr.Vitals and type(mgr.Vitals.set_hunger) == "function" then
    mgr.Vitals:set_hunger(target, clamped)
  elseif type(tree) == "table" and type(tree.states) == "table" and tree.states.hunger then
    tree.states.hunger:set(clamped)
  else
    return false
  end
  if type(tree) == "table" and tree.life_env then
    Life.write_vitals(tree)
  end
  return true
end

--- 开关或批量修改基本属性锁；开启锁血/锁饱且当前值偏低时自动补齐。
function GmOps.set_attr_lock(mgr, active_trees, _data, payload, target)
  local tree = GmOps.resolve_tree(mgr, active_trees, target)
  if type(tree) ~= "table" or type(tree.states) ~= "table" or not tree.states.gm_locks then
    return false, "玩家状态树未就绪"
  end
  local states = tree.states
  local sig = states.gm_locks
  local cur = GmOps.read_locks(tree)
  local ctx = {
    health = states.health and states.health:now() or nil,
    max_health = read_max_health(mgr, tree, target),
    hunger = states.hunger and states.hunger:now() or nil,
    max_hunger = GameCfg.Vitals.MaxHunger,
  }
  local ok, next_locks, reason
  if type(payload.locks) == "table" then
    ok, next_locks, reason = GmFramework.patch_locks(cur, payload.locks, ctx)
  else
    ok, next_locks, reason = GmFramework.set_lock(cur, payload.key, payload.value, ctx)
  end
  if not ok or not next_locks then return false, reason or "属性锁参数无效" end
  sig:set(next_locks)
  if type(next_locks.lock_health) == "number" then
    local now_hp = states.health and states.health:now()
    if not is_finite(now_hp) or now_hp < next_locks.lock_health then
      apply_health_value(mgr, tree, target, next_locks.lock_health)
    end
  end
  if type(next_locks.lock_hunger) == "number" then
    local now_hg = states.hunger and states.hunger:now()
    if not is_finite(now_hg) or now_hg < next_locks.lock_hunger then
      apply_hunger_value(mgr, tree, target, next_locks.lock_hunger)
    end
  end
  return true
end

--- 重置全部属性锁并清零近战攻击加成。
function GmOps.reset_attr_locks(mgr, active_trees, _data, _payload, target)
  local tree = GmOps.resolve_tree(mgr, active_trees, target)
  if tree and tree.states and tree.states.gm_locks then
    tree.states.gm_locks:set(GmFramework.default_locks())
  end
  mgr.attack_bonuses[target.UserId] = nil
  return true
end

--- 直接设置 >= 0 的整数近战伤害加成。
function GmOps.set_attack(mgr, base_attack, _data, payload, target)
  local value = payload.value ~= nil and payload.value or payload.bonus
  if not is_non_neg_int(value) then return false, "近战加成须为非负整数" end
  if value > math.maxinteger - base_attack then return false, "伤害数值已达到可表示范围" end
  mgr.attack_bonuses[target.UserId] = value > 0 and value or nil
  return true
end

--- 满状态恢复：濒死/死亡走 full_revive 并补满饱食与清异常；存活则满血满饱并清异常。
function GmOps.full_restore(mgr, active_trees, _data, _payload, target)
  local tree = GmOps.resolve_tree(mgr, active_trees, target)
  if not tree or not tree.states then return false, "玩家状态树未就绪" end
  local phase = tree.states.life_phase and tree.states.life_phase:now() or "alive"
  if phase == "downed" or phase == "rescuing" or phase == "dead" then
    if not tree.life_env or not Life.full_revive(tree) then
      return false, "复活失败"
    end
  end
  local cap = read_max_health(mgr, tree, target)
  apply_health_value(mgr, tree, target, cap)
  apply_hunger_value(mgr, tree, target, GameCfg.Vitals.MaxHunger)
  if type(tree.clear_all_modifiers) == "function" then
    tree:clear_all_modifiers(false)
  end
  if tree.life_env then
    Life.publish(tree)
  end
  return true
end

--- 触发倒地或直接进入死亡；无敌模式开启时拒绝。
function GmOps.kill_self(mgr, active_trees, _data, payload, target)
  local tree = GmOps.resolve_tree(mgr, active_trees, target)
  if not tree or not tree.life_env then return false, "玩家状态树未就绪" end
  local locks = GmOps.read_locks(tree)
  if locks.god_mode == true then return false, "无敌模式已开启，无法自杀" end
  if payload.mode == "dead" then
    Life.enter_dead(tree, false)
    return true
  end
  local phase = tree.states.life_phase and tree.states.life_phase:now() or "alive"
  if phase == "dead" then return false, "当前已处于死亡状态" end
  if phase == "downed" or phase == "rescuing" then return true end
  if not Life.enter_downed(tree) then return false, "无法进入倒地状态" end
  return true
end

--- 清空指定范围物品容器。
function GmOps.clear_inventory(_mgr, _active_trees, data, payload, _target)
  local scope = payload.scope ~= nil and payload.scope or "all"
  if type(scope) ~= "string" or not GmFramework.CLEAR_SCOPES[scope] then
    return false, "无效清空范围"
  end
  return data:clear_inventory(scope)
end

--- 套用存档预设：暂停自动存防误写、按预设改写容器/金币/扩容/区域、同步树与生命状态。
function GmOps.apply_save_preset(mgr, active_trees, data, payload, target, sync_fn)
  local preset_id = payload.presetId ~= nil and payload.presetId or payload.preset
  local preset = GmFramework.get_save_preset(preset_id)
  if not preset then return false, "未知存档预设" end
  if mgr.Save and type(mgr.Save.set_autosave_paused) == "function" then
    local ok_pause, pause_err = mgr.Save:set_autosave_paused(target.UserId, true)
    if not ok_pause then return false, pause_err or "存档尚未就绪" end
  end
  if preset.clear_first == true then
    local ok_reset, reset_err = data:reset_to_initial(preset.include_initial_grants == true)
    if not ok_reset then return false, reset_err or "重置初始态失败" end
  end
  local ok_patch, patch_err = data:apply_gm_patch({
    coin = preset.coin,
    upgrade_level = preset.upgrade_level,
  })
  if not ok_patch then return false, patch_err or "应用预设数值失败" end
  if type(preset.zone) == "string" and preset.zone ~= "" then
    data:set_zone(preset.zone)
  end
  for _, entry in ipairs(preset.items or {}) do
    local ok_grant, grant_err = data:grant_item(entry.itemId, entry.count)
    if not ok_grant then return false, grant_err or "预设物品发放失败" end
  end
  if type(sync_fn) == "function" then sync_fn(mgr, target, data) end
  if preset.full_vitals == true then
    GmOps.full_restore(mgr, active_trees, data, payload, target)
  end
  return true
end

--- 删档重开后的局内瞬态收尾：清属性锁与近战加成、同步树、满血满饱复活并刷新任务与剧情缓存。
function GmOps.reset_runtime_for_wipe(mgr, active_trees, data, payload, target, sync_fn)
  GmOps.reset_attr_locks(mgr, active_trees, data, payload, target)
  if type(sync_fn) == "function" then sync_fn(mgr, target, data) end
  GmOps.full_restore(mgr, active_trees, data, payload, target)
  local tree = GmOps.resolve_tree(mgr, active_trees, target)
  if tree then
    if tree.quest and type(tree.quest.refresh_committed) == "function" then
      tree.quest:refresh_committed(target, data)
    end
    if tree.story and type(tree.story.on_player_removing) == "function" then
      tree.story:on_player_removing(target)
    end
  end
  return true
end

return GmOps
