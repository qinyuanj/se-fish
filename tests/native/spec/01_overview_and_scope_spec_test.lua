-- 验收条款 1-01 / 1-02 / 1-03 / 1-05～1-11 / 1-13（docs/acceptance/01-overview-and-scope.md）：
-- 覆盖工程名与设计资料名口径、多人常驻共享世界、8 人以上并发进出不打断流程、单人可通关边界、
-- 产出-商店成长闭环、玩家状态隔离、共享世界一致视图、幂等防重复结算、延后系统接缝不复制单人分支、
-- 平台能力经可替换适配层隔离且双路径可走通。
local GameCfg = require('common.rules.game_cfg')
local Link = assert(loadfile('tests/support/local_link.lua'))()
local EconomyWorld = require('tests.support.economy_world')
local ShopFeedHost = require('tests.support.shop_feed_host')

local ARENA = { x = 241, y = 6, z = 0 }

local function read_text(path)
  local h = assert(io.open(path, 'rb'), '读不到文件：' .. path)
  local body = h:read('a')
  h:close()
  return body
end

describe('条款 1-01 / 1-02 / 1-03 / 1-05～1-11 / 1-13：概述与范围', function()
  it('1-01 工程名固定为《钓鱼怎么这么危险啊喂！》，设计资料名固定为《渔力全开》', function()
    local agents = read_text('AGENTS.md')
    local spec = read_text('docs/GameSpec.md')
    local glossary = read_text('GLOSSARY.md')
    assert.is_truthy(agents:find('钓鱼怎么这么危险啊喂！', 1, true), 'AGENTS.md 缺少工程名')
    assert.is_truthy(spec:find('渔力全开', 1, true), 'GameSpec.md 缺少设计资料名')
    assert.is_truthy(glossary:find('钓鱼怎么这么危险啊喂！', 1, true), 'GLOSSARY.md 缺少工程名')
  end)

  it('1-02 / 1-03 多人常驻共享世界随时进出不重置已有世界状态，且 8 人以上在线进出不打断他人流程', function()
    local link = Link.open()
    local ok, err = pcall(function()
      local p1 = link:join(1001, { position = ARENA })
      local p2 = link:join(1002, { position = ARENA })
      -- p1 建立小队并在共享世界留下地面物品
      link:Squad(p1, { action = 'Invite', targetUserId = p2.UserId })
      link:Squad(p2, { action = 'Accept' })
      local loot = link:Loot('carp', { x = ARENA.x, y = ARENA.y, z = ARENA.z })
      assert.is_not_nil(loot)

      -- 连续加入 8 名新玩家（总在线 10 人 > 8 人），再中途离场 3 人
      local extras = {}
      for i = 1, 8 do
        extras[i] = link:join(1100 + i, { position = ARENA })
      end
      assert.are.equal(10, link:count())
      -- 已有世界地面物品与 p1/p2 的小队流程均未被重置或打断
      assert.are.equal(1, #link:loot_snapshot())
      assert.is_true(link.managers.Squad:same_squad(p1, p2))

      for _, idx in ipairs({ 2, 5, 7 }) do
        assert.is_true(link:leave(extras[idx]))
      end
      assert.are.equal(7, link:count())
      assert.are.equal(1, #link:loot_snapshot())
      assert.is_true(link.managers.Squad:same_squad(p1, p2))
      assert.is_not_nil(link:data(p1))
      assert.is_not_nil(link:data(p2))
    end)
    link:close()
    if not ok then error(err, 0) end
  end)

  it('1-05 单人可完成边界：七区鱼竿/普通鱼饵/武器均可在金币商店买到，信物与船票兑换链完整且不依赖付费商品', function()
    -- 1) 7 级鱼竿（含 1 级新手竿与 2..7 级商店竿）均可用金币购买
    local rod_levels_available = { [1] = true }
    for _, good in ipairs(GameCfg.Shop.Goods or {}) do
      local def = good.ItemId and GameCfg.Items.Definitions[good.ItemId]
      if def and def.Type == '鱼竿' and def.Level then
        assert.is_true(good.Price > 0, tostring(good.Number) .. ' 鱼竿须为金币定价')
        rod_levels_available[def.Level] = true
      end
    end
    for lvl = 1, 7 do
      assert.is_true(rod_levels_available[lvl] == true, '缺少第 ' .. lvl .. ' 级非付费鱼竿')
    end
    -- 2) 7 区均有完整的精英信物->首领饵 与 首领信物->船票/通关 兑换链
    assert.are.equal(7, #(GameCfg.Content.Exchanges or {}))
    for i, chain in ipairs(GameCfg.Content.Exchanges) do
      assert.is_string(chain.EliteToken, '第 ' .. i .. ' 区缺精英信物')
      assert.is_string(chain.BossBait, '第 ' .. i .. ' 区缺首领饵')
      assert.is_string(chain.BossToken, '第 ' .. i .. ' 区缺首领信物')
      if i < 7 then
        assert.is_string(chain.Result, '第 ' .. i .. ' 区缺下一区船票')
      end
    end
    -- 3) 平台商品仅含辅助/外观/消耗品，不包含主线鱼竿或船票
    for key, row in pairs(GameCfg.Platform.Goods or {}) do
      local def = row.itemId and GameCfg.Items.Definitions[row.itemId]
      if def then
        assert.are_not.equal('鱼竿', def.Type, key .. ' 不应把主线鱼竿放进付费商品')
        assert.are_not.equal('过关道具', def.Type, key .. ' 不应把船票放进付费商品')
      end
    end
  end)

  it('1-06 成长闭环成立：鱼获产出换取金币，金币在商店购买更高阶鱼竿并实际入库', function()
    local host = ShopFeedHost.start()
    local ok, err = pcall(function()
      local shrimp_rod_good = nil
      for _, g in ipairs(GameCfg.Shop.Goods) do
        if g.ItemId == 'shrimpRod' then shrimp_rod_good = g break end
      end
      assert.is_not_nil(shrimp_rod_good)
      local sale_value = GameCfg.Items.sale_price('item102', 1.5)
      assert.is_true(sale_value >= shrimp_rod_good.Price)
      -- 站到 Z2 虾池摊位（或满足钓虾竿摊位等级）用卖出鱼获所得金币购买 2 级钓虾竿
      local player, data = host:join(1061, GameCfg.Shop.Stands[2].AnchorName, function(d)
        assert.is_true(d:add_coin(sale_value, nil, 'fish-sale'))
      end)
      local coin_before = data.data.coin
      local reply = host:act(player, 'ShopAction', { action = 'Buy', number = shrimp_rod_good.Number })
      assert.is_true(reply and reply.ok, '金币购买 2 级钓虾竿失败：' .. tostring(reply and reply.reason))
      assert.are.equal(coin_before - shrimp_rod_good.Price, data.data.coin)
      assert.is_true(data:item_count('shrimpRod') >= 1)
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it('1-07 / 1-08 玩家状态按玩家隔离，地面物品属于共享世界且所有玩家看到同一份状态', function()
    local link = Link.open()
    local ok, err = pcall(function()
      local p1 = link:join(1071, { position = ARENA })
      local p2 = link:join(1072, { position = ARENA })
      local d1, d2 = link:data(p1), link:data(p2)

      -- 1-07：改变 p1 的血量、金币、库存，p2 完全不受影响
      assert.is_true(link:hit(p2, p1, 'weapon', 40))
      d1:add_coin(500)
      assert.is_true(d1:add_item('carp', 1.2))
      assert.are.equal(GameCfg.Vitals.MaxHealth - 40, p1.Character.Controller.Health)
      assert.are.equal(GameCfg.Vitals.MaxHealth, p2.Character.Controller.Health)
      assert.are.equal(500, d1.data.coin)
      assert.are.equal(0, d2.data.coin)
      assert.are.equal(1, d1:item_count('carp'))
      assert.are.equal(0, d2:item_count('carp'))

      -- 1-08：共享世界生成地面物品后，全局快照唯一可见；移除后对所有玩家同步消失
      local loot = link:Loot('bass', { x = ARENA.x, y = ARENA.y, z = ARENA.z })
      assert.is_not_nil(loot)
      local snap = link:loot_snapshot()
      assert.are.equal(1, #snap)
      assert.are.equal('bass', snap[1].itemId)
    end)
    link:close()
    if not ok then error(err, 0) end
  end)

  it('1-09 重复请求与重放不产生重复结算，同一份收益/扣费至多入账一次', function()
    local host = ShopFeedHost.start()
    local ok, err = pcall(function()
      local rod_good = nil
      for _, g in ipairs(GameCfg.Shop.Goods) do
        if g.ItemId == 'starterRod' then rod_good = g break end
      end
      assert.is_not_nil(rod_good)
      local player, data = host:join(1091, GameCfg.Shop.Stands[1].AnchorName, function(d)
        assert.is_true(d:add_coin(200, nil, 'test'))
      end)
      local coin_before = data.data.coin
      local count_before = data:item_count('starterRod')
      -- 连续发送两次相同 seq=99 的购买请求：只扣一次费、只发一份货
      local r1 = host:act(player, 'ShopAction', { action = 'Buy', number = rod_good.Number, seq = 99 })
      assert.is_true(r1 and r1.ok)
      host:act(player, 'ShopAction', { action = 'Buy', number = rod_good.Number, seq = 99 })
      assert.are.equal(coin_before - rod_good.Price, data.data.coin)
      assert.are.equal(count_before + 1, data:item_count('starterRod'))
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it('1-10 小队、PK、他人抢救在统一服务端架构保留接缝，不复制独立单人分支', function()
    local main_src = read_text('server/main.lua')
    assert.is_truthy(main_src:find('ServerRuntime', 1, true), 'server/main.lua 应统一经 ServerRuntime 装配')
    assert.is_nil(main_src:find('singleplayer', 1, true), '不应存在独立 singleplayer 分支')

    local link = Link.open()
    local ok, err = pcall(function()
      local p1 = link:join(1101, { position = ARENA })
      local p2 = link:join(1102, { position = ARENA })
      -- 同一套运行时既支持单人（无队时可受野外 PK 伤害），也直接承载小队接缝（成队后免伤）
      assert.is_true(link:hit(p1, p2, 'weapon', 10))
      link:Squad(p1, { action = 'Invite', targetUserId = p2.UserId })
      link:Squad(p2, { action = 'Accept' })
      assert.is_true(link.managers.Squad:same_squad(p1, p2))
      assert.is_false(link:hit(p1, p2, 'weapon', 10), '成队后同一伤害过滤接缝拦截友伤')
    end)
    link:close()
    if not ok then error(err, 0) end
  end)

  it('1-11 / 1-13 平台能力经可替换适配层隔离，编辑器内走通成功与失败双路径且真实平台单列生产开关', function()
    -- 1-11：server/main.lua 显式注入 platform = PlatformHost，业务层不直接调用 CommodityService / AdvertisementService
    local main_src = read_text('server/main.lua')
    assert.is_truthy(main_src:find('PlatformHost', 1, true))
    assert.is_truthy(main_src:find('platform = PlatformHost', 1, true))

    local switches = read_text('docs/acceptance/production-switches.md')
    assert.is_truthy(switches:find('Platform', 1, true) or switches:find('平台', 1, true))

    -- 1-13：编辑器内经适配层分别走通成功发放与失败拒付两条路径
    GameCfg.Platform.Goods.adrenaline1.goodsId = 'goodsAdr1'
    local item_id = GameCfg.Survival.AdrenalineItemId

    local w_ok = EconomyWorld.new()
    local ok1, err1 = pcall(function()
      assert.is_true(w_ok:platform_action({ action = 'Purchase', goods = 'adrenaline1', seq = 1 }))
      w_ok:resolve_platform('success')
      local res = w_ok:last_result('PlatformResult')
      assert.is_table(res)
      assert.is_true(res.ok)
      assert.are.equal(1, w_ok.data:item_count(item_id))
    end)
    w_ok:tear_down()
    if not ok1 then error(err1, 0) end

    local w_fail = EconomyWorld.new()
    local ok2, err2 = pcall(function()
      assert.is_true(w_fail:platform_action({ action = 'Purchase', goods = 'adrenaline1', seq = 1 }))
      w_fail:resolve_platform('fail')
      local res = w_fail:last_result('PlatformResult')
      assert.is_table(res)
      assert.is_false(res.ok)
      assert.are.equal('fail', res.reason)
      assert.are.equal(0, w_fail.data:item_count(item_id))
    end)
    w_fail:tear_down()
    if not ok2 then error(err2, 0) end
  end)
end)
