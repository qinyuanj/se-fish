-- main_hud_item_bar_aim.fallback_throw_target 的行为契约测试（拆分重构前先钉住外部行为）。
-- 失败方式先列：
--   1. 相机中心射线命中物理地面时未返回命中点或高度被改写；
--   2. 射线未命中且方向可读时未按水平归一化方向回退到 range 处；
--   3. 相机服务不可用/抛错时未按角色朝向回退；
--   4. 角色朝向读取抛错或水平分量为零时未返回 nil；
--   5. 命中点超出Throw.Range 时未按射程钳制；
--   6. 起点非法（nil 或缺少 y）时未返回 nil；
--   7. 相机方向水平分量为零且角色朝向也不可用时未返回 nil。
-- 说明：这是纯内部拆分，现有实现已具备上述行为；用例作为 characterization 基线，
--       在改动前后都必须通过。若强行制造红灯只能先故意改坏代码，属于假测试，故不做。

local GameCfg = require("common.game_cfg")
local MainHudItemBarAim = require("client.views.main_hud_item_bar_aim")

local Behavior = MainHudItemBarAim.Behavior
local RANGE = GameCfg.Ability.Throw.Range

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

local function make_self(origin, character)
  local store = {
    position = { now = function() return origin end },
    local_character = { now = function() return character end },
  }
  local self = {
    ctx = { store = store, services = {} },
    resolve_aim_target = function() return nil end,
  }
  setmetatable(self, { __index = Behavior })
  return self
end

describe("main_hud_item_bar_aim fallback_throw_target 行为", function()
  local saved_game, saved_zones

  before_each(function()
    saved_game = rawget(_G, "game")
    saved_zones = GameCfg.Water and GameCfg.Water.Zones or nil
    if GameCfg.Water ~= nil then
      GameCfg.Water.Zones = {}
    end
  end)

  after_each(function()
    _G.game = saved_game
    if GameCfg.Water ~= nil then
      GameCfg.Water.Zones = saved_zones
    end
  end)

  local function install_camera(ray)
    local calls = {}
    _G.game = {
      GetService = function(_, name)
        if name == "CameraService" then
          return {
            ViewportPointToRay = function(_, x, y)
              calls[#calls + 1] = { x, y }
              return ray
            end,
          }
        end
        return nil
      end,
    }
    return calls
  end

  local function install_physics(hit)
    local calls = {}
    _G.game = _G.game or {}
    local get_service = _G.game.GetService
    _G.game.GetService = function(self, name)
      if name == "PhysicsService" then
        return {
          Raycast = function(_, origin, direction, params)
            calls[#calls + 1] = { origin = origin, direction = direction, params = params }
            return hit
          end,
        }
      end
      return get_service(self, name)
    end
    return calls
  end

  it("相机射线命中时返回命中点且保留命中高度", function()
    local calls = install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = -1, z = 0 } })
    install_physics({ Position = { x = 5, y = 5, z = 6 } })
    local self = make_self({ x = 0, y = 5, z = 0 }, nil)
    local target = Behavior.resolve_landing_target(self, nil)
    assert_vec3(target, { x = 5, y = 5, z = 6 }, "相机射线命中")
    assert.same({ 0.5, 0.5 }, calls[1], "相机视口中心参数")
  end)

  it("射线未命中时按相机方向水平归一化回退到 range", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 3, y = 0, z = 4 } })
    install_physics(nil)
    local self = make_self({ x = 0, y = 5, z = 0 }, nil)
    local target = Behavior.resolve_landing_target(self, nil)
    assert_vec3(target, { x = 12, y = 5, z = 16 }, "相机方向回退")
    assert.is_true(math.abs(math.sqrt(target.x * target.x + target.z * target.z) - RANGE) < 1e-6)
  end)

  it("相机服务抛错时按角色朝向回退到 range", function()
    _G.game = {
      GetService = function(_, name)
        if name == "CameraService" then error("camera unavailable") end
        return nil
      end,
    }
    local character = { Rotation = { GetForward = function() return { x = 0, y = 0, z = 1 } end } }
    local self = make_self({ x = 0, y = 5, z = 0 }, character)
    local target = Behavior.resolve_landing_target(self, nil)
    assert_vec3(target, { x = 0, y = 5, z = RANGE }, "角色朝向回退")
  end)

  it("角色朝向读取抛错时返回 nil", function()
    _G.game = nil
    local character = { Rotation = { GetForward = function() error("rotation unavailable") end } }
    local self = make_self({ x = 0, y = 5, z = 0 }, character)
    assert.is_nil(Behavior.resolve_landing_target(self, nil), "朝向读取抛错应安全返回 nil")
  end)

  it("相机方向与角色朝向水平分量均为零时返回 nil", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 0, y = 0, z = 0 } })
    install_physics(nil)
    local character = { Rotation = { GetForward = function() return { x = 0, y = 0, z = 0 } end } }
    local self = make_self({ x = 0, y = 5, z = 0 }, character)
    assert.is_nil(Behavior.resolve_landing_target(self, nil), "零水平方向应安全返回 nil")
  end)

  it("命中点超出射程时钳制到 Throw.Range", function()
    install_camera({ Origin = { x = 0, y = 10, z = 0 }, Direction = { x = 1, y = 0, z = 0 } })
    install_physics({ Position = { x = 1000, y = 5, z = 0 } })
    local self = make_self({ x = 0, y = 5, z = 0 }, nil)
    local target = Behavior.resolve_landing_target(self, nil)
    assert_vec3(target, { x = RANGE, y = 5, z = 0 }, "射程钳制")
    assert.is_true(math.sqrt(target.x * target.x + target.z * target.z) <= RANGE + 1e-6)
  end)

  it("非法起点返回 nil", function()
    _G.game = nil
    local invalid = make_self({ x = 1, z = 2 }, nil)
    assert.is_nil(Behavior.resolve_landing_target(invalid, nil), "缺少 y 的起点应返回 nil")
    local absent = make_self(nil, nil)
    assert.is_nil(Behavior.resolve_landing_target(absent, nil), "nil 起点应返回 nil")
  end)
end)
