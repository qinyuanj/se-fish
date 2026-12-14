-- #297-B 客户端 ClientStore 状态聚合与 Spoke 相机距离投影测试（取代旧 LocalAttr）。
-- 失败方式先列：
--   1. ClientStore.vitals / coin / camera_distance 未深冻结只读或漏同步 ItemBarState.coin → 视图篡改或金币漂移；
--   2. 玩家属性信号连接未随 bind_host:dispose() 断开 → 重复绑定/重连监听泄漏；
--   3. 相机在他人/玩家手动改距后仍强制覆写，或角色更换/视图销毁后未恢复原始距离 → 相机抢权与残留。

local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local ClientStore = require("client.store.client_store")
local CameraZoomView = require("client.views.camera_zoom")

describe("ClientStore 属性汇聚与 CameraZoomView（#297-B）", function()
  it("ClientStore 深冻结汇聚 vitals / coin / local_character / camera_distance 且在 dispose 后零残留", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    for _, val in ipairs({ store.vitals.set, store.coin.set, store.camera_distance.set, store.local_character.set }) do
      assert.is_nil(val)
    end
    assert.has_error(function() store.vitals:now().health = 1 end)

    local attrs = { Health = 240, MaxHealth = 300, Hunger = 80, MaxHunger = 100, Coin = 15 }
    local attr_signals, remote_events, heartbeat = {}, {}, Eui.Signal()
    local player, character = { Name = "LocalPlayer" }, { Name = "Hero", CameraDistance = 26 }

    local binding = writer:bind_host({
      get_re = function(name)
        remote_events[name] = remote_events[name] or { OnClientEvent = Eui.Signal() }
        return remote_events[name]
      end,
      heartbeat = heartbeat,
      get_server_time = function() return 11 end,
      get_local_player = function() return player end,
      get_local_character = function() return character end,
      read_player_attr = function(_, key) return attrs[key] end,
      read_char_attr = function(char, key) return char[key] end,
      get_player_attr_signal = function(_, key)
        attr_signals[key] = attr_signals[key] or Eui.Signal()
        return attr_signals[key]
      end,
    })

    local v = store.vitals:now()
    assert.same({ health = 240, max_health = 300, hunger = 80, max_hunger = 100 }, {
      health = v.health, max_health = v.max_health, hunger = v.hunger, max_hunger = v.max_hunger,
    })
    assert.equals(15, store.coin:now())
    assert.equals(1, attr_signals.Coin:Count())
    assert.equals(1, attr_signals.Health:Count())

    attrs.Health, attrs.Hunger = 180, 45
    attr_signals.Health:Fire()
    assert.equals(180, store.vitals:now().health)
    assert.equals(45, store.vitals:now().hunger)

    attrs.Coin = 99
    attr_signals.Coin:Fire()
    assert.equals(99, store.coin:now())

    -- ItemBarState.coin 同步汇聚后，后续 Health/Hunger 信号不得回退 store.coin
    remote_events.ItemBarState.OnClientEvent:Fire({ slots = {}, coin = 250 })
    assert.equals(250, store.coin:now())

    attrs.Hunger = 44
    attr_signals.Hunger:Fire()
    assert.equals(44, store.vitals:now().hunger)
    assert.equals(250, store.coin:now())

    attrs.Health = 175
    attr_signals.Health:Fire()
    assert.equals(175, store.vitals:now().health)
    assert.equals(250, store.coin:now())

    -- Heartbeat 同步 local_character 与归一化 camera_distance（钳制 39，NaN -> nil）
    heartbeat:Fire(0.016)
    assert.equals(character, store.local_character:now())
    assert.equals(26, store.camera_distance:now())

    character.CameraDistance = 999
    heartbeat:Fire(0.016)
    assert.equals(39, store.camera_distance:now())

    character.CameraDistance = 0 / 0
    heartbeat:Fire(0.016)
    assert.is_nil(store.camera_distance:now())

    binding:dispose()
    assert.equals(0, heartbeat:Count())
    assert.equals(0, attr_signals.Coin:Count())
    assert.equals(0, attr_signals.Health:Count())
  end)

  it("CameraZoomView 挂载到 RootView：跟随角色缩放、检测手动改距让权、角色切换与销毁时恢复原始距离", function()
    local first_char, second_char = { Name = "CharA" }, { Name = "CharB" }
    local camera = { Distance = 8, TrackingUnit = first_char }
    local env = Host.mount({ initial_now = 0, hud = { CameraZoomView.spec({ get_camera = function() return camera end }) } })

    env.writer:update_camera_target(first_char, 52)
    assert.equals(39, camera.Distance)

    camera.Distance = 12
    env:step(0.016, 0.016)
    assert.equals(12, camera.Distance)
    env.writer:update_camera_target(first_char, 26)
    assert.equals(12, camera.Distance)

    camera.TrackingUnit = second_char
    env.writer:update_camera_target(second_char, 26)
    assert.equals(26, camera.Distance)

    env.root:Destroy()
    assert.is_false(env.view.is_alive:now())
    assert.equals(12, camera.Distance)
  end)

  it("CameraZoomView 仅在活跃 Phase 内订阅 on_frame，关屏、无角色或让权后停止逐帧空转", function()
    local char = { Name = "Hero" }
    local camera, camera_reads = { Distance = 8, TrackingUnit = char }, 0
    local env = Host.mount({
      initial_now = 0,
      hud = { CameraZoomView.spec({ get_camera = function() camera_reads = camera_reads + 1 return camera end }) },
    })

    local reads_init = camera_reads
    env:step(0.016, 0.016)
    env:step(0.016, 0.032)
    assert.equals(reads_init, camera_reads)

    env.writer:update_camera_target(char, 26)
    assert.equals(26, camera.Distance)
    env.writer:set_hud_visible(false)
    local reads_hidden = camera_reads
    env:step(0.016, 0.048)
    env:step(0.016, 0.064)
    assert.equals(reads_hidden, camera_reads)

    env.writer:set_hud_visible(true)
    camera.Distance = 15
    env:step(0.016, 0.080)
    local reads_yielded = camera_reads
    env:step(0.016, 0.096)
    env:step(0.016, 0.112)
    assert.equals(reads_yielded, camera_reads)
    env:dispose()
  end)
end)
