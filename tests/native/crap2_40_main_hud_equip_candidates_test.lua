-- 切片 40：client.views.main_hud_equip_candidates 的鱼饵候选构建补测（CRAP 第二轮清零）。
-- 先列失败方式：
--   1. 固定三种鱼饵的顺序或字段（key/name/count/enabled/selected）被换掉；
--   2. 库存为 0 或本来就是固定项的鱼饵混进动态段，动态段没有按 id 排序；
--   3. state 缺失或 state.bait 不是 table 时抛错，或「不挂鱼饵」没有被选中；
--   4. 末尾两个特殊候选的顺序、文案与 choose 上行参数改变。
local GameCfg = require("common.game_cfg")
local Candidates = require("client.views.main_hud_equip_candidates")

local ID = GameCfg.Items.Id

local function keys(list)
  local out = {}
  for index, item in ipairs(list) do
    out[index] = item.key
  end
  return out
end

describe("主 HUD 鱼饵候选构建（slice-40）", function()
  local sent
  local function send_action(action, value)
    sent[#sent + 1] = { action = action, value = value }
  end

  before_each(function()
    sent = {}
  end)

  it("固定三饵在前、动态饵按 id 排序、末尾补不挂鱼饵与吃蚯蚓", function()
    local state = {
      bait = {
        [ID.Worm] = 3,
        [ID.Sausage] = 1,
        [ID.Duck] = 2,
        zz_bait = 1,
        aa_bait = 2,
        empty_bait = 0,
      },
      selectedBait = ID.Sausage,
    }
    local list = Candidates.build_bait_candidates(state, send_action)
    assert.same({ ID.Worm, ID.Sausage, ID.Duck, "aa_bait", "zz_bait", "NoBait", "EatWorm" }, keys(list))
    assert.same(3, list[1].count)
    assert.is_true(list[1].enabled)
    assert.is_false(list[1].selected)
    assert.is_true(list[2].selected)
    assert.same(2, list[4].count)
    assert.same("不挂鱼饵", list[6].name)
    assert.is_true(list[6].enabled)
    assert.is_false(list[6].selected)
    assert.same("吃蚯蚓", list[7].name)
    assert.is_true(list[7].enabled)
  end)

  it("state 缺失时只剩固定三饵与两个特殊项，且不挂鱼饵被选中", function()
    local list = Candidates.build_bait_candidates(nil, send_action)
    assert.same({ ID.Worm, ID.Sausage, ID.Duck, "NoBait", "EatWorm" }, keys(list))
    assert.is_false(list[1].enabled)
    assert.same(0, list[1].count)
    assert.is_true(list[4].selected)
    assert.is_false(list[5].enabled)
  end)

  it("state.bait 不是 table 时动态段为空且不抛错", function()
    local list = Candidates.build_bait_candidates({ bait = "bad", selectedBait = ID.Worm }, send_action)
    assert.same({ ID.Worm, ID.Sausage, ID.Duck, "NoBait", "EatWorm" }, keys(list))
    assert.is_false(list[4].selected)
  end)

  it("choose 带上行参数：鱼饵带 id、不挂鱼饵不带、吃蚯蚓带蚯蚓 id", function()
    local state = { bait = { [ID.Worm] = 2, zz_bait = 1 }, selectedBait = nil }
    local list = Candidates.build_bait_candidates(state, send_action)
    assert.same({ ID.Worm, ID.Sausage, ID.Duck, "zz_bait", "NoBait", "EatWorm" }, keys(list))
    list[1].choose()
    list[4].choose()
    list[5].choose()
    list[6].choose()
    assert.same({ action = "SelectBait", value = ID.Worm }, sent[1])
    assert.same({ action = "SelectBait", value = "zz_bait" }, sent[2])
    assert.same({ action = "SelectBait" }, sent[3])
    assert.same({ action = "EatBait", value = ID.Worm }, sent[4])
    assert.is_true(list[5].selected)
    assert.is_true(list[6].enabled)
  end)
end)
