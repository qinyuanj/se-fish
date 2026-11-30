local EconomyWorld = require("tests.support.economy_world")

-- crap2 slice-20：盲盒服务端把 pump / read_draw_request / open_purchase 拆成局部函数后，
-- 请求校验与待交付推进必须保持原有可观察行为。用例只经公开入口断言。
describe("盲盒请求校验与推进（crap2 slice-20）", function()
  local world
  before_each(function() world = EconomyWorld.new() end)
  after_each(function()
    if world then world:tear_down() end
    world = nil
  end)

  local function last() return world:last_result("BlindboxResult") end
  -- 盲盒与抽奖共用 extra.lottery 存档袋（bag_key = "lottery"）
  local function box() return world.data.extra.lottery end
  local function count_keys(map)
    local total = 0
    for _ in pairs(map) do total = total + 1 end
    return total
  end

  it("非法动作、非法次数、非法序号与非表载荷都按未处理返回 false", function()
    assert.is_false(world:blindbox_action({ action = "NoSuchAction", count = 1, seq = 1 }))
    assert.is_false(world:blindbox_action({ action = "Draw", count = 2, seq = 1 }))
    assert.is_false(world:blindbox_action({ action = "Draw", count = 1, seq = 0 }))
    assert.is_false(world:blindbox_action({ action = "Draw", count = 1, seq = 1.5 }))
    assert.is_false(world.blindboxDispatch(world.player, "not-a-table"))
    assert.same(0, #world:messages("BlindboxResult"))
    assert.same(0, count_keys(box().intents))
  end)

  it("Query 缺 requestId 时用会话令牌拼序号键回放原结果", function()
    world:script_axes(500, 500, 500)
    assert.is_true(world:blindbox_draw(1, 1, "success"))
    local first = last()
    assert.is_true(first.ok)
    assert.same(1, #first.draws)
    world:clear_events()
    assert.is_true(world:blindbox_action({ action = "Query", count = 1, seq = 1 }))
    local replay = last()
    assert.is_true(replay.ok)
    assert.same(first.draws[1].itemKey, replay.draws[1].itemKey)
    assert.same(1, count_keys(box().intents))
  end)

  it("打开平台流水线失败时立刻回失败，并且能继续再抽", function()
    world:script_axes(500, 500, 500)
    local original = world.platform.purchase
    world.platform.purchase = function() return false, "test-open-failed" end
    local accepted = world:blindbox_draw(1, 1)
    world.platform.purchase = original
    assert.is_true(accepted)
    local reply = last()
    assert.is_false(reply.ok)
    assert.same("test-open-failed", reply.reason)
    assert.same(1, reply.seq)
    assert.is_false(world.platform:has_flow(world.player))
    world:clear_events()
    assert.is_true(world:blindbox_draw(1, 2))
    assert.is_true(world.platform:has_flow(world.player))
  end)

  it("缺 epoch 或 epoch 不匹配的待交付保持原样", function()
    box().deliveries["legacy"] = { itemId = "carp", intent = "k" }
    box().deliveries["stale"] = { itemId = "carp", epoch = "other-world", intent = "k" }
    world:pump()
    assert.same(2, count_keys(box().deliveries))
    assert.same(0, #world:ground_items())
  end)

  it("待交付恢复后落地并清账", function()
    while world.data:AddItem("carp") do end
    world:persist_ready()
    world:script_axes(500, 500, 500)
    world.failDeliveries = true
    assert.is_true(world:blindbox_draw(1, 1))
    world:resolve_platform("success")
    local pending = last()
    assert.is_true(pending.ok)
    assert.is_true(pending.deliveryPending)
    assert.same(1, count_keys(box().deliveries))
    world.failDeliveries = false
    world:pump()
    assert.same(0, count_keys(box().deliveries))
    assert.same(1, #world:ground_items())
    local settled = last()
    assert.is_true(settled.ok)
    assert.is_false(settled.deliveryPending)
  end)
end)
