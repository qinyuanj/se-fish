local GameCfg = require('common.game_cfg')
local FishCatch = require('common.fish_catch')

local function reload_compendium()
  package.loaded['server.gameplay.player_compendium'] = nil
  return require('server.gameplay.player_compendium')
end

local function make_player(userId, name)
  return { UserId = userId, Name = name or ('P' .. tostring(userId)) }
end

local function make_data(overrides)
  local data = {
    load_state = 'ready',
    extra = { collection = { weights = {}, unlocked = {}, catches = {}, total = 0 } },
  }
  for key, value in pairs(overrides or {}) do data[key] = value end
  return data
end

local function make_save()
  local save = { modes = {}, requests = {}, executes = 0, failWrites = false }
  function save:resolve_request(player, data, kind, serial)
    self.requests[#self.requests + 1] = { player = player, kind = kind, serial = serial }
    local mode = self.modes[serial]
    if mode == 'pending' then return nil, 'pending' end
    if mode == 'invalid' then return nil, 'invalid' end
    if mode == 'replay' then return { serial = serial, kind = kind }, 'replay' end
    return { serial = serial, kind = kind }, 'write'
  end
  function save:execute(player, data, operation, transform, callback)
    self.executes = self.executes + 1
    if self.failWrites then
      self.failWrites = false
      return callback(false, 'io-err')
    end
    return callback(true, transform(data))
  end
  return save
end

describe('TestCrap216PlayerCompendium', function()
  local Comp, session, data, save, sent, quest_calls, record_calls, printed, old_print, old_re

  local function new_session(opts)
    opts = opts or {}
    local player_data = opts.player_data
    if player_data == nil then player_data = { get_data_inst = function() return data end } end
    session = setmetatable({
      queues = {}, last_seq = {},
      player_data = player_data,
      Save = opts.save or save,
      Quest = opts.quest,
      Records = opts.records,
    }, { __index = Comp })
    return session
  end

  before_each(function()
    Comp = reload_compendium()
    data = make_data()
    save = make_save()
    sent = {}
    quest_calls = { fact = {}, refresh = {} }
    record_calls = {}
    printed = {}
    old_print, old_re = _G.print, _G.REUtil
    _G.print = function(...)
      local parts = {}
      for i = 1, select('#', ...) do parts[i] = tostring(select(i, ...)) end
      printed[#printed + 1] = table.concat(parts, ' ')
    end
    _G.REUtil = {
      get_re = function(_, name)
        return { FireClient = function(_, player, value) sent[#sent + 1] = { name = name, player = player, value = value } end }
      end,
      check_recd = function() return false end,
    }
  end)

  after_each(function()
    _G.print, _G.REUtil = old_print, old_re
    package.loaded['server.gameplay.player_compendium'] = nil
  end)

  describe('snapshot', function()
    it('未注入 player_data 时返回不可用空集合', function()
      new_session({ player_data = false })
      local state = session:snapshot(make_player(1))
      assert.same('unavailable', state.state)
      assert.same(0, state.total)
      assert.same({}, state.unlocked)
    end)

    it('存档缺 extra 或 collection 时返回不可用空集合', function()
      new_session()
      data = { load_state = 'ready' }
      assert.same('unavailable', session:snapshot(make_player(1)).state)
      data = { load_state = 'ready', extra = {} }
      assert.same('unavailable', session:snapshot(make_player(1)).state)
    end)

    it('存档加载中时返回 loading，就绪后返回 ready 快照', function()
      new_session()
      data = { load_state = 'loading', extra = { collection = { total = 0 } } }
      assert.same('loading', session:snapshot(make_player(1)).state)
      data = make_data()
      data.extra.collection.unlocked.bass = true
      data.extra.collection.catches.bass = 2
      data.extra.collection.weights.bass = 300
      data.extra.collection.total = 2
      local state = session:snapshot(make_player(1))
      assert.same('ready', state.state)
      assert.same(2, state.total)
      assert.is_true(state.unlocked.bass)
      assert.same(300, state.weights.bass)
      state.unlocked.bass = false
      assert.is_true(data.extra.collection.unlocked.bass, '快照必须是浅拷贝')
    end)

    it('全图鉴完成标记随 achievements.final 变化', function()
      new_session()
      assert.is_nil(session:snapshot(make_player(1)).completed)
      data.extra.achievements = { final = false }
      assert.is_false(session:snapshot(make_player(1)).completed)
      data.extra.achievements.final = true
      assert.is_true(session:snapshot(make_player(1)).completed)
    end)
  end)

  describe('handle', function()
    it('拒绝非法玩家、非表负载与非法 seq', function()
      new_session()
      session:handle(nil, { seq = 1 })
      session:handle({ Name = 'bad' }, { seq = 1 })
      session:handle(make_player(1), 'not-table')
      session:handle(make_player(1), { seq = 'x' })
      session:handle(make_player(1), { seq = 1.5 })
      session:handle(make_player(1), { seq = 0 })
      session:handle(make_player(1), { seq = 2147483648 })
      assert.same(0, #sent)
    end)

    it('合法请求回包快照并带上 seq', function()
      new_session()
      local player = make_player(7)
      session:handle(player, { seq = 3 })
      assert.same(1, #sent)
      assert.same('CompendiumState', sent[1].name)
      assert.same(player, sent[1].player)
      assert.same(3, sent[1].value.seq)
      assert.same('ready', sent[1].value.state)
    end)

    it('同会话重放旧 seq 不再回包，更大 seq 才受理', function()
      new_session()
      local player = make_player(7)
      session:handle(player, { seq = 3 })
      session:handle(player, { seq = 3 })
      session:handle(player, { seq = 2 })
      assert.same(1, #sent)
      session:handle(player, { seq = 4 })
      assert.same(2, #sent)
    end)

    it('换了玩家对象就重新开窗', function()
      new_session()
      local first, second = make_player(9), make_player(9)
      second.Name = '重建'
      session:handle(first, { seq = 5 })
      session:handle(second, { seq = 5 })
      assert.same(2, #sent)
      session:handle(second, { seq = 1 })
      assert.same(2, #sent)
    end)
  end)

  describe('record_landing', function()
    it('拒绝非法入参、未知鱼种与非法轮次', function()
      new_session()
      assert.same({ false, 'invalid' }, { session:record_landing(nil, { fishId = 'bass' }) })
      assert.same({ false, 'invalid' }, { session:record_landing(make_player(1), 'x') })
      assert.same({ false, 'invalid' }, { session:record_landing(make_player(1), { fishId = 'nope', reelSerial = 1 }) })
      for _, serial in ipairs({ 0, -3, 1.5, 'x' }) do
        local ok, reason = session:record_landing(make_player(1), { fishId = 'bass', mult = 1, reelSerial = serial })
        assert.is_false(ok, tostring(serial))
        assert.same('invalid', reason)
      end
      assert.same(0, #save.requests)
    end)

    it('成功上岸写入重量、次数与总数', function()
      new_session()
      local player = make_player(1)
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 11 }))
      assert.same(1, save.executes)
      local bag = data.extra.collection
      assert.same(1, bag.total)
      assert.same(1, bag.catches.bass)
      assert.is_true(bag.unlocked.bass)
      assert.same(FishCatch.weight(GameCfg.Fish.bass, 1), bag.weights.bass)
      assert.same(0, #session.queues[player.UserId].events)
    end)

    it('同轮次重复入队回 duplicate，队列满回 busy', function()
      new_session()
      local player = make_player(1)
      save.modes[2] = 'pending'
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 2 }))
      local ok, reason = session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 2 })
      assert.is_false(ok)
      assert.same('duplicate', reason)
      session.max_queue = 1
      ok, reason = session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 3 })
      assert.is_false(ok)
      assert.same('busy', reason)
      session.max_queue = 16
    end)

    it('换玩家对象时重建队列而不是复用旧会话', function()
      new_session()
      local first = make_player(1)
      save.modes[4] = 'pending'
      assert.is_true(session:record_landing(first, { fishId = 'bass', mult = 1, reelSerial = 4 }))
      local stale = session.queues[first.UserId]
      assert.same(1, #stale.events)
      local second = make_player(1)
      second.Name = '重建'
      save.modes[4] = nil
      assert.is_true(session:record_landing(second, { fishId = 'bass', mult = 1, reelSerial = 5 }))
      assert.is_not_nil(session.queues[first.UserId])
      assert.same(second, session.queues[first.UserId].player)
    end)
  end)

  describe('drain', function()
    it('没有存档实例时不动队列也不请求落账', function()
      new_session({ player_data = { get_data_inst = function() return nil end } })
      local player = make_player(1)
      session.queues[player.UserId] = { player = player, events = { { reelSerial = 1, fishId = 'bass', mult = 1 } } }
      assert.is_nil(session:drain(player))
      assert.same(0, #save.requests)
      assert.same(1, #session.queues[player.UserId].events)
    end)

    it('平台挂起时保留事件，单事件请求不报错', function()
      new_session()
      local player = make_player(1)
      save.modes[6] = 'pending'
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 6 }))
      assert.same(1, #session.queues[player.UserId].events)
      assert.same(0, save.executes)
    end)

    it('非法请求丢弃事件并把原因回给单事件调用方', function()
      new_session()
      local player = make_player(1)
      save.modes[7] = 'invalid'
      local ok, reason = session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 7 })
      assert.is_false(ok)
      assert.same('invalid', reason)
      assert.same(0, #session.queues[player.UserId].events)
    end)

    it('重放请求丢弃事件并回 replay', function()
      new_session()
      local player = make_player(1)
      save.modes[8] = 'replay'
      local ok, reason = session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 8 })
      assert.is_false(ok)
      assert.same('replay', reason)
      assert.same(0, save.executes)
    end)

    it('写失败只打印不落账，队列解锁后仍可再写', function()
      new_session()
      local player = make_player(1)
      save.failWrites = true
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 12 }))
      assert.same(0, data.extra.collection.total)
      assert.is_not_nil(table.concat(printed, '\n'):find('[PlayerCompendium] 图鉴未落账', 1, true))
      assert.is_false(session.queues[player.UserId].writing)
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 13 }))
      assert.same(1, data.extra.collection.total)
    end)

    it('写成功后联动任务事实、已落账刷新与全服纪录', function()
      new_session({
        quest = {
          record_fact = function(_, draft, kind, payload) quest_calls.fact[#quest_calls.fact + 1] = { kind, payload, draft } end,
          refresh_committed = function(_, player) quest_calls.refresh[#quest_calls.refresh + 1] = player end,
        },
        records = { note_landing = function(_, player, fishId, weight) record_calls[#record_calls + 1] = { player, fishId, weight } end },
      })
      local player = make_player(1)
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 21 }))
      assert.same(1, #quest_calls.fact)
      assert.same('Land', quest_calls.fact[1][1])
      assert.same('reel:21', quest_calls.fact[1][2].eventId)
      assert.same('bass', quest_calls.fact[1][2].itemId)
      assert.same(1, #quest_calls.refresh)
      assert.same(1, #record_calls)
      assert.same('bass', record_calls[1][2])
      assert.same(data.extra.collection.weights.bass, record_calls[1][3])
      assert.same(1, data.extra.collection.total)
    end)

    it('更轻的一投不刷新个人最佳，也不再通知全服纪录', function()
      local notes = {}
      new_session({ records = { note_landing = function(_, _, fishId, weight) notes[#notes + 1] = { fishId, weight } end } })
      local player = make_player(1)
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1.5, reelSerial = 31 }))
      local best = data.extra.collection.weights.bass
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 0.5, reelSerial = 32 }))
      assert.same(best, data.extra.collection.weights.bass)
      assert.same(2, data.extra.collection.total)
    end)

    it('批量入队后逐条落账，第二条不再回原因', function()
      new_session()
      local player = make_player(1)
      save.modes[41], save.modes[42] = 'pending', 'pending'
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 41 }))
      assert.is_true(session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 42 }))
      assert.same(2, #session.queues[player.UserId].events)
      assert.same(0, save.executes)
      save.modes[41], save.modes[42] = nil, nil
      assert.is_nil(session:drain(player))
      assert.same(2, save.executes)
      assert.same(2, data.extra.collection.total)
      assert.same(0, #session.queues[player.UserId].events)
    end)

    it('update 会驱动所有玩家队列', function()
      new_session()
      local first, second = make_player(1), make_player(2)
      save.modes[51], save.modes[52] = 'pending', 'pending'
      session:record_landing(first, { fishId = 'bass', mult = 1, reelSerial = 51 })
      session:record_landing(second, { fishId = 'bass', mult = 1, reelSerial = 52 })
      save.modes[51], save.modes[52] = nil, nil
      session:update()
      assert.same(2, save.executes)
      assert.same(0, #session.queues[first.UserId].events)
      assert.same(0, #session.queues[second.UserId].events)
    end)

    it('离场排空只在有待办时启动，并在写完后回调', function()
      new_session()
      local player = make_player(1)
      assert.is_false(session:flush_before_leave(player, function() error('不应回调') end))
      save.modes[61] = 'pending'
      session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 61 })
      save.modes[61] = nil
      local done_calls = 0
      assert.is_true(session:flush_before_leave(player, function() done_calls = done_calls + 1 end))
      assert.same(1, done_calls)
      assert.same(1, data.extra.collection.total)
    end)

    it('on_player_removing 同时清掉队列与 seq 记忆', function()
      new_session()
      local player = make_player(1)
      session:handle(player, { seq = 1 })
      save.modes[71] = 'pending'
      session:record_landing(player, { fishId = 'bass', mult = 1, reelSerial = 71 })
      session:on_player_removing(player)
      assert.is_nil(session.queues[player.UserId])
      assert.is_nil(session.last_seq[player.UserId])
    end)

    it('on_player_removing 忽略非法玩家', function()
      new_session()
      session:on_player_removing(nil)
      assert.same('table', type(session.queues))
    end)
  end)
end)
