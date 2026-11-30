-- 切片 crap2-43 回归：ServerRuntime 的小队状态请求处理器（make_party_state_handler）。
-- fast 车道此前只完成绑定、从不触发回调，处理器的三条路径一条都没被走过。
-- 失败方式先列：
--   1. 世界没起来（world 为空）时到达的状态请求抛错，而不是静默返回；
--   2. 不在名册的请求者（含同 UserId 的另一个玩家对象）被当成队员，把快照推给错人；
--   3. 名册内本人请求时不回推自己的队伍快照。

local LifeHost = require("tests.support.life_host")

describe("crap2-43 ServerRuntime：小队状态请求处理", function()
  local host
  local dispatch

  after_each(function()
    if host then host:shutdown() end
    host = nil
    dispatch = nil
  end)

  -- 起运行时并截获 PartyStateRequest 下发到 make_party_state_handler 的回调本身。
  local function boot()
    host = LifeHost.start({
      now = 100,
      bind_party_state_request = function(handler) dispatch = handler end,
    })
    assert.is_function(dispatch)
    return host
  end

  local function party_state_pushes()
    local channel = host.events["PartyState"]
    return channel and channel.clients or {}
  end

  it("名册内在线玩家请求时回推自己的队伍快照", function()
    boot()
    local player = LifeHost.player(4301)
    host:add(player)
    host.events["PartyState"].clients = {}

    dispatch(player)

    local pushes = party_state_pushes()
    assert.equals(1, #pushes)
    assert.equals(player, pushes[1].player)
    -- 未组队的玩家收到的是"无队伍"快照，而不是残留的上一次快照。
    assert.same({ state = "none", members = {} }, pushes[1].value)
  end)

  it("不在名册的请求者不发快照", function()
    boot()
    local player = LifeHost.player(4301)
    host:add(player)
    host.events["PartyState"].clients = {}

    dispatch(LifeHost.player(4399))

    assert.equals(0, #party_state_pushes())
  end)

  it("同 UserId 但不是名册里那个玩家对象时不发快照", function()
    boot()
    local player = LifeHost.player(4301)
    host:add(player)
    host.events["PartyState"].clients = {}

    dispatch(LifeHost.player(4301))

    assert.equals(0, #party_state_pushes())
  end)

  it("世界没起来时到达的状态请求静默返回，不抛错也不发快照", function()
    boot()
    local player = LifeHost.player(4301)
    host:add(player)
    host.events["PartyState"].clients = {}
    -- 世界句柄置空：复现"世界未起/已销毁"时迟到的状态请求，生产上没有其它入口能触达该防御分支。
    host.runtime.world = nil

    dispatch(player)

    assert.equals(0, #party_state_pushes())
  end)
end)
