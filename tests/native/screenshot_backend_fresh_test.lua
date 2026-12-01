-- tools/screenshot.lua 的 --backend / --editor-instance / --verify-fresh 行为单测。
-- 仅经 tools.seam 替身与 tmp/ 临时小文件验证，不接触真实桌面窗口或编辑器进程。
local lfs = require("lfs")
local real_seam = require("tools.seam")

local ROOT = real_seam.normalize(assert(lfs.currentdir()))
local SCRIPT = ROOT .. "/tools/screenshot_capture.ps1"
local CLI_EXE = "C:/Users/tester/.eggitor/cli/editor-cli.exe"

local function write_bytes(path, content)
  real_seam.ensure_dir(path:match("^(.*)/[^/]*$") or ROOT)
  local f = assert(io.open(path, "wb"))
  f:write(content)
  f:close()
end

describe("TestScreenshotBackendParseAndPci", function()
  local shot

  before_each(function()
    package.loaded["tools.screenshot"] = nil
    shot = require("tools.screenshot")
  end)

  it("test_parses_backend_instance_and_verify_fresh", function()
    assert.same({
      backend = "auto",
      editor_instance = "28500",
      verify_fresh = true,
      out = "tmp/a.png",
    }, shot.parse({ "--backend", "auto", "--editor-instance", "28500", "--verify-fresh", "--out", "tmp/a.png" }))
    assert.same({ backend = "editor-cli" }, shot.parse({ "--backend", "editor-cli" }))
    assert.same({ backend = "printwindow" }, shot.parse({ "--backend", "printwindow" }))
  end)

  it("test_rejects_invalid_backend_and_conflicts", function()
    local bad_cases = {
      { "--backend" },
      { "--backend", "bogus" },
      { "--editor-instance" },
      { "--backend", "editor-cli", "--rect", "0,0,10,10" },
      { "--backend", "editor-cli", "--hwnd", "123" },
      { "--backend", "editor-cli", "--all" },
      { "--backend", "editor-cli", "--list" },
      { "--backend", "editor-cli", "--info" },
      { "--backend", "editor-cli", "--screen" },
      { "--backend", "editor-cli", "--window", "client" },
      { "--verify-fresh", "--info" },
      { "--verify-fresh", "--list" },
      { "--verify-fresh", "--all" },
    }
    for _, args in ipairs(bad_cases) do
      local opts, err = shot.parse(args)
      assert.is_nil(opts, table.concat(args, " "))
      assert.is_string(err)
    end
  end)

  it("test_is_pci_host_distinguishes_pci_and_virtual_display", function()
    assert.is_true(shot.is_pci_host("INFO 显卡 PCI pci=2 non_pci=0\nINFO 判定 不确定\nRESULT=OK INFO 不确定"))
    assert.is_true(shot.is_pci_host("INFO 判定 非虚拟屏\nRESULT=OK INFO 非虚拟屏"))
    assert.is_false(shot.is_pci_host("INFO 显卡 PCI pci=1 non_pci=0\nINFO 判定 虚拟屏\nRESULT=OK INFO 虚拟屏"))
    assert.is_false(shot.is_pci_host("INFO 显卡 非PCI pci=0 non_pci=1\nINFO 判定 不确定\nRESULT=OK INFO 不确定"))
    assert.is_false(shot.is_pci_host("INFO 显卡 混合PCI pci=1 non_pci=1\nINFO 判定 不确定\nRESULT=OK INFO 不确定"))
    assert.is_false(shot.is_pci_host("INFO 判定 不确定\nRESULT=OK INFO 不确定"))
  end)

  it("test_is_virtual_display_info_and_classify_not_found_distinguish_causes", function()
    local virtual_info = "INFO 显卡 非PCI pci=0 non_pci=1\nINFO 判定 虚拟屏\nRESULT=OK INFO 虚拟屏"
    assert.is_true(shot.is_virtual_display_info(virtual_info))
    assert.is_true(shot.is_virtual_display_info("INFO 显卡 非PCI pci=0 non_pci=1\nINFO 判定 不确定"))
    assert.is_false(shot.is_virtual_display_info("INFO 显卡 PCI pci=1 non_pci=0\nINFO 判定 非虚拟屏"))

    local virt_no_surface = shot.classify_not_found(
      "WINDOW_NOT_FOUND 找不到编辑器进程（client.exe）可见窗口；当前可见窗口: ",
      virtual_info
    )
    assert.are.equal("VIRTUAL_DISPLAY_NO_SURFACE", virt_no_surface.diag)
    assert.matches("虚拟屏无匹配桌面表面", virt_no_surface.message, 1, true)
    assert.matches("fish_drop_dual_probe.lua", virt_no_surface.message, 1, true)

    local no_client_on_desktop = shot.classify_not_found(
      "WINDOW_NOT_FOUND 找不到编辑器进程（client.exe）可见窗口（当前无运行中的 client.exe 进程）；当前可见窗口: VSCode | Terminal",
      nil
    )
    assert.are.equal("NO_CLIENT_WINDOW", no_client_on_desktop.diag)
    assert.matches("当前无运行中的试玩/编辑器客户端窗口", no_client_on_desktop.message, 1, true)

    local no_client_on_virtual = shot.classify_not_found(
      "WINDOW_NOT_FOUND 找不到编辑器进程（client.exe）可见窗口（当前无运行中的 client.exe 进程）；当前可见窗口: Notepad",
      virtual_info
    )
    assert.are.equal("NO_CLIENT_WINDOW", no_client_on_virtual.diag)
    assert.matches("不回退 editor-cli", no_client_on_virtual.message, 1, true)
    assert.matches("fish_drop_dual_probe.lua", no_client_on_virtual.message, 1, true)

    local cross_desktop = shot.classify_not_found(
      "WINDOW_NOT_FOUND 找不到编辑器进程（client.exe）可见窗口；当前可见窗口: ",
      nil
    )
    assert.are.equal("CROSS_DESKTOP_UNREACHABLE", cross_desktop.diag)
    assert.matches("跨隔离桌面", cross_desktop.message, 1, true)
  end)
end)

describe("TestScreenshotBackendAndFreshMain", function()
  local saved, shot, world, out_text, err_text, created_files

  before_each(function()
    saved = { seam = package.loaded["tools.seam"], stdout = io.stdout, stderr = io.stderr }
    created_files = {}
    world = {
      calls = {},
      sleeps = {},
      files = { [SCRIPT] = true },
      replies = {},
      pwsh = "C:/pwsh/pwsh.exe",
      cli = CLI_EXE,
      cli_err = nil,
    }
    out_text, err_text = "", ""
    package.loaded["tools.seam"] = {
      which = function(name)
        if name == "pwsh" then return world.pwsh end
        return nil
      end,
      editor_cli = function()
        if world.cli then return world.cli end
        return nil, world.cli_err or "找不到 editor-cli"
      end,
      absolute = function() return ROOT end,
      normalize = function(p) return (tostring(p):gsub("\\", "/")) end,
      exists = function(p)
        if world.files[p] ~= nil then return world.files[p] == true end
        return real_seam.exists(p)
      end,
      ensure_dir = function(d) return real_seam.ensure_dir(d) end,
      sleep = function(ms) world.sleeps[#world.sleeps + 1] = ms end,
      capture = function(spec)
        world.calls[#world.calls + 1] = spec.argv
        local reply = table.remove(world.replies, 1) or { 1, "" }
        if type(reply.write) == "table" then
          for path, bytes in pairs(reply.write) do
            write_bytes(path, bytes)
            world.files[path] = true
            created_files[path] = true
          end
        end
        for _, path in ipairs(reply.touch or {}) do
          world.files[path] = true
        end
        return reply[1], reply[2]
      end,
    }
    local function sink(field)
      return {
        write = function(self, ...)
          for _, v in ipairs({ ... }) do
            if field == "out" then
              out_text = out_text .. tostring(v)
            else
              err_text = err_text .. tostring(v)
            end
          end
          return self
        end,
      }
    end
    io.stdout, io.stderr = sink("out"), sink("err")
    package.loaded["tools.screenshot"] = nil
    shot = require("tools.screenshot")
  end)

  after_each(function()
    package.loaded["tools.seam"] = saved.seam
    package.loaded["tools.screenshot"] = nil
    io.stdout, io.stderr = saved.stdout, saved.stderr
    for path in pairs(created_files) do
      pcall(os.remove, path)
    end
  end)

  local function run(args)
    return shot.main(args, { repo_root = ROOT })
  end

  it("test_explicit_editor_cli_backend_works_without_pwsh", function()
    world.pwsh = nil
    local out = ROOT .. "/tmp/ut-shot-cli.png"
    world.replies = {
      {
        0,
        '{"success":true,"width":1345,"height":1009,"validation":"FRAME_VALID"}',
        touch = { out },
      },
    }
    assert.are.equal(0, run({
      "--backend", "editor-cli",
      "--editor-instance", "28500",
      "--out", "tmp/ut-shot-cli.png",
    }))
    assert.same({
      CLI_EXE, "--editor-instance", "28500",
      "screenshot", "game", "--output", out, "--json",
    }, world.calls[1])
    assert.are.equal(out .. "\n", out_text)
    assert.matches("1345x1009", err_text, 1, true)
    assert.matches("FRAME_VALID", err_text, 1, true)
    assert.matches("通道=editor-cli", err_text, 1, true)
  end)

  it("test_explicit_editor_cli_missing_binary_exits_3", function()
    world.cli = nil
    world.cli_err = "找不到 editor-cli"
    assert.are.equal(3, run({ "--backend", "editor-cli", "--out", "tmp/ut-miss.png" }))
    assert.matches("找不到 editor-cli", err_text, 1, true)
  end)

  it("test_explicit_editor_cli_frame_error_exits_1", function()
    world.replies = {
      { 1, '{"success":false,"error":{"code":"FRAME_NEAR_BLACK","message":"black frame"}}' },
    }
    assert.are.equal(1, run({ "--backend", "editor-cli", "--out", "tmp/ut-black.png" }))
    assert.matches("FRAME_NEAR_BLACK", err_text, 1, true)
    assert.are.equal("", out_text)
  end)

  it("test_auto_falls_back_to_editor_cli_on_window_not_found_with_pci_gpu", function()
    local out = ROOT .. "/tmp/ut-auto-fallback.png"
    world.replies = {
      { 1, "RESULT=FAIL WINDOW_NOT_FOUND 找不到编辑器进程可见窗口；当前可见窗口: \n" },
      { 0, "INFO 显卡 PCI pci=2 non_pci=0\nINFO 判定 不确定\nRESULT=OK INFO 不确定\n" },
      {
        0,
        '{"success":true,"width":1345,"height":1009,"validation":"FRAME_VALID"}',
        touch = { out },
      },
    }
    assert.are.equal(0, run({
      "--backend", "auto",
      "--editor-instance", "9999",
      "--out", "tmp/ut-auto-fallback.png",
    }))
    assert.are.equal(3, #world.calls)
    assert.same({
      CLI_EXE, "--editor-instance", "9999",
      "screenshot", "game", "--output", out, "--json",
    }, world.calls[3])
    assert.are.equal(out .. "\n", out_text)
    assert.matches("diag=CROSS_DESKTOP_UNREACHABLE", err_text, 1, true)
    assert.matches("自动回退 editor-cli", err_text, 1, true)
  end)

  it("test_auto_refuses_fallback_on_virtual_display", function()
    world.replies = {
      { 1, "RESULT=FAIL WINDOW_NOT_FOUND 找不到编辑器进程可见窗口；当前可见窗口: \n" },
      { 0, "INFO 显卡 非PCI pci=0 non_pci=1\nINFO 判定 虚拟屏\nRESULT=OK INFO 虚拟屏\n" },
    }
    assert.are.equal(1, run({ "--backend", "auto", "--out", "tmp/ut-auto-virt.png" }))
    assert.are.equal(2, #world.calls)
    assert.matches("不回退 editor-cli", err_text, 1, true)
    assert.matches("diag=VIRTUAL_DISPLAY_NO_SURFACE", err_text, 1, true)
    assert.matches("fish_drop_dual_probe.lua", err_text, 1, true)
    assert.are.equal("", out_text)
  end)

  it("test_default_printwindow_does_not_fallback", function()
    world.replies = {
      { 1, "RESULT=FAIL WINDOW_NOT_FOUND 找不到编辑器进程可见窗口（当前无运行中的 client.exe 进程）；当前可见窗口: Chrome\n" },
    }
    assert.are.equal(1, run({ "--out", "tmp/ut-default.png" }))
    assert.are.equal(1, #world.calls)
    assert.matches("WINDOW_NOT_FOUND", err_text, 1, true)
    assert.matches("diag=NO_CLIENT_WINDOW", err_text, 1, true)
    assert.matches("当前无运行中的试玩/编辑器客户端窗口", err_text, 1, true)
  end)

  it("test_verify_fresh_reports_changed_and_reuses_fallback_backend", function()
    local out = ROOT .. "/tmp/ut-fresh-changed.png"
    world.replies = {
      { 1, "RESULT=FAIL WINDOW_NOT_FOUND 找不到\n" },
      { 0, "INFO 显卡 PCI pci=1 non_pci=0\nRESULT=OK INFO 不确定\n" },
      {
        0,
        '{"success":true,"width":1345,"height":1009,"validation":"FRAME_VALID"}',
        write = { [out] = "PNG_FRAME_1_AAAA" },
      },
      {
        0,
        '{"success":true,"width":1345,"height":1009,"validation":"FRAME_VALID"}',
        write = { [out] = "PNG_FRAME_2_BBBB_EXTRA" },
      },
    }
    assert.are.equal(0, run({
      "--backend", "auto",
      "--editor-instance", "777",
      "--verify-fresh",
      "--out", "tmp/ut-fresh-changed.png",
    }))
    -- 第二帧应直接复用 editor-cli，总共 4 次外部调用（PW失败 + Info + CLI第1帧 + CLI第2帧）
    assert.are.equal(4, #world.calls)
    assert.same({ 300 }, world.sleeps)
    assert.are.equal(out .. "\n", out_text)
    assert.matches("fresh=changed", err_text, 1, true)
    assert.matches("diag=FRESH_FRAME", err_text, 1, true)
    assert.matches("size1=16 size2=22", err_text, 1, true)
  end)

  it("test_verify_fresh_reports_identical_when_bytes_unchanged", function()
    local out = ROOT .. "/tmp/ut-fresh-same.png"
    world.replies = {
      {
        0,
        '{"success":true,"width":800,"height":600,"validation":"FRAME_VALID"}',
        write = { [out] = "PNG_IDENTICAL_BYTES" },
      },
      {
        0,
        '{"success":true,"width":800,"height":600,"validation":"FRAME_VALID"}',
        write = { [out] = "PNG_IDENTICAL_BYTES" },
      },
    }
    assert.are.equal(0, run({
      "--backend", "editor-cli",
      "--verify-fresh",
      "--out", "tmp/ut-fresh-same.png",
    }))
    assert.same({ 300 }, world.sleeps)
    assert.are.equal(out .. "\n", out_text)
    assert.matches("fresh=identical", err_text, 1, true)
    assert.matches("diag=STALE_FRAME", err_text, 1, true)
  end)
end)
