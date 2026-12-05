-- 原生 Busted（#87 迁移自 tests/gameplay/blindbox_settle_test.lua 的 TestBlindboxSettle）。
--   1. 校验漏洞：payload 畸形（无 action/seq）、count 不是 1 或 10、同 seq 重复点击被接受；
--   2. 扣费顺序错：没等平台购买成功就抽（先发货后扣费）；购买取消/失败/超时却照发奖或动了保底计数；
--   3. 保底衔接错：Extra.lottery.pity 没进 draft（十连跨保底线不触发）、落账后 pity 写不回存档；
--   4. 满格落地错：无空格时抽中物消失（没走 Loot:SpawnItem）、或重放结果时重复落地；
--   5. 幂等错：同 seq 重试重复扣费/重复发奖；重进后 pity 丢失、State 握手不回包；
--   6. 生产守卫漏：Debug 关 + 商品未配置时仍放行（应明确 unavailable 不发付费权益）；
--   7. 并发错：购买 flow 在飞时第二抽被接受（应 busy）；flow 结算串到别的请求。
--   MgrPlatform（#123 持久操作协议），替换引擎边界（game / REUtil / DataStore / 时钟）；
-- 迁移说明：引擎边界夹具统一复用 tests/support/economy_world.lua（调用方各自实例化，
--   互不共享状态）；案例按旧 LuaUnit 实际执行序（方法名字典序）逐个 it 注册。
local GameCfg = require("common.rules.game_cfg")
local EconomyWorld = require("tests.support.economy_world")
local RandomGuard = require("tests.support.random_guard")

describe("盲盒服务端结算（ServerRuntime × MgrSave × MgrPlatform）", function()
  local world
  before_each(function()
    world = EconomyWorld.new()
  end)
  after_each(function()
    -- 但 MgrSave / MgrLoot 读全局 math.random()，故逐案例还原，杜绝泄漏到后续案例。
    RandomGuard.restore()
    if world then
      world:tear_down()
      world = nil
    end
  end)

  it("test_collection_unlock_without_catch_record", function()
    world.rolls = { 1000 }
    world:blindbox_draw(1, 1, "success")
    world:drain()
    assert.is_true(world.data.extra.compendium.unlocked["item7"])
    assert.same({}, world.data.extra.compendium.weights)
    assert.same({}, world.data.extra.compendium.catches or {})
    assert.same(0, world.data.extra.compendium.total or 0)
    world:reconnect()
    assert.is_true(world.players:get_data_inst(world.player).extra.compendium.unlocked["item7"])
  end)

  it("test_delivery_confirmation_rejected_then_reconnect_does_not_duplicate", function()
    while world.data:add_item("carp") do
    end
    world:persist_ready()
    local execute = world.save.execute
    world.save.execute = function(mgr, player, data, op, transform, done)
      if op.kind == "blindbox:delivery" then
        return false, "pending"
      end
      return execute(mgr, player, data, op, transform, done)
    end
    world.rolls = { 1000 }
    world:blindbox_draw(1, 1, "success")
    assert.same(1, #world:ground_items())
    assert.is_not_nil(next(world.data.extra.lottery.deliveries))
    world.save.execute = execute
    world:reconnect()
    world.data = world.players:get_data_inst(world.player)
    world:blindbox_state()
    world:pump()
    world:drain()
    assert.same(1, #world:ground_items())
    assert.is_nil(next(world.data.extra.lottery.deliveries))
  end)

  it("test_failed_ground_delivery_survives_reconnect", function()
    while world.data:add_item("carp") do
    end
    world:persist_ready()
    world.failDeliveries = true
    world.rolls = { 1000 }
    world:blindbox_draw(1, 1, "success")
    world:pump()
    world:drain()
    assert.is_true(world:last_result("BlindboxResult").deliveryPending)
    assert.same(0, #world:ground_items())
    world:reconnect()
    world.data = world.players:get_data_inst(world.player)
    world.failDeliveries = false
    world:blindbox_state()
    world:pump()
    world:pump()
    world:drain()
    assert.same(1, #world:ground_items())
    assert.is_nil(next(world.data.extra.lottery.deliveries))
    world:pump()
    world:drain()
    assert.same(1, #world:ground_items())
  end)

  it("test_full_inventory_lands_on_ground", function()
    -- 满格按区落地：道具栏+背包全满时抽中物落地（Loot:SpawnItem），回包带 landed 标记
    while world.data:add_item("carp") do
    end
    world:persist_ready()
    world.rolls = { 1000 }
    assert.is_true(world:blindbox_draw(1, 1, "success"))
    local result = world:last_result("BlindboxResult")
    assert.is_true(result.ok)
    assert.is_true(result.draws[1].landed)
    assert.same(1, result.grounded)
    assert.same(1, #world:ground_items())
    assert.same("item7", world:ground_items()[1].itemId)
    assert.same(1, world:ground_items()[1].mult)
    assert.same(1, world.data.extra.lottery.pity) -- 落地也算抽过，计数照常推进
  end)

  it("test_loot_delivery_key_remains_consumed_after_entity_disappears", function()
    local ServerRuntime = require("server.runtime.server_runtime")
    local SpokeClock = require("common.rules.spoke_clock")
    local clock = SpokeClock.new(1)
    local runtime = ServerRuntime.new({
      clock = clock, initial_now = 1,
      remote = { get_re = function() return { FireAllClients = function() end, FireClient = function() end, OnServerEvent = { Connect = function() return { Disconnect = function() end } end } } end, check_recd = function() return false end },
      create_unit = function() local u = { Destroyed = false } function u:Destroy() self.Destroyed = true end return u end,
      bait_spots = { RespawnSec = 15, Spots = {} },
    })
    runtime:start()
    local world = runtime:get_world()
    local first = world:place_delivery("paid:1", "fishPond", { kind = "item", itemId = "item7", count = 1, x = 1, y = 0, z = 1 })
    local again = world:place_delivery("paid:1", "fishPond", { kind = "item", itemId = "item7", count = 1, x = 9, y = 0, z = 9 })
    assert.same(first.Id, again.Id)
    assert.equals(1, #world:ground_snapshot().list)
    runtime:shutdown()
  end)

  it("test_malformed_payloads_rejected", function()
    -- 校验：畸形 payload / 非法 count / 非法 seq 一律拒绝，不建 flow、不回包
    assert.is_false(world:blindbox_action(nil))
    assert.is_false(world:blindbox_action({ action = "Peek", count = 1, seq = 1 }))
    assert.is_false(world:blindbox_action({ action = "Draw", count = 3, seq = 1 }))
    assert.is_false(world:blindbox_action({ action = "Draw", count = "10", seq = 1 }))
    assert.is_false(world:blindbox_action({ action = "Draw", count = 1 }))
    assert.is_false(world:blindbox_action({ action = "Draw", count = 1, seq = 0 }))
    assert.is_false(world:blindbox_action({ action = "Draw", count = 1, seq = 1.5 }))
    assert.is_false(world.platform:has_flow(world.player))
    assert.same({}, world:messages("BlindboxResult"))
  end)

  it("test_new_request_receives_original_pending_identity", function()
    world:blindbox_draw(1, 1)
    local key = next(world.data.extra.lottery.intents)
    world:blindbox_draw(1, 2)
    local result = world:last_result("BlindboxResult")
    assert.same(2, result.seq)
    assert.same(1, result.originalSeq)
    assert.same(key, result.requestId)
    world.rolls = { 1000 }
    world.platform:handle_test_action(world.player, { action = "ResolveFlow", outcome = "success" })
    world:drain()
    world:blindbox_action({ action = "Query", count = 1, seq = 1, requestId = key })
    assert.is_true(world:last_result("BlindboxResult").ok)
    assert.same(1, world:last_result("BlindboxResult").seq)
    assert.same(1, world.data:item_count("item7"))
  end)

  it("test_no_character_preserves_delivery_and_unlocks_without_record", function()
    while world.data:add_item("carp") do
    end
    world.data.extra.compendium.unlocked.item7 = true
    world.data.extra.compendium.weights.item7 = 12.34
    world:persist_ready()
    local character = world.player.Character
    world.player.Character = nil
    world.rolls = { 1000 }
    world:blindbox_draw(1, 1, "success")
    assert.same(0, #world:ground_items())
    assert.is_true(world:last_result("BlindboxResult").deliveryPending)
    assert.is_true(world.data.extra.compendium.unlocked.item7)
    assert.same(12.34, world.data.extra.compendium.weights.item7)
    world.player.Character = character
    world:pump()
    world:drain()
    assert.same(1, #world:ground_items())
    world:blindbox_action({ action = "Draw", count = 1, seq = 1 })
    world:drain()
    assert.same(1, #world:ground_items())
    assert.same(12.34, world.data.extra.compendium.weights.item7)
  end)

  it("test_old_epoch_does_not_block_current_delivery", function()
    local b = world.data.extra.lottery
    b.deliveries = {
      old = { epoch = "old-world", itemId = "item7" },
      current = { epoch = "test-world", itemId = "item7" },
    }
    world:persist_ready()
    world:reconnect()
    world:pump()
    world:drain()
    assert.same(1, #world:ground_items())
    assert.is_not_nil(world.data.extra.lottery.deliveries.old)
    assert.is_nil(world.data.extra.lottery.deliveries.current)
  end)

  it("test_paid_write_sync_rejection_keeps_recoverable_intent", function()
    world.rolls = { 1000 }
    world:blindbox_draw(1, 1)
    world:drain()
    local execute = world.save.execute
    world.save.execute = function(mgr, player, data, op, transform, done)
      if op.kind == "blindbox" then
        return false, "expired"
      end
      return execute(mgr, player, data, op, transform, done)
    end
    world.platform:handle_test_action(world.player, { action = "ResolveFlow", outcome = "success" })
    world:drain()
    assert.same("expired", world:last_result("BlindboxResult").reason)
    assert.is_true(world:last_result("BlindboxResult").deliveryPending)
    world.save.execute = execute
    world:reconnect()
    world.data = world.players:get_data_inst(world.player)
    world:blindbox_state()
    world:pump()
    world:drain()
    assert.same(1, world.data:item_count("item7"))
  end)

  it("test_payment_wait_does_not_reserve_sequence", function()
    -- 审查失败方式：支付等待期别的操作推进 sequence；execute 同步拒绝；落地失败/无角色；
    -- 落地成功确认写失败后重进；盲盒收集解锁不改钓取纪录。
    world.rolls = { 1000 }
    world:blindbox_draw(1, 1)
    world:drain()
    local op = assert(world.save:resolve_request(world.player, world.data, "other", 1))
    assert.is_true(world.save:execute(world.player, world.data, op, function(draft)
      draft:AddFishCoin(1)
      return { ok = true }
    end, function() end))
    world:drain()
    assert.is_true(world.platform:handle_test_action(world.player,
      { action = "ResolveFlow", outcome = "success" }))
    world:drain()
    world:pump()
    world:drain()
    assert.same(1, world.data:item_count("item7"))
    assert.is_true(world:last_result("BlindboxResult").ok)
  end)

  it("test_pity_survives_reconnect_and_state_sync", function()
    -- 重进：pity 从存档恢复，State 握手回包当前计数
    world.rolls = { 1000, 1000, 1000 }
    assert.is_true(world:blindbox_draw(1, 1, "success"))
    assert.is_true(world:blindbox_draw(1, 2, "success"))
    assert.is_true(world:blindbox_draw(1, 3, "success"))
    assert.same(3, world.data.extra.lottery.pity)
    world.events = {}
    world:reconnect() -- 离开后新对象读档
    world:drain()
    local restored = world.players:get_data_inst(world.player)
    assert.same(3, restored.extra.lottery.pity)
    world:blindbox_state()
    world:pump()
    local state = world:last_result("BlindboxResult")
    assert.is_true(state.ok)
    assert.same("State", state.action)
    assert.same(3, state.pity)
  end)

  it("test_production_build_rejects_unconfigured_goods", function()
    -- 生产守卫（#261）：Debug 关时真实通道仍关闭，占位通道也关掉才是「无可用支付通道」→
    -- 明确 unavailable，不建 flow 不发奖、不落抽奖意向。占位通道开着时的完整路径见
    -- tests/native/spec/15_blindbox_placeholder_settlement_test.lua。
    GameCfg.Debug = { Enabled = false }
    GameCfg.Platform.Placeholder.Enabled = false
    assert.is_true(world:blindbox_action({ action = "Draw", count = 1, seq = 1 }))
    world:drain()
    local result = world:last_result("BlindboxResult")
    assert.is_false(result.ok)
    assert.same("unavailable", result.reason)
    assert.same(0, world.data:item_count("item7"))
    assert.same(0, world.data.extra.lottery.pity)
    assert.is_false(world.platform:has_flow(world.player))
  end)

  it("test_production_build_uses_placeholder_channel_not_test_driver", function()
    -- 生产守卫（#261）：Debug 关 + 占位通道开 + 显式 AllowInPublish（#249 闸门）→
    -- 只有占位确认能结算；测试驱动器在生产碰不到占位 flow（不能伪造支付成功），确认前不发奖。
    GameCfg.Debug = { Enabled = false }
    GameCfg.Platform.Placeholder.Enabled = true
    GameCfg.Platform.Placeholder.AllowInPublish = true
    world.rolls = { 1000 }
    assert.is_true(world:blindbox_action({ action = "Draw", count = 1, seq = 1 }))
    world:drain()
    assert.is_false(world.platform:handle_test_action(world.player,
      { action = "ResolveFlow", outcome = "success" }))
    assert.same(0, world.data:item_count("item7"))
    assert.is_true(world.platform:has_flow(world.player))
    assert.is_true(world.platform:handle_action(world.player,
      { action = "PlaceholderOutcome", outcome = "success" }))
    world:drain()
    assert.same(1, world.data:item_count("item7"))
    assert.is_false(world.platform:has_flow(world.player))
  end)

  it("test_query_identity_cannot_create_purchase", function()
    world:blindbox_draw(1, 1)
    local key = next(world.data.extra.lottery.intents)
    local flows = world.platform.next_flow_id
    world:blindbox_action({ action = "Query", count = 1, seq = 1, requestId = key })
    assert.same(flows, world.platform.next_flow_id)
    world:blindbox_action({ action = "Query", count = 1, seq = 99, requestId = "expired" })
    assert.same("expired", world:last_result("BlindboxResult").reason)
    assert.same(flows, world.platform.next_flow_id)
  end)

  it("test_real_paid_write_failure_retains_fact_until_retry", function()
    world.rolls = { 1000 }
    world:blindbox_draw(1, 1)
    world.failWrites = true
    world.platform:handle_test_action(world.player, { action = "ResolveFlow", outcome = "success" })
    world:drain()
    assert.same(0, world.data:item_count("item7"))
    local key = next(world.data.extra.lottery.intents)
    assert.same("awaiting", world.data.extra.lottery.intents[key].state)
    world.failWrites = false
    world.save:drain(world.player.UserId)
    world:drain()
    world:pump()
    world:drain()
    assert.same(1, world.data:item_count("item7"))
    world:reconnect()
    assert.same(1, world.data:item_count("item7"))
  end)

  it("test_real_write_failure_prevents_payment_open", function()
    world.failWrites = true
    world:blindbox_draw(1, 1)
    assert.is_false(world.platform:has_flow(world.player))
    assert.same(0, world.data:item_count("item7"))
    world.failWrites = false
  end)

  it("test_second_draw_busy_while_payment_in_flight", function()
    -- 并发：购买 flow 在飞时第二抽 busy 拒绝；第一个 flow 不受影响正常结算
    world.rolls = { 1000 }
    assert.is_true(world:blindbox_action({ action = "Draw", count = 1, seq = 1 }))
    world:drain()
    assert.is_true(world.platform:has_flow(world.player))
    world.events = {}
    assert.is_true(world:blindbox_action({ action = "Draw", count = 1, seq = 2 }))
    local busy = world:last_result("BlindboxResult")
    assert.is_false(busy.ok)
    assert.same("busy", busy.reason)
    assert.is_true(world.platform:handle_test_action(world.player,
      { action = "ResolveFlow", outcome = "success" }))
    world:drain()
    assert.same(1, world.data:item_count("item7")) -- 只有第一抽发货
    assert.same(1, world.data.extra.lottery.pity)
  end)

  it("test_terminal_retention_and_safe_expiry", function()
    for seq = 1, 40 do
      world.rolls = { 1000 }
      world:blindbox_draw(1, seq, "cancel")
    end
    local n = 0
    for _ in pairs(world.data.extra.lottery.intents) do
      n = n + 1
    end
    assert.is_true(n <= 32)
    world:blindbox_draw(1, 1)
    assert.is_false(world.platform:has_flow(world.player))
    assert.same("expired", world:last_result("BlindboxResult").reason)
  end)

  it("test_unavailable_does_not_persist_intent", function()
    -- 真实通道与占位通道都不可用时，连抽奖意向都不落（不留单边状态）。
    GameCfg.Debug = { Enabled = false }
    GameCfg.Platform.Placeholder.Enabled = false
    world:blindbox_draw(1, 1)
    assert.is_nil(next(world.data.extra.lottery.intents or {}))
  end)

  it("test_unknown_payment_blocks_new_session_purchase", function()
    world:blindbox_draw(1, 1)
    world:reconnect()
    world:blindbox_state()
    world:pump()
    world:drain()
    world:blindbox_draw(1, 2)
    assert.is_false(world.platform:has_flow(world.player))
    assert.same("unknown", world:last_result("BlindboxResult").reason)
  end)

  it("test_unknown_previous_world_delivery_requires_reconciliation", function()
    while world.data:add_item("carp") do
    end
    world:persist_ready()
    world.failDeliveries = true
    world.rolls = { 1000 }
    world:blindbox_draw(1, 1, "success")
    for _, delivery in pairs(world.data.extra.lottery.deliveries) do
      delivery.epoch = "old-world"
    end
    world.failDeliveries = false
    world:pump()
    world:drain()
    assert.is_not_nil(next(world.data.extra.lottery.deliveries))
    assert.same(0, #world:ground_items())
  end)

  it("test_missing_epoch_delivery_is_skipped_and_logged", function()
    local b = world.data.extra.lottery
    b.deliveries = {
      legacy = { itemId = "item7" },
      current = { epoch = "test-world", itemId = "item7" },
    }
    world:persist_ready()
    local logs = {}
    local saved_print = _G.print
    _G.print = function(...)
      local parts = {}
      for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
      logs[#logs + 1] = table.concat(parts, "\t")
    end
    local ok, err = pcall(function()
      world:reconnect()
      world:pump()
      world:drain()
    end)
    _G.print = saved_print
    assert.is_true(ok, tostring(err))
    assert.same(1, #world:ground_items())
    assert.is_not_nil(world.data.extra.lottery.deliveries.legacy)
    assert.is_nil(world.data.extra.lottery.deliveries.current)
    local joined = table.concat(logs, "\n")
    assert.is_truthy(joined:find("[PlayerBlindbox]", 1, true))
    assert.is_truthy(joined:find("legacy", 1, true))
  end)
end)
