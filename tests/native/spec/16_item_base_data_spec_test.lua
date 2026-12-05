-- 验收条款 16-01～16-03 / 16-05 / 16-08～16-17（docs/acceptance/16-item-base-data.md）：
-- 覆盖 172 项完整连续编号、四字段完备性、11 类枚举、药水专用使用规则、非食用类别 EatPercent 恒 0、
-- 信物与首领饵特例、改名与统一裁决、common/cfg/items.lua -> GameCfg.Items 投影、source 行号、
-- BasePrice 与个体倍率售价关系、无图标留空、旧 ID 保留与 SourceIdMap 映射。
local ItemsCfg = require('common.cfg.items')
local GameCfg = require('common.rules.game_cfg')
local FishCatch = require('common.rules.fish_catch')
local InventoryStack = require('common.rules.inventory_stack')

local ALLOWED_TYPES = {
  ['食物'] = true,
  ['极品食物'] = true,
  ['鱼饵'] = true,
  ['鱼竿'] = true,
  ['近战武器'] = true,
  ['远程武器'] = true,
  ['爆炸物'] = true,
  ['过关道具'] = true,
  ['属性道具'] = true,
  ['特殊道具'] = true,
  ['自救道具'] = true,
}

local ZERO_EAT_TYPES = {
  ['鱼竿'] = true,
  ['近战武器'] = true,
  ['远程武器'] = true,
  ['爆炸物'] = true,
  ['过关道具'] = true,
  ['属性道具'] = true,
  ['特殊道具'] = true,
  ['自救道具'] = true,
}

describe('条款 16-01～16-03 / 16-05 / 16-08～16-17：物品基础数据', function()
  it('16-01 原物品表完整 172 项，编号 1 到 172 连续无缺号', function()
    local count = 0
    local seen = {}
    for id, item in pairs(ItemsCfg.Definitions) do
      count = count + 1
      assert.is_number(item.SourceId, id .. ' 缺少 SourceId')
      assert.is_nil(seen[item.SourceId], '重复 SourceId：' .. tostring(item.SourceId))
      seen[item.SourceId] = id
    end
    assert.are.equal(172, count)
    for sid = 1, 172 do
      assert.is_not_nil(seen[sid], '缺少物品编号 ' .. sid)
    end
  end)

  it('16-02 每项包含物品名、类别、食用恢复百分比、基础出售价格金币四个字段', function()
    for id, item in pairs(ItemsCfg.Definitions) do
      assert.is_string(item.Name, id .. ' 缺 Name')
      assert.is_true(#item.Name > 0, id .. ' Name 为空')
      assert.is_string(item.Type, id .. ' 缺 Type')
      local eat = item.EatPercent or 0
      assert.is_number(eat, id .. ' EatPercent 非数字')
      assert.is_number(item.BasePrice, id .. ' 缺 BasePrice')
      assert.is_true(item.BasePrice >= 0, id .. ' BasePrice 为负')
    end
  end)

  it('16-03 类别取值严格限定在 11 种合法枚举内且全部出现', function()
    local used = {}
    for id, item in pairs(ItemsCfg.Definitions) do
      assert.is_true(ALLOWED_TYPES[item.Type] == true, id .. ' 出现非法类别：' .. tostring(item.Type))
      used[item.Type] = (used[item.Type] or 0) + 1
    end
    for type_name in pairs(ALLOWED_TYPES) do
      assert.is_true((used[type_name] or 0) > 0, '缺少类别：' .. type_name)
    end
  end)

  it('16-05 药水（加速药水与变大药水）为属性道具，走专用上限规则而不走普通食用', function()
    local speed_key = ItemsCfg.SourceIdMap[168]
    local big_key = ItemsCfg.SourceIdMap[169]
    assert.are.equal('item167', speed_key)
    assert.are.equal('item168', big_key)
    assert.are.equal('加速药水', ItemsCfg.Definitions[speed_key].Name)
    assert.are.equal('变大药水', ItemsCfg.Definitions[big_key].Name)
    assert.are.equal('属性道具', ItemsCfg.Definitions[speed_key].Type)
    assert.are.equal('属性道具', ItemsCfg.Definitions[big_key].Type)
    assert.are.equal(20, GameCfg.Items.PotionLimits[speed_key])
    assert.are.equal(10, GameCfg.Items.PotionLimits[big_key])

    local Host = require('tests.support.life_host')
    local host = Host.start({ now = 0 })
    local player = {
      UserId = 1605,
      Name = 'p1605',
      attrs = {},
      SetAttribute = function(self, k, v) self.attrs[k] = v end,
      CharacterAdded = { Connect = function() return { Disconnect = function() end } end },
      Character = {
        Position = { x = 0, y = 0, z = 0 },
        Size = { y = 2 },
        SetScale = function() end,
        SetAttribute = function() end,
        Controller = {
          Health = 300,
          MaxHealth = 300,
          HealthChanged = { Connect = function() return { Disconnect = function() end } end },
          Died = { Connect = function() return { Disconnect = function() end } end },
          OnReborn = { Connect = function() return { Disconnect = function() end } end },
          TakeDamage = function() end,
          Reborn = function() end,
        },
      },
    }
    host:add(player)
    assert.is_false(host.runtime.life:can_eat(player, speed_key))
    assert.is_false(host.runtime.life:can_eat(player, big_key))
    host:shutdown()
  end)

  it('16-08 鱼竿、武器、爆炸物、过关、属性、特殊、自救道具的食用恢复百分比恒为 0', function()
    for id, item in pairs(ItemsCfg.Definitions) do
      if ZERO_EAT_TYPES[item.Type] then
        assert.are.equal(0, item.EatPercent or 0, id .. ' 非食用类 EatPercent 不为 0')
      end
    end
  end)

  it('16-09 信物与首领饵具有独立特例标记，不能仅凭类别列推断库存或回收行为', function()
    -- 首领饵类别为「鱼饵」，但带有 BossBait=true 且不进普通 bait 袋（Container 为 nil）
    local boss_baits = 0
    local normal_baits = 0
    for _, item in pairs(ItemsCfg.Definitions) do
      if item.Type == '鱼饵' then
        if item.BossBait then
          boss_baits = boss_baits + 1
          assert.is_nil(item.Container, item.Id .. ' 首领饵不应进普通鱼饵容器')
        else
          normal_baits = normal_baits + 1
          assert.are.equal('bait', item.Container, item.Id .. ' 普通鱼饵应进 bait 容器')
        end
      end
    end
    assert.are.equal(7, boss_baits)
    assert.are.equal(7, normal_baits)

    -- 精英与首领信物类别虽为「极品食物」，但由 GameCfg.Content.Exchanges 与 InventoryStack.is_token 专管特例
    local token_count = 0
    for _, chain in ipairs(GameCfg.Content.Exchanges or {}) do
      if chain.EliteToken then
        assert.is_true(InventoryStack.is_token(chain.EliteToken), chain.EliteToken .. ' 应判定为信物')
        assert.are.equal('极品食物', ItemsCfg.Definitions[chain.EliteToken].Type)
        token_count = token_count + 1
      end
      if chain.BossToken then
        assert.is_true(InventoryStack.is_token(chain.BossToken), chain.BossToken .. ' 应判定为信物')
        assert.are.equal('极品食物', ItemsCfg.Definitions[chain.BossToken].Type)
        token_count = token_count + 1
      end
    end
    assert.are.equal(14, token_count)
    -- 普通极品鱼获同样是「极品食物」但不是信物
    assert.is_false(InventoryStack.is_token('item7'))
  end)

  it('16-10 沧龙肉与沧龙头改名为沧龙翅与沧龙尾，售价与恢复比例保持不变', function()
    local wing = ItemsCfg.Definitions[ItemsCfg.SourceIdMap[109]]
    local tail = ItemsCfg.Definitions[ItemsCfg.SourceIdMap[111]]
    assert.are.equal('沧龙翅', wing.Name)
    assert.are.equal('沧龙肉', wing.SourceName)
    assert.are.equal(2000, wing.BasePrice)
    assert.are.equal(50, wing.EatPercent)

    assert.are.equal('沧龙尾', tail.Name)
    assert.are.equal('沧龙头', tail.SourceName)
    assert.are.equal(4000, tail.BasePrice)
    assert.are.equal(50, tail.EatPercent)
  end)

  it('16-11 与 16-12 鹰翅膀与三联鲨鱼头统一写法，其余物品名除裁决条目外不自行改动', function()
    local eagle_wing = ItemsCfg.Definitions[ItemsCfg.SourceIdMap[93]]
    local shark_head = ItemsCfg.Definitions[ItemsCfg.SourceIdMap[64]]
    assert.are.equal('鹰翅膀', eagle_wing.Name)
    assert.are.equal('三联鲨鱼头', shark_head.Name)
    assert.are.equal('三连鲨鱼头', shark_head.SourceName)

    -- 16-12：除显式带 DecisionSource 裁决的条目（三联鲨鱼头、沧龙翅、沧龙尾、虾池/蟹湖船票）外，不得有 SourceName 改名
    local allowed_renamed = {
      [64] = true,  -- 三连鲨鱼头 -> 三联鲨鱼头
      [109] = true, -- 沧龙肉 -> 沧龙翅
      [111] = true, -- 沧龙头 -> 沧龙尾
      [146] = true, -- 虾池车票 -> 虾池船票（GLOSSARY.md#船票）
      [147] = true, -- 蟹湖车票 -> 蟹湖船票（GLOSSARY.md#船票）
    }
    for id, item in pairs(ItemsCfg.Definitions) do
      if item.SourceName ~= nil then
        assert.is_true(
          allowed_renamed[item.SourceId] == true,
          id .. ' 出现未授权改名：' .. tostring(item.SourceName) .. ' -> ' .. tostring(item.Name)
        )
        assert.is_string(item.DecisionSource, id .. ' 改名缺少 DecisionSource 裁决来源')
      end
    end
  end)

  it('16-13 common/cfg/items.lua 与 GameCfg.Items 逐条对应，172 条 SourceId 一一对齐', function()
    local projected_count = 0
    for key, def in pairs(GameCfg.Items.Definitions) do
      projected_count = projected_count + 1
      local raw = ItemsCfg.Definitions[key]
      assert.is_not_nil(raw, 'GameCfg.Items 存在源表没有的键：' .. key)
      assert.are.equal(raw.SourceId, def.SourceId)
      assert.are.equal(raw.Name, def.Name)
      assert.are.equal(raw.BasePrice, def.BasePrice)
    end
    assert.are.equal(172, projected_count)
    for sid = 1, 172 do
      local key = GameCfg.Items.SourceIdMap[sid]
      assert.are.equal(ItemsCfg.SourceIdMap[sid], key)
      assert.are.equal(sid, GameCfg.Items.Definitions[key].SourceId)
    end
  end)

  it('16-14 每条记录的 source 字段记录源表物理行号（含表头，物品表!R2..R173）', function()
    for id, item in pairs(ItemsCfg.Definitions) do
      local expected_row = item.SourceId + 1
      assert.are.equal('物品表!R' .. expected_row, item.source, id .. ' source 行号不匹配')
    end
  end)

  it('16-15 BasePrice 仅为回收价，鱼获实际售价按 BasePrice 乘个体倍率计算', function()
    local bass = GameCfg.Items.Definitions.bass
    assert.are.equal(6, bass.BasePrice)
    assert.are.equal(6, FishCatch.price(bass, 1.0))
    assert.are.equal(9, FishCatch.price(bass, 1.5))
    assert.are.equal(12, FishCatch.price(bass, 2.0))
    assert.is_true(FishCatch.price(bass, 1.5) > bass.BasePrice)
  end)

  it('16-16 无图标物品图标字段留空，已配图标均指向合法 official://image/ 资产', function()
    -- 读取未经过 game_cfg 默认图标回退修饰的原始物品表，验证无图标项在表内留空不编造假路径
    local raw_items = assert(loadfile('common/cfg/items.lua'))()
    local empty_count, valid_count = 0, 0
    for id, item in pairs(raw_items.Definitions) do
      if item.Icon == nil then
        empty_count = empty_count + 1
      else
        assert.is_string(item.Icon, id .. ' Icon 不是字符串')
        assert.is_truthy(item.Icon:match('^official://image/%d+$'), id .. ' Icon 资产格式非法：' .. item.Icon)
        valid_count = valid_count + 1
      end
    end
    assert.is_true(empty_count > 0, '预期原始表存在尚未分配图标的留空项')
    assert.is_true(valid_count > 0, '预期存在已分配官方图标的项')
  end)

  it('16-17 旧物品 ID 保留，新 ID 为 item+编号，SourceIdMap 正确处理 165 安倍切偏移', function()
    -- 历史具名旧 ID 保留
    assert.is_not_nil(ItemsCfg.Definitions.tilapia)
    assert.is_not_nil(ItemsCfg.Definitions.starterRod)
    assert.is_not_nil(ItemsCfg.Definitions.shrimpTicket)
    assert.is_not_nil(ItemsCfg.Definitions.abeShotgun)
    assert.are.equal(165, ItemsCfg.Definitions.abeShotgun.SourceId)

    -- 166..172 通过 SourceIdMap 正确映射（不依赖硬拼 'item'..SourceId）
    assert.are.equal('abeShotgun', ItemsCfg.SourceIdMap[165])
    assert.are.equal('item165', ItemsCfg.SourceIdMap[166])
    assert.are.equal('item171', ItemsCfg.SourceIdMap[172])
    assert.are.equal('肾上腺素', ItemsCfg.Definitions[ItemsCfg.SourceIdMap[172]].Name)

    -- 所有非旧 ID 均符合 item<数字> 约定
    for id, item in pairs(ItemsCfg.Definitions) do
      assert.are.equal(id, ItemsCfg.SourceIdMap[item.SourceId])
    end
  end)
end)
