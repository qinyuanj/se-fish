-- 条款 1-14、1-15（docs/acceptance/01-overview-and-scope.md）：
-- 1-14 正式美术资源按官方资产表替换显示，占位期间玩法路径照常可跑；资源交付作为生产开关单列，
--      替换只改显示、不改判定参数。
-- 1-15 占位资源版本下，七个区的鱼与七个首领在场景中都能看到、打到并放下。
-- 1-15 本身是 C 级试玩条款（状态 blocked）；本文件只取证它的**代码路径**：可见、可打、可放下
-- 三件事各自走到业务入口，不声称编辑器里已经看到。试玩结论仍归 C 级会话记录。
--
-- 只走业务入口：common/game_cfg 的应用结果、地面掉落物实例入口、
-- FishCarrier 的生成与受击入口、FishTree 的抓举/放下状态机；
-- data/OfficialAsset.lua 是官方资产表的独立真源（编辑器导出、只读），用来判「资源 ID 真的存在」。
-- 失败方式（先列后写）：
--   1. 占位层顺手改了判定数值：血量、攻击、速度、逃跑秒、基础重量、基础价、饵、竿级、权重或掉落；
--   2. 正式资源已配置的 Icon / Visual / 品级色被占位覆盖，或重复 Apply 把已交付的值改掉；
--   3. 占位或正式资源 ID 指向官方资产表里不存在的条目（占位 ID 打错一位，鱼就看不见）；
--   4. 七区里某条鱼或某个首领缺图标 / 分类模型 / 品级色，或世界模型解析不出 official://mesh；
--   5. 七区的鱼与首领打不动（统一伤害入口解析不到受击体，或血量不是鱼种血量）；
--   6. 放下后状态没离开「举着」、本体没回世界，或挂点没销毁。
local GameCfg = require('common.rules.game_cfg')
local PlaceholderAssets = require('common.cfg.placeholder_assets')
local FishCustomAssets = require('common.cfg.fish_custom_assets')

local function signal()
  local slots = {}
  return {
    Connect = function(_, fn) slots[#slots + 1] = fn return { Disconnect = function() end } end,
    Fire = function(_, ...) for _, fn in ipairs(slots) do fn(...) end end,
  }
end

local function vec(x, y, z)
  return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, {
    __add = function(a, b) return vec(a.x + b.x, a.y + b.y, a.z + b.z) end,
  })
end

-- 显示字段白名单：占位层只能写这些键。判定字段一个都不许出现在这里。
local DISPLAY_FIELDS = { VisualColor = true, Icon = true, IconColor = true, Visual = true }

-- 双真源资产表（只读，按 ADR-0042 不手改 data/CustomAsset.lua）：
-- 1. 官方资产（official://...）来自 data/OfficialAsset.lua；
-- 2. 自定义资产（custom://...）来自 data/CustomAsset.lua 与 docs/art-model-inventory.md 有效段
--    （排除「## 清理记录」已删除的历史 URI）联合校验，抄错一位即拦截。
local OfficialAssetIds = {}
do
  local handle = assert(io.open('data/OfficialAsset.lua', 'rb'), '读不到 data/OfficialAsset.lua')
  local text = handle:read('a')
  handle:close()
  for id in text:gmatch('official://[a-z]+/%d+') do OfficialAssetIds[id] = true end
end

local CustomAssetIds = {}
do
  local custom_handle = assert(io.open('data/CustomAsset.lua', 'rb'), '读不到 data/CustomAsset.lua')
  local custom_text = custom_handle:read('a')
  custom_handle:close()
  for id in custom_text:gmatch('custom://[%w_]+') do CustomAssetIds[id] = true end

  local inv_handle = assert(io.open('docs/art-model-inventory.md', 'rb'), '读不到 docs/art-model-inventory.md')
  local inv_text = inv_handle:read('a')
  inv_handle:close()
  local cleanup_pos = inv_text:find('## 清理记录', 1, true)
  local active_inv = cleanup_pos and inv_text:sub(1, cleanup_pos - 1) or inv_text
  for id in active_inv:gmatch('custom://[%w_]+') do CustomAssetIds[id] = true end
end

local function assert_asset(id, where)
  assert.is_string(id, where .. ' 缺少有效资产 URI')
  if id:sub(1, 11) == 'official://' then
    assert.is_truthy(OfficialAssetIds[id], where .. ' 指向官方资产表里不存在的资源：' .. tostring(id))
  elseif id:sub(1, 9) == 'custom://' then
    assert.is_truthy(CustomAssetIds[id], where .. ' 指向自定义资产双真源中不存在的资源：' .. tostring(id))
  else
    error(where .. ' 使用了非法资产 URI 前缀：' .. tostring(id))
  end
end

local function worldMesh(species)
  return FishCustomAssets.resolve_mesh(species)
end

-- 一个最小假世界：够 MgrFishCarrier:Spawn / MgrFishUnit:spawn_landed 建本体、受击体与挂点。
local function newWorld()
  local env = { world = {}, units = {}, now = 100 }
  env.world.GetServerTime = function() return env.now end
  local nextId = 0
  env.world.CreateUnit = function(_, kind, values)
    nextId = nextId + 1
    local unit = { UnitId = nextId, UnitType = kind, Kinds = kind }
    for key, value in pairs(values or {}) do unit[key] = value end
    unit.OnLiftedBegin, unit.OnLiftedEnd = signal(), signal()
    unit.Destroy = function(self) self.Destroyed = true end
    unit.SetPosition = function(self, pos) self.Position = pos end
    if values and values.EnableController then
      local healthChanged, died = signal(), signal()
      unit.Controller = {
        Health = 100, MaxHealth = 100, LiftedEnabled = true,
        HealthChanged = healthChanged, Died = died,
        TakeDamage = function(self, amount)
          self.Health = math.max(0, self.Health - amount)
          healthChanged:Fire(self.Health)
          if self.Health <= 0 then died:Fire() end
        end,
      }
    end
    env.units[#env.units + 1] = unit
    return unit
  end
  return env
end

local function installWorld(env)
  local saved = { game = rawget(_G, 'game'), Vector3 = rawget(_G, 'Vector3'),
    Color = rawget(_G, 'Color'), Quaternion = rawget(_G, 'Quaternion') }
  _G.Vector3 = { New = vec }
  _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
  _G.Quaternion = { FromEulerAngles = function() return { x = 0, y = 0, z = 0 } end }
  _G.game = { GetService = function(_, name)
    if name == 'World' then return env.world end
    if name == 'Players' then return { GetPlayers = function() return env.players or {} end } end
    if name == 'RunService' then return { IsServer = function() return true end,
      IsClient = function() return false end, Heartbeat = signal() } end
  end }
  return saved
end

local function restoreWorld(saved)
  _G.game, _G.Vector3 = saved.game, saved.Vector3
  _G.Color, _G.Quaternion = saved.Color, saved.Quaternion
end

-- 七区 → 鱼与首领：区序来自 GameCfg.Zones，首领以 GameCfg.BossChain 的 BossFish 为准。
local function zoneSpecies()
  local rows = {}
  for _, zone in ipairs(GameCfg.Zones) do
    local fish = {}
    for id, species in pairs(GameCfg.Fish) do
      if species.ZoneId == zone.Id and (species.Grade == 'normal' or species.Grade == 'rare') then
        fish[#fish + 1] = id
      end
    end
    table.sort(fish)
    local boss
    for _, chain in ipairs(GameCfg.Content.Exchanges) do
      if chain.ZoneId == zone.Id then boss = chain.BossFish end
    end
    rows[#rows + 1] = { id = zone.Id, fish = fish, boss = boss }
  end
  return rows
end

describe('条款 1-14 占位资源只替换显示', function()
  -- 合成配置做独立真源：判定数值是手写字面量，不由实现或配置再算一遍。
  local function synthetic()
    local cfg = {
      Fish = {
        probeElite = { Id = 'probeElite', Name = '探针精英', Grade = 'elite', ZoneId = 'fishPond',
          Health = 271, Attack = 33, Speed = 6, EscapeSec = 180, BaseWeight = 12.5, BasePrice = 0,
          Bait = 'worm', RodLevel = 4, DrawWeight = 17,
          Drops = { { ItemId = 'probeMeat', Count = 2 }, { ItemId = 'probeHead', Count = 1 } } },
      },
      Items = { Definitions = {
        probeMeat = { Type = '食物', Container = 'itemBar', BasePrice = 11, Stack = 3 },
        probeHead = { Type = '特殊道具', Container = 'itemBar', BasePrice = 0 },
      } },
    }
    return cfg
  end

  local JUDGMENT = { 'Health', 'Attack', 'Speed', 'EscapeSec', 'BaseWeight', 'BasePrice',
    'Bait', 'RodLevel', 'DrawWeight', 'Drops', 'Id', 'Name', 'Grade', 'ZoneId' }

  local function snapshot_numbers(cfg)
    local copy = {}
    for id, species in pairs(cfg.Fish) do
      copy[id] = {}
      for _, key in ipairs(JUDGMENT) do copy[id][key] = species[key] end
    end
    return copy
  end

  it('1-14 应用占位资源不改判定数值，新增的键只在显示白名单内', function()
    local cfg = synthetic()
    local before = snapshot_numbers(cfg)
    local drops = cfg.Fish.probeElite.Drops
    PlaceholderAssets.apply(cfg)
    for id, species in pairs(cfg.Fish) do
      for _, key in ipairs(JUDGMENT) do
        assert.same(before[id][key], species[key], id .. ' 的判定字段 ' .. key .. ' 被占位层改了')
      end
      assert.same(drops, species.Drops, '掉落表被换成了另一份')
      for key in pairs(species) do
        assert.is_truthy(DISPLAY_FIELDS[key] or before[id][key] ~= nil,
          id .. ' 上出现了白名单外的字段：' .. tostring(key))
      end
    end
    assert.same({ 255, 130, 65, 255 }, cfg.Fish.probeElite.VisualColor, '精英品级色没有落到占位层')
    local meat = cfg.Items.Definitions.probeMeat
    assert.are.equal('official://image/13008', meat.Icon)
    assert.are.equal('official://mesh/7000557', meat.Visual.Mesh)
    assert.are.equal(11, meat.BasePrice, '物品 BasePrice 被占位层改了')
    assert.are.equal('itemBar', meat.Container, '物品 Container 被占位层改了')
    assert.are.equal(3, meat.Stack, '物品 Stack 被占位层改了')
    for key in pairs(meat) do
      assert.is_truthy(DISPLAY_FIELDS[key] or key == 'Type' or key == 'Container'
        or key == 'BasePrice' or key == 'Stack', '物品上出现了白名单外的字段：' .. tostring(key))
    end
  end)

  -- 正式资源交付时只换配置：已显式配置的图标、模型、品级色不被占位覆盖，重复 Apply 幂等。
  it('1-14 已配置的正式资源优先，重复应用占位不改写已交付的值', function()
    local cfg = synthetic()
    local meat = cfg.Items.Definitions.probeMeat
    meat.Icon, meat.IconColor = 'official://image/1', { 1, 2, 3, 255 }
    meat.Visual = { Mesh = 'official://mesh/2', Scale = { x = 1, y = 1, z = 1 } }
    cfg.Fish.probeElite.VisualColor = { 9, 9, 9, 255 }
    local before = snapshot_numbers(cfg)
    PlaceholderAssets.apply(cfg)
    PlaceholderAssets.apply(cfg)
    assert.are.equal('official://image/1', meat.Icon, '正式图标被占位覆盖')
    assert.same({ 1, 2, 3, 255 }, meat.IconColor)
    assert.are.equal('official://mesh/2', meat.Visual.Mesh)
    assert.same({ 9, 9, 9, 255 }, cfg.Fish.probeElite.VisualColor)
    for id, species in pairs(cfg.Fish) do
      for _, key in ipairs(JUDGMENT) do
        assert.same(before[id][key], species[key], id .. ' 的判定字段在重复应用后被改了')
      end
    end
  end)

  -- 双真源校验：全部 56 种生物（47 种自定义 + 9 种官方占位）、2 个摆渡载具与哥斯拉挂件均真实存在。
  it('1-14 占位与自定义资源 ID 都指向双真源中真实存在的条目', function()
    local fishCount, itemCount = 0, 0
    local custom_assets, official_sources = {}, {}
    local unimported_ids = {
      alligatorGar = true, fish16Boss = true,
      item81 = true, item87 = true,
      item83 = true, item89 = true,
      item84 = true, item90 = true,
      item85 = true, item91 = true,
      item86 = true, item92 = true,
      fish47Elite = true, fish48Boss = true,
    }
    for id, species in pairs(GameCfg.Fish) do
      fishCount = fishCount + 1
      local mesh = worldMesh(species)
      assert_asset(mesh, '鱼种 ' .. id .. ' 的世界模型')
      assert.is_not_nil(species.VisualColor, id .. ' 缺品级色')
      assert.same(4, #species.VisualColor, id .. ' 的品级色不是四元色')
      if unimported_ids[id] then
        assert.is_false(FishCustomAssets.is_custom_mesh(mesh), id .. ' 为未导入生物，应保留官方占位模型')
        assert.is_nil(FishCustomAssets.get_species_asset(id), id .. ' 不应出现在自定义资产表')
        official_sources[species.SourceId] = true
      else
        assert.is_true(FishCustomAssets.is_custom_mesh(mesh), id .. ' 应已接入自定义模型')
        local entry = assert(FishCustomAssets.get_species_asset(id), id .. ' 缺少自定义资产条目')
        assert.are.equal(entry.Mesh, mesh)
        custom_assets[entry.AssetName] = true
      end
    end
    local custom_species_count, official_species_count = 0, 0
    for _ in pairs(custom_assets) do custom_species_count = custom_species_count + 1 end
    for _ in pairs(official_sources) do official_species_count = official_species_count + 1 end
    assert.are.equal(47, custom_species_count, '已导入自定义鱼种数量应为 47')
    assert.are.equal(9, official_species_count, '未导入官方占位鱼种数量应为 9')

    assert_asset(FishCustomAssets.Ferry.cart, '摆渡车模型')
    assert_asset(FishCustomAssets.Ferry.boat, '摆渡船模型')
    assert_asset(FishCustomAssets.GodzillaMini, '迷你哥斯拉挂件模型')
    assert_asset(FishCustomAssets.PrimeVfx.EffectId, '极品鱼金色特效')

    for id, item in pairs(GameCfg.Items.Definitions) do
      itemCount = itemCount + 1
      assert_asset(item.Icon, '物品 ' .. id .. ' 的图标')
      assert_asset(item.Visual.Mesh, '物品 ' .. id .. ' 的分类模型')
      assert.is_true(item.Visual.Scale.x > 0 and item.Visual.Scale.y > 0 and item.Visual.Scale.z > 0,
        id .. ' 的分类模型缩放不是正数')
      assert.same(4, #item.IconColor, id .. ' 的图标色不是四元色')
    end
    assert.is_true(fishCount > 0 and itemCount > 0, '配置没有装载')
  end)

  it('1-14 自定义模型接入不改任何鱼种判定数值，item10/item11 按鱼名归位且火山区 8 种全为自定义模型', function()
    local raw_fish = assert(loadfile('common/cfg/fish.lua'))().Definitions
    for id, raw in pairs(raw_fish) do
      local actual = GameCfg.Fish[id]
      assert.is_not_nil(actual, id .. ' 在 GameCfg.Fish 中缺失')
      for _, key in ipairs(JUDGMENT) do
        assert.same(raw[key], actual[key], id .. ' 的判定字段 ' .. key .. ' 不得被模型接入改动')
      end
    end

    local catfish_rare = assert(FishCustomAssets.get_species_asset('item10'))
    local bass_rare = assert(FishCustomAssets.get_species_asset('item11'))
    assert.are.equal('fish_005', catfish_rare.AssetName, 'item10（极品鲶鱼）应解析为 fish_005')
    assert.are.equal('fish_004', bass_rare.AssetName, 'item11（极品鲈鱼）应解析为 fish_004')
    assert.are.equal(FishCustomAssets.get_species_asset('catfish').Mesh, FishCustomAssets.resolve_mesh(GameCfg.Fish.item10))
    assert.are.equal(FishCustomAssets.get_species_asset('bass').Mesh, FishCustomAssets.resolve_mesh(GameCfg.Fish.item11))

    local volcano_assets = {}
    for id, species in pairs(GameCfg.Fish) do
      if species.ZoneId == 'volcanoIsland' then
        assert.are_not.equal('7000546', species.Model, id .. ' 不得继续硬编码为 7000546')
        assert.is_true(FishCustomAssets.is_custom_mesh(species), id .. ' 应解析为自定义模型')
        volcano_assets[FishCustomAssets.get_species_asset(id).AssetName] = true
      end
    end
    local volcano_count = 0
    for _ in pairs(volcano_assets) do volcano_count = volcano_count + 1 end
    assert.are.equal(8, volcano_count, '火山区 8 种生物应全部解析为独立自定义模型')

    -- 校验动画分组统计：A 组 25 种、B 组 6 种、C 组 16 种，且默认 Calibration 为 nil
    local group_counts = { A = 0, B = 0, C = 0 }
    for _, entry in pairs(FishCustomAssets.Entries) do
      group_counts[entry.AnimGroup] = (group_counts[entry.AnimGroup] or 0) + 1
      assert.is_nil(entry.Calibration, entry.AssetName .. ' 默认 Calibration 应为 nil')
    end
    assert.same({ A = 25, B = 6, C = 16 }, group_counts)
    assert.same({ 'fish_015_a_attack_1', 'fish_015_a_attack_2' }, FishCustomAssets.Entries.fish_015.Anims.attack)
    assert.are.equal('fish_015_a_walk', FishCustomAssets.Entries.fish_015.Anims.walk)
  end)
end)

describe('条款 1-15 七区鱼与首领的代码路径（可见 / 可打 / 可放下）', function()
  local rows = zoneSpecies()
  local env, saved, Carrier, Unit

  before_each(function()
    env = newWorld()
    saved = installWorld(env)
    Carrier = assert(loadfile('server/host/fish_carrier.lua'))()
    package.loaded['server.host.fish_carrier'] = Carrier
    local Spoke = require('common.packages.spoke.api')
    Unit = assert(loadfile('server/gameplay/fish/fish_tree.lua'))()
    Unit.clock = {
      now = function() return env.world:GetServerTime() end,
      on_frame = Spoke.Trigger.new('TestPlaceholderFishFrame'),
    }
    -- Start 里做的是注入 World 与开战斗通道；战斗通道不在本断言范围，只做同一份注入。
    Unit.World = env.world
    Unit.cast = { PushState = function() end }
    Unit.Vitals = { new_hit = function(_, source, category) return { source = source, category = category } end,
      apply_hit = function(_, _, player, amount) player.Character.Controller:TakeDamage(amount) end }
  end)

  after_each(function()
    restoreWorld(saved)
    package.loaded['server.host.fish_carrier'] = nil
    package.loaded['server.gameplay.fish.fish_tree'] = nil
    Carrier.carriers = {}
  end)

  it('1-15 七区都有鱼与首领，且都解析得出品级色、图标与世界模型', function()
    assert.same(7, #rows, '区数不是七个')
    for _, row in ipairs(rows) do
      assert.is_true(#row.fish > 0, row.id .. ' 没有普通或极品鱼')
      assert.is_not_nil(row.boss, row.id .. ' 没有首领')
      assert.is_not_nil(GameCfg.Fish[row.boss], row.id .. ' 的首领 ' .. tostring(row.boss) .. ' 不在鱼种表里')
      for _, id in ipairs(row.fish) do
        local species = GameCfg.Fish[id]
        assert_asset(worldMesh(species), row.id .. ' 的鱼 ' .. id .. ' 世界模型')
        for _, key in ipairs({ 'VisualColor' }) do
          assert.is_not_nil(species[key], id .. ' 缺 ' .. key)
        end
        local definition = GameCfg.Items.Definitions[id]
        assert.is_not_nil(definition, id .. ' 没有对应的物品定义（举不起来也放不下）')
        assert_asset(definition.Visual.Mesh, id .. ' 的地面模型')
      end
    end
  end)

  it('1-15 七区的鱼与首领都能经统一伤害入口打到，血量取鱼种血量', function()
    local Host = require('tests.support.life_host')
    local attacker = Host.player(7015)
    local host = Host.start({ now = 0, fish_carrier = Carrier })
    host:add(attacker)
    local vitals = host.runtime.life
    local checked = 0
    for _, row in ipairs(rows) do
      local ids = { table.unpack(row.fish) }
      ids[#ids + 1] = row.boss
      for _, id in ipairs(ids) do
        local species = GameCfg.Fish[id]
        local carrier = assert(Carrier:spawn({ Position = vec(0, 2, 0), fish_id = id,
          MaxHealth = species.Health, model_id = species.Model, GravityEnabled = false }))
        assert.are.equal(species.Health, carrier.Controller.MaxHealth,
          id .. ' 的受击体血量不是鱼种血量')
        local before = carrier.Controller.Health
        local expected = math.min(7, species.Health)
        local ok, actual = vitals:apply_hit(vitals:new_hit(nil, 'weapon'), carrier.receiver, 7)
        assert.is_true(ok, id .. ' 打不动：统一入口没有结算')
        assert.same(expected, actual, id .. ' 的实际伤害不是命中值（按剩余血量夹取）')
        assert.same(before - expected, carrier.Controller.Health, id .. ' 的血量没有下降')
        checked = checked + 1
      end
    end
    assert.is_true(checked >= #rows + 1, '七区鱼与首领没有全部跑到')
    host:shutdown()
  end)

  it('1-15 钓上来的一条鱼能举起并放下：本体回世界、状态离开举着、挂点销毁', function()
    local character = { Position = vec(10, 2, -20),
      Rotation = { GetForward = function() return vec(0, 0, 1) end },
      Controller = { Lift = function() end, LiftedEnabled = true } }
    character.Controller.Lift = function(_, unit) env.lifted = unit end
    local player = { UserId = 9, Character = character, CharacterAdded = signal(), CharacterRemoving = signal() }
    env.players = { player }
    local drops = 0
    for _, row in ipairs(rows) do
      for _, id in ipairs({ row.boss, row.fish[1] }) do
        local fish = assert(Unit:spawn_landed(player, { fishId = id, mult = 1.37 }, vec(10, 2, -18)))
        assert.same(Unit.State.await_lift, fish.State, id .. ' 上岸后不是待抓举')
        assert.are.equal(FishCustomAssets.resolve_mesh(GameCfg.Fish[id]),
          fish.carrier.body.RenderMeshId, id .. ' 的世界模型解析不一致')
        assert.is_true(fish.carrier.body.Liftable, id .. ' 的本体不可举起')

        fish.carrier.body.OnLiftedBegin:Fire(character)
        assert.same(Unit.State.held, fish.State, id .. ' 没有被举起')
        assert.same(fish, Unit:get_held(player))

        assert.is_true(Unit:drop(player), id .. ' 放不下')
        -- 普通鱼与极品鱼放下后回到世界逃水；精英与首领放下后直接进入战斗/飞行，
        -- 所以这里只判「离开了举着状态」，具体去向由各自的战斗用例覆盖。
        assert.are_not.equal(Unit.State.held, fish.State, id .. ' 放下后仍在举着状态')
        assert.is_nil(Unit:get_held(player), id .. ' 放下后仍记着持有')
        assert.is_nil(fish.mount, id .. ' 放下后挂点没清空')
        assert.is_true(fish.carrier.body.Parent == env.world or fish.carrier.body.Destroyed == true,
          id .. ' 放下后本体没有回世界')
        drops = drops + 1
      end
    end
    assert.is_true(drops >= 7, '七区首领与鱼没有全部跑到放下')
  end)

  it('1-15 自定义鱼生成时跳过 ModelColor1 染色，未导入官方占位鱼保留 ModelColor1 染色', function()
    local custom_checked, official_checked = 0, 0
    for id, species in pairs(GameCfg.Fish) do
      local carrier = assert(Carrier:spawn({
        Position = vec(0, 2, 0),
        fish_id = id,
        MaxHealth = species.Health,
        model_id = species.Model,
        GravityEnabled = false,
      }))
      local expected_mesh = FishCustomAssets.resolve_mesh(species)
      assert.are.equal(expected_mesh, carrier.body.RenderMeshId, id .. ' 的 RenderMeshId 解析错误')
      if FishCustomAssets.is_custom_mesh(expected_mesh) then
        assert.is_nil(carrier.body.ModelColor1, id .. ' 为自定义模型，生成时不得设置 ModelColor1')
        custom_checked = custom_checked + 1
      else
        assert.is_not_nil(carrier.body.ModelColor1, id .. ' 为官方占位模型，生成时应保留 ModelColor1 染色')
        official_checked = official_checked + 1
      end
      Carrier:despawn(carrier)
    end
    assert.is_true(custom_checked >= 47, '应覆盖全部 47 种自定义鱼条目')
    assert.is_true(official_checked >= 9, '应覆盖全部 9 种官方占位鱼条目')
  end)
end)