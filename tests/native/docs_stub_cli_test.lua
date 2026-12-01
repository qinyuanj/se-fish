-- CLI 检索与测试效率改进单测：
--   1. tools/docs.lua：docs stub（类精简提取、. / : 成员定位、字段查询、未命中相似提示）、
--      docs search 附带 docs get <key> 提示、docs get 读取与路径穿越拦截；
--   2. tools/test.lua：--compact 紧凑输出模式（串行/并行通过仅打末行汇总，失败保留完整详情，默认模式不破坏）；
--   3. tests/probes/fish_drop_dual_probe.lua：纯 Lua 沙盒冒烟（无 game 优雅中止、mock 双端采样与停机清理）。
local fs = require("tests.support.fs_fixture")
local docs = require("tools.docs")
local test_cli = require("tools.test")
local seam = require("tools.seam")

local function capture_io(fn)
  local orig_out, orig_err = io.stdout, io.stderr
  local out_buf, err_buf = {}, {}
  local fake_out = {
    write = function(_, ...)
      for i = 1, select("#", ...) do out_buf[#out_buf + 1] = tostring(select(i, ...)) end
      return true
    end,
    flush = function() return true end,
  }
  local fake_err = {
    write = function(_, ...)
      for i = 1, select("#", ...) do err_buf[#err_buf + 1] = tostring(select(i, ...)) end
      return true
    end,
    flush = function() return true end,
  }
  io.stdout, io.stderr = fake_out, fake_err
  local ok, res = pcall(fn)
  io.stdout, io.stderr = orig_out, orig_err
  if not ok then error(res, 0) end
  return res, table.concat(out_buf), table.concat(err_buf)
end

describe("tools.docs stub / search / get", function()
  local root = fs.repo_root()
  local temp_root

  before_each(function()
    temp_root = fs.temp_dir()
  end)

  after_each(function()
    fs.rmrf(temp_root)
  end)

  it("test_stub_extracts_animated_unit_class_and_methods_compactly", function()
    local code, out, err = capture_io(function()
      return docs.main({ "stub", "AnimatedUnit" }, { repo_root = root })
    end)
    assert.are.equal(0, code)
    assert.are.equal("", err)
    assert.is_truthy(out:find("---@class AnimatedUnit : WorldUnit", 1, true))
    assert.is_truthy(out:find("function AnimatedUnit:GetAnimationState() end", 1, true))
    assert.is_truthy(out:find("function AnimatedUnit:PlayAnimation(animName, params) end", 1, true))
    assert.is_truthy(out:find("function AnimatedUnit:StopAnimation() end", 1, true))
    -- 确认输出精简，不会倾倒整个 EggyAPI.lua。
    local line_count = 0
    for _ in out:gmatch("\n") do line_count = line_count + 1 end
    assert.is_true(line_count < 25)
  end)

  it("test_stub_locates_member_with_dot_and_colon_syntax", function()
    local code_dot, out_dot, err_dot = capture_io(function()
      return docs.main({ "stub", "EggyController.Lift" }, { repo_root = root })
    end)
    local code_colon, out_colon, err_colon = capture_io(function()
      return docs.main({ "stub", "EggyController:Lift" }, { repo_root = root })
    end)
    assert.are.equal(0, code_dot)
    assert.are.equal(0, code_colon)
    assert.are.equal("", err_dot)
    assert.are.equal("", err_colon)
    assert.are.equal(out_dot, out_colon)
    assert.is_truthy(out_dot:find("---@class EggyController : BaseController", 1, true))
    assert.is_truthy(out_dot:find("---尝试抓举身前的目标", 1, true))
    assert.is_truthy(out_dot:find("---@param force_lift_unit? EggyUnit", 1, true))
    assert.is_truthy(out_dot:find("function EggyController:Lift(force_lift_unit) end", 1, true))

    -- 同名实例方法与静态方法（如 CFrame:LookAt 与 CFrame.LookAt）应按分隔符精确区分。
    local code_inst, out_inst = capture_io(function()
      return docs.main({ "stub", "CFrame:LookAt" }, { repo_root = root })
    end)
    local code_stat, out_stat = capture_io(function()
      return docs.main({ "stub", "CFrame.LookAt" }, { repo_root = root })
    end)
    assert.are.equal(0, code_inst)
    assert.are.equal(0, code_stat)
    assert.is_truthy(out_inst:find("function CFrame:LookAt(", 1, true))
    assert.is_nil(out_inst:find("function CFrame.LookAt(", 1, true))
    assert.is_truthy(out_stat:find("function CFrame.LookAt(", 1, true))
    assert.is_nil(out_stat:find("function CFrame:LookAt(", 1, true))
  end)

  it("test_stub_locates_class_field_and_enum", function()
    local code_field, out_field = capture_io(function()
      return docs.main({ "stub", "EggyController.LiftedEnabled" }, { repo_root = root })
    end)
    assert.are.equal(0, code_field)
    assert.is_truthy(out_field:find("---@field LiftedEnabled Bool", 1, true))

    local code_enum, out_enum = capture_io(function()
      return docs.main({ "stub", "Enums.AccessoryBindType" }, { repo_root = root })
    end)
    assert.are.equal(0, code_enum)
    assert.is_truthy(out_enum:find("---@enum Enums.AccessoryBindType", 1, true))
  end)

  it("test_stub_returns_nonzero_with_similar_class_or_member_hints_on_miss", function()
    local code_cls, out_cls, err_cls = capture_io(function()
      return docs.main({ "stub", "AnimatedUnt" }, { repo_root = root })
    end)
    assert.are.equal(1, code_cls)
    assert.are.equal("", out_cls)
    assert.is_truthy(err_cls:find("AnimatedUnit", 1, true))

    local code_mem, out_mem, err_mem = capture_io(function()
      return docs.main({ "stub", "EggyController.Liftt" }, { repo_root = root })
    end)
    assert.are.equal(1, code_mem)
    assert.are.equal("", out_mem)
    assert.is_truthy(err_mem:find("Lift", 1, true))
    assert.is_truthy(err_mem:find("lua tools/cli.lua docs stub EggyController", 1, true))

    local code_usage = capture_io(function()
      return docs.main({ "stub" }, { repo_root = root })
    end)
    assert.are.equal(2, code_usage)
  end)

  it("test_search_includes_executable_docs_get_hint_and_docs_get_reads_cache", function()
    local doc_body = table.concat({
      "---",
      "title: 生命周期说明",
      "source: https://u5-creator.s3.game.163.com/manual/se/lua/01-demo.html",
      "fetched_at: 2026-12-01T00:00:00Z",
      "sha256: 0000",
      "---",
      "",
      "这里介绍 EggyController 的 Lift 抓举行为。",
      "",
    }, "\n")
    fs.write_file(temp_root .. "/.toolcache/se-manual/lua/01-demo.txt", doc_body)

    local code_s, out_s, err_s = capture_io(function()
      return docs.main({ "search", "EggyController" }, { repo_root = temp_root })
    end)
    assert.are.equal(0, code_s)
    assert.are.equal("", err_s)
    assert.is_truthy(out_s:find("lua tools/cli.lua docs get lua/01-demo", 1, true))

    local code_g, out_g, err_g = capture_io(function()
      return docs.main({ "get", "lua/01-demo" }, { repo_root = temp_root })
    end)
    assert.are.equal(0, code_g)
    assert.are.equal("", err_g)
    assert.is_truthy(out_g:find("这里介绍 EggyController 的 Lift 抓举行为。", 1, true))

    -- 拒绝路径穿越与缺失文档键。
    local code_trav = capture_io(function()
      return docs.main({ "get", "../secret" }, { repo_root = temp_root })
    end)
    assert.are.equal(2, code_trav)

    local code_miss, _, err_miss = capture_io(function()
      return docs.main({ "get", "lua/01-dem" }, { repo_root = temp_root })
    end)
    assert.are.equal(1, code_miss)
    assert.is_truthy(err_miss:find("lua/01-demo", 1, true))
  end)
end)

describe("tools.test --compact mode", function()
  local saved = {}
  local temp_root

  before_each(function()
    temp_root = fs.temp_dir()
    fs.write_file(temp_root .. "/.busted", [[
return {
  _all = { pattern = "_test", recursive = false },
  guards = { ROOT = { "tests/native/guards" } },
  full = { ROOT = { "tests/native/guards", "tests/native/slow" } },
}
]])
    fs.write_file(temp_root .. "/tests/native/guards/a_test.lua", "-- a\n")
    fs.write_file(temp_root .. "/tests/native/guards/b_test.lua", "-- b\n")
    fs.write_file(temp_root .. "/tests/native/slow/s_test.lua", "-- s\n")
    for _, key in ipairs({ "which", "spawn", "capture", "spawn_bg", "bg_done", "bg_output", "bg_close", "sleep" }) do
      saved[key] = seam[key]
    end
    seam.which = function(cmd) return cmd == "busted" and "busted" or nil end
    seam.sleep = function() end
  end)

  after_each(function()
    for key, fn in pairs(saved) do seam[key] = fn end
    saved = {}
    fs.rmrf(temp_root)
  end)

  it("test_default_serial_keeps_direct_spawn_behavior", function()
    local spawn_called, capture_called = false, false
    seam.spawn = function(opts)
      spawn_called = true
      assert.are.equal("--run=guards", opts.argv[2])
      return 0
    end
    seam.capture = function()
      capture_called = true
      return 0, ""
    end

    local code = capture_io(function()
      return test_cli.main({ "guards" }, { repo_root = temp_root })
    end)
    assert.are.equal(0, code)
    assert.is_true(spawn_called)
    assert.is_false(capture_called)
  end)

  it("test_serial_compact_prints_only_summary_on_pass_and_full_output_on_failure", function()
    local verbose_pass = "++++++++++\n10 successes / 0 failures / 0 errors / 0 pending : 0.42 seconds\n"
    seam.capture = function() return 0, verbose_pass end
    local code_ok, out_ok = capture_io(function()
      return test_cli.main({ "guards", "--compact" }, { repo_root = temp_root })
    end)
    assert.are.equal(0, code_ok)
    assert.is_nil(out_ok:find("++++", 1, true))
    assert.is_truthy(out_ok:match("^10 successes / 0 failures / 0 errors / 0 pending : [%d%.]+ seconds\n$"))

    local verbose_fail = "Failure -> tests/native/guards/a_test.lua:12\nexpected 1 got 2\n"
      .. "9 successes / 1 failure / 0 errors / 0 pending : 0.50 seconds\n"
    seam.capture = function() return 1, verbose_fail end
    local code_fail, out_fail = capture_io(function()
      return test_cli.main({ "guards", "--compact" }, { repo_root = temp_root })
    end)
    assert.are.equal(1, code_fail)
    assert.is_truthy(out_fail:find("expected 1 got 2", 1, true))
    assert.is_truthy(out_fail:find("9 successes / 1 failure / 0 errors / 0 pending", 1, true))
  end)

  it("test_parallel_compact_silences_passing_shards_and_preserves_failing_shard_details", function()
    -- 场景 1：全部通过 -> 只输出单行聚合汇总。
    local shard_seq = 0
    local closed_count = 0
    seam.spawn_bg = function()
      shard_seq = shard_seq + 1
      return { id = shard_seq, dir = temp_root .. "/tmp/shard-" .. shard_seq }
    end
    seam.bg_done = function() return 0 end
    seam.bg_output = function(h)
      return string.format("VERBOSE_SHARD_%d\n5 successes / 0 failures / 0 errors / 0 pending : 0.10 seconds\n", h.id)
    end
    seam.bg_close = function() closed_count = closed_count + 1 end

    local code_ok, out_ok = capture_io(function()
      return test_cli.main({ "guards", "--jobs", "2", "--compact" }, { repo_root = temp_root })
    end)
    assert.are.equal(0, code_ok)
    assert.are.equal(2, closed_count)
    assert.is_nil(out_ok:find("VERBOSE_SHARD_", 1, true))
    assert.is_nil(out_ok:find("--- 并行段", 1, true))
    assert.is_truthy(out_ok:match("^10 successes / 0 failures / 0 errors / 0 pending : [%d%.]+ seconds\n$"))

    -- 场景 2：分片 1 通过、分片 2 失败 -> 仅输出分片 2 详情 + 末行聚合汇总。
    shard_seq = 0
    seam.bg_done = function(h) return h.id == 2 and 1 or 0 end
    seam.bg_output = function(h)
      if h.id == 1 then
        return "PASS_SHARD_DETAIL_1\n5 successes / 0 failures / 0 errors / 0 pending : 0.10 seconds\n"
      end
      return "FAIL_SHARD_DETAIL_2\n4 successes / 1 failure / 0 errors / 0 pending : 0.12 seconds\n"
    end

    local code_fail, out_fail = capture_io(function()
      return test_cli.main({ "guards", "--jobs", "2", "--compact" }, { repo_root = temp_root })
    end)
    assert.are.equal(1, code_fail)
    assert.is_nil(out_fail:find("PASS_SHARD_DETAIL_1", 1, true))
    assert.is_truthy(out_fail:find("FAIL_SHARD_DETAIL_2", 1, true))
    assert.is_truthy(out_fail:find("9 successes / 1 failures / 0 errors / 0 pending :", 1, true))

    -- 场景 3：不带 --compact 时保留原有并行段头与分片输出。
    shard_seq = 0
    seam.bg_done = function() return 0 end
    seam.bg_output = function(h)
      return string.format("DEFAULT_SHARD_%d\n3 successes / 0 failures / 0 errors / 0 pending : 0.10 seconds\n", h.id)
    end
    local code_def, out_def = capture_io(function()
      return test_cli.main({ "guards", "--jobs", "2" }, { repo_root = temp_root })
    end)
    assert.are.equal(0, code_def)
    assert.is_truthy(out_def:find("--- 并行段", 1, true))
    assert.is_truthy(out_def:find("DEFAULT_SHARD_1", 1, true))
    assert.is_truthy(out_def:find("6 successes / 0 failures / 0 errors / 0 pending :", 1, true))
  end)
end)

describe("fish_drop_dual_probe 沙盒冒烟", function()
  local probe_path = fs.repo_root() .. "/tests/probes/fish_drop_dual_probe.lua"

  it("test_probe_aborts_gracefully_without_game_global_and_samples_mock_world", function()
    local src_file = assert(io.open(probe_path, "rb"))
    local probe_src = src_file:read("a")
    src_file:close()
    -- 代码区遵循 SE exec 单引号纪律且不调用 World:GetChildren()（ADR-0035）。
    local code_no_comments = probe_src:gsub("%-%-[^\n]*", "")
    assert.is_nil(code_no_comments:find('"', 1, true))

    local chunk, load_err = loadfile(probe_path)
    assert.is_nil(load_err)
    assert.is_function(chunk)

    local orig_game = rawget(_G, "game")
    local orig_cfg = rawget(_G, "FISH_DROP_PROBE_CONFIG")
    local orig_print = _G.print
    local logs = {}
    _G.print = function(...)
      local parts = {}
      for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
      logs[#logs + 1] = table.concat(parts, "\t")
    end

    local ok, run_err = pcall(function()
      -- 无 game 时优雅中止并输出 SUMMARY / END 配对行。
      rawset(_G, "game", nil)
      chunk()
      local abort_joined = table.concat(logs, "\n")
      assert.is_truthy(abort_joined:find("ABORT", 1, true))
      assert.is_truthy(abort_joined:find("SUMMARY", 1, true))
      assert.is_truthy(abort_joined:find("END", 1, true))

      -- 模拟客户端带鱼体、受击体、BtnAttack 与 DamageFloat 的两帧采样；
      -- 第 2 帧模拟 replace_body 换体后 UnitId 变化（receiver 仍保留旧名），验证最近邻兜底不断联。
      logs = {}
      local hb_callback
      local disconnected = false
      local body = {
        Name = "FishCarrier_1_shrimp",
        UnitId = 101,
        Position = { x = 1, y = 4.5, z = 2 },
        BodyType = 2,
        Liftable = false,
        GravityEnabled = false,
        PhysicsActive = true,
        Visible = true,
        ModelColor1 = { r = 1, g = 0.5, b = 0.2, a = 1 },
        Parent = { Name = "World" },
      }
      local receiver = {
        Name = "FishHitReceiver_101",
        UnitId = 102,
        Position = { x = 1, y = 4.5, z = 2 },
        Visible = false,
        Parent = { Name = "World" },
        Controller = { Health = 80, MaxHealth = 120 },
      }
      local ui_root = {
        Name = "EuiRoot",
        GetChildren = function()
          return {
            {
              Name = "BtnAttack",
              Visible = true,
              TouchEnabled = true,
              Text = "攻击",
              Position = { x = 1600, y = 200 },
              GetChildren = function() return {} end,
            },
            {
              Name = "DamageFloat",
              Visible = true,
              Text = "25",
              Position = { x = 960, y = 680 },
              Opacity = 0.9,
              GetChildren = function() return {} end,
            },
          }
        end,
      }
      local services = {
        RunService = {
          IsServer = function() return false end,
          IsClient = function() return true end,
          Heartbeat = {
            Connect = function(_, cb)
              hb_callback = cb
              return { Disconnect = function() disconnected = true end }
            end,
          },
        },
        World = {
          -- 严格经 GetDescendants() 枚举，禁止依赖 GetChildren()（ADR-0035）。
          GetDescendants = function() return { body, receiver } end,
          GetChildren = function() error("ADR-0035: World:GetChildren forbidden") end,
        },
        Players = {
          LocalPlayer = {
            Name = "Tester",
            Character = {
              Position = { x = 1, y = 1.0, z = 2 },
              Controller = { Health = 100, MaxHealth = 100 },
            },
            PlayerGui = {
              EuiManager = { GetRootNode = function() return ui_root end },
            },
          },
        },
      }
      rawset(_G, "game", {
        GetService = function(_, name) return services[name] end,
      })
      rawset(_G, "FISH_DROP_PROBE_CONFIG", { duration_sec = 0.3, interval_sec = 0.2, max_samples = 2 })
      chunk()
      assert.is_function(hb_callback)
      body.UnitId = 201
      body.Position = { x = 1, y = 1.2, z = 2 }
      receiver.Position = { x = 1, y = 1.2, z = 2 }
      receiver.Controller.Health = 55
      hb_callback(0.3)
      assert.is_true(disconnected)

      local joined = table.concat(logs, "\n")
      assert.is_truthy(joined:find("CARRIER", 1, true))
      assert.is_truthy(joined:find("bodyType=2", 1, true))
      assert.is_truthy(joined:find("recvMatch=id", 1, true))
      assert.is_truthy(joined:find("recvMatch=nearest", 1, true))
      assert.is_truthy(joined:find("hp=80.00/120.00", 1, true))
      assert.is_truthy(joined:find("hp=55.00/120.00", 1, true))
      assert.is_truthy(joined:find("btnFound=true", 1, true))
      assert.is_truthy(joined:find("damageFloats=1", 1, true))
      assert.is_truthy(joined:find("TRAJ", 1, true))
      assert.is_truthy(joined:find("SUMMARY", 1, true))
      assert.is_truthy(joined:find("END", 1, true))
    end)

    rawset(_G, "game", orig_game)
    rawset(_G, "FISH_DROP_PROBE_CONFIG", orig_cfg)
    rawset(_G, "__FISH_DROP_DUAL_PROBE_STOP", nil)
    _G.print = orig_print
    if not ok then error(run_err, 0) end
  end)
end)
