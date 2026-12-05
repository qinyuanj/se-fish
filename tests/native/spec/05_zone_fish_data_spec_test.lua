-- 验收条款 5-02 / 5-04～5-18（docs/acceptance/05-zone-fish-data.md）：
-- 覆盖七区 98 条鱼种完整数据结构、权重分布、逃跑秒、基础攻击、鱼饵、竿级、编号唯一性、
-- 基础重量、掉落结构与统一命名、历史异例保留、同号普通/极品字段差异约束、价格同源与逃跑计时同源。
local FishCfg = require('common.cfg.fish')
local ItemsCfg = require('common.cfg.items')
local GameCfg = require('common.rules.game_cfg')
local FishCatch = require('common.rules.fish_catch')
local FishSnapshot = require('server.runtime.fish_snapshot')

local ZONE_ORDER = {
  'fishPond',
  'shrimpPond',
  'crabLake',
  'forestIsland',
  'beachIsland',
  'reefIsland',
  'volcanoIsland',
}

local function by_zone_and_tier()
  local grouped = {}
  for _, z in ipairs(ZONE_ORDER) do
    grouped[z] = { normal = {}, rare = {}, elite = {}, boss = {}, all = {} }
  end
  for _, row in pairs(FishCfg.Definitions) do
    local z = grouped[row.ZoneId]
    assert.is_not_nil(z, '未知钓鱼区：' .. tostring(row.ZoneId))
    z.all[#z.all + 1] = row
    z[row.Tier][#z[row.Tier] + 1] = row
  end
  for _, z in ipairs(ZONE_ORDER) do
    for _, tier in ipairs({ 'normal', 'rare', 'elite', 'boss', 'all' }) do
      table.sort(grouped[z][tier], function(a, b)
        if a.SourceId ~= b.SourceId then return a.SourceId < b.SourceId end
        return a.Id < b.Id
      end)
    end
  end
  return grouped
end

describe('条款 5-02 / 5-04～5-18：七区鱼种完整数据', function()
  local grouped

  before_each(function()
    grouped = by_zone_and_tier()
  end)

  it('5-02 每条鱼种记录包含完整的 12 项核心字段', function()
    local total = 0
    for id, row in pairs(FishCfg.Definitions) do
      total = total + 1
      assert.is_number(row.SourceId, id .. ' 缺编号 SourceId')
      assert.is_string(row.Name, id .. ' 缺鱼名 Name')
      assert.is_true(#row.Name > 0, id .. ' 鱼名为空')
      assert.is_string(row.Tier, id .. ' 缺品级 Tier')
      assert.is_number(row.Health, id .. ' 缺血量 Health')
      assert.is_number(row.Attack, id .. ' 缺基础攻击 Attack')
      assert.is_number(row.Speed, id .. ' 缺速度 Speed')
      assert.is_number(row.EscapeSec, id .. ' 缺逃跑秒 EscapeSec')
      assert.is_number(row.BaseWeight, id .. ' 缺基础重量 BaseWeight')
      assert.is_true(row.Bait == 0 or type(row.Bait) == 'string', id .. ' 缺鱼饵 Bait')
      assert.is_number(row.RodLevel, id .. ' 缺竿级 RodLevel')
      assert.is_number(row.DrawWeight, id .. ' 缺权重 DrawWeight')
      assert.is_table(row.Drops, id .. ' 缺掉落 Drops')
      assert.is_true(#row.Drops >= 1, id .. ' 掉落为空')
    end
    assert.are.equal(98, total)
  end)

  it('5-04 同区普通/极品/精英/首领权重严格匹配 8,8,8,32,24,16 / 2,2,2,8,6,4 / 10 / 100', function()
    local expected_normal = { 8, 8, 8, 32, 24, 16 }
    local expected_rare = { 2, 2, 2, 8, 6, 4 }
    for _, zone_id in ipairs(ZONE_ORDER) do
      local z = grouped[zone_id]
      local nw, rw = {}, {}
      for i = 1, 6 do
        nw[i] = z.normal[i].DrawWeight
        rw[i] = z.rare[i].DrawWeight
      end
      assert.same(expected_normal, nw, zone_id .. ' 普通权重不对')
      assert.same(expected_rare, rw, zone_id .. ' 极品权重不对')
      assert.are.equal(10, z.elite[1].DrawWeight, zone_id .. ' 精英权重不是 10')
      assert.are.equal(100, z.boss[1].DrawWeight, zone_id .. ' 首领权重不是 100')
    end
  end)

  it('5-05 逃跑秒按品级固定：普通与极品为 1，精英为 180，首领为 300', function()
    local expected = { normal = 1, rare = 1, elite = 180, boss = 300 }
    for id, row in pairs(FishCfg.Definitions) do
      assert.are.equal(expected[row.Tier], row.EscapeSec, id .. ' 逃跑秒不对')
    end
  end)

  it('5-06 普通与极品鱼的基础攻击一律为 0，精英与首领大于 0', function()
    for id, row in pairs(FishCfg.Definitions) do
      if row.Tier == 'normal' or row.Tier == 'rare' then
        assert.are.equal(0, row.Attack, id .. ' 普通/极品基础攻击不为 0')
      else
        assert.is_true(row.Attack > 0, id .. ' 精英/首领基础攻击应大于 0')
      end
    end
  end)

  it('5-07 鱼饵为任意/无饵(0)的必定是每区第 1 条普通鱼及其同号极品，其余为具名鱼饵', function()
    for _, zone_id in ipairs(ZONE_ORDER) do
      local z = grouped[zone_id]
      assert.are.equal(0, z.normal[1].Bait, zone_id .. ' 第 1 条普通鱼应无饵')
      assert.are.equal(0, z.rare[1].Bait, zone_id .. ' 第 1 条极品鱼应无饵')
      assert.are.equal(z.normal[1].SourceId, z.rare[1].SourceId)
      for i = 2, 6 do
        assert.is_string(z.normal[i].Bait, zone_id .. ' 普通鱼应有具名鱼饵')
        assert.is_not_nil(ItemsCfg.Definitions[z.normal[i].Bait], zone_id .. ' 普通鱼饵未在物品表定义')
        assert.is_string(z.rare[i].Bait, zone_id .. ' 极品鱼应有具名鱼饵')
        assert.is_not_nil(ItemsCfg.Definitions[z.rare[i].Bait], zone_id .. ' 极品鱼饵未在物品表定义')
      end
      assert.is_string(z.elite[1].Bait)
      assert.is_not_nil(ItemsCfg.Definitions[z.elite[1].Bait])
      assert.is_string(z.boss[1].Bait)
      assert.is_not_nil(ItemsCfg.Definitions[z.boss[1].Bait])
    end
  end)

  it('5-08 竿级取 1..7 整数，首领一律为 1，精英随区递增为 1..7', function()
    for idx, zone_id in ipairs(ZONE_ORDER) do
      local z = grouped[zone_id]
      for _, row in ipairs(z.all) do
        assert.is_true(
          type(row.RodLevel) == 'number'
            and row.RodLevel == math.floor(row.RodLevel)
            and row.RodLevel >= 1
            and row.RodLevel <= 7,
          row.Id .. ' 竿级超出 1..7 整数'
        )
      end
      assert.are.equal(1, z.boss[1].RodLevel, zone_id .. ' 首领竿级应为 1')
      assert.are.equal(idx, z.elite[1].RodLevel, zone_id .. ' 精英竿级应为 ' .. idx)
    end
  end)

  it('5-09 与 5-10 同区编号唯一、极品与普通同号配对，业务 ID 保持既有命名并通过 SourceIdMap 区分', function()
    for _, zone_id in ipairs(ZONE_ORDER) do
      local z = grouped[zone_id]
      local seen_key = {}
      for _, row in ipairs(z.all) do
        local key = row.SourceId .. ':' .. row.Tier
        assert.is_nil(seen_key[key], zone_id .. ' 同区重复编号+品级：' .. key)
        seen_key[key] = row.Id
        assert.are.equal(row.Id, FishCfg.SourceIdMap[key], 'SourceIdMap 未正确索引 ' .. key)
      end
      for i = 1, 6 do
        assert.are.equal(z.normal[i].SourceId, z.rare[i].SourceId, zone_id .. ' 极品未与普通同号配对')
      end
    end
    -- 5-10：业务侧保留原有语义 ID（不强制改成数字+e 后缀）
    assert.is_not_nil(FishCfg.Definitions.tilapia)
    assert.is_not_nil(FishCfg.Definitions.item7)
    assert.is_not_nil(FishCfg.Definitions.rareShrimp)
    assert.are.equal(FishCfg.Definitions.tilapia.SourceId, FishCfg.Definitions.item7.SourceId)
    assert.are.equal(FishCfg.Definitions.shrimp.SourceId, FishCfg.Definitions.rareShrimp.SourceId)
  end)

  it('5-11 基础重量单位为 kg，全表 98 条均为正数', function()
    for id, row in pairs(FishCfg.Definitions) do
      assert.is_number(row.BaseWeight, id .. ' BaseWeight 不是数字')
      assert.is_true(row.BaseWeight > 0, id .. ' BaseWeight 不大于 0')
    end
  end)

  it('5-12 与 5-13 掉落为合法物品与正整数数量对，且名称采用裁决统一名不含旧名', function()
    local forbidden_names = {
      ['沧龙肉'] = true,
      ['沧龙头'] = true,
      ['翅膀'] = true,
      ['三连鲨鱼头'] = true,
    }
    for id, row in pairs(FishCfg.Definitions) do
      assert.is_table(row.Drops)
      assert.is_true(#row.Drops >= 1)
      if row.Tier == 'elite' or row.Tier == 'boss' then
        assert.is_true(#row.Drops >= 2, id .. ' 精英/首领应有多个掉落物')
      end
      for _, drop in ipairs(row.Drops) do
        local item = ItemsCfg.Definitions[drop.ItemId]
        assert.is_not_nil(item, id .. ' 掉落未在物品表定义：' .. tostring(drop.ItemId))
        assert.is_true(
          type(drop.Count) == 'number' and drop.Count == math.floor(drop.Count) and drop.Count >= 1,
          id .. ' 掉落数量非法'
        )
        assert.is_nil(forbidden_names[item.Name], id .. ' 掉落仍使用旧名：' .. tostring(item.Name))
      end
    end
    -- 明确核对三处裁决统一后的掉落名
    assert.are.equal('三联鲨鱼头', ItemsCfg.Definitions[FishCfg.Definitions.fish32Boss.Drops[2].ItemId].Name)
    assert.are.equal('鹰翅膀', ItemsCfg.Definitions[FishCfg.Definitions.fish47Elite.Drops[1].ItemId].Name)
    assert.are.equal('沧龙翅', ItemsCfg.Definitions[FishCfg.Definitions.fish55Elite.Drops[1].ItemId].Name)
    assert.are.equal('沧龙尾', ItemsCfg.Definitions[FishCfg.Definitions.fish55Elite.Drops[2].ItemId].Name)
  end)

  it('5-14 与 5-15 保留原钓鱼表历史异例且逐行映射 R2..R99 不插入新行', function()
    -- 5-14 三处受裁决保护的历史异例
    assert.are.equal('极品鲶鱼', FishCfg.Definitions.item10.Name)
    assert.are.equal(4, FishCfg.Definitions.item10.SourceId)
    assert.are.equal(50, FishCfg.Definitions.rareMilkLobster.BaseWeight)
    assert.are.equal(10, FishCfg.Definitions.milkLobster.BaseWeight)
    assert.are.equal(10000, FishCfg.Definitions.item107.BaseWeight)
    assert.are.equal(15000, FishCfg.Definitions.item101.BaseWeight)
    -- 5-15 源表行号严格覆盖 钓鱼表!R2..R99 共 98 行无缺无重
    local seen_rows = {}
    for id, row in pairs(FishCfg.Definitions) do
      local r = tonumber(tostring(row.source):match('^钓鱼表!R(%d+)$'))
      assert.is_not_nil(r, id .. ' source 行号格式不对：' .. tostring(row.source))
      assert.is_true(r >= 2 and r <= 99, id .. ' source 行号越界：' .. tostring(r))
      assert.is_nil(seen_rows[r], '重复 source 行号：R' .. r)
      seen_rows[r] = id
    end
    for r = 2, 99 do
      assert.is_not_nil(seen_rows[r], '缺少源表行 钓鱼表!R' .. r)
    end
  end)

  it('5-16 同号极品行与普通行的血量、基础攻击、速度、逃跑秒完全一致', function()
    for _, zone_id in ipairs(ZONE_ORDER) do
      local z = grouped[zone_id]
      for i = 1, 6 do
        local n, r = z.normal[i], z.rare[i]
        assert.are.equal(n.SourceId, r.SourceId)
        assert.are.equal(n.Health, r.Health, r.Id .. ' 血量与普通行不一致')
        assert.are.equal(n.Attack, r.Attack, r.Id .. ' 攻击与普通行不一致')
        assert.are.equal(n.Speed, r.Speed, r.Id .. ' 速度与普通行不一致')
        assert.are.equal(n.EscapeSec, r.EscapeSec, r.Id .. ' 逃跑秒与普通行不一致')
      end
    end
  end)

  it('5-17 鱼获售价由物品表基础价乘个体倍率得出，与物品表登记同源', function()
    for id, row in pairs(FishCfg.Definitions) do
      if row.Tier == 'normal' or row.Tier == 'rare' then
        local item = ItemsCfg.Definitions[id]
        assert.is_not_nil(item, id .. ' 缺少对应物品表条目')
        assert.are.equal(item.BasePrice, row.BasePrice, id .. ' 与物品表 BasePrice 漂移')
        assert.are.equal(
          math.floor(item.BasePrice * 1.5 + 1e-9),
          FishCatch.price(item, 1.5),
          id .. ' 个体倍率 1.50 售价计算不符'
        )
      else
        -- 精英/首领自身不作为整条鱼出售（价格为 0），收益来自掉落物在物品表登记的 BasePrice
        assert.are.equal(0, row.BasePrice, id .. ' 精英/首领本体 BasePrice 应为 0')
        for _, drop in ipairs(row.Drops) do
          local item = ItemsCfg.Definitions[drop.ItemId]
          assert.is_true(item.BasePrice > 0, drop.ItemId .. ' 掉落物 BasePrice 应大于 0')
        end
      end
    end
  end)

  it('5-18 精英与首领的逃跑倒计时与鱼种表 EscapeSec（180 / 300 秒）同源', function()
    for _, zone_id in ipairs(ZONE_ORDER) do
      local z = grouped[zone_id]
      local elite = z.elite[1]
      local boss = z.boss[1]
      assert.are.equal(180, GameCfg.Fish[elite.Id].EscapeSec)
      assert.are.equal(300, GameCfg.Fish[boss.Id].EscapeSec)

      local now = 1000
      local elite_snap = FishSnapshot.fish_row({
        Id = 'live-elite-' .. zone_id,
        fish_id = elite.Id,
        zone_id = zone_id,
        State = 'combat',
        flee_at = now + GameCfg.Fish[elite.Id].EscapeSec,
        carrier = { Health = elite.Health, Position = { x = 0, y = 0, z = 0 } },
      })
      assert.are.equal(180, elite_snap.flee_sec)
      assert.are.equal(now + 180, elite_snap.flee_at)

      local boss_snap = FishSnapshot.fish_row({
        Id = 'live-boss-' .. zone_id,
        fish_id = boss.Id,
        zone_id = zone_id,
        State = 'combat',
        flee_at = now + GameCfg.Fish[boss.Id].EscapeSec,
        carrier = { Health = boss.Health, Position = { x = 0, y = 0, z = 0 } },
      })
      assert.are.equal(300, boss_snap.flee_sec)
      assert.are.equal(now + 300, boss_snap.flee_at)
    end
  end)
end)
