-- 三级仓库体积预算守卫：产品分级上限、开发区分级上限、非知识类趋零。
-- 与 lua tools/cli.lua size 共用 tools/repo_budget.lua 与 tools/repo_budget_baseline.txt。
local repo_budget = require("tools.repo_budget")

describe("三级仓库体积预算守卫", function()
  it("test_classify_separates_product_dev_and_zero_tiers", function()
    local b, t = repo_budget.classify("client/main.lua")
    assert.are.equal("product", b)
    assert.are.equal("product", t)

    b, t = repo_budget.classify("common/test/framework.lua")
    assert.are.equal("dev-studio-tests", b)
    assert.are.equal("dev", t)

    b, t = repo_budget.classify("server/test/e2e_test.lua")
    assert.are.equal("dev-studio-tests", b)
    assert.are.equal("dev", t)

    b, t = repo_budget.classify("client/test/e2e_client.lua")
    assert.are.equal("dev-studio-tests", b)
    assert.are.equal("dev", t)

    b, t = repo_budget.classify("docs/design/渔力全开--钓鱼表.xlsx")
    assert.are.equal("zero-design-bin", b)
    assert.are.equal("zero", t)

    b, t = repo_budget.classify("docs/design/streaming-loading.md")
    assert.are.equal("dev-docs", b)
    assert.are.equal("dev", t)

    b, t = repo_budget.classify("docs/design/sub/notes.md")
    assert.are.equal("zero-design-bin", b)

    b, t = repo_budget.classify("docs/uml/se-fish.edn")
    assert.are.equal("zero-uml", b)
    assert.are.equal("zero", t)

    b, t = repo_budget.classify("docs/agents/workflow.md")
    assert.are.equal("dev-docs", b)
    assert.are.equal("dev", t)

    b, t = repo_budget.classify(".metrics/crap.edn")
    assert.are.equal("zero-metrics", b)
    assert.are.equal("zero", t)

    b, t = repo_budget.classify("EggyAPI.lua")
    assert.are.equal("dev-engine-refs", b)
    assert.are.equal("dev", t)

    b, t = repo_budget.classify("data/OfficialAsset.lua")
    assert.are.equal("dev-engine-refs", b)
    assert.are.equal("dev", t)

    b, t = repo_budget.classify("EggyEditorAPI.lua")
    assert.are.equal("zero-editor-stub", b)
    assert.are.equal("zero", t)

    b, t = repo_budget.classify("evidence/2026-12-01-demo/session.md")
    assert.are.equal("zero-evidence", b)
    assert.are.equal("zero", t)

    b, t = repo_budget.classify("unknown_root_dump.bin")
    assert.is_nil(b)
    assert.is_nil(t)
  end)

  it("test_product_wildcard_files_allows_legal_splits_and_rejects_cap_overflow", function()
    local baseline = assert(repo_budget.parse_baseline(table.concat({
      "dev-studio-tests:dev:1000:*",
      "product:product:100:*",
      "dev-tests:dev:1000:*",
      "dev-tools:dev:1000:*",
      "dev-docs:dev:1000:*",
      "dev-skills:dev:1000:*",
      "dev-engine-refs:dev:1000:*",
      "zero-design-bin:zero:0:0",
      "zero-metrics:zero:0:0",
      "zero-uml:zero:0:0",
      "zero-editor-stub:zero:0:0",
      "zero-evidence:zero:0:0",
    }, "\n")))

    -- 按 5500 token 要求把模块合法拆成多个新文件，总字节未超分级上限时应放行。
    local split_stats = repo_budget.aggregate({
      { path = "client/a.lua", bytes = 25 },
      { path = "client/a_helper.lua", bytes = 25 },
      { path = "server/b.lua", bytes = 25 },
      { path = "common/c.lua", bytes = 20 },
    })
    local ok_split, v_split = repo_budget.check(split_stats, baseline)
    assert.is_true(ok_split)
    assert.same({}, v_split)

    -- 超过 product 分级字节上限时必须判红，且不误报文件数超限。
    local over_stats = repo_budget.aggregate({
      { path = "client/a.lua", bytes = 60 },
      { path = "server/b.lua", bytes = 41 },
    })
    local ok_over, v_over = repo_budget.check(over_stats, baseline)
    assert.is_false(ok_over)
    assert.are.equal(1, #v_over)
    assert.are.equal("bytes_exceeded", v_over[1].kind)
    assert.are.equal("product", v_over[1].bucket)
  end)

  it("test_check_rejects_product_cap_dev_cap_zero_growth_and_unclassified", function()
    local baseline = assert(repo_budget.parse_baseline(table.concat({
      "dev-studio-tests:dev:1000:*",
      "product:product:100:*",
      "dev-tests:dev:1000:*",
      "dev-tools:dev:1000:*",
      "dev-docs:dev:1000:*",
      "dev-skills:dev:1000:*",
      "dev-engine-refs:dev:1000:*",
      "zero-design-bin:zero:0:0",
      "zero-metrics:zero:50:1",
      "zero-uml:zero:0:0",
      "zero-editor-stub:zero:0:0",
      "zero-evidence:zero:0:0",
    }, "\n")))

    local stats = repo_budget.aggregate({
      { path = "client/a.lua", bytes = 60 },
      { path = "server/b.lua", bytes = 41 },
      { path = "common/c.lua", bytes = 1 },
      { path = "tests/x.lua", bytes = 1001 },
      { path = ".metrics/crap.edn", bytes = 51 },
      { path = "evidence/2026-12-01/session.md", bytes = 12 },
      { path = "stray.zip", bytes = 10 },
    })

    local ok, violations = repo_budget.check(stats, baseline)
    assert.is_false(ok)
    local by_key = {}
    for _, v in ipairs(violations) do
      by_key[v.kind .. ":" .. v.bucket] = true
    end
    assert.is_true(by_key["bytes_exceeded:product"])
    assert.is_nil(by_key["files_exceeded:product"])
    assert.is_true(by_key["bytes_exceeded:dev-tests"])
    assert.is_true(by_key["bytes_exceeded:zero-metrics"])
    assert.is_true(by_key["bytes_exceeded:zero-evidence"])
    assert.is_true(by_key["files_exceeded:zero-evidence"])
    assert.is_true(by_key["unclassified:stray.zip"])
  end)

  it("test_format_baseline_preserves_product_and_dev_caps_and_ratchets_zero_tier_down", function()
    local prev = assert(repo_budget.parse_baseline(table.concat({
      "dev-studio-tests:dev:5000:*",
      "product:product:3145728:*",
      "dev-tests:dev:5000:*",
      "dev-tools:dev:5000:*",
      "dev-docs:dev:5000:*",
      "dev-skills:dev:5000:*",
      "dev-engine-refs:dev:5000:*",
      "zero-design-bin:zero:100:1",
      "zero-metrics:zero:100:1",
      "zero-uml:zero:100:1",
      "zero-editor-stub:zero:100:1",
      "zero-evidence:zero:100:1",
    }, "\n")))

    local stats = repo_budget.aggregate({
      { path = "client/a.lua", bytes = 150 },
      { path = "tests/t.lua", bytes = 400 },
    })
    local next_text = repo_budget.format_baseline(stats, prev)
    local parsed = assert(repo_budget.parse_baseline(next_text))
    assert.are.equal(3145728, parsed["product"].max_bytes)
    assert.are.equal(false, parsed["product"].max_files)
    assert.are.equal(5000, parsed["dev-tests"].max_bytes)
    assert.are.equal(false, parsed["dev-tests"].max_files)
    assert.are.equal(0, parsed["zero-metrics"].max_bytes)
    assert.are.equal(0, parsed["zero-metrics"].max_files)
  end)

  it("test_real_repo_satisfies_tiered_budget_with_zero_unclassified_files", function()
    local stats = assert(repo_budget.measure("."))
    local baseline, missing = repo_budget.read_baseline(".")
    assert.is_false(missing, "缺少 " .. repo_budget.BASELINE)
    assert.are.equal(3145728, baseline["product"].max_bytes)
    assert.are.equal(false, baseline["product"].max_files)
    local ok, violations = repo_budget.check(stats, baseline)
    local msgs = {}
    for _, v in ipairs(violations) do msgs[#msgs + 1] = v.message end
    assert.is_true(ok, table.concat(msgs, "\n"))
  end)
end)
