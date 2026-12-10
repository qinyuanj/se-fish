-- 术语防回退守卫测试（#472）：
-- 覆盖所有已清理的英文/中文 _Avoid_ 禁用词正例拦截，以及 CODING_STANDARDS.md 四类豁免的零误报，
-- 并确保当前仓库三端自写源码全量扫描零违规。
local fs = require("tests.support.fs_fixture")
local glossary = require("tools.glossary_guard")

describe("术语防回退守卫（GLOSSARY.md）", function()
  it("test_rejects_avoided_english_terms", function()
    local samples = {
      { code = "local party = {}", rule = "party_lower" },
      { code = "local party_id = 1", rule = "party_snake" },
      { code = "local partyState = {}", rule = "party_camel" },
      { code = "local PartyHost = require('server.x')", rule = "party_pascal" },
      { code = "local hotbar_slots = {}", rule = "hotbar" },
      { code = "local Hotbar = {}", rule = "hotbar" },
      { code = "local minShopLevel = 2", rule = "min_shop_level" },
      { code = "local row = { MinShopLevel = 3 }", rule = "min_shop_level" },
      { code = "local coin = data.FishCoin", rule = "fish_coin" },
      { code = "player:SetAttribute('FishCoin', 10)", rule = "fish_coin" },
      { code = "local re = Protocol.S2C.ReelInRE", rule = "reel_in" },
      { code = "local act = 'CloseReelIn'", rule = "close_reel_in" },
      { code = "local pt = scene.SafePoint", rule = "safe_point" },
      { code = "extra.travel.safePoint = {}", rule = "safe_point" },
      { code = "data:resolve_safe_point()", rule = "safe_point_snake" },
      { code = "if survival.dying then end", rule = "dying" },
      { code = "survival.dyingRemaining = 12", rule = "dying_remaining" },
      { code = "if fish.Grade == 'rare' then end", rule = "grade_dot" },
      { code = "local fish = { Grade = 'normal' }", rule = "grade_assign" },
      { code = "local c = draft.extra.collection", rule = "extra_collection" },
      { code = "function CompendiumView.catalog_spec() end", rule = "catalog_spec" },
      { code = "local opts = { bag_key = 'lottery' }", rule = "bag_key" },
      { code = "local draft_bag = bucket(draft)", rule = "draft_bag" },
    }
    for _, sample in ipairs(samples) do
      local bad = glossary.scan_source("server/sample.lua", sample.code)
      assert.is_true(#bad >= 1, "应拦截：" .. sample.code)
      local matched = false
      for _, hit in ipairs(bad) do
        if hit.rule == sample.rule then matched = true; break end
      end
      assert.is_true(matched, "应命中规则 " .. sample.rule .. "：" .. sample.code)
    end
  end)

  it("test_rejects_avoided_chinese_terms", function()
    local samples = {
      { code = "label.Text = '移入快捷栏'", rule = "zh_hotbar" },
      { code = "-- 顶鱼状态下禁止再次抛竿", rule = "zh_lift" },
      { code = "local name = '新手钓竿'", rule = "zh_rod" },
      { code = "tip.Text = '商店等级不足'", rule = "zh_stand_level" },
      { code = "label.Text = '获得 100 鱼币'", rule = "zh_coin" },
      { code = "btn.Text = '邀请加入队伍'", rule = "zh_squad" },
      { code = "-- 水圈不承担场景射线判水", rule = "zh_water_zone_ring", suggestion = "逻辑水域" },
      { code = "-- 圆圈水域配置仅作历史记录", rule = "zh_water_zone_circle", suggestion = "逻辑水域" },
      { code = "-- 请勿把水域标记混入点位列表", rule = "zh_water_zone_marker", suggestion = "逻辑水域" },
      { code = "-- 场景深水是外观，不是判定水面", rule = "zh_water_body_judge", suggestion = "视觉水体" },
    }
    for _, sample in ipairs(samples) do
      local bad = glossary.scan_source("client/views/sample.lua", sample.code)
      assert.equals(1, #bad, "应精确拦截 1 处：" .. sample.code)
      assert.equals(sample.rule, bad[1].rule)
      if sample.suggestion then
        assert.equals(sample.suggestion, bad[1].new_name)
      end
    end
  end)

  it("test_allows_four_coding_standards_exemptions_and_clean_terms", function()
    -- 1. 地名专名配置 ID（*Island）
    -- 2. 策划原始编号物品键（itemNNN）
    -- 3. 英文小写 boss、颜色常量（TEXT_GOLD / hud_gold）、物种名（goldfish）、
    --    通用英文 catalog（build_item_catalog / GameCfg.Shop.Catalog）、reeling、
    --    概念边界不同的 CarryMount / FishCatch / Jackpot、商品键 coinBag
    local clean_src = [[
local ZONES = { "forestIsland", "beachIsland", "reefIsland", "volcanoIsland" }
local ITEMS = { item7 = true, item167 = true, goldfish = true, coinBag = true }
local BOSS = { tier = "boss", boss_arena = true, fish56Boss = true, BossBait = true }
local COLORS = { TEXT_GOLD = "#FFD700", hud_gold = "#E5B80B", gold = 1 }
local function build_item_catalog(catalog)
  return GameCfg.Shop.Catalog, catalog
end
local state = {
  reeling = true,
  is_reeling = false,
  squad = { id = 1 },
  item_bar = {},
  backpack = {},
  coin = 100,
  safeSpot = { x = 0, y = 0, z = 0 },
  downed = false,
  downedRemaining = 0,
  compendium = {},
  Tier = "rare",
  MinStandLevel = 2,
  CarryMount = true,
  FishCatch = true,
  Jackpot = true,
}
-- 中文合规文案：道具栏、举鱼、鱼竿、摊位等级、金币、小队、安全落点、濒死、首领、区域标记、逻辑水域、视觉水体
-- 英文连字符复合词：third-party / first-party 正常放行
]]
    assert.same({}, glossary.scan_source("common/rules/sample.lua", clean_src))

    -- 同行出现 third-party 与独立 party 时，仍需精确拦截后者
    local mixed = glossary.scan_source("server/sample.lua", "local note = 'third-party'; local party = 1")
    assert.equals(1, #mixed)
    assert.equals("party_lower", mixed[1].rule)

    -- 4. */packages/、_trigger/、data/ 以及三端外文件完全放行
    local forbidden = "local party = data.FishCoin; local s = '快捷栏 鱼币 队伍 水圈 圆圈水域 水域标记 判定水面'"
    assert.same({}, glossary.scan_source("common/packages/spoke/party.lua", forbidden))
    assert.same({}, glossary.scan_source("server/packages/vendor/party.lua", forbidden))
    assert.same({}, glossary.scan_source("client/packages/ui/hotbar.lua", forbidden))
    assert.same({}, glossary.scan_source("server/_trigger/legacy.lua", forbidden))
    assert.same({}, glossary.scan_source("data/export.lua", forbidden))
    assert.same({}, glossary.scan_source("tests/native/fixture.lua", forbidden))
  end)

  it("test_empty_scan_root_is_not_a_green_pass", function()
    local empty = fs.temp_dir()
    local bad, reason = glossary.scan(empty)
    fs.rmrf(empty)
    assert.is_nil(bad)
    assert.matches("没有扫到任何业务文件", reason, 1, true)
  end)

  it("test_repo_has_no_glossary_regressions", function()
    local bad, reason = glossary.scan(fs.repo_root())
    if not bad then assert.is_truthy(bad, reason) end
    if #bad > 0 then
      local lines = {}
      for _, item in ipairs(bad) do
        lines[#lines + 1] = string.format("%s %q -> %s（%s）", item.where, item.literal, item.new_name, item.why)
      end
      assert.equals(0, #bad, "检测到术语回退：\n" .. table.concat(lines, "\n"))
    end
  end)
end)
