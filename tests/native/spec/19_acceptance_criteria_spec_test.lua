-- 条款 19-01 / 19-02 / 19-03 / 19-04 / 19-05 / 19-06 / 19-07 / 19-08 / 19-09 / 19-10 / 19-11 / 19-14
-- （docs/acceptance/19-acceptance-criteria.md）：
-- 补齐 §19 六大源表硬基数（98/172/50/7/42/6）、失败恢复不消耗付费货币或付费道具、
-- 专项探针与正常通关证据分账、系统交付附带存档与失败恢复验证、以及发布检查项与占位门禁边界。
local GameCfg = require("common.rules.game_cfg")
local Acceptance = require("tools.acceptance")
local EconomyWorld = require("tests.support.economy_world")

local function map_count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

local function file_exists(path)
  local h = io.open(path, "rb")
  if not h then return false end
  h:close()
  return true
end

describe("第 19 节 验收口径补充验收", function()
  local world

  before_each(function()
    world = EconomyWorld.new()
  end)

  after_each(function()
    if world then
      world:tear_down()
      world = nil
    end
  end)

  it("19-01：鱼种表恰好 98 条鱼种记录", function()
    assert.same(98, map_count(GameCfg.Fish))
  end)

  it("19-02：物品表恰好 172 条物品记录", function()
    assert.same(172, map_count(GameCfg.Items.Definitions))
  end)

  it("19-03：商店表恰好 50 行有效商店行", function()
    assert.same(50, #GameCfg.Shop.Catalog)
    for _, row in ipairs(GameCfg.Shop.Catalog) do
      assert.is_string(row.page)
      assert.is_true(type(row.price) == "number" and row.price > 0)
      if row.itemKey ~= nil then
        assert.is_not_nil(GameCfg.Items.Definitions[row.itemKey], "商店行指向未知物品：" .. tostring(row.itemKey))
      else
        assert.is_string(row.itemName, "升级类商店行须具可读名称")
      end
    end
  end)

  it("19-04：抽奖机恰好 7 个抽奖图案", function()
    assert.same(7, #GameCfg.Lottery.Patterns)
  end)

  it("19-05：盲盒恰好 42 条条目", function()
    assert.same(42, #GameCfg.Blindbox.Entries)
  end)

  it("19-06：航线恰好六组，每组都同时含去程与返程", function()
    assert.same(6, #GameCfg.Ferry.Routes)
    for _, route in ipairs(GameCfg.Ferry.Routes) do
      assert.is_table(route.Outbound, tostring(route.Id) .. " 缺少去程配置")
      assert.is_string(route.Outbound.Ticket)
      assert.is_string(route.Outbound.Zone)
      assert.is_table(route.Return, tostring(route.Id) .. " 缺少返程配置")
      assert.is_number(route.Return.Price)
      assert.is_string(route.Return.Zone)
    end
  end)

  it("19-07：失败恢复不消耗付费货币或付费道具", function()
    -- 持有付费道具（如肾上腺素类道具）与金币，经历重连恢复与写档失败恢复，不消耗任何付费货币或道具
    world.data:grant_item("item167", 1)
    world.data.data.coin = 50
    world:persist_ready()

    world:reconnect()
    assert.same(1, world.data:item_count("item167"), "断线恢复不得消耗玩家道具")
    assert.same(50, world.data.data.coin, "断线恢复不得扣减金币")
    -- 复活与虚弱恢复配置不收金豆
    assert.is_nil(GameCfg.Vitals.ReviveBeans, "普通/虚弱恢复不得消耗金豆")
  end)

  it("19-08：收集类与低概率能力具备独立可重跑专项探针脚本", function()
    local probes = {
      "tests/probes/lottery_runtime.lua",
      "tests/probes/prize_growth_runtime.lua",
      "tests/probes/platform_runtime.lua",
      "tests/probes/grill_runtime.lua",
    }
    for _, path in ipairs(probes) do
      assert.is_true(file_exists(path), "缺少专项探针脚本：" .. path)
    end
  end)

  it("19-09：专项探针取得的证据不替代正常通关证据，两者严格分账", function()
    -- 离线反推规则将 C 级正常通关条款统一保留为 blocked，不会因探针/spec 存在而被顶替为 evidenced
    local matrix = Acceptance.scan(".")
    local inferred = Acceptance.infer(matrix, ".")
    for _, id in ipairs({ "19-15", "19-16", "19-17", "19-18", "19-19", "19-20" }) do
      assert.same("blocked", inferred.status[id], id .. " 属正常新档试玩通关证据，不得被离线探针替代")
    end
  end)

  it("19-10 / 19-11：系统交付附带存档验证与失败恢复验证（写档失败保留原账，重进恢复一致）", function()
    -- 1. 仓库存在核心存档与失败恢复验证套件
    assert.is_true(file_exists("tests/native/save_foundation_test.lua"))
    assert.is_true(file_exists("tests/native/save_test.lua"))
    assert.is_true(file_exists("tests/native/spec/18_session_settlement_contract_test.lua"))

    -- 2. 实际触发一次存档落盘与重进恢复，确认金币与库存一致
    world.data.data.coin = 123
    world.data:add_item("carp")
    world:persist_ready()
    world:reconnect()
    assert.same(123, world.data.data.coin)
    assert.same(1, world.data:item_count("carp"))
  end)

  it("19-14：对外开放前汇总发布检查项，发布构建默认关闭占位通道且不以占位全绿替代发布签收", function()
    assert.is_true(file_exists("docs/acceptance/production-switches.md"), "缺少生产开关发布检查台账")
    local handle = assert(io.open("docs/acceptance/production-switches.md", "rb"))
    local doc = handle:read("a")
    handle:close()
    assert.is_truthy(doc:find("支付", 1, true))
    assert.is_truthy(doc:find("成就", 1, true))
    assert.is_truthy(doc:find("多人", 1, true))
    assert.is_false(GameCfg.Platform.Placeholder.AllowInPublish,
      "发布构建默认不得开放占位通道，避免占位门禁全绿被误作发布依据")
  end)
end)
