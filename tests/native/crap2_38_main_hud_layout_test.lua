-- CRAP 切片 38：client/main_hud_layout.lua 的 MainHudLayout.compute 拆出
-- normalize_input / flatten_controls 后的行为契约（布局数值不变）。
-- 失败方式先列：
--   1. 入参非法（nil / 字符串 / 字段类型不对）时不退回设计基准，W/H 变 nil 在算术里崩；
--   2. itemBarSlots 越界不夹到 [InitialItemBarSlots, ItemBarSlots]，格位数与 rects 数量对不上；
--   3. reeling 真假语义被改写（拆分后取到 nil 也当假即可，但不能整段漏掉）；
--   4. rects 摊平漏掉某个区域的控件，旧调用方按名字取不到矩形。

local GameCfg = require("common.game_cfg")
local MainHudLayout = require("client.main_hud_layout")

describe("主 HUD 布局入参归一与 rects 摊平（crap2_38_main_hud_layout）", function()
  local items = GameCfg.Items

  local function rect_of(layout, name)
    local r = layout.rects[name]
    assert.is_not_nil(r, "缺少控件矩形: " .. tostring(name))
    return r
  end

  it("无参 / 非表入参退回设计基准 1920x1080", function()
    local base = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 0, reeling = false })
    for _, input in ipairs({ nil, "字符串入参", 42 }) do
      local layout = MainHudLayout.compute(input)
      assert.same({ x = base.rects.hint_primary.x, y = base.rects.hint_primary.y },
        { x = rect_of(layout, "hint_primary").x, y = rect_of(layout, "hint_primary").y })
      assert.same({ w = base.rects.MenuEntry.w, h = base.rects.MenuEntry.h },
        { w = rect_of(layout, "MenuEntry").w, h = rect_of(layout, "MenuEntry").h })
    end
  end)

  it("宽高字段类型不对时逐项退回基准", function()
    local base = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 0 })
    local layout = MainHudLayout.compute({ width = "1920", height = false, itemBarSlots = 0 })
    assert.equals(rect_of(base, "MenuEntry").x, rect_of(layout, "MenuEntry").x)
    assert.equals(rect_of(base, "HealthBar").y, rect_of(layout, "HealthBar").y)
  end)

  it("itemBarSlots 越界夹到配置区间，格位数与 rects 一致", function()
    local low = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = -5 })
    assert.equals(items.InitialItemBarSlots, #low.ItemBarSlots)
    local name = "ItemBarSlot" .. items.InitialItemBarSlots
    assert.is_not_nil(low.rects[name])

    local high = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 9999 })
    assert.equals(items.ItemBarSlots, #high.ItemBarSlots)
    assert.is_not_nil(high.rects["ItemBarSlot" .. items.ItemBarSlots])

    local missing = MainHudLayout.compute({ width = 1920, height = 1080 })
    assert.equals(items.InitialItemBarSlots, #missing.ItemBarSlots)
  end)

  it("reeling 为真才多出收线控件，缺省或假都没有", function()
    local reeling = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 0, reeling = true })
    assert.is_not_nil(rect_of(reeling, "reel_close"))

    for _, value in ipairs({ false, nil }) do
      local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 0, reeling = value })
      assert.is_nil(layout.rects.reel_close)
    end
  end)

  it("rects 摊平覆盖每个区域的全部控件", function()
    local layout = MainHudLayout.compute({ width = 1600, height = 900, itemBarSlots = 4, reeling = true })
    local region_count = 0
    for name, region in pairs(layout.regions) do
      region_count = region_count + 1
      for control, r in pairs(region.controls) do
        assert.equals(r, layout.rects[control], "区域 " .. name .. " 的控件未摊平: " .. control)
      end
    end
    assert.is_true(region_count >= 5)
    assert.is_not_nil(layout.rects.hint_transient)
    assert.is_not_nil(layout.rects.quest_toggle)
    assert.is_not_nil(layout.rects.backpack_button)
  end)

  it("同一入参重复计算结果一致（纯函数）", function()
    local input = { width = 1280, height = 720, itemBarSlots = 2, reeling = true }
    local first = MainHudLayout.compute(input)
    local second = MainHudLayout.compute(input)
    assert.same(first.rects.hint_primary, second.rects.hint_primary)
    assert.same(first.rects.MenuEntry, second.rects.MenuEntry)
    assert.equals(#first.ItemBarSlots, #second.ItemBarSlots)
  end)
end)
