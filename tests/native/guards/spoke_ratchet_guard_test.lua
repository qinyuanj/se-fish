-- Spoke 架构边界与上游双包零变更守卫（ADR-0022 / ADR-0032 §4、§5）：
-- 失败方式先列：
--   1. 服务端 Spoke 编排与玩法树（server.server_runtime、server.gameplay.*）反向 require
--      能力宿主叶子（server.ability_api、server.ability_behaviors.*）→ 破坏单向注入边界；
--   2. 就地修改 common/packages/spoke/ 或 common/packages/spoke_eggy/ 或与 docs/packages-reference.md
--      记录的上游 SHA 漂移 → 破坏上游双包零扩展边界；
--   3. Spoke 命名空间及能力宿主出现未保存句柄的裸 :Connect( → 局部信号无法在清理阶段回收。
-- 原过渡期存量债务水位（OwnedUnits、MgrMap、活鱼旧模块）已在 #316 清零，
-- 现由 naming_guard_test、source_guard_test、static_require_test 与 arch_policy_test 接手。

local Arch = require("tools.arch_policy")
local sha256 = require("tools.sha256")
local fs = require("tests.support.fs_fixture")
local lfs = require("lfs")

-- 上游双包完整性基线（与 docs/packages-reference.md 同步；上游整包升级时一并更新）。
local UPSTREAM_SPOKE_SHA = "f76b7c11c8548d98f86f1f9324b9451fee1e48d5"
local PACKAGE_SNAPSHOTS = {
  {
    root = "common/packages/spoke",
    file_count = 35,
    tree_sha256 = "c15a0a195265875aef3781aa45b22fe2b1278e38f4ab3ed0fe40754ae2f168c7",
  },
  {
    root = "common/packages/spoke_eggy",
    file_count = 1,
    tree_sha256 = "9dbf45fb60250c49af6b381536697b83980ddbfcaa64f1fe7e4af3744724ad42",
  },
}

local BUSINESS_ROOTS = { "client", "common", "server" }

local function fail(fmt, ...)
  assert.is_true(false, string.format(fmt, ...))
end

local function walk_files(root, skip_packages, out)
  out = out or {}
  local attr = lfs.attributes(root)
  if not attr or attr.mode ~= "directory" then return out end
  for _, name in ipairs(fs.list_dir(root)) do
    local full = root .. "/" .. name
    local mode = lfs.attributes(full, "mode")
    if mode == "directory" then
      if name ~= "_trigger" and (not skip_packages or name ~= "packages") then
        walk_files(full, skip_packages, out)
      end
    elseif mode == "file" then
      out[#out + 1] = full
    end
  end
  table.sort(out)
  return out
end

local function business_lua_files()
  local out = {}
  for _, root in ipairs(BUSINESS_ROOTS) do
    for _, path in ipairs(walk_files(root, true)) do
      if path:match("%.lua$") then
        out[#out + 1] = path
      end
    end
  end
  table.sort(out)
  return out
end

local function package_tree_fingerprint(relative_root)
  local files = walk_files(relative_root, false)
  local manifest = {}
  for _, full_path in ipairs(files) do
    local raw = assert(fs.slurp(full_path), "读不到包内文件: " .. full_path)
    manifest[#manifest + 1] = full_path .. ":" .. sha256.hex(raw)
  end
  return #files, sha256.hex(table.concat(manifest, "\n"))
end

local function is_managed_connect_file(path)
  return path == "common/rules/spoke_clock.lua"
    or path == "server/runtime/server_runtime.lua"
    or path:match("^server/gameplay/") ~= nil
    or path == "server/host/ability_api.lua"
    or path:match("^server/host/ability_behaviors/") ~= nil
    or path:match("^client/store/") ~= nil
    or path:match("^client/views/") ~= nil
end

-- 仅识别真实赋值 `=`（排除 `==`、`~=`、`<=`、`>=`）。
local function has_assignment(statement)
  local from = 1
  while true do
    local eq = statement:find("=", from, true)
    if not eq then return false end
    local prev = eq > 1 and statement:sub(eq - 1, eq - 1) or ""
    local next_ch = statement:sub(eq + 1, eq + 1)
    if next_ch ~= "=" and not prev:match("[=~<>]") then
      return true
    end
    from = eq + 1
  end
end

describe("Spoke 架构边界与双包守卫", function()
  describe("Spoke 命名空间单向依赖与连接句柄守卫", function()
    it("分层门禁拦截服务端玩法树与运行时对能力宿主的直接依赖", function()
      local valid = Arch.check(Arch.policy, {
        modules = {
          "common.rules.spoke_clock",
          "common.rules.game_cfg",
          "common.packages.spoke.api",
          "server.rules.player_data",
          "server.rules.swing_registry",
          "server.gameplay.player_tree.player_tree",
          "server.host.ability_behaviors.melee_hit",
          "client.host.game_ui",
          "client.main",
          "client.store.client_store",
          "client.views.root_view",
          "server.host.ability_api",
        },
        edges = {
          { from = "common.rules.spoke_clock", to = "common.packages.spoke.api" },
          { from = "server.gameplay.player_tree.player_tree", to = "common.rules.spoke_clock" },
          { from = "server.gameplay.player_tree.player_tree", to = "server.rules.player_data" },
          { from = "server.host.ability_behaviors.melee_hit", to = "server.rules.swing_registry" },
          { from = "client.store.client_store", to = "common.rules.spoke_clock" },
          { from = "client.main", to = "client.store.client_store" },
          { from = "client.views.root_view", to = "client.host.game_ui" },
          { from = "server.host.ability_api", to = "common.rules.game_cfg" },
        },
      })
      assert.is_true(valid.ok, valid.message)

      local invalid_edges = {
        { from = "server.gameplay.player_tree.player_tree", to = "server.host.ability_behaviors.melee_hit" },
        { from = "server.gameplay.player_tree.player_tree", to = "server.host.ability_api" },
        { from = "server.runtime.server_runtime", to = "server.host.ability_behaviors.melee_hit" },
        { from = "server.runtime.server_runtime", to = "server.host.ability_api" },
        { from = "server.host.ability_behaviors.melee_hit", to = "server.gameplay.player_tree.player_tree" },
        { from = "server.host.ability_api", to = "server.gameplay.player_tree.player_tree" },
        { from = "client.store.client_store", to = "client.views.root_view" },
        { from = "client.views.root_view", to = "client.store.client_store" },
      }
      for _, edge in ipairs(invalid_edges) do
        local result = Arch.check(Arch.policy, {
          modules = { edge.from, edge.to },
          edges = { edge },
        })
        if result.ok then
          fail("门禁未拦截反向依赖：%s -> %s", edge.from, edge.to)
        end
      end
    end)

    it("真实仓库零反向依赖且受管模块不含未保存句柄的裸 :Connect(", function()
      local graph = assert(Arch.scan(".", Arch.policy))
      local result = Arch.check(Arch.policy, graph)
      local reverse_deps = {}
      for _, violation in ipairs(result.violations) do
        if violation.rule == "spoke_no_legacy_reverse_dep" then
          reverse_deps[#reverse_deps + 1] = violation.from .. " -> " .. violation.to
        end
      end
      assert.same({}, reverse_deps)

      local bad_connects = {}
      for _, path in ipairs(business_lua_files()) do
        if is_managed_connect_file(path) then
          local src = assert(fs.slurp(path), "读不到源码: " .. path)
          local code = src:find("Connect", 1, true) and Arch.code_only(src) or ""
          local line_no = 0
          for line in (code .. "\n"):gmatch("([^\n]*)\n") do
            line_no = line_no + 1
            local pos = line:find(":%s*Connect%s*%(")
            if pos then
              local statement = line:sub(1, pos - 1):match("[^;]*$") or ""
              local managed = has_assignment(statement)
                or statement:find("%f[%w_]return%f[^%w_]") ~= nil
              if not managed then
                bad_connects[#bad_connects + 1] = path .. ":" .. line_no .. " 出现未保存句柄的裸 :Connect("
              end
            end
          end
        end
      end
      assert.same({}, bad_connects)
    end)
  end)

  describe("spoke 与 spoke_eggy 上游双包零变更守卫", function()
    it("双包文件数与整树 SHA-256 与基线一致，且 docs/packages-reference.md 记录同源 SHA", function()
      local doc = assert(fs.slurp("docs/packages-reference.md"), "读不到 docs/packages-reference.md")
      local sha_hits = 0
      for _ in doc:gmatch(UPSTREAM_SPOKE_SHA) do
        sha_hits = sha_hits + 1
      end
      if sha_hits < 2 then
        fail("docs/packages-reference.md 须同时记录 spoke 与 spoke_eggy 的上游 SHA %s（实际命中 %d 处）",
          UPSTREAM_SPOKE_SHA, sha_hits)
      end

      for _, expected in ipairs(PACKAGE_SNAPSHOTS) do
        local count, digest = package_tree_fingerprint(expected.root)
        if count ~= expected.file_count or digest ~= expected.tree_sha256 then
          fail(
            "上游包 %s 已被修改（文件数 %d vs 基线 %d；SHA-256 %s vs 基线 %s）。"
              .. "严禁就地修改 spoke/spoke_eggy；整包升级请按 docs/packages-reference.md 同步上游 SHA 与本守卫。",
            expected.root, count, expected.file_count, digest, expected.tree_sha256
          )
        end
      end
    end)
  end)
end)
