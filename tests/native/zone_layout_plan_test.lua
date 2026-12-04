local Fixtures = require('tests.support.zone_fixtures')
local Engine = require('tests.support.engine_double')
local ZoneMarkers = require('common.rules.zone_markers')
local ZoneScanner = require('server.host.zone_scanner')

local function findChild(parent, name)
  return parent:FindFirstChild(name)
end

local function resolve(world, cfg)
  return ZoneMarkers.resolve_from_catalog(ZoneScanner.scan(world), cfg)
end

describe('#164 场景标记读取合同', function()
  it('七区几何、17 个鱼饵点和六条航线来自同一快照', function()
    local cfg, snap = Fixtures.load()
    assert.is_true(snap.ready)
    assert.are.equal(17, #snap.BaitSpots)
    assert.are.equal(7, #cfg.Zones)
    assert.are.equal(6, #snap.ferry_routes)
    for index, zone in ipairs(cfg.Zones) do
      local scene = snap.Zones[zone.Id]
      assert.are.equal('resolved', scene.State)
      assert.are.equal(index == 1 and 5 or 2, #scene.BaitSpots.positions)
      assert.is_true(#scene.Waters > 0)
      assert.is_nil(scene.land)
      for _, water in ipairs(scene.Waters) do
        assert.are.equal(zone.Id, water.ZoneId)
        assert.are.equal(snap.Casting[zone.WaterId], snap.Casting[water.Id])
      end
    end
    for index, route in ipairs(snap.ferry_routes) do
      assert.same(snap.Zones[cfg.Zones[index + 1].Id].SafePoint, route.Outbound.destination)
      assert.same(snap.Zones[cfg.Zones[index].Id].SafePoint, route.Return.destination)
    end
  end)

  it('缺失标记明确失败且不发布半成品', function()
    local cfg = Fixtures.load()
    local world = Fixtures.World()
    local ferry = Engine.children(findChild(findChild(world, '01 鱼塘'), '摆渡'))
    for index, unit in ipairs(ferry) do
      if unit.Name == 'Z1_Safe' then table.remove(ferry, index) break end
    end
    assert.error_matches(function() resolve(world, cfg) end, 'Z1_Safe', nil, true)
    assert.is_nil(cfg.Zones[1].Scene)
    assert.is_nil(ZoneMarkers.ready)
  end)

  it('末条航线缺标记时航线与快照都不发布', function()
    local cfg = Fixtures.load()
    local destination = cfg.Ferry.Routes[1].Outbound.destination
    local world = Fixtures.World()
    local ferry = Engine.children(findChild(findChild(world, '07 火山岛'), '摆渡'))
    for index, unit in ipairs(ferry) do
      if unit.Name == 'Z7_FerryReturn' then table.remove(ferry, index) break end
    end
    assert.error_matches(function() resolve(world, cfg) end, 'Z7_FerryReturn', nil, true)
    assert.are.equal(destination, cfg.Ferry.Routes[1].Outbound.destination)
    assert.is_nil(ZoneMarkers.ready)
    assert.is_nil(ZoneMarkers.Zones)
  end)

  it('标记摆在别的区或越出本区边界明确失败', function()
    local cfg = Fixtures.load()
    local world = Fixtures.World()
    local grill = findChild(findChild(findChild(world, '03 蟹湖'), '设施'), 'Z3_Grill')
    local facilities = Engine.children(findChild(findChild(world, '03 蟹湖'), '设施'))
    for index, unit in ipairs(facilities) do
      if unit == grill then table.remove(facilities, index) break end
    end
    local other = Engine.children(findChild(findChild(world, '04 树林岛'), '设施'))
    other[#other + 1] = grill
    assert.error_matches(function() resolve(world, cfg) end, '不在所属区', nil, true)

    world = Fixtures.World()
    local lottery = findChild(findChild(findChild(world, '02 虾池'), '设施'), 'Z2_Lottery')
    lottery.Position = { x = -10000, y = 0, z = 0 }
    assert.error_matches(function() resolve(world, cfg) end, '越出本区边界', nil, true)
  end)

  it('其他区出现同名单位也算重名', function()
    local cfg = Fixtures.load()
    local world = Fixtures.World()
    local decor = Engine.children(findChild(findChild(world, '05 沙滩岛'), '设施'))
    decor[#decor + 1] = Engine.Unit({ Name = 'Z3_Grill', Position = { x = 0, y = 0, z = 0 } })
    assert.error_matches(function() resolve(world, cfg) end, '重名', nil, true)
  end)

  it('重名标记明确失败', function()
    local cfg = Fixtures.load()
    local world = Fixtures.World()
    local ferry = findChild(findChild(world, '01 鱼塘'), '摆渡')
    local safe = findChild(ferry, 'Z1_Safe')
    local children = Engine.children(ferry)
    children[#children + 1] = safe
    assert.error_matches(function() resolve(world, cfg) end, '重名', nil, true)
  end)

  for _, bad in ipairs({ 0, -1, math.huge, 0 / 0 }) do
    it('非法水域尺寸明确失败: ' .. tostring(bad), function()
      local cfg = Fixtures.load()
      local world = Fixtures.World()
      local water = findChild(findChild(findChild(world, '01 鱼塘'), '水域'), 'Z1_Water1')
      local size = water.Size
      Engine.set_size(water, { x = bad, y = size.y, z = size.z })
      assert.error_matches(function() resolve(world, cfg) end, '尺寸非法', nil, true)
    end)
  end

  it('水域重叠明确失败，主鱼表绑定不随附加标记排序漂移', function()
    local cfg = Fixtures.load()
    local world = Fixtures.World()
    local waters = findChild(findChild(world, '01 鱼塘'), '水域')
    local primary = findChild(waters, 'Z1_Water1')
    local extra = findChild(waters, 'Z1_Water2')
    extra.Position = { x = primary.Position.x, y = primary.Position.y, z = primary.Position.z }
    assert.error_matches(function() resolve(world, cfg) end, '水域重叠', nil, true)
  end)

  it('静态配置没有区域坐标，解析不改写 GameCfg 且飞行兜底边界取首区', function()
    package.loaded['common.rules.game_cfg'] = nil
    local bare = require('common.rules.game_cfg')
    assert.is_nil(bare.Zones[1].Scene)
    assert.are.equal(0, #bare.Water.Zones)
    assert.are.equal(0, #bare.BaitSpots.Spots)
    assert.is_nil(bare.Ability.Flight.FallbackBounds)
    local snap = Fixtures.snapshot(bare)
    assert.is_nil(bare.Zones[1].Scene)
    assert.same(snap.Zones[bare.Zones[1].Id].Boundary.MinX, snap.FallbackBounds.MinX)
    assert.same(snap.Zones[bare.Zones[1].Id].Boundary.MaxZ, snap.FallbackBounds.MaxZ)
  end)
end)
