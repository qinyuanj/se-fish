local GameCfg = require('common.game_cfg')
local Records = require('common.records')

local function reload_records()
  package.loaded['server.gameplay.world_records'] = nil
  return require('server.gameplay.world_records')
end

local function make_signal()
  local handlers = {}
  local sig = { connects = 0 }
  function sig:Connect(fn)
    self.connects = self.connects + 1
    handlers[#handlers + 1] = fn
    return { Disconnect = function() end }
  end
  function sig:Fire(...)
    for _, fn in ipairs(handlers) do fn(...) end
  end
  return sig
end

local function make_scope()
  local scope = { subscribed = {}, cleanups = {} }
  function scope:subscribe(sig, fn)
    self.subscribed[#self.subscribed + 1] = { sig = sig, fn = fn }
    return { Disconnect = function() end }
  end
  function scope:on_cleanup(fn)
    self.cleanups[#self.cleanups + 1] = fn
  end
  return scope
end

local function make_adapter()
  local adapter = { reads = 0, submits = 0, read_plan = nil, submit_plan = nil }
  function adapter:read(fishId)
    self.reads = self.reads + 1
    if self.read_plan then return self.read_plan(fishId) end
    return true, nil, nil
  end
  function adapter:Submit(fishId, choose)
    self.submits = self.submits + 1
    if self.submit_plan then return self.submit_plan(fishId, choose) end
    local chosen = choose(nil)
    return true, chosen ~= nil, chosen, nil
  end
  return adapter
end

local function make_player(userId, name)
  return { UserId = userId, Name = name or ('P' .. tostring(userId)) }
end

describe('TestCrap216WorldRecords', function()
  local R, tasks, now, clock, sent, printed, old_print, old_re, old_game, old_retries

  local function pump()
    while #tasks > 0 do table.remove(tasks, 1)() end
  end

  local function new_session(opts)
    opts = opts or {}
    opts.clock = opts.clock or clock
    local scope = make_scope()
    local world = {}
    local session = R.mount(scope, world, opts)
    session.adapter = opts.adapter or make_adapter()
    return session, world, scope
  end

  before_each(function()
    R = reload_records()
    tasks = {}
    now = 1000
    clock = { now = function() return now end, on_second = make_signal() }
    sent = {}
    printed = {}
    old_print, old_re, old_game = _G.print, _G.REUtil, _G.game
    old_retries = GameCfg.Records.MaxRetries
    _G.print = function(...)
      local parts = {}
      for i = 1, select('#', ...) do parts[i] = tostring(select(i, ...)) end
      printed[#printed + 1] = table.concat(parts, ' ')
    end
    _G.game = {
      GetService = function(_, name)
        if name == 'Task' then return { Spawn = function(_, fn) tasks[#tasks + 1] = fn end } end
        return {}
      end,
    }
    local channels = {}
    _G.REUtil = {
      get_re = function(_, name)
        if not channels[name] then
          channels[name] = {
            OnServerEvent = make_signal(),
            FireClient = function(_, player, value) sent[#sent + 1] = { name = name, player = player, value = value } end,
          }
        end
        return channels[name]
      end,
      check_recd = function() return false end,
    }
  end)

  after_each(function()
    _G.print, _G.REUtil, _G.game = old_print, old_re, old_game
    GameCfg.Records.MaxRetries = old_retries
    package.loaded['server.gameplay.world_records'] = nil
  end)

  describe('mount', function()
    it('缺少有效时钟时直接报错', function()
      local ok, err = pcall(R.mount, make_scope(), {}, {})
      assert.is_false(ok)
      assert.is_not_nil(tostring(err):find('[WorldRecords] mount 需要注入有效的 clock', 1, true))
    end)

    it('时钟既可从 world 取也可从 opts 取，并订阅秒回调', function()
      local scope, world = make_scope(), { clock = clock }
      local session = R.mount(scope, world, { player_data = { tag = 'pd' } })
      assert.same(session, world.records)
      assert.same(clock, session.clock)
      assert.same('pd', session.player_data.tag)
      assert.same(1, #scope.subscribed)
      assert.same(clock.on_second, scope.subscribed[1].sig)
      assert.same(2, #scope.cleanups)
      for _, fn in ipairs(scope.cleanups) do fn() end
      assert.is_nil(world.records)
    end)

    it('opts 不是表时按空表处理', function()
      local session = R.mount(make_scope(), { clock = clock }, 'x')
      assert.is_nil(session.player_data)
      assert.same(clock, session.clock)
    end)
  end)

  describe('note_landing', function()
    it('非法鱼种、非法玩家与非法重量都拒收', function()
      local session = new_session()
      local player = make_player(1)
      local ok, reason = session:note_landing(player, 'nope', 1)
      assert.is_false(ok)
      assert.same('fish', reason)
      ok, reason = session:note_landing(nil, 'bass', 1)
      assert.is_false(ok)
      assert.same('player', reason)
      ok, reason = session:note_landing(player, 'bass', 'x')
      assert.is_false(ok)
      assert.same('invalid', reason)
      ok, reason = session:note_landing(player, 'bass', 0)
      assert.is_false(ok)
      assert.same('invalid', reason)
      assert.same(4, session.stats.rejected)
      assert.is_nil(session.pending.bass)
    end)

    it('首次入队按刷新间隔排好时间', function()
      local session = new_session()
      local ok, reason = session:note_landing(make_player(1, 'A'), 'bass', 2)
      assert.is_true(ok)
      assert.same('queued', reason)
      local pending = session.pending.bass
      assert.same(Records.scale(2), pending.entry.w)
      assert.same(1, pending.entry.u)
      assert.same('A', pending.entry.n)
      assert.same(0, pending.attempts)
      assert.same(now + GameCfg.Records.FlushIntervalSec, pending.dueAt)
    end)

    it('同鱼重复上岸就地合并且只留更好成绩', function()
      local session = new_session()
      local player = make_player(1)
      session:note_landing(player, 'bass', 2)
      local ok, reason = session:note_landing(player, 'bass', 1)
      assert.is_true(ok)
      assert.same('merged', reason)
      assert.same(Records.scale(2), session.pending.bass.entry.w)
      session:note_landing(player, 'bass', 3)
      assert.same(Records.scale(3), session.pending.bass.entry.w)
      assert.same(2, session.stats.merged)
    end)

    it('时钟读不出来时拒收且不入队', function()
      local bad = { now = function() error('boom') end, on_second = make_signal() }
      local session = new_session({ clock = bad })
      local ok, reason = session:note_landing(make_player(1), 'bass', 2)
      assert.is_false(ok)
      assert.same('clock', reason)
      assert.is_nil(session.pending.bass)
      assert.is_not_nil(table.concat(printed, '\n'):find('[WorldRecords] 读取时钟失败', 1, true))
    end)
  end)

  describe('flush', function()
    it('未到期不提交，到期只提交一次并刷新缓存', function()
      local session = new_session()
      session:note_landing(make_player(1, 'A'), 'bass', 2)
      session:update()
      assert.same(0, session.adapter.submits)
      now = now + GameCfg.Records.FlushIntervalSec
      session:update()
      assert.same(0, session.adapter.submits, '提交要排在 Task.Spawn 里')
      pump()
      assert.same(1, session.adapter.submits)
      assert.same(1, session.stats.writes)
      assert.is_nil(session.pending.bass)
      assert.same(Records.scale(2), session.cache.bass.entry.w)
      assert.same(now, session.cache.bass.at)
    end)

    it('缓存里已有更好成绩就不再提交', function()
      local session = new_session()
      session:cache_set('bass', Records.entry(Records.scale(5), 9, 'B'), nil)
      session:note_landing(make_player(1), 'bass', 2)
      now = now + GameCfg.Records.FlushIntervalSec
      session:update()
      pump()
      assert.same(0, session.adapter.submits)
      assert.is_nil(session.pending.bass)
    end)

    it('写入中不重复提交', function()
      local session = new_session()
      session:note_landing(make_player(1), 'bass', 2)
      now = now + GameCfg.Records.FlushIntervalSec
      session:update()
      assert.is_true(session.pending.bass.writing)
      session:update()
      session:flush('bass')
      assert.same(0, session.adapter.submits)
      pump()
      assert.same(1, session.adapter.submits)
      assert.is_false(session.pending.bass and session.pending.bass.writing or false)
    end)

    it('提交失败按重试间隔重排并打印', function()
      local adapter = make_adapter()
      adapter.submit_plan = function() return false, nil, nil, 'io' end
      local session = new_session({ adapter = adapter })
      session:note_landing(make_player(1), 'bass', 2)
      now = now + GameCfg.Records.FlushIntervalSec
      session:update()
      pump()
      assert.same(1, session.stats.failures)
      assert.same(1, session.stats.retries)
      assert.same(1, session.pending.bass.attempts)
      assert.same(now + GameCfg.Records.RetryDelaySec, session.pending.bass.dueAt)
      assert.is_not_nil(table.concat(printed, '\n'):find('全服纪录提交失败，稍后重试', 1, true))
    end)

    it('重试耗尽后放弃待提交条目', function()
      GameCfg.Records.MaxRetries = 1
      local adapter = make_adapter()
      adapter.submit_plan = function() return false, nil, nil, 'io' end
      local session = new_session({ adapter = adapter })
      session:note_landing(make_player(1), 'bass', 2)
      for _ = 1, 2 do
        now = now + 10
        session:update()
        pump()
      end
      assert.same(1, session.stats.dropped)
      assert.is_nil(session.pending.bass)
      assert.is_not_nil(table.concat(printed, '\n'):find('全服纪录提交放弃（重试耗尽）', 1, true))
    end)

    it('提交期间又来了更好的纪录就保留并重排', function()
      local session = new_session()
      local player = make_player(1)
      session.adapter.submit_plan = function(_, choose)
        session:note_landing(player, 'bass', 9)
        local chosen = choose(nil)
        return true, chosen ~= nil, chosen, nil
      end
      session:note_landing(player, 'bass', 2)
      now = now + GameCfg.Records.FlushIntervalSec
      session:update()
      pump()
      assert.is_not_nil(session.pending.bass)
      assert.same(Records.scale(9), session.pending.bass.entry.w)
      assert.same(0, session.pending.bass.attempts)
      assert.same(now + GameCfg.Records.FlushIntervalSec, session.pending.bass.dueAt)
    end)
  end)

  describe('read', function()
    it('未知鱼种直接回不可用', function()
      local session = new_session()
      local got
      session:read('nope', function(state) got = state end)
      assert.same('unavailable', got.state)
      assert.same('unknown-fish', got.error)
      assert.same(0, session.adapter.reads)
    end)

    it('没有回调的请求不会崩', function()
      local session = new_session()
      session:read('bass')
      pump()
      assert.same(1, session.adapter.reads)
      assert.is_nil(session.reading.bass)
    end)

    it('缓存新鲜时直接回包不读平台', function()
      local session = new_session()
      session:cache_set('bass', Records.entry(Records.scale(3), 5, 'C'), nil)
      local got
      session:read('bass', function(state) got = state end)
      assert.same('ok', got.state)
      assert.same(3, got.weight)
      assert.same(0, session.adapter.reads)
    end)

    it('并发读只触发一次平台读并回给所有等待者', function()
      local adapter = make_adapter()
      adapter.read_plan = function() return true, Records.entry(Records.scale(4), 6, 'D'), nil end
      local session = new_session({ adapter = adapter })
      local first, second
      session:read('bass', function(state) first = state end)
      session:read('bass', function(state) second = state end)
      assert.same(0, adapter.reads)
      pump()
      assert.same(1, adapter.reads)
      assert.same('ok', first.state)
      assert.same(second.state, first.state)
      assert.is_nil(session.reading.bass)
      assert.same(Records.scale(4), session.cache.bass.entry.w)
    end)

    it('平台读失败回不可用并打印', function()
      local adapter = make_adapter()
      adapter.read_plan = function() return false, nil, 'io' end
      local session = new_session({ adapter = adapter })
      local got
      session:read('bass', function(state) got = state end)
      pump()
      assert.same('unavailable', got.state)
      assert.same('io', got.error)
      assert.is_not_nil(table.concat(printed, '\n'):find('全服纪录读取失败', 1, true))
    end)
  end)

  describe('handle', function()
    it('非法玩家、非表负载与非法 seq 都不回包', function()
      local session = new_session()
      session:handle(nil, { fishId = 'bass', seq = 1 })
      session:handle({ Name = 'bad' }, { fishId = 'bass', seq = 1 })
      session:handle(make_player(1), 'x')
      for _, seq in ipairs({ 0, 1.5, 2147483648 }) do
        session:handle(make_player(1), { fishId = 'bass', seq = seq })
      end
      session:handle(make_player(1), { fishId = 'bass', seq = '1' })
      pump()
      assert.same(0, #sent)
    end)

    it('正常请求回包并带上 seq', function()
      local adapter = make_adapter()
      adapter.read_plan = function() return true, Records.entry(Records.scale(2), 3, 'E'), nil end
      local session = new_session({ adapter = adapter })
      local player = make_player(3)
      session:handle(player, { fishId = 'bass', seq = 3 })
      pump()
      assert.same(1, #sent)
      assert.same('RecordsState', sent[1].name)
      assert.same(player, sent[1].player)
      assert.same(3, sent[1].value.seq)
      assert.same('ok', sent[1].value.state)
    end)

    it('旧 seq 重放不回包，更大的才受理', function()
      local session = new_session()
      local player = make_player(1)
      session:handle(player, { fishId = 'bass', seq = 3 })
      session:handle(player, { fishId = 'bass', seq = 3 })
      session:handle(player, { fishId = 'bass', seq = 2 })
      pump()
      assert.same(1, #sent)
      session:handle(player, { fishId = 'bass', seq = 4 })
      pump()
      assert.same(2, #sent)
    end)

    it('换玩家对象就重新开窗', function()
      local session = new_session()
      local first, second = make_player(8), make_player(8)
      second.Name = '重建'
      session:handle(first, { fishId = 'bass', seq = 5 })
      pump()
      session:handle(second, { fishId = 'bass', seq = 5 })
      pump()
      assert.same(2, #sent)
    end)

    it('平台成绩落后个人最好时回落到个人最佳', function()
      local adapter = make_adapter()
      adapter.read_plan = function() return true, Records.entry(Records.scale(2), 1, 'F'), nil end
      local session = new_session({
        adapter = adapter,
        player_data = { get_data_inst = function() return { PersonalBestScaled = function() return Records.scale(5) end } end },
      })
      session:handle(make_player(1), { fishId = 'bass', seq = 1 })
      pump()
      assert.same(Records.scale(5), session.pending.bass.entry.w)
      assert.same(1, #sent)
    end)

    it('平台成绩更好时不回退个人最佳', function()
      local adapter = make_adapter()
      adapter.read_plan = function() return true, Records.entry(Records.scale(5), 1, 'F'), nil end
      local session = new_session({
        adapter = adapter,
        player_data = { get_data_inst = function() return { PersonalBestScaled = function() return Records.scale(2) end } end },
      })
      session:handle(make_player(1), { fishId = 'bass', seq = 1 })
      pump()
      assert.is_nil(session.pending.bass)
      assert.same('ok', sent[1].value.state)
    end)

    it('回包状态不可用或个人最好缺失时不动待提交队列', function()
      local adapter = make_adapter()
      adapter.read_plan = function() return false, nil, 'io' end
      local session = new_session({
        adapter = adapter,
        player_data = { get_data_inst = function() return { PersonalBestScaled = function() return nil end } end },
      })
      session:handle(make_player(1), { fishId = 'bass', seq = 1 })
      pump()
      assert.same('unavailable', sent[1].value.state)
      assert.is_nil(session.pending.bass)
    end)
  end)

  describe('on_player_removing', function()
    it('离场清掉 seq 记忆与属主', function()
      local session = new_session()
      local player = make_player(1)
      session:handle(player, { fishId = 'bass', seq = 2 })
      pump()
      assert.same(2, session.last_seq[1])
      session:on_player_removing(player)
      assert.is_nil(session.last_seq[1])
      assert.is_nil(session.last_seq_players[1])
    end)

    it('非法玩家直接忽略', function()
      local session = new_session()
      session:on_player_removing(nil)
      assert.same('table', type(session.last_seq))
    end)
  end)
end)
