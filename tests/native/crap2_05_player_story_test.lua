-- 切片 05：player_story 拆分后的分支钉（CRAP 清零第 2 轮）。
-- 失败方式先列，每条对应下面的用例：
--   1. StoryService 取不到或 StartStory 报错时，开场没有转到可读的兜底对话，玩家卡在 pending；
--   2. 账上已读过的剧情被再次开场，或同一玩家的降级会话不重发兜底；
--   3. 剧情信号不校验剧情 ID / 玩家归属，别的剧情或别的玩家把相位推乱；
--   4. complete 收下读键不符或来源非法的落账请求，把未读当已读写进存档；
--   5. 离场落账在存档暂停时仍然放行离开，或在落账失败后不再重试（玩家已读丢失）；
--   6. 开场超时到点却找不到玩家时没有撤掉超时，之后每秒重复降级；
--   7. StoryRead 遥控的非法载荷或限流命中仍落账。
local PlayerStory = require("server.gameplay.player_story")
local GameCfg = require("common.game_cfg")

local STORY_ID = "T-05"

--- 假信号：记录 Connect 的处理器，供用例手动触发。
local function fake_signal()
  local signal = { handlers = {} }
  function signal:Connect(fn)
    table.insert(self.handlers, fn)
    return { Disconnect = function() end }
  end
  function signal:fire(actor, ...)
    for _, fn in ipairs(self.handlers) do fn(actor, ...) end
  end
  return signal
end

--- 搭一套剧情会话环境：假 game / REUtil / 存档 / 时钟，返回装配好的 session 与可观测替身。
---@param opts table?
---@return table
local function make_world(opts)
  opts = opts or {}
  local env = { fire = {}, task_queue = {}, cleanups = {}, subscribed = {} }
  env.player = { UserId = opts.user_id or 9001 }
  env.read_key = GameCfg.Story.ReadKey or 'opening'

  local re = {}
  local function get_re(_, name)
    if not re[name] then
      re[name] = {
        OnServerEvent = fake_signal(),
        FireClient = function(_, _, payload) table.insert(env.fire, { name = name, payload = payload }) end,
      }
    end
    return re[name]
  end
  env.re = re

  env.scope = {
    on_cleanup = function(_, fn) table.insert(env.cleanups, fn) end,
    subscribe = function(_, token, fn) table.insert(env.subscribed, { token = token, fn = fn }) end,
  }

  local service = { start_calls = {} }
  for _, name in ipairs({ 'OnStoryStart', 'OnStoryEnd', 'OnStorySkip' }) do
    if not (opts.omit_signals and opts.omit_signals[name]) then service[name] = fake_signal() end
  end
  function service:StartStory(player, story_id)
    table.insert(self.start_calls, { player = player, story_id = story_id })
    if opts.start_error then error('start-boom') end
  end
  env.service = service

  local data = { extra = { story = { read = opts.read or {} } } }
  env.data = data
  local save = {
    status = function(_, _user_id)
      return { loadState = opts.load_state or 'ready', autosavePaused = opts.paused == true }
    end,
    next_operation = function() return opts.no_operation and nil or { kind = 'story-read' } end,
    execute = function(_, _player, _data, _op, draft, callback)
      if opts.execute_refuses then return false end
      if opts.write_fails then
        callback(false, 'io-err')
        return false
      end
      callback(true, draft(data))
      return true
    end,
  }
  env.save = save

  _G.game = {
    GetService = function(_, name)
      if name == 'Task' then
        return { Spawn = function(_, fn) table.insert(env.task_queue, fn) end }
      end
      if name == 'Players' then
        local players = opts.players
        if opts.online then players = { env.player } end
        return { GetPlayers = function() return players or {} end }
      end
      if name == 'StoryService' then
        if opts.service_error then error('story-service-missing') end
        return service
      end
      error('unknown service ' .. tostring(name))
    end,
  }
  _G.REUtil = { get_re = get_re, check_recd = function() return opts.throttled == true end }

  local now = opts.now or 1000
  env.now = function(value)
    if value then now = value end
    return now
  end

  local player_tree = {}
  env.player_tree = player_tree
  env.session = PlayerStory.mount(env.scope, player_tree, {
    player = env.player,
    player_data = { get_data_inst = function() return opts.no_data and nil or data end },
    save = opts.no_save and nil or save,
    clock = { now = function() return now end, on_second = 'on_second' },
  })
  env.state = env.session.States[env.player.UserId]
  return env
end

--- 跑到期的开场超时（update 里的截止判定）。
local function expire_deadline(env)
  env.now(env.now() + 1000)
  env.session:update()
end

describe("player_story 拆分后的分支（切片 05）", function()
  local saved_game, saved_reutil, saved_story
  before_each(function()
    saved_game, saved_reutil = rawget(_G, 'game'), rawget(_G, 'REUtil')
    saved_story = {}
    for key, value in pairs(GameCfg.Story) do saved_story[key] = value end
    GameCfg.Story.StoryId = STORY_ID
    GameCfg.Story.StartTimeoutSec = 5
  end)
  after_each(function()
    _G.game, _G.REUtil = saved_game, saved_reutil
    for key in pairs(GameCfg.Story) do GameCfg.Story[key] = nil end
    for key, value in pairs(saved_story) do GameCfg.Story[key] = value end
  end)

  describe("开场", function()
    it("StoryService 取不到时降到可读兜底", function()
      local env = make_world({ service_error = true })
      assert.same('fallback', env.state.phase)
      assert.same('StoryNotice', env.fire[1].name)
      assert.is_nil(env.state.deadline)
    end)

    it("StartStory 报错时同样降到兜底", function()
      local env = make_world({ start_error = true })
      assert.same(1, #env.service.start_calls)
      assert.same(STORY_ID, env.service.start_calls[1].story_id)
      assert.same('fallback', env.state.phase)
    end)

    it("账上已读过的剧情不再开场", function()
      local env = make_world({ read = { opening = true } })
      assert.is_nil(env.session.States[env.player.UserId])
      assert.is_nil(env.session.requested[env.player.UserId])
    end)

    it("同一玩家的降级会话再次请求只重发兜底", function()
      local env = make_world({ service_error = true })
      env.session:begin(env.player)
      assert.same(2, #env.fire)
      assert.same('StoryNotice', env.fire[2].name)
    end)
  end)

  describe("剧情信号", function()
    it("OnStoryStart 推进相位并撤掉超时", function()
      local env = make_world({})
      assert.same('pending', env.state.phase)
      env.session:on_signal('OnStoryStart', env.player, STORY_ID)
      assert.same('started', env.state.phase)
      assert.is_nil(env.state.deadline)
    end)

    it("剧情 ID 不符或玩家不符的信号被忽略", function()
      local env = make_world({})
      env.session:on_signal('OnStoryStart', env.player, 'T-other')
      assert.same('pending', env.state.phase)
      env.session:on_signal('OnStoryEnd', { UserId = env.player.UserId }, STORY_ID)
      assert.is_nil(env.state.completeSource)
      assert.same('pending', env.state.phase)
    end)

    it("OnStorySkip 在播放中把来源记为 skip", function()
      local env = make_world({})
      env.session:on_signal('OnStoryStart', env.player, STORY_ID)
      env.session:on_signal('OnStorySkip', env.player, STORY_ID)
      assert.same('read', env.state.phase)
      assert.same(true, env.data.extra.story.read[env.read_key])
    end)
  end)

  describe("落账请求", function()
    it("读键不符或来源非法都拒绝", function()
      local env = make_world({})
      assert.is_false(env.session:complete(env.player, 'other-key', 'end'))
      assert.is_false(env.session:complete(env.player, env.read_key, 'bogus'))
      assert.is_nil(env.state.completeSource)
    end)

    it("落账失败时保留待落账来源并下发未落账提示", function()
      local env = make_world({ write_fails = true })
      assert.is_false(env.session:complete(env.player, env.read_key, 'end'))
      assert.same('end', env.state.completeSource)
      assert.is_true(env.state.failed)
      assert.same(false, env.fire[#env.fire].payload.read)
    end)

    it("没有存档管理器时只在内存里标记已读", function()
      local env = make_world({ no_save = true })
      assert.is_true(env.session:complete(env.player, env.read_key, 'end'))
      assert.same('read', env.state.phase)
    end)
  end)

  describe("离场", function()
    it("保存暂停时保留未读、置失败并不放行离场", function()
      local env = make_world({ execute_refuses = true, paused = true })
      env.session:complete(env.player, env.read_key, 'end')
      local left = false
      assert.is_false(env.session:flush_before_leave(env.player, function() left = true end))
      assert.is_true(left == false)
      assert.is_true(env.state.failed)
    end)

    it("落账失败后排一次离场重试且只排一次", function()
      local env = make_world({ execute_refuses = true })
      env.session:complete(env.player, env.read_key, 'end')
      local left = false
      assert.is_true(env.session:flush_before_leave(env.player, function() left = true end))
      assert.same(1, #env.task_queue)
      local jobs, queued = env.task_queue, 0
      env.task_queue = {}
      for _, fn in ipairs(jobs) do fn() end
      queued = #env.task_queue
      assert.same(1, queued)
      assert.is_true(left == false)
    end)
  end)

  describe("开场超时", function()
    it("到点且玩家不在线时只撤掉超时", function()
      local env = make_world({ players = {} })
      expire_deadline(env)
      assert.is_nil(env.state.deadline)
      assert.same('pending', env.state.phase)
    end)

    it("到点且玩家在线时降级到兜底", function()
      local env = make_world({ online = true })
      env.now(env.now() + 1000)
      env.session:update()
      assert.same('fallback', env.state.phase)
      assert.same(1, #env.fire)
    end)
  end)

  describe("遥控入口", function()
    it("StoryRead 载荷非法或限流命中都不落账", function()
      local env = make_world({ service_error = true })
      local signal = env.re.StoryRead.OnServerEvent
      signal:fire(env.player, nil)
      signal:fire(env.player, { action = 'write', read_key = env.read_key })
      signal:fire(env.player, { action = 'read', read_key = 5 })
      assert.is_nil(env.state.completeSource)
      signal:fire(env.player, { action = 'read', read_key = env.read_key })
      assert.same('read', env.state.phase)
    end)

    it("限流命中时 RequestStory 不重开剧情", function()
      local env = make_world({ throttled = true })
      local before = env.session.States[env.player.UserId]
      env.re.RequestStory.OnServerEvent:fire(env.player)
      assert.same(before, env.session.States[env.player.UserId])
    end)

    it("缺信号的剧情服务只绑现有信号，不报错", function()
      local env = make_world({ omit_signals = { OnStorySkip = true } })
      assert.is_nil(env.service.OnStorySkip)
      assert.same(1, #env.service.OnStoryStart.handlers)
      assert.same(1, #env.service.OnStoryEnd.handlers)
    end)
  end)
end)
