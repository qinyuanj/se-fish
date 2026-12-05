-- 条款 7 经济与钓场商店（A/B 级补齐）：docs/acceptance/07-economy-and-shop.md
local GameCfg = require("common.rules.game_cfg")
local Host = require("tests.support.shop_feed_host")
local EconomyWorld = require("tests.support.economy_world")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local ShopView = require("client.views.shop")
local Eui = require("tests.support.eui_double")

local function find_goods(number)
  for _, row in ipairs(GameCfg.Shop.Goods) do
    if row.Number == number then return row end
  end
  error("未知商品编号 " .. tostring(number))
end

local function find_goods_at_level(level, predicate)
  for _, row in ipairs(GameCfg.Shop.Goods) do
    if row.MinStandLevel == level and (not predicate or predicate(row)) then
      return row
    end
  end
  return nil
end

local function mount_shop_ui(store, options)
  options = options or {}
  local root = Eui.node({ Name = "UIRoot" })
  local view = RootView.mount(root, store, {
    modals = { shop = ShopView.modal_spec() },
    hud = options.presentation and { ShopView.presentation_spec() } or nil,
    services = {
      next_seq = options.next_seq,
      send_shop = options.send_shop,
      open_modal = options.open_modal,
      close_modal = options.close_modal,
      open_platform_shop = options.open_platform_shop,
      notify = options.notify,
    },
    create_node = function(kind, props)
      return Eui.node({
        Kind = kind,
        Name = props and props.Name,
        Parent = props and props.Parent,
        Visible = props and props.Visible ~= false,
        Text = props and (props.Text or props.ButtonText) or "",
        TouchEnabled = kind == "EUIButton",
      })
    end,
  })
  return root, view
end

describe("条款 7 货币边界、回收与商品表规则", function()
  it("7-01 / 7-02 / 7-23 金币来源为喂食与抽奖，消耗去向为商店、升级与返程摆渡，且共用同一份账本", function()
    local host = Host.start()
    local ok1, err1 = pcall(function()
      local fisherman_anchor = GameCfg.Interact.Fishermen[1].AnchorNames[1]
      local p, data = host:join(7010, fisherman_anchor, function(d)
        assert.is_true(d:add_item("bass", 1.0))
        d:select_slot(1)
      end)
      -- 1. 喂食鱼获获得金币
      local feed_reply = host:act(p, "InteractAction", { target = "fisherman", action = "Feed" })
      assert.is_true(feed_reply.ok, tostring(feed_reply.reason))
      assert.is_true(feed_reply.coins > 0)
      assert.equals(feed_reply.coinAfter, data.data.coin)

      -- 2. 移动到钓场商店购买普通商品 + 升级，均从同一账本扣减
      local stand = GameCfg.Shop.Stands[1]
      p.Character.Position = { x = host.anchors[stand.AnchorName].Position.x, y = 0, z = host.anchors[stand.AnchorName].Position.z }
      assert.is_true(data:add_coin(1000, nil, "test_seed"))
      local after_seed = data.data.coin

      local bait_row = find_goods(13)
      local buy_reply = host:act(p, "ShopAction", { action = "Buy", number = bait_row.Number })
      assert.is_true(buy_reply.ok, tostring(buy_reply.reason))
      assert.equals(after_seed, buy_reply.coinBefore)
      assert.equals(after_seed - bait_row.Price, buy_reply.coinAfter)
      assert.equals(buy_reply.coinAfter, data.data.coin)

      local upg_reply = host:act(p, "ShopAction", { action = "UpgradeStorage" })
      assert.is_true(upg_reply.ok, tostring(upg_reply.reason))
      assert.equals(buy_reply.coinAfter, upg_reply.coinBefore)
      assert.equals(upg_reply.coinAfter, data.data.coin)

      -- 3. 返程摆渡扣费同样作用于同一金币账本
      local route = GameCfg.Ferry.Routes[1]
      local return_fee = route.Return and route.Return.Cost or route.Return and route.Return.Price or 10
      assert.is_true(return_fee > 0)
      local before_ferry = data.data.coin
      assert.is_true(data:spend_coin(return_fee, nil, "ferry:return"))
      assert.equals(before_ferry - return_fee, data.data.coin)
    end)
    host:shutdown()
    if not ok1 then error(err1, 0) end

    -- 4. 抽奖机两同中奖产出金币
    local world = EconomyWorld.new()
    local ok2, err2 = pcall(function()
      world:give_premium("item7", 1.0)
      world:persist_ready()
      local before = world.data.data.coin
      world.rolls = { 1, 1, 25 } -- 两同：直接产出金币
      assert.is_true(world:lottery_draw(1, 1))
      local reply = world:last_result("LotteryResult")
      assert.is_true(reply.ok, tostring(reply.reason))
      assert.is_true(reply.coinAfter > before, "抽奖两同必须直接产出金币")
      assert.equals(reply.coinAfter, world.data.data.coin)
    end)
    world:tear_down()
    if not ok2 then error(err2, 0) end
  end)

  it("7-03 / 7-04 盲盒不消耗金币；金豆与金币互不通用", function()
    assert.equals("金豆", GameCfg.Blindbox.Currency)
    assert.equals("金豆", GameCfg.Platform.BeanCurrency)

    local world = EconomyWorld.new()
    local ok, err = pcall(function()
      GameCfg.Debug = { Enabled = true }
      GameCfg.Platform.Placeholder.Enabled = true
      assert.is_true(world.data:add_coin(500, nil, "test"))
      local coin_before = world.data.data.coin

      -- 占位金豆购买肾上腺素不扣金币
      assert.is_true(world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 1 }))
      world:resolve_platform("success")
      assert.equals(coin_before, world.data.data.coin, "金豆购买不得扣减金币")

      -- 盲盒走金豆通道，不消耗金币
      world.rolls = { 1, 1, 1 }
      assert.is_true(world:blindbox_action({ action = "Draw", count = 1, seq = 1 }))
      world:resolve_platform("success")
      assert.equals(coin_before, world.data.data.coin, "盲盒不得消耗金币")
    end)
    world:tear_down()
    if not ok then error(err, 0) end
  end)

  it("7-05 / 7-06 钓场商店只卖不买；鱼获、多余鱼竿与武器只能经钓鱼佬喂食回收", function()
    local host = Host.start()
    local ok, err = pcall(function()
      local stand = GameCfg.Shop.Stands[1]
      local p, data = host:join(7050, stand.AnchorName, function(d)
        assert.is_true(d:add_item("bass", 1.0))
        d:select_slot(1)
      end)
      local coin_before = data.data.coin
      -- 钓场商店拒绝卖出类动作
      for _, bad_action in ipairs({ "Sell", "Feed", "SellAllFish" }) do
        local reply = host:act(p, "ShopAction", { action = bad_action })
        assert.is_nil(reply, "钓场商店不得受理 " .. bad_action)
      end
      assert.equals(coin_before, data.data.coin)
      assert.equals(1, data:item_count("bass"))

      -- 走到钓鱼佬处：依次回收鱼获、多余鱼竿与武器
      local f_anchor = GameCfg.Interact.Fishermen[1].AnchorNames[1]
      p.Character.Position = { x = host.anchors[f_anchor].Position.x, y = 0, z = host.anchors[f_anchor].Position.z }

      local fish_feed = host:act(p, "InteractAction", { target = "fisherman", action = "Feed" })
      assert.is_true(fish_feed.ok, tostring(fish_feed.reason))
      assert.is_true(fish_feed.coins > 0)
      assert.equals(0, data:item_count("bass"))

      -- 放入 2 根同款鱼竿（第 1 根保留、多余鱼竿可回收）
      local rod_row = find_goods_at_level(1, function(g) return g.Page == "钓具" and GameCfg.Items.Definitions[g.ItemId] and GameCfg.Items.Definitions[g.ItemId].Type == "鱼竿" end)
      assert.is_not_nil(rod_row)
      assert.is_true(data:add_item(rod_row.ItemId))
      assert.is_true(data:add_item(rod_row.ItemId))
      data:select_slot(1)
      local rod_feed = host:act(p, "InteractAction", { target = "fisherman", action = "Feed" })
      assert.is_true(rod_feed.ok, tostring(rod_feed.reason))
      assert.is_true(rod_feed.coins > 0)

      -- 放入武器并经钓鱼佬喂食回收
      local weapon_row = find_goods_at_level(1, function(g) return g.Page == "武器" and g.ItemId ~= nil end)
      assert.is_not_nil(weapon_row)
      assert.is_true(data:add_item(weapon_row.ItemId))
      local weapon_slot
      for idx, entry in pairs(data.data.containers[GameCfg.Items.ContainerId.ItemBar]) do
        if entry and entry.itemId == weapon_row.ItemId then weapon_slot = idx; break end
      end
      assert.is_not_nil(weapon_slot)
      data:select_slot(weapon_slot)
      local weapon_feed = host:act(p, "InteractAction", { target = "fisherman", action = "Feed" })
      assert.is_true(weapon_feed.ok, tostring(weapon_feed.reason))
      assert.is_true(weapon_feed.coins > 0)
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("7-07 / 7-08 每个钓鱼区各有商店老板与等级；高等级商店向下兼容售卖所有低等级商品", function()
    assert.equals(#GameCfg.Zones, #GameCfg.Shop.Stands)
    local seen_anchors = {}
    for level, stand in ipairs(GameCfg.Shop.Stands) do
      assert.equals(level, stand.Level)
      assert.is_nil(seen_anchors[stand.AnchorName])
      seen_anchors[stand.AnchorName] = true
    end

    -- 向下兼容：每个等级列出的商品全满足 MinStandLevel <= level，且覆盖所有 <= level 的该页商品
    for level = 1, #GameCfg.Shop.Stands do
      for _, page in ipairs({ "钓具", "武器", "升级" }) do
        local listed = GameCfg.Shop.list_for_page(level, page)
        local expected = 0
        for _, g in ipairs(GameCfg.Shop.Goods) do
          if g.Page == page and g.MinStandLevel <= level then expected = expected + 1 end
        end
        assert.equals(expected, #listed)
        for _, g in ipairs(listed) do
          assert.is_true(g.MinStandLevel <= level)
        end
      end
    end

    -- 实测：1 级摊位买 2 级商品被拒，走到 2 级摊位可买且同样能买 1 级商品
    local lv2_goods = find_goods_at_level(2, function(g) return not g.Upgrade and g.ItemId ~= nil end)
    local lv1_goods = find_goods_at_level(1, function(g) return not g.Upgrade and g.ItemId ~= nil end)
    assert.is_not_nil(lv2_goods)
    assert.is_not_nil(lv1_goods)

    local host = Host.start()
    local ok, err = pcall(function()
      local p = host:join(7070, GameCfg.Shop.Stands[1].AnchorName, function(d)
        assert.is_true(d:add_coin(5000, nil, "test"))
      end)
      local denied = host:act(p, "ShopAction", { action = "Buy", number = lv2_goods.Number })
      assert.is_false(denied.ok)
      assert.equals("item", denied.reason)

      local stand2 = GameCfg.Shop.Stands[2]
      p.Character.Position = { x = host.anchors[stand2.AnchorName].Position.x, y = 0, z = host.anchors[stand2.AnchorName].Position.z }
      assert.is_true(host:act(p, "ShopAction", { action = "Buy", number = lv2_goods.Number }).ok)
      assert.is_true(host:act(p, "ShopAction", { action = "Buy", number = lv1_goods.Number }).ok)
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("7-09 / 7-10 四分页结构与去 27 后共 50 条商品表完整字段校验", function()
    assert.same({ "钓具", "武器", "升级", "金币" }, GameCfg.Shop.Pages)
    assert.equals(50, #GameCfg.Shop.Goods)

    local valid_pages = { ["钓具"] = true, ["武器"] = true, ["升级"] = true }
    local seen_numbers = {}
    for _, row in ipairs(GameCfg.Shop.Goods) do
      assert.is_not_equal(27, row.Number, "已作废的编号 27 不得出现在商品表中")
      assert.is_true(type(row.Number) == "number" and row.Number == math.floor(row.Number) and row.Number >= 1)
      assert.is_nil(seen_numbers[row.Number], "商品编号重复：" .. tostring(row.Number))
      seen_numbers[row.Number] = true
      assert.is_true(type(row.MinStandLevel) == "number" and row.MinStandLevel >= 1 and row.MinStandLevel <= #GameCfg.Shop.Stands)
      assert.is_true(valid_pages[row.Page] == true, "非法分页：" .. tostring(row.Page))
      assert.is_true(type(row.Price) == "number" and row.Price > 0)
      assert.is_true(type(row.PurchaseLimit) == "number" and row.PurchaseLimit >= 0)
    end
  end)

  it("7-12 首领饵不列入商店售卖，只能通过信物兑换获得", function()
    local boss_baits = {}
    local sample_exchange = nil
    for _, npc in ipairs(GameCfg.Interact.Fishermen) do
      for token_id, product in pairs(npc.Exchange or {}) do
        if type(product) == "string" then
          boss_baits[product] = true
          if not sample_exchange then
            sample_exchange = { anchor = npc.AnchorNames[1], token_id = token_id, bait_id = product }
          end
        end
      end
    end
    assert.is_not_nil(sample_exchange, "配置中应存在信物兑换首领饵条目")

    for _, row in ipairs(GameCfg.Shop.Goods) do
      if row.ItemId then
        assert.is_nil(boss_baits[row.ItemId], "首领饵不得在钓场商店售卖：" .. tostring(row.ItemId))
      end
    end

    local host = Host.start()
    local ok, err = pcall(function()
      local p, data = host:join(7120, sample_exchange.anchor, function(d)
        assert.is_true(d:add_item(sample_exchange.token_id))
        d:select_slot(1)
      end)
      local reply = host:act(p, "InteractAction", { target = "fisherman", action = "Feed" })
      assert.is_true(reply.ok, tostring(reply.reason))
      assert.same({ from = sample_exchange.token_id, to = sample_exchange.bait_id }, reply.exchange)
      assert.equals(0, data:item_count(sample_exchange.token_id))
      assert.equals(1, data:item_count(sample_exchange.bait_id))
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("7-13 / 7-14 当地新解锁商品置顶显示，且多次打开商店排序保持稳定", function()
    for level = 2, #GameCfg.Shop.Stands do
      for _, page in ipairs({ "钓具", "武器", "升级" }) do
        local first = GameCfg.Shop.list_for_page(level, page)
        local seen_old = false
        for _, g in ipairs(first) do
          if g.MinStandLevel == level then
            assert.is_false(seen_old, "新品必须置顶于旧品之前：level=" .. level .. " page=" .. page)
          else
            seen_old = true
          end
        end
        -- 多次查询保持完全一致的稳定排序
        for _ = 1, 3 do
          local again = GameCfg.Shop.list_for_page(level, page)
          assert.equals(#first, #again)
          for idx, g in ipairs(first) do
            assert.equals(g.Number, again[idx].Number)
          end
        end
      end
    end
  end)
end)

describe("条款 7 幂等结算、升级持久与客户端商店交互", function()
  local old_v3, old_v2

  before_each(function()
    old_v3 = rawget(_G, "Vector3")
    old_v2 = rawget(_G, "Vector2")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
  end)

  after_each(function()
    _G.Vector3 = old_v3
    _G.Vector2 = old_v2
  end)

  it("7-18 购买请求重复提交（同 seq 重复点击与断线重连后 operation 重放）只结算一次，不重复扣费", function()
    local host = Host.start()
    local ok, err = pcall(function()
      local row = find_goods(13)
      local p, data = host:join(7180, GameCfg.Shop.Stands[1].AnchorName, function(d)
        assert.is_true(d:add_coin(1000, nil, "test"))
      end)

      -- 1. 重复点击同 seq：只结算一次
      local first = host:send(p, "ShopAction", { action = "Buy", number = row.Number, seq = 1 })
      assert.is_true(first.ok, tostring(first.reason))
      assert.equals(1000 - row.Price, data.data.coin)
      local item_after_first = first.itemAfter

      local dup_click = host:send(p, "ShopAction", { action = "Buy", number = row.Number, seq = 1 })
      assert.is_true(dup_click == nil or (dup_click.ok == true and dup_click.coinAfter == 1000 - row.Price),
        "重复 seq 只许幂等回放或忽略，不得再次扣费")
      assert.equals(1000 - row.Price, data.data.coin)
      assert.equals(item_after_first, data.data.Bait[row.ItemId] or data:item_count(row.ItemId))

      -- 2. 断线重连后用同一 operation 重放：回放原结果，不重复扣费与发奖
      local op = first.operation
      assert.is_not_nil(op)
      host:leave(p)
      local data2 = host:rejoin(p)
      assert.equals(1000 - row.Price, data2.data.coin)
      local replayed = host:send(p, "ShopAction", { action = "Buy", number = row.Number, operation = op })
      assert.is_table(replayed)
      assert.is_true(replayed.ok)
      assert.equals(1000 - row.Price, data2.data.coin, "重连重放不得二次扣费")
      assert.equals(item_after_first, data2.data.Bait[row.ItemId] or data2:item_count(row.ItemId))
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("7-19 每人上限为 1 的升级重复购买被拒绝，且不扣金币、不重复加成", function()
    local host = Host.start()
    local ok, err = pcall(function()
      local upg = find_goods(51)
      assert.equals(1, upg.PurchaseLimit)
      assert.is_table(upg.Upgrade)
      local p, data = host:join(7190, GameCfg.Shop.Stands[1].AnchorName, function(d)
        assert.is_true(d:add_coin(2000, nil, "test"))
      end)

      local first = host:act(p, "ShopAction", { action = "Buy", number = upg.Number })
      assert.is_true(first.ok, tostring(first.reason))
      local coin_after = data.data.coin
      local level_after = data:shop_upgrade_level(upg.Upgrade.kind)
      assert.equals(upg.Upgrade.level, level_after)

      local second = host:act(p, "ShopAction", { action = "Buy", number = upg.Number })
      assert.is_false(second.ok)
      assert.equals("limit", second.reason)
      assert.equals(coin_after, data.data.coin, "重复购买升级不得扣金币")
      assert.equals(level_after, data:shop_upgrade_level(upg.Upgrade.kind), "重复购买升级不得重复加成")
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("7-20 购买背包升级后道具栏 +1、背包格 +5，并在当前界面立即生效无需重进", function()
    local host = Host.start()
    local ok, err = pcall(function()
      local p, data = host:join(7200, GameCfg.Shop.Stands[1].AnchorName, function(d)
        assert.is_true(d:add_coin(2000, nil, "test"))
      end)
      local bar_before, bp_before = data:item_bar_capacity(), data:backpack_capacity()
      local level_before = data.data.upgrade_level or 0

      local reply = host:act(p, "ShopAction", { action = "UpgradeStorage" })
      assert.is_true(reply.ok, tostring(reply.reason))

      -- 立即推新快照，无需重进
      local snap_after = host.snapshots[p.UserId]
      assert.is_table(snap_after)
      assert.equals(level_before + 1, snap_after.upgrade_level)
      assert.equals(bar_before + 1, snap_after.slotCount)
      assert.equals(bp_before + GameCfg.Items.BackpackSlotsPerUpgrade, snap_after.backpackCount)
      assert.equals(5, GameCfg.Items.BackpackSlotsPerUpgrade)
      assert.equals(bar_before + 1, data:item_bar_capacity())
      assert.equals(bp_before + 5, data:backpack_capacity())
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("7-21 商店等级与已购升级随存档保存，重连后可见商品集合与限购状态不变", function()
    local host = Host.start()
    local ok, err = pcall(function()
      local upg = find_goods(51)
      local p = host:join(7210, GameCfg.Shop.Stands[1].AnchorName, function(d)
        assert.is_true(d:add_coin(3000, nil, "test"))
      end)
      assert.is_true(host:act(p, "ShopAction", { action = "Buy", number = upg.Number }).ok)
      assert.is_true(host:act(p, "ShopAction", { action = "UpgradeStorage" }).ok)
      local list_before = GameCfg.Shop.list_for_page(GameCfg.Shop.Stands[1].Level, "升级")

      host:leave(p)
      local data2 = host:rejoin(p)
      assert.equals(1, data2:purchase_count(upg.Number))
      assert.equals(1, data2.data.upgrade_level)
      assert.equals(upg.Upgrade.level, data2:shop_upgrade_level(upg.Upgrade.kind))

      local again = host:act(p, "ShopAction", { action = "Buy", number = upg.Number })
      assert.is_false(again.ok)
      assert.equals("limit", again.reason)

      local list_after = GameCfg.Shop.list_for_page(GameCfg.Shop.Stands[1].Level, "升级")
      assert.equals(#list_before, #list_after)
      for i, row in ipairs(list_before) do
        assert.equals(row.Number, list_after[i].Number)
      end
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("7-22 金币余额以服务端为准，结算后客户端显示的余额与服务端一致", function()
    local host = Host.start()
    local ok, err = pcall(function()
      local row = find_goods(13)
      local p, data = host:join(7220, GameCfg.Shop.Stands[1].AnchorName, function(d)
        assert.is_true(d:add_coin(1000, nil, "test"))
      end)

      local store, writer = ClientStore.new({ initial_now = 1000 })
      -- 客户端初始为过期/错误本地值
      writer:ingest_event("ItemBarState", { coin = 9999, slots = {}, backpack = {}, slotCount = 5, backpackCount = 20 })
      assert.equals(9999, store.coin:now())

      local root = mount_shop_ui(store, {
        close_modal = function(id) writer:close_modal(id) end,
      })
      writer:open_modal("shop", { stand = GameCfg.Shop.Stands[1], bubbleKey = "shop:Z1_Shop" })

      -- 服务端真实扣费并下发最新 ItemBarState 快照
      local reply = host:act(p, "ShopAction", { action = "Buy", number = row.Number })
      assert.is_true(reply.ok, tostring(reply.reason))
      local server_coin = data.data.coin
      assert.equals(1000 - row.Price, server_coin)

      local snap = host.snapshots[p.UserId]
      assert.equals(server_coin, snap.coin)
      writer:ingest_event("ItemBarState", snap)
      assert.equals(server_coin, store.coin:now(), "客户端余额必须与服务端权威快照一致")
      root:Destroy()
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("7-15 / 7-24 金币不足时提示并提供地图商店入口；平台适配层不可用时金币页仍可正常关闭不阻塞", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local notices, platform_opens = {}, 0
    writer:ingest_event("ItemBarState", { coin = 0, slots = {}, backpack = {}, slotCount = 5, backpackCount = 20 })

    local root = mount_shop_ui(store, {
      presentation = true,
      close_modal = function(id) writer:close_modal(id) end,
      open_platform_shop = function()
        platform_opens = platform_opens + 1
        return false -- 模拟平台适配层不可用（真实参数未交付且占位关闭）
      end,
      notify = function(text) notices[#notices + 1] = text end,
    })
    writer:open_modal("shop", { stand = GameCfg.Shop.Stands[1], bubbleKey = "shop:Z1_Shop" })

    -- 7-15：选中第 1 件可买商品时余额不足，展示快捷入口并可触发地图商店；服务端 coin 失败时提示金币不足与地图商店
    local first_row = root:FindFirstChild("ShopRow1", true)
    if first_row then Eui.click(first_row) end
    local shortfall = root:FindFirstChild("BtnShopCoinShortfall", true)
    assert.is_not_nil(shortfall)
    assert.is_true(shortfall.Visible)
    assert.is_true(Eui.click(shortfall))
    assert.equals(1, platform_opens)

    writer:ingest_event("ShopResult", { ok = false, reason = "coin" })
    assert.is_truthy((notices[#notices] or ""):find("金币不足", 1, true))
    assert.is_truthy((notices[#notices] or ""):find("地图商店", 1, true))

    -- 7-24：切到第 4 个金币分页点击打开地图商店（适配层不可用返回 false），商店仍可正常关闭并返回游戏
    local tab4 = root:FindFirstChild("BtnShopPage4", true)
    assert.is_not_nil(tab4)
    assert.is_true(Eui.click(tab4))
    local btn_platform = root:FindFirstChild("BtnOpenPlatformShop", true)
    assert.is_not_nil(btn_platform)
    assert.is_true(Eui.click(btn_platform))
    assert.equals(2, platform_opens)

    local btn_close = root:FindFirstChild("BtnShopClose", true)
    assert.is_not_nil(btn_close)
    assert.is_true(Eui.click(btn_close))
    assert.is_nil(store.active_modal:now(), "平台不可用时商店必须仍可正常关闭")
    assert.is_nil(root:FindFirstChild("PanelShop", true))

    -- 关闭后不阻塞其它操作：可再次打开并切换到钓具分页
    writer:open_modal("shop", { stand = GameCfg.Shop.Stands[1], bubbleKey = "shop:Z1_Shop" })
    assert.is_not_nil(root:FindFirstChild("PanelShop", true))
    assert.is_true(Eui.click(root:FindFirstChild("BtnShopPage1", true)))
    root:Destroy()
  end)
end)
