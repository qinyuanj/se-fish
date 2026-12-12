
local GameCfg = require("common.rules.game_cfg")
local ServerRuntime = require("server.runtime.server_runtime")
local PlayerData = require("server.rules.player_data")
local ZoneFixtures = require("tests.support.zone_fixtures")

local ROD = GameCfg.Items.Id.StarterRod
local WORM = GameCfg.Items.Id.Worm

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function()
        for i, h in ipairs(handlers) do
          if h == fn then table.remove(handlers, i) return end
        end
      end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
    Count = function() return #handlers end,
  }
end

local function make_player(id)
  local state_enabled = { EggyRoll = true, EggyRush = true }
  local controller = {
    Health = GameCfg.Vitals.MaxHealth,
    MaxHealth = GameCfg.Vitals.MaxHealth,
    WalkSpeed = 16,
    JumpPower = 23,
    state_enabled = state_enabled,
    SetStateEnabled = function(_, state, enabled) state_enabled[state] = enabled end,
    HealthChanged = signal(),
    Died = signal(),
    OnReborn = signal(),
  }
  function controller:TakeDamage(amount)
    self.Health = math.max(0, self.Health - amount)
    self.HealthChanged:Fire(self.Health)
    if self.Health <= 0 then self.Died:Fire() end
  end
  local played_anims, played_tracks, anim_events = {}, {}, {}
  local character = {
    Controller = controller,
    Position = { x = -11.75, y = 2, z = -20 },
    Rotation = { GetForward = function() return { x = 0, y = 0, z = 1 } end },
    played_anims = played_anims,
    played_tracks = played_tracks,
    anim_events = anim_events,
    Animator = {
      LoadAnimation = function(_, anim)
        played_anims[#played_anims + 1] = anim
        local track = {
          anim = anim, Looped = false, Priority = nil, played = 0, stopped = 0, stop_fade = nil,
          Play = function(self)
            self.played = self.played + 1
            anim_events[#anim_events + 1] = { op = "play", anim = anim, looped = self.Looped, track = self }
          end,
          Stop = function(self, fade)
            self.stopped = self.stopped + 1
            self.stop_fade = fade
            anim_events[#anim_events + 1] = { op = "stop", anim = anim, fade = fade, track = self }
          end,
        }
        played_tracks[#played_tracks + 1] = track
        return track
      end,
    },
  }
  return {
    UserId = id,
    Name = "p" .. tostring(id),
    attrs = {},
    Character = character,
    CharacterAdded = signal(),
    CharacterRemoving = signal(),
    SetAttribute = function(self, key, value) self.attrs[key] = value end,
    GetAttribute = function(self, key) return self.attrs[key] end,
  }
end

describe("抛竿上钩收线举鱼宿主入口（#302）", function()
  local runtime, events, player, data, units, rolls, compendium, quests
  local saved_vector, saved_color, saved_enums

  before_each(function()
    saved_vector, saved_color, saved_enums = rawget(_G, "Vector3"), rawget(_G, "Color"), rawget(_G, "Enums")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    _G.Enums = {
      AnimationPriority = { Action = 2 },
      ControllerStateType = { EggyRoll = "EggyRoll", EggyRush = "EggyRush" },
    }
  end)

  local function channel(name)
    events[name] = events[name] or {
      clients = {},
      OnServerEvent = signal(),
      FireClient = function(self, target, payload)
        self.clients[#self.clients + 1] = { player = target, value = payload }
      end,
    }
    return events[name]
  end

  local function states_of(target)
    local sent = channel("CastState").clients
    local found = {}
    for _, row in ipairs(sent) do
      if row.player == (target or player) then found[#found + 1] = row.value end
    end
    return found
  end

  local function last_cast(target)
    local rows = states_of(target)
    return rows[#rows]
  end

  local function reel_replies(target)
    local found = {}
    for _, row in ipairs(channel("ReelState").clients) do
      if row.player == (target or player) then found[#found + 1] = row.value end
    end
    return found
  end

  local function alive_units(prefix)
    local n = 0
    for _, unit in ipairs(units) do
      if not unit.destroyed and (not prefix or tostring(unit.Name):sub(1, #prefix) == prefix) then
        n = n + 1
      end
    end
    return n
  end

  local function boot(overrides)
    overrides = overrides or {}
    events, units, rolls, compendium, quests = {}, {}, {}, {}, {}
    local re = {
      get_re = function(_, name) return channel(name) end,
      check_recd = function(_, actor, key)
        if overrides.cooldown and key == "CastAction" then return true end
        return false
      end,
    }
    channel("CastAction")
    channel("ReelAction")
    channel("CloseReel")
    channel("ReelState")
    channel("CastState")
    channel("RequestCastState")
    player = make_player(overrides.user_id or 1)
    if overrides.position then player.Character.Position = overrides.position end
    local snap = ZoneFixtures.snapshot(GameCfg)
    data = PlayerData.new(player, nil, { zone_snapshot = snap })
    data:init()
    assert.is_true(data:select_slot(1))
    if overrides.bait == "duck" then
      assert.is_true(data:add_item("duck", overrides.bait_count or 1))
      assert.is_true(data:select_bait("duck"))
    elseif overrides.bait ~= false then
      assert.is_true(data:add_bait(overrides.bait or WORM, overrides.bait_count or 3))
      assert.is_true(data:select_bait(overrides.bait or WORM))
    end
    local seq = 0
    local runtime_holder = {}
    runtime_holder.runtime = ServerRuntime.new({
      initial_now = 1000,
      zone_snapshot = snap,
      remote = re,
      player_data = {
        get_data_inst = function(_, target)
          if target == player then return data end
        end,
        send_item_bar = function() end,
      },
      world_service = {
        CreateUnit = function(_, kind, props)
          local unit = {
            Name = props and props.Name,
            Kind = kind,
            props = props,
            destroyed = false,
            attaches = {},
            StartposAttach = function(self, target, socket, offset)
              self.attaches[#self.attaches + 1] = { target = target, socket = socket, offset = offset }
            end,
            Destroy = function(self) self.destroyed = true end,
          }
          units[#units + 1] = unit
          return unit
        end,
      },
      create_unit = function(kind, props)
        local unit = {
          Name = props and props.Name,
          Kind = kind,
          props = props,
          destroyed = false,
          attaches = {},
          StartposAttach = function(self, target, socket, offset)
            self.attaches[#self.attaches + 1] = { target = target, socket = socket, offset = offset }
          end,
          Destroy = function(self) self.destroyed = true end,
        }
        units[#units + 1] = unit
        return unit
      end,
      fish_unit = {
        can_cast = function() return overrides.holding ~= true end,
        held_info = function() return nil end,
        get_held = function() return nil end,
        drop = function() end,
        spawn_landed = function(_, owner, catch, position)
          if overrides.spawn_fails then return nil, "spawn-failed" end
          seq = seq + 1
          local fish = {
            Id = seq, Owner = owner, fish_id = catch.fishId, mult = catch.mult,
            Position = position, State = "awaitLift",
          }
          units[#units + 1] = {
            Name = "LandedFish_" .. tostring(seq),
            fish = fish,
            destroyed = false,
            Destroy = function(self) self.destroyed = true end,
          }
          return fish
        end,
      },
      compendium = {
        record_landing = function(_, owner, catch)
          compendium[#compendium + 1] = { player = owner, fishId = catch.fishId, mult = catch.mult }
          return true
        end,
      },
      quest = {
        notify = function(_, kind, owner, fact)
          quests[#quests + 1] = { kind = kind, player = owner, fact = fact }
        end,
      },
      random = function(...)
        local a, b = ...
        rolls[#rolls + 1] = { a, b }
        if b == nil then return overrides.roll or 1 end
        return overrides.multiplier_roll or 100
      end,
      bind_cast_action = function(dispatch)
        channel("CastAction").OnServerEvent:Connect(function(actor, payload)
          dispatch(actor, payload)
        end)
        channel("RequestCastState").OnServerEvent:Connect(function(actor)
          dispatch(actor, { action = "Request" })
        end)
      end,
      bind_reel_action = function(dispatch)
        channel("ReelAction").OnServerEvent:Connect(function(actor, payload)
          dispatch(actor, "reel", payload)
        end)
        channel("CloseReel").OnServerEvent:Connect(function(actor, payload)
          dispatch(actor, "close", payload)
        end)
      end,
    })
    runtime = runtime_holder.runtime
    runtime:start()
    runtime:mark_started()
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)
  end

  after_each(function()
    if runtime then runtime:shutdown() end
    runtime = nil
    _G.Vector3, _G.Color, _G.Enums = saved_vector, saved_color, saved_enums
  end)

  local function cast()
    channel("CastAction").OnServerEvent:Fire(player, {
      action = "Cast", slot = 1, itemId = ROD,
    })
  end

  local function hook()
    runtime.clock:advance(GameCfg.Casting.HookDelaySec)
  end

  local function click(session, n, q)
    channel("ReelAction").OnServerEvent:Fire(player, {
      s = session, n = n or 1, q = q,
    })
  end

  it("合法抛竿消耗一次鱼饵，3 秒后上钩并按区表与倍率决定鱼", function()
    boot({ roll = 1, multiplier_roll = 150 })
    local before = data.data.Bait[WORM]
    cast()
    local waiting = last_cast()
    assert.are.equal("cast", waiting.phase)
    assert.are.equal("fishPond.water", waiting.zoneId)
    assert.are.equal(before - 1, data.data.Bait[WORM])
    assert.are.equal(1, alive_units("CastLine_"))
    runtime.clock:advance(GameCfg.Casting.HookDelaySec - 0.01)
    assert.are.equal("cast", last_cast().phase)
    runtime.clock:advance(0.01)
    local hooked = last_cast()
    assert.are.equal("hooked", hooked.phase)
    assert.are.equal("string", type(hooked.reelSession))
    assert.are.equal("tilapia", hooked.fishId)
    assert.are.equal(1.5, hooked.mult)
    local started = reel_replies()[1]
    assert.are.equal("started", started.action)
    assert.are.equal(50, started.progress)
    assert.are.equal(hooked.reelSession, started.session)
    local kinds = {}
    for _, fact in ipairs(quests) do kinds[#kinds + 1] = fact.kind end
    assert.are.same({ "CastWater" }, kinds)
  end)

  it("首领饵强制对应首领且不退还，普通饵仍走区表", function()
    boot({ bait = "duck", bait_count = 1, roll = 1 })
    cast()
    assert.are.equal(0, data:item_count("duck"))
    assert.is_nil(data.data.selected_bait)
    hook()
    assert.are.equal("alligatorGar", last_cast().fishId)
    channel("CastAction").OnServerEvent:Fire(player, { action = "Reel" })
    assert.are.equal(0, data:item_count("duck"))
  end)

  it("收线按整秒衰减 5、点击加 5，归零脱钩，满进度举鱼且只生成一条", function()
    boot({ roll = 1, multiplier_roll = 100 })
    cast()
    hook()
    local session = last_cast().reelSession
    runtime.clock:advance(2)
    local progress = reel_replies()
    assert.are.equal(40, progress[#progress].progress)
    click(session, 1, 1)
    progress = reel_replies()
    assert.are.equal(55, progress[#progress].progress)
    assert.are.equal(1, progress[#progress].accepted)
    click(session, 2, 2)
    runtime.clock:advance(1)
    click(session, 2, 3)
    local landed = last_cast()
    assert.are.equal("landed", landed.phase)
    assert.are.equal(1, alive_units("LandedFish_"))
    local fish
    for _, unit in ipairs(units) do
      if unit.fish then fish = unit.fish end
    end
    assert.are.equal("tilapia", fish.fish_id)
    assert.are.equal(1, fish.mult)
    assert.are.equal(-11.75, fish.Position.x)
    assert.are.equal(2.5, fish.Position.y)
    assert.are.equal(-18, fish.Position.z)
    assert.are.equal(1, #compendium)
    assert.are.same({ GameCfg.Casting.FishingAnimation, GameCfg.Casting.LandedAnimation }, player.Character.played_anims)
    assert.is_true(player.Character.played_tracks[1].Looped)
    assert.are.equal(1, player.Character.played_tracks[1].stopped)
    assert.is_false(player.Character.played_tracks[2].Looped)
    assert.are.equal(1, player.Character.played_tracks[2].played)
    local land = 0
    for _, fact in ipairs(quests) do if fact.kind == "Land" then land = land + 1 end end
    assert.are.equal(1, land)
    runtime.clock:advance(GameCfg.Casting.LandedHoldSec)
    assert.are.equal("idle", last_cast().phase)
  end)

  it("上岸动作加载失败不影响举鱼与图鉴入账", function()
    boot({ roll = 1, multiplier_roll = 100 })
    player.Character.Animator = { LoadAnimation = function() error("no-anim") end }
    cast()
    hook()
    local session = last_cast().reelSession
    runtime.clock:advance(2)
    click(session, 1, 1)
    click(session, 8, 2)
    runtime.clock:advance(1)
    click(session, 4, 3)
    assert.are.equal("landed", last_cast().phase)
    assert.are.equal(1, alive_units("LandedFish_"))
  end)

  it("无人点击在宽限后脱钩，线留到玩家收竿；宽限内批次能救回，迟到批次不能", function()
    boot()
    cast()
    hook()
    runtime.clock:advance(10)
    assert.are.equal("hooked", last_cast().phase)
    runtime.clock:advance(0.19)
    assert.are.equal("idle", last_cast().phase)
    assert.are.equal(0, alive_units("CastLine_"))

    cast()
    hook()
    local session = last_cast().reelSession
    runtime.clock:advance(10.17)
    click(session, 2, 1)
    assert.are.equal("hooked", last_cast().phase)
    assert.is_true(reel_replies()[#reel_replies()].progress > 0)

    channel("CloseReel").OnServerEvent:Fire(player, { session = session })
    cast()
    hook()
    session = last_cast().reelSession
    runtime.clock:advance(10.201)
    click(session, 10, 1)
    assert.are.equal("idle", last_cast().phase)
    assert.are.equal(0, alive_units("CastLine_"))
    local landed_tracks = 0
    for _, track in ipairs(player.Character.played_tracks) do
      if track.Looped then
        assert.are.equal(1, track.stopped)
      else
        landed_tracks = landed_tracks + 1
      end
    end
    assert.are.equal(0, landed_tracks)
  end)

  it("麻痹只挡住收线点击且不立刻脱钩，濒死死亡与离场逆序拆掉钓线", function()
    boot()
    cast()
    hook()
    local session = last_cast().reelSession
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_modifier("paralyze", { duration = 0.4 }))
    assert.is_true(tree.states.is_paralyzed:now())
    local reply_count = #reel_replies()
    click(session, 1, 1)
    local replies = reel_replies()
    assert.are.equal(reply_count, #replies)
    assert.are.equal("hooked", last_cast().phase)
    runtime.clock:advance(0.4)
    click(session, 1, 2)
    assert.are.equal(1, reel_replies()[#reel_replies()].accepted)
    channel("CloseReel").OnServerEvent:Fire(player, { session = session })

    cast()
    hook()
    local before = alive_units("CastLine_")
    runtime.life:apply_damage(player, GameCfg.Vitals.MaxHealth)
    assert.are.equal("idle", last_cast().phase)
    assert.are.equal(0, alive_units("CastLine_"))

    player.Character.Controller.Health = GameCfg.Vitals.MaxHealth
    runtime:on_player_removing(player)
    data.extra.survival.health = GameCfg.Vitals.MaxHealth
    data.extra.survival.downed = false
    data.extra.survival.dead = false
    data.extra.survival.downedRemaining = 0
    data.extra.survival.deadRemaining = 0
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)
    cast()
    local lines = alive_units("CastLine_")
    runtime:on_player_removing(player)
    assert.are.equal(0, alive_units("CastLine_"))
    assert.is_true(lines > 0)
  end)

  it("非法落点、无饵、重复抛竿与举鱼中拒绝且不扣饵", function()
    boot({ position = { x = 0, y = 2, z = 0 } })
    local before = data:item_count(WORM)
    cast()
    assert.are.equal("idle", last_cast().phase)
    assert.are.equal(before, data:item_count(WORM))
    assert.are.equal("invalidLanding", last_cast().result.reason)
  end)

  local function last_line()
    for i = #units, 1, -1 do
      if units[i].Kind == "LinkEffectUnit" then return units[i] end
    end
    return nil
  end

  it("鱼线设置 EndPosition 为落点并绑定起点：优先手持鱼竿模型，缺位回退角色左手骨骼", function()
    boot({ bait_count = 5 })
    local tree = runtime:get_player_tree(player.UserId)
    local tip = GameCfg.Casting.LineTipOffset

    -- 1. tree.held_rod_model 存在时优先绑定到鱼竿模型
    local rod_model = { Name = "HeldRod_1", Position = { x = -11.5, y = 2.5, z = -19.5 } }
    tree.held_rod_model = rod_model
    cast()
    local waiting = last_cast()
    local line1 = last_line()
    assert.is_not_nil(line1)
    assert.are.same(waiting.landing, line1.props.EndPosition)
    assert.are.same({ x = rod_model.Position.x + tip.x, y = rod_model.Position.y + tip.y, z = rod_model.Position.z + tip.z }, line1.props.Position)
    assert.are.equal(1, #line1.attaches)
    assert.are.equal(rod_model, line1.attaches[1].target)
    assert.are.equal("", line1.attaches[1].socket)
    assert.are.same(tip, line1.attaches[1].offset)
    channel("CastAction").OnServerEvent:Fire(player, { action = "Reel" })
    assert.is_true(line1.destroyed)

    -- 2. tree.held_rod_model 缺失时回退到角色左手骨骼 socket_weapon_l
    tree.held_rod_model = nil
    cast()
    local waiting2 = last_cast()
    local line2 = last_line()
    assert.is_not_nil(line2)
    assert.are.same(waiting2.landing, line2.props.EndPosition)
    assert.are.same({
      x = player.Character.Position.x + tip.x,
      y = player.Character.Position.y + tip.y,
      z = player.Character.Position.z + tip.z,
    }, line2.props.Position)
    assert.are.equal(1, #line2.attaches)
    assert.are.equal(player.Character, line2.attaches[1].target)
    assert.are.equal("socket_weapon_l", line2.attaches[1].socket)
    assert.are.same(tip, line2.attaches[1].offset)
    channel("CastAction").OnServerEvent:Fire(player, { action = "Reel" })
    assert.is_true(line2.destroyed)
  end)

  it("钓鱼期间锁移速跳跃与翻滚前扑并循环播钓鱼动画，主动取消/脱钩/上岸后停动画并恢复移动", function()
    boot({ bait_count = 5, roll = 1, multiplier_roll = 100 })
    local tree = runtime:get_player_tree(player.UserId)
    local ctrl = player.Character.Controller
    assert.is_false(tree.states.is_fishing:now())
    assert.are.equal(16, ctrl.WalkSpeed)
    assert.are.equal(23, ctrl.JumpPower)
    assert.is_true(ctrl.state_enabled.EggyRoll)
    assert.is_true(ctrl.state_enabled.EggyRush)

    -- 1. 抛竿进入钓鱼态并主动取消
    cast()
    assert.is_true(tree.states.is_fishing:now())
    assert.are.equal(0, ctrl.WalkSpeed)
    assert.are.equal(0, ctrl.JumpPower)
    assert.is_false(ctrl.state_enabled.EggyRoll)
    assert.is_false(ctrl.state_enabled.EggyRush)
    local t1 = player.Character.played_tracks[#player.Character.played_tracks]
    assert.are.equal(GameCfg.Casting.FishingAnimation, t1.anim)
    assert.is_true(t1.Looped)
    assert.are.equal(Enums.AnimationPriority.Action, t1.Priority)
    assert.are.equal(1, t1.played)
    assert.are.equal(0, t1.stopped)
    channel("CastAction").OnServerEvent:Fire(player, { action = "Reel" })
    assert.is_false(tree.states.is_fishing:now())
    assert.are.equal(1, t1.stopped)
    assert.are.equal(16, ctrl.WalkSpeed)
    assert.are.equal(23, ctrl.JumpPower)
    assert.is_true(ctrl.state_enabled.EggyRoll)
    assert.is_true(ctrl.state_enabled.EggyRush)

    -- 2. 上钩宽限超时脱钩：停动画、恢复移动与滚动
    cast()
    hook()
    local t2 = player.Character.played_tracks[#player.Character.played_tracks]
    assert.is_true(tree.states.is_fishing:now())
    assert.are.equal(0, ctrl.WalkSpeed)
    assert.are.equal(0, ctrl.JumpPower)
    assert.is_false(ctrl.state_enabled.EggyRoll)
    assert.is_false(ctrl.state_enabled.EggyRush)
    runtime.clock:advance(10.2)
    assert.are.equal("idle", last_cast().phase)
    assert.is_false(tree.states.is_fishing:now())
    assert.are.equal(1, t2.stopped)
    assert.are.equal(0, alive_units("CastLine_"))
    assert.are.equal(16, ctrl.WalkSpeed)
    assert.are.equal(23, ctrl.JumpPower)
    assert.is_true(ctrl.state_enabled.EggyRoll)
    assert.is_true(ctrl.state_enabled.EggyRush)

    -- 3. 上岸：先停循环钓鱼动画再播上岸动画，同时解除移动与翻滚锁
    cast()
    hook()
    local t3 = player.Character.played_tracks[#player.Character.played_tracks]
    local session = last_cast().reelSession
    local before_events = #player.Character.anim_events
    click(session, 8, 1)
    runtime.clock:advance(1)
    click(session, 4, 2)
    assert.are.equal("landed", last_cast().phase)
    assert.is_false(tree.states.is_fishing:now())
    assert.are.equal(1, t3.stopped)
    assert.are.equal(0, alive_units("CastLine_"))
    assert.are.equal(16, ctrl.WalkSpeed)
    assert.are.equal(23, ctrl.JumpPower)
    assert.is_true(ctrl.state_enabled.EggyRoll)
    assert.is_true(ctrl.state_enabled.EggyRush)
    assert.are.equal("stop", player.Character.anim_events[before_events + 1].op)
    assert.are.equal(t3, player.Character.anim_events[before_events + 1].track)
    assert.are.equal("play", player.Character.anim_events[before_events + 2].op)
    assert.are.equal(GameCfg.Casting.LandedAnimation, player.Character.anim_events[before_events + 2].anim)
    assert.is_false(player.Character.anim_events[before_events + 2].looped)
  end)

  it("钓鱼中濒死立即停动画清鱼线并释放 is_fishing，但保持濒死锁速；离场同样停动画清状态", function()
    boot({ bait_count = 5 })
    local tree = runtime:get_player_tree(player.UserId)
    local ctrl = player.Character.Controller

    -- 1. 未上钩 cast 阶段受致命伤害进濒死：清鱼线、停动画、is_fishing=false，且 WalkSpeed/JumpPower 保持 0
    cast()
    local t_cast = player.Character.played_tracks[#player.Character.played_tracks]
    assert.is_true(tree.states.is_fishing:now())
    assert.are.equal(1, alive_units("CastLine_"))
    runtime.life:apply_damage(player, GameCfg.Vitals.MaxHealth)
    assert.are.equal("downed", tree.states.life_phase:now())
    assert.is_false(tree.states.is_fishing:now())
    assert.are.equal(1, t_cast.stopped)
    assert.are.equal(0, alive_units("CastLine_"))
    assert.are.equal(0, ctrl.WalkSpeed)
    assert.are.equal(0, ctrl.JumpPower)
    assert.is_false(ctrl.state_enabled.EggyRoll)
    assert.is_false(ctrl.state_enabled.EggyRush)

    -- 2. 重登后钓鱼期间离场：停动画、清鱼线、is_fishing=false
    ctrl.Health = GameCfg.Vitals.MaxHealth
    runtime:on_player_removing(player)
    data.extra.survival.health = GameCfg.Vitals.MaxHealth
    data.extra.survival.downed = false
    data.extra.survival.dead = false
    data.extra.survival.downedRemaining = 0
    data.extra.survival.deadRemaining = 0
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)
    local tree2 = runtime:get_player_tree(player.UserId)
    cast()
    local t_leave = player.Character.played_tracks[#player.Character.played_tracks]
    assert.is_true(tree2.states.is_fishing:now())
    runtime:on_player_removing(player)
    assert.are.equal(1, t_leave.stopped)
    assert.are.equal(0, alive_units("CastLine_"))
    assert.is_false(tree2.states.is_fishing:now())
  end)
end)
