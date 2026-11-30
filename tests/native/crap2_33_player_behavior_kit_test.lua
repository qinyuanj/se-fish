-- 切片 33：server/gameplay/player_behavior_kit.lua 的意图推进样本拆成局部函数后的契约。
-- 四个玩家模块（盲盒 / 平台商店 / 渔夫 / 抽奖）共用这份样本，各自的 reply 频道与业务分支由各自模块的测试守着；
-- 这里只钉这个模块自己的契约：working 闸门、reason 透传、未被接受时释放锁并回失败包、
-- 帧活跃谓词（交付 / 等待 / 已付款）、会话令牌查找。全部行为在拆分前后必须一致。
local PlayerBehaviorKit = require("server.gameplay.player_behavior_kit")

local SPEC = { env_field = "kit_env", bag_key = "demo" }

-- 按真实装配造玩家树 + 环境：lifecycle / data / frame_active / save / tree 五个字段缺一不可。
local function fixture(opts)
  opts = opts or {}
  local calls = { frames = {}, synced = 0, done = {}, replied = {}, executed = {} }
  local save = {
    sessions = opts.sessions or { [42] = { token = "token-42" } },
    next_operation = function(_, _, kind)
      calls.kind = kind
      return opts.operation, opts.reason
    end,
    execute = function(_, _, _, operation, transform, finish)
      calls.executed[#calls.executed + 1] = operation
      calls.transform = transform
      if opts.accept == false then return false, opts.failure end
      finish(opts.ok ~= false, opts.result, operation)
      return true
    end,
  }
  local env = {
    lifecycle = { disposed = opts.disposed == true },
    data = opts.data or {},
    working = opts.working,
    player = { UserId = 42 },
    frame_active = {
      set = function(_, active) calls.frames[#calls.frames + 1] = active end,
    },
    save = save,
  }
  if opts.save_nil then env.save = nil end
  local tree = {
    player = env.player,
    data = env.data,
    sync_from_data = function(_, data)
      calls.synced = calls.synced + 1
      calls.synced_data = data
    end,
  }
  env.tree = tree
  tree[SPEC.env_field] = env
  local behavior = {
    reply = function(self, payload)
      calls.replied[#calls.replied + 1] = { self = self, payload = payload }
    end,
  }
  local methods, bag = PlayerBehaviorKit.methods(behavior, SPEC)
  return { tree = tree, env = env, behavior = behavior, methods = methods, bag = bag, calls = calls }
end

describe("共用行为表件：意图推进样本（切片 33 拆分后）", function()
  it("交出四个方法与取袋函数，取袋按 bag_key 补齐 intents / deliveries", function()
    local f = fixture()
    for _, name in ipairs({ "sync_frame_active", "sync_tree", "current_token", "write" }) do
      assert.same("function", type(f.methods[name]), name)
    end
    local data = { extra = { demo = { intents = { i1 = { state = "awaiting" } } } } }
    local value = f.bag(data)
    assert.is_not_nil(value.deliveries, "缺省的 deliveries 必须补成空表")
    assert.is_not_nil(value.intents.i1)
    assert.same(value, f.bag(data), "同一份存档必须拿到同一个袋")
  end)

  it("帧活跃：有交付、有等待或已付款意图才置真，已销毁不再订阅", function()
    local cases = {
      { data = { extra = { demo = { deliveries = { d1 = {} } } } }, expect = true },
      { data = { extra = { demo = { intents = { i1 = { state = "awaiting" } } } } }, expect = true },
      { data = { extra = { demo = { intents = { i1 = { state = "paid" } } } } }, expect = true },
      { data = { extra = { demo = { intents = { i1 = { state = "done" } } } } }, expect = false },
      { data = {}, expect = false },
    }
    for index, case in ipairs(cases) do
      local f = fixture({ data = case.data })
      f.methods.sync_frame_active(f.tree)
      assert.same({ case.expect }, f.calls.frames, "case " .. index)
    end
    local dead = fixture({ disposed = true })
    dead.methods.sync_frame_active(dead.tree)
    assert.same(0, #dead.calls.frames, "已销毁不再订阅帧推进")
  end)

  it("同步树：草稿交给 sync_from_data，已销毁不同步", function()
    local f = fixture()
    f.methods.sync_tree(f.tree)
    assert.same(1, f.calls.synced)
    assert.same(f.env.data, f.calls.synced_data)
    local dead = fixture({ disposed = true })
    dead.methods.sync_tree(dead.tree)
    assert.same(0, dead.calls.synced)
  end)

  it("会话令牌：按玩家 UserId 取，没有会话或没有存档时给 nil", function()
    local f = fixture()
    assert.same("token-42", f.methods.current_token(f.tree))
    local other = fixture({ sessions = { [7] = { token = "x" } } })
    assert.is_nil(other.methods.current_token(other.tree))
    local bare = fixture({ save_nil = true })
    assert.is_nil(bare.methods.current_token(bare.tree))
  end)

  it("写档闸门：已销毁或已有在写的单直接回 pending，不碰存档也不回包", function()
    for _, opts in ipairs({ { disposed = true }, { working = true } }) do
      local f = fixture(opts)
      local result = { f.methods.write(f.tree, "shop", nil, function() error("闸门内不该回 done", 0) end) }
      assert.same({ false, "pending" }, result)
      assert.same(0, #f.calls.executed)
      assert.same(0, #f.calls.replied)
    end
  end)

  it("写档：没有操作时回 next_operation 给的原因，缺省 pending", function()
    local busy = fixture({ reason = "busy" })
    assert.same({ false, "busy" }, { busy.methods.write(busy.tree, "shop", nil, function() end) })
    local quiet = fixture()
    assert.same({ false, "pending" }, { quiet.methods.write(quiet.tree, "shop", nil, function() end) })
    assert.same(0, #quiet.calls.executed)
  end)

  it("写档成功：释放锁、同步树、重算帧活跃并回 done", function()
    local operation = { id = "op-1" }
    local transform = function(data) return data end
    local f = fixture({ operation = operation, result = { ok = true } })
    local done_calls = {}
    local result = { f.methods.write(f.tree, "shop", transform, function(ok, done_result, op)
      done_calls[#done_calls + 1] = { ok = ok, result = done_result, op = op }
    end) }
    assert.same({ true }, result)
    assert.same("shop", f.calls.kind)
    assert.same({ operation }, f.calls.executed)
    assert.same(transform, f.calls.transform, "transform 必须原样交给存档层")
    assert.is_nil(f.env.working, "回调后必须释放 working 锁")
    assert.same(1, f.calls.synced)
    assert.same(1, #f.calls.frames)
    assert.same({ ok = true, result = { ok = true }, op = operation }, done_calls[1])
    assert.same(0, #f.calls.replied, "成功不回失败包")
  end)

  it("写档失败回调：不同步树，但仍重算帧活跃并回 done", function()
    local f = fixture({ operation = { id = "op-2" }, ok = false })
    local seen
    f.methods.write(f.tree, "shop", nil, function(ok) seen = ok end)
    assert.is_false(seen)
    assert.same(0, f.calls.synced, "写失败不同步树")
    assert.same(1, #f.calls.frames, "写失败仍要重算帧活跃")
    assert.is_nil(f.env.working)
  end)

  it("写档未被接受：释放锁并按各模块契约回一条 deliveryPending 失败包", function()
    local f = fixture({ operation = { id = "op-3" }, accept = false, failure = "denied" })
    local result = { f.methods.write(f.tree, "shop", nil, function() error("未被接受不该回 done", 0) end) }
    assert.same({ false, "denied" }, result)
    assert.is_nil(f.env.working, "未被接受必须释放锁")
    assert.same(1, #f.calls.replied)
    assert.same(f.tree, f.calls.replied[1].self)
    assert.same({ ok = false, reason = "denied", deliveryPending = true }, f.calls.replied[1].payload)
  end)
end)
