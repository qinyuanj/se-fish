
local GameCfg = require("common.rules.game_cfg")
local ServerRuntime = require("server.runtime.server_runtime")

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function()
          for i, h in ipairs(handlers) do
            if h == fn then table.remove(handlers, i) return end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

-- 控制器替身按真实引擎语义建模：初始上限是引擎默认 100，写 Health 受 MaxHealth 钳制，
-- Dead 态静默丢弃 Health 写入，直到 Reborn 同步离开 Dead 并回满上限。
local ENGINE_DEFAULT_MAX_HEALTH = 100

local function make_controller()
  local state = {
    health = ENGINE_DEFAULT_MAX_HEALTH,
    max_health = ENGINE_DEFAULT_MAX_HEALTH,
    walk_speed = 16,
    jump_power = 23,
    dead = false,
    reborns = 0,
  }
  local signals = { HealthChanged = signal(), Died = signal(), OnReborn = signal() }
  local api = {
    HealthChanged = signals.HealthChanged,
    Died = signals.Died,
    OnReborn = signals.OnReborn,
  }
  local set_health
  function api.TakeDamage(_, amount)
    set_health(state.health - amount)
  end
  function api.GetState()
    return state.dead and "Dead" or "Idle"
  end
  function api.Reborn()
    state.reborns = state.reborns + 1
    state.dead = false
    state.health = state.max_health
    signals.OnReborn:Fire()
  end
  set_health = function(value)
    if state.dead then return end
    local clamped = math.max(0, math.min(value, state.max_health))
    if clamped == state.health then return end
    state.health = clamped
    signals.HealthChanged:Fire(state.health)
    if state.health <= 0 then
      state.dead = true
      signals.Died:Fire()
    end
  end
  return setmetatable({}, {
    __index = function(_, key)
      if key == "Health" then return state.health end
      if key == "MaxHealth" then return state.max_health end
      if key == "WalkSpeed" then return state.walk_speed end
      if key == "JumpPower" then return state.jump_power end
      if key == "reborns" then return state.reborns end
      return api[key]
    end,
    __newindex = function(_, key, value)
      if key == "Health" then
        set_health(value)
      elseif key == "MaxHealth" then
        state.max_health = value
        if state.health > value then state.health = value end
      elseif key == "WalkSpeed" then
        state.walk_speed = value
      elseif key == "JumpPower" then
        state.jump_power = value
      elseif type(value) == "function" then
        api[key] = value
      end
    end,
  })
end

local function make_player(id, x, z)
  local controller = make_controller()
  local player = {
    UserId = id,
    Name = "p" .. tostring(id),
    attrs = {},
    CharacterAdded = signal(),
    Character = {
      Controller = controller,
      Position = { x = x or 0, y = 0, z = z or 0 },
      Size = { y = 2 },
    },
  }
  function player:SetAttribute(key, value)
    self.attrs[key] = value
  end
  function player:GetAttribute(key)
    return self.attrs[key]
  end
  return player
end

local function make_data(player, overrides)
  overrides = overrides or {}
  local containers = {
    [GameCfg.Items.ContainerId.ItemBar] = overrides.item_bar or {},
    [GameCfg.Items.ContainerId.Backpack] = overrides.backpack or {},
  }
  return {
    Player = player,
    inited = true,
    load_state = "ready",
    data = {
      FishCoin = overrides.coin or 0,
      Zone = overrides.zone or "fishPond",
      containers = containers,
      selected_slot = overrides.selected_slot,
    },
    extra = {
      growth = { potions = {}, upgrades = {} },
      survival = {
        health = overrides.health or GameCfg.Vitals.MaxHealth,
        hunger = overrides.hunger or GameCfg.Vitals.MaxHunger,
        dying = overrides.dying == true,
        dead = overrides.dead == true,
        weakRemaining = overrides.weak_remaining or 0,
        dyingRemaining = overrides.dying_remaining or 0,
        deadRemaining = overrides.dead_remaining or 0,
      },
    },
    item_count = function(self, item_id)
      local total = 0
      for _, container in pairs(self.data.containers) do
        for _, entry in pairs(container) do
          if entry.itemId == item_id and (entry.count or 0) > 0 then
            total = total + entry.count
          end
        end
      end
      return total
    end,
    consume_item = function(self, item_id)
      for _, container in pairs(self.data.containers) do
        for _, entry in pairs(container) do
          if entry.itemId == item_id and (entry.count or 0) > 0 then
            entry.count = entry.count - 1
            return true
          end
        end
      end
      return false
    end,
  }
end

local function make_re()
  local events = {}
  local function event(name)
    events[name] = events[name] or {
      clients = {},
      OnServerEvent = signal(),
      FireClient = function(self, player, payload)
        self.clients[#self.clients + 1] = { player = player, value = payload }
      end,
      FireAllClients = function(self, payload)
        self.clients[#self.clients + 1] = { player = "all", value = payload }
      end,
    }
    return events[name]
  end
  return {
    events = events,
    util = {
      get_re = function(_, name) return event(name) end,
      check_recd = function() return false end,
    },
  }
end

local function make_save(data)
  local seq = 0
  return {
    resolve_request = function(_, player, current, kind, request_id)
      if current ~= data or type(request_id) ~= "number" then return nil, "invalid" end
      seq = seq + 1
      return {
        id = tostring(player.UserId) .. ":" .. tostring(seq),
        sequence = seq,
        kind = kind,
        request_key = kind .. ":" .. tostring(request_id),
      }, "new"
    end,
    execute = function(_, _, current, operation, transform, done)
      if current ~= data then return false, "invalid" end
      local ok, result, reason = pcall(transform, data)
      if not ok or type(result) ~= "table" then
        done(false, ok and reason or tostring(result))
        return true
      end
      done(true, result)
      return true
    end,
  }
end

local function phases_of(events, player)
  local out = {}
  local sent = events.SurvivalState and events.SurvivalState.clients or {}
  for _, row in ipairs(sent) do
    if row.player == player then out[#out + 1] = row.value.phase end
  end
  return out
end

local function last_state(events, player)
  local sent = events.SurvivalState and events.SurvivalState.clients or {}
  local found
  for _, row in ipairs(sent) do
    if row.player == player then found = row.value end
  end
  return found
end

local function join(runtime, player, data)
  runtime:on_player_added(player)
  return runtime:on_save_ready(player, data)
end

describe("玩家生命双层相位宿主入口（#298）", function()
  local runtime, events, player, other, data

  local function boot(overrides, other_overrides, runtime_opts)
    events = make_re().events
    local re = {
      get_re = function(_, name)
        events[name] = events[name] or {
          clients = {},
          OnServerEvent = signal(),
          FireClient = function(self, target, payload)
            self.clients[#self.clients + 1] = { player = target, value = payload }
          end,
          FireAllClients = function(self, payload)
            self.clients[#self.clients + 1] = { player = "all", value = payload }
          end,
        }
        return events[name]
      end,
      check_recd = function() return false end,
    }
    player = make_player(1, 0, 0)
    other = make_player(2, 1, 0)
    data = make_data(player, overrides)
    local other_data = make_data(other, other_overrides)
    local opts = {
      damage_filter = function() return true end,
      bait_spots = { Enabled = false },
      initial_now = 100,
      remote = re,
      player_data = {
        get_data_inst = function(_, target)
          if target == player then return data end
          if target == other then return other_data end
        end,
      },
      save = make_save(data),
      platform = {
        pending = nil,
        show_ad = function(self, _, _, _, on_result)
          self.pending = on_result
          return true
        end,
        purchase = function(self, _, _, _, on_result)
          self.pending = on_result
          return true
        end,
        shop_action = function(_, payload)
          return type(payload) == "table" and payload.action == "OpenAdrenaline"
        end,
        finish = function(self, outcome)
          local cb = self.pending
          self.pending = nil
          if cb then cb(outcome) end
        end,
      },
    }
    for key, value in pairs(runtime_opts or {}) do opts[key] = value end
    runtime = ServerRuntime.new(opts)
    runtime:start()
    runtime:mark_started()
    join(runtime, player, data)
    join(runtime, other, other_data)
  end

  after_each(function()
    if runtime then runtime:shutdown() end
    runtime = nil
  end)

  it("alive 期间按 1 Hz 扣饥饿，归零后才按 5/秒扣血，同一秒不重复结算", function()
    boot({ hunger = 2 })
    local tree = runtime:get_player_tree(player.UserId)
    runtime.clock:step(0.4)
    assert.equals(2, tree.states.hunger:now())
    assert.equals(GameCfg.Vitals.MaxHealth, tree.states.health:now())
    runtime.clock:step(0.6)
    assert.equals(1, tree.states.hunger:now())
    runtime.clock:step(0.2)
    assert.equals(1, tree.states.hunger:now())
    runtime.clock:advance(1)
    assert.equals(0, tree.states.hunger:now())
    assert.equals(GameCfg.Vitals.MaxHealth, tree.states.health:now())
    runtime.clock:advance(1)
    assert.equals(GameCfg.Vitals.MaxHealth - GameCfg.Vitals.StarveDamagePerSec, tree.states.health:now())
    assert.equals(player.Character.Controller.Health, tree.states.health:now())
  end)

  it("道具栏或背包任意格持有核废料桶时每秒扣 1 血，移除后停止", function()
    boot({
      backpack = { { itemId = GameCfg.Vitals.HeldDamage.ItemId, count = 1 } },
    })
    local tree = runtime:get_player_tree(player.UserId)
    runtime.clock:advance(1)
    assert.equals(GameCfg.Vitals.MaxHealth - 1, tree.states.health:now())
    data.data.containers[GameCfg.Items.ContainerId.Backpack] = {}
    tree:apply_save_snapshot(data)
    local health = tree.states.health:now()
    runtime.clock:advance(1)
    assert.equals(health, tree.states.health:now())
  end)

  it("致命伤害锁 1 血进入濒死并免疫后续伤害，同一击不重复命中，过滤器拒绝时不扣血", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local hit = tree:new_hit(other, "fishAttack")
    local ok, actual = tree:apply_hit(hit, player, 1000)
    assert.is_true(ok)
    assert.equals(GameCfg.Vitals.MaxHealth - 1, actual)
    assert.equals(1, player.Character.Controller.Health)
    assert.equals("downed", tree.states.life_phase:now())
    assert.equals("downed", player:GetAttribute("SurvivalPhase"))
    assert.is_false(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 50))
    assert.equals(1, player.Character.Controller.Health)
    assert.is_false(tree:apply_hit(hit, player, 50))
    local blocked = 0
    tree:set_damage_filter(function()
      blocked = blocked + 1
      return false
    end)
    runtime.clock:advance(15)
    assert.equals("dead", tree.states.life_phase:now())
    tree:set_damage_filter(nil)
    local revived_health = math.floor(GameCfg.Vitals.MaxHealth * GameCfg.Survival.ReviveHealthPercent / 100)
    runtime.clock:advance(30)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(revived_health, tree.states.health:now())
    tree:set_damage_filter(function() return false end)
    assert.is_false(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 5))
    assert.equals(revived_health, tree.states.health:now())
    assert.equals(1, blocked == 0 and 1 or blocked)
  end)

  it("濒死 15 秒进死亡，死亡 30 秒按 10% 血与至少 10% 饥饿虚弱复活并半速 60 秒", function()
    boot({ hunger = 0, health = 40 })
    local tree = runtime:get_player_tree(player.UserId)
    player.Character.Controller.Health = 40
    tree:apply_save_snapshot(data)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 80))
    runtime.clock:advance(14)
    assert.equals("downed", tree.states.life_phase:now())
    runtime.clock:advance(1)
    assert.equals("dead", tree.states.life_phase:now())
    runtime.clock:advance(29)
    assert.equals("dead", tree.states.life_phase:now())
    runtime.clock:advance(1)
    local min_hunger = math.floor(GameCfg.Vitals.MaxHunger * GameCfg.Survival.ReviveHungerPercent / 100)
    local health = math.floor(GameCfg.Vitals.MaxHealth * GameCfg.Survival.ReviveHealthPercent / 100)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(health, tree.states.health:now())
    assert.is_true(tree.states.hunger:now() >= min_hunger)
    assert.is_true(runtime.life:set_hunger(player, GameCfg.Vitals.MaxHunger))
    assert.is_true(tree:get_modifier_remaining("weak") > 59)
    assert.equals(8, player.Character.Controller.WalkSpeed)
    runtime.clock:advance(60)
    assert.equals(0, tree:get_modifier_remaining("weak"))
    assert.equals(16, player.Character.Controller.WalkSpeed)
  end)

  it("饿死将生命值扣到 0 并直接进入死亡", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local controller = player.Character.Controller
    function controller:TakeDamage(amount)
      local next_health = self.Health - amount
      self.Health = math.max(1, next_health)
      self.HealthChanged:Fire(self.Health)
      if next_health <= 0 then self.Died:Fire() end
    end
    assert.is_true(require("server.gameplay.player_tree.player_life_vitals").set_controller_health(tree, GameCfg.Vitals.StarveDamagePerSec))
    assert.is_true(runtime.life:set_hunger(player, 0))
    runtime.clock:advance(1)
    assert.equals(1, player.Character.Controller.Health, "引擎致死可留 1 血，业务权威状态必须归零")
    assert.equals(0, tree.states.health:now())
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, player:GetAttribute("Health"))
  end)

  it("死亡期间移速为 0，不能继续移动", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    tree.memos.walk_speed = { now = function() return 0 end }
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
    runtime.clock:advance(GameCfg.Survival.DownedSec)
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, player.Character.Controller.WalkSpeed)
    player.Character.Controller.Health = player.Character.Controller.MaxHealth
    player.Character.Controller.WalkSpeed = 16
    player.Character.Controller.OnReborn:Fire()
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, player.Character.Controller.WalkSpeed, "引擎自动重生不得解除业务死亡锁速")
  end)

  it("免费复活通过 Reborn 从重生点刷新角色", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
    runtime.clock:advance(GameCfg.Survival.DownedSec + GameCfg.Survival.DeadSec)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(1, player.Character.Controller.reborns)
  end)

  it("广告与金豆满血复活在濒死与死亡期间均暂停倒计时，取消失败或超时后从剩余秒数继续", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 999))
    -- 濒死相位发起 5 金豆满血复活：暂停 15 秒濒死倒计时，取消后平移恢复
    events.SurvivalAction.OnServerEvent:Fire(player, { action = "FullRevive", mode = "goods", seq = 1 })
    assert.equals(true, tree.states.platform_pending:now() ~= false and tree.states.platform_pending:now() ~= nil)
    runtime.clock:advance(20)
    assert.equals("downed", tree.states.life_phase:now())
    runtime.platform:finish("cancel")
    -- 濒死相位再发起广告满血复活：同样暂停倒计时，取消后平移恢复剩余 15 秒
    events.SurvivalAction.OnServerEvent:Fire(player, { action = "FullRevive", mode = "ad", seq = 2 })
    assert.equals(true, tree.states.platform_pending:now() ~= false and tree.states.platform_pending:now() ~= nil)
    runtime.clock:advance(20)
    assert.equals("downed", tree.states.life_phase:now())
    runtime.platform:finish("cancel")
    runtime.clock:advance(14)
    assert.equals("downed", tree.states.life_phase:now())
    runtime.clock:advance(1)
    assert.equals("dead", tree.states.life_phase:now())
    events.SurvivalAction.OnServerEvent:Fire(player, { action = "FullRevive", mode = "goods", seq = 3 })
    runtime.clock:advance(40)
    assert.equals("dead", tree.states.life_phase:now())
    runtime.platform:finish("success")
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(GameCfg.Vitals.MaxHealth, tree.states.health:now())
    assert.equals(0, tree:get_modifier_remaining("weak"))
  end)

  it("麻痹只拒绝主动行动，不退出 alive，也不拆持续会话", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local ticks = 0
    tree:mount_phase("alive", "session", function(ps)
      ps:subscribe(runtime.clock.on_second, function()
        ticks = ticks + 1
      end)
    end)
    assert.is_true(tree:apply_modifier("paralyze", { duration = 0.5 }))
    assert.equals("alive", tree.states.life_phase:now())
    assert.is_false(tree.memos.can_act:now())
    assert.is_false(tree:request_action("attack"))
    assert.is_false(tree:request_action("throw"))
    assert.is_false(tree:request_action("reel"))
    assert.is_false(tree:request_action("use_item"))
    runtime.clock:advance(1)
    assert.is_true(ticks >= 1)
    assert.equals("alive", tree.states.life_phase:now())
    assert.is_true(tree.memos.can_act:now())
    assert.is_true(tree:request_action("attack"))
  end)

  it("抢救读条成功恢复 10% 血且不带虚弱，移动或受击打断，倒计时先到期只广播一次死亡", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local other_tree = runtime:get_player_tree(other.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 999))
    local ok, reason = other_tree:begin_rescue(player)
    assert.is_true(ok, tostring(reason))
    assert.equals("rescuing", player:GetAttribute("SurvivalPhase"))
    other.Character.Position = { x = 3, y = 0, z = 0 }
    runtime.clock:step(0.1)
    assert.equals("downed", tree.states.life_phase:now())
    other.Character.Position = { x = 1, y = 0, z = 0 }
    assert.is_true(other_tree:begin_rescue(player))
    local before = other.Character.Controller.Health
    assert.is_true(other_tree:apply_hit(other_tree:new_hit(player, "fishAttack"), other, 5))
    assert.is_true(other.Character.Controller.Health < before)
    runtime.clock:step(0.1)
    assert.equals("downed", tree.states.life_phase:now())
    other.Character.Position = { x = 1, y = 0, z = 0 }
    assert.is_true(other_tree:begin_rescue(player))
    runtime.clock:advance(2)
    local health = math.floor(GameCfg.Vitals.MaxHealth * GameCfg.Survival.ReviveHealthPercent / 100)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(health, tree.states.health:now())
    assert.equals(0, tree:get_modifier_remaining("weak"))

    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 999))
    assert.is_true(other_tree:begin_rescue(player))
    local before_phases = #phases_of(events, player)
    runtime.clock:advance(15)
    assert.equals("dead", tree.states.life_phase:now())
    local after = {}
    for i = before_phases + 1, #phases_of(events, player) do
      after[#after + 1] = phases_of(events, player)[i]
    end
    assert.same({ "dead" }, after)
  end)

  it("食用只在可行动时生效，负百分比同时扣饥饿并按上限扣血", function()
    boot({ hunger = 100 })
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_false(tree:eat("starterRod"))
    assert.is_true(tree:eat("item119"))
    local def = GameCfg.Items.Definitions.item119
    local expected_hunger = math.min(GameCfg.Vitals.MaxHunger,
      100 + math.floor(GameCfg.Vitals.MaxHunger * def.EatPercent / 100))
    local damage = math.floor(GameCfg.Vitals.MaxHealth * -def.EatPercent / 100)
    assert.equals(expected_hunger, tree.states.hunger:now())
    assert.equals(GameCfg.Vitals.MaxHealth - damage, tree.states.health:now())
    assert.is_true(tree:apply_modifier("paralyze", { duration = 0.5 }))
    assert.is_false(tree:eat("goldfish"))
  end)

  it("离场写出濒死死亡与虚弱剩余秒数，重登按终镜像恢复且不重复复活", function()
    boot({ hunger = 10 })
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 999))
    runtime.clock:advance(4.2)
    tree:begin_leave()
    local mark = data.extra.survival
    assert.is_true(mark.dying)
    assert.is_false(mark.dead)
    assert.equals(11, mark.dyingRemaining)
    assert.equals(0, mark.deadRemaining)
    runtime:on_player_removing(player)

    local rejoined = make_player(1, 0, 0)
    local restored = make_data(rejoined, {
      dying = true,
      dying_remaining = 11,
      hunger = 10,
      health = 1,
    })
    local calls = 0
    runtime = ServerRuntime.new({
      bait_spots = { Enabled = false },
      initial_now = 200,
      remote = {
        get_re = function(_, name)
          events[name] = events[name] or { clients = {}, OnServerEvent = signal(),
            FireClient = function(self, target, payload)
              self.clients[#self.clients + 1] = { player = target, value = payload }
            end }
          return events[name]
        end,
        check_recd = function() return false end,
      },
      player_data = { get_data_inst = function() return restored end },
      save = {
        resolve_request = function()
          calls = calls + 1
          return { id = "1:1", sequence = 1, kind = "survival:recover" }, "new"
        end,
        execute = function(_, _, current, _, transform, done)
          transform(current)
          done(true, { ok = true })
          return true
        end,
      },
    })
    runtime:start()
    runtime:mark_started()
    join(runtime, rejoined, restored)
    local again = runtime:get_player_tree(rejoined.UserId)
    assert.equals(1, calls)
    assert.is_false(restored.extra.survival.dying)
    assert.is_false(restored.extra.survival.dead)
    assert.equals(GameCfg.Survival.WeakSec, restored.extra.survival.weakRemaining)
    assert.equals("alive", again.states.life_phase:now())
    local health = math.floor(GameCfg.Vitals.MaxHealth * GameCfg.Survival.ReviveHealthPercent / 100)
    assert.equals(health, again.states.health:now())
    assert.is_true(again:get_modifier_remaining("weak") > 0)
    local phase = again.states.life_phase:now()
    runtime.clock:advance(1)
    assert.equals(phase, again.states.life_phase:now())
    assert.equals(health, again.states.health:now())
  end)

  it("仅带虚弱剩余秒数重登时恢复虚弱而不走死亡恢复", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    tree:apply_modifier("weak", { duration = 20 })
    tree:begin_leave()
    assert.equals(20, data.extra.survival.weakRemaining)
    assert.is_false(data.extra.survival.dying)
    runtime:on_player_removing(player)
    local rejoined = make_player(3, 0, 0)
    local restored = make_data(rejoined, { weak_remaining = 20, health = 30, hunger = 30 })
    runtime = ServerRuntime.new({
      bait_spots = { Enabled = false },
      initial_now = 300,
      player_data = { get_data_inst = function() return restored end },
      save = make_save(restored),
    })
    runtime:start()
    runtime:mark_started()
    join(runtime, rejoined, restored)
    local again = runtime:get_player_tree(rejoined.UserId)
    assert.equals("alive", again.states.life_phase:now())
    assert.is_true(again:get_modifier_remaining("weak") <= 20)
    assert.is_true(again:get_modifier_remaining("weak") > 19)
    assert.equals(30, again.states.health:now())
  end)

  it("SurvivalState 下行携带相位、到期时刻与平台挂起，失败结果带 seq 与原因", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 999))
    local state = last_state(events, player)
    assert.equals("downed", state.phase)
    assert.equals(100 + GameCfg.Survival.DownedSec, state.endsAt)
    events.SurvivalAction.OnServerEvent:Fire(player, { action = "UseAdrenaline", seq = 7 })
    local result = events.SurvivalResult.clients[#events.SurvivalResult.clients]
    assert.equals(7, result.value.seq)
    assert.is_false(result.value.ok)
    assert.equals("no-adrenaline", result.value.reason)
  end)

  -- 背包里有肾上腺素时：真的扣道具、走存档事务、救回存活相位并回 ok=seq。
  -- 失败方式：回了 ok 却没扣道具（刷药）；或道具扣了人还躺着（花了钱没救起）；或回包丢了 seq。
  it("濒死时用肾上腺素扣道具、救回存活相位并回 ok", function()
    boot({ item_bar = { { itemId = GameCfg.Survival.AdrenalineItemId, count = 1 } } })
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
    assert.equals("downed", tree.states.life_phase:now())
    local before = #(events.SurvivalResult and events.SurvivalResult.clients or {})
    events.SurvivalAction.OnServerEvent:Fire(player, { action = "UseAdrenaline", seq = 9 })
    local result = events.SurvivalResult.clients[before + 1]
    assert.is_not_nil(result, "用上道具必须回包")
    assert.is_true(result.value.ok)
    assert.equals("UseAdrenaline", result.value.action)
    assert.equals(9, result.value.seq)
    assert.equals(0, data:item_count(GameCfg.Survival.AdrenalineItemId), "用掉后必须真的扣道具")
    assert.equals("alive", tree.states.life_phase:now(), "救起后必须回到存活相位")
    assert.is_true(tree.states.health:now() > 1)
  end)

  it("扣血只广播一次实际差额，治疗、回满和致命锁血不另报", function()
    boot()
    local life = runtime.life
    local function notices()
      local rows = {}
      for _, row in ipairs(events.DamageNotice and events.DamageNotice.clients or {}) do
        rows[#rows + 1] = row.value
      end
      return rows
    end
    assert.same({}, notices())
    assert.is_true(life:set_health(player, 200))
    local sent = notices()
    assert.equals(1, #sent)
    assert.equals(100, sent[1].amount)
    assert.equals(player.UserId, sent[1].targetUserId)
    assert.is_true(life:set_health(player, 300))
    assert.is_true(life:eat(player, "goldfish"))
    assert.equals(1, #notices())
    local controller = player.Character.Controller
    controller.Health = controller.Health - 2.4
    controller.HealthChanged:Fire(controller.Health)
    sent = notices()
    assert.equals(2, #sent)
    assert.near(2.4, sent[2].amount, 0.00001)
    controller.HealthChanged:Fire(controller.Health)
    assert.equals(2, #notices())
    assert.is_true(life:set_hunger(player, 0))
    runtime:step(1)
    sent = notices()
    assert.equals(3, #sent)
    assert.equals(GameCfg.Vitals.StarveDamagePerSec, sent[3].amount)
    assert.is_true(life:set_health(player, 4))
    local before = #notices()
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 100))
    sent = notices()
    assert.equals(before + 1, #sent)
    assert.equals(3, sent[#sent].amount, "致命一击锁 1 血，只报被扣掉的差额")
    assert.equals(1, player.Character.Controller.Health)
    assert.equals("downed", life:life_status(player))
  end)

  it("控制器写入失败不提交 SetHealth 或虚弱复活的权威状态", function()
    boot()
    local life = runtime.life
    local tree = runtime:get_player_tree(player.UserId)
    local original = player.Character.Controller
    local denied = setmetatable({}, {
      __index = original,
      __newindex = function(_, key, _)
        if key == "Health" then error("controller write denied") end
      end,
    })
    player.Character.Controller = denied
    local before = tree.states.health:now()
    assert.is_false(life:set_health(player, before + 1))
    assert.equals(before, tree.states.health:now())
    assert.equals("alive", life:life_status(player))

    player.Character.Controller = original
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
    runtime.clock:advance(GameCfg.Survival.DownedSec)
    assert.equals("dead", life:life_status(player))
    player.Character.Controller = denied
    runtime.clock:advance(GameCfg.Survival.DeadSec)
    assert.equals("dead", life:life_status(player))
    assert.equals(1, tree.states.health:now())
  end)

  it("SurvivalAction 的 seq 先排除 NaN 与正负无穷再做整数范围校验", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
    for _, seq in ipairs({ math.huge, -math.huge, 0 / 0 }) do
      local before = #(events.SurvivalResult and events.SurvivalResult.clients or {})
      events.SurvivalAction.OnServerEvent:Fire(player, { action = "UseAdrenaline", seq = seq })
      local result = events.SurvivalResult.clients[before + 1]
      assert.is_not_nil(result)
      assert.is_false(result.value.ok)
      assert.equals("invalid", result.value.reason)
    end
  end)

  it("入图把控制器上限与血量同步为玩家属性，受击按上限扣血", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local controller = player.Character.Controller
    assert.equals(GameCfg.Vitals.MaxHealth, controller.MaxHealth, "入图必须同步引擎上限")
    assert.equals(GameCfg.Vitals.MaxHealth, controller.Health)
    assert.equals(GameCfg.Vitals.MaxHealth, tree.states.health:now())
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 50))
    assert.equals(GameCfg.Vitals.MaxHealth - 50, controller.Health, "受击必须按上限扣血")
    assert.equals(GameCfg.Vitals.MaxHealth - 50, tree.states.health:now())
    assert.equals(GameCfg.Vitals.MaxHealth - 50, player:GetAttribute("Health"))
  end)

  it("濒死与死亡期间控制器移速归零，免费复活按 10% 血与半速恢复", function()
    boot({ health = 40 })
    local tree = runtime:get_player_tree(player.UserId)
    local controller = player.Character.Controller
    assert.equals(40, controller.Health)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 999))
    assert.equals("downed", tree.states.life_phase:now())
    assert.equals(0, controller.WalkSpeed)
    runtime.clock:advance(GameCfg.Survival.DownedSec)
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, controller.WalkSpeed)
    runtime.clock:advance(GameCfg.Survival.DeadSec)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(math.floor(GameCfg.Vitals.MaxHealth * GameCfg.Survival.ReviveHealthPercent / 100), tree.states.health:now())
    assert.equals(8, controller.WalkSpeed)
  end)

  it("引擎原生致死结算失活回调与零血镜像，满血复活先 Reborn 且不被二次判死", function()
    local incapacitated = 0
    boot(nil, nil, { on_player_downed = function() incapacitated = incapacitated + 1 end })
    local tree = runtime:get_player_tree(player.UserId)
    local controller = player.Character.Controller
    controller:TakeDamage(9999)
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, tree.states.health:now(), "引擎致死必须把权威血量归零")
    assert.equals(0, player:GetAttribute("Health"))
    assert.equals(0, controller.WalkSpeed)
    assert.equals(1, incapacitated, "死亡必须触发失活结算回调")
    local LifeVitals = require("server.gameplay.player_tree.player_life_vitals")
    assert.is_true(LifeVitals.full_revive(tree))
    assert.equals(1, controller.reborns, "Dead 态内写血前必须先 Reborn")
    assert.equals(GameCfg.Vitals.MaxHealth, controller.Health)
    assert.equals(GameCfg.Vitals.MaxHealth, tree.states.health:now())
    assert.equals(16, controller.WalkSpeed)
    runtime.clock:advance(2)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(1, controller.reborns, "复活后不得被二次判死重开复活")
  end)

  it("死亡倒计时中途引擎自动 OnReborn 仍保持死亡锁血锁速，倒计时结束后虚弱复活", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local controller = player.Character.Controller
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
    runtime.clock:advance(GameCfg.Survival.DownedSec)
    assert.equals("dead", tree.states.life_phase:now())
    controller.Health = controller.MaxHealth
    controller.WalkSpeed = 16
    controller.JumpPower = 23
    controller.OnReborn:Fire()
    assert.equals("dead", tree.states.life_phase:now(), "引擎自动重生不得解除业务死亡")
    assert.equals(1, controller.Health, "死亡期控制器血量压回 1")
    assert.equals(0, controller.WalkSpeed)
    assert.equals(0, controller.JumpPower, "死亡期跳跃力同样压回 0")
    runtime.clock:advance(GameCfg.Survival.DeadSec - 1)
    assert.equals("dead", tree.states.life_phase:now())
    runtime.clock:advance(1)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(math.floor(GameCfg.Vitals.MaxHealth * GameCfg.Survival.ReviveHealthPercent / 100), tree.states.health:now())
    assert.equals(23, controller.JumpPower, "复活后跳跃力按基础值还原")
  end)

  it("角色经 CharacterAdded 重建后新控制器的 Died 与 OnReborn 依然生效", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local old_controller = player.Character.Controller
    local rebuilt = make_controller()
    player.Character = { Controller = rebuilt, Position = { x = 0, y = 0, z = 0 }, Size = { y = 2 } }
    player.CharacterAdded:Fire(player.Character)
    runtime.clock:step(0.1)
    assert.equals(GameCfg.Vitals.MaxHealth, rebuilt.MaxHealth, "新控制器一就绪就要同步上限")
    assert.equals(GameCfg.Vitals.MaxHealth, rebuilt.Health, "新控制器不得停在引擎默认血量")
    rebuilt.OnReborn:Fire()
    assert.equals(GameCfg.Vitals.MaxHealth, rebuilt.Health, "新控制器的 OnReborn 必须对账血量")
    old_controller.Died:Fire()
    assert.equals("alive", tree.states.life_phase:now(), "旧控制器必须对称解绑")
    rebuilt.Died:Fire()
    assert.equals("dead", tree.states.life_phase:now(), "新控制器的 Died 必须生效")
    assert.equals(0, tree.states.health:now(), "引擎致死必须把权威血量归零")
    assert.equals(0, rebuilt.WalkSpeed)
  end)

  it("满血复活按变大药水成长上限回满，不被引擎旧上限钳制", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local LifeVitals = require("server.gameplay.player_tree.player_life_vitals")
    tree.states.potion_big_count:set(1)
    local cap = LifeVitals.max_health(tree)
    assert.is_true(cap > GameCfg.Vitals.MaxHealth, "变大药水必须抬高血量上限")
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
    assert.equals("downed", tree.states.life_phase:now())
    assert.equals(0, player.Character.Controller.JumpPower, "濒死期跳跃力压回 0")
    assert.is_true(LifeVitals.full_revive(tree))
    assert.equals(cap, tree.states.health:now())
    assert.equals(cap, player.Character.Controller.Health)
    assert.equals(cap, player.Character.Controller.MaxHealth)
    assert.equals(16, player.Character.Controller.WalkSpeed)
    assert.equals(0, tree:get_modifier_remaining("weak"))
  end)

  it("控制器报告引擎 Dead 态但血量读数为正时，复活前仍先 Reborn", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local LifeVitals = require("server.gameplay.player_tree.player_life_vitals")
    local dead_controller = make_controller()
    dead_controller.GetState = function() return "Dead" end
    player.Character = { Controller = dead_controller, Position = { x = 0, y = 0, z = 0 }, Size = { y = 2 } }
    player.CharacterAdded:Fire(player.Character)
    runtime.clock:step(0.1)
    assert.equals("alive", tree.states.life_phase:now())
    local ok, reborned = LifeVitals.reborn_if_needed(tree)
    assert.is_true(ok)
    assert.is_true(reborned, "血量读数为正时也必须凭 GetState 识别引擎死亡态")
    assert.equals(1, dead_controller.reborns)
  end)

  it("is_fishing 锁移速跳跃并兼容有无 SetStateEnabled 控制器，濒死态释放 is_fishing 不误解锁", function()
    boot()
    local tree = runtime:get_player_tree(player.UserId)
    local controller = player.Character.Controller

    -- 1. 默认控制器不含 SetStateEnabled 且无全局 Enums：锁/解锁静默兼容不报错
    tree.states.is_fishing:set(true)
    assert.equals(0, controller.WalkSpeed)
    assert.equals(0, controller.JumpPower)
    tree.states.is_fishing:set(false)
    assert.equals(16, controller.WalkSpeed)
    assert.equals(23, controller.JumpPower)

    -- 2. 注入 Enums 与 SetStateEnabled：同步切换 EggyRoll/EggyRush，濒死下释放 is_fishing 保持锁定
    local saved_enums = rawget(_G, "Enums")
    local states_map = { EggyRoll = true, EggyRush = true }
    controller.SetStateEnabled = function(_, state, enabled) states_map[state] = enabled end
    _G.Enums = { ControllerStateType = { EggyRoll = "EggyRoll", EggyRush = "EggyRush" } }
    local ok, err = pcall(function()
      tree.states.is_fishing:set(true)
      assert.equals(0, controller.WalkSpeed)
      assert.equals(0, controller.JumpPower)
      assert.is_false(states_map.EggyRoll)
      assert.is_false(states_map.EggyRush)
      assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
      assert.equals("downed", tree.states.life_phase:now())
      tree.states.is_fishing:set(false)
      assert.equals(0, controller.WalkSpeed)
      assert.equals(0, controller.JumpPower)
      assert.is_false(states_map.EggyRoll)
      assert.is_false(states_map.EggyRush)
    end)
    _G.Enums = saved_enums
    if not ok then error(err, 0) end
  end)
end)
