-- 切片 04：server.gameplay.player_quest 拆分后的行为回归（CRAP 清零）。
-- 入口：直接拿模块表做原型建会话，绕过 mount 的宿主依赖，Save / player_data 用假件。
local GameCfg = require("common.game_cfg")

local SENT = {}
_G.REUtil = {
  get_re = function(_, name)
    return { FireClient = function(_, player, state) SENT[#SENT + 1] = { channel = name, player = player, state = state } end }
  end,
}

local Mgr = require("server.gameplay.player_quest")

local function new_player(uid)
  local player = { UserId = uid, attrs = {} }
  function player:SetAttribute(key, value) self.attrs[key] = value end
  return player
end

local function new_session()
  return setmetatable({ States = {}, Players = {}, queues = {} }, { __index = Mgr })
end

local function new_data(quest)
  return { inited = true, save_meta = { epoch = 7 }, extra = { quest = quest } }
end

local function new_player_data()
  return { get_data_inst = function(_, player) return player.data end }
end

local function new_save()
  local save = { executed = 0, accepts = true, statuses = {}, kinds = {} }
  function save:status(uid)
    return self.statuses[uid] or { loadState = "ready", autosavePaused = false }
  end
  function save:next_operation(player, kind)
    self.kinds[#self.kinds + 1] = kind
    return { kind = kind, seq = #self.kinds }
  end
  function save:execute(player, data, operation, transform, done)
    self.executed = self.executed + 1
    if not self.accepts then return false end
    local result = transform({ extra = data.extra, save_meta = data.save_meta })
    if done then done(true, result) end
    return true
  end
  return save
end

local function fact(event_id, count)
  return { kind = "PickBait", itemId = "worm", count = count or 1, eventId = event_id }
end

describe("切片 04 任务进度拆分", function()
  local session, player, data, save

  before_each(function()
    SENT = {}
    session, player, data, save = new_session(), new_player(9), new_data(nil), new_save()
    session.player_data = new_player_data()
    player.data = data
  end)

  it("挂载时按存档恢复进度并发布", function()
    session:on_player_added(player)
    assert.are.equal(1, session.States[9].step)
    assert.are.equal(1, #SENT)
    assert.are.equal("QuestState", SENT[1].channel)
    assert.are.equal(1, SENT[1].state.step)
    assert.are.equal(1, player.attrs.QuestStep)
    assert.are.equal("string", type(player.attrs.QuestText))
  end)

  it("重复 on_player_added 不重复挂载", function()
    session:on_player_added(player)
    session:on_player_added(player)
    assert.are.equal(1, #SENT)
  end)

  it("没有 Save 时直接改内存：计数不推提示", function()
    session:on_player_added(player)
    SENT = {}
    assert.is_true(session:notify("PickBait", player, { itemId = "worm", eventId = "a", count = 1 }))
    assert.are.equal(1, session.States[9].count)
    assert.are.equal(1, SENT[1].state.count)
    assert.is_nil(SENT[1].state.notice)
  end)

  it("没有 Save 时完成一步给下一步提示", function()
    session:on_player_added(player)
    SENT = {}
    for index = 1, 50 do
      session:notify("PickBait", player, { itemId = "worm", eventId = "e" .. index, count = 1 })
      if session.States[9].step > 1 then break end
    end
    assert.are.equal(2, session.States[9].step)
    assert.are.equal(string.format(GameCfg.Quest.NextNotice, GameCfg.Quest.Steps[2].Text), SENT[#SENT].state.notice)
  end)

  it("没有 Save 时做完最后一步给完成文案", function()
    session:on_player_added(player)
    local steps = GameCfg.Quest.Steps
    session.States[9] = { step = #steps, count = 0, seen = {} }
    SENT = {}
    assert.is_true(session:notify("Feed", player, { category = "fish", eventId = "last", count = 1000 }))
    assert.is_true(SENT[#SENT].state.done)
    assert.are.equal(GameCfg.Quest.DoneText, SENT[#SENT].state.notice)
  end)

  it("步骤类型不匹配的事实不计数", function()
    session:on_player_added(player)
    assert.is_false(session:notify("Feed", player, { category = "fish", eventId = "x", count = 1 }))
    assert.are.equal(0, session.States[9].count)
  end)

  it("有 Save 时事件入队并落账", function()
    session.Save = save
    session:on_player_added(player)
    assert.is_true(session:notify("PickBait", player, { itemId = "worm", eventId = "a", count = 1 }))
    assert.are.equal(1, save.executed)
    assert.are.equal(0, #session.queues[9].events)
    assert.are.equal(1, session.States[9].count)
    assert.are.equal(1, data.extra.quest.count)
    assert.is_nil(session.queues[9].tail)
    assert.are.equal("quest-fact", save.kinds[1])
  end)

  it("队列已进入离场流程时不再接事实", function()
    session.Save = save
    session:on_player_added(player)
    session.queues[9].leaving = true
    assert.is_false(session:notify("PickBait", player, { itemId = "worm", eventId = "a", count = 1 }))
    assert.are.equal(0, save.executed)
  end)

  it("事件 id 必须是非空且不超过 160 字节的字符串", function()
    session.Save = save
    session:on_player_added(player)
    assert.is_false(session:notify("PickBait", player, { itemId = "worm", eventId = 1, count = 1 }))
    assert.is_false(session:notify("PickBait", player, { itemId = "worm", eventId = "", count = 1 }))
    assert.is_false(session:notify("PickBait", player, { itemId = "worm", eventId = string.rep("a", 161), count = 1 }))
    assert.are.equal(0, #session.queues[9].events)
  end)

  it("存档停摆时队列标失败并放掉离场回调", function()
    session.Save = save
    session:on_player_added(player)
    local queue, left = session.queues[9], 0
    save.statuses[9] = { loadState = "failed" }
    queue.events[1] = fact("7:a")
    queue.leave = function() left = left + 1 end
    session:drain(player)
    assert.is_true(queue.failed)
    assert.is_nil(queue.leave)
    assert.are.equal(1, left)
    assert.are.equal(0, save.executed)
  end)

  it("拿不到执行凭据时不落账", function()
    session.Save = save
    session:on_player_added(player)
    save.next_operation = function() return nil end
    local queue = session.queues[9]
    queue.events[1] = fact("7:a")
    session:drain(player)
    assert.are.equal(0, save.executed)
    assert.is_nil(queue.writing)
  end)

  it("execute 拒绝时写入标记复位", function()
    session.Save = save
    session:on_player_added(player)
    save.accepts = false
    local queue = session.queues[9]
    queue.events[1] = fact("7:a")
    session:drain(player)
    assert.is_false(queue.writing)
    assert.are.equal(1, #queue.events)
  end)

  it("落账失败时标失败并保留事件", function()
    session.Save = save
    session:on_player_added(player)
    local queue, left = session.queues[9], 0
    function save:execute(_, _, _, transform, done)
      transform({ extra = data.extra, save_meta = data.save_meta })
      done(false, "write-failed")
      return true
    end
    queue.events[1] = fact("7:a")
    queue.leave = function() left = left + 1 end
    session:drain(player)
    assert.is_true(queue.failed)
    assert.are.equal(1, #queue.events)
    assert.are.equal(1, left)
  end)

  it("已落账状态一致时不重发状态", function()
    session.Save = save
    session:on_player_added(player)
    SENT = {}
    session:refresh_committed(player, data)
    assert.are.equal(0, #SENT)
    data.inited = false
    data.extra.quest = { step = 2, count = 0 }
    session:refresh_committed(player, data)
    assert.are.equal(0, #SENT)
  end)

  it("步数前进时重算队列尾并推提示", function()
    session.Save = save
    session:on_player_added(player)
    local queue = session.queues[9]
    queue.events[1] = fact("7:e1")
    data.extra.quest = { step = 2, count = 0 }
    SENT = {}
    session:refresh_committed(player, data)
    assert.are.equal(2, session.States[9].step)
    assert.is_not_nil(queue.tail)
    assert.are.equal(0, queue.tail.count)
    assert.are.equal(string.format(GameCfg.Quest.NextNotice, GameCfg.Quest.Steps[2].Text), SENT[1].state.notice)
  end)

  it("队列正在写时不重算尾，只刷状态", function()
    session.Save = save
    session:on_player_added(player)
    local queue = session.queues[9]
    queue.writing = true
    queue.events[1] = fact("7:e1")
    data.extra.quest = { step = 2, count = 0 }
    session:refresh_committed(player, data)
    assert.is_nil(queue.tail)
    assert.are.equal(1, #queue.events)
  end)

  it("队列排空后放掉等着的离场回调", function()
    session.Save = save
    session:on_player_added(player)
    local queue, left = session.queues[9], 0
    queue.leave = function() left = left + 1 end
    data.extra.quest = { step = 2, count = 0 }
    session:refresh_committed(player, data)
    assert.are.equal(1, left)
    assert.is_nil(queue.leave)
  end)

  it("没有 Save 或队列不属于该玩家时不留场", function()
    assert.is_false(session:flush_before_leave(player, function() end))
    session.Save = save
    session:on_player_added(player)
    session.queues[9].player = new_player(8)
    assert.is_false(session:flush_before_leave(player, function() end))
  end)

  it("还有事实没落账时挂起离场回调并排空", function()
    session.Save = save
    session:on_player_added(player)
    local queue, left = session.queues[9], 0
    queue.events[1] = fact("7:a")
    assert.is_true(session:flush_before_leave(player, function() left = left + 1 end))
    assert.is_true(queue.leaving)
    assert.are.equal(1, save.executed)
    assert.are.equal(1, left)
    assert.is_nil(queue.leave)
  end)

  it("加载未完成或队列已失败时不留场", function()
    session.Save = save
    session:on_player_added(player)
    local queue = session.queues[9]
    queue.events[1] = fact("7:a")
    save.statuses[9] = { loadState = "loading" }
    assert.is_false(session:flush_before_leave(player, function() end))
    save.statuses[9] = { loadState = "ready" }
    queue.failed = true
    assert.is_false(session:flush_before_leave(player, function() end))
  end)

  it("保存暂停时放弃未落账事实", function()
    session.Save = save
    session:on_player_added(player)
    local queue = session.queues[9]
    queue.events[1] = fact("7:a")
    save.statuses[9] = { loadState = "ready", autosavePaused = true }
    assert.is_false(session:flush_before_leave(player, function() end))
    assert.is_true(queue.failed)
    assert.is_nil(queue.leave)
    assert.are.equal(0, save.executed)
  end)

  it("队列已排空时不留场", function()
    session.Save = save
    session:on_player_added(player)
    assert.is_false(session:flush_before_leave(player, function() end))
  end)

  it("离场清理三个表，get_state 只认当前玩家", function()
    session:on_player_added(player)
    assert.are.equal(session.States[9], session:get_state(player))
    assert.is_nil(session:get_state(new_player(9)))
    session:on_player_removing(player)
    assert.is_nil(session.States[9])
    assert.is_nil(session.Players[9])
    assert.is_nil(session.queues[9])
  end)
end)
