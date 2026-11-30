-- CRAP 第二轮 slice-31：server/gameplay/player_projection.lua 拆分后的行为契约（快照形状不变）。
-- 失败方式先列：
--   1. 首领饵回填口径变了：饵料表被覆盖、数量没按道具栏堆叠累加、或堆不起来仍列出；
--   2. 存档旧数据里的非表容器 / 非表格位让快照抛错，或把零数量格位算进饵料；
--   3. 浅拷贝失效：改动快照里的 bait 回写到入参，破坏 State 的只读口径；
--   4. 快照其余字段（slots / backpack / 等级 / 金币 / 选中项 / 武器 / 手持）在拆分后丢字段或错位。

local GameCfg = require("common.game_cfg")
local PlayerProjection = require("server.gameplay.player_projection")

local function snapshot(overrides)
  local values = {
    item_bar = {},
    slot_count = 4,
    backpack = {},
    backpack_count = 6,
    upgrade_level = 2,
    bait = { item31 = 5 },
    coin = 120,
    selected_slot = 1,
    selected_bait = "item31",
    weapons = { { itemId = "starterRod" } },
    selected_weapon = 1,
    held = { kind = "rod", id = "starterRod", slot = 1 },
  }
  for key, value in pairs(overrides or {}) do values[key] = value end
  return values
end

describe("道具栏快照投影（crap2_31）", function()
  local saved_boss_bait

  before_each(function()
    saved_boss_bait = GameCfg.Casting and GameCfg.Casting.BossBait
  end)

  after_each(function()
    if GameCfg.Casting then GameCfg.Casting.BossBait = saved_boss_bait end
  end)

  it("首领饵按道具栏堆叠累加，与饵料表合并后其余字段原样搬过来", function()
    local values = snapshot({
      item_bar = {
        [1] = { itemId = "duck", count = 2, containerId = 1 },
        [2] = { itemId = "duck", count = 1 },
        [3] = { itemId = "item31", count = 3 },
      },
    })
    local bar = PlayerProjection.build_item_bar_snapshot(values)

    assert.equals(3, bar.bait.duck)          -- 两格 2 + 1
    assert.equals(5, bar.bait.item31)       -- 饵料表原值，不被道具栏覆盖
    assert.equals(4, bar.slotCount)
    assert.equals("duck", bar.slots[1].itemId)
    assert.equals(2, bar.slots[1].count)
    assert.equals(1, bar.slots[2].count)
    assert.equals("item31", bar.slots[3].itemId)
    assert.equals(6, bar.backpackCount)
    assert.same({}, bar.backpack)
    assert.equals(2, bar.upgrade_level)
    assert.equals(120, bar.coin)
    assert.equals(1, bar.selectedSlot)
    assert.equals("item31", bar.selectedBait)
    assert.equals(1, bar.selectedWeapon)
    assert.same({ kind = "rod", id = "starterRod", slot = 1 }, bar.held)
    assert.same({ { itemId = "starterRod" } }, bar.weapons)
    assert.are_not.equal(values.weapons, bar.weapons)   -- 武器深拷贝，不共享入参表
  end)

  it("首领饵零数量或缺数量时不列出", function()
    local bar = PlayerProjection.build_item_bar_snapshot(snapshot({
      item_bar = { [1] = { itemId = "duck", count = 0 }, [2] = { itemId = "duck" } },
    }))

    assert.is_nil(bar.bait.duck)
    assert.equals(5, bar.bait.item31)
    assert.is_nil(bar.slots[1])
    assert.is_nil(bar.slots[2])
  end)

  it("非表容器、非表格位与空饵料都按空处理，不抛错", function()
    local scattered_values = snapshot({ item_bar = { [1] = "junk", [2] = false } })
    scattered_values.bait = nil
    local scattered = PlayerProjection.build_item_bar_snapshot(scattered_values)
    assert.same({}, scattered.bait)
    assert.same({}, scattered.slots)

    local broken_values = snapshot({ item_bar = "broken" })
    broken_values.bait = nil
    broken_values.weapons = nil
    broken_values.held = nil
    local broken = PlayerProjection.build_item_bar_snapshot(broken_values)
    assert.same({}, broken.slots)
    assert.same({}, broken.bait)
    assert.same({}, broken.weapons)
    assert.same({ kind = nil, id = nil, slot = nil }, broken.held)
  end)

  it("首领饵配置不是表时只看饵料表", function()
    GameCfg.Casting.BossBait = nil
    local bar = PlayerProjection.build_item_bar_snapshot(snapshot({
      item_bar = { [1] = { itemId = "duck", count = 2 } },
    }))

    assert.is_nil(bar.bait.duck)
    assert.equals(5, bar.bait.item31)
    assert.equals(2, bar.slots[1].count)
  end)

  it("改动快照的饵料表不回写到入参", function()
    local values = snapshot({ bait = { item31 = 5 } })
    local bar = PlayerProjection.build_item_bar_snapshot(values)

    bar.bait.item31 = 99
    bar.bait.item121 = 1
    assert.equals(5, values.bait.item31)
    assert.is_nil(values.bait.item121)
  end)
end)
