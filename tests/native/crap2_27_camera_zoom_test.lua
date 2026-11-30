-- 相机距离投影（camera_zoom_view）拆分后的行为覆盖。
-- 失败方式先列：
--   1. preset / 角色属性 / 体型基准任一合法时算不出目标距离，或非法值（NaN、0、负、非数字）被当成有效距离写进相机；
--   2. 相机换绑、玩家手动改距、TrackingUnit 不归属本角色时仍强行覆写距离，让权后不停止；
--   3. 释放时未恢复换绑瞬间的原始距离，或相机读取抛错时未安全清空字段；
--   4. 刷新抛错时逐帧刷屏打印，错误恢复后未清空去重记录。

local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local CameraZoomView = require("client.views.camera_zoom_view")
local BodyScale = require("common.body_scale")
local GameCfg = require("common.game_cfg")

-- 属性路径的期望值：raw / 体型基准 → 归一到 [Base, Max] → 乘回基准。
local function expected_distance(raw)
  return BodyScale.derive(BodyScale.sanitize(raw / GameCfg.Ability.BodyScale.CameraDistance)).CameraDistance
end

describe("相机距离投影控制器（camera_zoom_view 拆分后）", function()
  it("preset 优先直写，目标未变不重复赋值，属性路径按体型基准换算并夹取", function()
    local char = {
      Name = "Hero",
      CameraDistance = 26,
      GetAttribute = function(self) return self.CameraDistance end,
    }
    local camera = { Distance = 8, TrackingUnit = char }
    local ctrl = CameraZoomView.new_controller()

    -- 1) preset 合法：直接写入，并记住自己写下的值
    assert.is_true(ctrl:refresh(char, camera, 26))
    assert.equals(26, camera.Distance)
    assert.equals(26, ctrl.last_distance)
    assert.equals(8, ctrl.original_distance)

    -- 2) 目标未变：不产生第二次写入
    local writes = 0
    local watched = setmetatable({ Distance = 26, TrackingUnit = char }, {
      __newindex = function(self, key, value)
        writes = writes + 1
        rawset(self, key, value)
      end,
    })
    assert.is_true(ctrl:refresh(char, watched, 26))
    assert.equals(26, ctrl.last_distance)
    assert.equals(0, writes)

    -- 3) 属性路径：低于基准的归一化值夹到 BodyScale.Base
    char.CameraDistance = 6.5
    assert.is_true(ctrl:refresh(char, watched, nil))
    assert.equals(expected_distance(6.5), watched.Distance)
    assert.equals(13, watched.Distance)

    -- 4) 属性路径：超上限的归一化值夹到 BodyScale.Max
    char.CameraDistance = 999
    assert.is_true(ctrl:refresh(char, watched, nil))
    assert.equals(expected_distance(999), watched.Distance)
    assert.equals(39, watched.Distance)

    -- 5) 释放：距离仍是自己写下的值 → 恢复换绑瞬间的原始距离并清空字段
    ctrl:release()
    assert.equals(26, watched.Distance)
    assert.is_nil(ctrl.camera)
    assert.is_nil(ctrl.character)
    assert.is_nil(ctrl.last_distance)
    assert.is_nil(ctrl.original_distance)
    assert.is_nil(ctrl.yielded)
  end)

  it("非法输入一律不写相机：角色/相机缺失、让权、属性抛错、属性非正、体型基准非法", function()
    local char = {
      Name = "Hero",
      CameraDistance = 26,
      GetAttribute = function(self) return self.CameraDistance end,
    }
    local camera = { Distance = 8, TrackingUnit = char }
    local ctrl = CameraZoomView.new_controller()

    -- 1) 角色缺失 → 拒绝；相机为 nil 同时覆盖换绑分支
    assert.is_false(ctrl:refresh(nil, camera, nil))
    assert.equals(camera, ctrl.camera)
    assert.is_nil(ctrl.character)
    assert.is_false(ctrl:refresh(char, nil, 26))
    assert.is_nil(ctrl.camera)
    assert.equals(char, ctrl.character)

    -- 2) preset 非法（NaN / 0 / 负 / 非数字）不算有效 preset，退回属性路径
    for _, bad in ipairs({ 0 / 0, 0, -3, "26" }) do
      assert.is_true(ctrl:refresh(char, camera, bad))
      assert.equals(26, camera.Distance)
    end

    -- 3) 属性读取抛错 / 非正 / 非有限 → 无目标距离，不写入
    local broken_attr = {
      Name = "Broken",
      GetAttribute = function() error("character-gone") end,
    }
    assert.is_false(ctrl:refresh(broken_attr, camera, nil))
    for _, bad in ipairs({ 0, -1, 0 / 0, math.huge }) do
      local odd = { Name = "Odd", CameraDistance = bad, GetAttribute = function(self) return self.CameraDistance end }
      assert.is_false(ctrl:refresh(odd, camera, nil))
    end

    -- 4) 属性缺失（nil）同样不写入
    local empty = { Name = "Empty", GetAttribute = function() return nil end }
    assert.is_false(ctrl:refresh(empty, camera, nil))

    -- 5) 体型基准非法（0 / 非有限）→ 不写入，恢复后按正常基准换算
    local saved_base = GameCfg.Ability.BodyScale.CameraDistance
    local ok, err = pcall(function()
      GameCfg.Ability.BodyScale.CameraDistance = 0
      assert.is_false(ctrl:refresh(char, camera, nil))
      GameCfg.Ability.BodyScale.CameraDistance = 0 / 0
      assert.is_false(ctrl:refresh(char, camera, nil))
      GameCfg.Ability.BodyScale.CameraDistance = saved_base
      assert.is_true(ctrl:refresh(char, camera, nil))
      assert.equals(expected_distance(26), camera.Distance)
    end)
    GameCfg.Ability.BodyScale.CameraDistance = saved_base
    if not ok then
      error(err, 0)
    end

    -- 6) 已让权后不再写入
    ctrl.yielded = true
    assert.is_false(ctrl:refresh(char, camera, 39))
    assert.equals(expected_distance(26), camera.Distance)
  end)

  it("相机被手动改距或 TrackingUnit 不归属本角色时让权，换绑新相机后重新接管", function()
    local char = { Name = "Hero", CameraDistance = 26 }
    local other = { Name = "Other" }
    local camera = { Distance = 8, TrackingUnit = char }
    local ctrl = CameraZoomView.new_controller()

    -- 1) TrackingUnit 指向别的角色 → 拒绝写入，也不让权
    camera.TrackingUnit = other
    assert.is_false(ctrl:refresh(char, camera, 26))
    assert.equals(8, camera.Distance)
    assert.is_nil(ctrl.yielded)
    camera.TrackingUnit = char

    -- 2) 首次正常写入
    assert.is_true(ctrl:refresh(char, camera, 26))
    assert.equals(26, camera.Distance)

    -- 3) 玩家手动改距 → 下一帧检测到并让权，恢复时不覆盖玩家数值
    camera.Distance = 12
    assert.is_false(ctrl:refresh(char, camera, 26))
    assert.is_true(ctrl.yielded)
    assert.equals(12, camera.Distance)
    assert.is_false(ctrl:refresh(char, camera, 39))
    assert.equals(12, camera.Distance)

    -- 4) 换绑新相机：以换绑瞬间距离为新基准，重新接管后按目标写入
    local next_camera = { Distance = 12, TrackingUnit = char }
    assert.is_true(ctrl:refresh(char, next_camera, 39))
    assert.equals(39, next_camera.Distance)
    assert.equals(12, ctrl.original_distance)
    assert.is_nil(ctrl.yielded)

    -- 5) 释放只恢复新相机的原始距离，旧相机保持玩家手动改后的 12
    ctrl:release()
    assert.equals(12, next_camera.Distance)
    assert.equals(12, camera.Distance)
  end)

  it("释放时相机读取抛错也安全清空字段", function()
    local gone = setmetatable({}, {
      __index = function(_, key)
        if key == "Distance" then error("camera-gone") end
        return nil
      end,
    })
    local ctrl = CameraZoomView.new_controller()
    ctrl.camera = gone
    ctrl.character = { Name = "Hero" }
    ctrl.last_distance = 26
    ctrl.original_distance = 8
    ctrl:release()
    assert.is_nil(ctrl.camera)
    assert.is_nil(ctrl.last_distance)
    assert.is_nil(ctrl.original_distance)

    -- 相机与距离都缺失时不进恢复分支
    local bare = CameraZoomView.new_controller()
    bare:release()
    assert.is_nil(bare.camera)
  end)

  it("挂载后刷新抛错只打印一次，错误恢复后清空去重记录", function()
    local store, writer = ClientStore.new({ initial_now = 0 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local char = { Name = "Hero", CameraDistance = 26 }
    local failing = true
    local broken = setmetatable({ Distance = 8 }, {
      __index = function(_, key)
        if key == "TrackingUnit" and failing then
          error("camera-broken")
        end
        return nil
      end,
    })

    local saved_print = _G.print
    local messages = {}
    _G.print = function(...)
      local parts = {}
      for index = 1, select("#", ...) do
        parts[index] = tostring((select(index, ...)))
      end
      messages[#messages + 1] = table.concat(parts, "\t")
    end

    local function refresh_failures()
      local count = 0
      for _, text in ipairs(messages) do
        if text:find("相机刷新失败", 1, true) ~= nil then
          count = count + 1
        end
      end
      return count
    end

    local ok, err = pcall(function()
      local view = RootView.mount(root_node, store, {
        hud = {
          CameraZoomView.spec({
            get_camera = function() return broken end,
          }),
        },
      })
      assert.is_nil(view.root.fault)

      -- 1) 连续两帧同一个错误文本 → 只打印一次
      writer:update_camera_target(char, 26)
      assert.equals(1, refresh_failures())
      writer:step_clock(0.016, 0.016)
      assert.equals(1, refresh_failures())

      -- 2) 错误消失后清空去重记录，下次再错仍会打印
      failing = false
      writer:step_clock(0.016, 0.032)
      assert.equals(1, refresh_failures())
      failing = true
      writer:step_clock(0.016, 0.048)
      assert.equals(2, refresh_failures())

      view:dispose()
    end)

    _G.print = saved_print
    if not ok then
      error(err, 0)
    end
  end)
end)
