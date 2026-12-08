-- #297-A2 契约测试：服务端单向输出叶子投影层（BodyProjection / EntityEffects / AbilityAdapter）。
-- 失败方式先列：
--   1. BodyProjection 未投影 SetScale / CameraDistance / InteractRange / BodyScaleCapped，或误订阅 hunger 造成无效重投影；
--   2. BodyProjection 无法兼容运行时自定义 EggyUnit 或未拒绝普通标量；
--   3. AbilityAdapter 在角色更换/树销毁时未停止技能并销毁管理器，或延迟就绪重试在角色销毁后仍泄漏执行；
--   4. AbilityAdapter 未按 Player.memos.can_act 拦截施法，或无法兼容真机 userdata（newproxy）对象。

local GameCfg = require("common.rules.game_cfg")
local BodyScale = require("common.rules.body_scale")
local SpokeClock = require("common.rules.spoke_clock")
local Player = require("server.gameplay.player")
local PlayerEffects = require("server.gameplay.player.effects")
local EntityEffects = require("server.gameplay.shared.entity_effects")
local BodyProjection = require("server.host.body_projection")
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

-- 构造最小 Unit/World 引擎替身。
local function make_real_attr_sandbox()
  local all = {}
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
    function u:Destroy() self.Parent = nil; self.destroyed = true end
    function u:SetScale(v)
      self.scale = v.x
      self.scale_calls = (self.scale_calls or 0) + 1
    end
    all[#all + 1] = u
    return u
  end
  function world:CreateAsset() return { unit("Script", world) } end
  return nil, unit, world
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

describe("EntityEffects / PlayerEffects：纯逻辑计时与永久效果", function()
  it("L2 EntityEffects 独立业务时钟驱动 DoT/到期并在载体死亡或清理时零残留", function()
    local now = 100
    local hits = {}
    local store = EntityEffects.create({
      now = function() return now end,
      on_dot_tick = function(target, kind, dmg, src)
        hits[#hits + 1] = { target = target, kind = kind, dmg = dmg, src = src }
      end,
    })
    local fish = { Id = 88, carrier = { receiver = { id = "f88" }, dead = false } }
    local attacker = { UserId = 9001 }
    assert.is_true(store:apply(attacker, fish, "poison"))
    now = 101
    store:step()
    assert.equals(1, #hits)
    fish.carrier.dead = true
    store:step()
    now = 102
    store:step()
    assert.equals(1, #hits)
    assert.equals(1, store:get_move_multiplier(fish))
  end)

  it("L2 PlayerEffects 支持 duration = 0 永久效果并可显式清理", function()
    local clock = SpokeClock.new(100)
    local char1 = { attrs = {}, Controller = { WalkSpeed = 7 } }
    local player = { UserId = 9202, Character = char1 }
    local pt = Player.spawn({
      player = player,
      data = make_ready_data(player),
      clock = clock,
    })
    assert.is_true(pt:apply_modifier("frost", { duration = 0 }))
    assert.equals(math.huge, pt:get_modifier_remaining("frost"))
    clock:advance(60)
    assert.equals(math.huge, pt:get_modifier_remaining("frost"))
    assert.is_true(pt:clear_modifier("frost"))
    assert.equals(0, pt:get_modifier_remaining("frost"))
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
