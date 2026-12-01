-- PlayerLife 生命数值、镜像发布、移动与生存相位转换（从 player_life.lua 拆出，L2）。
local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")

local LifeVitals = {}

local is_finite = Number.is_finite_number

--- 判断数值是否为有限正数。
---@param value any
---@return boolean
function LifeVitals.pos_num(value)
  return is_finite(value) and value > 0
end

local pos_num = LifeVitals.pos_num

--- 安全读取玩家当前生命值。
---@param player any
---@return number|nil
function LifeVitals.read_health(player)
  local ok, health = EngineRead.read_health(player, "PlayerLife.read_health")
  return ok and health or nil
end

--- 判断当前时刻是否已达到或超过截止时间（带极小浮点容差）。
---@param now number
---@param deadline number|nil
---@return boolean
function LifeVitals.reached(now, deadline)
  return deadline ~= nil and now + 1e-9 >= deadline
end

local reached = LifeVitals.reached

-- ===== 存档数据读取 =====

function LifeVitals.live_data(self)
  local env = self.life_env
  local player_data = env.player_data
  if player_data and type(player_data.get_data_inst) == "function" then
    local ok, inst = pcall(player_data.get_data_inst, player_data, env.player)
    if not ok then
      print("[PlayerLife] operation=current_data", "player=" .. tostring(env.player.UserId), tostring(inst))
      return nil
    end
    return type(inst) == "table" and inst or nil
  end
  return type(env.data) == "table" and env.data or nil
end

function LifeVitals.mark_table(self)
  local inst = LifeVitals.live_data(self)
  if type(inst) ~= "table" then return nil end
  if type(inst.extra) ~= "table" then inst.extra = {} end
  if type(inst.extra.survival) ~= "table" then inst.extra.survival = {} end
  return inst.extra.survival
end

function LifeVitals.max_health(self)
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

-- ===== 下行消息与状态镜像 =====

function LifeVitals.fire_client(self, name, payload)
  local env = self.life_env
  local ok, _, reason = EngineRead.fire_client(env.remote, name, env.player, payload, "PlayerLife.fire_client")
  if not ok then
    print("[PlayerLife] 下行消息发送失败", env.player and env.player.UserId, tostring(name), tostring(reason))
    return false, reason
  end
  return true
end

function LifeVitals.reply(self, payload)
  LifeVitals.fire_client(self, "SurvivalResult", payload)
end

function LifeVitals.write_vitals(self)
  local env = self.life_env
  local states, vitals_cfg, player = env.states, env.vitals_cfg, env.player
  EngineRead.write_attribute(player, "Health", math.max(0, math.floor(states.health:now())), "PlayerLife.write_attr")
  local mh = LifeVitals.max_health(self)
  if mh ~= nil then EngineRead.write_attribute(player, "MaxHealth", mh, "PlayerLife.write_attr") end
  EngineRead.write_attribute(player, "Hunger", states.hunger:now(), "PlayerLife.write_attr")
  EngineRead.write_attribute(player, "MaxHunger", vitals_cfg.MaxHunger, "PlayerLife.write_attr")
end

local function weak_seconds(tree)
  local weak = tree.get_modifier_remaining and tree:get_modifier_remaining("weak") or 0
  return math.max(0, math.ceil(weak))
end

function LifeVitals.phase_payload(self)
  local env = self.life_env
  local phase = env.states.life_phase:now()
  local ends_at = (phase == "downed" or phase == "rescuing") and env.downed_until:now()
    or (phase == "dead" and env.dead_until:now() or nil)
  local payload = { phase = phase, endsAt = ends_at }
  local weak = weak_seconds(env.tree)
  if weak > 0 then payload.weakUntil = env.clock.now() + weak end
  local rescue_now = env.rescue:now()
  if phase == "rescuing" and type(rescue_now) == "table" then
    payload.rescuerUserId = rescue_now.by and rescue_now.by.UserId
    payload.rescueEndsAt = rescue_now.endAt
  end
  local pending = env.platform:now()
  if type(pending) == "table" then payload.platformPending = pending.mode end
  return payload
end

function LifeVitals.publish(self)
  local env = self.life_env
  local phase = env.states.life_phase:now()
  EngineRead.write_attribute(env.player, "SurvivalPhase", phase, "PlayerLife.write_attr")
  LifeVitals.write_vitals(self)
  LifeVitals.fire_client(self, "SurvivalState", LifeVitals.phase_payload(self))
  local mark = LifeVitals.mark_table(self)
  if not mark then return end
  local now = env.clock.now()
  local pending = env.platform:now()
  local paused = type(pending) == "table" and math.max(0.0, now - (pending.startedAt or now)) or 0.0
  local downed_at, dead_at = env.downed_until:now(), env.dead_until:now()
  mark.health = env.states.health:now()
  mark.hunger = env.states.hunger:now()
  mark.dying = phase == "downed" or phase == "rescuing"
  mark.dead = phase == "dead"
  mark.dyingRemaining = (mark.dying and downed_at) and math.max(0, math.ceil((downed_at + paused) - now)) or 0
  mark.deadRemaining = (mark.dead and dead_at) and math.max(0, math.ceil((dead_at + paused) - now)) or 0
  mark.weakRemaining = weak_seconds(env.tree)
end

function LifeVitals.carrying_barrel(self, source)
  local held = self.life_env.vitals_cfg.HeldDamage
  local containers = held and source and source.data and source.data.containers
  if type(containers) ~= "table" then return false end
  local ids = GameCfg.Items.ContainerId
  for _, id in ipairs({ ids.ItemBar, ids.Backpack }) do
    local container = containers[id]
    if type(container) == "table" then
      for _, entry in pairs(container) do
        if type(entry) == "table" and entry.itemId == held.ItemId and (entry.count or 0) > 0 then
          return true
        end
      end
    end
  end
  return false
end

function LifeVitals.set_controller_health(self, value)
  local env = self.life_env
  if not EngineRead.write_health(env.player, value, "PlayerLife.set_controller_health") then return false end
  local ok_r, read = EngineRead.read_health(env.player, "PlayerLife.set_controller_health.verify")
  if not ok_r then return false end
  env.noticed_health = read
  env.states.health:set(read)
  return true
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

function LifeVitals.apply_walk(self, base_override)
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

  local base = pos_num(base_override) and base_override or (env.memos.walk_speed and env.memos.walk_speed:now() or nil)
  if not pos_num(base) then
    local current, ok_read, reason_read = read_walk_speed(player, controller, "PlayerLife.apply_walk", "[PlayerLife] apply_walk 读取移速失败")
    if not ok_read and reason_read ~= "missing" then return false, reason_read end
    if ok_read and pos_num(current) and (tree:get_modifier_remaining("weak") or 0) <= 0 then base = current end
  end

  local speed = base
  local failed_err
  if is_finite(base) then
    if states.life_phase:now() ~= "alive" or states.is_paralyzed:now() == true then speed = 0 end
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
  if failed_err then return false, failed_err end
  return true
end

function LifeVitals.reapply_growth(self)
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
  local walk_ok, walk_err = LifeVitals.apply_walk(self, grown)
  if growth_err then return false, growth_err end
  if not walk_ok then return false, walk_err end
  return true
end

-- ===== 相位推进与平台计时恢复 =====

function LifeVitals.clear_combat_effects(self)
  local tree = self.life_env.tree
  if type(tree.clear_all_modifiers) == "function" then
    tree:clear_all_modifiers(true)
  end
end

function LifeVitals.enter_downed(self)
  local env = self.life_env
  local states, survival_cfg = env.states, env.survival_cfg
  local now = env.clock.now()
  if not LifeVitals.set_controller_health(self, 1) then return false end
  SpokeRuntime.batch(function()
    env.episode:set(env.episode:now() + 1)
    env.rescue:set(nil)
    env.platform:set(nil)
    states.platform_pending:set(false)
    env.downed_until:set(now + survival_cfg.DownedSec)
    states.life_phase:set("downed")
  end)
  LifeVitals.clear_combat_effects(self)
  if type(env.on_downed) == "function" then
    local ok_d, err_d = pcall(env.on_downed, env.player)
    if not ok_d then print("[PlayerLife] on_downed 回调失败", env.player and env.player.UserId, tostring(err_d)) end
  end
  LifeVitals.publish(self)
  return true
end

function LifeVitals.enter_dead(self, from_engine)
  local env = self.life_env
  local states, survival_cfg = env.states, env.survival_cfg
  local now = env.clock.now()
  env.rescue:set(nil)
  env.platform:set(nil)
  states.platform_pending:set(false)
  SpokeRuntime.batch(function()
    states.life_phase:set("dead")
    env.downed_until:set(nil)
    env.dead_until:set(now + survival_cfg.DeadSec)
    env.engine_death:set(from_engine == true)
  end)
  LifeVitals.clear_combat_effects(self)
  LifeVitals.publish(self)
end

function LifeVitals.revive_to(self, health, min_hunger, with_weak, with_reborn)
  local env = self.life_env
  local states, vitals_cfg, survival_cfg, tree, player = env.states, env.vitals_cfg, env.survival_cfg, env.tree, env.player
  local cap = LifeVitals.max_health(self)
  if not cap or not is_finite(health) then return false end
  local next_health = math.max(1, math.min(cap, math.floor(health)))
  local raw_hunger = states.hunger:now()
  if is_finite(min_hunger) and raw_hunger < min_hunger then raw_hunger = min_hunger end
  local hunger = math.max(0, math.min(vitals_cfg.MaxHunger, math.floor(raw_hunger)))
  if states.life_phase:now() == "dead" and with_reborn ~= false then
    local ok_ctrl, controller = EngineRead.read_controller(player, "PlayerLife.revive_to.Reborn")
    if not ok_ctrl or not controller or type(controller.Reborn) ~= "function" then return false end
    if EngineRead.call_method(controller, "Reborn", "PlayerLife.revive_to.Reborn") ~= true then return false end
  end
  if not LifeVitals.set_controller_health(self, next_health) then return false end
  SpokeRuntime.batch(function()
    states.hunger:set(hunger)
    states.life_phase:set("alive")
    env.downed_until:set(nil)
    env.dead_until:set(nil)
    env.rescue:set(nil)
    env.platform:set(nil)
    states.platform_pending:set(false)
    env.recovering:set(false)
    env.engine_death:set(false)
  end)
  if with_weak then
    tree:apply_modifier("weak", { duration = survival_cfg.WeakSec })
  elseif tree.clear_modifier then
    tree:clear_modifier("weak")
  end
  local ok_growth, growth_err = LifeVitals.reapply_growth(self)
  if not ok_growth then
    print("[PlayerLife] revive_to 重算成长或移速失败", player and player.UserId, tostring(growth_err))
  end
  LifeVitals.publish(self)
  return true
end

function LifeVitals.percent_health(self)
  local cap = LifeVitals.max_health(self)
  return cap and math.floor(cap * self.life_env.survival_cfg.ReviveHealthPercent / 100) or nil
end

function LifeVitals.min_hunger(self)
  local env = self.life_env
  return math.floor(env.vitals_cfg.MaxHunger * env.survival_cfg.ReviveHungerPercent / 100)
end

function LifeVitals.weak_revive(self, with_reborn)
  if self.life_env.states.life_phase:now() ~= "dead" then return false end
  return LifeVitals.revive_to(self, LifeVitals.percent_health(self), LifeVitals.min_hunger(self), true, with_reborn)
end

function LifeVitals.full_revive(self)
  local phase = self.life_env.states.life_phase:now()
  if phase ~= "downed" and phase ~= "rescuing" and phase ~= "dead" then return false end
  return LifeVitals.revive_to(self, LifeVitals.max_health(self), LifeVitals.min_hunger(self), false)
end

function LifeVitals.rescue_success(self)
  local phase = self.life_env.states.life_phase:now()
  if phase ~= "rescuing" and phase ~= "downed" then return false end
  return LifeVitals.revive_to(self, LifeVitals.percent_health(self), nil, false)
end

function LifeVitals.reopen_rescue_sec(self, deadline)
  if not deadline then return end
  local sec = math.floor(deadline)
  local env = self.life_env
  if sec < env.rescue_sec then env.rescue_sec = sec end
end

function LifeVitals.resume_platform(self, pending)
  local env = self.life_env
  local now = env.clock.now()
  local paused = math.max(0, now - (pending.startedAt or now))
  local phase = env.states.life_phase:now()
  if phase == "dead" and env.dead_until:now() then
    env.dead_until:set(env.dead_until:now() + paused)
    if reached(now, env.dead_until:now()) then self:_weak_revive() else LifeVitals.reopen_rescue_sec(self, env.dead_until:now()) end
  elseif (phase == "downed" or phase == "rescuing") and env.downed_until:now() then
    env.downed_until:set(env.downed_until:now() + paused)
    if reached(now, env.downed_until:now()) then LifeVitals.enter_dead(self, false) else LifeVitals.reopen_rescue_sec(self, env.downed_until:now()) end
  end
  LifeVitals.publish(self)
end

return LifeVitals
