-- player_achievements 切片 11 目标函数的行为测试（拆分前后都须通过）。
-- 失败方式先列：
--   1. confirm 在数据实例不匹配、已在落账或下一笔操作未就绪时仍调用 Save；
--   2. 无 Save 时未在本地写已交付标记、未标脏；
--   3. 草稿里该成就未解锁时仍落账；
--   4. execute 拒绝落账时 busy 未清、或失败日志丢失；
--   5. 完成回调遇到数据实例已更换时仍动 busy；
--   6. update 缺 player_data / Players / World 时没有提前返回；
--   7. 冷却未到、已交付、busy 中、未初始化、未解锁时仍去查平台；
--   8. 平台已完成未落账、未完成未补交一次、查询或提交抛错后未保留补交；
--   9. 占位符成就不按 Debug 开关筛选、或占位符已完成时误落账；
--  10. retry_at 未推进到 now + RetrySec。

local GameCfg = require("common.game_cfg")
local Achievements = require("server.gameplay.player_achievements")

local RETRY = GameCfg.AchievementDelivery.RetrySec
-- 载入时记下真源配置：本文件在多个 describe 里打补丁，还原必须回到这里而不是"上一次安装的值"。
-- 反例（已修）：曾用一对 saved_* 变量在 install_config 里保存、restore_config 里写回，
-- 首个 describe 没有安装却也在 after_each 里还原，于是一条用例后 GameCfg.Achievements 就被写成 nil，
-- 后面再安装时保存到的已是 nil，真源丢失；同一进程里随后的经济/兑换类测试全红。
local ORIGINAL_ACHIEVEMENTS, ORIGINAL_DEBUG = GameCfg.Achievements, GameCfg.Debug

local function install_config(achievements, debug)
  GameCfg.Achievements, GameCfg.Debug = achievements, debug
end

local function restore_config()
  GameCfg.Achievements, GameCfg.Debug = ORIGINAL_ACHIEVEMENTS, ORIGINAL_DEBUG
end

-- 在指定配置下执行，结束恢复原配置（同一用例内可多次切换）。
local function with_config(achievements, debug, run)
  local keep_a, keep_d = GameCfg.Achievements, GameCfg.Debug
  GameCfg.Achievements, GameCfg.Debug = achievements, debug
  local ok, err = pcall(run)
  GameCfg.Achievements, GameCfg.Debug = keep_a, keep_d
  if not ok then
    error(err, 0)
  end
end

local function make_data(extra)
  local data = { inited = true, extra = extra or {}, updates = 0 }
  function data:UpdateData()
    self.updates = self.updates + 1
  end
  return data
end

-- Save 替身：记录调用次数，按开关返回拒绝或直接跑完成回调。
local function make_save(opts)
  local save = { next_calls = 0, exec_calls = 0 }
  function save:next_operation(player, tag)
    self.next_calls = self.next_calls + 1
    self.tag = tag
    if opts.no_operation then return nil end
    return { id = "op" }
  end
  function save:execute(player, draft_source, operation, draft_fn, done_fn)
    self.exec_calls = self.exec_calls + 1
    self.operation = operation
    if opts.refuse then return false, "still-busy" end
    local first, second = draft_fn(draft_source)
    self.draft = { first, second }
    if done_fn then done_fn(opts.done_ok ~= false, opts.done_result or "detail") end
    return true
  end
  return save
end

-- ArchiveService 替身：记录查询与提交，可按开关抛错。
local function make_archive(opts)
  local archive = { queries = {}, submits = {} }
  function archive:IsAchievementCompleted(player, id)
    self.queries[#self.queries + 1] = id
    if opts.query_error then error("query-boom") end
    return opts.completed
  end
  function archive:SetAchievementProgress(player, id, value)
    self.submits[#self.submits + 1] = { id = id, value = value }
    if opts.submit_error then error("submit-boom") end
    return true
  end
  return archive
end

local function make_session(opts)
  local player = opts.player
  local data = opts.data
  return setmetatable({
    busy = {},
    retry_at = {},
    player_data = { get_data_inst = function() return data end },
    Save = opts.save,
    Players = { GetPlayers = function() return { player } end },
    World = { GetServerTime = function() return opts.now or 1000 end },
    archive = opts.archive,
  }, { __index = Achievements })
end

describe("achievements.confirm", function()
  local player, data
  before_each(function()
    player = { UserId = 5206 }
    data = make_data({ achievements = { first = true } })
  end)
  after_each(restore_config)

  it("数据实例不匹配或已在落账时直接返回", function()
    local save = make_save({})
    Achievements.confirm(make_session({ player = player, data = make_data({}), save = save }), player, data, "first")
    assert.are.equal(0, save.next_calls)
    local busy = make_session({ player = player, data = data, save = save })
    busy.busy[player.UserId] = true
    busy:confirm(player, data, "first")
    assert.are.equal(0, save.next_calls)
  end)

  it("无 Save 时本地落账并标脏", function()
    make_session({ player = player, data = data }):confirm(player, data, "first")
    assert.is_true(data.extra.achievementDelivered.first)
    assert.are.equal(1, data.updates)
  end)

  it("草稿未解锁时拒绝落账", function()
    local save = make_save({})
    local locked = make_data({ achievements = { first = false } })
    make_session({ player = player, data = locked, save = save }):confirm(player, locked, "first")
    assert.is_nil(save.draft[1])
    assert.are.equal("not-completed", save.draft[2])
    assert.is_nil(locked.extra.achievementDelivered)
  end)

  it("平台接受时落账、清 busy", function()
    local save = make_save({})
    local session = make_session({ player = player, data = data, save = save })
    session:confirm(player, data, "first")
    assert.are.equal(1, save.next_calls)
    assert.are.equal("achievement-confirm", save.tag)
    assert.is_true(save.draft[1].ok)
    assert.are.equal("first", save.draft[1].achievement)
    assert.is_true(data.extra.achievementDelivered.first)
    assert.is_nil(session.busy[player.UserId])
  end)

  it("下一笔操作未就绪时不执行", function()
    local save = make_save({ no_operation = true })
    local session = make_session({ player = player, data = data, save = save })
    session:confirm(player, data, "first")
    assert.are.equal(0, save.exec_calls)
    assert.is_nil(session.busy[player.UserId])
  end)

  it("平台拒绝落账时清 busy 且不写标记", function()
    local save = make_save({ refuse = true })
    local session = make_session({ player = player, data = data, save = save })
    session:confirm(player, data, "first")
    assert.is_nil(session.busy[player.UserId])
    assert.is_nil(data.extra.achievementDelivered)
  end)

  it("完成回调遇到数据实例已更换时不动 busy", function()
    local current = data
    local save = make_save({})
    local session = setmetatable({
      busy = {},
      retry_at = {},
      player_data = { get_data_inst = function() return current end },
      Save = save,
      Players = { GetPlayers = function() return { player } end },
      World = { GetServerTime = function() return 1000 end },
      archive = nil,
    }, { __index = Achievements })
    local original_execute = save.execute
    function save:execute(draft_player, draft_source, operation, draft_fn, done_fn)
      current = make_data({ achievements = { first = true } })
      return original_execute(self, draft_player, draft_source, operation, draft_fn, done_fn)
    end
    session:confirm(player, data, "first")
    assert.is_true(session.busy[player.UserId])
    assert.is_true(data.extra.achievementDelivered.first)
  end)
end)

describe("achievements.update", function()
  local player, data
  before_each(function()
    player = { UserId = 5206 }
    data = make_data({ achievements = { first = true } })
    install_config({ first = { PlatformId = 1001 } }, nil)
  end)
  after_each(restore_config)

  it("缺依赖时直接返回", function()
    assert.is_nil(Achievements.update({}))
    assert.is_nil(Achievements.update({ player_data = {} }))
    assert.is_nil(Achievements.update({ player_data = {}, Players = {} }))
  end)

  it("平台已完成时落账并推进补交冷却", function()
    local archive = make_archive({ completed = true })
    local save = make_save({})
    local session = make_session({ player = player, data = data, save = save, archive = archive, now = 1000 })
    session:update()
    assert.same({ 1001 }, archive.queries)
    assert.are.equal(1, save.exec_calls)
    assert.are.equal(1000 + RETRY, session.retry_at[player.UserId])
  end)

  it("平台未完成时补交一次进度", function()
    local archive = make_archive({ completed = false })
    local session = make_session({ player = player, data = data, archive = archive, now = 50 })
    session:update()
    assert.same({ { id = 1001, value = 1 } }, archive.submits)
    assert.are.equal(50 + RETRY, session.retry_at[player.UserId])
  end)

  it("冷却未到、已交付或 busy 中都不查平台", function()
    local archive = make_archive({ completed = true })
    local cooling = make_session({ player = player, data = data, archive = archive, now = 10 })
    cooling.retry_at[player.UserId] = 100
    cooling:update()
    local delivered = make_data({ achievements = { first = true }, achievementDelivered = { first = true } })
    make_session({ player = player, data = delivered, archive = archive, now = 100 }):update()
    local busy = make_session({ player = player, data = data, archive = archive, now = 100 })
    busy.busy[player.UserId] = true
    busy:update()
    assert.are.equal(0, #archive.queries)
  end)

  it("未初始化、未解锁或没有数据时跳过", function()
    local archive = make_archive({ completed = true })
    make_session({ player = player, data = make_data({ achievements = {} }), archive = archive, now = 100 }):update()
    local raw = make_data({})
    raw.inited = false
    make_session({ player = player, data = raw, archive = archive, now = 100 }):update()
    make_session({ player = player, data = nil, archive = archive, now = 100 }):update()
    assert.are.equal(0, #archive.queries)
  end)

  it("查询抛错时保留补交且不提交", function()
    local archive = make_archive({ query_error = true })
    local session = make_session({ player = player, data = data, archive = archive, now = 100 })
    session:update()
    assert.are.equal(0, #archive.submits)
    assert.are.equal(100 + RETRY, session.retry_at[player.UserId])
  end)

  it("提交抛错时保留补交", function()
    local archive = make_archive({ completed = false, submit_error = true })
    local session = make_session({ player = player, data = data, archive = archive, now = 100 })
    session:update()
    assert.are.equal(1, #archive.submits)
    assert.are.equal(100 + RETRY, session.retry_at[player.UserId])
  end)

  it("占位符成就只在 Debug 开启时投递且不落账", function()
    local archive = make_archive({ completed = true })
    local save = make_save({})
    local placeholder = make_data({ achievements = { second = true } })
    with_config({ second = { PlaceholderId = 2002 } }, nil, function()
      make_session({ player = player, data = placeholder, archive = archive, save = save, now = 100 }):update()
    end)
    assert.are.equal(0, #archive.queries)
    with_config({ second = { PlaceholderId = 2002 } }, { Enabled = true }, function()
      make_session({ player = player, data = placeholder, archive = archive, save = save, now = 100 }):update()
    end)
    assert.same({ 2002 }, archive.queries)
    assert.are.equal(0, save.exec_calls)
  end)

  it("没有 archive 时只推进冷却", function()
    local session = make_session({ player = player, data = data, now = 100 })
    session:update()
    assert.are.equal(100 + RETRY, session.retry_at[player.UserId])
  end)
end)
