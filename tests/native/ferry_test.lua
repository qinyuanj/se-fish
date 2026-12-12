
local ModuleCache = require('tests.support.module_cache')

local function vec(x, y, z) return { x = x, y = y, z = z } end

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

local function new_player(userId, x, y, z)
  local player = { UserId = userId, teleports = 0, attrs = {} }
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

describe('摆渡（ServerRuntime × MgrSave × PlayerData）', function()
  local env
  local restore

  before_each(function()
    restore = {
      game = rawget(_G, 'game'), Vector3 = rawget(_G, 'Vector3'), REUtilG = rawget(_G, 'REUtil'),
      modules = {},
    }
    for name, value in pairs(package.loaded) do
      if name == 'common.rules.game_cfg' or name == 'common.host.re_util'
          or name == 'server.rules.player_data' or name == 'server.runtime.server_runtime'
          or name:match('^server%.gameplay%.') or name:match('^server%.host%.') then
        restore.modules[name] = value
        package.loaded[name] = nil
      end
    end
    env = { now = 100, sent = {}, broadcasts = {}, events = {}, values = {}, queue = {},
      defer = false, writeFailure = false, loseReply = false }
    env.cfg, env.snap = require('tests.support.zone_fixtures').load()
    env.cfg.Debug = { Enabled = false }
    env.routes = env.cfg.Ferry.Routes
    env.route = env.routes[1]
    _G.Vector3 = { New = vec }

    package.loaded['server.rules.player_data'] = nil
    env.PlayerDataClass = require('server.rules.player_data')
    env.anchors = {}
    for _, scene in pairs(env.snap.Zones) do
      for _, entity in ipairs(scene.Entities) do
        if entity.role == 'Ferry' then
          env.anchors[entity.Name] = { Position = vec(entity.Position.x, entity.Position.y, entity.Position.z) }
        end
      end
    end
    local boat = env.anchors[env.route.Outbound.AnchorName].Position
    local safeSpot = env.snap.Zones[env.cfg.Zones[1].Id].SafeSpot
    env.players = {
      new_player(1, boat.x, boat.y, boat.z),
      new_player(2, boat.x + 1, boat.y, boat.z + 1.5),
      new_player(3, safeSpot.x, safeSpot.y, safeSpot.z),
    }
    env.data = {}
    for _, player in ipairs(env.players) do
      env.data[player.UserId] = env.PlayerDataClass.new(player, function() end, { zone_snapshot = env.snap })
      env.data[player.UserId]:init()
    end

    local reStub = {
      get_re = function(_, name)
        env.sent[name] = env.sent[name] or {}
        if not env.events[name] then
          env.events[name] = {
            OnServerEvent = signal(),
            FireClient = function(_, player, payload)
              env.sent[name][#env.sent[name] + 1] = { userId = player.UserId, payload = payload }
            end,
            FireAllClients = function(_, payload)
              if name == 'FerryState' then env.broadcasts[#env.broadcasts + 1] = payload end
            end,
          }
        end
        return env.events[name]
      end,
      check_recd = function() return false end,
    }
    package.loaded['common.host.re_util'] = reStub
    _G.REUtil = reStub
    package.loaded['server.host.player_data_host'] = {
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
    env.mgr.player_data = package.loaded['server.host.player_data_host']
    env.mgr.online_players = function() return env.players end
    env.store = {
      GetAsync = function(_, key) return env.values[key] end,
      UpdateAsync = function(_, key, transform)
        if env.writeFailure then error('写档失败') end
        local value = transform(env.values[key])
        if value then env.values[key] = value end
        if env.loseReply then env.loseReply = false error('写成功但回包丢失') end
        return value
      end,
    }
    _G.game = { GetService = function(_, name)
      if name == 'Task' then return {
        Spawn = function(_, fn)
          if env.defer then table.insert(env.queue, fn) else fn() end
        end,
        Wait = function() end,
      } end
      if name == 'World' then return env.mgr.World end
      if name == 'Players' then return { GetPlayers = function() return env.players end } end
      if name == 'DataStoreService' then return { GetDataStore = function() return env.store end } end
    end }
    -- 每例重建存档宿主：模块表要新，源码不必重新编译（helper 装的 module_cache 复用编译结果）。
    env.save = assert(ModuleCache.loadfile('server/host/save_host.lua'))()
    env.save.zone_snapshot = env.snap
    env.mgr.Save = env.save
    for _, player in ipairs(env.players) do env.save:load_into(player, env.data[player.UserId]) end

    local ServerRuntime = require('server.runtime.server_runtime')
    env.runtime = ServerRuntime.new({
      initial_now = env.now,
      zones = env.cfg.Zones,
      zone_snapshot = env.snap,
      remote = reStub,
      player_data = env.mgr.player_data,
      save = env.save,
      interact = env.mgr.Interact,
      players_service = _G.game:GetService('Players'),
      world_service = env.mgr.World,
      on_item_bar_state = function() end,
      bind_ferry_action = function(dispatch)
        reStub:get_re('FerryAction').OnServerEvent:Connect(function(player, payload)
          return dispatch(player, payload)
        end)
      end,
    })
    function env.mgr:handle(player, payload)
      if not self.Save then return false end
      self:update()
      return reStub:get_re('FerryAction').OnServerEvent:Fire(player, payload) == true
    end
    function env.mgr:update()
      local dt = math.max(0, env.now - env.runtime.clock.now())
      env.runtime:step(dt, env.now)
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
      if name == 'common.rules.game_cfg' or name == 'common.host.re_util'
          or name == 'server.rules.player_data' or name == 'server.runtime.server_runtime'
          or name:match('^server%.gameplay%.') or name:match('^server%.host%.') then
        package.loaded[name] = nil
      end
    end
    if restore then
      for name, value in pairs(restore.modules) do package.loaded[name] = value end
      _G.game = restore.game
      _G.Vector3 = restore.Vector3
      _G.REUtil = restore.REUtilG
    end
    env = nil
    restore = nil
  end)

  local function drain()
    while #env.queue > 0 do table.remove(env.queue, 1)() end
  end

  local function last_reply(userId)
    local list = env.sent.FerryResult or {}
    for index = #list, 1, -1 do
      if list[index].userId == userId then return list[index].payload end
    end
  end

  local function board(userId, seq, route)
    route = route or env.route
    return env.mgr:handle(env.players[userId], { action = 'Board', route_id = route.Id, seq = seq })
  end

  local function back(userId, seq, route)
    route = route or env.route
    return env.mgr:handle(env.players[userId], { action = 'Return', route_id = route.Id, seq = seq })
  end

  local function standAt(userId, name, offsetX, offsetZ)
    local anchor = env.anchors[name]
    assert.message('场景合同里没有这条摆渡锚点 ' .. tostring(name)).is_not_nil(anchor)
    env.players[userId].Character.Position = vec(anchor.Position.x + (offsetX or 0),
      anchor.Position.y, anchor.Position.z + (offsetZ or 0))
  end

  local function flight_operation(route)
    for index = #env.broadcasts, 1, -1 do
      local b = env.broadcasts[index]
      if b.route_id == route.Id and b.phase == 'countdown' then return b.operation end
    end
  end

  local function report_preloaded(userId, route, operation)
    route = route or env.route
    return env.mgr:handle(env.players[userId],
      { action = 'Preloaded', route_id = route.Id, operation = operation or flight_operation(route) })
  end

  -- 模拟未开流式的客户端：目的区已在本地，在船乘客收到倒计时即上报就绪。
  local function report_all_preloaded(route)
    for userId in ipairs(env.players) do report_preloaded(userId, route) end
  end

  local function sail(route)
    route = route or env.route
    report_all_preloaded(route)
    env.now = env.now + route.Outbound.CountdownSec
    env.mgr:update()
  end

  it('test_runtime_custom_player_type_can_board_public_action_392', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    local native_type = _G.type
    _G.type = function(value)
      if value == env.players[1] then return 'Player' end
      if value == env.players[1].Character then return 'EggyUnit' end
      return native_type(value)
    end
    local ok, accepted = pcall(board, 1, 1)
    _G.type = native_type
    assert.is_true(ok)
    assert.is_true(accepted)
    assert.same(0, env.data[1]:item_count(env.route.Outbound.Ticket))
  end)

  it('test_actions_require_range', function()
    assert.is_true(env.data[3]:add_item(env.route.Outbound.Ticket))
    assert.is_false(board(3, 1)) -- 出生点离船太远
    assert.same('range', last_reply(3).reason)
    assert.same(1, env.data[3]:item_count(env.route.Outbound.Ticket))
    assert.is_true(env.data[3]:add_coin(env.route.Return.Price, nil, 'test'))
    assert.is_false(back(3, 2))
    assert.same(env.route.Return.Price, env.data[3].data.coin)
  end)

  it('test_board_replay_and_stale_seq_rejected', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 5))
    assert.is_false(board(1, 5))
    assert.is_false(board(1, 4))
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
  end)

  it('test_board_request_replay_only_returns_receipt_during_countdown', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    board(1, 1)
    local operation = last_reply(1).operation
    local broadcasts = #env.broadcasts
    assert.is_true(env.mgr:handle(env.players[1],
      { action = 'Board', route_id = env.route.Id, seq = 2, requestId = operation }))
    assert.is_true(last_reply(1).ok)
    assert.same(broadcasts, #env.broadcasts)
    assert.same(0, env.data[1]:item_count(env.route.Outbound.Ticket))
  end)

  it('test_board_requires_ticket_and_consumes_exactly_one', function()
    assert.is_false(board(1, 1))
    assert.same('ticket', last_reply(1).reason)
    assert.same(0, #env.broadcasts)
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 2))
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same('countdown', env.broadcasts[1].phase)
    assert.is_true(last_reply(1).ok)
    assert.same('countdown', (env.broadcasts[#env.broadcasts]).phase)
    assert.same(env.route.Id, (env.broadcasts[#env.broadcasts]).route_id)
  end)

  it('test_board_waits_for_durable_ticket_before_publishing_countdown', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    local before = env.data[1].data.containers
    env.defer = true
    assert.is_true(board(1, 1))
    assert.message('落账前不能删除真实船票').is_not_nil(before.itemBar[1])
    assert.same(0, #env.broadcasts)
    assert.is_nil(last_reply(1))
    assert.same(0, #env.broadcasts)
    drain()
    assert.same(0, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same('countdown', env.broadcasts[1].phase)
    assert.is_true(last_reply(1).ok)
  end)

  it('test_refund_failure_does_not_claim_completion_before_retry', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    assert.is_true(board(1, 1))
    standAt(1, env.route.Outbound.AnchorName, 100)
    standAt(2, env.route.Outbound.AnchorName, 100)
    env.writeFailure = true
    sail()
    assert.same(0, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.not_same('not_aboard', last_reply(1) and last_reply(1).reason)
    assert.same('empty', env.broadcasts[2].reason)
    env.writeFailure = false
    env.save:update()
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same('not_aboard', last_reply(1).reason)
    assert.same(2, #env.broadcasts)
  end)

  it('test_cancelled_flight_refund_is_durable_and_retries_once', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    assert.is_true(board(1, 1))
    env.anchors[env.route.Outbound.AnchorName] = nil
    env.writeFailure = true
    sail()
    assert.same(0, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.message('写入失败不能凭空塞回船票；开发赠礼也替代不了恢复记账')
      .is_nil(env.data[1].data.containers.itemBar[1])
    assert.same(0, env.players[1].teleports)
    env.writeFailure = false
    env.loseReply = true
    env.save:update()
    env.mgr:update()
    env.mgr:update()
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    env.save:load_into(env.players[1], env.data[1])
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
  end)

  it('test_arrival_replay_after_rejoin_repeats_result_without_new_effects', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation
    sail()
    local player = new_player(1, 100, 6, 103)
    local data = env.PlayerDataClass.new(player, nil, { zone_snapshot = env.snap })
    env.players[1], env.data[1] = player, data
    env.save:load_into(player, data)
    local teleports_after_load = player.teleports
    assert.is_true(env.mgr:handle(player, { action = 'Board', route_id = env.route.Id, seq = 1,
      requestId = operation }))
    assert.same({ ok = true, action = 'Board', route_id = env.route.Id, price = nil, operation = operation },
      last_reply(1))
    assert.same(teleports_after_load, player.teleports)
    assert.same(1, data.extra.travel.arrived[env.route.ToZoneId])
    assert.same(0, data:item_count(env.route.Outbound.Ticket))
  end)

  it('test_departed_board_stays_consumed_after_rejoin', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    board(1, 1)
    sail()
    local player = new_player(1, 100, 6, 103)
    local data = env.PlayerDataClass.new(player, nil, { zone_snapshot = env.snap })
    env.players[1], env.data[1] = player, data
    env.save:load_into(player, data)
    env.mgr:update()
    assert.same(0, data:item_count(env.route.Outbound.Ticket))
    assert.same(env.route.ToZoneId, data.data.Zone)
    -- 到达记录跟区域一起落进存档，重进后再跑一次 update 也不会重复累加
    assert.same(1, data.extra.travel.arrived[env.route.ToZoneId])
    env.mgr:update()
    assert.same(1, data.extra.travel.arrived[env.route.ToZoneId])
  end)

  it('test_absent_payer_refunds_without_arrival_and_empty_boat_cancels', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation.id
    standAt(1, env.route.Outbound.AnchorName, 100)
    standAt(2, env.route.Outbound.AnchorName, 100)
    sail()
    assert.same(0, env.players[1].teleports)
    assert.same('fishPond', env.data[1].data.Zone)
    assert.is_nil(env.data[1].extra.travel.arrived[env.route.ToZoneId])
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same('not_aboard', last_reply(1).reason)
    assert.same({ phase = 'cancelled', route_id = env.route.Id, operation = operation, reason = 'empty', seq = 2 },
      env.broadcasts[2])
    assert.same(2, #env.broadcasts)
    env.mgr:update()
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same(2, #env.broadcasts)
  end)

  it('test_departed_passengers_do_not_change_absent_payer_refund', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation.id
    standAt(1, env.route.Outbound.AnchorName, 100)
    sail()
    assert.same(0, env.players[1].teleports)
    assert.same('fishPond', env.data[1].data.Zone)
    assert.is_nil(env.data[1].extra.travel.arrived[env.route.ToZoneId])
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same('not_aboard', last_reply(1).reason)
    assert.same(1, env.players[2].teleports)
    assert.same({ ok = true, action = 'Board', route_id = env.route.Id }, last_reply(2))
    assert.same({ phase = 'departed', route_id = env.route.Id, operation = operation, seq = 2 }, env.broadcasts[2])
    assert.same(2, #env.broadcasts)
  end)

  it('test_aboard_payer_teleport_failure_refunds_ticket_and_keeps_departed', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation.id
    env.players[1].Character.SetPosition = function() error('boom') end
    sail()
    assert.same(0, env.players[1].teleports)
    assert.same('fishPond', env.data[1].data.Zone)
    assert.is_nil(env.data[1].extra.travel.arrived[env.route.ToZoneId])
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same('teleport', last_reply(1).reason)
    assert.same(1, env.players[2].teleports)
    assert.same({ phase = 'departed', route_id = env.route.Id, operation = operation, seq = 2 }, env.broadcasts[2])
  end)

  it('test_departure_skips_player_without_character', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    env.players[2].Character = nil
    sail()
    assert.same(1, env.players[1].teleports)
    assert.same(0, env.players[3].teleports)
  end)

  it('test_departure_takes_everyone_in_boat_range_only', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    sail()
    local dest = env.snap.FerryDestinations[env.route.Id].Outbound
    for _, userId in ipairs({ 1, 2 }) do
      assert.same(1, env.players[userId].teleports)
      assert.same(vec(dest.x, dest.y, dest.z), env.players[userId].Character.Position)
      assert.same(env.route.ToZoneId, env.data[userId].data.Zone)
    end
    -- 范围外的不动
    assert.same(0, env.players[3].teleports)
    assert.same('fishPond', env.data[3].data.Zone)
    local operation = last_reply(1).operation.id
    assert.same({
      { phase = 'countdown', route_id = env.route.Id, operation = operation, seconds = 5, seq = 1 },
      { phase = 'departed', route_id = env.route.Id, operation = operation, seq = 2 },
    }, env.broadcasts)
    assert.same({ ok = true, action = 'Board', route_id = env.route.Id, price = nil,
      operation = last_reply(1).operation, reason = nil, seconds = nil }, last_reply(1))
    assert.same({ ok = true, action = 'Board', route_id = env.route.Id }, last_reply(2))
    assert.is_nil(last_reply(3))
  end)

  it('test_every_route_completes_solo_with_its_own_price', function()
    -- 验收 (a)：六条航线都能单人走完一圈，返程价 10/30/90/270/810/2430，船票与余额都只扣一次
    local seq = 0
    for index, route in ipairs(env.routes) do
      local player, data = env.players[1], env.data[1]
      assert.same(10 * 3 ^ (index - 1), route.Return.Price)
      assert.is_true(data:add_item(route.Outbound.Ticket))
      standAt(1, route.Outbound.AnchorName)
      seq = seq + 1
      assert.message('第' .. index .. '条航线应能交票').is_true(board(1, seq, route))
      assert.message('去程票只扣一次').same(0, data:item_count(route.Outbound.Ticket))
      assert.message('去程不收金币').same(0, data.data.coin)
      sail(route)
      assert.same(index * 2 - 1, player.teleports)
      local destination = env.snap.FerryDestinations[route.Id].Outbound
      assert.same(vec(destination.x, destination.y, destination.z), player.Character.Position)
      assert.same(route.ToZoneId, data.data.Zone)
      assert.message('到达记录要落进存档').same(1, data.extra.travel.arrived[route.ToZoneId])

      assert.is_true(data:add_coin(route.Return.Price, nil, 'test'))
      standAt(1, route.Return.AnchorName)
      seq = seq + 1
      assert.message('第' .. index .. '条航线应能返程').is_true(back(1, seq, route))
      assert.message('返程价只扣一次').same(0, data.data.coin)
      assert.same(index * 2, player.teleports)
      local backPoint = env.snap.FerryDestinations[route.Id].Return
      assert.same(vec(backPoint.x, backPoint.y, backPoint.z), player.Character.Position)
      assert.same(route.FromZoneId, data.data.Zone)
    end
  end)

  it('test_forged_route_far_position_and_missing_coin_are_rejected', function()
    -- 验收 (b)：伪造航线 id、站在别的航线锚点、金币不足都拒收且不动账
    local route = env.route
    assert.is_true(env.data[1]:add_item(route.Outbound.Ticket))
    standAt(1, route.Outbound.AnchorName)
    for _, forged in ipairs({ 'fishPond>volcanoIsland', 'Z9', 1, true, '' }) do
      assert.is_false(env.mgr:handle(env.players[1], { action = 'Board', route_id = forged, seq = 1 }))
      assert.same('route', last_reply(1).reason)
    end
    assert.is_false(env.mgr:handle(env.players[1], { action = 'Board', seq = 1 }))
    assert.same('route', last_reply(1).reason)
    assert.is_false(env.mgr:handle(env.players[1],
      { action = 'Return', route_id = route.Id .. 'x', seq = 1 }))
    assert.same('route', last_reply(1).reason)
    assert.message('拒收不动账').same(1, env.data[1]:item_count(route.Outbound.Ticket))
    assert.same(0, #env.broadcasts)

    -- 航线 id 是对的，但人不在这个锚点旁
    standAt(1, env.routes[3].Outbound.AnchorName)
    assert.is_false(board(1, 1, route))
    assert.same('range', last_reply(1).reason)
    assert.same(1, env.data[1]:item_count(route.Outbound.Ticket))
    assert.same(0, #env.broadcasts)

    -- 返程金币不足
    standAt(1, route.Return.AnchorName)
    assert.is_false(back(1, 2, route))
    assert.same('coin', last_reply(1).reason)
    assert.same(0, env.data[1].data.coin)
    assert.same(0, env.players[1].teleports)
  end)

  it('test_pending_leaving_is_silent_and_old_callback_cannot_touch_new_operation', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    env.data[2]:add_item(env.route.Outbound.Ticket)
    env.defer = true
    board(1, 1)
    env.mgr:on_player_removing(env.players[1])
    assert.same(0, #env.broadcasts)
    assert.is_true(board(2, 1))
    drain()
    assert.same(1, #env.broadcasts)
    assert.same('countdown', env.broadcasts[1].phase)
    assert.same(env.route.Id, env.broadcasts[1].route_id)
    assert.same(last_reply(2).operation.id, env.broadcasts[1].operation)
    assert.same(0, env.data[2]:item_count(env.route.Outbound.Ticket))
    assert.is_false(last_reply(1) and last_reply(1).ok or false)
    local departAt = env.now + env.route.Outbound.CountdownSec
    env.now = env.now + 1
    env.mgr:update()
    assert.same(1, #env.broadcasts, '旧交票回调晚到不得发布第二次终局或新倒计时')
    report_all_preloaded()
    env.now = departAt
    env.mgr:update()
    assert.same('departed', env.broadcasts[2].phase)
    assert.same(last_reply(2).operation.id, env.broadcasts[2].operation)
  end)

  it('test_missing_anchor_cancels_and_refunds_ticket', function()
    -- 锚点缺失是场景配置事故：这条航线取消、退票给交票人、广播 cancelled（带航线 id）让客户端收倒计时条
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    env.anchors[env.route.Outbound.AnchorName] = nil
    sail()
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same(0, env.players[1].teleports)
    local operation = last_reply(1).operation.id
    assert.same('anchor', last_reply(1).reason)
    assert.same({
      { phase = 'countdown', route_id = env.route.Id, operation = operation, seconds = 5, seq = 1 },
      { phase = 'cancelled', route_id = env.route.Id, operation = operation, reason = 'anchor', seq = 2 },
    }, env.broadcasts)
  end)

  it('test_missing_save_and_forged_request_never_grant_travel', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    env.mgr.Save = nil
    assert.is_false(board(1, 1))
    env.mgr.Save = env.save
    assert.is_false(env.mgr:handle(env.players[1], { action = 'Board', route_id = env.route.Id, seq = 2,
      requestId = { id = '1:99', sequence = 99, kind = 'ferry:board', request_key = 'forged' } }))
    assert.is_false(board(1, math.huge))
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.same(0, #env.broadcasts)
  end)

  it('test_no_departure_before_countdown_ends', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    env.now = env.now + env.route.Outbound.CountdownSec - 0.5
    env.mgr:update()
    assert.same(0, env.players[1].teleports)
    assert.same(1, #env.broadcasts)
  end)

  it('test_payer_leaving_cancels_only_its_own_route', function()
    -- 交票人掉线只取消自己那条航线，别的航线照常
    local routeA, routeB = env.routes[1], env.routes[2]
    assert.is_true(env.data[1]:add_item(routeA.Outbound.Ticket))
    assert.is_true(env.data[2]:add_item(routeB.Outbound.Ticket))
    standAt(1, routeA.Outbound.AnchorName)
    standAt(2, routeB.Outbound.AnchorName)
    assert.is_true(board(1, 1, routeA))
    assert.is_true(board(2, 1, routeB))
    local operationA, operationB = last_reply(1).operation.id, last_reply(2).operation.id
    env.mgr:on_player_removing(env.players[1])
    assert.same({ phase = 'cancelled', route_id = routeA.Id, operation = operationA,
      reason = 'payer_left', seq = 3 }, env.broadcasts[3])
    assert.same(3, #env.broadcasts)
    -- B 到点照常开船，把 B 船上的人带走，且没有另一班次的 cancelled。
    report_all_preloaded(routeB)
    env.now = env.now + routeB.Outbound.CountdownSec
    env.mgr:update()
    assert.same(routeB.ToZoneId, env.data[2].data.Zone)
    assert.same({ phase = 'departed', route_id = routeB.Id, operation = operationB, seq = 4 }, env.broadcasts[4])
    assert.same(4, #env.broadcasts)
  end)

  it('test_pending_board_excludes_second_payer_and_failed_write_grants_nothing', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    env.data[2]:add_item(env.route.Outbound.Ticket)
    env.writeFailure = true
    board(1, 1)
    assert.is_false(board(2, 1))
    assert.same(1, env.data[2]:item_count(env.route.Outbound.Ticket))
    assert.same(0, #env.broadcasts)
    assert.is_nil(last_reply(1))
    env.writeFailure = false
    env.save:update()
    assert.same(last_reply(1).operation.id, env.broadcasts[1].operation)
    assert.same(0, env.data[1]:item_count(env.route.Outbound.Ticket))
  end)

  it('test_rejoin_receives_remaining_countdown_without_resetting_departure', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation.id
    local sent = env.sent.FerryState and #env.sent.FerryState or 0
    env.now = env.now + 2
    env.mgr:on_player_added(env.players[3])
    assert.same(sent + 1, #env.sent.FerryState)
    assert.same({ userId = 3, payload = { phase = 'countdown', route_id = env.route.Id,
      operation = operation, seconds = 3, seq = 2 } }, env.sent.FerryState[#env.sent.FerryState])
    assert.same(1, #env.broadcasts)
    report_all_preloaded()
    env.now = env.now + 2.9
    env.mgr:update()
    assert.same(0, env.players[1].teleports)
    env.now = env.now + 0.1
    env.mgr:update()
    assert.same(1, env.players[1].teleports)
  end)

  it('test_rejoin_after_active_cancel_refunds_once_without_reviving_flight', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation.id
    env.mgr:on_player_removing(env.players[1])
    local player = new_player(1, -8, 2.2, 24)
    local data = env.PlayerDataClass.new(player)
    env.players[1], env.data[1] = player, data
    env.save:load_into(player, data)
    env.mgr:on_player_added(player)
    env.mgr:update()
    assert.same(1, data:item_count(env.route.Outbound.Ticket))
    assert.same('interrupted', last_reply(1).reason)
    assert.same(0, player.teleports)
    local broadcasts = #env.broadcasts
    env.mgr:update()
    assert.same(1, data:item_count(env.route.Outbound.Ticket))
    assert.same(broadcasts, #env.broadcasts)
    env.now = env.now + env.route.Outbound.CountdownSec
    env.mgr:update()
    assert.same({ phase = 'cancelled', route_id = env.route.Id, operation = operation, reason = 'payer_left', seq = 2 },
      env.broadcasts[#env.broadcasts])
  end)

  it('test_rejoin_recovers_unfinished_board_once_without_starting_a_flight', function()
    env.data[1]:add_item(env.route.Outbound.Ticket)
    board(1, 1)
    env.mgr:on_player_removing(env.players[1])
    local player = new_player(1, -8, 2.2, 24)
    local data = env.PlayerDataClass.new(player)
    env.players[1], env.data[1] = player, data
    env.save:load_into(player, data)
    env.mgr:update()
    assert.same(1, data:item_count(env.route.Outbound.Ticket))
    assert.same(0, player.teleports)
    env.mgr:update()
    assert.same(1, data:item_count(env.route.Outbound.Ticket))
    assert.same('interrupted', last_reply(1).reason)
    assert.same({ 'countdown', 'cancelled' }, { env.broadcasts[1].phase, env.broadcasts[2].phase })
    assert.same('payer_left', env.broadcasts[2].reason)
    assert.same(2, #env.broadcasts)
  end)

  it('test_return_callback_after_leaving_never_teleports', function()
    local player, data = env.players[1], env.data[1]
    standAt(1, env.route.Return.AnchorName)
    data:add_coin(40)
    env.defer = true
    back(1, 1)
    env.mgr:on_player_removing(player)
    drain()
    assert.same(0, player.teleports)
    assert.is_nil(last_reply(1))
  end)

  it('test_return_charges_each_player_and_teleports_immediately', function()
    -- 验收 (d)：返程按人付费、立即出发；别人没付钱就回不去
    local point = env.route.Return
    standAt(1, env.route.Return.AnchorName)
    standAt(2, env.route.Return.AnchorName, 1)
    assert.is_true(env.data[1]:add_coin(point.Price, nil, 'test'))
    env.data[1].data.Zone = env.route.ToZoneId
    env.data[2].data.Zone = env.route.ToZoneId
    assert.is_true(back(1, 1))
    assert.same(0, env.data[1].data.coin)
    local retDest = env.snap.FerryDestinations[env.route.Id].Return
    assert.same(vec(retDest.x, retDest.y, retDest.z),
      env.players[1].Character.Position)
    assert.same(env.route.FromZoneId, env.data[1].data.Zone)
    -- 没付费的搭不了返程
    assert.is_false(back(2, 1))
    assert.same('coin', last_reply(2).reason)
    assert.same(0, env.players[2].teleports)
    assert.same(env.route.ToZoneId, env.data[2].data.Zone)
    -- 自己掏钱就自己回，与别人无关（按人返程）
    assert.is_true(env.data[2]:add_coin(point.Price, nil, 'test'))
    assert.is_true(back(2, 2))
    assert.same(0, env.data[2].data.coin)
    assert.same(1, env.players[2].teleports)
    assert.same(env.route.FromZoneId, env.data[2].data.Zone)
  end)

  it('test_return_failure_keeps_durable_refund_until_storage_recovers', function()
    local player, data = env.players[1], env.data[1]
    standAt(1, env.route.Return.AnchorName)
    data:add_coin(40)
    player.Character.SetPosition = function()
      env.writeFailure = true
      error('引擎拒绝传送')
    end
    back(1, 1)
    assert.message('退款未落账不能裸加金币').same(40 - env.route.Return.Price, data.data.coin)
    assert.message('退款未落账不能声称已处理').is_nil(last_reply(1))
    env.writeFailure = false
    env.loseReply = true
    env.save:update()
    assert.same(40, data.data.coin)
    assert.is_false(last_reply(1).ok)
    local operation = last_reply(1).operation
    assert.is_true(env.mgr:handle(player,
      { action = 'Return', route_id = env.route.Id, seq = 2, requestId = operation }))
    assert.same('teleport', last_reply(1).reason)
    assert.same(40, data.data.coin)
    env.save:load_into(player, data)
    env.mgr:update()
    assert.same(40, data.data.coin)
  end)

  it('test_return_operation_replay_after_rejoin_never_charges_or_teleports', function()
    local player, data = env.players[1], env.data[1]
    standAt(1, env.route.Return.AnchorName)
    data:add_coin(40)
    back(1, 1)
    local operation = last_reply(1).operation
    assert.message('返回服务端操作身份供跨会话补发').is_not_nil(operation)
    env.mgr:on_player_removing(player)
    player = new_player(1, 101, 6, 103)
    data = assert(ModuleCache.loadfile('server/rules/player_data.lua'))().new(player, nil, { zone_snapshot = env.snap })
    env.players[1], env.data[1] = player, data
    env.save:load_into(player, data)
    assert.is_true(env.mgr:handle(player,
      { action = 'Return', route_id = env.route.Id, seq = 1, requestId = operation }))
    assert.same(40 - env.route.Return.Price, data.data.coin)
    assert.same(0, player.teleports)
    assert.is_true(last_reply(1).ok)
  end)

  it('test_return_refunds_when_teleport_fails', function()
    local point = env.route.Return
    standAt(1, env.route.Return.AnchorName)
    assert.is_true(env.data[1]:add_coin(point.Price, nil, 'test'))
    env.players[1].Character = nil
    assert.is_false(back(1, 1))
    assert.same(point.Price, env.data[1].data.coin)
  end)

  it('test_return_teleport_failure_reports_teleport_reason', function()
    local point = env.route.Return
    standAt(1, env.route.Return.AnchorName)
    assert.is_true(env.data[1]:add_coin(point.Price, nil, 'test'))
    -- 人在范围内但引擎拒绝传送（SetPosition 抛错），命中退款 + 'teleport' 分支
    env.players[1].Character.SetPosition = function() error('boom') end
    assert.is_false(back(1, 1))
    assert.same('teleport', last_reply(1).reason)
    assert.same(point.Price, env.data[1].data.coin)
  end)

  it('test_return_waits_for_payment_and_recovery_before_teleport', function()
    local player, data = env.players[1], env.data[1]
    standAt(1, env.route.Return.AnchorName)
    data:add_coin(40)
    env.defer = true
    assert.is_true(back(1, 1))
    assert.same(40, data.data.coin)
    assert.same(0, player.teleports)
    assert.is_nil(last_reply(1))
    drain()
    assert.same(40 - env.route.Return.Price, data.data.coin)
    assert.same(1, player.teleports)
    assert.is_true(last_reply(1).ok)
  end)

  it('test_routes_keep_independent_countdowns_and_abiders_ride_free', function()
    -- 验收 (b)(d)：不同航线各有各的倒计时，互不占用；到点时没交票的搭便船者一起被带走
    local routeA, routeB = env.routes[1], env.routes[2]
    assert.is_true(env.data[1]:add_item(routeA.Outbound.Ticket))
    assert.is_true(env.data[2]:add_item(routeB.Outbound.Ticket))
    standAt(1, routeA.Outbound.AnchorName)
    standAt(2, routeB.Outbound.AnchorName)
    standAt(3, routeB.Outbound.AnchorName, 1) -- 没票的搭便船玩家
    assert.is_true(board(1, 1, routeA))
    env.now = env.now + 2 -- 把两条航线的开船时刻错开，才能看出各自记账
    assert.is_true(board(2, 1, routeB))
    assert.same(2, #env.broadcasts)

    -- A 到点：只带走 A 船上的人，B 的倒计时不受影响
    report_all_preloaded(routeA)
    report_all_preloaded(routeB)
    env.now = env.now + routeA.Outbound.CountdownSec - 2
    env.mgr:update()
    assert.same(3, #env.broadcasts)
    assert.same(routeA.ToZoneId, env.data[1].data.Zone)
    assert.same(0, env.players[2].teleports)
    assert.same(0, env.players[3].teleports)
    assert.message('B 的票在交票时就扣掉，只扣一次').same(0, env.data[2]:item_count(routeB.Outbound.Ticket))

    -- B 到点：交票人与搭便船者一起走，搭便船者不付任何代价，也要有到达记录
    env.now = env.now + 2
    env.mgr:update()
    assert.same(1, env.players[2].teleports)
    assert.same(1, env.players[3].teleports)
    assert.same(routeB.ToZoneId, env.data[2].data.Zone)
    assert.same(routeB.ToZoneId, env.data[3].data.Zone)
    assert.same(0, env.data[3].data.coin)
    assert.same(0, env.data[3]:item_count(routeB.Outbound.Ticket))
    assert.same(1, env.data[3].extra.travel.arrived[routeB.ToZoneId])
    assert.same('departed', (env.broadcasts[#env.broadcasts]).phase)
    assert.same(routeB.Id, (env.broadcasts[#env.broadcasts]).route_id)
  end)

  it('test_second_ticket_on_same_route_rejected_not_consumed', function()
    -- 同一个航线倒计时中再交票：拒绝且不扣（第二张票还在）
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(env.data[2]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    assert.is_false(board(2, 1))
    assert.same('sailing', last_reply(2).reason)
    assert.same(1, env.data[2]:item_count(env.route.Outbound.Ticket))
  end)

  it('test_teleport_notifies_special_item_before_moving', function()
    local calls = {}
    standAt(1, env.route.Return.AnchorName)
    env.data[1]:add_coin(env.route.Return.Price)
    local tree = assert(env.runtime:get_player_tree(1))
    local suspend = tree.suspend_special_item
    tree.suspend_special_item = function(self)
      calls[#calls + 1] = 1
      return suspend(self)
    end
    assert.is_true(back(1, 1))
    assert.same({ 1 }, calls)
    assert.same(env.snap.FerryDestinations[env.route.Id].Return.x, env.players[1].Character.Position.x)
  end)

  -- #365 失败方式：摆渡传送前挂起特殊道具失败若继续传送，会带特殊道具强行跨区且跳过失败退票。
  it('test_board_aborts_teleport_and_refunds_when_suspend_special_item_fails', function()
    assert.is_true(env.data[1]:add_item(env.route.Outbound.Ticket))
    assert.is_true(board(1, 1))
    local origin = {
      x = env.players[1].Character.Position.x,
      y = env.players[1].Character.Position.y,
      z = env.players[1].Character.Position.z,
    }
    local tree = assert(env.runtime:get_player_tree(1))
    tree.suspend_special_item = function() error('suspend-denied') end
    local logs, raw_print = {}, print
    local ok_run, err = pcall(function()
      _G.print = function(...)
        local parts = {}
        for i = 1, select('#', ...) do parts[i] = tostring(select(i, ...)) end
        logs[#logs + 1] = table.concat(parts, '\t')
      end
      sail()
    end)
    _G.print = raw_print
    if not ok_run then error(err, 0) end
    assert.same(0, env.players[1].teleports)
    assert.same(origin, env.players[1].Character.Position)
    assert.same('fishPond', env.data[1].data.Zone)
    assert.is_nil(env.data[1].extra.travel.arrived[env.route.ToZoneId])
    assert.same(1, env.data[1]:item_count(env.route.Outbound.Ticket))
    assert.is_false(last_reply(1).ok)
    assert.same('teleport', last_reply(1).reason)
    -- 船上其他未故障乘客正常传送
    assert.same(1, env.players[2].teleports)
    local logged = false
    for _, line in ipairs(logs) do
      if line:find('[FerryRoute]', 1, true) and line:find('特殊道具挂起失败', 1, true) then
        logged = true
        break
      end
    end
    assert.is_true(logged)
  end)

  it('test_return_aborts_teleport_and_refunds_when_suspend_special_item_fails', function()
    local point = env.route.Return
    standAt(1, point.AnchorName)
    local origin = {
      x = env.players[1].Character.Position.x,
      y = env.players[1].Character.Position.y,
      z = env.players[1].Character.Position.z,
    }
    env.data[1].data.Zone = env.route.ToZoneId
    assert.is_true(env.data[1]:add_coin(point.Price, nil, 'test'))
    local tree = assert(env.runtime:get_player_tree(1))
    local logs, raw_print = {}, print
    local ok_run, err = pcall(function()
      _G.print = function(...)
        local parts = {}
        for i = 1, select('#', ...) do parts[i] = tostring(select(i, ...)) end
        logs[#logs + 1] = table.concat(parts, '\t')
      end
      for seq, impl in ipairs({
        function() return false end,
        function() error('suspend-return-denied') end,
      }) do
        local before_logs = #logs
        tree.suspend_special_item = impl
        assert.is_false(back(1, seq))
        assert.same(0, env.players[1].teleports)
        assert.same(origin, env.players[1].Character.Position)
        assert.same(env.route.ToZoneId, env.data[1].data.Zone)
        assert.same(point.Price, env.data[1].data.coin)
        assert.is_false(last_reply(1).ok)
        assert.same('teleport', last_reply(1).reason)
        local logged = false
        for i = before_logs + 1, #logs do
          if logs[i]:find('[FerryRoute]', 1, true) and logs[i]:find('特殊道具挂起失败', 1, true) then
            logged = true
            break
          end
        end
        assert.is_true(logged)
      end
    end)
    _G.print = raw_print
    if not ok_run then error(err, 0) end
  end)

  it('test_zone_defaults_to_home', function()
    assert.same('fishPond', env.data[1].data.Zone)
  end)

  -- 流式加载渡船动态等待：倒计时是底线，等待上限是硬顶，就绪上报只能提前开船。
  it('test_unready_passenger_extends_wait_until_cap_then_everyone_sails', function()
    local point = env.route.Outbound
    assert.is_true(env.data[1]:add_item(point.Ticket))
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation.id
    assert.is_true(report_preloaded(1))
    env.now = env.now + point.CountdownSec
    env.mgr:update()
    assert.same(0, env.players[1].teleports, '同船 2 号未就绪，倒计时结束也不开船')
    assert.same({ phase = 'waiting', route_id = env.route.Id, operation = operation,
      seconds = point.PreloadCapSec - point.CountdownSec, seq = 2 }, env.broadcasts[2])
    env.now = env.now + point.PreloadCapSec - point.CountdownSec - 0.1
    env.mgr:update()
    assert.same(0, env.players[2].teleports)
    env.now = env.now + 0.1
    env.mgr:update()
    assert.same(1, env.players[1].teleports)
    assert.same(1, env.players[2].teleports, '到上限一律传送，慢设备到岸后补加载')
    assert.same(0, env.data[1]:item_count(point.Ticket))
    assert.same('departed', env.broadcasts[#env.broadcasts].phase)
  end)

  it('test_all_aboard_ready_sails_at_countdown_floor_without_waiting_phase', function()
    local point = env.route.Outbound
    assert.is_true(env.data[1]:add_item(point.Ticket))
    assert.is_true(board(1, 1))
    assert.is_true(report_preloaded(1))
    assert.is_true(report_preloaded(2))
    env.now = env.now + point.CountdownSec - 0.1
    env.mgr:update()
    assert.same(0, env.players[1].teleports, '全员就绪也要走满 5 秒底线')
    env.now = env.now + 0.1
    env.mgr:update()
    assert.same({ 1, 1 }, { env.players[1].teleports, env.players[2].teleports })
    assert.same({ 'countdown', 'departed' }, { env.broadcasts[1].phase, env.broadcasts[2].phase })
  end)

  it('test_forged_preload_reports_are_rejected_and_never_settle', function()
    local point = env.route.Outbound
    assert.is_true(env.data[1]:add_item(point.Ticket))
    assert.is_false(report_preloaded(1, env.route, 'no-flight'), '没有航班时上报无效')
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation.id
    local replies = #(env.sent.FerryResult or {})
    assert.is_false(report_preloaded(2, env.route, 'forged-operation'))
    assert.is_false(report_preloaded(2, env.routes[2], operation), '别的航线没有这班航班')
    assert.is_false(env.mgr:handle(env.players[2], { action = 'Preloaded', route_id = 'forged>route', operation = operation }))
    assert.is_false(env.mgr:handle(env.players[2], { action = 'Preloaded', route_id = env.route.Id, operation = 0 / 0 }))
    assert.is_false(report_preloaded(3, env.route, operation), '不在船上的玩家不能投票')
    assert.is_true(report_preloaded(1, env.route, operation))
    assert.is_true(report_preloaded(1, env.route, operation), '重复上报幂等')
    assert.same(replies, #(env.sent.FerryResult or {}), '就绪上报不产生任何回执')
    assert.same(0, env.data[1]:item_count(point.Ticket))
    assert.same({ 0, 0, 0 }, { env.players[1].teleports, env.players[2].teleports, env.players[3].teleports })
    env.now = env.now + point.CountdownSec
    env.mgr:update()
    assert.same(0, env.players[1].teleports, '伪造上报没有把 2 号标成就绪')
  end)

  it('test_passenger_stepping_off_no_longer_holds_the_boat', function()
    local point = env.route.Outbound
    assert.is_true(env.data[1]:add_item(point.Ticket))
    assert.is_true(board(1, 1))
    assert.is_true(report_preloaded(1))
    env.now = env.now + point.CountdownSec
    env.mgr:update()
    assert.same(0, env.players[1].teleports)
    standAt(2, point.AnchorName, point.BoatRange + 5)
    env.now = env.now + 0.5
    env.mgr:update()
    assert.same(1, env.players[1].teleports)
    assert.same(0, env.players[2].teleports, '中途下船，概不负责')
  end)

  it('test_rejoin_during_wait_receives_remaining_wait_without_extending_cap', function()
    local point = env.route.Outbound
    assert.is_true(env.data[1]:add_item(point.Ticket))
    assert.is_true(board(1, 1))
    local operation = last_reply(1).operation.id
    env.now = env.now + point.CountdownSec + 2
    env.mgr:update()
    env.mgr:on_player_added(env.players[3])
    local sent = env.sent.FerryState[#env.sent.FerryState]
    assert.same(3, sent.userId)
    assert.same({ 'waiting', operation, point.PreloadCapSec - point.CountdownSec - 2 },
      { sent.payload.phase, sent.payload.operation, sent.payload.seconds })
    env.now = env.now + point.PreloadCapSec - point.CountdownSec - 2
    env.mgr:update()
    assert.same(1, env.players[1].teleports)
  end)
end)
