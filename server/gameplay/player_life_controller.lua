-- PlayerLife 控制器投影与引擎死亡对账（从 player_life_vitals.lua 拆出，L2）：
--   1. 权威血量上限与血量的读取，并单向写引擎 character.Controller；
--   2. 引擎 Dead 态先 Reborn 再写血，避免写入被静默丢弃；
--   3. 濒死、急救与死亡期移速归零，复活按成长与虚弱重算。
local EngineRead = require("common.engine_read")
local Number = require("common.number")

local PlayerLifeController = {}

local is_finite = Number.is_finite_number

--- 判断数值是否为有限正数。
---@param value any
---@return boolean
function PlayerLifeController.pos_num(value)
  return is_finite(value) and value > 0
end

local pos_num = PlayerLifeController.pos_num

--- 安全读取玩家当前生命值。
---@param player any
---@return number|nil
function PlayerLifeController.read_health(player)
  local ok, health = EngineRead.read_health(player, "PlayerLife.read_health")
  return ok and health or nil
end

--- 权威血量上限：注入的 max_health_of 优先，其次成长派生，最后共享配置。
---@param self table
---@return number|nil
function PlayerLifeController.max_health(self)
  local env = self.life_env
  local opts, memos, vitals_cfg = env.opts, env.memos, env.vitals_cfg
  if type(opts.max_health_of) == "function" then
    local ok, value = pcall(opts.max_health_of, env.player)
    if not ok then
      print("[PlayerLife] operation=max_health", "player=" .. tostring(env.player.UserId), tostring(value))
      return nil
    end
    if is_finite(value) and value >= 1 then return math.floor(value) end
  end
  local value = memos.max_health and memos.max_health:now() or vitals_cfg.MaxHealth
  if not is_finite(value) or value < 1 then return vitals_cfg.MaxHealth end
  return math.floor(value)
end

--- 同步控制器血量上限（character.Controller.MaxHealth），避免引擎按旧上限钳制血量写入。
---@param self table
---@param cap number|nil
---@return boolean ok
---@return string|nil err
function PlayerLifeController.sync_controller_max_health(self, cap)
  local env = self.life_env
  local player = env.player
  local target = pos_num(cap) and cap or PlayerLifeController.max_health(self)
  if not pos_num(target) then return false, "no-cap" end
  local clamped = math.max(1, math.floor(target --[[@as number]]))
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_controller(player, "PlayerLife.sync_max_health")
  if not ok_ctrl or not controller then return false, reason_ctrl or "missing" end
  local ok_read, current = EngineRead.read_field(controller, "MaxHealth", "PlayerLife.sync_max_health")
  if ok_read and is_finite(current) and current == clamped then return true end
  local ok_write, _, reason_w = EngineRead.write_field(controller, "MaxHealth", clamped, "PlayerLife.sync_max_health")
  if not ok_write then
    print("[PlayerLife] sync_controller_max_health 写入失败", player and player.UserId, tostring(reason_w))
    return false, reason_w or "write_error"
  end
  return true
end

--- 引擎处于死亡态时先原地 Reborn，避免 Dead 态静默丢弃后续血量与移速写入。
---@param self table
---@return boolean ok
---@return boolean reborned 本次是否真的调用了 Reborn
function PlayerLifeController.reborn_if_needed(self)
  local env = self.life_env
  if env.reborning then return true, false end
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_controller(env.player, "PlayerLife.reborn_if_needed")
  if not ok_ctrl or not controller then return false, false end
  if reason_ctrl ~= "missing" and reason_ctrl ~= nil then
    print("[PlayerLife] reborn_if_needed 读取控制器失败", env.player and env.player.UserId, tostring(reason_ctrl))
  end
  local dead = env.engine_death:now() == true
  if not dead then
    local ok_h, health = EngineRead.read_field(controller, "Health", "PlayerLife.reborn_if_needed")
    dead = ok_h and is_finite(health) and health <= 0
  end
  if not dead then
    -- Dead 态下引擎可能已把血量拉回上限，血量读数不再可靠，再问一次控制器状态兜底。
    local ok_s, controller_state = EngineRead.call_method(controller, "GetState", "PlayerLife.reborn_if_needed.GetState")
    dead = ok_s == true and controller_state == "Dead"
  end
  if not dead then return true, false end
  if type(controller.Reborn) ~= "function" then return false, false end
  env.reborning = true
  local ok_call = EngineRead.call_method(controller, "Reborn", "PlayerLife.reborn_if_needed.Reborn")
  env.reborning = false
  if ok_call ~= true then
    print("[PlayerLife] reborn_if_needed 调用 Reborn 失败", env.player and env.player.UserId)
    return false, false
  end
  if env.engine_death:now() == true then env.engine_death:set(false) end
  return true, true
end

function PlayerLifeController.set_controller_health(self, value)
  local env = self.life_env
  PlayerLifeController.sync_controller_max_health(self)
  if not EngineRead.write_health(env.player, value, "PlayerLife.set_controller_health") then return false end
  local ok_r, read = EngineRead.read_health(env.player, "PlayerLife.set_controller_health.verify")
  if not ok_r then return false end
  -- 目标为正却回读到非正值，说明引擎处于 Dead 态或上限不足静默丢弃了写入：不提交权威状态。
  if is_finite(value) and value > 0 and (not is_finite(read) or read <= 0) then
    print("[PlayerLife] set_controller_health 写入被引擎丢弃", env.player and env.player.UserId, "value=" .. tostring(value))
    return false
  end
  env.noticed_health = read
  env.states.health:set(read)
  return true
end

--- 按权威 states.health 回写控制器血量（钳制在 [1, cap]），入图与引擎重生对账共用。
---@param self table
---@return boolean ok
function PlayerLifeController.write_controller_health_from_authority(self)
  local states = self.life_env.states
  local cap = PlayerLifeController.max_health(self)
  local authority = states.health:now()
  if not cap or not is_finite(authority) then return false end
  return PlayerLifeController.set_controller_health(self, math.max(1, math.min(cap, math.floor(authority))))
end

-- ===== 移速与成长 =====

local function read_walk_speed(player, controller, context, label)
  local ok, current, reason = EngineRead.read_field(controller, "WalkSpeed", context)
  if ok then return current, true, nil end
  if reason ~= "missing" then
    print(label, player and player.UserId, tostring(reason))
  end
  return nil, false, reason
end

--- 捕获引擎角色的基础跳跃力（每角色一次性），锁跳跃后按它恢复。
---@param self table
---@return number|nil
function PlayerLifeController.capture_base_jump(self)
  local env = self.life_env
  if pos_num(env.base_jump) then return env.base_jump end
  local ok_ctrl, controller = EngineRead.read_controller(env.player, "PlayerLife.capture_base_jump")
  if not ok_ctrl or not controller then return nil end
  local ok, current = EngineRead.read_field(controller, "JumpPower", "PlayerLife.capture_base_jump")
  if ok and pos_num(current) then
    env.base_jump = current
    return current
  end
  return nil
end

function PlayerLifeController.apply_walk(self, base_override)
  local env = self.life_env
  local tree, states, player = env.tree, env.states, env.player
  if tree.walk_projection_rejected then return false, "rejected" end
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_controller(player, "PlayerLife.apply_walk")
  if not ok_ctrl or not controller then
    if reason_ctrl ~= "missing" then
      print("[PlayerLife] apply_walk 读取控制器失败", player and player.UserId, tostring(reason_ctrl))
    end
    return false, reason_ctrl or "missing"
  end

  -- 跳跃是引擎侧独立输入，锁移速管不住它；先抓一次基础跳跃力，锁定时才压得回 0。
  PlayerLifeController.capture_base_jump(self)

  -- 濒死、急救、死亡、麻痹与钓鱼期间不可移动：直接写 0，且不回退读取控制器旧移速。
  local locked = states.life_phase:now() ~= "alive"
    or states.is_paralyzed:now() == true
    or (states.is_fishing ~= nil and states.is_fishing:now() == true)
  local speed
  if locked then
    speed = 0
  else
    local base = pos_num(base_override) and base_override or (env.memos.walk_speed and env.memos.walk_speed:now() or nil)
    if not pos_num(base) then
      local current, ok_read, reason_read = read_walk_speed(player, controller, "PlayerLife.apply_walk", "[PlayerLife] apply_walk 读取移速失败")
      if not ok_read and reason_read ~= "missing" then return false, reason_read end
      if ok_read and pos_num(current) and (tree:get_modifier_remaining("weak") or 0) <= 0 then base = current end
    end
    speed = pos_num(base) and base or nil
  end

  local failed_err
  if is_finite(speed) then
    local ok_w, _, reason_w = EngineRead.write_field(controller, "WalkSpeed", speed, "PlayerLife.apply_walk")
    if not ok_w then
      failed_err = reason_w or "write_error"
      print("[PlayerLife] apply_walk 写入移速失败", player and player.UserId, "speed=" .. tostring(speed), tostring(failed_err))
    end
  end
  if not failed_err and type(env.speed_writer) == "function" then
    local ok_sw, res_sw = pcall(env.speed_writer, player, speed)
    if not ok_sw or res_sw == false then
      failed_err = ok_sw and "returned-false" or tostring(res_sw)
      print("[PlayerLife] apply_walk speed_writer 失败", player and player.UserId, "speed=" .. tostring(speed), failed_err)
    end
  end
  -- 同一把锁管跳跃：濒死与死亡期压成 0，复活按捕获的基础值还原。
  local target_jump = locked and 0 or env.base_jump
  if is_finite(target_jump) then
    local ok_rj, cur_jump = EngineRead.read_field(controller, "JumpPower", "PlayerLife.apply_walk")
    if not ok_rj or cur_jump ~= target_jump then
      local ok_wj, _, reason_wj = EngineRead.write_field(controller, "JumpPower", target_jump, "PlayerLife.apply_walk")
      if not ok_wj then
        failed_err = failed_err or reason_wj or "jump_write_error"
        print("[PlayerLife] apply_walk 写入跳跃力失败", player and player.UserId, "jump=" .. tostring(target_jump), tostring(reason_wj))
      end
    end
  end
  -- 同一把锁管翻滚与前扑：锁定期间禁用蛋仔滚动与前扑，解锁后还原；无此接口的单测桩静默跳过。
  local ok_enum, roll_type, rush_type = pcall(function()
    local types = Enums and Enums.ControllerStateType
    return types and types.EggyRoll, types and types.EggyRush
  end) -- 兼容未注入 Enums 的单测桩与 SE userdata 枚举
  if ok_enum and (roll_type ~= nil or rush_type ~= nil) then
    local ok_fn, set_enabled = pcall(function() return controller.SetStateEnabled end) -- 兼容未实现 SetStateEnabled 的单测桩
    if ok_fn and type(set_enabled) == "function" then
      local allowed = not locked
      if roll_type ~= nil then pcall(set_enabled, controller, roll_type, allowed) end -- 引擎状态开关不支持时静默降级
      if rush_type ~= nil then pcall(set_enabled, controller, rush_type, allowed) end -- 引擎状态开关不支持时静默降级
    end
  end
  if failed_err then return false, failed_err end
  return true
end

function PlayerLifeController.reapply_growth(self)
  local env = self.life_env
  local player = env.player
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_controller(player, "PlayerLife.reapply_growth")
  if not ok_ctrl and reason_ctrl ~= "missing" then
    print("[PlayerLife] reapply_growth 读取控制器失败", player and player.UserId, tostring(reason_ctrl))
  end
  local before = (ok_ctrl and controller) and read_walk_speed(player, controller,
    "PlayerLife.reapply_growth.before", "[PlayerLife] reapply_growth 读取原移速失败") or nil

  local growth_err
  if type(env.growth_writer) == "function" then
    local ok_gw, res_gw = pcall(env.growth_writer, player)
    if not ok_gw or res_gw == false or (type(res_gw) == "table" and res_gw.Ok == false) then
      growth_err = not ok_gw and tostring(res_gw)
        or (type(res_gw) == "table" and tostring(res_gw.Error or "returned-false") or "returned-false")
      print("[PlayerLife] reapply_growth growth_writer 失败", player and player.UserId, growth_err)
    end
  end

  local grown
  if not growth_err and ok_ctrl and controller and type(env.growth_writer) == "function" then
    local current = read_walk_speed(player, controller, "PlayerLife.reapply_growth.after",
      "[PlayerLife] reapply_growth 读取成长后移速失败")
    if pos_num(current) and current ~= before then grown = current end
  end
  local walk_ok, walk_err = PlayerLifeController.apply_walk(self, grown)
  if growth_err then return false, growth_err end
  if not walk_ok then return false, walk_err end
  return true
end

return PlayerLifeController
