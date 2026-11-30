-- 切片 33：common/lottery_eligibility.lua 的 check / cookedState 拆成局部函数后的契约。
-- 既有 tests/native/lottery_eligibility_test.lua 守的是「哪类物品算极品、哪些必须拒」；
-- 这里守拆分后最容易改坏的两件事：五种拒绝理由的判定次序（畸形 → 未知物品 → 非极品 → 已烤），
-- 以及 cooked / mult 的边界取值（顶层 cooked 优先于快照标记）。
local GameCfg = require("common.game_cfg")
local Eligibility = require("common.lottery_eligibility")

local function check(entry)
  return { Eligibility.check(entry) }
end

describe("抽奖投入资格：拒绝次序与边界（切片 33 拆分后）", function()
  local flag = GameCfg.Items.CookedFlag

  it("畸形先于未知物品：结构坏了不查物品表", function()
    assert.same({ false, "malformed" }, check({ itemId = "noSuchItem", count = 2 }))
    assert.same({ false, "malformed" }, check({ itemId = "noSuchItem", mult = 3 }))
    assert.same({ false, "malformed" }, check({ itemId = "noSuchItem", cooked = "1.5" }))
  end)

  it("未知物品先于非极品与已烤", function()
    assert.same({ false, "bad-item" }, check({ itemId = "noSuchItem", count = 1, cooked = 1.5 }))
    assert.same({ false, "bad-item" }, check({ itemId = "noSuchItem", count = 1, saved = { [flag] = true } }))
  end)

  it("非极品先于已烤", function()
    assert.same({ false, "not-premium" }, check({ itemId = "tilapia", count = 1, cooked = 1.5 }))
    assert.same({ false, "not-premium" }, check({ itemId = "tilapia", count = 1, saved = { [flag] = true } }))
  end)

  it("倍率边界：1 与 2 放行，越界与非数字拒", function()
    assert.same({ true }, check({ itemId = "item7", count = 1, mult = 1 }))
    assert.same({ true }, check({ itemId = "item7", count = 1, mult = 2 }))
    assert.same({ false, "malformed" }, check({ itemId = "item7", count = 1, mult = 3 }))
    assert.same({ false, "malformed" }, check({ itemId = "item7", count = 1, mult = "2" }))
    assert.same({ false, "malformed" }, check({ itemId = "item7", count = 1, mult = -1 / 0 }))
  end)

  it("cooked 边界：字符串算畸形，正数算已烤，顶层优先于快照标记", function()
    assert.same({ false, "malformed" }, check({ itemId = "item7", count = 1, cooked = "1.5" }))
    assert.same({ false, "cooked" }, check({ itemId = "item7", count = 1, cooked = 0.5 }))
    assert.same({ false, "cooked" }, check({ itemId = "item7", count = 1, cooked = 0.5, saved = { [flag] = false } }))
    assert.same({ false, "cooked" }, check({ itemId = "item7", count = 1, saved = { [flag] = true } }))
  end)
end)
