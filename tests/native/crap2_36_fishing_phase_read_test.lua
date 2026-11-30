-- 定向行为测试：server.gameplay.fishing_phase_read 的选中竿校验（selected_rod）与抛竿落点（cast_landing）。
-- crap2 切片 36：两函数 cx 各 12 → 4 / 7；拆出的 slot_entry / rod_definition / payload_matches / forward_vector 都由本文件驱动。
local GameCfg = require("common.game_cfg")
local Read = require("server.gameplay.fishing_phase_read")

local ROD = GameCfg.Items.Id.StarterRod
local NO_LEVEL = "crap2_36_no_level"
local UNKNOWN = "crap2_36_unknown"
local saved = {}

local function state(value)
  return { now = function() return value end }
end

-- 只给 selected_rod 需要的两个状态。
local function tree(slot, items)
  return { states = { selected_slot = state(slot), item_bar = state(items) } }
end

-- 只给 cast_landing 需要的原点与朝向。
local function character(x, z, y, forward)
  return {
    Position = { x = x, y = y, z = z },
    Rotation = { GetForward = function() return forward end },
  }
end

describe("选中竿校验（切片 36）", function()
  before_each(function()
    saved.no_level = GameCfg.Items.Definitions[NO_LEVEL]
    GameCfg.Items.Definitions[NO_LEVEL] = { Id = NO_LEVEL } -- 有定义但缺 Level：不可用
  end)

  after_each(function()
    GameCfg.Items.Definitions[NO_LEVEL] = saved.no_level
  end)

  it("test_matching_payload_returns_slot_entry_and_definition", function()
    local slot, entry, definition = Read.selected_rod(
      tree(1, { { itemId = ROD, count = 1 } }), { slot = 1, itemId = ROD })

    assert.same(1, slot)
    assert.same(ROD, entry.itemId)
    assert.is_true(type(definition.Level) == "number")
  end)

  -- 槽位只有是数字时才指向条目；nil 或字符串都不算选中。
  it("test_non_numeric_slot_selects_nothing", function()
    local items = { { itemId = ROD, count = 1 } }
    assert.is_nil(Read.selected_rod(tree(nil, items), { slot = nil, itemId = ROD }))
    assert.is_nil(Read.selected_rod(tree("1", items), { slot = "1", itemId = ROD }))
  end)

  -- 槽位没有条目、条目数量为 0 或没有 count，都不可用。
  it("test_missing_or_empty_entry_is_rejected", function()
    assert.is_nil(Read.selected_rod(tree(1, {}), { slot = 1, itemId = ROD }))
    assert.is_nil(Read.selected_rod(tree(1, nil), { slot = 1, itemId = ROD })) -- item_bar 未就绪
    assert.is_nil(Read.selected_rod(tree(1, { { itemId = ROD, count = 0 } }), { slot = 1, itemId = ROD }))
    assert.is_nil(Read.selected_rod(tree(1, { { itemId = ROD } }), { slot = 1, itemId = ROD }))
  end)

  -- 未注册的道具、以及注册了但缺 Level 的定义，都拿不到可用的竿。
  it("test_unusable_definition_is_rejected", function()
    assert.is_nil(Read.selected_rod(tree(1, { { itemId = UNKNOWN, count = 1 } }),
      { slot = 1, itemId = UNKNOWN }))
    assert.is_nil(Read.selected_rod(tree(1, { { itemId = NO_LEVEL, count = 1 } }),
      { slot = 1, itemId = NO_LEVEL }))
  end)

  -- 载荷必须与当前槽位、同一条目完全一致；非 table 一律视为不一致。
  it("test_payload_must_match_slot_and_item", function()
    local t = tree(1, { { itemId = ROD, count = 1 } })
    assert.is_nil(Read.selected_rod(t, nil))
    assert.is_nil(Read.selected_rod(t, "slot:1"))
    assert.is_nil(Read.selected_rod(t, { slot = 2, itemId = ROD }))
    assert.is_nil(Read.selected_rod(t, { slot = 1, itemId = UNKNOWN }))
  end)
end)

describe("抛竿落点几何（切片 36）", function()
  before_each(function()
    saved.zones = GameCfg.Water.Zones
    GameCfg.Water.Zones = {}
  end)

  after_each(function()
    GameCfg.Water.Zones = saved.zones
  end)

  -- 命中水域：落点高度取水面高度，同时回报该水域。
  it("test_landing_reports_hit_zone_and_surface_height", function()
    GameCfg.Water.Zones = {
      { Id = "crap2_36_water", Center = { x = 0, z = 5 }, HalfX = 30, HalfZ = 30, SurfaceY = 3 },
    }

    local landing, zone = Read.cast_landing(character(0, 0, 2, { x = 0, y = 0, z = 1 }))
    assert.near(0, landing.x, 1e-9)
    assert.near(GameCfg.Casting.Distance, landing.z, 1e-9)
    assert.same(3, landing.y)
    assert.same("crap2_36_water", zone.Id)
  end)

  -- 落点不在任何水域：高度退回原点高度，水域为 nil。
  it("test_landing_without_water_keeps_origin_height", function()
    local landing, zone = Read.cast_landing(character(10, 20, 7, { x = 0, y = 0, z = 2 }))
    assert.near(10, landing.x, 1e-9)
    assert.near(20 + GameCfg.Casting.Distance, landing.z, 1e-9)
    assert.same(7, landing.y)
    assert.is_nil(zone)
  end)

  -- 缺角色 / 缺位置 / 缺旋转 / 缺朝向函数 / 朝向含 NaN 或 inf / 水平长度退化，一律 nil。
  it("test_degenerate_and_missing_inputs_return_nil", function()
    assert.is_nil(Read.cast_landing(nil))
    assert.is_nil(Read.cast_landing({}))
    assert.is_nil(Read.cast_landing({ Position = { x = 0, y = 2, z = 0 } }))
    assert.is_nil(Read.cast_landing({ Position = { x = 0, y = 2, z = 0 }, Rotation = {} }))
    assert.is_nil(Read.cast_landing(character(0, 0, 2, nil)))
    assert.is_nil(Read.cast_landing(character(0, 0, 2, { x = 0 / 0, y = 0, z = 1 })))
    assert.is_nil(Read.cast_landing(character(0, 0, 2, { x = 1 / 0, y = 0, z = 1 })))
    assert.is_nil(Read.cast_landing(character(0, 0, 2, { x = 0.001, y = 0, z = 0.001 })))
  end)
end)
