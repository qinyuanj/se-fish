-- main_hud_item_bar_aim 剩余超阈值函数的行为测试（拆分前钉住外部行为）。
-- 失败方式先列：
--   1. emit_throw 在无 services / 无 send_weapon 时误发，或 seq 不递增，或 target 可选字段写错；
--   2. raycast_target 在物理命中、地面交点、物理缺失、Raycast 缺失/抛错、射线字段缺失、
--      地面高度非法、方向不向下、交点 t<=0、命中点非法时行为偏差；
--   3. read_player_origin 在 store 缺失、service 回退、角色 Position 抛错/非法时行为偏差；
--   4. water_zone_at 在 Zone 命中/未命中、HalfXZ 回退、Center 非法时写错水面高度；
--   5. mount_aim_overlay 在指示器存在/不存在、布局提示存在/不存在时漏建或多建节点、effect 不回写；
--   6. tick_press 在 press 缺失、关屏、背包、非爆炸物、时钟缺失、手势未到/到阈值、已瞄准时行为偏差。
-- 说明：除覆盖率补齐外，改动均为内部拆分；这些用例在拆分前后都必须通过。

local GameCfg = require("common.game_cfg")
local MainHudItemBarAim = require("client.views.main_hud_item_bar_aim")
local Primitives = require("client.ui.primitives")
local Tokens = require("client.ui.tokens")

local Behavior = MainHudItemBarAim.Behavior
local RANGE = GameCfg.Ability.Throw.Range

local function state(value)
  return {
    now = function() return value end,
    set = function(_, next_value) value = next_value end,
  }
end

local function assert_vec3(actual, expected, label)
  assert.is_not_nil(actual, label .. "：期望返回落点")
  local dx = math.abs(actual.x - expected.x)
  local dy = math.abs(actual.y - expected.y)
  local dz = math.abs(actual.z - expected.z)
  if dx > 1e-6 or dy > 1e-6 or dz > 1e-6 then
    error(string.format("%s：期望 (%.6f, %.6f, %.6f)，实际 (%.6f, %.6f, %.6f)",
      label, expected.x, expected.y, expected.z, actual.x, actual.y, actual.z), 2)
  end
end

local function install_camera(ray)
  _G.game = _G.game or {}
  local get_service = _G.game.GetService
  _G.game.GetService = function(self, name)
    if name == "CameraService" then
      return {
        ScreenPointToRay = function(_, x, y, r)
          if type(ray) == "function" then return ray(x, y, r) end
          return ray
        end,
      }
    end
    return get_service and get_service(self, name) or nil
  end
end

local function install_center_camera(ray)
  _G.game = _G.game or {}
  local get_service = _G.game.GetService
  _G.game.GetService = function(self, name)
    if name == "CameraService" then
      return {
        ViewportPointToRay = function(_, x, y)
          return ray
        end,
      }
    end
    return get_service and get_service(self, name) or nil
  end
end

local function install_physics(opts)
  opts = opts or {}
  _G.game = _G.game or {}
  local get_service = _G.game.GetService
  _G.game.GetService = function(self, name)
    if name == "PhysicsService" then
      if opts.absent then return nil end
      local physics = {}
      if not opts.no_raycast then
        physics.Raycast = function()
          if opts.throws then error("physics down") end
          return opts.hit
        end
      end
      return physics
    end
    return get_service and get_service(self, name) or nil
  end
end

local function make_resolve_self(origin, character)
  local store = {
    position = { now = function() return origin end },
    local_character = { now = function() return character end },
  }
  local self = { ctx = { store = store, services = {} } }
  setmetatable(self, { __index = Behavior })
  return self
end

describe("Behavior.emit_throw", function()
  it("无 services 或 send_weapon 时不发送且 seq 不变", function()
    local none = { weapon_seq = 4, ctx = {} }
    Behavior.emit_throw(none, 1, nil)
    assert.equals(4, none.weapon_seq)

    local no_send = { weapon_seq = 4, ctx = { services = {} } }
    Behavior.emit_throw(no_send, 1, nil)
    assert.equals(4, no_send.weapon_seq)
  end)

  it("有 send_weapon 时按递增 seq 发送，target 可选", function()
    local sent = {}
    local self = {
      weapon_seq = 0,
      ctx = { services = { send_weapon = function(payload) sent[#sent + 1] = payload end } },
    }
    Behavior.emit_throw(self, 3, nil)
    Behavior.emit_throw(self, 4, { x = 1, y = 2, z = 3 })
    assert.same({ action = "throw", slot = 3, seq = 1 }, sent[1])
    assert.same({ action = "throw", slot = 4, seq = 2, target = { x = 1, y = 2, z = 3 } }, sent[2])
  end)
end)

describe("raycast_target", function()
  local saved_game

  before_each(function()
    saved_game = rawget(_G, "game")
    _G.game = nil
  end)

  after_each(function()
    _G.game = saved_game
  end)

  it("射线字段缺失或相机异常时返回 nil", function()
    assert.is_nil(MainHudItemBarAim.default_resolve_aim_target(nil, 5), "pos 为空")
    install_camera(function() error("camera down") end)
    assert.is_nil(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5), "相机抛错")
    install_camera(nil)
    assert.is_nil(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5), "射线为空")
    install_camera({ Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ hit = { Position = { x = 1, y = 1, z = 1 } } })
    assert.is_nil(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5), "缺 Origin")
  end)

  it("物理命中点优先于地面交点", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ hit = { Position = { x = 1, y = 2, z = 3 } } })
    assert_vec3(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5),
      { x = 1, y = 2, z = 3 }, "物理命中")
  end)

  it("物理服务或 Raycast 缺失时按地面交点回退", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ absent = true })
    assert_vec3(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5),
      { x = 0, y = 5, z = 0 }, "物理服务缺失")
    install_physics({ no_raycast = true })
    assert_vec3(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5),
      { x = 0, y = 5, z = 0 }, "Raycast 缺失")
  end)

  it("命中点非法时按地面交点回退", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ hit = {} })
    assert_vec3(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5),
      { x = 0, y = 5, z = 0 }, "命中点非法")
  end)

  it("Raycast 返回 false 时按地面交点回退", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ hit = false })
    assert_vec3(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5),
      { x = 0, y = 5, z = 0 }, "Raycast false")
  end)

  it("Raycast 抛错时安全返回 nil", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ throws = true })
    assert.is_nil(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5), "物理抛错")
  end)

  it("地面高度非法、方向不向下或交点 t<=0 时返回 nil", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ absent = true })
    assert.is_nil(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 0 / 0), "地面高度非法")

    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 1, y = 0, z = 0 } })
    install_physics({ absent = true })
    assert.is_nil(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 5), "方向不向下")

    install_camera({ Origin = { x = 0, y = 5, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ absent = true })
    assert.is_nil(MainHudItemBarAim.default_resolve_aim_target({ x = 0, y = 0 }, 10), "交点在射线背后")
  end)
end)

describe("Behavior.read_player_origin", function()
  local function make_self(opts)
    local store = {
      position = { now = function() return opts.pos end },
      local_character = { now = function() return opts.character end },
    }
    local self = { ctx = { store = store, services = opts.services or {} } }
    setmetatable(self, { __index = Behavior })
    return self
  end

  it("store 已有 position 与 character 时原样返回", function()
    local pos = { x = 1, y = 2, z = 3 }
    local character = { id = "c1" }
    local pos_out, char_out = Behavior.read_player_origin(make_self({ pos = pos, character = character }))
    assert.equals(pos, pos_out)
    assert.equals(character, char_out)
  end)

  it("store 无角色时从 services.local_character 回退", function()
    local character = { id = "from-service" }
    local pos_out, char_out = Behavior.read_player_origin(make_self({
      pos = { x = 0, y = 0, z = 0 },
      character = nil,
      services = { local_character = function() return character end },
    }))
    assert.equals(character, char_out)
    assert.is_not_nil(pos_out)
  end)

  it("store 无 position 时读取角色 Position", function()
    local character = { Position = { x = 4, y = 5, z = 6 } }
    local pos_out, char_out = Behavior.read_player_origin(make_self({ pos = nil, character = character }))
    assert_vec3(pos_out, { x = 4, y = 5, z = 6 }, "角色 Position")
    assert.equals(character, char_out)
  end)

  it("角色 Position 抛错或非法时返回 nil position", function()
    local throwing = {}
    setmetatable(throwing, { __index = function() error("destroyed") end })
    local pos_out = Behavior.read_player_origin(make_self({ pos = nil, character = throwing }))
    assert.is_nil(pos_out)

    local invalid = { Position = { x = 1 } }
    local pos_out2 = Behavior.read_player_origin(make_self({ pos = nil, character = invalid }))
    assert.is_nil(pos_out2)
  end)

  it("position 已存在时不读取角色 Position", function()
    local called = false
    local character = setmetatable({}, { __index = function()
      called = true
      error("should not read")
    end })
    local pos = { x = 9, y = 8, z = 7 }
    local pos_out = Behavior.read_player_origin(make_self({ pos = pos, character = character }))
    assert.equals(pos, pos_out)
    assert.is_false(called)
  end)
end)

describe("water_zone_at 经 resolve_landing_target", function()
  local saved_game, saved_zones

  before_each(function()
    saved_game = rawget(_G, "game")
    _G.game = nil
    saved_zones = GameCfg.Water and GameCfg.Water.Zones or nil
    if GameCfg.Water ~= nil then GameCfg.Water.Zones = {} end
  end)

  after_each(function()
    _G.game = saved_game
    if GameCfg.Water ~= nil then GameCfg.Water.Zones = saved_zones end
  end)

  it("命中水区时写 SurfaceY，未命中时保留命中高度", function()
    GameCfg.Water.Zones = { { Center = { x = 10, y = 0, z = 0 }, HalfX = 5, HalfZ = 5, SurfaceY = 7 } }
    install_center_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ hit = { Position = { x = 10, y = 1, z = 0 } } })
    assert_vec3(Behavior.resolve_landing_target(make_resolve_self({ x = 0, y = 1, z = 0 }, nil), nil),
      { x = 10, y = 7, z = 0 }, "水区 SurfaceY")

    GameCfg.Water.Zones = { { Center = { x = 10, y = 0, z = 0 }, HalfX = 5, HalfZ = 5, SurfaceY = 7 } }
    install_physics({ hit = { Position = { x = 30, y = 3, z = 0 } } })
    assert_vec3(Behavior.resolve_landing_target(make_resolve_self({ x = 0, y = 3, z = 0 }, nil), nil),
      { x = 20, y = 3, z = 0 }, "水区外保留高度并钳制")
  end)

  it("HalfXZ 回退生效，Center 非法时忽略该区", function()
    GameCfg.Water.Zones = { { Center = { x = 2, y = 0, z = 2 }, HalfXZ = 3, SurfaceY = 9 } }
    install_center_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ hit = { Position = { x = 3, y = 1, z = 3 } } })
    assert_vec3(Behavior.resolve_landing_target(make_resolve_self({ x = 0, y = 1, z = 0 }, nil), nil),
      { x = 3, y = 9, z = 3 }, "HalfXZ 回退")

    GameCfg.Water.Zones = { { Center = nil, HalfXZ = 3, SurfaceY = 9 } }
    install_physics({ hit = { Position = { x = 3, y = 4, z = 3 } } })
    assert_vec3(Behavior.resolve_landing_target(make_resolve_self({ x = 0, y = 4, z = 0 }, nil), nil),
      { x = 3, y = 4, z = 3 }, "非法 Center 忽略")
  end)
end)

describe("Behavior.mount_aim_overlay", function()
  local saved_primitives

  before_each(function()
    saved_primitives = {}
    for _, key in ipairs({ "scene_node_at", "image", "label", "capsule", "tween_fade_in", "safe_write" }) do
      saved_primitives[key] = Primitives[key]
    end
  end)

  after_each(function()
    for key, value in pairs(saved_primitives) do Primitives[key] = value end
  end)

  local function stub_primitives(indicator)
    local calls = { images = {}, labels = {}, capsules = {}, writes = {} }
    Primitives.scene_node_at = function(_, _, _, name)
      assert.equals("ThrowLandingIndicator", name)
      return indicator
    end
    Primitives.image = function(_, _, props) calls.images[#calls.images + 1] = props end
    Primitives.label = function(_, _, props) calls.labels[#calls.labels + 1] = props end
    Primitives.capsule = function(_, _, props) calls.capsules[#calls.capsules + 1] = props end
    Primitives.tween_fade_in = function() end
    Primitives.safe_write = function(_, key, value)
      calls.writes[#calls.writes + 1] = { key = key, value = value }
    end
    return calls
  end

  local function make_self(opts)
    local self = {
      resolution = { x = 1920, y = 1080 },
      ctx = { root_node = { id = "root" } },
      aim_target = state(opts.target),
    }
    self.notify = function(message) self.notified = message end
    if opts.layout_sig ~= nil then self.layout_sig = state(opts.layout_sig) end
    setmetatable(self, { __index = Behavior })
    return self
  end

  it("指示器存在时建立环/中心/文字并在 effect 中回写位置", function()
    local indicator = { id = "indicator" }
    local calls = stub_primitives(indicator)
    local ps = { effects = {} }
    function ps:effect(name, fn) self.effects[name] = fn end

    local self = make_self({ target = { x = 1, y = 2, z = 3 } })
    Behavior.mount_aim_overlay(self, ps)

    assert.equals(2, #calls.images)
    assert.equals(indicator, calls.images[1].parent)
    assert.equals(indicator, calls.images[2].parent)
    assert.equals(indicator, calls.labels[1].parent)
    assert.equals("爆炸落点", calls.labels[1].text)
    assert.equals(1, #calls.capsules)
    ps.effects.ThrowLandingSync({ d = function(_, target_state) return target_state:now() end })
    assert.equals("Position", calls.writes[1].key)
    assert_vec3(calls.writes[1].value, { x = 1, y = 2.15, z = 3 }, "指示器位置")
    assert.equals("Visible", calls.writes[2].key)
    assert.is_true(calls.writes[2].value)
    assert.equals("拖动调整落点，松开手指投掷", self.notified)
  end)

  it("指示器为空时仍建横幅但不建落点节点", function()
    local calls = stub_primitives(nil)
    local ps = { effects = {} }
    function ps:effect(name, fn) self.effects[name] = fn end
    local self = make_self({ target = nil })
    Behavior.mount_aim_overlay(self, ps)
    assert.equals(0, #calls.images)
    assert.equals(0, #calls.writes)
    assert.equals(1, #calls.capsules)
    assert.equals(1, #calls.labels)
    ps.effects.ThrowLandingSync({ d = function(_, target_state) return target_state:now() end })
    assert.equals(0, #calls.writes)
  end)

  it("布局提示存在时横幅跟随提示位置", function()
    local calls = stub_primitives(nil)
    local hint = { x = 100, y = 200 }
    local self = make_self({ target = nil, layout_sig = { rects = { hint_secondary = hint } } })
    local ps = { effects = {} }
    function ps:effect(name, fn) self.effects[name] = fn end
    Behavior.mount_aim_overlay(self, ps)
    assert.same({ x = hint.x, y = hint.y, w = 440, h = 48 }, calls.capsules[1].rect)
  end)
end)

describe("Behavior.tick_press", function()
  local function make_self(opts)
    local self = {
      ctx = { store = { hud_visible = state(opts.hud ~= false) } },
      backpack_open = state(opts.backpack == true),
      press_active = state(opts.press_active == true),
      slot_press = opts.press,
      calls = {},
    }
    function self:is_explosive_slot(_)
      self.calls[#self.calls + 1] = "is_explosive"
      return opts.explosive ~= false
    end
    function self:now_sec() return opts.now end
    function self:enter_throw_aim(press)
      self.calls[#self.calls + 1] = "enter"
      self.entered = press
    end
    function self:refresh_aim_target(pos)
      self.calls[#self.calls + 1] = "refresh"
      self.refreshed = pos
    end
    setmetatable(self, { __index = Behavior })
    return self
  end

  local function make_press(opts)
    local press = {
      index = 1,
      aiming = opts.aiming == true,
      pos = opts.pos or { x = 1, y = 2 },
    }
    press.gesture = {
      updates = 0,
      update = function()
        press.gesture.updates = press.gesture.updates + 1
        return opts.update == true
      end,
      canceled = false,
      move = function() end,
      finish = function() return "tap" end,
    }
    return press
  end

  it("无按压、关屏或背包展开时关闭 press_active", function()
    local a = make_self({ press = nil, press_active = true })
    Behavior.tick_press(a)
    assert.is_false(a.press_active:now())

    local b = make_self({ press = make_press({}), hud = false, press_active = true })
    Behavior.tick_press(b)
    assert.is_false(b.press_active:now())

    local c = make_self({ press = make_press({}), backpack = true, press_active = true })
    Behavior.tick_press(c)
    assert.is_false(c.press_active:now())
  end)

  it("非爆炸物或时钟缺失时不误进入瞄准态", function()
    local a = make_self({ press = make_press({}), explosive = false, now = 10, press_active = true })
    Behavior.tick_press(a)
    assert.is_false(a.press_active:now())
    assert.is_nil(a.entered)

    local b = make_self({ press = make_press({}), now = nil, press_active = true })
    Behavior.tick_press(b)
    assert.is_true(b.press_active:now())
    assert.is_nil(b.entered)
  end)

  it("未瞄准且手势到阈值进入瞄准态，未到阈值保持", function()
    local a = make_self({ press = make_press({ update = true }), now = 10 })
    Behavior.tick_press(a)
    assert.equals(a.slot_press, a.entered)

    local b = make_self({ press = make_press({ update = false }), now = 10 })
    Behavior.tick_press(b)
    assert.is_nil(b.entered)
  end)

  it("已瞄准时逐帧刷新落点", function()
    local press = make_press({ aiming = true, pos = { x = 8, y = 9 } })
    local self = make_self({ press = press, now = 10 })
    Behavior.tick_press(self)
    assert.equals(press.pos, self.refreshed)
    assert.is_nil(self.entered)
  end)
end)
