-- 切片 40：server.gameplay.grill_rules.selected_entry 的槽位取值补测（CRAP 第二轮清零）。
-- 先列失败方式：
--   1. 选中槽位的条目可用时没有同时返回槽位号与条目；
--   2. 数量为 0、数量缺失、条目不是 table 时没有回 nil, nil；
--   3. data / data.data / containers 缺失或类型不对时抛错，而不是回 nil, nil；
--   4. 没选中槽位（selected_slot 为 nil）时去取容器项。
local GameCfg = require("common.game_cfg")
local GrillRules = require("server.gameplay.grill_rules")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar

local function state_of(items, slot)
  return { data = { containers = { [ITEM_BAR] = items }, selected_slot = slot } }
end

describe("烧烤选中槽位取值（slice-40）", function()
  it("选中槽位的条目可用时返回槽位号与条目", function()
    local entry = { itemId = "item001", count = 2 }
    local slot, got = GrillRules.selected_entry(state_of({ [3] = entry }, 3))
    assert.same(3, slot)
    assert.same(entry, got)
  end)

  it("数量为 0 或数量缺失的槽位不认", function()
    local slot, got = GrillRules.selected_entry(state_of({ [1] = { count = 0 } }, 1))
    assert.is_nil(slot)
    assert.is_nil(got)
    slot, got = GrillRules.selected_entry(state_of({ [1] = { itemId = "item001" } }, 1))
    assert.is_nil(slot)
    assert.is_nil(got)
  end)

  it("条目不是 table 时回 nil, nil", function()
    local slot, got = GrillRules.selected_entry(state_of({ [1] = "item001" }, 1))
    assert.is_nil(slot)
    assert.is_nil(got)
    slot, got = GrillRules.selected_entry(state_of({ [1] = 7 }, 1))
    assert.is_nil(slot)
    assert.is_nil(got)
  end)

  it("没选中槽位时不去取容器项", function()
    local slot, got = GrillRules.selected_entry(state_of({ [1] = { count = 1 } }, nil))
    assert.is_nil(slot)
    assert.is_nil(got)
  end)

  it("data、data.data、containers 缺失或类型不对时回 nil, nil", function()
    for _, data in ipairs({ 5, "bad", {} }) do
      local slot, got = GrillRules.selected_entry(data)
      assert.is_nil(slot)
      assert.is_nil(got)
    end
    local slot, got = GrillRules.selected_entry({ data = 5 })
    assert.is_nil(slot)
    assert.is_nil(got)
    slot, got = GrillRules.selected_entry({ data = { containers = "bad", selected_slot = 1 } })
    assert.is_nil(slot)
    assert.is_nil(got)
    slot, got = GrillRules.selected_entry(nil)
    assert.is_nil(slot)
    assert.is_nil(got)
  end)
end)
