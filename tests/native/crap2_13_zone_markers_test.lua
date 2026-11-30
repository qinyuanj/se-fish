-- CRAP 切片 13：ZoneMarkers 两套目录（世界扫描 catalog / 只读几何 catalogBaked）的错误面。
-- 失败方式先列：
--   1. 只读几何表缺失或形状不对时没按原消息报错（两条消息各归各表）；
--   2. 某区几何行缺失时不再报「区域目录缺失」，改名或漏报区号；
--   3. 某区水域行缺失时崩在 ipairs(nil) 上，而不是按「区域水域缺失」阻断；
--   4. 重名不再阻断（目录拆成 add_count + make_unique 之后计数口径最容易漏）；
--   5. 世界扫描侧缺名 / 重名 / 缺目录三条消息被拆坏。
-- 断言只压消息文本与失败事实，不复制内部结构（目录内部形状不是契约）。
local ZoneMarkers = require('common.zone_markers')
local GameCfg = require('common.game_cfg')
local SceneGeometry = require('common.cfg.scene_geometry')
local SceneWaterGeometry = require('common.cfg.scene_water_geometry')

local function error_of(fn)
  local ok, err = pcall(fn)
  assert.is_false(ok, '本应报错却通过了')
  return tostring(err)
end

local function assert_message(message, expected)
  assert.is_not_nil(message:find(expected, 1, true), '消息应包含「' .. expected .. '」，实际是「' .. message .. '」')
end

-- 只读几何表按「表级共享、区级替换」拷一份，避免污染 SceneGeometry 本身。
local function clone_geom(mutate)
  local geom = { zones = {} }
  for index, zone in ipairs(SceneGeometry.zones) do geom.zones[index] = zone end
  mutate(geom)
  return geom
end

local function clone_water(mutate)
  local water = { zones = {} }
  for index, rows in ipairs(SceneWaterGeometry.zones) do water.zones[index] = rows end
  mutate(water)
  return water
end

local function rows_of(index)
  local rows = {}
  for offset, row in ipairs(SceneWaterGeometry.zones[index]) do rows[offset] = row end
  return rows
end

describe('ZoneMarkers 目录错误面（crap2_13）', function()
  it('只读几何表缺失或形状不对时，两条消息各归各表', function()
    assert_message(error_of(function() ZoneMarkers.resolve_baked(GameCfg, 'geom', SceneWaterGeometry) end),
      '只读场景几何表缺失或非法: common.cfg.scene_geometry')
    assert_message(error_of(function() ZoneMarkers.resolve_baked(GameCfg, { zones = 'x' }, SceneWaterGeometry) end),
      '只读场景几何表缺失或非法: common.cfg.scene_geometry')
    -- 注意 0 为真值：走的是「传了但不是表」，false / nil 会落回内置几何表
    assert_message(error_of(function() ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, 0) end),
      '只读水域几何表缺失或非法: common.cfg.scene_water_geometry')
    assert_message(error_of(function() ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, { zones = 0 }) end),
      '只读水域几何表缺失或非法: common.cfg.scene_water_geometry')
  end)

  it('某个区在只读几何表里缺行时按原消息阻断，且报的是区名不是区号', function()
    local geom = clone_geom(function(copy) copy.zones[3] = nil end)
    assert_message(error_of(function() ZoneMarkers.resolve_baked(GameCfg, geom) end), '区域目录缺失: 03 蟹湖')
    local other = clone_geom(function(copy) copy.zones[7] = 0 end)
    assert_message(error_of(function() ZoneMarkers.resolve_baked(GameCfg, other) end), '区域目录缺失: 07 火山岛')
  end)

  it('某个区的水域行缺失时落回空目录并按「区域水域缺失」阻断', function()
    local water = clone_water(function(copy) copy.zones[1] = nil end)
    assert_message(error_of(function() ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, water) end),
      '区域水域缺失: 01 鱼塘')
  end)

  it('水域行里混入非水域名字时不会被当成水域，但重名照样阻断', function()
    local water = clone_water(function(copy)
      local rows = rows_of(1)
      -- 非水域名（前缀不符）落进名字目录，与边界墙同名 → 计数 2 → 重名阻断
      rows[#rows + 1] = { 'Z1_BoundaryWest', 0, 0, 0, 1, 1, 1 }
      copy.zones[1] = rows
    end)
    assert_message(error_of(function() ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, water) end),
      '区域标记重名: Z1_BoundaryWest x2')
  end)

  it('世界扫描侧缺名 / 重名 / 缺目录三条消息不变', function()
    local function world_of(names, children)
      local units = {}
      for _, name in ipairs(names) do units[#units + 1] = { Name = name } end
      return {
        GetDescendants = function() return units end,
        FindFirstChild = function(_, name) return (children or {})[name] end,
      }
    end
    local zoneNames = { '01 鱼塘', '02 虾池', '03 蟹湖', '04 树林岛', '05 沙滩岛', '06 礁石岛', '07 火山岛' }
    -- 区目录齐备（空目录即可）：唯一性检查跑在找目录之前，缺目录会抢在缺名前报错，
    -- 所以前两个用例必须先把目录给足，才能走到第 7 区 / 第 3 区的重复名判定。
    local folders = {}
    for _, name in ipairs(zoneNames) do
      folders[name] = { GetDescendants = function() return {} end }
    end

    -- 缺名：只给 6 个区名（目录给足，直到第 7 区才缺名）
    local missing = {}
    for index = 1, 6 do missing[index] = zoneNames[index] end
    assert_message(error_of(function() ZoneMarkers.resolve(world_of(missing, folders), GameCfg) end),
      '区域标记缺失: 07 火山岛')

    -- 重名：同一区名出现两次
    local duplicated = {}
    for index, name in ipairs(zoneNames) do duplicated[index] = name end
    duplicated[#duplicated + 1] = '03 蟹湖'
    assert_message(error_of(function() ZoneMarkers.resolve(world_of(duplicated, folders), GameCfg) end),
      '区域标记重名: 03 蟹湖 x2')

    -- 缺目录：名字齐了但 FindFirstChild 找不到区目录
    assert_message(error_of(function() ZoneMarkers.resolve(world_of(zoneNames), GameCfg) end),
      '区域目录缺失: 01 鱼塘')
  end)
end)
