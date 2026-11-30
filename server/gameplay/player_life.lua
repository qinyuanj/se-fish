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

local is_finite = Number.is_finite_number

local function pos_num(value)
  return is_finite(value) and value > 0
end

local function read_health(player)
  local ok, health = EngineRead.read_health(player, "PlayerLife.read_health")
  return ok and health or nil
end

local function position_of(player)
  local ok, pos = EngineRead.read_player_position(player, "PlayerLife.position_of")
  return ok and pos or nil
end

local function horizontal_distance(a, b)
  if not a or not b or not is_finite(a.x) or not is_finite(b.x) then return math.huge end
  local dx, dz = a.x - b.x, (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dz * dz)
end

local function reached(now, deadline)
  return deadline ~= nil and now + 1e-9 >= deadline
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

function LifeBehavior.live_data(self)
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

function LifeBehavior.mark_table(self)
  local inst = LifeBehavior.live_data(self)
  if type(inst) ~= "table" then return nil end
  if type(inst.extra) ~= "table" then inst.extra = {} end
  if type(inst.extra.survival) ~= "table" then inst.extra.survival = {} end
  return inst.extra.survival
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
    if is_finite(value) and value >= 1 then return math.floor(value) end
  end
  local value = memos.max_health and memos.max_health:now() or vitals_cfg.MaxHealth
  if not is_finite(value) or value < 1 then return vitals_cfg.MaxHealth end
  return math.floor(value)
end

-- ===== 下行消息与状态镜像 =====

function LifeBehavior.fire_client(self, name, payload)
  local env = self.life_env
  local ok, _, reason = EngineRead.fire_client(env.remote, name, env.player, payload, "PlayerLife.fire_client")
  if not ok then
    print("[PlayerLife] 下行消息发送失败", env.player and env.player.UserId, tostring(name), tostring(reason))
    return false, reason
  end
  return true
end

function LifeBehavior.reply(self, payload)
  LifeBehavior.fire_client(self, "SurvivalResult", payload)
end

function LifeBehavior.write_vitals(self)
  local env = self.life_env
  local states, vitals_cfg, player = env.states, env.vitals_cfg, env.player
  EngineRead.write_attribute(player, "Health", math.max(0, math.floor(states.health:now())), "PlayerLife.write_attr")
  local mh = LifeBehavior.max_health(self)
  if mh ~= nil then EngineRead.write_attribute(player, "MaxHealth", mh, "PlayerLife.write_attr") end
  EngineRead.write_attribute(player, "Hunger", states.hunger:now(), "PlayerLife.write_attr")
  EngineRead.write_attribute(player, "MaxHunger", vitals_cfg.MaxHunger, "PlayerLife.write_attr")
end

local function weak_seconds(tree)
  local weak = tree.get_modifier_remaining and tree:get_modifier_remaining("weak") or 0
  return math.max(0, math.ceil(weak))
end

function LifeBehavior.phase_payload(self)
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

function LifeBehavior.publish(self)
  local env = self.life_env
  local phase = env.states.life_phase:now()
  EngineRead.write_attribute(env.player, "SurvivalPhase", phase, "PlayerLife.write_attr")
  LifeBehavior.write_vitals(self)
  LifeBehavior.fire_client(self, "SurvivalState", LifeBehavior.phase_payload(self))
  local mark = LifeBehavior.mark_table(self)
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

function LifeBehavior.carrying_barrel(self, source)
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

local function read_walk_speed(player, controller, context, label)
  local ok, current, reason = EngineRead.read_field(controller, "WalkSpeed", context)
  if ok then return current, true, nil end
  if reason ~= "missing" then
    print(label, player and player.UserId, tostring(reason))
  end
  return nil, false, reason
end

function LifeBehavior.apply_walk(self, base_override)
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
    if ok_read and pos_num(current) and not tree:get_modifier_remaining("weak") then base = current end
  end

  local speed = base
  local failed_err
  if is_finite(base) then
    if states.is_paralyzed:now() == true then speed = 0 end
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

function LifeBehavior.reapply_growth(self)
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
  if not LifeBehavior.set_controller_health(self, 1) then return false end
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
    local ok_d, err_d = pcall(env.on_downed, env.player)
    if not ok_d then print("[PlayerLife] on_downed 回调失败", env.player and env.player.UserId, tostring(err_d)) end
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

function LifeBehavior.revive_to(self, health, min_hunger, with_weak)
  local env = self.life_env
  local states, vitals_cfg, survival_cfg, tree, player = env.states, env.vitals_cfg, env.survival_cfg, env.tree, env.player
  local cap = LifeBehavior.max_health(self)
  if not cap or not is_finite(health) then return false end
  local next_health = math.max(1, math.min(cap, math.floor(health)))
  local raw_hunger = states.hunger:now()
  if is_finite(min_hunger) and raw_hunger < min_hunger then raw_hunger = min_hunger end
  local hunger = math.max(0, math.min(vitals_cfg.MaxHunger, math.floor(raw_hunger)))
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
  if with_weak then
    tree:apply_modifier("weak", { duration = survival_cfg.WeakSec })
  elseif tree.clear_modifier then
    tree:clear_modifier("weak")
  end
  local ok_growth, growth_err = LifeBehavior.reapply_growth(self)
  if not ok_growth then
    print("[PlayerLife] revive_to 重算成长或移速失败", player and player.UserId, tostring(growth_err))
  end
  LifeBehavior.publish(self)
  return true
end

function LifeBehavior.percent_health(self)
  local cap = LifeBehavior.max_health(self)
  return cap and math.floor(cap * self.life_env.survival_cfg.ReviveHealthPercent / 100) or nil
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
  local phase = self.life_env.states.life_phase:now()
  if phase ~= "rescuing" and phase ~= "downed" then return false end
  return LifeBehavior.revive_to(self, LifeBehavior.percent_health(self), nil, false)
end

function LifeBehavior.publish_notice(self, actual, hit)
  local env = self.life_env
  local player = env.player
  if not (actual > 0) then return false, "non-positive" end
  local _, uid = EngineRead.read_user_id(player, "PlayerLife.publish_notice")
  local ok_ev, event, reason_ev = EngineRead.call_method(env.remote, "get_re", "PlayerLife.publish_notice", "DamageNotice")
  if not ok_ev or not event then
    print("[PlayerLife] DamageNotice 通道获取失败", uid, tostring(reason_ev or "missing"))
    return false, reason_ev or "missing"
  end
  local ok_pos, pos = EngineRead.read_player_position(player, "PlayerLife.publish_notice")
  local ok_send, _, reason_send = EngineRead.call_method(event, "FireAllClients", "PlayerLife.publish_notice", {
    amount = actual, category = hit and hit.category, targetUserId = uid, position = ok_pos and pos or nil,
  })
  if not ok_send then print("[PlayerLife] DamageNotice 广播失败", uid, tostring(reason_send)); return false, reason_send end
  return true
end

local function read_damage_health(player, context)
  local ok, health = EngineRead.read_health(player, context)
  return (ok and is_finite(health)) and health or nil
end

local function damage_lethal(self, before, hit)
  if not LifeBehavior.enter_downed(self) then return false end
  LifeBehavior.publish_notice(self, before - 1, hit)
  return true, math.max(0, before - 1)
end

local function apply_damage_amount(self, before, amount, hit)
  if before - amount <= 0 then return damage_lethal(self, before, hit) end
  local player = self.life_env.player
  local ok_ctrl, controller = EngineRead.read_controller(player, "PlayerLife.apply_damage")
  if not ok_ctrl or not controller or type(controller.TakeDamage) ~= "function" then return false end
  if EngineRead.call_method(controller, "TakeDamage", "PlayerLife.apply_damage.TakeDamage", amount) ~= true then return false end
  local after = read_damage_health(player, "PlayerLife.apply_damage.after")
  if not after then return false end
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
  if states.life_phase:now() ~= "alive" or env.recovering:now() or not pos_num(amount) then return false end
  local before = read_damage_health(player, "PlayerLife.apply_damage.before")
  if not before then return false end
  env.suppress_health_note = true
  local applied, actual = apply_damage_amount(self, before, amount, hit)
  env.suppress_health_note = false
  local ok_h, h = EngineRead.read_health(player, "PlayerLife.apply_damage.finish")
  if ok_h then env.noticed_health = h end
  return applied, actual
end

-- ===== 命中与伤害接线 =====

function LifeBehavior.new_hit(self, source, category)
  local env = self.life_env
  env.hit_seq = env.hit_seq + 1
  local ok_uid, uid = EngineRead.read_user_id(source, "PlayerLife.new_hit")
  return {
    id = env.hit_seq,
    category = category,
    source = source,
    sourcePlayer = (ok_uid and uid ~= nil) and source or nil,
    targets = {},
  }
end

function LifeBehavior.resolve_hit_source(_, hit)
  return type(hit) == "table" and hit.sourcePlayer or nil
end

function LifeBehavior.set_damage_filter(self, filter)
  self.life_env.damage_filter = type(filter) == "function" and filter or nil
end

local function resolve_hit_target(self, hit, target)
  local env = self.life_env
  local opts, player = env.opts, env.player
  local ok_uid, uid = EngineRead.read_user_id(target, "PlayerLife.apply_hit")
  local target_player = (opts.lookup_tree and ok_uid and opts.lookup_tree(uid)) and target
    or (target == player and player or target)
  local ok_tpuid, tpuid = EngineRead.read_user_id(target_player, "PlayerLife.apply_hit")
  if not ok_tpuid and type(opts.players) == "function" then
    for _, candidate in ipairs(opts.players()) do
      local ok_cch, cch = EngineRead.read_character(candidate, "PlayerLife.apply_hit")
      if candidate == target or (ok_cch and cch == target) then
        target_player = candidate
        ok_tpuid, tpuid = EngineRead.read_user_id(target_player, "PlayerLife.apply_hit")
        break
      end
    end
  end
  if not target_player or not ok_tpuid then return nil end
  if hit.sourcePlayer then
    local ok_suid, suid = EngineRead.read_user_id(hit.sourcePlayer, "PlayerLife.apply_hit")
    if not (ok_suid and opts.lookup_tree and opts.lookup_tree(suid)) and target_player ~= player then return nil end
  end
  return target_player, opts.lookup_tree and opts.lookup_tree(tpuid) or nil
end

local function damage_allowed(self, hit)
  local env = self.life_env
  if env.damage_filter == false then env.damage_filter = nil end
  local filter = env.damage_filter
  if filter == nil and env.opts.damage_filter then
    local current = env.opts.damage_filter()
    if type(current) == "function" then filter = current end
  end
  if type(filter) ~= "function" then return true end
  local context = env.opts.damage_context and env.opts.damage_context() or self
  local ok, allowed = pcall(filter, hit, env.player, context)
  return ok and allowed == true
end

function LifeBehavior.apply_hit(self, hit, target, amount)
  if type(hit) ~= "table" or type(hit.targets) ~= "table" or type(hit.id) ~= "number" or not pos_num(amount) then
    return false
  end
  local fish_carrier = self.life_env.fish_carrier
  if fish_carrier and type(fish_carrier.resolve_carrier) == "function" then
    local ok, carrier = pcall(fish_carrier.resolve_carrier, fish_carrier, target)
    if ok and carrier then
      local key = "carrier:" .. tostring(carrier)
      if hit.targets[key] or type(fish_carrier.Damage) ~= "function" then return false end
      local damaged, actual = fish_carrier:Damage(carrier, amount, hit)
      if damaged then hit.targets[key] = true end
      return damaged, actual
    end
  end
  local target_player, tree = resolve_hit_target(self, hit, target)
  if not target_player then return false end
  if tree ~= self then
    if tree and type(tree.apply_hit) == "function" then return tree:apply_hit(hit, target_player, amount) end
    return false
  end
  local player = self.life_env.player
  if not damage_allowed(self, hit) or hit.targets[player.UserId] then return false end
  local applied, actual = LifeBehavior.apply_damage(self, amount, hit)
  if applied then hit.targets[player.UserId] = true end
  return applied, actual
end

function LifeBehavior.request_action(self, kind)
  if self.life_env.memos.can_act:now() ~= true then return false end
  return kind == "attack" or kind == "throw" or kind == "reel" or kind == "use_item"
end

function LifeBehavior.eat(self, item_id, cook_rate)
  local env = self.life_env
  local states, vitals_cfg, player = env.states, env.vitals_cfg, env.player
  if env.memos.can_act:now() ~= true then return false end
  local definition = type(item_id) == "string" and GameCfg.Items.Definitions[item_id]
  if type(definition) ~= "table" or type(definition.EatPercent) ~= "number" then return false end
  local cap = LifeBehavior.max_health(self)
  if not cap then return false end
  local rate = pos_num(cook_rate) and cook_rate or 1
  local percent = definition.EatPercent * rate
  local ok_hp
  if percent < 0 then
    local damage = math.floor(cap * -percent / 100)
    ok_hp = damage <= 0 or LifeBehavior.apply_damage(self, damage, self:new_hit(player, "eat"))
  else
    local ok_h, health = EngineRead.read_health(player, "PlayerLife.eat")
    ok_hp = (ok_h and health) and LifeBehavior.set_controller_health(self, Vitals.restore(math.floor(health), cap, percent)) or false
  end
  if not ok_hp then return false end
  states.hunger:set(Vitals.restore(states.hunger:now(), vitals_cfg.MaxHunger, percent))
  LifeBehavior.write_vitals(self)
  return true
end

-- ===== 抢救 =====

function LifeBehavior._accept_rescue(self, rescuer)
  local env = self.life_env
  if env.states.life_phase:now() ~= "downed" then return false, "not-downed" end
  if env.rescue:now() or env.platform:now() then return false, "busy" end
  local ok_ruid, ruid = EngineRead.read_user_id(rescuer, "PlayerLife._accept_rescue")
  local rescuer_tree = env.opts.lookup_tree and ok_ruid and env.opts.lookup_tree(ruid)
  if not rescuer_tree then return false, "no-rescuer" end
  if rescuer_tree.states.life_phase:now() ~= "alive" then return false, "rescuer-downed" end
  if rescuer_tree.memos and rescuer_tree.memos.can_act and rescuer_tree.memos.can_act:now() ~= true then
    return false, "rescuer-cannot-act"
  end
  local from, to = position_of(rescuer), position_of(env.player)
  if not from or not to then return false, "no-position" end
  if horizontal_distance(from, to) > env.rescue_cfg.Range then return false, "too-far" end
  local now = env.clock.now()
  env.rescue:set({
    by = rescuer,
    startedAt = now,
    endAt = now + env.rescue_cfg.DurationSec,
    startPos = { x = from.x, y = from.y, z = from.z },
    health = read_health(rescuer),
  })
  env.states.life_phase:set("rescuing")
  LifeBehavior.publish(self)
  return true
end

function LifeBehavior.begin_rescue(self, target)
  local env = self.life_env
  local ok_tuid, tuid = EngineRead.read_user_id(target, "PlayerLife.begin_rescue")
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

local function write_recover_mark(mark, weak_sec)
  mark.dying, mark.dead = false, false
  mark.dyingRemaining, mark.deadRemaining = 0, 0
  mark.weakRemaining = weak_sec
end

function LifeBehavior.try_recover(self)
  local env = self.life_env
  local player, save_api = env.player, env.save_api
  if env.recover_flying or not env.recovering:now() then return end
  local inst = LifeBehavior.live_data(self)
  if not inst or not save_api or type(save_api.resolve_request) ~= "function" then return end
  local operation, mode = save_api:resolve_request(player, inst, "survival:recover", env.episode:now() + 1)
  if mode == "replay" then
    env.recovering:set(false)
    return
  end
  if not operation or type(save_api.execute) ~= "function" then return end
  env.recover_flying = true
  local accepted = save_api:execute(player, inst, operation, function(draft)
    local mark = draft.extra and draft.extra.survival
    if type(mark) ~= "table" then return nil, "no-mark" end
    write_recover_mark(mark, env.survival_cfg.WeakSec)
    return { ok = true }
  end, function(written)
    env.recover_flying = false
    if env.tree:is_disposed() or not written then return end
    env.recovering:set(false)
    local live = LifeBehavior.mark_table(self)
    if live and inst.extra and inst.extra.survival and live ~= inst.extra.survival then
      write_recover_mark(live, env.survival_cfg.WeakSec)
    end
    self:_weak_revive()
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
  local now = env.clock.now()
  local paused = math.max(0, now - (pending.startedAt or now))
  local phase = env.states.life_phase:now()
  if phase == "dead" and env.dead_until:now() then
    env.dead_until:set(env.dead_until:now() + paused)
    if reached(now, env.dead_until:now()) then self:_weak_revive() else LifeBehavior.reopen_rescue_sec(self, env.dead_until:now()) end
  elseif (phase == "downed" or phase == "rescuing") and env.downed_until:now() then
    env.downed_until:set(env.downed_until:now() + paused)
    if reached(now, env.downed_until:now()) then LifeBehavior.enter_dead(self, false) else LifeBehavior.reopen_rescue_sec(self, env.downed_until:now()) end
  end
  LifeBehavior.publish(self)
end

-- ===== 生存动作分发 =====

local function valid_action_seq(seq)
  return is_finite(seq) and seq == math.floor(seq) and seq >= 1
end

function LifeBehavior.on_action(self, payload)
  if type(payload) ~= "table" then return end
  local seq = payload.seq
  local function fail(reason)
    LifeBehavior.reply(self, { seq = seq, ok = false, action = payload.action, mode = payload.mode, reason = reason })
  end
  if payload.action == "UseAdrenaline" then
    return LifeBehavior.on_use_adrenaline(self, payload, seq, fail)
  elseif payload.action == "FullRevive" then
    return LifeBehavior.on_full_revive(self, payload, seq, fail)
  elseif payload.action == "CallHelp" then
    return LifeBehavior.on_call_help(self, payload)
  end
end

function LifeBehavior.on_use_adrenaline(self, _payload, seq, fail)
  local env = self.life_env
  if not valid_action_seq(seq) then return fail("invalid") end
  local inst = LifeBehavior.live_data(self)
  if env.states.life_phase:now() ~= "downed" or env.platform:now() or env.adrenaline_flying then
    return fail("not-downed")
  end
  if not inst or not env.save_api then return fail("unavailable") end
  local item_id = env.survival_cfg.AdrenalineItemId
  local count = type(inst.ItemCount) == "function" and (inst:ItemCount(item_id) or 0) or 0
  if count < 1 then
    local platform_api = env.platform_api
    if platform_api and type(platform_api.shop_action) == "function" then
      local ok_shop, err_shop = pcall(platform_api.shop_action, env.player, { action = "OpenAdrenaline" })
      if not ok_shop then print("[PlayerLife] OpenAdrenaline 回调失败", env.player and env.player.UserId, tostring(err_shop)) end
    end
    return fail("no-adrenaline")
  end
  local operation, mode = env.save_api:resolve_request(env.player, inst, "survival:adrenaline", seq)
  if mode == "replay" then return fail("replay") end
  if not operation then return fail(tostring(mode)) end
  local token = env.episode:now()
  env.adrenaline_flying = true
  local accepted, why = env.save_api:execute(env.player, inst, operation, function(draft)
    if type(draft.ConsumeItem) ~= "function" or not draft:ConsumeItem(item_id) then return nil, "no-adrenaline" end
    return { ok = true, seq = seq }
  end, function(written)
    env.adrenaline_flying = false
    if env.tree:is_disposed() then return end
    if not written or env.states.life_phase:now() ~= "downed" or env.episode:now() ~= token then
      return fail("not-downed")
    end
    LifeBehavior.rescue_success(self)
    LifeBehavior.reply(self, { seq = seq, ok = true, action = "UseAdrenaline" })
  end)
  if not accepted then
    env.adrenaline_flying = false
    fail(why or "pending")
  end
end

local function full_revive_result(self, pending, outcome)
  local env = self.life_env
  if env.platform:now() ~= pending or env.tree:is_disposed() then return end
  env.platform:set(nil)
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

function LifeBehavior.on_full_revive(self, payload, seq, fail)
  local env = self.life_env
  local mode = payload.mode
  if not valid_action_seq(seq) or (mode ~= "ad" and mode ~= "goods") then return fail("invalid") end
  local phase = env.states.life_phase:now()
  local blocked = (phase ~= "downed" and phase ~= "dead") and "not-revivable"
    or env.recovering:now() and "recovering"
    or env.platform:now() and "busy"
    or (not env.platform_api) and "unavailable"
  if blocked then return fail(blocked) end

  local pending = { mode = mode, seq = seq, startedAt = env.clock.now(), episode = env.episode:now() }
  env.platform:set(pending)
  env.states.platform_pending:set(true)
  local platform_api = env.platform_api
  local on_result = function(outcome) full_revive_result(self, pending, outcome) end
  local accepted, reason
  if mode == "ad" and type(platform_api.show_ad) == "function" then
    accepted, reason = platform_api:show_ad(env.player, "revive", "revive", on_result)
  elseif mode == "goods" and type(platform_api.purchase) == "function" then
    accepted, reason = platform_api:purchase(env.player, "reviveFull", "revive", on_result)
  end
  if not accepted then
    if env.platform:now() == pending then
      env.platform:set(nil)
      env.states.platform_pending:set(false)
    end
    local why = reason or "unavailable"
    local platform_cfg = GameCfg.Platform or {}
    local text = why == "not_open" and platform_cfg.NotOpenText
      or why == "unavailable" and platform_cfg.UnavailableText or nil
    LifeBehavior.reply(self, { seq = payload.seq, ok = false, action = payload.action, mode = payload.mode, reason = why, text = text })
    return
  end
  LifeBehavior.publish(self)
end

function LifeBehavior.on_call_help(self, _payload)
  local env = self.life_env
  local states, clock, survival_cfg, player = env.states, env.clock, env.survival_cfg, env.player
  if states.life_phase:now() ~= "downed" then return end
  local now = clock.now()
  if env.last_help_at and now - env.last_help_at < survival_cfg.HelpCooldownSec then return end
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
  local _, uid = EngineRead.read_user_id(player, "PlayerLife.CallHelp")
  local _, pname = EngineRead.read_field(player, "Name", "PlayerLife.CallHelp")
  for _, other in ipairs(env.opts.players()) do
    if other ~= player then
      local pos = position_of(other)
      if pos then
        local dx, dy, dz = origin.x - (pos.x or 0), origin.y - (pos.y or 0), origin.z - (pos.z or 0)
        if math.sqrt(dx * dx + dy * dy + dz * dz) <= survival_cfg.HelpRadius then
          local ok_send, _, reason_send = EngineRead.call_method(event, "FireClient", "PlayerLife.CallHelp", other, {
            userId = uid, name = pname, text = survival_cfg.HelpCries[env.help_index],
          })
          if not ok_send then print("[PlayerLife] SurvivalHelp 下发失败", uid, other and other.UserId, tostring(reason_send)) end
        end
      end
    end
  end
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
    if LifeBehavior.carrying_barrel(self, LifeBehavior.live_data(self)) then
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

function LifeBehavior.on_second(self)
  local env = self.life_env
  if env.tree:is_disposed() or env.tree.session_alive:now() == false then return end
  local now = env.clock.now()
  local phase = env.states.life_phase:now()
  if phase ~= "alive" then env.last_hunger_sec = math.floor(now) end
  if env.platform:now() and phase ~= "alive" then return end
  if phase == "alive" then
    if not env.recovering:now() then LifeBehavior.advance_alive_second(self, now) end
    return
  end
  if phase == "rescuing" or phase == "downed" then
    if (phase == "downed" and env.adrenaline_flying) then return end
    if reached(now, env.downed_until:now()) then LifeBehavior.enter_dead(self, false) end
  elseif phase == "dead" then
    if env.recovering:now() then
      LifeBehavior.try_recover(self)
    elseif reached(now, env.dead_until:now()) then
      self:_weak_revive()
    end
  end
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

function LifeBehavior.frame_rescue(self, now)
  local env = self.life_env
  local current = env.rescue:now()
  if not current then return end
  local rescuer = current.by
  local ok_ruid, ruid = EngineRead.read_user_id(rescuer, "PlayerLife.LifeCountdownFrame")
  local rescuer_tree = env.opts.lookup_tree and ok_ruid and env.opts.lookup_tree(ruid)
  local from = position_of(rescuer)
  local moved = from and current.startPos
    and horizontal_distance(from, current.startPos) > (env.rescue_cfg.InterruptMoveMeters or 1)
  local health = read_health(rescuer)
  local hurt = env.rescue_cfg.InterruptOnDamage and health and current.health and health < current.health
  local rescuer_down = not rescuer_tree or rescuer_tree.states.life_phase:now() ~= "alive"
  if moved or hurt or rescuer_down or not from or position_of(env.player) == nil then
    LifeBehavior.cancel_rescue(self)
    return
  end
  if reached(now, current.endAt) then
    if reached(now, env.downed_until:now()) and not env.platform:now() then
      LifeBehavior.enter_dead(self, false)
      return
    end
    env.rescue:set(nil)
    LifeBehavior.rescue_success(self)
  end
end

function LifeBehavior.on_life_frame(self, frame)
  local env = self.life_env
  if env.tree:is_disposed() or env.tree.session_alive:now() == false then return end
  local now = frame and frame.now or env.clock.now()
  local phase = env.states.life_phase:now()
  if not env.platform:now() then
    if phase == "downed" and not env.adrenaline_flying and reached(now, env.downed_until:now()) then
      LifeBehavior.enter_dead(self, false)
      return
    elseif phase == "dead" and not env.recovering:now() and reached(now, env.dead_until:now()) then
      self:_weak_revive()
      return
    end
  end
  if phase == "rescuing" then LifeBehavior.frame_rescue(self, now) end
end

-- ===== 生命事件接线与一次性收尾 =====

function LifeBehavior.on_health_changed(self, next_health)
  local env = self.life_env
  if env.tree:is_disposed() then return end
  local before = env.noticed_health
  env.noticed_health = next_health
  if env.suppress_health_note or not is_finite(before) or not is_finite(next_health) or next_health >= before then return end
  if env.states.life_phase:now() == "alive" then LifeBehavior.publish_notice(self, before - next_health) end
end

function LifeBehavior.on_died(self)
  local env = self.life_env
  if not env.tree:is_disposed() and env.states.life_phase:now() == "alive" then
    LifeBehavior.enter_dead(self, true)
  end
end

function LifeBehavior.finish_spawn(self)
  local env = self.life_env
  local tree, player, states, raw = env.tree, env.player, env.states, env.raw
  if type(tree.capture_base_speed) == "function" then
    local ok_ch, ch = EngineRead.read_character(player, "PlayerLife.finish_spawn")
    tree:capture_base_speed(ok_ch and ch or nil)
  end
  LifeBehavior.apply_walk(self)
  if (raw.dying or raw.dead) and states.life_phase:now() ~= "alive" then
    env.recovering:set(true)
    states.life_phase:set("dead")
    LifeBehavior.set_controller_health(self, 1)
    LifeBehavior.publish(self)
    LifeBehavior.try_recover(self)
  elseif is_finite(raw.weakRemaining) and raw.weakRemaining > 0 and not (raw.dying or raw.dead) then
    local seconds = math.min(raw.weakRemaining, env.survival_cfg.WeakSec)
    if tree:get_modifier_remaining("weak") <= 0 then
      tree:apply_modifier("weak", { duration = seconds })
    end
    LifeBehavior.publish(self)
  else
    LifeBehavior.write_vitals(self)
    EngineRead.write_attribute(player, "SurvivalPhase", states.life_phase:now(), "PlayerLife.write_attr")
  end
  tree:register_leave_finalizer(function()
    LifeBehavior.publish(self)
    local inst = LifeBehavior.live_data(self)
    local mark = LifeBehavior.mark_table(self)
    if type(inst) == "table" and inst ~= env.data and type(mark) == "table" then
      if type(inst.extra) ~= "table" then inst.extra = {} end
      inst.extra.survival = mark
    end
  end)
end

-- ===== 装配 =====

local TREE_METHODS = {
  "new_hit", "resolve_hit_source", "set_damage_filter", "apply_hit",
  "request_action", "eat", "_accept_rescue", "begin_rescue", "cancel_rescue",
  "handle_survival_action", "apply_walk", "reapply_growth",
}

function LifeBehavior.install(tree, env)
  tree.life_env = env
  for _, name in ipairs(TREE_METHODS) do
    tree[name] = LifeBehavior[name]
  end
  tree._weak_revive = LifeBehavior.weak_revive
  tree._life_finish = function() LifeBehavior.finish_spawn(tree) end
end

function LifeBehavior.wire_spoke(s3, tree)
  local env = tree.life_env
  local states = env.states
  s3:effect("WeakSpeedWatch", function(es)
    es:d(states.is_weak)
    es:d(states.is_frost)
    es:d(states.is_paralyzed)
    LifeBehavior.apply_walk(tree)
  end)
  s3:subscribe(env.clock.on_second, function(sec) LifeBehavior.on_second_tick(tree, sec) end)
  local need_frame_watch = s3:memo("NeedLifeFrameWatch", function(ms) return LifeBehavior.need_frame_watch(tree, ms) end)
  s3:phase("LifeCountdownFrame", need_frame_watch, function(rs)
    rs:subscribe(env.clock.on_frame, function(frame) LifeBehavior.on_life_frame(tree, frame) end)
  end)
end

function LifeBehavior.wire_controller(s3, tree)
  local env = tree.life_env
  env.noticed_health = read_health(env.player)
  local ok_ctrl, controller = EngineRead.read_controller(env.player, "PlayerLife.controller_of")
  if not ok_ctrl or not controller then return end
  local signals = {
    { "HealthChanged", function(next_health) LifeBehavior.on_health_changed(tree, next_health) end },
    { "Died", function() LifeBehavior.on_died(tree) end },
  }
  for _, item in ipairs(signals) do
    local name, fn = item[1], item[2]
    local sig = controller[name]
    if sig and type(sig.Connect) == "function" then
      local conn = sig:Connect(fn)
      s3:on_cleanup(function() EngineRead.disconnect(conn, "PlayerLife." .. name .. ".cleanup") end)
    end
  end
end

function PlayerLife.mount(s3, player_tree, opts)
  local env = LifeBehavior.new_env(player_tree, opts)
  LifeBehavior.install(player_tree, env)
  LifeBehavior.wire_spoke(s3, player_tree)
  LifeBehavior.wire_controller(s3, player_tree)
end

return PlayerLife
