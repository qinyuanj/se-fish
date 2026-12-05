-- 条款 13-01 / 13-02 / 13-04 / 13-05 / 13-06 / 13-09 / 13-10 / 13-11
-- （docs/acceptance/13-compendium-achievements.md）：
-- 补齐 §13 图鉴 98 条基数与七区分页、收线上岸即解锁与单次入账、个人最大重量只增刷新、
-- 盲盒/信物不写入钓取重量纪录、交付哥斯拉头达成通关成就且不依赖全图鉴。
local GameCfg = require("common.rules.game_cfg")
local FishCatch = require("common.rules.fish_catch")
local InteractionPoints = require("server.host.interaction_points")
local EconomyWorld = require("tests.support.economy_world")
local RandomGuard = require("tests.support.random_guard")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar

describe("第 13 节 图鉴与成就补充验收", function()
  local world, saved_placeholder, saved_debug

  before_each(function()
    saved_placeholder = GameCfg.Platform.Placeholder.Enabled
    saved_debug = GameCfg.Debug and GameCfg.Debug.Enabled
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

  it("13-01：图鉴共 98 条独立记录，其中普通 42、极品 42、精英 7、首领 7", function()
    local counts = { normal = 0, rare = 0, elite = 0, boss = 0 }
    local total = 0
    for id, species in pairs(GameCfg.Fish) do
      assert.is_string(id)
      local tier = species.Tier
      assert.is_not_nil(counts[tier], "未知品级：" .. tostring(tier))
      counts[tier] = counts[tier] + 1
      total = total + 1
    end
    assert.same(98, total)
    assert.same(42, counts.normal)
    assert.same(42, counts.rare)
    assert.same(7, counts.elite)
    assert.same(7, counts.boss)
  end)

  it("13-02：图鉴按七个钓鱼区分页，且七区合计恰好覆盖全部 98 条鱼种", function()
    assert.same(7, #GameCfg.Zones)
    local by_zone = {}
    for _, zone in ipairs(GameCfg.Zones) do
      by_zone[zone.Id] = 0
    end
    local assigned = 0
    for _, species in pairs(GameCfg.Fish) do
      assert.is_not_nil(by_zone[species.ZoneId], "鱼种指向未知钓鱼区：" .. tostring(species.ZoneId))
      by_zone[species.ZoneId] = by_zone[species.ZoneId] + 1
      assigned = assigned + 1
    end
    assert.same(98, assigned)
    for _, zone in ipairs(GameCfg.Zones) do
      assert.same(14, by_zone[zone.Id], zone.Id .. " 应含 14 条鱼种（6 普通 + 6 极品 + 1 精英 + 1 首领）")
    end
  end)

  it("13-04：成功收线上岸即解锁该鱼种图鉴记录，不等待击杀", function()
    assert.is_nil(world.data.extra.compendium.unlocked.bass)
    assert.is_true(world:landing("bass", 1.0, 101))
    -- 未发送 Kill 事件，仅收线上岸即解锁图鉴
    assert.is_true(world.data.extra.compendium.unlocked.bass)
    world:request("CompendiumRequest", { seq = 1 })
    local snap = world:last_result("CompendiumState")
    assert.same("ready", snap.state)
    assert.is_true(snap.unlocked.bass)
  end)

  it("13-05：同一条鱼的多份掉落不在图鉴重复记为钓取，一次上岸只入账一次", function()
    -- 同一上岸序列号重复触发（或多份掉落入库）不重复增加 catches 与 total
    assert.is_true(world:landing("eel", 1.2, 202))
    world:landing("eel", 1.2, 202)
    world:landing("eel", 1.2, 202)
    -- 模拟该鱼击杀后的多份掉落入库，不影响图鉴钓取计数
    world.data:grant_item("item9", 2)
    local bag = world.data.extra.compendium
    assert.same(1, bag.total)
    assert.same(1, bag.catches.eel)
  end)

  it("13-06：每次上岸更新该鱼种的个人最大钓取重量，仅在超过旧值时刷新", function()
    local species = assert(GameCfg.Fish.bass)
    local w1 = FishCatch.weight(species, 1.0)
    local w2 = FishCatch.weight(species, 1.4)
    local w3 = FishCatch.weight(species, 0.9)
    assert.is_true(w3 < w1 and w1 < w2)

    assert.is_true(world:landing("bass", 1.0, 301))
    assert.same(w1, world.data.extra.compendium.weights.bass)
    assert.is_true(world:landing("bass", 1.4, 302))
    assert.same(w2, world.data.extra.compendium.weights.bass)
    assert.is_true(world:landing("bass", 0.9, 303))
    assert.same(w2, world.data.extra.compendium.weights.bass, "更轻的上岸记录不得回退个人最大重量")
  end)

  it("13-09：盲盒与信物兑换只解锁对应收集，不参与钓取重量纪录", function()
    GameCfg.Debug = { Enabled = true }
    GameCfg.Platform.Placeholder.Enabled = true
    -- 1. 盲盒抽取极品罗非鱼（roll 1000 -> item7）
    world.rolls = { 1000 }
    assert.is_true(world:blindbox_action({ action = "Draw", count = 1, seq = 1 }))
    assert.is_true(world.platform:handle_action(world.player, { action = "PlaceholderOutcome", outcome = "success" }))
    world:drain()
    assert.is_true(world.data:item_count("item7") >= 1)
    assert.is_nil(world.data.extra.compendium.weights.item7, "盲盒物品不得写入钓取重量纪录")
    assert.same(0, world.data.extra.compendium.total or 0, "盲盒抽取不得计入钓取上岸总数")

    -- 2. 物品发放/信物兑换不写入个人钓取重量纪录
    world.data:grant_item("item120", 1)
    assert.is_nil(world.data.extra.compendium.weights.item120)
    assert.same(0, world.data.extra.compendium.total or 0)
  end)

  local function move_near_fisherman(npc)
    local anchor_pos
    local positions = InteractionPoints.zone_snapshot and InteractionPoints.zone_snapshot.AnchorPositions or {}
    for _, name in ipairs(npc.AnchorNames) do
      if positions[name] then
        anchor_pos = positions[name]
        break
      end
    end
    assert.is_not_nil(anchor_pos, "缺少火山岛钓鱼佬锚点坐标")
    world.player.Character.Position = { x = anchor_pos.x, y = anchor_pos.y, z = anchor_pos.z }
  end

  it("13-10：交付哥斯拉头完成通关成就", function()
    -- 火山岛钓鱼佬锚点交换规则：item112（哥斯拉头）-> achievement.final
    local volcano_npc
    for _, npc in ipairs(GameCfg.Interact.Fishermen) do
      if npc.ZoneId == "volcanoIsland" then
        volcano_npc = npc
        break
      end
    end
    assert.is_not_nil(volcano_npc)
    assert.same("achievement.final", volcano_npc.Exchange.item112)

    -- 玩家持有未烤制哥斯拉头并靠近火山岛钓鱼佬，发起交互交付
    world.data:grant_item("item112", 1)
    local slot
    for i, entry in pairs(world.data.data.containers[ITEM_BAR]) do
      if entry and entry.itemId == "item112" then
        slot = i
        break
      end
    end
    assert.is_not_nil(slot)
    world.data.data.selected_slot = slot
    move_near_fisherman(volcano_npc)
    world:persist_ready()

    assert.is_true(world.runtime:dispatch_interact(world.player, { target = "fisherman", action = "Feed", seq = 1 }))
    world:drain()
    assert.is_true(world.data.extra.achievements.final, "交付哥斯拉头后应达成通关成就 final")
    assert.same(0, world.data:item_count("item112"), "交付后应消耗哥斯拉头")
  end)

  it("13-11：全图鉴是额外收集目标，不是通关条件（图鉴 0 条仍可交付哥斯拉头通关）", function()
    local volcano_npc
    for _, npc in ipairs(GameCfg.Interact.Fishermen) do
      if npc.ZoneId == "volcanoIsland" then
        volcano_npc = npc
        break
      end
    end
    assert.is_not_nil(volcano_npc)
    assert.same(0, world.data.extra.compendium.total or 0, "确认当前图鉴解锁为 0")

    world.data:grant_item("item112", 1)
    for i, entry in pairs(world.data.data.containers[ITEM_BAR]) do
      if entry and entry.itemId == "item112" then
        world.data.data.selected_slot = i
        break
      end
    end
    move_near_fisherman(volcano_npc)
    world:persist_ready()

    assert.is_true(world.runtime:dispatch_interact(world.player, { target = "fisherman", action = "Feed", seq = 1 }))
    world:drain()
    assert.is_true(world.data.extra.achievements.final, "未集齐 98 条图鉴也应允许交付哥斯拉头通关")
  end)
end)
