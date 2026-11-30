local GameCfg = require("common.game_cfg")
local EconomyWorld = require("tests.support.economy_world")

-- crap2 slice-20：平台商店把 pump / read_purchase_request / reply_purchase_blocked / open_purchase
-- 拆成局部函数后，这些分支必须保持原有可观察行为。用例只经公开入口（platform_action、
-- resolve_platform、存档袋 platformShop、pump）断言，不直接调用内部局部函数。
describe("平台商店请求分流与推进（crap2 slice-20）", function()
  local world
  before_each(function() world = EconomyWorld.new() end)
  after_each(function()
    if world then world:tear_down() end
    world = nil
  end)

  local function last() return world:last_result("PlatformResult") end
  local function shop() return world.data.extra.platformShop end
  local function count_keys(map)
    local total = 0
    for _ in pairs(map) do total = total + 1 end
    return total
  end

  it("Query 找不到 intent 时只回 expired，不写档", function()
    assert.same(0, count_keys(shop().intents))
    assert.is_true(world:platform_action({ action = "Query", goods = "adrenaline1", seq = 4, requestId = "missing" }))
    local reply = last()
    assert.is_false(reply.ok)
    assert.same("expired", reply.reason)
    assert.same(4, reply.seq)
    assert.same(0, count_keys(shop().intents))
    assert.same(0, count_keys(shop().deliveries))
  end)

  it("非购买动作与非法序号都按未处理返回 false", function()
    assert.is_false(world:platform_action({ action = "NoSuchAction", goods = "adrenaline1", seq = 1 }))
    assert.is_false(world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 0 }))
    assert.is_false(world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 1.5 }))
    assert.is_false(world:platform_action({ action = "Purchase", goods = "adrenaline1" }))
    assert.same(0, #world:messages("PlatformResult"))
  end)

  it("商品表没有的 goods 判 reject，仍按未处理返回 false", function()
    assert.is_false(world:platform_action({ action = "Purchase", goods = "no-such-goods", seq = 1 }))
    assert.same(0, #world:messages("PlatformResult"))
  end)

  it("平台关闭时购买只回 unavailable 与不可用文案", function()
    GameCfg.Debug.Enabled = false
    local accepted = world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 1 })
    GameCfg.Debug.Enabled = true
    assert.is_true(accepted)
    local reply = last()
    assert.is_false(reply.ok)
    assert.same("unavailable", reply.reason)
    assert.same(GameCfg.Platform.UnavailableText, reply.text)
    assert.same(0, count_keys(shop().intents))
  end)

  it("代币档位未开放时买金币只回错误，不落 intent 也不开流水线", function()
    assert.is_true(world:platform_action({ action = "BuyCoin", goods = "coinPouch", seq = 1 }))
    local reply = last()
    assert.is_false(reply.ok)
    assert.same("BuyCoin", reply.action)
    assert.same("unavailable", reply.reason)
    assert.same(GameCfg.Platform.UnavailableText, reply.text)
    assert.same(0, count_keys(shop().intents))
    assert.is_false(world.platform:has_flow(world.player))
  end)

  it("流水线未结清时第二次购买只回 busy，原 intent 保持不变", function()
    assert.is_true(world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 1 }))
    assert.is_true(world.platform:has_flow(world.player))
    world:clear_events()
    assert.is_true(world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 2 }))
    local reply = last()
    assert.is_false(reply.ok)
    assert.same("busy", reply.reason)
    assert.same(2, reply.seq)
    assert.same(1, count_keys(shop().intents))
  end)

  it("打开平台流水线失败时立刻回失败，并且能继续再下单", function()
    local original = world.platform.purchase
    world.platform.purchase = function() return false, "test-open-failed" end
    local accepted = world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 1 })
    world.platform.purchase = original
    assert.is_true(accepted)
    local reply = last()
    assert.is_false(reply.ok)
    assert.same("test-open-failed", reply.reason)
    assert.same("adrenaline1", reply.goods)
    assert.same(1, reply.seq)
    assert.is_false(world.platform:has_flow(world.player))
    world:clear_events()
    assert.is_true(world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 2 }))
    assert.is_true(world.platform:has_flow(world.player))
  end)

  it("缺 epoch 或 epoch 不匹配的待交付保持原样", function()
    shop().deliveries["legacy"] = { itemId = "adrenaline1", intent = "k" }
    shop().deliveries["stale"] = { itemId = "adrenaline1", epoch = "other-world", intent = "k" }
    world:pump()
    assert.same(2, count_keys(shop().deliveries))
    assert.same(0, #world:ground_items())
  end)

  it("待交付恢复后落地并下发收尾包", function()
    while world.data:AddItem("carp") do end
    world:persist_ready()
    world.failDeliveries = true
    assert.is_true(world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 1 }))
    world:clear_events()
    world:resolve_platform("success")
    assert.same(1, count_keys(shop().deliveries))
    local pending = last()
    assert.is_true(pending.ok)
    assert.is_true(pending.deliveryPending)
    world.failDeliveries = false
    world:pump()
    assert.same(0, count_keys(shop().deliveries))
    assert.same(1, #world:ground_items())
    local settled = last()
    assert.is_true(settled.ok)
    assert.is_nil(settled.deliveryPending)
  end)
end)
