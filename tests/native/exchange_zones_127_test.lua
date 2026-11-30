-- #127 T06 七区兑换与回收（GameSpec §8.1 / 路线图 §8.1 已确认）：每区一个钓鱼佬，
-- 选中**未烤**的本区信物时按本区链 1:1 兑换（精英信物 → 首领饵，首领信物 → 本区产物/最终成就）；
-- 其余选中物品按物品表基础价 × 实例倍率回收金币；烤过的信物不再兑换，只按烤熟价（×1.5）售卖。
-- 容量：先交付选中格、再按交付后的容量校验，用本次交付释放的格位是合法的；最终容量不足时拒绝且不扣物品。
-- 失败方式（先列后写）：
--   1. 七区钓鱼佬缺区、锚点串区，或兑换链串区（第二区 NPC 用了第一区的链）；
--   2. 未烤信物不走本区链而按基础价卖金币；烤过的信物仍走兑换；
--   3. 满格时拒绝兑换（应释放选中格后成交），或产物没落进释放出的格；
--   4. 兑换扣了却没发 / 发了却没扣、动了金币、选中态没归位、没推库存；
--   5. 普通物品（鱼竿、道具、船票）不能回收，或忽略实例倍率、烤熟价没有 ×1.5、鱼获用了商店买入价；
--   6. 第七区最终成就没落进存档（Extra.achievements），或白占道具格；
--   7. 只在本区 NPC 才成交：站在别的区（含锚点范围外）也能用别区链兑换。
-- 迁移自 tests/gameplay/exchange_zones_127_test.lua（#83）。旧 set_up 逐例装配夹具（含把 GameCfg
-- 从模块缓存摘下重装）并预置站位，旧 tear_down 装回缓存与 _G.game；映射为逐例 before_each/after_each，
-- 保留「setup 失败仍完成清理」的行为。it 顺序沿用旧入口的方法名字典序，与迁移前逐条对账。
-- 断言口径：旧 assertEquals 两侧同为 table 时是深比较 → assert.same；标量 → assert.are.equal。

local GameCfg = require('common.game_cfg')
local Host = require('tests.support.shop_feed_host')
local PlayerData = require('server.data.player_data')
local function vec(x, y, z) return { x = x, y = y, z = z } end

describe("TestExchangeZones", function()
  local t

  -- 旧类的 self:xxx 辅助方法（不以 test 开头，旧入口不会收集）在这里还原为闭包函数，
  -- 统一读 describe 级的 t；before_each 先装好 t 再调用它们。

  -- 每个区的链路用例都从干净库存开始：道具栏只有 2 格，七个区的产物会挤掉后续信物的落点。
  -- seq 不重置：同会话序号严格递增是客户端契约，重放/旧序号一律拒绝
  local function resetInventory()
    local fresh = PlayerData.new(t.player)
    fresh:init()
    local save_meta = t.data.save_meta
    t.data.data, t.data.extra = fresh.data, fresh.extra
    t.data.save_meta = save_meta
    t.data.data.save_meta = save_meta
    t.replies, t.plays = {}, {}
    t.host.results[1].InteractResult = t.replies
    t.host.sync_counts[1] = 0
  end

  -- 站到第 zoneIndex 区钓鱼佬锚点上
  local function standAt(zoneIndex)
    local name = t.cfg.Interact.Fishermen[zoneIndex].AnchorNames[1]
    local center = t.anchors[name].Position
    t.player.Character.Position = vec(center.x + 1, center.y, center.z)
  end

  local function feed()
    t.seq = t.seq + 1
    local reply = t.host:send(t.player, 'InteractAction', { target = 'fisherman', action = 'Feed', seq = t.seq })
    return reply and reply.ok or false
  end

  local function give(itemId, mult)
    assert.is_true(t.data:add_item(itemId, mult))
    local bar = t.data.data.containers[t.cfg.Items.ContainerId.ItemBar]
    for index = 1, t.data:item_bar_capacity() do
      if bar[index] and bar[index].itemId == itemId and bar[index].mult == mult then return index end
    end
  end

  local function countItem(itemId)
    local total = 0
    for _, container in pairs(t.data.data.containers) do
      for _, entry in pairs(container) do
        if entry.itemId == itemId then total = total + entry.count end
      end
    end
    return total
  end

  local function last_reply()
    return t.replies[#t.replies]
  end

  before_each(function()
    local env = {}
    t = env
    env.cfg = GameCfg
    env.host = Host.start()
    env.player, env.data = env.host:join(1, GameCfg.Interact.Fishermen[1].AnchorNames[1])
    env.anchors = env.host.anchors
    env.plays = {}
    for _, anchor in pairs(env.anchors) do
      anchor.PlayAnimation = function(_, animation) env.plays[#env.plays + 1] = animation end
    end
    resetInventory()
    standAt(1)
    env.seq = 0
  end)

  after_each(function()
    t.host:shutdown()
    t = nil
  end)

  -- 烤过的信物只售卖：按烤熟价（基础价 × 倍率 × 1.5）结金币，不再走兑换
  it("test_cooked_token_is_sold_only", function()
    local slot = give('garHead')
    t.data.data.containers.itemBar[slot].saved = { [t.cfg.Items.CookedFlag] = true }
    assert.is_true(t.data:select_slot(slot))
    assert.is_true(feed())
    assert.are.equal(0, countItem('garHead'))
    assert.are.equal(0, countItem('shrimpTicket'), '烤过的首领信物不能再换船票')
    assert.are.equal(30, t.data.data.FishCoin) -- floor(20 × 1 × 1.5)
    assert.is_nil(last_reply().exchange)
  end)

  -- 七区链：每区未烤精英信物 → 本区首领饵，未烤首领信物 → 本区产物（第七区是最终成就）
  it("test_each_zone_chain_exchanges_in_that_zone", function()
    for index, chain in ipairs(t.cfg.Content.Exchanges) do
      resetInventory()
      standAt(index)
      local eliteSlot = give(chain.EliteToken)
      assert.is_true(t.data:select_slot(eliteSlot))
      assert.is_true(feed(), '第' .. index .. '区精英信物应兑换')
      assert.are.equal(0, countItem(chain.EliteToken))
      assert.are.equal(1, countItem(chain.BossBait))
      assert.are.equal(0, t.data.data.FishCoin, '兑换不给金币')
      assert.is_nil(t.data.data.selected_slot, '兑换后选中态要归位')
      assert.is_nil(last_reply().coins, '兑换不给金币，回包也不得带金币')
      assert.same({ from = chain.EliteToken, to = chain.BossBait }, last_reply().exchange)
      assert.same(1, t.host.sync_counts[1], '兑换成功后要推一次库存')

      local bossSlot = give(chain.BossToken)
      assert.is_true(t.data:select_slot(bossSlot))
      assert.is_true(feed(), '第' .. index .. '区首领信物应兑换')
      assert.are.equal(0, countItem(chain.BossToken))
      if chain.Result == 'achievement.final' then
        assert.is_true(t.data.extra.achievements.final, '第七区要写最终成就')
        assert.are.equal('final', last_reply().achievement)
      else
        assert.are.equal(1, countItem(chain.Result))
        assert.same({ from = chain.BossToken, to = chain.Result }, last_reply().exchange)
      end
      assert.are.equal(0, t.data.data.FishCoin)
      assert.same({}, t.plays, '未配置吃动作时交付仍应成交')
    end
  end)

  -- #38 失败方式：不同 operation 再交哥斯拉头又消耗；唯一性须随真实存档而非会话序号保存。
  it("test_final_achievement_refuses_another_head_without_consuming_it", function()
    standAt(7)
    local first = give('item112')
    t.data:select_slot(first)
    assert.is_true(feed())
    local second = give('item112')
    t.data:select_slot(second)
    assert.is_false(feed())
    assert.are.equal(1, countItem('item112'))
    assert.is_true(t.data.extra.achievements.final)
    assert.are.equal('already-completed', last_reply().reason)
  end)

  -- 配置：每区一个钓鱼佬，锚点与兑换链都按本区派生，共享表现参数仍在 Fisherman
  it("test_fishermen_are_dispatched_per_zone_with_that_zone_chain", function()
    assert.are.equal(#t.cfg.Zones, #t.cfg.Interact.Fishermen)
    assert.are.equal(7, #t.cfg.Interact.Fishermen)
    for index, chain in ipairs(t.cfg.Content.Exchanges) do
      local npc = t.cfg.Interact.Fishermen[index]
      assert.are.equal(chain.ZoneId, npc.ZoneId)
      assert.same({ t.cfg.Zones[index].Scene.fisherman_name }, npc.AnchorNames)
      assert.are.equal(chain.BossBait, npc.Exchange[chain.EliteToken])
      assert.are.equal(chain.Result, npc.Exchange[chain.BossToken])
      -- 串区自检：本区链恰好两条，且不含别区信物
      local count = 0
      for _ in pairs(npc.Exchange) do count = count + 1 end
      assert.are.equal(2, count)
      for other, otherChain in ipairs(t.cfg.Content.Exchanges) do
        if other ~= index then
          assert.is_nil(npc.Exchange[otherChain.EliteToken])
          assert.is_nil(npc.Exchange[otherChain.BossToken])
        end
      end
    end
    assert.are.equal(5, t.cfg.Interact.Fisherman.Radius)
    assert.same({ worm = 1 }, t.cfg.Interact.Fisherman.BaitPrice)
  end)

  -- 满格：先交付选中格再校验容量，产物落进释放出来的那一格
  it("test_full_storage_exchanges_using_the_released_slot", function()
    local slot = give('garHead')
    assert.is_true(t.data:select_slot(slot))
    while t.data:add_item('tilapia') do end
    assert.is_false(t.data:add_item('tilapia'), '前置：道具栏与背包都满了')
    assert.is_true(feed())
    local bar = t.data.data.containers.itemBar
    assert.are.equal('shrimpTicket', bar[slot] and bar[slot].itemId)
    assert.are.equal(0, countItem('garHead'))
    assert.are.equal(0, t.data.data.FishCoin)
    assert.same({ from = 'garHead', to = 'shrimpTicket' }, last_reply().exchange)
  end)

  -- 信物扣掉后它自己的格就是第一个空格，产物落在那里（与 AddItem「优先填道具栏」一致）
  it("test_product_lands_in_first_free_slot", function()
    local slot = give('eelHead')
    assert.is_true(t.data:add_item('tilapia')) -- 道具栏第二格占满
    assert.is_true(t.data:select_slot(slot))
    assert.is_true(feed())
    local bar = t.data.data.containers[t.cfg.Items.ContainerId.ItemBar]
    assert.is_not_nil(bar[slot])
    assert.are.equal('duck', bar[slot].itemId)
    assert.are.equal(1, bar[slot].count)
    assert.are.equal(0, countItem('eelHead'))
  end)

  -- 选中信物优先于选中鱼饵：不扣鱼饵、不给金币，按信物兑换
  it("test_selected_token_wins_over_selected_bait", function()
    t.data.data.Bait.worm = 5
    local slot = give('eelHead')
    assert.is_true(t.data:select_slot(slot))
    assert.is_true(t.data:select_bait('worm'))
    assert.is_true(feed())
    assert.are.equal(1, countItem('duck'))
    assert.are.equal(5, t.data.data.Bait.worm)
    assert.are.equal(0, t.data.data.FishCoin)
  end)

  -- 未选中的信物只是普通库存，不阻止普通鱼按价入账
  it("test_unselected_token_does_not_block_normal_coin_feed", function()
    give('eelHead')
    local fishSlot = give('carp')
    assert.is_true(t.data:select_slot(fishSlot))
    assert.is_true(feed())
    assert.are.equal(t.cfg.Fish.carp.BasePrice, t.data.data.FishCoin)
    assert.are.equal(1, countItem('eelHead'))
    assert.are.equal(0, countItem('duck'))
  end)

  -- 只在本区成交：站在第二区 NPC 边用第一区信物，按普通物品回收而不是兑换
  it("test_other_zone_token_is_recycled_not_exchanged", function()
    standAt(2)
    local slot = give('eelHead')
    assert.is_true(t.data:select_slot(slot))
    assert.is_true(feed())
    assert.are.equal(0, countItem('eelHead'))
    assert.are.equal(0, countItem('duck'), '别区信物不能换首领饵')
    assert.are.equal(t.cfg.Items.sale_price('eelHead'), t.data.data.FishCoin)
    assert.is_nil(last_reply().exchange)
  end)

  -- 超出范围（含站在别的区）不结算，也不误伤库存
  it("test_out_of_range_never_settles", function()
    local slot = give('garHead')
    assert.is_true(t.data:select_slot(slot))
    t.player.Character.Position = vec(9999, 0, 9999)
    assert.is_false(feed())
    assert.are.equal(1, countItem('garHead'))
    assert.are.equal(0, t.data.data.FishCoin)
    assert.same({}, t.replies)
  end)

  -- 普通物品回收：鱼竿、船票、鱼获都按基础价 × 实例倍率，烤过的按烤熟价
  it("test_plain_items_are_recycled_at_base_price_times_mult", function()
    local rodSlot = give('normalRod')          -- 基础价 25、无倍率
    assert.is_true(t.data:select_slot(rodSlot))
    assert.is_true(feed())
    assert.are.equal(25, t.data.data.FishCoin)
    assert.are.equal(0, countItem('normalRod'))

    local fishSlot = give('bass', 1.99)        -- 6 × 1.99 = 11
    assert.is_true(t.data:select_slot(fishSlot))
    assert.is_true(feed())
    assert.are.equal(36, t.data.data.FishCoin)

    local cookedSlot = give('bass', 1.99)
    t.data.data.containers.itemBar[cookedSlot].saved = { [t.cfg.Items.CookedFlag] = true }
    assert.is_true(t.data:select_slot(cookedSlot))
    assert.is_true(feed())                      -- floor(6 × 1.99 × 1.5) = 17
    assert.are.equal(53, t.data.data.FishCoin)

    local ticketSlot = give('item147')         -- 蟹湖船票，基础价 1
    assert.is_true(t.data:select_slot(ticketSlot))
    assert.is_true(feed())
    assert.are.equal(54, t.data.data.FishCoin)
    assert.are.equal('item', last_reply().category)
  end)

  -- 回收价：鱼获走 FishCatch（含烤熟 ×1.5），其余物品走物品表 BasePrice；查不到的 id 不可回收
  it("test_sale_price_covers_plain_items_fish_mult_and_cooking", function()
    local Items = t.cfg.Items
    assert.are.equal(3, Items.sale_price('starterRod'))
    assert.are.equal(4, Items.sale_price('starterRod', nil, true))   -- floor(3 × 1.5)
    assert.are.equal(1, Items.sale_price('item147'))                 -- 蟹湖船票
    assert.are.equal(20, Items.sale_price('garHead'))
    assert.are.equal(30, Items.sale_price('garHead', nil, true))
    assert.are.equal(11, Items.sale_price('bass', 1.99))             -- 与 FishCatch.Price 同源
    assert.are.equal(17, Items.sale_price('bass', 1.99, true))       -- floor(6 × 1.99 × 1.5)
    assert.are.equal(3, Items.sale_price('tilapia'))
    assert.is_nil(Items.sale_price('notAnItem'))
    assert.is_nil(Items.sale_price(nil))
  end)
end)
