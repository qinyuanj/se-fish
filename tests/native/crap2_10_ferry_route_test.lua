-- slice-10 定向用例：钉住 `server/gameplay/ferry_route.lua` 拆分出的句柄辅助路径。
-- 覆盖点：handle 的拒绝分支与返回的第二值、handle_replay 的三条出口、recover 的四个出口、
-- update_recoveries 的在线玩家与读档错误、on_player_added 的倒计时补发、
-- step_route 的空航班与倒计时、teleport 的三处中止、on_player_removing 的离场收尾。
local ZoneFixtures = require('tests.support.zone_fixtures')

local function vec(x, y, z) return { x = x, y = y, z = z } end

local function has(text, part)
  return type(text) == 'string' and text:find(part, 1, true) ~= nil
end

--- 只保留 now/set 的状态替身：句柄只通过这两个方法读写航线状态。
local function fake_state(value)
  local state = { value = value, sets = 0 }
  function state:now() return self.value end
  function state:set(next_value)
    self.value = next_value
    self.sets = self.sets + 1
  end
  return state
end

local function new_player(user_id)
  local character = { Position = vec(0, 0, 0) }
  function character:SetPosition(pos) self.Position = pos end
  return { UserId = user_id, Character = character }
end

local function fake_draft()
  local draft = { extra = { recovery = {}, travel = { arrived = {} } }, save_meta = { operations = {} } }
  function draft:SetZone(zone) self.zone = zone end
  function draft:AddItem() self.added_item = true return true end
  function draft:AddCoin() self.added_coin = true return true end
  function draft:ConsumeItem() return true end
  return draft
end

describe('摆渡句柄（slice-10 拆分路径）', function()
  local env
  local restore

  local function new_env(FerryRoute, prints)
    local value = { now = 100, prints = prints, executes = 0 }
    value.cfg = ZoneFixtures.load()
    value.cfg.Debug = { Enabled = false }
    value.route = value.cfg.Ferry.Routes[1]
    value.anchors = {}
    for _, zone in ipairs(value.cfg.Zones) do
      for _, entity in ipairs(zone.Scene.Entities) do
        if entity.role == 'Ferry' then
          value.anchors[entity.Name] = { Position = vec(entity.Position.x, entity.Position.y, entity.Position.z) }
        end
      end
    end
    value.player = new_player(7)
    value.players = { value.player }
    value.data = { inited = true, extra = { recovery = {}, travel = { arrived = {} } } }
    value.data_map = { [7] = value.data }
    value.player_data = {
      get_data_inst = function(_, player)
        if value.data_fail then error('boom') end
        return value.data_map[player.UserId]
      end,
    }
    value.interact = { find_anchor = function(_, name) return value.anchors[name] end, in_range = function() return nil end }
    value.sent = {}
    value.remote = {
      get_re = function(_, name)
        if not value.sent[name] then
          local channel = { list = {} }
          function channel:FireClient(player, payload) self.list[#self.list + 1] = { userId = player.UserId, payload = payload } end
          function channel:FireAllClients(payload) self.list[#self.list + 1] = payload end
          value.sent[name] = channel
        end
        return value.sent[name]
      end,
    }
    value.save = {
      operation = { id = 'op-1', kind = 'ferry:board', player = 7 },
      status = 'new',
      accepted = true,
      settled = true,
      paused = false,
      executes = 0,
    }
    function value.save:resolve_request(_, data, kind, key)
      self.last_kind, self.last_key = kind, key
      return self.operation, self.status
    end
    function value.save:next_operation(_, kind) self.next_kind = kind return self.operation end
    function value.save:execute(_, data, operation, transform, done)
      self.executes = self.executes + 1
      self.draft = fake_draft()
      if self.seed then self.seed(self.draft) end
      local transformed, err = transform(self.draft)
      done(self.settled, transformed or err or self.result)
      return self.accepted, 'busy'
    end
    function value.save:is_paused() return self.paused end
    function value.save:is_current() return true end
    value.world = { zones = {}, clock = { now = function() return value.now end } }
    value.handle = FerryRoute.mount(value.world, {
      remote = value.remote,
      player_data = value.player_data,
      save = value.save,
      interact = value.interact,
      players_service = { GetPlayers = function() return value.players end },
    })
    value.handle.ferry_env.route_states[value.route.Id] = fake_state({ phase = 'idle', route_id = value.route.Id })
    value.handle.ferry_env.route_sailing[value.route.Id] = fake_state(false)
    return value
  end

  before_each(function()
    restore = { game = rawget(_G, 'game'), Vector3 = rawget(_G, 'Vector3'), print = rawget(_G, 'print'), modules = {} }
    _G.Vector3 = { New = function(x, y, z) return vec(x, y, z) end }
    local prints = {}
    _G.print = function() prints[#prints + 1] = true end
    for _, name in ipairs({
      'common.game_cfg', 'server.gameplay.ferry_route',
      'common.packages.spoke.api', 'common.packages.spoke.runtime.spoke_runtime',
    }) do
      restore.modules[name] = package.loaded[name]
      package.loaded[name] = nil
    end
    package.loaded['common.packages.spoke.api'] = { State = { new = function(_, value) return fake_state(value) end } }
    package.loaded['common.packages.spoke.runtime.spoke_runtime'] = { batch = function(fn) fn() end }
    env = new_env(require('server.gameplay.ferry_route'), prints)
  end)

  after_each(function()
    for name, module in pairs(restore.modules) do package.loaded[name] = module end
    _G.game, _G.Vector3, _G.print = restore.game, restore.Vector3, restore.print
    env, restore = nil, nil
  end)

  local function send(payload)
    return env.handle:handle(env.player, payload)
  end

  local function last_reply()
    local list = env.sent.FerryResult and env.sent.FerryResult.list or {}
    return list[#list]
  end

  it('test_handle_ignores_requests_it_cannot_serve', function()
    assert.is_true(env.handle:on_player_added(env.player)) -- 先让玩家数据就绪
    env.handle.disposed = true
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = 1 }))
    env.handle.disposed = false
    assert.is_false(send({ action = 'Jump', route_id = env.route.Id, seq = 1 }))
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = 1.5 }))
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = '1' }))
    assert.is_false(env.handle:handle(nil, { action = 'Board', route_id = env.route.Id, seq = 1 }))
    assert.is_false(env.handle:handle(env.player, 'not-a-table'))
    assert.is_nil(env.sent.FerryResult)
  end)

  it('test_handle_unknown_route_and_data_errors', function()
    assert.is_false(send({ action = 'Board', route_id = 'no-such-route', seq = 1 }))
    assert.same('route', last_reply().payload.reason)
    env.data_map[7] = nil -- 无数据：不回错误包，第二值也是 nil
    local ok, err = env.handle:handle(env.player, { action = 'Board', route_id = env.route.Id, seq = 2 })
    assert.is_false(ok)
    assert.is_nil(err)
    env.data_map[7] = 'nope' -- 数据格式异常：归一成 invalid-player-data
    local ok2, err2 = env.handle:handle(env.player, { action = 'Board', route_id = env.route.Id, seq = 3 })
    assert.is_false(ok2)
    assert.same('invalid-player-data', err2)
    assert.same('data_error', last_reply().payload.reason)
    env.data_map[7] = env.data
    env.data_fail = true -- 读档崩溃：错误码透传给调用方
    local ok3, err3 = env.handle:handle(env.player, { action = 'Board', route_id = env.route.Id, seq = 4 })
    assert.is_false(ok3)
    assert.is_true(has(err3, 'boom'))
    assert.same('data_error', last_reply().payload.reason)
  end)

  it('test_handle_requires_usable_save', function()
    env.handle.ferry_env.save = {}
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = 1 }))
    assert.same('save', last_reply().payload.reason)
    env.handle.ferry_env.save = env.save
    env.data.inited = false
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = 2 }))
    assert.same('save', last_reply().payload.reason)
    env.data.inited = true
    env.save.paused = true
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = 3 }))
    assert.same('save', last_reply().payload.reason)
    env.save.paused = false
    env.save.operation, env.save.status = nil, 'busy' -- 解析不出落盘操作
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = 4 }))
    assert.same('busy', last_reply().payload.reason)
  end)

  it('test_handle_replay_without_request_id_returns_false', function()
    env.save.status = 'replay'
    env.save.operation = { id = 'op-1', kind = 'ferry:board' }
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = 4 }))
    assert.is_nil(env.handle.last_seq[7])
    assert.is_nil(env.sent.FerryResult)
  end)

  it('test_handle_replay_pending_recovers_then_replies_pending', function()
    env.save.status = 'replay'
    env.save.operation = { id = 'op-1', kind = 'ferry:board' }
    env.data.extra.recovery.ferry = { operation = 'op-1', action = 'Board', ticket = 'ticket', route_id = env.route.Id }
    local ok = env.handle:handle(env.player, { action = 'Board', route_id = env.route.Id, seq = 1, requestId = 'op-1' })
    assert.is_false(ok)
    assert.same(1, env.save.executes)
    assert.is_nil(env.handle.recoveries[7])
    assert.same('pending', last_reply().payload.reason)
  end)

  it('test_handle_replay_replies_final_record', function()
    env.save.status = 'replay'
    env.save.operation = { id = 'op-1', kind = 'ferry:board' }
    env.data.extra.recovery.ferryFinal = { ['op-1'] = { ok = true, action = 'Board', operation = 'identity-1' } }
    local payload = { action = 'Board', route_id = env.route.Id, seq = 1, requestId = 'op-1' }
    assert.is_true(env.handle:handle(env.player, payload))
    assert.same('identity-1', last_reply().payload.operation)
    env.save.settled = false -- 结算没落盘：按重放拒绝
    assert.is_false(env.handle:handle(env.player, payload))
    assert.same('replay', last_reply().payload.reason)
  end)

  it('test_handle_rejects_stale_seq_and_holds_pending_recovery', function()
    env.handle.last_seq[7] = 5
    assert.is_false(send({ action = 'Board', route_id = env.route.Id, seq = 5 }))
    assert.is_nil(env.sent.FerryResult)
    env.handle.last_seq[7] = nil
    env.data.extra.recovery.ferry = { operation = 'op-1', action = 'Return', price = 10, route_id = env.route.Id }
    assert.is_false(send({ action = 'Return', route_id = env.route.Id, seq = 6 }))
    assert.same('pending', last_reply().payload.reason)
    assert.same(6, env.handle.last_seq[7])
    assert.same('ferry:refund', env.save.next_kind)
  end)

  it('test_recover_exits_without_record_and_while_flying', function()
    assert.is_false(env.handle:recover(env.player, env.data))
    env.handle.flights[env.route.Id] = { player = env.player, operation = 'op-1' }
    env.data.extra.recovery.ferry = { operation = 'op-1', action = 'Board', ticket = 'ticket', route_id = env.route.Id }
    assert.is_true(env.handle:recover(env.player, env.data))
    env.handle.flights[env.route.Id] = nil
    env.handle.recoveries[7] = env.player -- 已在恢复中：不重复结算
    assert.is_true(env.handle:recover(env.player, env.data))
    assert.same(0, env.save.executes)
  end)

  it('test_recover_refunds_interrupted_board', function()
    env.data.extra.recovery.ferry = { operation = 'op-1', action = 'Board', ticket = 'ticket', route_id = env.route.Id }
    env.save.seed = function(draft) draft.extra.recovery.ferry = { operation = 'op-1' } end
    assert.is_true(env.handle:recover(env.player, env.data))
    assert.same('ferry:refund', env.save.next_kind)
    assert.is_true(env.save.draft.added_item)
    assert.is_nil(env.save.draft.extra.recovery.ferry)
    assert.same('interrupted', env.save.draft.extra.recovery.ferryFinal['op-1'].reason)
    assert.same('interrupted', last_reply().payload.reason)
    assert.is_nil(env.handle.recoveries[7])
  end)

  it('test_recover_releases_placeholder_when_settle_rejected', function()
    env.data.extra.recovery.ferry = { operation = 'op-1', action = 'Return', price = 10, route_id = env.route.Id }
    env.save.accepted = false
    assert.is_true(env.handle:recover(env.player, env.data))
    assert.same(1, env.save.executes)
    assert.is_nil(env.handle.recoveries[7])
  end)

  it('test_online_players_normalizes_failures', function()
    env.handle.ferry_env.players_service = nil
    local list, err = env.handle:online_players()
    assert.is_nil(list)
    assert.same('missing-service', err)
    env.handle.ferry_env.players_service = { GetPlayers = function() error('读玩家崩了') end }
    local _, err2 = env.handle:online_players()
    assert.is_true(type(err2) == 'string') -- 读取崩溃归一成错误码，不抛给调用方
    assert.is_false(err2 == 'missing-service')
    env.handle.ferry_env.players_service = { GetPlayers = function() return 'nope' end }
    local _, err3 = env.handle:online_players()
    assert.same('invalid-list', err3)
    env.handle.ferry_env.opts.online_players = function() return 5 end
    local _, err4 = env.handle:online_players()
    assert.is_true(has(err4, 'invalid-list'))
    env.handle.ferry_env.opts.online_players = function() error('回调崩了') end
    local _, err5 = env.handle:online_players()
    assert.is_true(has(err5, '回调崩了'))
  end)

  it('test_update_recoveries_reports_first_error', function()
    local handle = env.handle
    handle.disposed = true
    local ok, err = handle:update_recoveries()
    assert.is_false(ok)
    assert.same('disposed', err)
    handle.disposed = false
    handle.ferry_env.opts.online_players = function() error('读崩了') end
    local ok2, err2 = handle:update_recoveries()
    assert.is_false(ok2)
    assert.is_true(has(err2, '读崩了'))
    handle.ferry_env.opts.online_players = nil
    env.data_fail = true
    local ok3, err3 = handle:update_recoveries()
    assert.is_false(ok3)
    assert.is_true(has(err3, 'boom'))
    env.data_fail = false
    env.data.inited = false
    env.data.extra.recovery.ferry = { operation = 'op-1', action = 'Board', ticket = 'ticket', route_id = env.route.Id }
    assert.is_true(handle:update_recoveries()) -- 未初始化不恢复
    assert.same(0, env.save.executes)
    env.data.inited = true
    env.save.paused = true
    assert.is_true(handle:update_recoveries()) -- 暂停中不恢复
    assert.same(0, env.save.executes)
    env.save.paused = false
    env.handle.ferry_env.left_players[7] = env.player
    assert.is_true(handle:update_recoveries()) -- 已离场不恢复
    assert.same(0, env.save.executes)
    env.handle.ferry_env.left_players[7] = nil
    assert.is_true(handle:update_recoveries())
    assert.same(1, env.save.executes)
  end)

  it('test_update_recoveries_drops_stale_watch', function()
    local fernv = env.handle.ferry_env
    fernv.recovery_watch_users[7] = true
    fernv.recovery_watch_active:set(true)
    assert.is_true(env.handle:update_recoveries())
    assert.is_nil(fernv.recovery_watch_users[7])
    assert.is_false(fernv.recovery_watch_active:now())
  end)

  it('test_on_player_added_pushes_countdown', function()
    local handle, fernv = env.handle, env.handle.ferry_env
    fernv.left_players[7] = env.player
    handle.flights[env.route.Id] = { player = env.player, operation = 'op-9', depart_at = env.now + 12 }
    assert.is_true(handle:on_player_added(env.player))
    assert.is_nil(fernv.left_players[7])
    local pushed = env.sent.FerryState.list[1]
    assert.same('countdown', pushed.payload.phase)
    assert.same(12, pushed.payload.seconds)
    assert.same(7, pushed.userId)
    env.sent.FerryState.FireClient = function() error('通道坏了') end
    assert.is_true(handle:on_player_added(env.player))
    handle.ferry_env.remote = nil -- 通道取不到：只记日志
    assert.is_true(handle:on_player_added(env.player))
    assert.is_false(handle:on_player_added(nil))
    local _, err = handle:on_player_added(nil)
    assert.same('invalid-player', err)
    env.data_fail = true
    local ok, data_err = handle:on_player_added(env.player)
    assert.is_false(ok)
    assert.is_true(has(data_err, 'boom'))
  end)

  it('test_step_route_idles_sailing_and_counts_down', function()
    local handle, fernv = env.handle, env.handle.ferry_env
    local sailing, state = fernv.route_sailing[env.route.Id], fernv.route_states[env.route.Id]
    sailing:set(true)
    handle:step_route(env.route)
    assert.is_false(sailing:now())
    handle.flights[env.route.Id] = { player = env.player, operation = 'op-9', depart_at = env.now + 12 }
    handle:step_route(env.route)
    assert.same('countdown', state:now().phase)
    assert.same(12, state:now().seconds)
    local sets = state.sets
    handle:step_route(env.route) -- 秒数没变化不写状态
    assert.same(sets, state.sets)
    handle.depart = function(_, route, flight) env.departed = { route = route, flight = flight } end
    env.now = env.now + 13
    handle:step_route(env.route)
    assert.same(env.route, env.departed.route)
    assert.is_nil(handle.flights[env.route.Id])
    assert.same({ phase = 'idle', route_id = env.route.Id }, state:now())
    assert.is_false(sailing:now())
  end)

  it('test_teleport_aborts_on_tree_and_suspend_failures', function()
    local handle = env.handle
    assert.is_true(handle:teleport(env.player, vec(1, 2, 3)))
    assert.same(1, env.player.Character.Position.x)
    handle.ferry_env.lookup_tree = function() error('查询崩了') end
    assert.is_false(handle:teleport(env.player, vec(4, 5, 6)))
    assert.same(1, env.player.Character.Position.x)
    handle.ferry_env.lookup_tree = function() return { suspend_special_item = function() return false end } end
    assert.is_false(handle:teleport(env.player, vec(4, 5, 6)))
    assert.same(1, env.player.Character.Position.x)
    handle.ferry_env.lookup_tree = function() return { suspend_special_item = function() return true end } end
    assert.is_true(handle:teleport(env.player, vec(4, 5, 6)))
    assert.same(4, env.player.Character.Position.x)
    assert.is_false(handle:teleport({ UserId = 8, Character = false }, vec(0, 0, 0)))
  end)

  it('test_on_player_removing_releases_flights', function()
    local handle, fernv = env.handle, env.handle.ferry_env
    handle.return_pending[7] = { player = env.player }
    handle.board_pending[env.route.Id] = { player = env.player }
    handle.flights[env.route.Id] = { player = env.player, operation = 'op-9' }
    local state, sailing = fernv.route_states[env.route.Id], fernv.route_sailing[env.route.Id]
    sailing:set(true)
    handle:on_player_removing(env.player)
    assert.same(env.player, fernv.left_players[7])
    assert.is_nil(handle.return_pending[7])
    assert.is_nil(handle.board_pending[env.route.Id])
    assert.is_nil(handle.flights[env.route.Id])
    assert.same({ phase = 'idle', route_id = env.route.Id }, state:now())
    assert.is_false(sailing:now())
    local cancelled = env.sent.FerryState.list[1]
    assert.same('cancelled', cancelled.phase)
    assert.same('payer_left', cancelled.reason)
    assert.is_true(fernv.recovery_watch_active:now())
  end)
end)
