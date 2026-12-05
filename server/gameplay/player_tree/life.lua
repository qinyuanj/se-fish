local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Spoke = require("common.packages.spoke.api")
local LifeVitals = require("server.gameplay.player_tree.life.vitals")
local LifeCombat = require("server.gameplay.player_tree.life.combat")
local LifeActions = require("server.gameplay.player_tree.life.actions")

local State = Spoke.State

local PlayerLife = {}
-- 生命行为表：拆分前都是 PlayerLife.mount 体内的闭包，依赖统一从树上的 life_env 读取。
local LifeBehavior = {}

local is_finite = Number.is_finite_number
local read_health = LifeVitals.read_health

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
    reborning = false,
    reconciled_character = nil,
    base_jump = nil,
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

-- ===== 生命事件接线与一次性收尾 =====

function LifeBehavior.on_health_changed(self, next_health)
  local env = self.life_env
  if env.tree:is_disposed() then return end
  local before = env.noticed_health
  env.noticed_health = next_health
  if env.suppress_health_note or not is_finite(before) or not is_finite(next_health) or next_health >= before then return end
  if env.states.life_phase:now() == "alive" then LifeCombat.publish_notice(self, before - next_health) end
end

function LifeBehavior.on_died(self)
  local env = self.life_env
  if env.tree:is_disposed() then return end
  local locks = env.states.gm_locks and env.states.gm_locks:now() or nil
  if type(locks) == "table" and locks.god_mode == true then
    env.engine_death:set(true)
    LifeVitals.reborn_if_needed(self)
    env.engine_death:set(false)
    local cap = LifeVitals.max_health(self)
    if cap then LifeVitals.set_controller_health(self, cap) end
    LifeVitals.write_vitals(self)
    return
  end
  if env.states.life_phase:now() == "alive" then
    LifeVitals.enter_dead(self, true)
  else
    -- 濒死、急救或死亡期间引擎原生致死：记为待对账的引擎死亡，由 OnReborn 收口。
    env.engine_death:set(true)
  end
end

--- 引擎 OnReborn 对账：非存活相位保持不可行动，存活相位按权威状态回写血量与移速。
function LifeBehavior.on_reborn(self)
  local env = self.life_env
  if env.tree:is_disposed() or env.reborning then return end
  local states = env.states
  LifeVitals.sync_controller_max_health(self)
  if states.life_phase:now() ~= "alive" then
    env.engine_death:set(false)
    env.suppress_health_note = true
    LifeVitals.set_controller_health(self, 1)
    env.suppress_health_note = false
    LifeVitals.apply_walk(self)
    return
  end
  LifeVitals.write_controller_health_from_authority(self)
  LifeVitals.reapply_growth(self)
  LifeVitals.write_vitals(self)
end

function LifeBehavior.finish_spawn(self)
  local env = self.life_env
  local tree, player, states, raw = env.tree, env.player, env.states, env.raw
  if type(tree.capture_base_speed) == "function" then
    local ok_ch, ch = EngineRead.read_character(player, "PlayerLife.finish_spawn")
    tree:capture_base_speed(ok_ch and ch or nil)
  end
  LifeVitals.sync_controller_max_health(self)
  LifeVitals.apply_walk(self)
  if (raw.downed or raw.dead) and states.life_phase:now() ~= "alive" then
    env.recovering:set(true)
    states.life_phase:set("dead")
    LifeVitals.set_controller_health(self, 1)
    LifeVitals.publish(self)
    LifeActions.try_recover(self)
  elseif is_finite(raw.weakRemaining) and raw.weakRemaining > 0 and not (raw.downed or raw.dead) then
    local seconds = math.min(raw.weakRemaining, env.survival_cfg.WeakSec)
    if tree:get_modifier_remaining("weak") <= 0 then
      tree:apply_modifier("weak", { duration = seconds })
    end
    LifeVitals.publish(self)
  else
    LifeVitals.write_controller_health_from_authority(self)
    LifeVitals.write_vitals(self)
    EngineRead.write_attribute(player, "SurvivalPhase", states.life_phase:now(), "PlayerLife.write_attr")
  end
  tree:register_leave_finalizer(function()
    LifeVitals.publish(self)
    local inst = LifeVitals.live_data(self)
    local mark = LifeVitals.mark_table(self)
    if type(inst) == "table" and inst ~= env.data and type(mark) == "table" then
      if type(inst.extra) ~= "table" then inst.extra = {} end
      inst.extra.survival = mark
    end
  end)
end

-- ===== 装配 =====

local TREE_METHODS = {
  new_hit = LifeCombat.new_hit,
  resolve_hit_source = LifeCombat.resolve_hit_source,
  set_damage_filter = LifeCombat.set_damage_filter,
  apply_hit = LifeCombat.apply_hit,
  request_action = LifeCombat.request_action,
  eat = LifeCombat.eat,
  _accept_rescue = LifeActions._accept_rescue,
  begin_rescue = LifeActions.begin_rescue,
  cancel_rescue = LifeActions.cancel_rescue,
  handle_survival_action = LifeActions.handle_survival_action,
  sync_controller_max_health = LifeVitals.sync_controller_max_health,
  set_controller_health = LifeVitals.set_controller_health,
  apply_walk = LifeVitals.apply_walk,
  reapply_growth = LifeVitals.reapply_growth,
}

function LifeBehavior.install(tree, env)
  tree.life_env = env
  for name, fn in pairs(TREE_METHODS) do
    tree[name] = fn
  end
  tree._weak_revive = LifeVitals.weak_revive
  tree._life_finish = function() LifeBehavior.finish_spawn(tree) end
end

function LifeBehavior.wire_spoke(s3, tree)
  local env = tree.life_env
  local states = env.states
  s3:effect("WeakSpeedWatch", function(es)
    es:d(states.life_phase)
    es:d(states.is_weak)
    es:d(states.is_frost)
    es:d(states.is_paralyzed)
    if states.is_fishing then es:d(states.is_fishing) end
    if states.gm_locks then es:d(states.gm_locks) end
    LifeVitals.apply_walk(tree)
  end)
  s3:subscribe(env.clock.on_second, function(sec) LifeActions.on_second_tick(tree, sec) end)
  local need_frame_watch = s3:memo("NeedLifeFrameWatch", function(ms) return LifeActions.need_frame_watch(tree, ms) end)
  s3:phase("LifeCountdownFrame", need_frame_watch, function(rs)
    rs:subscribe(env.clock.on_frame, function(frame) LifeActions.on_life_frame(tree, frame) end)
  end)
end

--- 控制器投影对账：把上限、存活态血量与移速按权威状态补齐。
--- 幂等；角色晚于入图出现或换角色时都从这里补，避免引擎新控制器停在上限默认血量。
function LifeBehavior.reconcile_controller(self)
  local env = self.life_env
  if env.tree:is_disposed() then return end
  LifeVitals.sync_controller_max_health(self)
  if env.states.life_phase:now() == "alive" then
    LifeVitals.write_controller_health_from_authority(self)
  end
  LifeVitals.apply_walk(self)
end

--- 控制器事件绑定：跟随 states.character，角色重建时对称解绑并重新订阅。
function LifeBehavior.wire_controller(s3, tree)
  local env = tree.life_env
  env.noticed_health = read_health(env.player)
  s3:effect("ControllerLifeBind", function(es)
    local character = es:d(env.states.character)
    if character == nil then
      local ok_ch, current = EngineRead.read_character(env.player, "PlayerLife.wire_controller")
      if not ok_ch then return end
      character = current
    end
    local ok_ctrl, controller = EngineRead.read_field(character, "Controller", "PlayerLife.wire_controller")
    if not ok_ctrl or not controller then return end
    local signals = {
      { "HealthChanged", function(next_health) LifeBehavior.on_health_changed(tree, next_health) end },
      { "Died", function() LifeBehavior.on_died(tree) end },
      { "OnReborn", function() LifeBehavior.on_reborn(tree) end },
    }
    for _, item in ipairs(signals) do
      local name, fn = item[1], item[2]
      local sig = controller[name]
      if sig and type(sig.Connect) == "function" then
        local conn = sig:Connect(fn)
        es:on_cleanup(function() EngineRead.disconnect(conn, "PlayerLife." .. name .. ".cleanup") end)
      end
    end
  end)
  -- 角色就绪或换角色的那一步按权威状态对账控制器投影；reaction 才允许写状态。
  s3:reaction("ControllerProjection", function(rs)
    local character = rs:d(env.states.character)
    if character == nil or env.reconciled_character == character then return end
    env.reconciled_character = character
    LifeBehavior.reconcile_controller(tree)
  end, { env.states.character })
end

PlayerLife.max_health = LifeVitals.max_health
PlayerLife.set_controller_health = LifeVitals.set_controller_health
PlayerLife.write_vitals = LifeVitals.write_vitals
PlayerLife.full_revive = LifeVitals.full_revive
PlayerLife.publish = LifeVitals.publish
PlayerLife.enter_dead = LifeVitals.enter_dead
PlayerLife.enter_downed = LifeVitals.enter_downed

function PlayerLife.mount(s3, player_tree, opts)
  local env = LifeBehavior.new_env(player_tree, opts)
  LifeBehavior.install(player_tree, env)
  LifeBehavior.wire_spoke(s3, player_tree)
  LifeBehavior.wire_controller(s3, player_tree)
end

return PlayerLife
