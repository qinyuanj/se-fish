-- 代码级机械门禁集合：将原 CODING_STANDARDS.md / ADR-0033 / ADR-0045 中可机械判定的规则固化为可执行检查。
-- 挂入 tests/native/guards/source_guard_test.lua 与 naming_guard_test.lua，随 fast/guards/full/CI 自动运行。
local lfs = require("lfs")
local Arch = require("tools.arch_policy")
local pcall_audit = require("tools.pcall_audit")

local M = {}

local ROOTS = { "client", "common", "server" }
local SKIP_DIRS = { packages = true, _trigger = true }

-- ADR-0033：SE 顶层保留名（内置全局 + EggyAPI.lua 全部 *Service 的静态基线，启动时也会动态补充解析 EggyAPI.lua）。
local STATIC_RESERVED_TOP = {
  "world", "mapdata", "game", "camps",
  "achievementservice", "activityservice", "adservice", "analyticsservice",
  "animationservice", "assetservice", "audioservice", "avatarservice",
  "chatservice", "cloudservice", "collectionservice", "commerceservice",
  "configservice", "datastoreservice", "debrisservice", "dialogueservice",
  "effectservice", "eventservice", "friendservice", "gameservice",
  "groupservice", "httpservice", "inputservice", "inventoryservice",
  "leaderboardservice", "localizationservice", "logservice", "marketplaceservice",
  "matchmakingservice", "memorystoreservice", "navigationservice", "networkservice",
  "notificationservice", "pathfindingservice", "physicsservice", "playerservice",
  "policyservice", "proximitypromptservice", "questservice", "rankingservice",
  "replicatedstorageservice", "runservice", "saveservice", "sceneservice",
  "serverstorageservice", "shopservice", "socialservice", "soundservice",
  "statsservice", "taskservice", "teamservice", "teleportservice",
  "textchatservice", "timerservice", "tweenservice", "uiservice",
  "userinputservice", "voiceservice", "worldservice",
}

-- ADR-0045 §四：已查实不可用/废弃平台 API，三端业务代码一律禁止接入。
local UNAVAILABLE_PLATFORM_APIS = {
  { id = "MemoryStoreService", why = "ADR-0045 §四：无实际运行时实现，不可接入" },
  { id = "PromptGameInvite", why = "ADR-0045 §四：废弃分享接口，不可接入" },
  { id = "PromptLinkSharingAsync", why = "ADR-0045 §四：废弃分享接口，不可接入" },
  { id = "ChangeServerAsync", why = "ADR-0045 §四：编辑器不可用跨服传送接口" },
  { id = "ApplyIngameMatchAsync", why = "ADR-0045 §四：编辑器不可用跨服匹配接口" },
  { id = "ReserveServerAsync", why = "ADR-0045 §四：编辑器不可用跨服预留接口" },
  { id = "TeleportAsync", why = "ADR-0045 §四：编辑器不可用跨服传送接口" },
}

local function normalize(path)
  local p = tostring(path or "."):gsub("\\", "/")
  return (p:gsub("/+$", ""))
end

local function join(root, rel)
  if root == "." or root == "" then return rel end
  return root .. "/" .. rel
end

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local body = f:read("a")
  f:close()
  return body
end

local function is_dir(path)
  return lfs.attributes(path, "mode") == "directory"
end

local function walk_business_lua(root, skip_test, out)
  out = out or {}
  local function walk(full_dir, rel_dir)
    if not is_dir(full_dir) then return end
    for entry in lfs.dir(full_dir) do
      if entry ~= "." and entry ~= ".." then
        local full = full_dir .. "/" .. entry
        local rel = rel_dir .. "/" .. entry
        local mode = lfs.attributes(full, "mode")
        if mode == "directory" then
          if not SKIP_DIRS[entry] and not (skip_test and entry == "test") then
            walk(full, rel)
          end
        elseif mode == "file" and entry:match("%.lua$") then
          out[#out + 1] = { full = full, rel = rel }
        end
      end
    end
  end
  for _, top in ipairs(ROOTS) do
    walk(join(root, top), top)
  end
  table.sort(out, function(a, b) return a.rel < b.rel end)
  return out
end

local function strip_comments_keep_strings(src)
  local out = {}
  local i, n = 1, #src
  while i <= n do
    local ch = src:sub(i, i)
    if ch == '"' or ch == "'" then
      local q = ch
      local j = i + 1
      while j <= n do
        local c = src:sub(j, j)
        if c == "\\" then
          j = j + 2
        elseif c == q then
          j = j + 1
          break
        else
          j = j + 1
        end
      end
      out[#out + 1] = src:sub(i, j - 1)
      i = j
    elseif src:sub(i, i + 1) == "--" then
      local eq = src:match("^%-%-%[(=*)%[", i)
      if eq then
        local close = "]" .. eq .. "]"
        local _, e = src:find(close, i + 4 + #eq, true)
        local seg = e and src:sub(i, e) or src:sub(i)
        out[#out + 1] = (seg:gsub("[^\n]", " "))
        i = e and (e + 1) or (n + 1)
      else
        local nl = src:find("\n", i, true)
        i = nl or (n + 1)
      end
    else
      out[#out + 1] = ch
      i = i + 1
    end
  end
  return table.concat(out)
end

-- G1：pcall 静默基线检查（tools/pcall_audit.lua）
function M.check_pcall_baseline(root)
  root = normalize(root)
  local report, aerr = pcall_audit.audit(root)
  if not report then return { "pcall_audit 扫描失败: " .. tostring(aerr) } end
  local baseline, missing = pcall_audit.read_baseline(root)
  if not baseline then return { "pcall_audit 基线读取失败: " .. tostring(missing) } end
  if missing then return { "缺少 " .. pcall_audit.BASELINE } end
  local violations = pcall_audit.check(report, baseline)
  local bad = {}
  for _, v in ipairs(violations) do
    bad[#bad + 1] = string.format("%s silent pcall=%d > 基线 %d（L%s）",
      v.path, v.actual, v.baseline, table.concat(v.lines, ",L"))
  end
  return bad
end

-- 加载 SE 保留顶层名集合（静态基线 + 动态解析 EggyAPI.lua）。
function M.reserved_top_names(root)
  root = normalize(root)
  local set = {}
  for _, name in ipairs(STATIC_RESERVED_TOP) do set[name] = true end
  local api = read_file(join(root, "EggyAPI.lua"))
  if api then
    for cls in api:gmatch("%-%-%-@class%s+([%a_][%w_]*Service)%f[^%w_]") do
      set[cls:lower()] = true
    end
  end
  return set
end

-- G2：ADR-0033 三端顶层目录/文件不得与 SE 内置服务重名。
function M.check_se_reserved_top_level(root)
  root = normalize(root)
  local reserved = M.reserved_top_names(root)
  local bad = {}
  for _, top in ipairs(ROOTS) do
    local dir = join(root, top)
    if is_dir(dir) then
      for entry in lfs.dir(dir) do
        if entry ~= "." and entry ~= ".." and not SKIP_DIRS[entry] then
          local full = dir .. "/" .. entry
          local mode = lfs.attributes(full, "mode")
          local stem = nil
          if mode == "directory" then
            stem = entry
          elseif mode == "file" and entry:match("%.lua$") then
            stem = entry:gsub("%.lua$", "")
          end
          if stem and reserved[stem:lower()] then
            bad[#bad + 1] = string.format("%s/%s 与 SE 内置服务/保留顶层名冲突（ADR-0033）", top, entry)
          end
        end
      end
    end
  end
  table.sort(bad)
  return bad
end

-- G3：禁止目录已有语义的冗余前后缀（client/views/*_view.lua、server/gameplay/player/player_*.lua）。
function M.check_redundant_affixes(root)
  root = normalize(root)
  local bad = {}
  for _, item in ipairs(walk_business_lua(root, true)) do
    local base = item.rel:match("([^/]+)$") or ""
    if item.rel:match("^client/views/") and base:match("_view%.lua$") then
      bad[#bad + 1] = item.rel .. " 禁止在 client/views/ 下重复 _view 后缀"
    elseif item.rel:match("^server/gameplay/player/") and base:match("^player_.+%.lua$") then
      bad[#bad + 1] = item.rel .. " 禁止在 server/gameplay/player/ 下重复 player_ 前缀"
    end
  end
  table.sort(bad)
  return bad
end

-- G4：ADR-0045 §四 不可用平台 API 全端封禁（剥注释保字符串，捕获 GetService("MemoryStoreService") 等）。
function M.check_unavailable_platform_apis_source(rel, src)
  local bad = {}
  local cleaned = strip_comments_keep_strings(tostring(src or ""))
  local line_no = 0
  for line in (cleaned .. "\n"):gmatch("([^\n]*)\n") do
    line_no = line_no + 1
    for _, rule in ipairs(UNAVAILABLE_PLATFORM_APIS) do
      if line:find("%f[%w_]" .. rule.id .. "%f[^%w_]") then
        bad[#bad + 1] = string.format("%s:%d 禁止使用 %s（%s）", rel, line_no, rule.id, rule.why)
      end
    end
  end
  return bad
end

function M.check_unavailable_platform_apis(root)
  root = normalize(root)
  local bad = {}
  for _, item in ipairs(walk_business_lua(root, true)) do
    local src = read_file(item.full)
    if src then
      for _, hit in ipairs(M.check_unavailable_platform_apis_source(item.rel, src)) do
        bad[#bad + 1] = hit
      end
    end
  end
  table.sort(bad)
  return bad
end

-- G5：禁止 Signal:Wait()（仅允许 Task:Wait(...) 或 task_service():Wait(...)）。
function M.check_signal_wait_source(rel, src)
  local code = Arch.code_only(tostring(src or ""))
  local bad = {}
  local line_no = 0
  for line in (code .. "\n"):gmatch("([^\n]*)\n") do
    line_no = line_no + 1
    local pos = 1
    while true do
      local s, e = line:find(":%s*Wait%s*%(", pos)
      if not s then break end
      local before = line:sub(1, s - 1):match("^(.-)%s*$") or ""
      local allowed = before:match("%f[%w_]Task$") ~= nil
        or before:match("task_service%s*%(%s*%)$") ~= nil
      if not allowed then
        bad[#bad + 1] = string.format("%s:%d 禁止 Signal:Wait()（仅允许 Task:Wait / task_service():Wait）", rel, line_no)
      end
      pos = e + 1
    end
  end
  return bad
end

function M.check_signal_wait(root)
  root = normalize(root)
  local bad = {}
  for _, item in ipairs(walk_business_lua(root, true)) do
    local src = read_file(item.full)
    if src and src:find("Wait", 1, true) then
      for _, hit in ipairs(M.check_signal_wait_source(item.rel, src)) do
        bad[#bad + 1] = hit
      end
    end
  end
  table.sort(bad)
  return bad
end

-- G8：禁止 `~= nil or true` / `== nil or true` 恒真短路死逻辑（消融评测高频复现失败模式）。
function M.check_tautology_or_true_source(rel, src)
  local code = Arch.code_only(tostring(src or ""))
  local bad = {}
  local line_no = 0
  for line in (code .. "\n"):gmatch("([^\n]*)\n") do
    line_no = line_no + 1
    if line:find("[~=]=%s*nil%s+or%s+true%f[^%w_]") then
      bad[#bad + 1] = string.format("%s:%d 禁止恒真短路表达式（~= nil or true / == nil or true）", rel, line_no)
    end
  end
  return bad
end

function M.check_tautology_or_true(root)
  root = normalize(root)
  local bad = {}
  for _, item in ipairs(walk_business_lua(root, true)) do
    local src = read_file(item.full)
    if src and src:find("or true", 1, true) then
      for _, hit in ipairs(M.check_tautology_or_true_source(item.rel, src)) do
        bad[#bad + 1] = hit
      end
    end
  end
  table.sort(bad)
  return bad
end

-- G9：禁止 client/views/ 将描边令牌 OUTLINE_* 错当面板背景色赋给 Color / ImageColor / bg。
function M.check_outline_token_as_bg_source(rel, src)
  if not rel:match("^client/views/") then return {} end
  local code = Arch.code_only(tostring(src or ""))
  local bad = {}
  local line_no = 0
  for line in (code .. "\n"):gmatch("([^\n]*)\n") do
    line_no = line_no + 1
    if line:find("OUTLINE_[%u_]+") then
      local is_bg_assign = line:find("%f[%w_]bg%s*=%s*[^,\n;]*OUTLINE_")
        or line:find("%f[%w_]ImageColor%s*=%s*[^,\n;]*OUTLINE_")
        or line:find("%.Color%s*=%s*[^,\n;]*OUTLINE_")
      if is_bg_assign then
        bad[#bad + 1] = string.format("%s:%d 禁止将描边色令牌 OUTLINE_* 用作背景色", rel, line_no)
      end
    end
  end
  return bad
end

function M.check_outline_token_as_bg(root)
  root = normalize(root)
  local bad = {}
  for _, item in ipairs(walk_business_lua(root, true)) do
    if item.rel:match("^client/views/") then
      local src = read_file(item.full)
      if src and src:find("OUTLINE_", 1, true) then
        for _, hit in ipairs(M.check_outline_token_as_bg_source(item.rel, src)) do
          bad[#bad + 1] = hit
        end
      end
    end
  end
  table.sort(bad)
  return bad
end

function M.self_test()
  local bad = {}
  local function expect(ok, msg)
    if not ok then bad[#bad + 1] = msg end
  end
  expect(#M.check_signal_wait_source("server/a.lua", "sig:Wait()") == 1, "应拦截 Signal:Wait")
  expect(#M.check_signal_wait_source("server/a.lua", "Task:Wait(1)\ntask_service():Wait(1)") == 0, "应放行 Task:Wait")
  expect(#M.check_unavailable_platform_apis_source("server/a.lua", 'game:GetService("MemoryStoreService")') == 1, "应拦截 MemoryStoreService")
  expect(#M.check_unavailable_platform_apis_source("server/a.lua", "TeleportAsync(1)") == 1, "应拦截 TeleportAsync")
  expect(#M.check_unavailable_platform_apis_source("server/a.lua", "-- MemoryStoreService\nlocal ok = 1") == 0, "应忽略注释")
  expect(#M.check_tautology_or_true_source("server/a.lua", "return x ~= nil or true") == 1, "应拦截恒真 or true")
  expect(#M.check_tautology_or_true_source("server/a.lua", "return ok == true") == 0, "应放行正常布尔返回")
  expect(#M.check_outline_token_as_bg_source("client/views/a.lua", "local s = { bg = Tokens.COLOR.OUTLINE_GOLD }") == 1, "应拦截 OUTLINE_* 作背景")
  expect(#M.check_outline_token_as_bg_source("client/views/a.lua", "local s = { outline_color = Tokens.COLOR.OUTLINE_GOLD }") == 0, "应放行 outline_color")
  local reserved = M.reserved_top_names(".")
  expect(reserved["world"] == true and reserved["datastoreservice"] == true, "应包含 SE 顶层保留名")
  return bad
end

function M.run_all(root)
  local bad = {}
  local checks = {
    M.check_pcall_baseline,
    M.check_se_reserved_top_level,
    M.check_redundant_affixes,
    M.check_unavailable_platform_apis,
    M.check_signal_wait,
    M.check_tautology_or_true,
    M.check_outline_token_as_bg,
  }
  for _, fn in ipairs(checks) do
    for _, hit in ipairs(fn(root)) do
      bad[#bad + 1] = hit
    end
  end
  return bad
end

return M
