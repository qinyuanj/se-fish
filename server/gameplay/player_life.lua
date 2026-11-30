local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Vitals = require("common.vitals")
local Number = require("common.number")
local Spoke = require("common.packages.spoke.api")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")

local State = Spoke.State

local PlayerLife = {}
-- 生命行为表：拆分前都是 PlayerLife.mount 体内的闭包，依赖统一从树上的 life_env 读取。
local LifeBehavior = {}

local function finite_number(value)
  return Number.is_finite_number(value)
end

local function positive_amount(value)
  return finite_number(value) and value > 0
end

local function controller_of(player)
  local ok, controller = EngineRead.read_controller(player, "PlayerLife.controller_of")
  if ok then
    return controller
  end
  return nil
end

local function read_health(player)
  local ok, health = EngineRead.read_health(player, "PlayerLife.read_health")
  if ok then
    return health
  end
  return nil
end

local function position_of(player)
  local ok, pos = EngineRead.read_player_position(player, "PlayerLife.position_of")
  if ok then return pos end
  return nil
end

local function horizontal_distance(a, b)
  if not a or not b or not finite_number(a.x) or not finite_number(b.x) then
    return math.huge
  end
  local dx, dz = a.x - b.x, (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dz * dz)
end

local function distance3(a, b)
  if not a or not b then return math.huge end
  local dx = (a.x or 0) - (b.x or 0)
  local dy = (a.y or 0) - (b.y or 0)
  local dz = (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function write_attr(player, key, value)
  return EngineRead.write_attribute(player, key, value, "PlayerLife.write_attr")
end

local function ceil_remaining(until_at, now)
  return math.max(0, math.ceil((until_at or now) - now))
end

-- 建环境：拆分前 mount 开头的一批局部量（配置、注入服务、Spoke 状态与计数器）。
function LifeBehavior.new_env(player_tree, opts)
  opts = type(opts) == "table" and opts or {}
  local env = {
    tree = player_tree,
    player = player_tree.player,
    states = player_tree.states,
    memos = player_tree.memos,
    clock = player_tree.clock,
    data = player_tree.data,
    opts = opts,
    survival_cfg = GameCfg.Survival,
    vitals_cfg = GameCfg.Vitals,
    rescue_cfg = GameCfg.Rescue,
    platform_api = opts.platform,
    save_api = opts.save,
    player_data = opts.player_data,
    remote = opts.remote,
    fish_carrier = opts.fish_carrier,
    speed_writer = opts.speed_writer,
    growth_writer = opts.growth_writer,
    on_downed = opts.on_downed,
    raw = {},
    hit_seq = 0,
    help_index = 0,
    last_help_at = nil,
    adrenaline_flying = false,
    recover_flying = false,
    noticed_health = nil,
    suppress_health_note = false,
    damage_filter = nil,
  }
  local seeded = env.data
  if env.player_data and type(env.player_data.get_data_inst) == "function" then
    local ok_seed, inst_seed = pcall(env.player_data.get_data_inst, env.player_data, env.player)
    if ok_seed then seeded = inst_seed
    else print("[PlayerLife] operation=init_seeded", "player=" .. tostring(env.player.UserId), tostring(inst_seed)); seeded = nil end
  end
  if type(seeded) == "table" and type(seeded.extra) == "table" and type(seeded.extra.survival) == "table" then
    env.raw = seeded.extra.survival
  end
  local now0 = env.clock.now()
  env.downed_until = State.new("PlayerLife.downed_until", nil)
  env.dead_until = State.new("PlayerLife.dead_until", nil)
  env.rescue = State.new("PlayerLife.rescue", nil)
  env.platform = State.new("PlayerLife.platform", nil)
  env.episode = State.new("PlayerLife.episode", 0)
  env.recovering = State.new("PlayerLife.recovering", false)
  env.engine_death = State.new("PlayerLife.engine_death", false)
  env.last_hunger_sec = math.floor(now0)
  env.rescue_sec = math.floor(now0)
  return env
end

-- ===== 存档数据读取 =====

function LifeBehavior.read_current_data(self)
  local env = self.life_env
  local player_data = env.player_data
  if player_data and type(player_data.get_data_inst) == "function" then
    local ok, inst = pcall(player_data.get_data_inst, player_data, env.player)
    if not ok then print("[PlayerLife] operation=current_data", "player=" .. tostring(env.player.UserId), tostring(inst)); return nil, false end
    if type(inst) == "table" then return inst, true end
    return nil, true
  end
  return env.data, true
end

function LifeBehavior.live_data(self)
  local env = self.life_env
  local inst, ok = LifeBehavior.read_current_data(self)
  if not ok then return nil end
  if type(inst) == "table" then return inst end
  if env.player_data and type(env.player_data.get_data_inst) == "function" then return nil end
  return env.data
end

function LifeBehavior.mark_table(self)
  local inst = LifeBehavior.live_data(self)
  if type(inst) ~= "table" then return nil end
  if type(inst.extra) ~= "table" then inst.extra = {} end
  if type(inst.extra.survival) ~= "table" then inst.extra.survival = {} end
  return inst.extra.survival
end

function LifeBehavior.current_data(self)
  local inst = LifeBehavior.read_current_data(self)
  return inst
end

function LifeBehavior.max_health(self)
  local env = self.life_env
  local opts, memos, vitals_cfg = env.opts, env.memos, env.vitals_cfg
  if type(opts.max_health_of) == "function" then
    local ok, value = pcall(opts.max_health_of, env.player)
    if not ok then
      print("[PlayerLife] operation=max_health", "player=" .. tostring(env.player.UserId), tostring(value))
      return nil
    end
    if finite_number(value) and value >= 1 then return math.floor(value) end
  end
  local value = memos.max_health and memos.max_health:now() or vitals_cfg.MaxHealth
  if not finite_number(value) or value < 1 then return vitals_cfg.MaxHealth end
  return math.floor(value)
end

-- ===== 下行消息与状态镜像 =====

function LifeBehavior.fire_client(self, name, payload)
  local env = self.life_env
  local ok, _, reason = EngineRead.fire_client(env.remote, name, env.player, payload, "PlayerLife.fire_client"); if not ok then print("[PlayerLife] 下行消息发送失败", env.player and env.player.UserId, tostring(name), tostring(reason)); return false, reason end; return true
end

function LifeBehavior.reply(self, payload)
  LifeBehavior.fire_client(self, "SurvivalResult", payload)
end

function LifeBehavior.write_vitals(self)
  local env = self.life_env
  local states, vitals_cfg, player = env.states, env.vitals_cfg, env.player
  local health = states.health:now()
  write_attr(player, "Health", math.max(0, math.floor(health)))
  local mh = LifeBehavior.max_health(self)
  if mh ~= nil then write_attr(player, "MaxHealth", mh) end
  write_attr(player, "Hunger", states.hunger:now())
  write_attr(player, "MaxHunger", vitals_cfg.MaxHunger)
end

-- 平台挂起已暂停的秒数；无挂起时为 0。
local function platform_paused(pending, now)
  if type(pending) ~= "table" then return 0.0 end
  return math.max(0.0, now - (pending.startedAt or now))
end

-- 相位剩余秒数：相位与到期时刻都在时按暂停平移后取整，否则 0。
local function remaining_seconds(active, deadline, paused, now)
  if not active or not deadline then return 0 end
  return ceil_remaining(deadline + paused, now)
end

-- 虚弱剩余秒数：无修饰器接口或返回空时按 0。
local function weak_seconds(tree)
  local weak = tree.get_modifier_remaining and tree:get_modifier_remaining("weak") or 0
  return math.max(0, math.ceil(weak))
end

-- 相位到期时刻：濒死/抢救读濒死截止，死亡读死亡截止。
local function phase_ends_at(env, phase)
  if phase == "downed" or phase == "rescuing" then return env.downed_until:now() end
  if phase == "dead" then return env.dead_until:now() end
  return nil
end

-- 抢救中的施救者与读条截止。
local function fill_rescue_payload(payload, phase, rescue_now)
  if phase ~= "rescuing" or type(rescue_now) ~= "table" then return end
  payload.rescuerUserId = rescue_now.by and rescue_now.by.UserId
  payload.rescueEndsAt = rescue_now.endAt
end

-- 写回存档镜像：生命、饥饿、濒死/死亡剩余秒数与虚弱剩余（平台挂起时倒计时暂停）。
local function write_survival_mark(self, mark, phase)
  local env = self.life_env
  local states, clock = env.states, env.clock
  local now = clock.now()
  local paused = platform_paused(env.platform:now(), now)
  local downed_at = env.downed_until:now()
  local dead_at = env.dead_until:now()
  mark.health = states.health:now()
  mark.hunger = states.hunger:now()
  mark.dying = phase == "downed" or phase == "rescuing"
  mark.dead = phase == "dead"
  mark.dyingRemaining = remaining_seconds(mark.dying, downed_at, paused, now)
  mark.deadRemaining = remaining_seconds(mark.dead, dead_at, paused, now)
  mark.weakRemaining = weak_seconds(env.tree)
end

function LifeBehavior.phase_payload(self)
  local env = self.life_env
  local phase = env.states.life_phase:now()
  local payload = { phase = phase, endsAt = phase_ends_at(env, phase) }
  local weak = weak_seconds(env.tree)
  if weak > 0 then payload.weakUntil = env.clock.now() + weak end
  fill_rescue_payload(payload, phase, env.rescue:now())
  local pending = env.platform:now()
  if type(pending) == "table" then payload.platformPending = pending.mode end
  return payload
end

function LifeBehavior.publish(self)
  local env = self.life_env
  local phase = env.states.life_phase:now()
  write_attr(env.player, "SurvivalPhase", phase)
  LifeBehavior.write_vitals(self)
  LifeBehavior.fire_client(self, "SurvivalState", LifeBehavior.phase_payload(self))
  local mark = LifeBehavior.mark_table(self)
  if mark then write_survival_mark(self, mark, phase) end
end

-- 单格道具匹配：是表、同一道具且还有数量。
local function entry_matches(entry, item_id)
  if type(entry) ~= "table" then return false end
  return entry.itemId == item_id and (entry.count or 0) > 0
end

-- 容器里是否有指定道具且有剩余数量。
local function container_has_item(container, item_id)
  if type(container) ~= "table" then return false end
  for _, entry in pairs(container) do
    if entry_matches(entry, item_id) then return true end
  end
  return false
end

-- 存档来源的容器表；来源缺失或结构不合法时返回 nil。
local function source_containers(source)
  local containers = source and source.data and source.data.containers
  if type(containers) ~= "table" then return nil end
  return containers
end

function LifeBehavior.carrying_barrel(self, source)
  local held = self.life_env.vitals_cfg.HeldDamage
  if not held then return false end
  local containers = source_containers(source)
  if not containers then return false end
  local ids = GameCfg.Items.ContainerId
  for _, id in ipairs({ ids.ItemBar, ids.Backpack }) do
    if container_has_item(containers[id], held.ItemId) then return true end
  end
  return false
end

function LifeBehavior.set_controller_health(self, value)
  local env = self.life_env
  if not EngineRead.write_health(env.player, value, "PlayerLife.set_controller_health") then return false end
  local ok_r, read = EngineRead.read_health(env.player, "PlayerLife.set_controller_health.verify")
  if not ok_r then return false end
  env.noticed_health = read
  env.states.health:set(read)
  return true
end

-- ===== 移速与成长 =====

-- 合法移速：有限且为正。
local function usable_speed(value)
  return finite_number(value) and value > 0
end

-- 基线优先取合法入参，否则退回记忆的行走速度；记忆值缺失时与原逻辑一致返回 nil。
local function pick_walk_base(env, base_override)
  if usable_speed(base_override) then return base_override end
  local memo = env.memos.walk_speed
  if not memo then return nil end
  return memo:now()
end

-- 控制器当前移速可用：读取成功、有限正数且未受虚弱限制。
local function walk_usable(ok, current, tree)
  if not ok then return false end
  if not usable_speed(current) then return false end
  return not tree:get_modifier_remaining("weak")
end

-- 读取并校验控制器；失败时按原因记录日志，返回 nil 与失败原因。
local function walk_controller(player)
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_controller(player, "PlayerLife.apply_walk")
  if ok_ctrl and controller then return controller end
  if reason_ctrl ~= "missing" then
    print("[PlayerLife] apply_walk 读取控制器失败", player and player.UserId, tostring(reason_ctrl))
  end
  return nil, reason_ctrl or "missing"
end

-- 写入移速；失败返回错误文本（写原因缺失时回退 write_error）。
local function write_walk_speed(player, controller, speed)
  local ok_w, _, reason_w = EngineRead.write_field(controller, "WalkSpeed", speed, "PlayerLife.apply_walk")
  if ok_w then return nil end
  local err = reason_w or "write_error"
  print("[PlayerLife] apply_walk 写入移速失败", player and player.UserId, "speed=" .. tostring(speed), tostring(err))
  return err
end

-- speed_writer 的失败文本：抛错取异常内容，返回 false 记 returned-false。
local function speed_writer_error(ok_sw, res_sw)
  if not ok_sw then return tostring(res_sw) end
  return "returned-false"
end

-- 调用注入的 speed_writer；异常或返回 false 视为失败并返回错误文本。
local function call_speed_writer(env, speed)
  if type(env.speed_writer) ~= "function" then return nil end
  local player = env.player
  local ok_sw, res_sw = pcall(env.speed_writer, player, speed)
  if ok_sw and res_sw ~= false then return nil end
  local err = speed_writer_error(ok_sw, res_sw)
  print("[PlayerLife] apply_walk speed_writer 失败", player and player.UserId, "speed=" .. tostring(speed), err)
  return err
end

-- 移速基线：先取入参或记忆值，为空再读控制器当前值（受虚弱限制）。
function LifeBehavior.walk_base(self, base_override, controller)
  local env = self.life_env
  local base = pick_walk_base(env, base_override)
  if usable_speed(base) then return base end
  local ok, current, reason_read = EngineRead.read_field(controller, "WalkSpeed", "PlayerLife.apply_walk")
  if not ok then
    if reason_read ~= "missing" then
      print("[PlayerLife] apply_walk 读取移速失败", env.player and env.player.UserId, tostring(reason_read))
      return nil, reason_read
    end
    return base
  end
  if walk_usable(ok, current, env.tree) then return current end
  return base
end

function LifeBehavior.apply_walk(self, base_override)
  local env = self.life_env
  local tree, states = env.tree, env.states
  if tree.walk_projection_rejected then return false, "rejected" end
  local controller, reason_ctrl = walk_controller(env.player)
  if not controller then return false, reason_ctrl end
  local base, read_err = LifeBehavior.walk_base(self, base_override, controller)
  if read_err then return false, read_err end
  local paralyzed = states.is_paralyzed:now() == true
  local speed = base
  local failed_err
  if finite_number(base) then
    if paralyzed then speed = 0 end
    failed_err = write_walk_speed(env.player, controller, speed)
  end
  failed_err = failed_err or call_speed_writer(env, speed)
  if failed_err then return false, failed_err end
  return true
end

function LifeBehavior.run_growth_writer(self)
  local env = self.life_env
  local player, growth_writer = env.player, env.growth_writer
  if type(growth_writer) ~= "function" then return nil end
  local ok_gw, res_gw = pcall(growth_writer, player)
  if ok_gw and res_gw ~= false and not (type(res_gw) == "table" and res_gw.Ok == false) then return nil end
  local err = LifeBehavior.growth_error_text(ok_gw, res_gw)
  print("[PlayerLife] reapply_growth growth_writer 失败", player and player.UserId, err)
  return err
end

function LifeBehavior.growth_error_text(ok_gw, res_gw)
  if not ok_gw then return tostring(res_gw) end
  if type(res_gw) == "table" then return tostring(res_gw.Error or "returned-false") end
  return "returned-false"
end

-- 读取移速字段；失败按 reason 记录（missing 不记），返回 nil。
local function read_walk_speed(player, controller, context, label)
  local ok, current, reason = EngineRead.read_field(controller, "WalkSpeed", context)
  if ok then return current end
  if reason ~= "missing" then
    print(label, player and player.UserId, tostring(reason))
  end
  return nil
end

function LifeBehavior.read_speed_before(self, ok_ctrl, controller)
  if not (ok_ctrl and controller) then return nil end
  return read_walk_speed(self.life_env.player, controller, "PlayerLife.reapply_growth.before",
    "[PlayerLife] reapply_growth 读取原移速失败")
end

function LifeBehavior.read_speed_after(self, controller, before)
  local current = read_walk_speed(self.life_env.player, controller, "PlayerLife.reapply_growth.after",
    "[PlayerLife] reapply_growth 读取成长后移速失败")
  if finite_number(current) and current > 0 and current ~= before then return current end
  return nil
end

-- 控制器读取失败时的日志（missing 属正常缺失，不记）。
local function log_growth_controller_error(player, ok_ctrl, reason_ctrl)
  if ok_ctrl or reason_ctrl == "missing" then return end
  print("[PlayerLife] reapply_growth 读取控制器失败", player and player.UserId, tostring(reason_ctrl))
end

-- 成长写入后比较移速变化；成长失败、控制器不可用或未注入 writer 时不读。
local function grown_speed(self, ok_ctrl, controller, before, growth_err)
  if growth_err then return nil end
  if not (ok_ctrl and controller) then return nil end
  if type(self.life_env.growth_writer) ~= "function" then return nil end
  return LifeBehavior.read_speed_after(self, controller, before)
end

function LifeBehavior.reapply_growth(self)
  local env = self.life_env
  local player = env.player
  local ok_ctrl, controller, reason_ctrl = EngineRead.read_controller(player, "PlayerLife.reapply_growth")
  log_growth_controller_error(player, ok_ctrl, reason_ctrl)
  local before = LifeBehavior.read_speed_before(self, ok_ctrl, controller)
  local growth_err = LifeBehavior.run_growth_writer(self)
  local grown = grown_speed(self, ok_ctrl, controller, before, growth_err)
  local walk_ok, walk_err = LifeBehavior.apply_walk(self, grown)
  if growth_err then return false, growth_err end
  if not walk_ok then return false, walk_err end
  return true
end

-- ===== 相位推进 =====

function LifeBehavior.clear_combat_effects(self)
  local tree = self.life_env.tree
  if type(tree.clear_all_modifiers) == "function" then
    tree:clear_all_modifiers(true)
  end
end

function LifeBehavior.enter_downed(self)
  local env = self.life_env
  local states, survival_cfg = env.states, env.survival_cfg
  local now = env.clock.now()
  if not LifeBehavior.set_controller_health(self, 1) then
    return false
  end
  SpokeRuntime.batch(function()
    env.episode:set(env.episode:now() + 1)
    env.rescue:set(nil)
    env.platform:set(nil)
    states.platform_pending:set(false)
    env.downed_until:set(now + survival_cfg.DownedSec)
    states.life_phase:set("downed")
  end)
  LifeBehavior.clear_combat_effects(self)
  if type(env.on_downed) == "function" then
    local ok_d, err_d = pcall(env.on_downed, env.player); if not ok_d then print("[PlayerLife] on_downed 回调失败", env.player and env.player.UserId, tostring(err_d)) end
  end
  LifeBehavior.publish(self)
  return true
end

function LifeBehavior.enter_dead(self, from_engine)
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
  LifeBehavior.clear_combat_effects(self)
  LifeBehavior.publish(self)
end

-- 复活饥饿：至少 min_hunger，再夹到 [0, MaxHunger]。
local function revive_hunger(states, vitals_cfg, min_hunger)
  local hunger = states.hunger:now()
  if finite_number(min_hunger) and hunger < min_hunger then
    hunger = min_hunger
  end
  return math.max(0, math.min(vitals_cfg.MaxHunger, math.floor(hunger)))
end

-- 复活后虚弱：保留虚弱时按配置续上，否则清掉已有虚弱。
local function revive_weak(tree, survival_cfg, with_weak)
  if with_weak then
    tree:apply_modifier("weak", { duration = survival_cfg.WeakSec })
    return
  end
  if tree.clear_modifier then tree:clear_modifier("weak") end
end

-- 复活后重算成长或移速失败时的日志。
local function log_revive_growth_error(player, ok_growth, growth_err)
  if ok_growth then return end
  print("[PlayerLife] revive_to 重算成长或移速失败", player and player.UserId, tostring(growth_err))
end

function LifeBehavior.revive_to(self, health, min_hunger, with_weak)
  local env = self.life_env
  local states, vitals_cfg, survival_cfg, tree, player = env.states, env.vitals_cfg, env.survival_cfg, env.tree, env.player
  local cap = LifeBehavior.max_health(self)
  if not cap or not finite_number(health) then return false end
  local next_health = math.max(1, math.min(cap, math.floor(health)))
  local hunger = revive_hunger(states, vitals_cfg, min_hunger)
  if not LifeBehavior.set_controller_health(self, next_health) then return false end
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
  revive_weak(tree, survival_cfg, with_weak)
  log_revive_growth_error(player, LifeBehavior.reapply_growth(self))
  LifeBehavior.publish(self)
  return true
end

function LifeBehavior.percent_health(self)
  local cap = LifeBehavior.max_health(self)
  if not cap then return nil end
  return math.floor(cap * self.life_env.survival_cfg.ReviveHealthPercent / 100)
end

function LifeBehavior.min_hunger(self)
  local env = self.life_env
  return math.floor(env.vitals_cfg.MaxHunger * env.survival_cfg.ReviveHungerPercent / 100)
end

function LifeBehavior.weak_revive(self)
  if self.life_env.states.life_phase:now() ~= "dead" then return false end
  return LifeBehavior.revive_to(self, LifeBehavior.percent_health(self), LifeBehavior.min_hunger(self), true)
end

function LifeBehavior.full_revive(self)
  local phase = self.life_env.states.life_phase:now()
  if phase ~= "downed" and phase ~= "rescuing" and phase ~= "dead" then return false end
  return LifeBehavior.revive_to(self, LifeBehavior.max_health(self), LifeBehavior.min_hunger(self), false)
end

function LifeBehavior.rescue_success(self)
  local states = self.life_env.states
  if states.life_phase:now() ~= "rescuing" and states.life_phase:now() ~= "downed" then
    return false
  end
  return LifeBehavior.revive_to(self, LifeBehavior.percent_health(self), nil, false)
end

-- 取 DamageNotice 下行通道；失败时记录并返回原因。
local function damage_notice_event(remote, uid)
  local ok_ev, event, reason_ev = EngineRead.call_method(remote, "get_re", "PlayerLife.publish_notice", "DamageNotice")
  if ok_ev and event then return event end
  print("[PlayerLife] DamageNotice 通道获取失败", uid, tostring(reason_ev or "missing"))
  return nil, reason_ev or "missing"
end

function LifeBehavior.publish_notice(self, actual, hit)
  local env = self.life_env
  local player = env.player
  if not (actual > 0) then return false, "non-positive" end
  local _, uid = EngineRead.read_user_id(player, "PlayerLife.publish_notice")
  local event, channel_reason = damage_notice_event(env.remote, uid)
  if not event then return false, channel_reason end
  local ok_pos, pos = EngineRead.read_player_position(player, "PlayerLife.publish_notice")
  local ok_send, _, reason_send = EngineRead.call_method(event, "FireAllClients", "PlayerLife.publish_notice", {
    amount = actual, category = hit and hit.category, targetUserId = uid, position = ok_pos and pos or nil,
  })
  if not ok_send then print("[PlayerLife] DamageNotice 广播失败", uid, tostring(reason_send)); return false, reason_send end
  return true
end

-- 读取当前生命值；非有限值视为不可结算。
local function read_damage_health(player, context)
  local ok, health = EngineRead.read_health(player, context)
  if ok and health and finite_number(health) then return health end
  return nil
end

-- 扣血结算收尾：恢复健康通知抑制并同步已通知生命值。
local function finish_damage(env, ok, actual)
  env.suppress_health_note = false
  local ok_h, h = EngineRead.read_health(env.player, "PlayerLife.apply_damage.finish")
  if ok_h then env.noticed_health = h end
  return ok, actual
end

-- 致命分支：锁 1 血进入濒死并广播被扣掉的差额；进入濒死失败时返回 false。
local function damage_lethal(self, before, hit)
  if not LifeBehavior.enter_downed(self) then return false end
  LifeBehavior.publish_notice(self, before - 1, hit)
  return true, math.max(0, before - 1)
end

-- 通过控制器结算伤害；读取控制器或调用失败时返回 false。
local function take_controller_damage(player, amount)
  local ok_ctrl, controller = EngineRead.read_controller(player, "PlayerLife.apply_damage")
  if not ok_ctrl or not controller or type(controller.TakeDamage) ~= "function" then return false end
  return EngineRead.call_method(controller, "TakeDamage", "PlayerLife.apply_damage.TakeDamage", amount) == true
end

-- 非致命伤害的结算：致命后重走濒死分支，否则提交生命并广播差额。
local function apply_damage_amount(self, before, amount, hit)
  if before - amount <= 0 then return damage_lethal(self, before, hit) end
  local player = self.life_env.player
  if not take_controller_damage(player, amount) then return false end
  local after = read_damage_health(player, "PlayerLife.apply_damage.after")
  if not after then return false end
  ---@cast after number
  if after <= 0 then return damage_lethal(self, before, hit) end
  self.life_env.states.health:set(after)
  LifeBehavior.write_vitals(self)
  if after >= before then return false end
  LifeBehavior.publish_notice(self, before - after, hit)
  return true, before - after
end

function LifeBehavior.apply_damage(self, amount, hit)
  local env = self.life_env
  local states, player = env.states, env.player
  if states.life_phase:now() ~= "alive" or env.recovering:now() or not positive_amount(amount) then return false end
  local before = read_damage_health(player, "PlayerLife.apply_damage.before")
  if not before then return false end
  ---@cast before number
  env.suppress_health_note = true
  local applied, actual = apply_damage_amount(self, before, amount, hit)
  return finish_damage(env, applied, actual)
end

-- ===== 命中与伤害接线 =====

function LifeBehavior.resolve_player(self, target)
  local env = self.life_env
  local ok_uid, uid = EngineRead.read_user_id(target, "PlayerLife.resolve_player")
  if ok_uid and uid ~= nil and env.opts.lookup_tree and env.opts.lookup_tree(uid) then
    return target
  end
  if target == env.player then return env.player end
  return nil
end

function LifeBehavior.new_hit(self, source, category)
  local env = self.life_env
  env.hit_seq = env.hit_seq + 1
  local source_player = nil
  local ok_uid, uid = EngineRead.read_user_id(source, "PlayerLife.new_hit")
  if ok_uid and uid ~= nil then
    source_player = source
  end
  return {
    id = env.hit_seq,
    category = category,
    source = source,
    sourcePlayer = source_player,
    targets = {},
  }
end

function LifeBehavior.resolve_hit_source(_, hit)
  return type(hit) == "table" and hit.sourcePlayer or nil
end

function LifeBehavior.set_damage_filter(self, filter)
  self.life_env.damage_filter = type(filter) == "function" and filter or nil
end

-- 命中载荷形态：table 且带 targets 表与数字 id。
local function valid_hit(hit)
  if type(hit) ~= "table" then return false end
  return type(hit.targets) == "table" and type(hit.id) == "number"
end

-- 目标玩家本体：已在玩家树中则用原对象，否则交给 resolve_player 解析。
local function resolve_hit_owner(self, target)
  local opts = self.life_env.opts
  local ok_uid, uid = EngineRead.read_user_id(target, "PlayerLife.apply_hit")
  if opts.lookup_tree and ok_uid and opts.lookup_tree(uid) then return target end
  return LifeBehavior.resolve_player(self, target) or target
end

-- 目标候选是否命中：同一玩家对象，或玩家的角色对象等于命中目标。
local function candidate_matches(candidate, target)
  local ok_cch, cch = EngineRead.read_character(candidate, "PlayerLife.apply_hit")
  return candidate == target or (ok_cch and cch == target)
end

-- 在在线玩家列表里按对象或角色找到命中目标本体；找不到返回 nil。
local function find_hit_player(opts, target)
  if type(opts.players) ~= "function" then return nil end
  for _, candidate in ipairs(opts.players()) do
    if candidate_matches(candidate, target) then return candidate end
  end
  return nil
end

-- 有来源玩家时，来源必须已在玩家树中，或被击目标就是自己。
local function hit_source_rejected(hit, opts, player, target_player)
  if not hit.sourcePlayer then return false end
  local ok_suid, suid = EngineRead.read_user_id(hit.sourcePlayer, "PlayerLife.apply_hit")
  if not (ok_suid and opts.lookup_tree and opts.lookup_tree(suid)) and target_player ~= player then return true end
  return false
end

function LifeBehavior.resolve_hit_target(self, hit, target)
  local env = self.life_env
  local opts, player = env.opts, env.player
  local target_player = resolve_hit_owner(self, target)
  local ok_tpuid, tpuid = EngineRead.read_user_id(target_player, "PlayerLife.apply_hit")
  if not ok_tpuid then
    local found = find_hit_player(opts, target)
    if found then
      target_player = found
      ok_tpuid, tpuid = EngineRead.read_user_id(target_player, "PlayerLife.apply_hit")
    end
  end
  if not target_player or not ok_tpuid then return nil end
  if hit_source_rejected(hit, opts, player, target_player) then return nil end
  local tree = opts.lookup_tree and opts.lookup_tree(tpuid) or nil
  return target_player, tree
end

-- 载具（被鱼抱起等）承伤：命中交给载具结算，handled 表示已由该分支处理。
function LifeBehavior.carrier_damage(self, hit, target, amount)
  local fish_carrier = self.life_env.fish_carrier
  if not (fish_carrier and type(fish_carrier.resolve_carrier) == "function") then return false end
  local ok, carrier = pcall(fish_carrier.resolve_carrier, fish_carrier, target)
  if not ok or not carrier then return false end
  local key = "carrier:" .. tostring(carrier)
  if hit.targets[key] then return true, false end
  if type(fish_carrier.Damage) ~= "function" then return true, false end
  local damaged, actual = fish_carrier:Damage(carrier, amount, hit)
  if damaged then hit.targets[key] = true end
  return true, damaged, actual
end

-- 取当前生效的伤害过滤器：显式设为 false 表示清除，缺省时向 opts 询问一次。
local function active_damage_filter(env)
  if env.damage_filter == false then env.damage_filter = nil end
  if env.damage_filter ~= nil then return env.damage_filter end
  local opts = env.opts
  if not opts.damage_filter then return nil end
  local current = opts.damage_filter()
  if type(current) == "function" then return current end
  return nil
end

-- 伤害过滤：没有生效过滤器时视为放行。
function LifeBehavior.damage_allowed(self, hit)
  local env = self.life_env
  local filter = active_damage_filter(env)
  if type(filter) ~= "function" then return true end
  local opts = env.opts
  local context = opts.damage_context and opts.damage_context() or self
  local ok, allowed = pcall(filter, hit, env.player, context)
  if not ok or allowed ~= true then return false end
  return true
end

-- 目标在别的玩家树上时转交该树结算；没有可转交的树则拒绝。
local function forward_hit(tree, hit, target_player, amount)
  if tree and type(tree.apply_hit) == "function" then
    return tree:apply_hit(hit, target_player, amount)
  end
  return false
end

-- 对自身树结算：过滤、去重后扣血，成功时把本次玩家记入命中表。
local function apply_self_hit(self, hit, amount)
  local player = self.life_env.player
  if not LifeBehavior.damage_allowed(self, hit) then return false end
  if hit.targets[player.UserId] then return false end
  local applied, actual = LifeBehavior.apply_damage(self, amount, hit)
  if applied then hit.targets[player.UserId] = true end
  return applied, actual
end

function LifeBehavior.apply_hit(self, hit, target, amount)
  if not valid_hit(hit) or not positive_amount(amount) then return false end
  local handled, damaged, carrier_actual = LifeBehavior.carrier_damage(self, hit, target, amount)
  if handled then return damaged, carrier_actual end
  local target_player, tree = LifeBehavior.resolve_hit_target(self, hit, target)
  if not target_player then return false end
  if tree ~= self then return forward_hit(tree, hit, target_player, amount) end
  return apply_self_hit(self, hit, amount)
end

function LifeBehavior.request_action(self, kind)
  if self.life_env.memos.can_act:now() ~= true then return false end
  if kind ~= "attack" and kind ~= "throw" and kind ~= "reel" and kind ~= "use_item" then
    return false
  end
  return true
end

-- 食用定义：仅接受带数字 EatPercent 的字符串道具。
local function eat_definition(item_id)
  local definition = type(item_id) == "string" and GameCfg.Items.Definitions[item_id]
  if type(definition) ~= "table" or type(definition.EatPercent) ~= "number" then return nil end
  return definition
end

-- 食用倍率：非法 cook_rate 按 1 倍计。
local function eat_percent(definition, cook_rate)
  local rate = 1
  if finite_number(cook_rate) and cook_rate > 0 then rate = cook_rate end
  return definition.EatPercent * rate
end

-- 食用对生命的作用：负百分比（黑暗料理）按上限扣血，正百分比按恢复值写回控制器生命。
local function apply_eat_health(self, player, cap, percent)
  if percent < 0 then
    local damage = math.floor(cap * -percent / 100)
    if damage <= 0 then return true end
    return LifeBehavior.apply_damage(self, damage, self:new_hit(player, "eat"))
  end
  local ok_h, health = EngineRead.read_health(player, "PlayerLife.eat")
  if not ok_h or not health then return false end
  return LifeBehavior.set_controller_health(self, Vitals.restore(math.floor(health), cap, percent))
end

function LifeBehavior.eat(self, item_id, cook_rate)
  local env = self.life_env
  local states, vitals_cfg, player = env.states, env.vitals_cfg, env.player
  if env.memos.can_act:now() ~= true then return false end
  local definition = eat_definition(item_id)
  if not definition then return false end
  local cap = LifeBehavior.max_health(self)
  if not cap then return false end
  local percent = eat_percent(definition, cook_rate)
  if not apply_eat_health(self, player, cap, percent) then return false end
  local hunger = Vitals.restore(states.hunger:now(), vitals_cfg.MaxHunger, percent)
  states.hunger:set(hunger)
  LifeBehavior.write_vitals(self)
  return true
end

-- ===== 抢救 =====

-- 施救者可行动：没有 can_act 记忆值时按可行动处理。
local function rescuer_can_act(rescuer_tree)
  local memos = rescuer_tree.memos
  if not memos or not memos.can_act then return true end
  return memos.can_act:now() == true
end

-- 抢救受理的状态前置：目标濒死、无进行中的救援或平台挂起、施救者可行动。
local function rescue_state_reason(env, rescuer_tree)
  if env.states.life_phase:now() ~= "downed" then return "not-downed" end
  if env.rescue:now() or env.platform:now() then return "busy" end
  if not rescuer_tree then return "no-rescuer" end
  if rescuer_tree.states.life_phase:now() ~= "alive" then return "rescuer-downed" end
  if not rescuer_can_act(rescuer_tree) then return "rescuer-cannot-act" end
  return nil
end

-- 抢救距离前置：双方位置可读且水平距离在范围内。
local function rescue_distance_reason(from, to, rescue_cfg)
  if not from or not to then return "no-position" end
  if horizontal_distance(from, to) > rescue_cfg.Range then return "too-far" end
  return nil
end

-- 抢救是否因移动打断：施救者离开起点超过阈值。
local function rescue_moved(current, from, rescue_cfg)
  if not from or not current.startPos then return false end
  return horizontal_distance(from, current.startPos) > (rescue_cfg.InterruptMoveMeters or 1)
end

-- 抢救是否因施救者受伤打断。
local function rescue_hurt(current, health, rescue_cfg)
  return rescue_cfg.InterruptOnDamage and health and current.health and health < current.health
end

-- 抢救被打断的判定：移动、受伤、施救者不再存活或位置缺失。
local function rescue_interrupted(moved, hurt, rescuer_down, from, player)
  if moved or hurt or rescuer_down or not from then return true end
  return position_of(player) == nil
end

-- 读条到期：濒死倒计时先到期则死亡，否则按抢救成功救回。
local function finish_rescue_window(self, now)
  local env = self.life_env
  local downed_until = env.downed_until:now()
  if downed_until and now + 1e-9 >= downed_until and not env.platform:now() then
    LifeBehavior.enter_dead(self, false)
    return
  end
  env.rescue:set(nil)
  LifeBehavior.rescue_success(self)
end

function LifeBehavior._accept_rescue(self, rescuer)
  local env = self.life_env
  local ok_ruid, ruid = EngineRead.read_user_id(rescuer, "PlayerLife._accept_rescue")
  local rescuer_tree = env.opts.lookup_tree and ok_ruid and env.opts.lookup_tree(ruid)
  local reason = rescue_state_reason(env, rescuer_tree)
  if reason then return false, reason end
  local from, to = position_of(rescuer), position_of(env.player)
  reason = rescue_distance_reason(from, to, env.rescue_cfg)
  if reason then return false, reason end
  local now, health = env.clock.now(), read_health(rescuer)
  env.rescue:set({
    by = rescuer,
    startedAt = now,
    endAt = now + env.rescue_cfg.DurationSec,
    startPos = { x = from.x, y = from.y, z = from.z },
    health = health,
  })
  env.states.life_phase:set("rescuing")
  LifeBehavior.publish(self)
  return true
end

function LifeBehavior.begin_rescue(self, target)
  local env = self.life_env
  local ok_tuid, tuid = EngineRead.read_user_id(target,
    "PlayerLife.begin_rescue")
  local target_tree = env.opts.lookup_tree and ok_tuid and env.opts.lookup_tree(tuid)
  if not target_tree or type(target_tree._accept_rescue) ~= "function" then return false, "not-downed" end
  return target_tree:_accept_rescue(env.player)
end

function LifeBehavior.cancel_rescue(self)
  local env = self.life_env
  if not env.rescue:now() then return false end
  env.rescue:set(nil)
  if env.states.life_phase:now() == "rescuing" then
    env.states.life_phase:set("downed")
    LifeBehavior.publish(self)
  end
  return true
end

-- ===== 重登恢复与平台复活 =====

-- 重登恢复的存档前置：有实例且暴露 resolve_request。
local function recover_ready(inst, save_api)
  if not inst or not save_api then return false end
  return type(save_api.resolve_request) == "function"
end

-- 恢复存档写入前的草稿：清掉濒死/死亡标记并给满虚弱剩余。
local function recover_transform(draft, survival_cfg)
  local mark = draft.extra and draft.extra.survival
  if type(mark) ~= "table" then return nil, "no-mark" end
  mark.dying, mark.dead = false, false
  mark.dyingRemaining, mark.deadRemaining = 0, 0
  mark.weakRemaining = survival_cfg.WeakSec
  return { ok = true }
end

-- 内存镜像与存档实例不同源时是否需要同步恢复标记。
local function live_mark_differs(live, inst)
  return live and live ~= inst.extra.survival and inst.extra and inst.extra.survival
end

-- 恢复写入完成：清飞行标记，存活时同步内存镜像并执行虚弱复活。
local function recover_written(self, written, inst)
  local env = self.life_env
  env.recover_flying = false
  if env.tree:is_disposed() then return end
  if not written then return end
  env.recovering:set(false)
  local live = LifeBehavior.mark_table(self)
  if live_mark_differs(live, inst) then
    live.dying, live.dead = false, false
    live.dyingRemaining, live.deadRemaining = 0, 0
    live.weakRemaining = env.survival_cfg.WeakSec
  end
  self:_weak_revive()
end

function LifeBehavior.try_recover(self)
  local env = self.life_env
  local player, save_api = env.player, env.save_api
  if env.recover_flying or not env.recovering:now() then return end
  local inst = LifeBehavior.current_data(self)
  if not recover_ready(inst, save_api) then return end
  local operation, mode = save_api:resolve_request(player, inst, "survival:recover", env.episode:now() + 1)
  if mode == "replay" then
    env.recovering:set(false)
    return
  end
  if not operation or type(save_api.execute) ~= "function" then return end
  env.recover_flying = true
  local accepted = save_api:execute(player, inst, operation, function(draft)
    return recover_transform(draft, env.survival_cfg)
  end, function(written)
    recover_written(self, written, inst)
  end)
  if not accepted then env.recover_flying = false end
end

function LifeBehavior.reopen_rescue_sec(self, deadline)
  if not deadline then return end
  local sec = math.floor(deadline)
  local env = self.life_env
  if sec < env.rescue_sec then env.rescue_sec = sec end
end

function LifeBehavior.resume_platform(self, pending)
  local env = self.life_env
  local paused = math.max(0, env.clock.now() - (pending.startedAt or env.clock.now()))
  local phase = env.states.life_phase:now()
  local now = env.clock.now()
  if phase == "dead" and env.dead_until:now() then
    env.dead_until:set(env.dead_until:now() + paused)
    if now + 1e-9 >= env.dead_until:now() then self:_weak_revive() else LifeBehavior.reopen_rescue_sec(self, env.dead_until:now()) end
  elseif (phase == "downed" or phase == "rescuing") and env.downed_until:now() then
    env.downed_until:set(env.downed_until:now() + paused)
    if now + 1e-9 >= env.downed_until:now() then LifeBehavior.enter_dead(self, false) else LifeBehavior.reopen_rescue_sec(self, env.downed_until:now()) end
  end
  LifeBehavior.publish(self)
end

-- ===== 生存动作分发 =====

function LifeBehavior.on_action(self, payload)
  if type(payload) ~= "table" then return end
  local seq = payload.seq
  local function fail(reason)
    LifeBehavior.reply(self, { seq = seq, ok = false, action = payload.action, mode = payload.mode, reason = reason })
  end
  if payload.action == "UseAdrenaline" then
    return LifeBehavior.on_use_adrenaline(self, payload, seq, fail)
  end
  if payload.action == "FullRevive" then
    return LifeBehavior.on_full_revive(self, payload, seq, fail)
  end
  if payload.action == "CallHelp" then
    return LifeBehavior.on_call_help(self, payload)
  end
end

function LifeBehavior.open_adrenaline_shop(self)
  local env = self.life_env
  local platform_api = env.platform_api
  if platform_api and type(platform_api.shop_action) == "function" then
    local ok_shop, err_shop = pcall(platform_api.shop_action, env.player, { action = "OpenAdrenaline" }); if not ok_shop then print("[PlayerLife] OpenAdrenaline 回调失败", env.player and env.player.UserId, tostring(err_shop)) end
  end
end

function LifeBehavior.adrenaline_written(self, written, seq, token, fail)
  local env = self.life_env
  env.adrenaline_flying = false
  if env.tree:is_disposed() then return end
  if not written or env.states.life_phase:now() ~= "downed" or env.episode:now() ~= token then
    return fail("not-downed")
  end
  LifeBehavior.rescue_success(self)
  LifeBehavior.reply(self, { seq = seq, ok = true, action = "UseAdrenaline" })
end

-- SurvivalAction 的 seq 必须是正整数（先排除 NaN 与无穷）。
local function valid_action_seq(seq)
  return finite_number(seq) and seq == math.floor(seq) and seq >= 1
end

-- 道具总数；实例没有 ItemCount 接口时按 0。
local function item_count_of(inst, item_id)
  if type(inst.ItemCount) ~= "function" then return 0 end
  return inst:ItemCount(item_id) or 0
end

-- 消耗肾上腺素草稿：没有可消耗的道具时不写存档。
local function consume_adrenaline(draft, item_id, seq)
  if type(draft.ConsumeItem) ~= "function" or not draft:ConsumeItem(item_id) then
    return nil, "no-adrenaline"
  end
  return { ok = true, seq = seq }
end

-- 校验自救前置并取回存档操作；失败时返回 nil 与给客户端的失败原因。
local function resolve_adrenaline_operation(self, inst, save_api, seq)
  local env = self.life_env
  local item_id = env.survival_cfg.AdrenalineItemId
  if item_count_of(inst, item_id) < 1 then
    LifeBehavior.open_adrenaline_shop(self)
    return nil, nil, "no-adrenaline"
  end
  local operation, mode = save_api:resolve_request(env.player, inst, "survival:adrenaline", seq)
  if mode == "replay" then return nil, nil, "replay" end
  if not operation then return nil, nil, tostring(mode) end
  return inst, operation, nil, item_id
end

-- 校验自救前置（濒死、无平台挂起）并取回存档操作。
local function prepare_adrenaline(self, seq)
  local env = self.life_env
  local states, platform, save_api = env.states, env.platform, env.save_api
  local inst = LifeBehavior.current_data(self)
  if states.life_phase:now() ~= "downed" or platform:now() or env.adrenaline_flying then
    return nil, nil, "not-downed"
  end
  if not inst or not save_api then return nil, nil, "unavailable" end
  return resolve_adrenaline_operation(self, inst, save_api, seq)
end

function LifeBehavior.on_use_adrenaline(self, _payload, seq, fail)
  local env = self.life_env
  if not valid_action_seq(seq) then return fail("invalid") end
  local inst, operation, reason, item_id = prepare_adrenaline(self, seq)
  if not operation then return fail(reason) end
  local token = env.episode:now()
  env.adrenaline_flying = true
  local accepted, why = env.save_api:execute(env.player, inst, operation, function(draft)
    return consume_adrenaline(draft, item_id, seq)
  end, function(written)
    LifeBehavior.adrenaline_written(self, written, seq, token, fail)
  end)
  if not accepted then
    env.adrenaline_flying = false
    fail(why or "pending")
  end
end

-- 满血复活模式：只接受广告与金豆两种。
local function revive_mode_of(payload)
  local mode = payload.mode
  if mode ~= "ad" and mode ~= "goods" then return nil end
  return mode
end

-- 满血复活的相位前置：濒死或死亡、不在恢复中、无平台挂起且平台接口可用。
local function revive_blocked_reason(env)
  local phase = env.states.life_phase:now()
  if phase ~= "downed" and phase ~= "dead" then return "not-revivable" end
  if env.recovering:now() then return "recovering" end
  if env.platform:now() then return "busy" end
  if not env.platform_api then return "unavailable" end
  return nil
end

function LifeBehavior.full_revive_mode(self, payload, seq, fail)
  local env = self.life_env
  if not valid_action_seq(seq) then return fail("invalid") end
  local mode = revive_mode_of(payload)
  if not mode then return fail("invalid") end
  local reason = revive_blocked_reason(env)
  if reason then return fail(reason) end
  return mode
end

function LifeBehavior.request_platform_revive(self, mode, on_result)
  local env = self.life_env
  local platform_api = env.platform_api
  local accepted, reason
  if mode == "ad" and type(platform_api.show_ad) == "function" then
    accepted, reason = platform_api:show_ad(env.player, "revive", "revive", on_result)
  elseif mode == "goods" and type(platform_api.purchase) == "function" then
    accepted, reason = platform_api:purchase(env.player, "reviveFull", "revive", on_result)
  end
  return accepted, reason
end

function LifeBehavior.full_revive_result(self, pending, outcome)
  local env = self.life_env
  local platform = env.platform
  if platform:now() ~= pending or env.tree:is_disposed() then return end
  platform:set(nil)
  env.states.platform_pending:set(false)
  if outcome == "success" and env.episode:now() == pending.episode and LifeBehavior.full_revive(self) then
    LifeBehavior.reply(self, { seq = pending.seq, ok = true, action = "FullRevive", mode = pending.mode })
    return
  end
  LifeBehavior.resume_platform(self, pending)
  LifeBehavior.reply(self, {
    seq = pending.seq,
    ok = false,
    action = "FullRevive",
    mode = pending.mode,
    reason = outcome == "success" and "not-revivable" or tostring(outcome),
  })
end

function LifeBehavior.reject_full_revive(self, payload, pending, reason)
  local env = self.life_env
  if env.platform:now() == pending then
    env.platform:set(nil)
    env.states.platform_pending:set(false)
  end
  local why = reason or "unavailable"
  local platform_cfg = GameCfg.Platform or {}
  local text = why == "not_open" and platform_cfg.NotOpenText
    or why == "unavailable" and platform_cfg.UnavailableText or nil
  LifeBehavior.reply(self, { seq = payload.seq, ok = false, action = payload.action, mode = payload.mode,
    reason = why, text = text })
end

function LifeBehavior.on_full_revive(self, payload, seq, fail)
  local env = self.life_env
  local mode = LifeBehavior.full_revive_mode(self, payload, seq, fail)
  if not mode then return end
  local pending = {
    mode = mode,
    seq = seq,
    startedAt = env.clock.now(),
    episode = env.episode:now(),
  }
  env.platform:set(pending)
  env.states.platform_pending:set(true)
  local accepted, reason = LifeBehavior.request_platform_revive(self, mode, function(outcome)
    LifeBehavior.full_revive_result(self, pending, outcome)
  end)
  if not accepted then
    LifeBehavior.reject_full_revive(self, payload, pending, reason)
    return
  end
  LifeBehavior.publish(self)
end

function LifeBehavior.broadcast_help(self, event, origin)
  local env = self.life_env
  local survival_cfg, player, opts = env.survival_cfg, env.player, env.opts
  local _, uid = EngineRead.read_user_id(player, "PlayerLife.CallHelp")
  local _, pname = EngineRead.read_field(player, "Name", "PlayerLife.CallHelp")
  for _, other in ipairs(opts.players()) do
    if other ~= player and distance3(origin, position_of(other)) <= survival_cfg.HelpRadius then
      local ok_send, _, reason_send = EngineRead.call_method(event, "FireClient", "PlayerLife.CallHelp", other, { userId = uid, name = pname, text = survival_cfg.HelpCries[env.help_index] })
      if not ok_send then print("[PlayerLife] SurvivalHelp 下发失败", uid, other and other.UserId, tostring(reason_send)) end
    end
  end
end

-- 呼救冷却：首次呼救放行，否则按配置秒数节流。
local function help_ready(env, now)
  if not env.last_help_at then return true end
  return now - env.last_help_at >= env.survival_cfg.HelpCooldownSec
end

function LifeBehavior.on_call_help(self, _payload)
  local env = self.life_env
  local states, clock, survival_cfg, player = env.states, env.clock, env.survival_cfg, env.player
  if states.life_phase:now() ~= "downed" then return end
  local now = clock.now()
  if not help_ready(env, now) then return end
  env.last_help_at = now
  env.help_index = (env.help_index % #survival_cfg.HelpCries) + 1
  if type(env.opts.players) ~= "function" then return end
  local ok, event, reason_ev = EngineRead.call_method(env.remote, "get_re", "PlayerLife.CallHelp", "SurvivalHelp")
  local origin = position_of(player)
  if not ok or not event then
    print("[PlayerLife] SurvivalHelp 通道获取失败", player and player.UserId, tostring(reason_ev or "missing"))
    return
  end
  if not origin then return end
  LifeBehavior.broadcast_help(self, event, origin)
end

function LifeBehavior.handle_survival_action(self, payload, skip_cd)
  local env = self.life_env
  if env.tree:is_disposed() or type(payload) ~= "table" then return false end
  if not skip_cd and env.remote and type(env.remote.check_recd) == "function"
      and env.remote:check_recd(env.player, "SurvivalAction", GameCfg.Items.ActionCooldownSec) then
    return false
  end
  LifeBehavior.on_action(self, payload)
  return true
end

-- ===== 秒与帧驱动 =====

function LifeBehavior.advance_alive_second(self, now)
  local env = self.life_env
  local states, vitals_cfg, tree = env.states, env.vitals_cfg, env.tree
  local sec = math.floor(now)
  if sec > env.last_hunger_sec then
    local elapsed = math.min(sec - env.last_hunger_sec, vitals_cfg.MaxCatchUpSec)
    env.last_hunger_sec = sec
    local hunger, damage = Vitals.advance(states.hunger:now(), elapsed, vitals_cfg)
    if hunger ~= states.hunger:now() then states.hunger:set(hunger) end
    if LifeBehavior.carrying_barrel(self, LifeBehavior.current_data(self)) then
      LifeBehavior.apply_damage(self, vitals_cfg.HeldDamage.DamagePerSec * elapsed, tree:new_hit(nil, "heldItem"))
    end
    if damage > 0 and states.life_phase:now() == "alive" then
      LifeBehavior.apply_damage(self, damage, tree:new_hit(nil, "hunger"))
    end
    LifeBehavior.write_vitals(self)
  end
  LifeBehavior.apply_walk(self)
  local health = read_health(env.player)
  if health and health <= 0 then LifeBehavior.enter_dead(self, true) end
end

-- 濒死/抢救倒计时到期；抢救相位不受肾上腺素飞行门控。
local function downed_expired(env, now, adrenaline_guarded)
  if adrenaline_guarded and env.adrenaline_flying then return false end
  local deadline = env.downed_until:now()
  return deadline ~= nil and now + 1e-9 >= deadline
end

-- 死亡相位：恢复中先走重登恢复，否则到期虚弱复活。
local function dead_second(self, env, now)
  if env.recovering:now() then
    LifeBehavior.try_recover(self)
    return
  end
  local deadline = env.dead_until:now()
  if deadline and now + 1e-9 >= deadline then self:_weak_revive() end
end

function LifeBehavior.second_countdown(self, now, phase)
  local env = self.life_env
  if phase == "rescuing" then
    if downed_expired(env, now, false) then LifeBehavior.enter_dead(self, false) end
  elseif phase == "downed" then
    if downed_expired(env, now, true) then LifeBehavior.enter_dead(self, false) end
  elseif phase == "dead" then
    dead_second(self, env, now)
  end
end

function LifeBehavior.on_second(self)
  local env = self.life_env
  if env.tree:is_disposed() or env.tree.session_alive:now() == false then return end
  local now = env.clock.now()
  local phase = env.states.life_phase:now()
  if phase ~= "alive" then env.last_hunger_sec = math.floor(now) end
  if env.platform:now() and phase ~= "alive" then return end
  if phase ~= "alive" then
    LifeBehavior.second_countdown(self, now, phase)
    return
  end
  if not env.recovering:now() then LifeBehavior.advance_alive_second(self, now) end
end

function LifeBehavior.on_second_tick(self, sec)
  local env = self.life_env
  if sec <= env.rescue_sec then return end
  if env.platform:now() and env.states.life_phase:now() ~= "alive" then
    env.rescue_sec = sec - 1
    return
  end
  env.rescue_sec = sec
  LifeBehavior.on_second(self)
end

function LifeBehavior.need_frame_watch(self, ms)
  local env = self.life_env
  local phase = ms:d(env.states.life_phase)
  local paused = ms:d(env.platform)
  return phase ~= "alive" and (phase == "rescuing" or not paused)
end

-- 截止时刻已到（含浮点容差）；无截止视为未到。
local function frame_reached(now, deadline)
  return deadline ~= nil and now + 1e-9 >= deadline
end

function LifeBehavior.frame_countdown(self, now, phase)
  local env = self.life_env
  if env.platform:now() then return false end
  local downed_until = env.downed_until:now()
  if phase == "downed" and not env.adrenaline_flying and frame_reached(now, downed_until) then
    LifeBehavior.enter_dead(self, false)
    return true
  end
  local dead_until = env.dead_until:now()
  if phase == "dead" and not env.recovering:now() and frame_reached(now, dead_until) then
    self:_weak_revive()
    return true
  end
  return false
end

function LifeBehavior.frame_rescue(self, now)
  local env = self.life_env
  local current = env.rescue:now()
  if not current then return end
  local rescuer = current.by
  local ok_ruid, ruid = EngineRead.read_user_id(rescuer, "PlayerLife.LifeCountdownFrame")
  local rescuer_tree = env.opts.lookup_tree and ok_ruid and env.opts.lookup_tree(ruid)
  local from = position_of(rescuer)
  local moved = rescue_moved(current, from, env.rescue_cfg)
  local health = read_health(rescuer)
  local hurt = rescue_hurt(current, health, env.rescue_cfg)
  local rescuer_down = not rescuer_tree or rescuer_tree.states.life_phase:now() ~= "alive"
  if rescue_interrupted(moved, hurt, rescuer_down, from, env.player) then
    LifeBehavior.cancel_rescue(self)
    return
  end
  if now + 1e-9 >= current.endAt then finish_rescue_window(self, now) end
end

function LifeBehavior.on_life_frame(self, frame)
  local env = self.life_env
  if env.tree:is_disposed() or env.tree.session_alive:now() == false then return end
  local now = frame and frame.now or env.clock.now()
  local phase = env.states.life_phase:now()
  if LifeBehavior.frame_countdown(self, now, phase) then return end
  if phase ~= "rescuing" then return end
  LifeBehavior.frame_rescue(self, now)
end

-- ===== 生命事件接线与一次性收尾 =====

function LifeBehavior.note_health(self, next_health)
  local env = self.life_env
  local before = env.noticed_health
  env.noticed_health = next_health
  if env.suppress_health_note then return end
  if not finite_number(before) or not finite_number(next_health) or next_health >= before then return end
  if env.states.life_phase:now() ~= "alive" then return end
  LifeBehavior.publish_notice(self, before - next_health)
end

function LifeBehavior.on_health_changed(self, next_health)
  local env = self.life_env
  if env.tree:is_disposed() then return end
  LifeBehavior.note_health(self, next_health)
end

function LifeBehavior.on_died(self)
  local env = self.life_env
  if env.tree:is_disposed() then return end
  if env.states.life_phase:now() == "alive" then LifeBehavior.enter_dead(self, true) end
end

-- 出生时记录基础移速，供后续成长重算比较。
local function capture_spawn_speed(tree, player)
  if type(tree.capture_base_speed) ~= "function" then return end
  local ok_ch, ch = EngineRead.read_character(player, "PlayerLife.finish_spawn")
  tree:capture_base_speed(ok_ch and ch or nil)
end

-- 出生时仍需续上的虚弱剩余；非有限、非正或仍在濒死/死亡镜像里时为 nil。
local function spawn_weak_remaining(raw)
  if not finite_number(raw.weakRemaining) or raw.weakRemaining <= 0 then return nil end
  if raw.dying or raw.dead then return nil end
  return raw.weakRemaining
end

-- 续上出生时的虚弱剩余（不超过配置上限；已有更多虚弱时不覆盖）。
local function apply_spawn_weak(tree, survival_cfg, remaining)
  local seconds = math.min(remaining, survival_cfg.WeakSec)
  if tree:get_modifier_remaining("weak") <= 0 then
    tree:apply_modifier("weak", { duration = seconds })
  end
end

-- 出生恢复：存档停在濒死/死亡时走重登恢复，否则续上虚弱，最后兜底写回生命属性。
local function restore_spawn_survival(self)
  local env = self.life_env
  local states = env.states
  local raw = env.raw
  if (raw.dying or raw.dead) and states.life_phase:now() ~= "alive" then
    env.recovering:set(true)
    states.life_phase:set("dead")
    LifeBehavior.set_controller_health(self, 1)
    LifeBehavior.publish(self)
    LifeBehavior.try_recover(self)
    return
  end
  local remaining = spawn_weak_remaining(raw)
  if remaining then
    apply_spawn_weak(env.tree, env.survival_cfg, remaining)
    LifeBehavior.publish(self)
    return
  end
  LifeBehavior.write_vitals(self)
  write_attr(env.player, "SurvivalPhase", states.life_phase:now())
end

-- 离场终镜像：先发布状态，再把内存镜像挂到存档实例上。
local function register_life_finalizer(self)
  local env = self.life_env
  env.tree:register_leave_finalizer(function()
    LifeBehavior.publish(self)
    local inst = LifeBehavior.current_data(self)
    local mark = LifeBehavior.mark_table(self)
    if type(inst) == "table" and inst ~= env.data and type(mark) == "table" then
      if type(inst.extra) ~= "table" then inst.extra = {} end
      inst.extra.survival = mark
    end
  end)
end

function LifeBehavior.finish_spawn(self)
  local env = self.life_env
  capture_spawn_speed(env.tree, env.player)
  LifeBehavior.apply_walk(self)
  restore_spawn_survival(self)
  register_life_finalizer(self)
end

-- ===== 装配 =====

-- 挂回玩家树的方法：名字与签名沿用拆分前的接口（外部以 :method(...) 调用）。
local TREE_METHODS = {
  "new_hit",
  "resolve_hit_source",
  "set_damage_filter",
  "apply_hit",
  "request_action",
  "eat",
  "_accept_rescue",
  "begin_rescue",
  "cancel_rescue",
  "handle_survival_action",
  "apply_walk",
  "reapply_growth",
}

-- 把行为表挂到玩家树上；依赖统一从 tree.life_env 读取。
function LifeBehavior.install(tree, env)
  tree.life_env = env
  for _, name in ipairs(TREE_METHODS) do
    tree[name] = LifeBehavior[name]
  end
  tree._weak_revive = LifeBehavior.weak_revive
  tree._life_finish = function()
    LifeBehavior.finish_spawn(tree)
  end
end

-- Spoke 作用域接线：注册顺序与拆分前 mount 内的 s3:effect / subscribe / memo / phase 一致。
function LifeBehavior.wire_spoke(s3, tree)
  local env = tree.life_env
  local states = env.states
  s3:effect("WeakSpeedWatch", function(es)
    es:d(states.is_weak)
    es:d(states.is_frost)
    es:d(states.is_paralyzed)
    LifeBehavior.apply_walk(tree)
  end)

  s3:subscribe(env.clock.on_second, function(sec)
    LifeBehavior.on_second_tick(tree, sec)
  end)

  local need_frame_watch = s3:memo("NeedLifeFrameWatch", function(ms)
    return LifeBehavior.need_frame_watch(tree, ms)
  end)
  s3:phase("LifeCountdownFrame", need_frame_watch, function(rs)
    rs:subscribe(env.clock.on_frame, function(frame)
      LifeBehavior.on_life_frame(tree, frame)
    end)
  end)
end

-- 引擎事件接线：健康变更与死亡信号，清理函数归 Spoke 作用域。
function LifeBehavior.wire_controller(s3, tree)
  local env = tree.life_env
  env.noticed_health = read_health(env.player)
  local controller = controller_of(env.player)
  if controller and controller.HealthChanged and type(controller.HealthChanged.Connect) == "function" then
    local conn
    conn = controller.HealthChanged:Connect(function(next_health)
      LifeBehavior.on_health_changed(tree, next_health)
    end)
    s3:on_cleanup(function()
      EngineRead.disconnect(conn, "PlayerLife.HealthChanged.cleanup")
    end)
  end
  if controller and controller.Died and type(controller.Died.Connect) == "function" then
    local conn
    conn = controller.Died:Connect(function()
      LifeBehavior.on_died(tree)
    end)
    s3:on_cleanup(function()
      EngineRead.disconnect(conn, "PlayerLife.Died.cleanup")
    end)
  end
end

-- 挂载生命模块：先建环境并装配行为表，再按拆分前的顺序接线。
function PlayerLife.mount(s3, player_tree, opts)
  local env = LifeBehavior.new_env(player_tree, opts)
  LifeBehavior.install(player_tree, env)
  LifeBehavior.wire_spoke(s3, player_tree)
  LifeBehavior.wire_controller(s3, player_tree)
end

return PlayerLife
