-- token 预算门禁（ADR-0041）：口径、范围、基线与棘轮语义的不变量。
-- 失败方式先列：
--   1. 口径漂移（常数被悄悄调大/调小）→ 预算名存实亡，所以把 LIMIT 与几个计数钉死；
--   2. 范围写错（把 packages 或 _trigger 算进预算）→ 上游整包与生成物会让门禁常红，最后被静音；
--   3. 基线解析把 `--` 注释当条目 → 棘轮凭空多个豁免；
--   4. 门禁把基线内的存量文件误报成新超限 → 存量文件一改就被挡住，人只会去改预算。
local budget = require("tools.size_budget")
local exit_code = require("tools.exit_code")
local fs = require("tests.support.fs_fixture")

local function tokens_of(path, tokens)
  return { path = path, tokens = tokens }
end

local function capture_main(args, env)
  local out_buf, err_buf = {}, {}
  local orig_print = _G.print
  local orig_stderr = io.stderr
  local orig_write = io.write
  _G.print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do
      parts[i] = tostring(select(i, ...))
    end
    out_buf[#out_buf + 1] = table.concat(parts, "\t") .. "\n"
  end
  io.write = function(...)
    for i = 1, select("#", ...) do
      out_buf[#out_buf + 1] = tostring(select(i, ...))
    end
    return io.stdout
  end
  io.stderr = {
    write = function(_, ...)
      for i = 1, select("#", ...) do
        err_buf[#err_buf + 1] = tostring(select(i, ...))
      end
    end,
  }
  local ok, code_or_err = pcall(budget.main, args, env)
  _G.print = orig_print
  io.stderr = orig_stderr
  io.write = orig_write
  if not ok then error(code_or_err, 0) end
  return code_or_err, table.concat(out_buf), table.concat(err_buf)
end

describe("token 预算门禁", function()
  it("test_budget_limit_and_tokenizer_are_pinned", function()
    assert.are.equal(5500, budget.LIMIT)
    assert.are.equal("se-fish-budget-v1", budget.TOKENIZER)
  end)

  it("test_count_is_deterministic_and_matches_documented_rules", function()
    assert.are.equal(0, budget.count(""))
    -- local a = 1：三个词元（local / a / 1）加一个 =；行内空格不计。
    assert.are.equal(4, budget.count("local a = 1"))
    -- 12 字节的标识符：前 10 字节 1 个，剩下 2 字节按 8 字节一档，进位到 2 个。
    assert.are.equal(2, budget.count("aaaaaaaaaaaa"))
    -- 中文按码点各记 1 个；含换行的空白段 1 个。
    assert.are.equal(2, budget.count("钓鱼"))
    assert.are.equal(5, budget.count("-- 钓鱼\n"))
  end)

  it("test_count_grows_with_source", function()
    local sample = "local fish = require(\"common.fish_catch\")\n-- 钓鱼\n"
    assert.is_true(budget.count(sample) > 0)
    assert.is_true(budget.count(sample .. sample) >= budget.count(sample) * 2 - 2)
  end)

  it("test_scope_includes_server_data_and_excludes_packages_trigger_tests", function()
    assert.is_true(budget.in_scope("client/main.lua"))
    assert.is_true(budget.in_scope("common/cfg/fish.lua"))
    assert.is_true(budget.in_scope("server/gameplay/player_life.lua"))
    assert.is_false(budget.in_scope("client/packages/modifier_system/modifier_system.lua"))
    assert.is_true(budget.in_scope("server/data/player_data.lua"))
    assert.is_false(budget.in_scope("common/_trigger/anchor.lua"))
    assert.is_false(budget.in_scope("client/tests/foo.lua"))
    assert.is_false(budget.in_scope("tools/size_budget.lua"))
  end)

  it("test_parse_baseline_skips_comments_and_rejects_bad_or_duplicate_lines", function()
    local set, err = budget.parse_baseline("-- 文件头\n\nclient/big.lua:6000\nserver/big.lua:9000\n")
    assert.is_nil(err)
    assert.are.equal(6000, set["client/big.lua"])
    assert.are.equal(9000, set["server/big.lua"])
    assert.is_nil(set["-- 文件头"])
    local count = 0
    for _ in pairs(set) do count = count + 1 end
    assert.are.equal(2, count)

    assert.is_nil((budget.parse_baseline("malformed_entry\n")))
    assert.is_nil((budget.parse_baseline("client/big.lua:0\n")))
    assert.is_nil((budget.parse_baseline("client/big.lua:6000\nclient/big.lua:7000\n")))
  end)

  it("test_check_only_flags_new_offenders", function()
    local rows = {
      tokens_of("client/small.lua", 5500),
      tokens_of("client/over.lua", 5501),
      tokens_of("client/baselined.lua", 16000),
    }
    local baseline = { ["client/baselined.lua"] = 16000 }
    local over, new = budget.check(rows, baseline)
    assert.are.equal(2, #over)
    assert.are.equal(1, #new)
    assert.are.equal("client/over.lua", new[1].path)
  end)

  it("test_size_is_wired_into_cli_route", function()
    local cli = require("tools.cli")
    local found = false
    for _, command in ipairs(cli.commands) do
      if command.name == "size" then found = true end
    end
    assert.is_true(found)
  end)

  it("test_repo_baseline_has_only_centralized_cfg_tables_and_no_stale_entries", function()
    local ALLOWED_CFG_TABLES = {
      ["common/cfg/boss_moves.lua"] = true,
      ["common/cfg/fish.lua"] = true,
      ["common/cfg/items.lua"] = true,
      ["common/game_cfg.lua"] = true,
      -- 临时豁免：Phase 5 M5-B 拆分后移除
      ["server/data/player_data.lua"] = true,
    }
    local rows = assert(budget.measure("."))
    local baseline, missing = budget.read_baseline(".")
    assert.is_false(missing, "缺少 tools/size_baseline.txt")
    local measured = {}
    for _, row in ipairs(rows) do
      measured[row.path] = row.tokens
    end
    local stale = {}
    for path in pairs(baseline) do
      local actual = measured[path]
      if not ALLOWED_CFG_TABLES[path] then
        stale[#stale + 1] = path .. "（运行期模块禁止进入体积豁免基线，须拆至 <= 5500 tokens）"
      elseif not budget.in_scope(path) or actual == nil then
        stale[#stale + 1] = path .. "（文件不存在或不在受管范围）"
      elseif actual <= budget.LIMIT then
        stale[#stale + 1] = string.format("%s（当前 %d <= %d，请运行 lua tools/cli.lua size --update-baseline 收紧）",
          path, actual, budget.LIMIT)
      end
    end
    table.sort(stale)
    assert.same({}, stale)
  end)

  it("test_parse_supports_file_paths_and_rejects_conflicting_flags", function()
    local check_opts, check_err = budget.parse({})
    assert.is_nil(check_err)
    assert.are.equal("check", check_opts.mode)
    assert.same({}, check_opts.files)

    local file_opts, file_err = budget.parse({ "client/a.lua", "server/b.lua" })
    assert.is_nil(file_err)
    assert.are.equal("files", file_opts.mode)
    assert.same({ "client/a.lua", "server/b.lua" }, file_opts.files)

    assert.is_nil((budget.parse({ "--report", "client/a.lua" })))
    assert.is_nil((budget.parse({ "client/a.lua", "--report" })))
    assert.is_nil((budget.parse({ "--update-baseline", "client/a.lua" })))
    assert.is_nil((budget.parse({ "client/a.lua", "--update-baseline" })))
    assert.is_nil((budget.parse({ "--report", "--update-baseline" })))
    assert.is_nil((budget.parse({ "--unknown-flag" })))
  end)

  it("test_usage_documents_file_paths_and_tiered_product_budget", function()
    local text = budget.usage()
    assert.is_truthy(text:find("<file1>", 1, true))
    assert.is_truthy(text:find("se-fish-budget-v1", 1, true))
    assert.is_truthy(text:find("产品分级上限", 1, true))
  end)

  it("test_main_measures_explicit_file_paths_and_rejects_flag_conflicts", function()
    local dir = fs.temp_dir()
    local ok, run_err = pcall(function()
      fs.write_file(dir .. "/small.lua", "local a = 1\nreturn a\n")
      fs.write_file(dir .. "/big.lua", string.rep("local x = 1\n", 1500))

      local code_ok, out_ok, err_ok = capture_main({ "small.lua" }, { repo_root = dir })
      assert.are.equal(exit_code.OK, code_ok)
      assert.are.equal("", err_ok)
      assert.is_truthy(out_ok:find("small.lua", 1, true))
      assert.is_truthy(out_ok:find("5500", 1, true))
      assert.is_truthy(out_ok:find("se-fish-budget-v1", 1, true))
      assert.is_truthy(out_ok:find("通过", 1, true))

      local code_over, out_over, err_over = capture_main({ "small.lua", "big.lua" }, { repo_root = dir })
      assert.are.equal(exit_code.FAILURE, code_over)
      assert.are.equal("", err_over)
      assert.is_truthy(out_over:find("small.lua", 1, true))
      assert.is_truthy(out_over:find("big.lua", 1, true))
      assert.is_truthy(out_over:find("超限", 1, true))

      local code_missing, _, err_missing = capture_main({ "missing.lua" }, { repo_root = dir })
      assert.are.equal(exit_code.FAILURE, code_missing)
      assert.is_truthy(err_missing:find("missing.lua", 1, true))

      -- 隔离 repo_root 下不存在的文件不得静默回退到进程当前目录。
      local code_isolated, _, err_isolated = capture_main({ "client/main.lua" }, { repo_root = dir })
      assert.are.equal(exit_code.FAILURE, code_isolated)
      assert.is_truthy(err_isolated:find("client/main.lua", 1, true))

      local code_conflict1 = capture_main({ "--report", "small.lua" }, { repo_root = dir })
      assert.are.equal(exit_code.USAGE, code_conflict1)
      local code_conflict2 = capture_main({ "small.lua", "--update-baseline" }, { repo_root = dir })
      assert.are.equal(exit_code.USAGE, code_conflict2)
    end)
    fs.rmrf(dir)
    if not ok then error(run_err, 0) end
  end)

  it("test_main_appends_guidance_hint_when_repo_budget_fails", function()
    local dir = fs.temp_dir()
    local ok, run_err = pcall(function()
      fs.write_file(dir .. "/tools/size_baseline.txt", "-- empty\n")
      fs.write_file(dir .. "/tools/repo_budget_baseline.txt", table.concat({
        "dev-studio-tests:dev:10000:*",
        "product:product:10:*",
        "zero-design-bin:zero:0:0",
        "zero-metrics:zero:0:0",
        "zero-uml:zero:0:0",
        "zero-editor-stub:zero:0:0",
        "zero-evidence:zero:0:0",
        "dev-tests:dev:10000:*",
        "dev-tools:dev:10000:*",
        "dev-docs:dev:10000:*",
        "dev-skills:dev:10000:*",
        "dev-engine-refs:dev:10000:*",
      }, "\n") .. "\n")
      fs.write_file(dir .. "/client/a.lua", "local payload = 'over ten bytes limit'\nreturn payload\n")

      local code_check, _, err_check = capture_main({}, { repo_root = dir })
      assert.are.equal(exit_code.FAILURE, code_check)
      assert.is_truthy(err_check:find("lua tools/cli.lua size --report", 1, true))
      assert.is_truthy(err_check:find("docs/agents/dev-zone.md", 1, true))

      local code_update, _, err_update = capture_main({ "--update-baseline" }, { repo_root = dir })
      assert.are.equal(exit_code.USAGE, code_update)
      assert.is_truthy(err_update:find("lua tools/cli.lua size --report", 1, true))
      assert.is_truthy(err_update:find("docs/agents/dev-zone.md", 1, true))
    end)
    fs.rmrf(dir)
    if not ok then error(run_err, 0) end
  end)
end)
