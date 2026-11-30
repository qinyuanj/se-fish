-- CRAP 清理第二轮 slice-11：common/content_validation.lua 五段校验拆分后的行为守护。
-- 覆盖点（与拆分一一对应）：
--   1) check_ledger 拆出的分组/落点/标记/来源/商店上架/逐组正反查：每个判定都能单独判红；
--   2) check_fish 拆出的身份/水域/数值/单行：键、编号去重、映射、水域指向、竿级与价格、鱼饵；
--   3) check_shop_row 拆出的编号/物品/数值：编号重复、禁售、物品缺失、名称不符、区间越界；
--   4) check_lottery 拆出的三同奖项：武器组件数、武器缺失、物品缺失、奖项类型无效；
--   5) check_blindbox 拆出的单行：物品重复、缺失、与物品表不符、固定倍率无效；
--   6) check_chain_fish 拆出的精英/首领与信物掉落位：缺失、品级、所属区、信物/饵不匹配。
-- 说明：全部用例都只临时改现有配置再还原，用例在拆分前后都必须通过。
local Validate = require('common.content_validation')
local Ledger = require('common.cfg.content_ledger')
local cfg = require('common.game_cfg')

-- 临时改动 cfg 后必须还原：apply 返回还原函数；断言失败也要还原，故先收 pcall 结果。
local function probe(apply, verify)
  local restore = apply()
  local ok, err = pcall(function()
    verify(table.concat(Validate.check(cfg).errors, '\n'))
  end)
  restore()
  assert.is_true(ok, err)
end

local function first_fish_id(predicate)
  for id, species in pairs(cfg.Fish) do
    if predicate(species, id) then return id end
  end
end

local function first_shop_row(predicate)
  for _, row in ipairs(cfg.Content.Shop.Goods) do
    if predicate(row) then return row end
  end
end

describe('内容校验拆分后的分支行为（slice-11）', function()
  it('台账落点不在业务树、未实现却带落点、未标记可用状态都判红', function()
    local id = assert.is_not_nil(first_fish_id(function() return true end))
    local entry = assert.is_not_nil(Ledger.Fish[id])
    probe(function()
      local oldImplemented, oldPath = entry.implemented, entry.path
      entry.implemented, entry.path = true, 'data/fish_export.lua'
      return function() entry.implemented, entry.path = oldImplemented, oldPath end
    end, function(errors)
      assert.matches('标记为已实现但没有代码落点', errors, nil, true)
      assert.matches(entry.source, errors, nil, true)
    end)
    probe(function()
      local oldImplemented, oldPath = entry.implemented, entry.path
      entry.implemented, entry.path = false, 'server/gameplay/player_achievements.lua'
      return function() entry.implemented, entry.path = oldImplemented, oldPath end
    end, function(errors)
      assert.matches('标记为未实现但已有实现路径', errors, nil, true)
    end)
    probe(function()
      local old = entry.implemented
      entry.implemented = nil
      return function() entry.implemented = old end
    end, function(errors)
      assert.matches('台账未标记可用状态', errors, nil, true)
    end)
  end)

  it('台账来源与内容表不符、内容表自带实现标记都判红', function()
    local id = assert.is_not_nil(first_fish_id(function() return true end))
    local entry = assert.is_not_nil(Ledger.Fish[id])
    probe(function()
      local old = entry.source
      entry.source = 'GameSpec.md#99'
      return function() entry.source = old end
    end, function(errors)
      assert.matches('台账来源与内容表不符', errors, nil, true)
    end)
    probe(function()
      local species = cfg.Fish[id]
      species.implemented = true
      return function() species.implemented = nil end
    end, function(errors)
      assert.matches('内容表不得自带实现标记', errors, nil, true)
    end)
  end)

  it('台账漏登记内容行与多登记不存在内容都判红', function()
    local id = assert.is_not_nil(first_fish_id(function() return true end))
    local entry = assert.is_not_nil(Ledger.Fish[id])
    probe(function()
      Ledger.Fish[id] = nil
      return function() Ledger.Fish[id] = entry end
    end, function(errors)
      assert.matches('的实现标记未登记到纯台账', errors, nil, true)
      assert.matches(tostring(id), errors, nil, true)
    end)
    probe(function()
      Ledger.Fish.__slice11_extra = {
        source = 'GameSpec.md#19',
        implemented = true,
        path = 'server/gameplay/player_achievements.lua',
      }
      return function() Ledger.Fish.__slice11_extra = nil end
    end, function(errors)
      assert.matches('的台账登记了不存在的内容 __slice11_extra', errors, nil, true)
    end)
  end)

  it('标为可用的商品未上架或价格与商店不同判红', function()
    local row = assert.is_not_nil(first_shop_row(function(candidate)
      local entry = Ledger.Shop[candidate.number]
      return entry ~= nil and entry.implemented == true
    end), '没有标为可用的商店商品')
    probe(function()
      local old = row.price
      row.price = old + 1
      return function() row.price = old end
    end, function(errors)
      assert.matches('标为可用但现有商店未上架该商品或价格/等级不同', errors, nil, true)
    end)
  end)

  it('商品编号重复、禁售条目、物品缺失、名称不符都判红', function()
    local goods = cfg.Content.Shop.Goods
    probe(function()
      local old = goods[2].number
      goods[2].number = goods[1].number
      return function() goods[2].number = old end
    end, function(errors)
      assert.matches('商品编号重复', errors, nil, true)
    end)
    probe(function()
      local old = goods[3].number
      goods[3].number = 27
      return function() goods[3].number = old end
    end, function(errors)
      assert.matches('作废或禁止售卖商品', errors, nil, true)
    end)
    local withItem = assert.is_not_nil(first_shop_row(function(candidate)
      return candidate.itemKey ~= nil and candidate.number ~= 27 and candidate.itemName ~= '夜明珠'
    end))
    probe(function()
      local old = withItem.itemKey
      withItem.itemKey = '__slice11_missing__'
      return function() withItem.itemKey = old end
    end, function(errors)
      assert.matches('商品物品不存在 __slice11_missing__', errors, nil, true)
    end)
    probe(function()
      local old = withItem.itemName
      withItem.itemName = '不存在的商品名'
      return function() withItem.itemName = old end
    end, function(errors)
      assert.matches('商品名称与物品表不一致', errors, nil, true)
    end)
    local bare = first_shop_row(function(candidate) return candidate.itemKey == nil end)
    if bare then
      probe(function()
        local old = bare.itemName
        bare.itemName = '未引用物品的行不该比对名称'
        return function() bare.itemName = old end
      end, function(errors)
        assert.not_matches('商品名称与物品表不一致 未引用物品的行不该比对名称', errors, nil, true)
      end)
    end
  end)

  it('商品价格、商店等级与限购越界都判红', function()
    local row = cfg.Content.Shop.Goods[6]
    probe(function()
      local old = row.minShopLevel
      row.minShopLevel = 0
      return function() row.minShopLevel = old end
    end, function(errors)
      assert.matches('商品价格/商店等级/限购无效', errors, nil, true)
    end)
    probe(function()
      local old = row.purchaseLimit
      row.purchaseLimit = 1.5
      return function() row.purchaseLimit = old end
    end, function(errors)
      assert.matches('商品价格/商店等级/限购无效', errors, nil, true)
    end)
  end)

  it('三同奖项武器组不足五件、武器与物品缺失、奖项类型无效都判红', function()
    local patterns = cfg.Content.Lottery.Patterns
    local function rewrite(index, reward)
      return function()
        local old = patterns[index].tripleReward
        patterns[index].tripleReward = reward
        return function() patterns[index].tripleReward = old end
      end
    end
    probe(rewrite(1, { kind = 'weaponChoice', itemKeys = { '__slice11_only__', '__slice11_two__' } }),
      function(errors)
        assert.matches('三同武器组须五件', errors, nil, true)
        assert.matches('大奖武器不存在', errors, nil, true)
      end)
    probe(rewrite(2, { kind = 'item', itemKey = '__slice11_missing__' }), function(errors)
      assert.matches('三同物品不存在 __slice11_missing__', errors, nil, true)
    end)
    probe(rewrite(3, { kind = '__slice11_kind__' }), function(errors)
      assert.matches('三同奖项无效', errors, nil, true)
    end)
  end)

  it('盲盒物品重复、缺失、与物品表不符、固定倍率无效都判红', function()
    local entries = cfg.Content.Blindbox.Entries
    probe(function()
      local old = entries[2].itemKey
      entries[2].itemKey = entries[1].itemKey
      return function() entries[2].itemKey = old end
    end, function(errors)
      assert.matches('盲盒物品重复', errors, nil, true)
    end)
    probe(function()
      local old = entries[3].itemKey
      entries[3].itemKey = '__slice11_missing__'
      return function() entries[3].itemKey = old end
    end, function(errors)
      assert.matches('盲盒物品不存在 __slice11_missing__', errors, nil, true)
    end)
    probe(function()
      local old = entries[4].itemName
      entries[4].itemName = '不存在的盲盒物品'
      return function() entries[4].itemName = old end
    end, function(errors)
      assert.matches('盲盒物品名称/类别/基础价与物品表不符', errors, nil, true)
    end)
    probe(function()
      local old = entries[5].multiplier
      entries[5].multiplier = 2
      return function() entries[5].multiplier = old end
    end, function(errors)
      assert.matches('盲盒权重或固定倍率无效', errors, nil, true)
    end)
  end)

  it('鱼种键与 ID 不同、编号与品级重复、编号映射失效都判红', function()
    local id = assert.is_not_nil(first_fish_id(function() return true end))
    local species = cfg.Fish[id]
    probe(function()
      local old = species.Id
      species.Id = old .. '-slice11'
      return function() species.Id = old end
    end, function(errors)
      assert.matches('鱼种键与 ID 不同', errors, nil, true)
    end)
    local twin = assert.is_not_nil(first_fish_id(function(candidate, otherId)
      return otherId ~= id and candidate.SourceId ~= species.SourceId
    end))
    probe(function()
      local other = cfg.Fish[twin]
      local oldSourceId, oldGrade = other.SourceId, other.Grade
      other.SourceId, other.Grade = species.SourceId, species.Grade
      return function() other.SourceId, other.Grade = oldSourceId, oldGrade end
    end, function(errors)
      assert.matches('鱼种编号和品级重复', errors, nil, true)
    end)
    probe(function()
      local old = cfg.FishSourceIdMap[tostring(species.SourceId) .. ':' .. tostring(species.Grade)]
      cfg.FishSourceIdMap[tostring(species.SourceId) .. ':' .. tostring(species.Grade)] = '__slice11_key__'
      return function() cfg.FishSourceIdMap[tostring(species.SourceId) .. ':' .. tostring(species.Grade)] = old end
    end, function(errors)
      assert.matches('鱼种编号映射失效', errors, nil, true)
    end)
  end)

  it('鱼种水域指向不一致或缺失、竿级与价格越界、鱼饵不存在都判红', function()
    local id = assert.is_not_nil(first_fish_id(function(candidate) return candidate.Bait ~= 0 end))
    local species = cfg.Fish[id]
    local otherId = assert.is_not_nil(first_fish_id(function(candidate, other)
      return other ~= id and candidate.ZoneId ~= species.ZoneId
    end))
    probe(function()
      local old = species.WaterId
      species.WaterId = cfg.Fish[otherId].WaterId
      return function() species.WaterId = old end
    end, function(errors)
      assert.matches('钓鱼区或水域 ID 无效', errors, nil, true)
    end)
    probe(function()
      local old = species.WaterId
      species.WaterId = '__slice11_missing_water__'
      return function() species.WaterId = old end
    end, function(errors)
      assert.matches('钓鱼区或水域 ID 无效', errors, nil, true)
    end)
    probe(function()
      local old = species.RodLevel
      species.RodLevel = 8
      return function() species.RodLevel = old end
    end, function(errors)
      assert.matches('血量/重量/抽签权重/竿级/价格无效', errors, nil, true)
    end)
    probe(function()
      local old = species.BasePrice
      species.BasePrice = -1
      return function() species.BasePrice = old end
    end, function(errors)
      assert.matches('血量/重量/抽签权重/竿级/价格无效', errors, nil, true)
    end)
    probe(function()
      local old = species.Bait
      species.Bait = '__slice11_missing_bait__'
      return function() species.Bait = old end
    end, function(errors)
      assert.matches('鱼饵不存在 __slice11_missing_bait__', errors, nil, true)
    end)
  end)

  it('兑换链精英鱼/首领鱼缺失、品级与所属区不匹配都判红', function()
    local chain = cfg.Content.Exchanges[1]
    probe(function()
      local old = chain.EliteFish
      chain.EliteFish = '__slice11_missing__'
      return function() chain.EliteFish = old end
    end, function(errors)
      assert.matches('精英鱼不存在或钓鱼区不匹配', errors, nil, true)
    end)
    probe(function()
      local old = chain.BossFish
      chain.BossFish = '__slice11_missing__'
      return function() chain.BossFish = old end
    end, function(errors)
      assert.matches('首领不存在或钓鱼区不匹配', errors, nil, true)
    end)
    local bossId = assert.is_not_nil(first_fish_id(function(candidate) return candidate.Grade == 'boss' end))
    probe(function()
      local old = chain.EliteFish
      chain.EliteFish = bossId
      return function() chain.EliteFish = old end
    end, function(errors)
      assert.matches('精英鱼不存在或钓鱼区不匹配', errors, nil, true)
    end)
    probe(function()
      local old = chain.ZoneId
      chain.ZoneId = '__slice11_zone__'
      return function() chain.ZoneId = old end
    end, function(errors)
      assert.matches('精英鱼不存在或钓鱼区不匹配', errors, nil, true)
      assert.matches('首领不存在或钓鱼区不匹配', errors, nil, true)
    end)
  end)

  it('兑换链精英信物掉落位、首领饵与首领信物不匹配都判红', function()
    local chain = cfg.Content.Exchanges[1]
    probe(function()
      local old = chain.EliteToken
      chain.EliteToken = '__slice11_token__'
      return function() chain.EliteToken = old end
    end, function(errors)
      assert.matches('精英信物与掉落不匹配', errors, nil, true)
    end)
    probe(function()
      local old = chain.BossBait
      chain.BossBait = '__slice11_bait__'
      return function() chain.BossBait = old end
    end, function(errors)
      assert.matches('首领饵或首领信物与鱼种不匹配', errors, nil, true)
    end)
    probe(function()
      local old = chain.BossToken
      chain.BossToken = '__slice11_token__'
      return function() chain.BossToken = old end
    end, function(errors)
      assert.matches('首领饵或首领信物与鱼种不匹配', errors, nil, true)
    end)
  end)
end)
