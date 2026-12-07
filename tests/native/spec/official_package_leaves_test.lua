-- #297-A2 契约测试：服务端单向输出叶子投影层（BodyProjection / ModifierProjection / AbilityAdapter）。
-- 失败方式先列：
--   1. BodyProjection 未投影 SetScale / CameraDistance / InteractRange / BodyScaleCapped，或误订阅 hunger 造成无效重投影；
--   2. BodyProjection 无法兼容运行时自定义 EggyUnit 或未拒绝普通标量；
--   3. ModifierProjection 未强制传 removeMode = 0，或依赖包内事件驱动业务计时，或槽位退出/角色重建/树销毁未对称 RemoveModifier；
--   4. ModifierProjection 活鱼辅助接口在目标死亡/来源离场/到期后未清理官方包实体或未正确返回减速/麻痹状态；
--   5. AbilityAdapter 在角色更换/树销毁时未停止技能并销毁管理器，或延迟就绪重试在角色销毁后仍泄漏执行；
--   6. AbilityAdapter 未按 Player.memos.can_act 拦截施法，或无法兼容真机 userdata（newproxy）对象。

local GameCfg = require("common.rules.game_cfg")
local BodyScale = require("common.rules.body_scale")
local SpokeClock = require("common.rules.spoke_clock")
local Player = require("server.gameplay.player")
local PlayerEffects = require("server.gameplay.player.effects")
local EntityEffects = require("server.gameplay.shared.entity_effects")
local BodyProjection = require("server.host.body_projection")
local ModifierProjection = require("server.host.modifier_projection")
local AbilityAdapter = require("server.host.ability_adapter")

local function make_ready_data(player, overrides)
  overrides = overrides or {}
  return {
    Player = player,
    inited = true,
    load_state = "ready",
    data = {
      coin = overrides.coin or 0,
      Zone = overrides.zone or "fishPond",
      selected_slot = overrides.selected_slot,
    },
    extra = {
      growth = {
        potions = {
          item168 = overrides.body_potions or 0,
          item167 = overrides.speed_potions or 0,
        },
        upgrades = overrides.upgrades or {},
      },
      survival = {
        health = overrides.health or GameCfg.Vitals.MaxHealth,
        hunger = overrides.hunger or GameCfg.Vitals.MaxHunger,
        downed = false,
        dead = false,
        weakRemaining = overrides.weak_remaining or 0,
      },
    },
  }
end

-- 构造独立沙盒加载真实 attr_rule 官方包，仅提供最小 Unit/World 引擎替身。
local function make_real_attr_sandbox()
  local all, cache = {}, {}
  local world = {}
  local function unit(kind, parent)
    local u = {
      Parent = parent,
      attrs = {},
      Controller = kind == "Character" and { WalkSpeed = 7, MaxHealth = 100, Health = 100 } or nil,
    }
    function u:GetAttribute(k) return self.attrs[k] end
    function u:SetAttribute(k, v) self.attrs[k] = v end
    function u:IsA(k) return k == kind end
    function u:GetChildren()
      local out = {}
      for _, v in ipairs(all) do
        if v.Parent == self and not v.destroyed then out[#out + 1] = v end
      end
      return out
    end
    function u:FindFirstChildOfClass(k)
      if k == "PresetLink" and kind == "Script" then
        return { GetAttribute = function() return "AttrUnit" end }
      end
    end
    function u:Destroy() self.Parent = nil; self.destroyed = true end
    function u:SetScale(v)
      self.scale = v.x
      self.scale_calls = (self.scale_calls or 0) + 1
    end
    all[#all + 1] = u
    return u
  end
  function world:CreateAsset() return { unit("Script", world) } end
  local env = setmetatable({
    game = { GetService = function() return world end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
  }, { __index = _G })
  env.require = function(name)
    if cache[name] then return cache[name] end
    cache[name] = assert(loadfile(name:gsub("%.", "/") .. ".lua", "t", env))()
    return cache[name]
  end
  local attr_api = env.require("server.packages.attr_rule.api")
  return attr_api, unit, world
end

-- 构造独立沙盒加载真实 modifier_system 官方包，记录每次 AddModifier 入参。
local function make_real_modifier_sandbox()
  local e = { now = 100, units = {}, timers = {}, add_calls = {}, pause_calls = {}, resume_calls = {}, remove_calls = {} }
  local function signal()
    local tokens = {}
    return {
      Connect = function(_, fn)
        local token = { fn = fn, active = true }
        tokens[#tokens + 1] = token
        return { Disconnect = function() token.active = false end }
      end,
      Fire = function(_, ...)
        for _, token in ipairs(tokens) do
          if token.active then token.fn(...) end
        end
      end,
    }
  end
  function e.unit(name)
    local u = { Name = name, UnitId = #e.units + 1, attrs = {}, Destroying = signal() }
    e.units[#e.units + 1] = u
    function u:GetAttribute(k) return self.attrs[k] end
    function u:SetAttribute(k, v) self.attrs[k] = v end
    function u:get_component() return nil end
    function u:IsA(kind) return kind == "BindableEvent" and name == "BindableEvent" end
    function u:GetChildren()
      local out = {}
      for _, child in ipairs(e.units) do
        if child.Parent == self and not child.destroyed then out[#out + 1] = child end
      end
      return out
    end
    function u:FindFirstChild(child_name)
      for _, child in ipairs(self:GetChildren()) do
        if child.Name == child_name then return child end
      end
    end
    function u:Destroy()
      if self.destroyed then return end
      self.destroyed = true
      self.Destroying:Fire()
      for _, child in ipairs(self:GetChildren()) do child:Destroy() end
    end
    local ev = signal()
    function u:Connect(fn) return ev:Connect(fn) end
    function u:Fire(...) ev:Fire(...) end
    return u
  end
  local world = {
    GetServerTime = function() return e.now end,
    CreateAsset = function(_, key)
      local u = e.unit(key)
      -- 模拟 #177 新版预设壳默认 RemoveMode = 1（击败后清除）以及预设自带的表现配置。
      u:SetAttribute("RemoveMode", 1)
      u:SetAttribute("ObtainPerformanceList", { { PerformanceType = 2, Mtg = 9527 } })
      u:SetAttribute("LostPerformanceList", { { PerformanceType = 1, SoundId = "lost_sfx" } })
      return { u }
    end,
  }
  local timer_service = {
    CreateTimer = function(_, _, duration, _, callback)
      local t = { due = e.now + duration, duration = duration, callback = callback }
      function t:Cancel() self.cancelled = true end
      e.timers[#e.timers + 1] = t
      return t
    end,
  }
  local mock_game = {
    GetService = function(_, name)
      if name == "World" then return world end
      if name == "TimerService" then return timer_service end
      if name == "RunService" then return { IsServer = function() return true end } end
      return {}
    end,
    CreateUnit = function(_, _, props)
      local u = e.unit("BindableEvent")
      u.Name = props.Name
      return u
    end,
  }
  local mock_remote = {
    New = function()
      return { OnServerEvent = signal(), FireAllClients = function() end }
    end,
  }
  local cache = {}
  local env = setmetatable({ game = mock_game, RemoteEvent = mock_remote }, { __index = _G })
  env.require = function(name)
    if name:find("modifier_system", 1, true) then
      if not cache[name] then
        cache[name] = assert(loadfile(name:gsub("%.", "/") .. ".lua", "t", env))()
      end
      return cache[name]
    end
    return require(name)
  end
  local raw_api = env.require("server.packages.modifier_system.api")
  local wrapped_api = setmetatable({
    AddModifier = function(owner, preset, add_cfg)
      e.add_calls[#e.add_calls + 1] = { owner = owner, preset = preset, cfg = add_cfg }
      return raw_api.AddModifier(owner, preset, add_cfg)
    end,
    RemoveModifier = function(entity)
      e.remove_calls[#e.remove_calls + 1] = entity
      return raw_api.RemoveModifier(entity)
    end,
    Pause = function(owner, preset, unit_id)
      e.pause_calls[#e.pause_calls + 1] = { owner = owner, preset = preset, unit_id = unit_id }
      return raw_api.Pause(owner, preset, unit_id)
    end,
    Resume = function(owner, preset, unit_id)
      e.resume_calls[#e.resume_calls + 1] = { owner = owner, preset = preset, unit_id = unit_id }
      return raw_api.Resume(owner, preset, unit_id)
    end,
  }, { __index = raw_api })
  return wrapped_api, raw_api, e
end

-- 构造带 __index / __newindex 的只读代理模拟真机 userdata 行为。
local function make_userdata_proxy(backing)
  if type(newproxy) == "function" then
    local proxy = newproxy(true)
    local mt = getmetatable(proxy)
    mt.__index = function(_, k)
      local v = backing[k]
      if type(v) == "function" then
        return function(_, ...) return v(backing, ...) end
      end
      return v
    end
    mt.__newindex = function(_, k, v) backing[k] = v end
    return proxy
  end
  return setmetatable({}, {
    __index = function(_, k)
      local v = backing[k]
      if type(v) == "function" then
        return function(_, ...) return v(backing, ...) end
      end
      return v
    end,
    __newindex = function(_, k, v) backing[k] = v end,
  })
end

describe("BodyProjection：角色体型表现单向叶子投影", function()
  local saved_vec3

  before_each(function()
    saved_vec3 = rawget(_G, "Vector3")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
  end)

  after_each(function()
    _G.Vector3 = saved_vec3
    saved_vec3 = nil
  end)

  it("单向投影体型与派生属性，仅订阅 character/body_scale/body_scale_capped，不因 hunger 变化重投影", function()
    local _, make_unit, world = make_real_attr_sandbox()
    local clock = SpokeClock.new(100)
    local char1 = make_unit("Character", world)
    local player = { UserId = 9101, Character = char1 }
    local errors = {}

    local pt = Player.spawn({
      player = player,
      data = make_ready_data(player, {
        body_potions = 2,
        hunger = 210,
      }),
      clock = clock,
      mounts = {
        leaves = function(s, tree)
          BodyProjection.mount(s, tree, {
            on_error = function(msg) errors[#errors + 1] = msg end,
          })
        end,
      },
    })

    assert.same({}, errors)
    assert.equals(1, char1.scale_calls)
    assert.near(1.4, char1.scale, 1e-9)
    assert.near(BodyScale.derive(1.4).CameraDistance, char1.attrs.CameraDistance, 1e-9)
    assert.near(BodyScale.derive(1.4).InteractRange, char1.attrs.InteractRange, 1e-9)
    assert.is_false(char1.attrs.BodyScaleCapped)

    -- hunger 与速度药水变化不触发 BodyProjection 重投影
    pt.states.hunger:set(180)
    pt.states.hunger:set(120)
    pt.states.potion_speed_count:set(5)
    assert.equals(1, char1.scale_calls)

    -- 变大药水变化与角色重建触发单向投影
    pt.states.potion_big_count:set(10)
    assert.equals(2, char1.scale_calls)
    assert.near(3.0, char1.scale, 1e-9)
    assert.is_true(char1.attrs.BodyScaleCapped)

    local char2 = make_unit("Character", world)
    pt.states.character:set(char2)
    assert.equals(1, char2.scale_calls)
    assert.near(3.0, char2.scale, 1e-9)
    assert.is_true(char2.attrs.BodyScaleCapped)

    pt:dispose()
  end)

  it("运行时自定义 EggyUnit 类型仍投影体型表现且普通标量仍被拒绝（#392）", function()
    local native_type = _G.type
    local attrs = {}
    local scale_set
    local character = {
      SetScale = function(_, v) scale_set = v.x end,
      SetAttribute = function(_, k, v) attrs[k] = v end,
    }
    _G.type = function(value)
      if value == character then return "EggyUnit" end
      return native_type(value)
    end
    local ok, applied, derived, scalar_ok, scalar_err = pcall(function()
      local applied_value, derived_value = BodyProjection.apply_body_presentation(character, 1.6, false)
      local rejected_value, rejected_err = BodyProjection.apply_body_presentation(42, 1.6, false)
      return applied_value, derived_value, rejected_value, rejected_err
    end)
    _G.type = native_type

    assert.is_true(ok)
    assert.is_true(applied)
    assert.near(1.6, scale_set, 1e-9)
    assert.near(derived.InteractRange, attrs.InteractRange, 1e-9)
    assert.is_false(scalar_ok)
    assert.equals("no-character", scalar_err)
  end)

  it("内联错误上报在传入 on_error 与缺省 print 兜底两条分支均不吞错", function()
    local clock = SpokeClock.new(100)
    local bad_char = { SetScale = function() error("scale-boom", 0) end }
    local player = { UserId = 9102, Character = bad_char }
    local captured = {}
    local pt1 = Player.spawn({
      player = player,
      data = make_ready_data(player),
      clock = clock,
      mounts = {
        leaves = function(s, tree)
          BodyProjection.mount(s, tree, { on_error = function(msg) captured[#captured + 1] = msg end })
        end,
      },
    })
    assert.equals(1, #captured)
    assert.is_truthy(captured[1]:find("scale-boom", 1, true))
    pt1:dispose()

    local printed = {}
    local saved_print = _G.print
    _G.print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
    local ok, err = pcall(function()
      local pt2 = Player.spawn({
        player = player,
        data = make_ready_data(player),
        clock = clock,
        mounts = { leaves = function(s, tree) BodyProjection.mount(s, tree) end },
      })
      pt2:dispose()
    end)
    _G.print = saved_print
    assert.is_true(ok, tostring(err))
    assert.is_truthy(table.concat(printed, "\n"):find("%[BodyProjection%].*scale%-boom"))
  end)
end)

describe("ModifierProjection：modifier_system 单向叶子投影与活鱼辅助接口", function()
  it("运行时自定义 Player/EggyUnit 类型仍解析效果来源且普通标量仍被拒绝（#392）", function()
    local native_type = _G.type
    local character = { UnitId = 392 }
    local player = { Character = character }
    _G.type = function(value)
      if value == player then return "Player" end
      if value == character then return "EggyUnit" end
      return native_type(value)
    end
    local ok, cfg, scalar_cfg = pcall(function()
      return ModifierProjection.build_add_config("poison", 2, player),
        ModifierProjection.build_add_config("poison", 2, 42)
    end)
    _G.type = native_type

    assert.is_true(ok)
    assert.equals(character, cfg.source)
    assert.is_nil(scalar_cfg.source)
  end)

  it("强制传 removeMode=0、叠层刷新与角色重建/到期/树销毁对称 RemoveModifier 零残留", function()
    local mod_api, raw_api, env = make_real_modifier_sandbox()
    local clock = SpokeClock.new(100)
    local char1 = env.unit("char1")
    local died_callbacks = {}
    char1.Died = {
      Connect = function(_, fn)
        died_callbacks[#died_callbacks + 1] = fn
        return { Disconnect = function() end }
      end,
    }
    local player = { UserId = 9201, Character = char1 }
    local presets = {
      poison = "test:poison",
      burn = "test:burn",
      frost = "test:frost",
      paralyze = "test:paralyze",
      weak = "test:weak",
    }

    local pt = Player.spawn({
      player = player,
      data = make_ready_data(player, { weak_remaining = 20 }),
      clock = clock,
      mounts = {
        attributes = function(s2, tree)
          PlayerEffects.mount(s2, tree, {
            on_mount_modifier_leaf = ModifierProjection.make_slot_mounter({
              modifier_api = mod_api,
              presets = presets,
            }),
          })
        end,
      },
    })

    -- 初始 weak 已投影到官方包：强制 removeMode = 0、默认 duration = 0（不建官方包效果倒计时器）、不覆盖预设表现
    assert.equals(1, #env.add_calls)
    assert.equals(0, env.add_calls[1].cfg.removeMode)
    assert.equals(0, env.add_calls[1].cfg.duration)
    assert.is_nil(env.add_calls[1].cfg.attrConfigs)
    assert.is_nil(env.add_calls[1].cfg.obtainPerformanceList)
    assert.is_nil(env.add_calls[1].cfg.lostPerformanceList)
    local weak_units = raw_api.GetUnitModifiers(char1, presets.weak)
    assert.equals(1, #weak_units)
    assert.equals(-1, weak_units[1]:GetAttribute("EndTime"))
    assert.equals(0, weak_units[1]:GetAttribute("TotalDuration"))
    assert.equals(9527, weak_units[1]:GetAttribute("CharMtg"))
    for _, t in ipairs(env.timers) do
      assert.is_true(t.duration <= 0.01, "duration=0 不应创建效果倒计时器")
    end

    -- 触发引擎角色死亡信号：因 removeMode=0 不私自清除效果
    for _, fn in ipairs(died_callbacks) do fn() end
    assert.equals(1, #raw_api.GetUnitModifiers(char1, presets.weak))

    -- 施加 poison 两层：同作用域刷新不闪烁，官方包层数达 2，仍强制 removeMode = 0
    local src = { UserId = 9999, Character = env.unit("src") }
    assert.is_true(pt:apply_modifier("poison", { source = src }))
    assert.is_true(pt:apply_modifier("poison", { source = src }))
    assert.equals(0, env.add_calls[#env.add_calls].cfg.removeMode)
    local poison_entity = raw_api.GetUnitModifiers(char1, presets.poison)[1]
    assert.is_not_nil(poison_entity)
    assert.equals(2, poison_entity:GetAttribute("CurrCount"))

    -- 角色空窗：旧角色上全部官方包实体被 on_cleanup 对称 RemoveModifier
    pt.states.character:set(nil)
    assert.equals(0, #raw_api.GetUnitModifiers(char1))

    -- 角色重建：新角色恢复 weak（剩余约 20s），非持久 poison 不恢复
    local char2 = env.unit("char2")
    pt.states.character:set(char2)
    assert.equals(1, #raw_api.GetUnitModifiers(char2, presets.weak))
    assert.equals(0, #raw_api.GetUnitModifiers(char2, presets.poison))

    -- 树销毁：新角色上的 weak 被对称 RemoveModifier，零残留；全程未创建官方包效果倒计时器
    pt:dispose()
    assert.equals(0, #raw_api.GetUnitModifiers(char2))
    for _, t in ipairs(env.timers) do
      assert.is_true(t.duration <= 0.01, "duration=0 全程不应创建效果倒计时器")
    end
  end)

  it("无状态化、小写 CreateResult 兜底、duration=0 支持、实例列表优先选取有效最新实例", function()
    assert.is_nil(ModifierProjection.create_entity_store)

    local default_cfg = ModifierProjection.build_add_config("poison")
    assert.equals(0, default_cfg.duration)
    assert.equals(0, default_cfg.removeMode)
    assert.is_nil(default_cfg.attrConfigs)
    assert.is_nil(default_cfg.obtainPerformanceList)
    assert.is_nil(default_cfg.lostPerformanceList)

    -- 兜底 CreateResult 仅认小写 "added" / "reobtain"（与官方 config.CreateResult 一致）
    local owner = { UnitId = 101 }
    local stale = { UnitId = 1, destroyed = true }
    local old_inst = { UnitId = 2 }
    local latest_inst = { UnitId = 3 }
    local next_result = "added"
    local captured_cfg
    local mock_api = {
      AddModifier = function(_, _, cfg)
        captured_cfg = cfg
        return next_result
      end,
      GetUnitModifiers = function()
        return { old_inst, latest_inst, stale }
      end,
      RemoveModifier = function() return true end,
    }
    local presets = { poison = "p:poison" }

    -- duration 缺省为 0 且有效，跳过已销毁末尾实例，优先返回最新有效实例 latest_inst
    local ent, err = ModifierProjection.push_modifier(mock_api, owner, "poison", nil, nil, { presets = presets })
    assert.is_nil(err)
    assert.equals(latest_inst, ent)
    assert.equals(0, captured_cfg.duration)

    -- 指定 preferred_entity 时优先返回匹配实例
    next_result = "reobtain"
    local preferred, err2 = ModifierProjection.push_modifier(
      mock_api, owner, "poison", 0, nil, { presets = presets, preferred_entity = old_inst })
    assert.is_nil(err2)
    assert.equals(old_inst, preferred)

    -- 旧的大写兜底字符串不再被误接受，负数 duration 被拒绝
    next_result = "Added"
    local rejected, err3 = ModifierProjection.push_modifier(mock_api, owner, "poison", 0, nil, { presets = presets })
    assert.is_nil(rejected)
    assert.equals("Added", err3)

    next_result = "added"
    local neg_ent, neg_err = ModifierProjection.push_modifier(mock_api, owner, "poison", -1, nil, { presets = presets })
    assert.is_nil(neg_ent)
    assert.equals("invalid-duration", neg_err)
  end)

  it("同角色暂停/恢复走 Pause 与 Resume 而非 RemoveModifier，仅结束时 RemoveModifier", function()
    local spoke = require("common.packages.spoke.api")
    local mod_api, raw_api, env = make_real_modifier_sandbox()
    local char1 = env.unit("char_pause")
    local presets = { weak = "test:weak" }
    local char_sig = spoke.State.new("test_char", char1)
    local weak_sig = spoke.State.new("test_weak", {
      kind = "weak",
      stacks = 1,
      duration = 20,
      remaining = 20,
      paused = false,
      revision = 1,
    })
    local fake_tree = {
      states = { character = char_sig },
      modifier_signals = { weak = weak_sig },
    }
    local tree = spoke.SpokeTree.spawn("PauseLeafTest", spoke.Effect.new("Root", function(s)
      ModifierProjection.mount_slot(s, fake_tree, "weak", nil, {
        modifier_api = mod_api,
        presets = presets,
      })
    end))

    assert.equals(1, #env.add_calls)
    assert.equals(0, #env.pause_calls)
    assert.equals(0, #env.resume_calls)
    assert.equals(0, #env.remove_calls)
    local inst = raw_api.GetUnitModifiers(char1, presets.weak)[1]
    assert.is_not_nil(inst)
    assert.is_false(inst:GetAttribute("IsPaused"))

    -- 暂停：调用 Pause，不调用 RemoveModifier，也不重复 AddModifier
    weak_sig:set({
      kind = "weak",
      stacks = 1,
      duration = 20,
      remaining = 15,
      paused = true,
      revision = 2,
    })
    assert.equals(1, #env.add_calls)
    assert.equals(1, #env.pause_calls)
    assert.equals(inst.UnitId, env.pause_calls[1].unit_id)
    assert.equals(0, #env.remove_calls)
    assert.is_true(inst:GetAttribute("IsPaused"))

    -- 恢复：调用 Resume，不调用 RemoveModifier，也不重复 AddModifier
    weak_sig:set({
      kind = "weak",
      stacks = 1,
      duration = 15,
      remaining = 15,
      paused = false,
      revision = 3,
    })
    assert.equals(1, #env.add_calls)
    assert.equals(1, #env.resume_calls)
    assert.equals(inst.UnitId, env.resume_calls[1].unit_id)
    assert.equals(0, #env.remove_calls)
    assert.is_false(inst:GetAttribute("IsPaused"))

    -- 真正结束：调用 RemoveModifier 零残留
    weak_sig:set(nil)
    assert.equals(1, #env.remove_calls)
    assert.equals(0, #raw_api.GetUnitModifiers(char1, presets.weak))

    tree:dispose()
  end)

  it("L2 EntityEffects 遵循 removeMode=0、duration=0、独立业务时钟驱动 DoT/到期并在载体死亡或清理时零残留", function()
    local mod_api, raw_api, env = make_real_modifier_sandbox()
    local now = 200
    local dots = {}
    local presets = {
      poison = "test:poison",
      burn = "test:burn",
      frost = "test:frost",
      paralyze = "test:paralyze",
      weak = "test:weak",
    }
    local store = EntityEffects.create({
      modifier_api = mod_api,
      presets = presets,
      now = function() return now end,
      on_dot_tick = function(target, kind, damage, source, stacks)
        dots[#dots + 1] = { target = target, kind = kind, damage = damage, source = source, stacks = stacks }
      end,
    })

    local receiver = env.unit("fish_receiver")
    local fish = { Id = "fish_1", carrier = { receiver = receiver, dead = false } }
    local attacker = { UserId = 888, Character = env.unit("attacker") }

    assert.is_true(store:apply_weapon_effect(attacker, fish, { Kind = "frost" }))
    assert.is_true(store:apply_weapon_effect(attacker, fish, { Kind = "poison" }))
    assert.is_true(store:apply_weapon_effect(attacker, fish, { Kind = "poison" }))
    assert.equals(0, env.add_calls[#env.add_calls].cfg.removeMode)
    assert.equals(0, env.add_calls[#env.add_calls].cfg.duration)
    for _, t in ipairs(env.timers) do
      assert.is_true(t.duration <= 0.01, "EntityEffects 投影 duration=0 不应创建效果倒计时器")
    end
    assert.equals(2, store:get_stacks(fish, "poison"))
    assert.near(0.7, store:get_move_multiplier(fish), 1e-9)
    local fish_mods = raw_api.GetUnitModifiers(receiver)
    assert.equals(2, #fish_mods)
    assert.equals(-1, fish_mods[1]:GetAttribute("EndTime"))

    -- 推进 1 秒产生 2 层毒伤（2 点）
    now = 201
    store:step(now)
    assert.equals(1, #dots)
    assert.equals(2, dots[1].damage)

    -- 施加麻痹后移速归零且 is_controlled = true
    assert.is_true(store:apply(attacker, fish, "paralyze"))
    assert.is_true(store:is_controlled(fish))
    assert.equals(0, store:get_move_multiplier(fish))

    -- 载体死亡后 step 自动清除全部官方包实体
    fish.carrier.dead = true
    now = 201.2
    store:step(now)
    assert.equals(0, #raw_api.GetUnitModifiers(receiver))
    assert.is_false(store:is_controlled(fish))
    assert.equals(1, store:get_move_multiplier(fish))

    -- 永久效果（duration = 0）：推进很长时间仍持续生效且持续触发 DoT，直到显式清理
    local receiver2 = env.unit("fish_perm")
    local fish2 = { Id = "fish_perm", carrier = { receiver = receiver2, dead = false } }
    assert.is_true(store:apply(attacker, fish2, "poison", 0))
    assert.equals(math.huge, store:get_remaining(fish2, "poison"))
    now = 210
    store:step(now)
    assert.equals(math.huge, store:get_remaining(fish2, "poison"))
    assert.equals(1, #raw_api.GetUnitModifiers(receiver2))
    assert.is_true(store:clear(fish2, "poison"))
    assert.equals(0, store:get_remaining(fish2, "poison"))
    assert.equals(0, #raw_api.GetUnitModifiers(receiver2))
  end)

  it("L2 PlayerEffects 支持 duration = 0 永久效果并持续投影到官方包", function()
    local mod_api, raw_api, env = make_real_modifier_sandbox()
    local clock = SpokeClock.new(100)
    local char1 = env.unit("char_perm")
    local player = { UserId = 9299, Character = char1 }
    local presets = {
      poison = "test:poison",
      burn = "test:burn",
      frost = "test:frost",
      paralyze = "test:paralyze",
      weak = "test:weak",
    }
    local pt = Player.spawn({
      player = player,
      data = make_ready_data(player),
      clock = clock,
      mounts = {
        attributes = function(s2, tree)
          PlayerEffects.mount(s2, tree, {
            on_mount_modifier_leaf = ModifierProjection.make_slot_mounter({
              modifier_api = mod_api,
              presets = presets,
            }),
          })
        end,
      },
    })
    assert.is_true(pt:apply_modifier("frost", { duration = 0 }))
    assert.equals(math.huge, pt:get_modifier_remaining("frost"))
    assert.equals(1, #raw_api.GetUnitModifiers(char1, presets.frost))
    clock:advance(60)
    assert.equals(math.huge, pt:get_modifier_remaining("frost"))
    assert.equals(1, #raw_api.GetUnitModifiers(char1, presets.frost))
    assert.is_true(pt:clear_modifier("frost"))
    assert.equals(0, #raw_api.GetUnitModifiers(char1, presets.frost))
    pt:dispose()
  end)
end)

describe("AbilityAdapter：ability_system 单向叶子投影、can_act 门控与 userdata 兼容", function()
  local saved_vec3

  before_each(function()
    saved_vec3 = rawget(_G, "Vector3")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
  end)

  after_each(function()
    _G.Vector3 = saved_vec3
    saved_vec3 = nil
  end)

  it("运行时自定义 EggyUnit 类型仍施放技能且普通标量仍被拒绝（#392）", function()
    local native_type = _G.type
    local character = {}
    _G.type = function(value)
      if value == character then return "EggyUnit" end
      return native_type(value)
    end
    local ok, cast_ok, cast_err, scalar_ok, scalar_err, cast_target = pcall(function()
      local target
      local player_tree = {
        states = { character = { now = function() return character end } },
        memos = {},
      }
      local ability_api = {
        CastAbility = function(value, index)
          target = value
          return value == character and index == 2
        end,
      }
      local cast_value, cast_error = AbilityAdapter.cast_ability(
        player_tree, 2, nil, nil, nil, { ability_api = ability_api })
      player_tree.states.character.now = function() return 42 end
      local rejected_value, rejected_error = AbilityAdapter.cast_ability(
        player_tree, 2, nil, nil, nil, { ability_api = ability_api })
      return cast_value, cast_error, rejected_value, rejected_error, target
    end)
    _G.type = native_type

    assert.is_true(ok)
    assert.is_true(cast_ok)
    assert.is_nil(cast_err)
    assert.equals(character, cast_target)
    assert.is_false(scalar_ok)
    assert.equals("no-character", scalar_err)
  end)

  it("挂载能力管理器并装配 InitialAbilities（含延迟就绪重试）、can_act 拦截施法，角色更换与树销毁对称停止并销毁", function()
    local clock = SpokeClock.new(100)
    local created_managers = {}
    local created_anchors = {}
    local attached_anchors = {}
    local stopped_calls = {}
    local cast_calls = {}
    local add_attempts = 0
    local ready_after = 2

    local function make_ability_api()
      return {
        AddAbility = function(character, asset_id, index)
          add_attempts = add_attempts + 1
          if add_attempts < ready_after then
            return nil
          end
          local script = {
            Character = character,
            AssetId = asset_id,
            Index = index,
            attrs = {},
          }
          function script:SetAttribute(k, v) self.attrs[k] = v end
          function script:GetAttribute(k) return self.attrs[k] end
          return script
        end,
        StopAbility = function(character, index)
          stopped_calls[#stopped_calls + 1] = { character = character, index = index }
          return true
        end,
        CastAbility = function(character, index)
          cast_calls[#cast_calls + 1] = { character = character, index = index }
          return true
        end,
      }
    end

    local function create_asset(preset)
      local obj = {
        Preset = preset,
        attrs = {},
        destroyed = false,
      }
      function obj:SetAttribute(k, v) self.attrs[k] = v end
      function obj:Destroy() self.destroyed = true; self.Parent = nil end
      if preset == GameCfg.Ability.ManagerPreset then
        created_managers[#created_managers + 1] = obj
      else
        created_anchors[#created_anchors + 1] = obj
      end
      return { obj }
    end

    local active_guard = nil
    local char1_backing = { Name = "Char1", GetChildren = function() return {} end }
    local char1 = make_userdata_proxy(char1_backing)
    local player_backing = { UserId = 9301, Character = char1 }
    local player = make_userdata_proxy(player_backing)
    local ability_api = make_ability_api()

    local pt = Player.spawn({
      player = player,
      data = make_ready_data(player),
      clock = clock,
      mounts = {
        attributes = function(s2, tree)
          PlayerEffects.mount(s2, tree)
        end,
        actions = function(s4, tree)
          AbilityAdapter.mount(s4, tree, {
            ability_api = ability_api,
            create_asset = create_asset,
            attach_anchor = function(anchor, behavior)
              attached_anchors[#attached_anchors + 1] = { anchor = anchor, behavior = behavior }
              return true
            end,
            register_cast_guard = function(guard)
              active_guard = guard
              return function() active_guard = nil end
            end,
            retry_interval = 0.1,
            retry_count = 5,
          })
        end,
      },
    })

    -- 首帧已创建管理器并挂在 char1 下；第 1 次 AddAbility 未就绪，挂起重试
    assert.equals(1, #created_managers)
    assert.equals(char1, created_managers[1].Parent)
    assert.equals(0, #created_anchors)
    assert.is_not_nil(active_guard)

    -- 推进 0.1s 后重试装配成功：写 CdTime/CastTime 并挂载锚点与属性
    clock:advance(0.1)
    assert.equals(1, #created_anchors)
    assert.equals(1, #attached_anchors)
    assert.equals("melee_hit", attached_anchors[1].behavior)
    assert.equals(25.0, created_anchors[1].attrs.ABILITY_ANOSTATE_BULLET_DAMAGE)

    -- can_act 门控：正常可施法，麻痹与濒死时均被拦截
    assert.is_true(active_guard(char1, 0))
    assert.is_true(AbilityAdapter.cast_ability(pt, 0, nil, nil, nil, { ability_api = ability_api }))
    assert.equals(1, #cast_calls)

    pt:apply_modifier("paralyze")
    assert.is_false(active_guard(char1, 0))
    assert.is_false(active_guard(player, 0))
    local cast_ok, cast_err = AbilityAdapter.cast_ability(pt, 0, nil, nil, nil, { ability_api = ability_api })
    assert.is_false(cast_ok)
    assert.equals("cannot-act", cast_err)
    assert.equals(1, #cast_calls)

    -- 麻痹结束恢复可施法
    clock:advance(0.5)
    assert.is_true(active_guard(char1, 0))

    -- 角色更换：旧技能停止、旧管理器销毁，为新角色重新装配
    local char2 = make_userdata_proxy({ Name = "Char2", GetChildren = function() return {} end })
    pt.states.character:set(char2)
    assert.equals(1, #stopped_calls)
    assert.equals(char1, stopped_calls[1].character)
    assert.is_true(created_managers[1].destroyed)
    assert.equals(2, #created_managers)
    assert.equals(char2, created_managers[2].Parent)

    -- 树销毁：停止新角色技能、销毁新管理器、反注册施法守卫
    pt:dispose()
    assert.equals(2, #stopped_calls)
    assert.equals(char2, stopped_calls[2].character)
    assert.is_true(created_managers[2].destroyed)
    assert.is_nil(active_guard)
    assert.is_false(AbilityAdapter.can_act_for(pt))
  end)

  it("内联错误上报在装备超时/挂载失败时支持 on_error 回调与默认 print 兜底", function()
    local clock = SpokeClock.new(100)
    local player = { UserId = 9302, Character = { Name = "CharFail", GetChildren = function() return {} end } }
    local captured = {}
    local pt1 = Player.spawn({
      player = player,
      data = make_ready_data(player),
      clock = clock,
      mounts = {
        actions = function(s4, tree)
          AbilityAdapter.mount(s4, tree, {
            ability_api = {},
            create_asset = function() return nil end,
            on_error = function(msg) captured[#captured + 1] = msg end,
          })
        end,
      },
    })
    assert.equals(1, #captured)
    assert.is_truthy(captured[1]:find("技能管理器预设创建失败", 1, true))
    pt1:dispose()

    local printed = {}
    local saved_print = _G.print
    _G.print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
    local ok, err = pcall(function()
      local pt2 = Player.spawn({
        player = player,
        data = make_ready_data(player),
        clock = clock,
        mounts = {
          actions = function(s4, tree)
            AbilityAdapter.mount(s4, tree, { ability_api = {}, create_asset = function() return nil end })
          end,
        },
      })
      pt2:dispose()
    end)
    _G.print = saved_print
    assert.is_true(ok, tostring(err))
    assert.is_truthy(table.concat(printed, "\n"):find("%[AbilityAdapter%].*技能管理器预设创建失败"))
  end)
end)
