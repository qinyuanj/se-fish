-- 编辑器收尾批量删除回归测试：覆盖 eggy.json 绑定解析、CodeProjService:ApplyChanges 脚本行为、
-- 新增/修改与三端内删除解耦（不碰三端外生成物）、分批切片与失败关闭。
local fs = require("tests.support.fs_fixture")

local VALIDATE_OK = '{"ok":true,"data":{"valid":true,"issues":[],"warnings":[]},"meta":{"warnings":[]}}'
local EXEC_OK = '{"success":true,"execution_mode":"sync_eval"}'

-- 在受控环境里真实运行 build_delete_script 生成的 Lua 脚本，验证 MapId 校验、幂等过滤与保存调用。
local function run_generated_script(script, editor_stub)
  local env = setmetatable({ editor = editor_stub }, { __index = _G })
  local fn, err = load(script, "delete_script", "t", env)
  assert.is_function(fn, "生成的删除脚本应是合法 Lua: " .. tostring(err))
  return fn()
end

describe("TestEditorFinalizeDeleteScript", function()
  local finalize = require("tools.editor_finalize")

  it("test_parse_binding_requires_project_id_and_reads_optional_name", function()
    local b, err = finalize.parse_binding('{"projectID":"map-1","projectName":"测试图"}')
    assert.is_nil(err)
    assert.same({ project_id = "map-1", project_name = "测试图" }, b)

    local b2, err2 = finalize.parse_binding('{"projectID":"map-2"}')
    assert.is_nil(err2)
    assert.same({ project_id = "map-2", project_name = nil }, b2)

    local bad, berr = finalize.parse_binding('{"projectName":"缺ID"}')
    assert.is_nil(bad)
    assert.matches("projectID", berr, 1, true)
  end)

  it("test_delete_script_applies_only_present_targets", function()
    local applied = nil
    local svc = {
      InitProject = function() return { MapId = "map-42" } end,
      Pull = function(_, map_id, paths, include_content)
        assert.are.equal("map-42", map_id)
        assert.is_nil(paths)
        assert.is_false(include_content)
        return {
          ManifestHash = "sha256:abc",
          Modules = {
            { Name = "server/old_a.lua" },
            { Name = "temp/keep.lua" },
          },
        }
      end,
      ApplyChanges = function(_, map_id, changes, hash, key, yes)
        applied = { map_id = map_id, changes = changes, hash = hash, key = key, yes = yes }
        return "sha256:def"
      end,
    }
    local editor_stub = {
      GetService = function(_, name)
        assert.are.equal("CodeProjService", name)
        return svc
      end,
    }

    local script = finalize.build_delete_script("map-42",
      { "server/old_a.lua", "server/already_gone.lua" }, "idem-1")
    local res = run_generated_script(script, editor_stub)

    assert.same({
      map_id = "map-42",
      changes = { { Op = "delete", Name = "server/old_a.lua" } },
      hash = "sha256:abc",
      key = "idem-1",
      yes = true,
    }, applied)
    assert.same({ deleted = 1, hash = "sha256:def" }, res)
  end)

  it("test_save_script_checks_map_id_and_saves", function()
    local saved_calls = 0
    local editor_stub = {
      GetService = function()
        return { InitProject = function() return { MapId = "map-42" } end }
      end,
      SaveMap = function()
        saved_calls = saved_calls + 1
        return true
      end,
    }
    local res = run_generated_script(finalize.build_save_script("map-42"), editor_stub)
    assert.are.equal(1, saved_calls)
    assert.same({ saved = true }, res)
  end)

  it("test_delete_script_rejects_mismatched_map_id_without_applying", function()
    local applied = false
    local editor_stub = {
      GetService = function()
        return {
          InitProject = function() return { MapId = "other-map" } end,
          ApplyChanges = function() applied = true end,
        }
      end,
      SaveMap = function() return true end,
    }

    local script = finalize.build_delete_script("expected-map", { "server/old.lua" }, "idem-2")
    assert.has_error(function() run_generated_script(script, editor_stub) end,
      "mapId mismatch: expected expected-map, got other-map")
    assert.is_false(applied)
  end)

  it("test_delete_script_is_idempotent_when_no_targets_remain", function()
    local applied, saved = false, false
    local editor_stub = {
      GetService = function()
        return {
          InitProject = function() return { MapId = "map-1" } end,
          Pull = function() return { ManifestHash = "sha256:0", Modules = {} } end,
          ApplyChanges = function() applied = true end,
        }
      end,
      SaveMap = function() saved = true; return true end,
    }

    local script = finalize.build_delete_script("map-1", { "server/gone.lua" }, "idem-3")
    local res = run_generated_script(script, editor_stub)
    assert.is_false(applied)
    assert.is_false(saved)
    assert.same({ deleted = 0 }, res)
  end)
end)

describe("TestEditorFinalizeRun", function()
  local saved, finalize, calls, scripts_seen, captures, ws_dir
  local MODULES = { "tools.editor_finalize", "tools.seam" }
  local EXE = "C:/Users/fixture/.eggitor/cli/editor-cli.exe"

  before_each(function()
    saved = { modules = {}, print = print }
    for _, name in ipairs(MODULES) do saved.modules[name] = package.loaded[name] end
    calls, scripts_seen, captures = {}, {}, {}
    ws_dir = fs.repo_root() .. "/tmp/editor-finalize-test-" .. tostring(os.time()) .. "-"
      .. tostring(math.random(100000, 999999))
    fs.mkdirp(ws_dir)
    fs.write_file(ws_dir .. "/eggy.json", '{"projectID":"map-99","projectName":"钓鱼图"}\n')

    package.loaded["tools.editor_finalize"] = nil
    package.loaded["tools.seam"] = {
      normalize = function(path) return path end,
      ensure_dir = function(dir) fs.mkdirp(dir) end,
      editor_cli = function() return EXE end,
      exists = function(path)
        if path == EXE then return true end
        return fs.exists(path)
      end,
      capture = function(spec)
        calls[#calls + 1] = spec.argv
        for i = 1, #spec.argv do
          if spec.argv[i] == "--file" and spec.argv[i + 1] then
            scripts_seen[#scripts_seen + 1] = {
              path = spec.argv[i + 1],
              body = fs.slurp(spec.argv[i + 1]),
            }
          end
        end
        local step = table.remove(captures, 1)
        if not step then return 0, "" end
        return step[1], step[2]
      end,
    }
    _G.print = function() end
    finalize = require("tools.editor_finalize")
  end)

  after_each(function()
    for _, name in ipairs(MODULES) do package.loaded[name] = saved.modules[name] end
    _G.print = saved.print
    fs.rmrf(ws_dir)
  end)

  it("test_pushes_changes_and_batch_deletes_owned_while_preserving_foreign", function()
    captures = {
      { 0, VALIDATE_OK },
      { 0, table.concat({
        "codec=mm channel=online",
        "changelist: only-local=1 differs=1 only-on-map=3 unchanged=10",
        "  only-on-map  server/old_a.lua",
        "  only-on-map  client/old_b.lua",
        "  only-on-map  temp/editor_gen.lua",
      }, "\n") .. "\n" },
      { 0, "pushed 2\n" },
      { 0, EXEC_OK },
      { 0, EXEC_OK },
      { 0, table.concat({
        "codec=mm channel=online",
        "changelist: only-local=0 differs=0 only-on-map=1 unchanged=12",
        "  only-on-map  temp/editor_gen.lua",
      }, "\n") .. "\n" },
    }

    local ok, err = finalize.run(ws_dir)
    assert.is_true(ok, tostring(err))
    assert.is_nil(err)
    -- 第 3 次调用为 code push（不带 --delete），第 4 次批量删 owned，第 5 次 SaveMap。
    assert.same({ EXE, "code", "push", "--workspace", ws_dir }, calls[3])
    assert.are.equal("--editor-instance", calls[4][2])
    assert.are.equal("钓鱼图", calls[4][3])
    assert.are.equal("exec", calls[4][4])
    assert.are.equal(2, #scripts_seen)
    assert.matches("server/old_a.lua", scripts_seen[1].body, 1, true)
    assert.matches("client/old_b.lua", scripts_seen[1].body, 1, true)
    assert.is_nil(scripts_seen[1].body:find("temp/editor_gen.lua", 1, true), "不应删三端外文件")
    assert.matches("SaveMap", scripts_seen[2].body, 1, true)
    assert.is_false(fs.exists(scripts_seen[1].path), "临时删除脚本执行完应清理")
    assert.is_false(fs.exists(scripts_seen[2].path), "临时保存脚本执行完应清理")
  end)

  it("test_batches_deletes_when_owned_exceeds_batch_size", function()
    finalize.DELETE_BATCH_SIZE = 2
    captures = {
      { 0, VALIDATE_OK },
      { 0, table.concat({
        "changelist: only-local=0 differs=0 only-on-map=3 unchanged=5",
        "  only-on-map  server/a.lua",
        "  only-on-map  server/b.lua",
        "  only-on-map  server/c.lua",
      }, "\n") .. "\n" },
      { 0, EXEC_OK },
      { 0, EXEC_OK },
      { 0, EXEC_OK },
      { 0, "changelist: only-local=0 differs=0 only-on-map=0 unchanged=5\n" },
    }

    local ok, err = finalize.run(ws_dir)
    assert.is_true(ok, tostring(err))
    assert.are.equal(3, #scripts_seen)
    assert.matches("server/a.lua", scripts_seen[1].body, 1, true)
    assert.matches("server/b.lua", scripts_seen[1].body, 1, true)
    assert.is_nil(scripts_seen[1].body:find("server/c.lua", 1, true))
    assert.matches("server/c.lua", scripts_seen[2].body, 1, true)
    assert.matches("SaveMap", scripts_seen[3].body, 1, true)
  end)

  it("test_defers_exec_budget_warning_to_diff_verification", function()
    captures = {
      { 0, VALIDATE_OK },
      { 0, "changelist: only-local=0 differs=0 only-on-map=1 unchanged=5\n  only-on-map  server/a.lua\n" },
      { 1, '{"success":false,"error":"MCP exec exceeded 5s budget"}' },
      { 0, EXEC_OK },
      { 0, "changelist: only-local=0 differs=0 only-on-map=0 unchanged=5\n" },
    }

    local ok, err = finalize.run(ws_dir)
    assert.is_true(ok, tostring(err))
    assert.is_nil(err)
  end)

  it("test_fails_when_exec_budget_warning_leaves_map_files_behind", function()
    captures = {
      { 0, VALIDATE_OK },
      { 0, "changelist: only-local=0 differs=0 only-on-map=1 unchanged=5\n  only-on-map  server/a.lua\n" },
      { 1, '{"success":false,"error":"MCP exec exceeded 5s budget"}' },
      { 0, EXEC_OK },
      { 0, "changelist: only-local=0 differs=0 only-on-map=1 unchanged=5\n  only-on-map  server/a.lua\n" },
    }

    local ok, err = finalize.run(ws_dir)
    assert.is_nil(ok)
    assert.matches("仍有 1 个未同步文件", err, 1, true)
  end)

  it("test_fails_closed_when_batch_delete_exec_fails", function()
    captures = {
      { 0, VALIDATE_OK },
      { 0, "changelist: only-local=0 differs=0 only-on-map=1 unchanged=5\n  only-on-map  server/a.lua\n" },
      { 1, '{"success":false,"error":"editor busy"}' },
    }

    local ok, err = finalize.run(ws_dir)
    assert.is_nil(ok)
    assert.matches("批量删除", err, 1, true)
    assert.matches("editor busy", err, 1, true)
    assert.is_false(fs.exists(scripts_seen[1].path), "失败时也应清理临时脚本")
  end)
end)
