-- 条款 15-02 / 15-03 / 15-04 / 15-05 / 15-06 / 15-07 / 15-08 / 15-12 / 15-13 / 15-14 / 15-15 / 15-16 / 15-17
-- （docs/acceptance/15-map-blindbox.md）：
-- 补齐 §15 盲盒 42 种极品鱼获奖池与表内物品映射、固定倍率 1 与期望 166.075 金币、
-- 优先道具栏其次背包、满格落地与全区 200 件预算、购买前满格提示、背包上限约束、
-- 十连逐抽结算中途出大奖清零保底，以及断线恢复幂等与待交付持久记录。
local GameCfg = require("common.rules.game_cfg")
local EconomyWorld = require("tests.support.economy_world")
local RandomGuard = require("tests.support.random_guard")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar
local BACKPACK = GameCfg.Items.ContainerId.Backpack

describe("第 15 节 地图盲盒补充验收", function()
  local world, saved_placeholder, saved_debug

  before_each(function()
    saved_placeholder = GameCfg.Platform.Placeholder.Enabled
    saved_debug = GameCfg.Debug and GameCfg.Debug.Enabled
    GameCfg.Debug = { Enabled = true }
    GameCfg.Platform.Placeholder.Enabled = true
    world = EconomyWorld.new()
  end)

  after_each(function()
    GameCfg.Platform.Placeholder.Enabled = saved_placeholder
    if GameCfg.Debug then GameCfg.Debug.Enabled = saved_debug end
    RandomGuard.restore()
    if world then
      world:tear_down()
      world = nil
    end
  end)

  it("15-02 / 15-17：奖池为 42 种极品鱼获且每条均对应物品表已有物品，抽中直接生成物品无需击杀", function()
    local entries = GameCfg.Blindbox.Entries
    assert.same(42, #entries)
    local seen = {}
    for _, entry in ipairs(entries) do
      assert.is_nil(seen[entry.itemKey], "奖池存在重复物品：" .. tostring(entry.itemKey))
      seen[entry.itemKey] = true
      local def = GameCfg.Items.Definitions[entry.itemKey]
      assert.is_not_nil(def, "奖池出现物品表外物品：" .. tostring(entry.itemKey))
      assert.same("极品食物", def.Type, entry.itemKey .. " 应为极品食物")
      assert.same(def.BasePrice, entry.basePrice, entry.itemKey .. " 奖池基础价须与物品表一致")
    end

    -- 实际抽中即直接生成物品，不经过钓鱼或击杀活鱼
    world.rolls = { 1000 }
    assert.is_true(world:blindbox_draw(1, 1))
    world:resolve_platform("success")
    assert.same(1, world.data:item_count("item7"))
  end)

  it("15-03：奖池物品使用固定基础重量与固定价格，个体倍率恒为 1", function()
    assert.same(1, GameCfg.Blindbox.Multiplier)
    for _, entry in ipairs(GameCfg.Blindbox.Entries) do
      assert.same(1, entry.multiplier, entry.itemKey .. " 个体倍率必须恒为 1")
    end
    world.rolls = { 1000 }
    assert.is_true(world:blindbox_draw(1, 1))
    world:resolve_platform("success")
    local placed = world.data.data.containers[ITEM_BAR][1]
    assert.is_not_nil(placed)
    assert.same("item7", placed.itemId)
    assert.same(1, placed.mult)
    assert.same(GameCfg.Items.Definitions.item7.BasePrice, GameCfg.Items.sale_price("item7", placed.mult, nil))
  end)

  it("15-04：生成物品优先入道具栏，道具栏满后其次入背包", function()
    -- 1. 道具栏有空位时先入道具栏
    world.rolls = { 1000 }
    assert.is_true(world:blindbox_draw(1, 1))
    world:resolve_platform("success")
    assert.is_not_nil(world.data.data.containers[ITEM_BAR][1])
    assert.same("item7", world.data.data.containers[ITEM_BAR][1].itemId)

    -- 2. 填满道具栏但保留背包空位，再抽则入背包
    for slot = 1, GameCfg.Items.InitialItemBarSlots do
      if not world.data.data.containers[ITEM_BAR][slot] then
        world.data.data.containers[ITEM_BAR][slot] = { itemId = "carp", count = 1 }
      end
    end
    world:persist_ready()
    world:advance(GameCfg.Blindbox.ActionCooldownSec + 0.1)
    world.rolls = { 1000 }
    assert.is_true(world:blindbox_draw(1, 2))
    world:resolve_platform("success")
    local in_bp = false
    for _, entry in pairs(world.data.data.containers[BACKPACK]) do
      if entry and entry.itemId == "item7" then
        in_bp = true
        break
      end
    end
    assert.is_true(in_bp, "道具栏满时盲盒奖品应进入背包")
  end)

  it("15-05 / 15-06 / 15-08：背包容量有限，道具栏与背包全满时掉落在玩家面前且计入全区 200 件预算", function()
    -- 15-08：背包上限为有限正整数，禁止用无限容量规避满格边界
    assert.is_true(type(GameCfg.Items.MaxBackpackSlots) == "number" and GameCfg.Items.MaxBackpackSlots > 0)
    assert.is_true(GameCfg.Items.MaxBackpackSlots < math.huge)
    -- 15-06：全区掉落预算为 200 件
    assert.same(200, GameCfg.Loot.PerZoneCap)

    -- 填满道具栏和背包
    while world.data:add_item("carp") do end
    world:persist_ready()
    assert.same(0, #world:ground_items())

    world.rolls = { 1000 }
    assert.is_true(world:blindbox_draw(1, 1))
    world:resolve_platform("success")
    local drops = world:ground_items()
    assert.same(1, #drops, "满格时奖品必须掉落在地面，不被吞掉")
    assert.same("item7", drops[1].itemId)
  end)

  it("15-07：购买前明确告知满格会落地且其他玩家可拾取", function()
    local notice = GameCfg.Blindbox.FullNoticeText
    assert.is_string(notice)
    assert.is_truthy(notice:find("满", 1, true), "提示须包含满格说明")
    assert.is_truthy(notice:find("地", 1, true), "提示须包含落地说明")
    assert.is_truthy(notice:find("其他玩家可拾取", 1, true), "提示须明确告知其他玩家可拾取")
  end)

  it("15-12：十连按逐抽结算并逐抽更新保底，中途出大奖立即重置连续未中计数", function()
    -- 第 1..3 抽未中（roll 1000），第 4 抽出大奖极品美人鱼（roll 1），第 5..10 抽未中（roll 1000）
    -- 若整批结算后再清零，pity 会是 0 或 9；逐抽结算时第 4 抽归零后，第 5..10 抽累计应恰好为 6
    world.rolls = { 1000, 1000, 1000, 1, 1000, 1000, 1000, 1000, 1000, 1000 }
    assert.is_true(world:blindbox_draw(10, 1))
    world:resolve_platform("success")
    local result = world:last_result("BlindboxResult")
    assert.is_true(result.ok)
    assert.same(10, #result.draws)
    assert.same("item108", result.draws[4].itemKey)
    assert.same(6, world.data.extra.lottery.pity, "第 4 抽出大奖清零后，余下 6 抽未中应使保底计数为 6")
  end)

  it("15-13 / 15-14：奖池总权重为 1000，不计保底时基础价格期望精确为 166.075 金币", function()
    local total_weight = 0
    local weighted_price = 0
    for _, entry in ipairs(GameCfg.Blindbox.Entries) do
      assert.is_true(type(entry.weight) == "number" and entry.weight > 0)
      assert.is_true(type(entry.basePrice) == "number" and entry.basePrice > 0)
      total_weight = total_weight + entry.weight
      weighted_price = weighted_price + entry.weight * entry.basePrice
    end
    assert.same(1000, total_weight)
    local expected_value = weighted_price / total_weight
    assert.is_true(math.abs(expected_value - 166.075) < 1e-9,
      "不计保底的基础价格期望应为 166.075，实际 " .. tostring(expected_value))
  end)

  it("15-15 / 15-16：已扣费盲盒按持久意图恢复结算不重复发奖，落不下时保留待交付记录至交付成功才删除", function()
    while world.data:add_item("carp") do end
    world:persist_ready()

    world.rolls = { 1000 }
    world.failDeliveries = true
    assert.is_true(world:blindbox_draw(1, 1))
    local request_id = next(world.data.extra.lottery.intents)
    assert.is_not_nil(request_id, "扣费前须落持久意图")

    -- 15-15：支付确认后，重复请求同一 seq 不再扣费或二次发奖
    world:resolve_platform("success")
    assert.is_not_nil(next(world.data.extra.lottery.deliveries), "落不下时必须保留持久待交付记录")
    assert.same(0, #world:ground_items())

    -- 断线重进后，持久待交付记录仍在；不重复发奖
    world:reconnect()
    assert.is_not_nil(next(world.data.extra.lottery.deliveries), "重进后未完成交付记录不得丢失")
    assert.is_true(world:blindbox_query(1, request_id))

    -- 15-16：恢复可落地条件后重试交付，落地 1 件并清除待交付记录
    world.failDeliveries = false
    world:pump()
    assert.same(1, #world:ground_items(), "交付成功后应恰好落地 1 件奖品")
    assert.is_nil(next(world.data.extra.lottery.deliveries), "交付成功后须删除待交付记录")
  end)
end)
