-- §08 双向摆渡与跨区通行验收条款黑盒行为测试（8-11 ~ 8-17, 8-28 ~ 8-33）
local ModuleCache = require("tests.support.module_cache")
local Eui = require("tests.support.eui_double")

local function vec(x, y, z)
  return { x = x, y = y, z = z }
end

local function signal()
  local slots = {}
  return {
    Connect = function(_, fn)
      slots[#slots + 1] = fn
      return { Disconnect = function() end }
    end,
    Fire = function(_, ...)
      local result
      for _, fn in ipairs(slots) do result = fn(...) end
      return result
    end,
  }
end

local function new_player(user_id, x, y, z)
  local player = { UserId = user_id, teleports = 0, attrs = {} }
  player.CharacterAdded = signal()
  player.CharacterRemoving = signal()
  player.Character = {
    Position = vec(x, y, z),
    Size = { y = 2 },
    Controller = { Health = 100 },
    SetPosition = function(self, pos)
      self.Position = pos
      player.teleports = player.teleports + 1
    end,
  }
  player.SetAttribute = function(self, key, value) self.attrs[key] = value end
  return player
end

describe("§08 双向摆渡与跨区通行", function()
  local env
  local restore

  before_each(function()
    restore = {
      game = rawget(_G, "game"),
      Vector2 = rawget(_G, "Vector2"),
      Vector3 = rawget(_G, "Vector3"),
      Color = rawget(_G, "Color"),
      REUtilG = rawget(_G, "REUtil"),
      modules = {},
    }
    for name, value in pairs(package.loaded) do
      if name == "common.rules.game_cfg" or name == "common.host.re_util"
        or name == "server.rules.player_data" or name == "server.runtime.server_runtime"
        or name:match("^server%.gameplay%.") or name:match("^server%.host%.") then
        restore.modules[name] = value
        package.loaded[name] = nil
      end
    end

    env = {
      now = 100, sent = {}, broadcasts = {}, events = {}, values = {},
      write_failure = false,
    }
    env.cfg, env.snap = require("tests.support.zone_fixtures").load()
    env.cfg.Debug = { Enabled = false }
    env.routes = env.cfg.Ferry.Routes
    env.route = env.routes[1]
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector3 = { New = vec }
    _G.Color = { New = function(...) return { ... } end }

    package.loaded["server.rules.player_data"] = nil
    env.PlayerDataClass = require("server.rules.player_data")
    env.anchors = {}
    for _, scene in pairs(env.snap.Zones) do
      for _, entity in ipairs(scene.Entities) do
        if entity.role == "Ferry" then
          env.anchors[entity.Name] = { Position = vec(entity.Position.x, entity.Position.y, entity.Position.z) }
        end
      end
    end

    local boat = env.anchors[env.route.Outbound.AnchorName].Position
    local safe_spot = env.snap.Zones[env.cfg.Zones[1].Id].SafeSpot
    env.players = {
      new_player(1, boat.x, boat.y, boat.z),
      new_player(2, boat.x + 1, boat.y, boat.z + 1.5),
      new_player(3, safe_spot.x, safe_spot.y, safe_spot.z),
    }
    env.data = {}
    for _, player in ipairs(env.players) do
      env.data[player.UserId] = env.PlayerDataClass.new(player, function() end, { zone_snapshot = env.snap })
      env.data[player.UserId]:init()
    end

    local re_stub = {
      get_re = function(_, name)
        env.sent[name] = env.sent[name] or {}
        if not env.events[name] then
          env.events[name] = {
            OnServerEvent = signal(),
            FireClient = function(_, player, payload)
              env.sent[name][#env.sent[name] + 1] = { userId = player.UserId, payload = payload }
            end,
            FireAllClients = function(_, payload)
              if name == "FerryState" then env.broadcasts[#env.broadcasts + 1] = payload end
            end,
          }
        end
        return env.events[name]
      end,
      check_recd = function() return false end,
    }
    package.loaded["common.host.re_util"] = re_stub
    _G.REUtil = re_stub
    package.loaded["server.host.player_data_host"] = {
      get_data_inst = function(_, player) return env.data[player.UserId] end,
      send_item_bar = function() end,
    }

    env.mgr = {}
    env.mgr.World = { GetServerTime = function() return env.now end }
    env.mgr.Interact = {
      find_anchor = function(_, name) return env.anchors[name] end,
      in_range = function(_, player, point)
        local anchor = env.anchors[point.AnchorName]
        local pos = player.Character and player.Character.Position
        if not anchor or not pos then return nil end
        local dx, dz = pos.x - anchor.Position.x, pos.z - anchor.Position.z
        if math.sqrt(dx * dx + dz * dz) > point.Radius + point.Slack then return nil end
        return anchor
      end,
    }
    env.mgr.player_data = package.loaded["server.host.player_data_host"]
    env.store = {
      GetAsync = function(_, key) return env.values[key] end,
      UpdateAsync = function(_, key, transform)
        if env.write_failure then error("write-failed") end
        local value = transform(env.values[key])
        if value then env.values[key] = value end
        return value
      end,
    }
    _G.game = {
      GetService = function(_, name)
        if name == "Task" then return { Spawn = function(_, fn) fn() end, Wait = function() end } end
        if name == "World" then return env.mgr.World end
        if name == "Players" then return { GetPlayers = function() return env.players end } end
        if name == "DataStoreService" then return { GetDataStore = function() return env.store end } end
      end,
    }

    env.save = assert(ModuleCache.loadfile("server/host/save_host.lua"))()
    env.save.zone_snapshot = env.snap
    env.mgr.Save = env.save
    for _, player in ipairs(env.players) do env.save:load_into(player, env.data[player.UserId]) end

    local ServerRuntime = require("server.runtime.server_runtime")
    env.runtime = ServerRuntime.new({
      initial_now = env.now,
      zones = env.cfg.Zones,
      zone_snapshot = env.snap,
      remote = re_stub,
      player_data = env.mgr.player_data,
      save = env.save,
      interact = env.mgr.Interact,
      players_service = _G.game:GetService("Players"),
      world_service = env.mgr.World,
      on_item_bar_state = function() end,
      bind_ferry_action = function(dispatch)
        re_stub:get_re("FerryAction").OnServerEvent:Connect(function(player, payload)
          return dispatch(player, payload)
        end)
      end,
    })
    function env.mgr:update()
      local dt = math.max(0, env.now - env.runtime.clock.now())
      env.runtime:step(dt, env.now)
    end
    function env.mgr:handle(player, payload)
      self:update()
      return re_stub:get_re("FerryAction").OnServerEvent:Fire(player, payload) == true
    end
    function env.mgr:on_player_added(player)
      self:update()
      env.runtime:on_player_added(player)
      env.runtime:on_save_ready(player, env.data[player.UserId])
    end
    function env.mgr:on_player_removing(player)
      env.runtime:on_player_removing(player)
    end
    env.runtime:start()
    env.runtime:mark_started()
    for _, player in ipairs(env.players) do env.mgr:on_player_added(player) end
  end)

  after_each(function()
    if env and env.runtime then env.runtime:shutdown() end
    for name in pairs(package.loaded) do
      if name == "common.rules.game_cfg" or name == "common.host.re_util"
        or name == "server.rules.player_data" or name == "server.runtime.server_runtime"
        or name:match("^server%.gameplay%.") or name:match("^server%.host%.") then
        package.loaded[name] = nil
      end
    end
    if restore then
      for name, value in pairs(restore.modules) do package.loaded[name] = value end
      _G.game = restore.game
      _G.Vector2 = restore.Vector2
      _G.Vector3 = restore.Vector3
      _G.Color = restore.Color
      _G.REUtil = restore.REUtilG
    end
    env = nil
    restore = nil
  end)

  local function last_reply(user_id)
    local list = env.sent.FerryResult or {}
    for index = #list, 1, -1 do
      if list[index].userId == user_id then return list[index].payload end
    end
    return nil
  end

  local function stand_at(user_id, anchor_name, dx, dz)
    local anchor = assert(env.anchors[anchor_name])
    env.players[user_id].Character.Position = vec(
      anchor.Position.x + (dx or 0), anchor.Position.y, anchor.Position.z + (dz or 0)
    )
  end

  local function board(user_id, seq, route, extra)
    route = route or env.route
    local payload = { action = "Board", route_id = route.Id, seq = seq }
    if type(extra) == "table" then
      for k, v in pairs(extra) do payload[k] = v end
    end
    return env.mgr:handle(env.players[user_id], payload)
  end

  local function back(user_id, seq, route, extra)
    route = route or env.route
    local payload = { action = "Return", route_id = route.Id, seq = seq }
    if type(extra) == "table" then
      for k, v in pairs(extra) do payload[k] = v end
    end
    return env.mgr:handle(env.players[user_id], payload)
  end

  it("条款 8-11、8-12、8-29 与 8-30：去程交 1 张票触发 5 秒倒计时，搭便船者同船搬运且只搬运一次并记录到达", function()
    assert.equals(5, env.route.Outbound.CountdownSec)
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.equals(0, env.data[2]:item_count(env.route.Outbound.Ticket))

    -- 玩家 1 交票，玩家 2 无票在船上，玩家 3 在远处安全点
    assert.is_true(board(1, 1))
    assert.equals(0, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.equals("countdown", env.broadcasts[#env.broadcasts].phase)
    assert.equals(5, env.broadcasts[#env.broadcasts].seconds)

    -- 4 秒时仍未搬运
    env.now = env.now + 4
    env.mgr:update()
    assert.equals(0, env.players[1].teleports)
    assert.equals(0, env.players[2].teleports)

    -- 满 5 秒搬运：船上的玩家 1 与搭便船玩家 2 一起到达，远处玩家 3 留在原地
    env.now = env.now + 1
    env.mgr:update()
    assert.equals(1, env.players[1].teleports)
    assert.equals(1, env.players[2].teleports)
    assert.equals(0, env.players[3].teleports)
    assert.equals(env.route.ToZoneId, env.data[1].data.Zone)
    assert.equals(env.route.ToZoneId, env.data[2].data.Zone)
    assert.equals(1, env.data[1].extra.travel.arrived[env.route.ToZoneId])
    assert.equals(1, env.data[2].extra.travel.arrived[env.route.ToZoneId])
    assert.is_nil(env.data[3].extra.travel.arrived[env.route.ToZoneId])

    -- 继续推进时间不产生第二次搬运
    env.now = env.now + 10
    env.mgr:update()
    assert.equals(1, env.players[1].teleports)
    assert.equals(1, env.players[2].teleports)
  end)

  it("条款 8-13 与 8-14：返程按人扣费立即传回上一区、未付费者留原地，且 Z2~Z7 返程票价为 10*3^(区号-2)", function()
    local expected_prices = { 10, 30, 90, 270, 810, 2430 }
    assert.equals(6, #env.routes)

    for index, route in ipairs(env.routes) do
      local expected = 10 * (3 ^ (index - 1))
      assert.equals(expected_prices[index], expected)
      assert.equals(expected, route.Return.Price)

      -- 玩家 1 和玩家 2 同站在该区返程点，仅玩家 1 付费
      stand_at(1, route.Return.AnchorName, 0, 0)
      stand_at(2, route.Return.AnchorName, 0.5, 0)
      local p1_tp_before = env.players[1].teleports
      local p2_tp_before = env.players[2].teleports
      env.data[1].data.coin = expected
      env.data[2].data.coin = expected

      assert.is_true(back(1, index, route))
      assert.equals(0, env.data[1].data.coin)
      assert.equals(p1_tp_before + 1, env.players[1].teleports)
      assert.equals(route.FromZoneId, env.data[1].data.Zone)

      -- 未付费的玩家 2 留在原地且未扣金币
      assert.equals(expected, env.data[2].data.coin)
      assert.equals(p2_tp_before, env.players[2].teleports)
    end
  end)

  it("条款 8-15 与 8-28：六条去程与六条返程各有独立标识与状态互不占用；同航线倒计时中再交票被拒且不扣票", function()
    local route1, route2 = env.routes[1], env.routes[2]
    assert.is_not_equal(route1.Id, route2.Id)
    assert.is_not_equal(route1.Outbound.AnchorName, route1.Return.AnchorName)

    -- 玩家 1 在航线 1 发起去程倒计时
    assert.is_true(env.data[1]:add_item(route1.Outbound.Ticket))
    assert.is_true(board(1, 1, route1))

    -- 同航线 1 倒计时进行中，玩家 2 再次交票被拒绝（sailing）且船票不被扣除
    assert.is_true(env.data[2]:add_item(route1.Outbound.Ticket))
    assert.is_false(board(2, 1, route1))
    assert.equals("sailing", last_reply(2).reason)
    assert.equals(1, env.data[2]:item_count(route1.Outbound.Ticket))

    -- 航线 1 倒计时不影响航线 2 发起去程倒计时
    stand_at(3, route2.Outbound.AnchorName, 0, 0)
    assert.is_true(env.data[3]:add_item(route2.Outbound.Ticket))
    assert.is_true(board(3, 1, route2))

    -- 航线 1 去程倒计时也不阻塞玩家 2 使用航线 1 的返程
    stand_at(2, route1.Return.AnchorName, 0, 0)
    env.data[2].data.coin = route1.Return.Price
    assert.is_true(back(2, 2, route1))
    assert.equals(0, env.data[2].data.coin)
  end)

  it("条款 8-16：已到达目的区的玩家再次去程仍需交票，到达不等于免费传送", function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    env.now = env.now + env.route.Outbound.CountdownSec
    env.mgr:update()
    assert.equals(1, env.data[1].extra.travel.arrived[env.route.ToZoneId])

    -- 回到 Z1 鱼塘去程点，此时无船票再次发起去程应被拒绝
    stand_at(1, env.route.Outbound.AnchorName, 0, 0)
    assert.equals(0, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.is_false(board(1, 2))
    assert.equals("ticket", last_reply(1).reason)
    assert.equals(1, env.players[1].teleports)
  end)

  it("条款 8-17：摆渡倒计时过程保留「中途下车（船），概不负责！」的提示文字并在结束后回收", function()
    local ClientStore = require("client.store.client_store")
    local RootView = require("client.views.root")
    local FerryView = require("client.views.ferry")

    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      hud = { FerryView.spec() },
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
      },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or "",
          Position = props and props.Position,
          Size = props and props.Size,
        })
      end,
    })

    assert.is_true(writer:ingest_event("FerryState", {
      phase = "countdown", route_id = env.route.Id, operation = "1:1", seconds = 5,
    }))
    local warning = root:FindFirstChild("FerryCountdownWarning", true)
    assert.is_not_nil(warning)
    assert.is_true(warning.Visible)
    assert.equals("中途下车（船），概不负责！", warning.Text)

    writer:advance_clock(5)
    assert.is_nil(root:FindFirstChild("FerryCountdownWarning", true))
    view:dispose()
  end)

  it("条款 8-31：倒计时结束瞬间不在载具范围内的玩家不会被搬运，也不因此损失船票", function()
    -- 玩家 1 交票，随后在倒计时结束前离开载具范围（且船上无人）
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    assert.equals(0, env.data[1]:item_count(env.route.Outbound.Ticket))

    -- 玩家 1 与玩家 2 都走下船
    local safe_spot = env.snap.Zones[env.cfg.Zones[1].Id].SafeSpot
    env.players[1].Character.Position = vec(safe_spot.x, safe_spot.y, safe_spot.z)
    env.players[2].Character.Position = vec(safe_spot.x, safe_spot.y, safe_spot.z)

    env.now = env.now + env.route.Outbound.CountdownSec
    env.mgr:update()

    -- 两人均未被搬运，且玩家 1 船票全额退还
    assert.equals(0, env.players[1].teleports)
    assert.equals(0, env.players[2].teleports)
    assert.equals(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.equals("not_aboard", last_reply(1).reason)
  end)

  it("条款 8-32：返程的扣费与传送在同一次结算中完成：金币不足或写档失败时不传送也不扣费", function()
    stand_at(1, env.route.Return.AnchorName, 0, 0)
    -- 1. 金币不足
    env.data[1].data.coin = env.route.Return.Price - 1
    assert.is_false(back(1, 1))
    assert.equals("coin", last_reply(1).reason)
    assert.equals(env.route.Return.Price - 1, env.data[1].data.coin)
    assert.equals(0, env.players[1].teleports)

    -- 2. 金币充足但写档失败：不传送也不扣费
    env.data[1].data.coin = env.route.Return.Price
    env.write_failure = true
    back(1, 2)
    assert.equals(env.route.Return.Price, env.data[1].data.coin)
    assert.equals(0, env.players[1].teleports)
  end)

  it("条款 8-33：断线重连后进行中的航线倒计时与玩家所在区与服务端一致，不产生第二次搬运或第二次扣费", function()
    -- 1. 航线倒计时进行中，玩家 3 断线重连后立即收到剩余倒计时同步
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    env.now = env.now + 2
    env.mgr:update()

    env.mgr:on_player_removing(env.players[3])
    local before_states = #(env.sent.FerryState or {})
    env.mgr:on_player_added(env.players[3])
    local sync_msg = env.sent.FerryState and env.sent.FerryState[#env.sent.FerryState]
    assert.is_true(#(env.sent.FerryState or {}) > before_states)
    assert.equals(3, sync_msg.userId)
    assert.equals("countdown", sync_msg.payload.phase)
    assert.equals(env.route.Id, sync_msg.payload.route_id)
    assert.equals(3, sync_msg.payload.seconds)

    -- 2. 航线到达后，玩家 1 返程扣费并断线重连，所在区与服务端一致，且重放相同返程请求不再二次扣费或二次传送
    env.now = env.now + 3
    env.mgr:update()
    assert.equals(env.route.ToZoneId, env.data[1].data.Zone)

    stand_at(1, env.route.Return.AnchorName, 0, 0)
    env.data[1].data.coin = env.route.Return.Price * 2
    assert.is_true(back(1, 10, env.route))
    local ret_reply = last_reply(1)
    assert.is_table(ret_reply and ret_reply.operation)
    assert.equals(env.route.Return.Price, env.data[1].data.coin)
    assert.equals(env.route.FromZoneId, env.data[1].data.Zone)
    local tp_after_return = env.players[1].teleports

    -- 断线重连并重放同一 operation
    env.mgr:on_player_removing(env.players[1])
    local fresh = env.PlayerDataClass.new(env.players[1], function() end, { zone_snapshot = env.snap })
    fresh:init()
    env.save:load_into(env.players[1], fresh)
    env.data[1] = fresh
    env.mgr:on_player_added(env.players[1])

    assert.equals(env.route.FromZoneId, env.data[1].data.Zone)
    assert.equals(env.route.Return.Price, env.data[1].data.coin)
    back(1, 11, env.route, { requestId = ret_reply.operation })
    assert.equals(env.route.Return.Price, env.data[1].data.coin)
    assert.equals(tp_after_return, env.players[1].teleports)
  end)
end)
