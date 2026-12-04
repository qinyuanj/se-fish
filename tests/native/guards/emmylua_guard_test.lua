-- EmmyLua 诊断门禁守卫（ADR-0038）：参数解析、诊断聚合、范围过滤与真实基线紧致性。
-- 失败方式先列：
--   1. parse_diagnostics 未去掉绝对根前缀或未过滤 packages/tests → 门禁漏计或误计非受管目录；
--   2. 同一行重复诊断未去重 → 升级或并发输出导致计数抖动；
--   3. read_baseline 放行坏行、零计数或重复桶 → 手改基线藏入脏数据；
--   4. tools/emmylua_baseline.txt 重新出现非空豁免条目 → 已归零的存量诊断复活。

local emmylua = require("tools.emmylua")
local fs = require("tests.support.fs_fixture")

describe("EmmyLua 诊断门禁守卫", function()
  it("test_parse_flags_and_cli_wiring", function()
    assert.same({ mode = "check" }, emmylua.parse({}))
    assert.same({ mode = "update" }, emmylua.parse({ "--update-baseline" }))
    local opts, err = emmylua.parse({ "--unknown" })
    assert.is_nil(opts)
    assert.is_truthy(err:find("未知参数", 1, true))

    local cli = require("tools.cli")
    local found = false
    for _, command in ipairs(cli.commands) do
      if command.name == "emmylua" then found = true end
    end
    assert.is_true(found)
  end)

  it("test_scope_matches_business_lua_only", function()
    assert.is_true(emmylua.in_scope("client/views/root_view.lua"))
    assert.is_true(emmylua.in_scope("common/rules/game_cfg.lua"))
    assert.is_true(emmylua.in_scope("server/gameplay/player_tree/player_tree.lua"))
    assert.is_true(emmylua.in_scope("server/test/integration_test.lua"))
    assert.is_true(emmylua.in_scope("client/test/e2e_client.lua"))
    assert.is_false(emmylua.in_scope("common/test/framework.lua"))
    assert.is_false(emmylua.in_scope("common/packages/spoke/api.lua"))
    assert.is_false(emmylua.in_scope("server/_trigger/gen.lua"))
    assert.is_false(emmylua.in_scope("tests/native/helper.lua"))
    assert.is_false(emmylua.in_scope("tools/emmylua.lua"))
  end)

  it("test_parse_diagnostics_strips_root_deduplicates_and_filters_scope", function()
    local sample = table.concat({
      "error: undefined field `foo` [undefined-field]",
      "  --> D:\\repo\\server\\host\\fish_carrier.lua:12:5",
      "error: undefined field `foo` [undefined-field]",
      "  --> D:\\repo\\server\\host\\fish_carrier.lua:12:9",
      "warning: unused local `x` [unused]",
      "  --> D:/repo/common/packages/spoke/api.lua:8:3",
    }, "\n")
    local counts, _, total = emmylua.parse_diagnostics(sample, "D:\\repo")
    assert.equals(1, total)
    assert.same({ ["server/host/fish_carrier.lua:undefined-field"] = 1 }, counts)
  end)

  it("test_read_baseline_rejects_malformed_zero_and_duplicate_buckets", function()
    local root = fs.temp_dir()
    fs.mkdirp(root .. "/tools")
    local function check_bad(body)
      fs.write_file(root .. "/" .. emmylua.BASELINE, body)
      local counts, err = emmylua.read_baseline(root)
      assert.is_nil(counts)
      assert.is_truthy(err)
    end
    check_bad("bad_line_without_colon\n")
    check_bad("server/main.lua:unused:0\n")
    check_bad("server/main.lua:unused:1\nserver/main.lua:unused:2\n")
    fs.rmrf(root)
  end)

  it("test_repo_baseline_is_zero", function()
    local counts, err, total = emmylua.read_baseline(".")
    assert.is_nil(err)
    assert.same({}, counts)
    assert.equals(0, total)
  end)
end)
