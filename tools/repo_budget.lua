-- 三级仓库体积预算门禁：产品分级上限 / 开发区分级上限 / 非知识类趋零。
-- 沿用 tools/size_baseline.txt 的纯文本基线与只收窄棘轮手法，接入 lua tools/cli.lua size 与 guards 车道。
-- 退出语义由调用方（tools/size_budget.lua）收口；本模块提供纯分类、聚合、比对与基线读写。
local lfs = require("lfs")
local seam = require("tools.seam")
local deploy_plan = require("tools.deploy_plan")

local M = {}

M.BASELINE = "tools/repo_budget_baseline.txt"

-- 有序规则表：自上而下首次命中即归桶。必须覆盖全仓全部受管（git tracked）文件；
-- 任何未命中规则的 tracked 文件记为 unclassified 并判红。
M.BUCKETS = {
  -- 二级前置拦截：Studio 运行时测试框架（物理位于三端以适配引擎加载边界，但计入 dev 分级预算，不污染 product 桶；ADR-0047）
  {
    name = "dev-studio-tests",
    tier = "dev",
    label = "Studio 运行时测试框架 client/common/server/test/（分级上限）",
    patterns = { "^client/test/", "^common/test/", "^server/test/" },
  },
  -- 一级：产品出货集（分级字节上限，文件数 * 不锁死；一级出货清单由 ship_manifest_guard_test 守卫、单文件由 5500 token 守卫）
  {
    name = "product",
    tier = "product",
    label = "产品出货集（分级上限）",
    patterns = { "^client/", "^common/", "^server/" },
  },
  -- 三级：已移出 Git 的本地开发期保留内容（趋零锁定 0 B / 0 文件，防 git add -f 回流）
  -- 放在 dev-docs 之前，先于 ^docs/ 截获 docs/design/ 与 docs/uml/。
  {
    name = "zero-design-bin",
    tier = "zero",
    label = "本地保留：策划二进制源表 docs/design/（趋零）",
    patterns = { "^docs/design/" },
    -- 技术方案 Markdown 是知识文档，落入 dev-docs 计量。
    except = { "^docs/design/[^/]+%.md$" },
  },
  {
    name = "zero-metrics",
    tier = "zero",
    label = "本地保留：质量快照缓存 .metrics/（趋零）",
    patterns = { "^%.metrics/" },
  },
  {
    name = "zero-uml",
    tier = "zero",
    label = "本地保留：架构图投影 docs/uml/（趋零）",
    patterns = { "^docs/uml/" },
  },
  {
    name = "zero-editor-stub",
    tier = "zero",
    label = "本地保留：编辑时存根 EggyEditorAPI.lua（趋零）",
    patterns = { "^EggyEditorAPI%.lua$" },
  },
  {
    name = "zero-evidence",
    tier = "zero",
    label = "本地保留：试玩会话记录 evidence/（趋零）",
    patterns = { "^evidence/" },
  },
  -- 二级：共享开发区知识与工程资产（同仓分区，分级上限）
  {
    name = "dev-tests",
    tier = "dev",
    label = "测试与守卫 tests/（分级上限）",
    patterns = { "^tests/" },
  },
  {
    name = "dev-tools",
    tier = "dev",
    label = "工具链与工程配置 tools/ types/ .github/ 根配置（分级上限）",
    patterns = {
      "^tools/", "^types/", "^%.github/", "^%.vscode/",
      "^%.busted$", "^%.emmyrc%.json$", "^%.gitignore$", "^%.gitattributes$",
      "^eggy%.json$", "^policy%.edn$", "^uml%-quality%.json$",
    },
  },
  {
    name = "dev-docs",
    tier = "dev",
    label = "知识文档 docs/ 与根 Markdown（分级上限）",
    patterns = {
      "^docs/", "^AGENTS%.md$", "^CODING_STANDARDS%.md$", "^GLOSSARY%.md$", "^DESIGN%.md$",
    },
  },
  {
    name = "dev-skills",
    tier = "dev",
    label = "仓内受管技能 .agents/ .dsh/（分级上限）",
    patterns = { "^%.agents/", "^%.dsh/" },
  },
  {
    name = "dev-engine-refs",
    tier = "dev",
    label = "CI 只读引擎真源 EggyAPI.lua 与 data/（分级上限）",
    patterns = { "^EggyAPI%.lua$", "^data/" },
  },
}

local BUCKET_BY_NAME = {}
for _, b in ipairs(M.BUCKETS) do
  BUCKET_BY_NAME[b.name] = b
end

local NON_GIT_TREES = {
  ".agents/skills/verify-se-fish",
  ".dsh/skills/spoke",
  ".github",
  "client",
  "common",
  "data",
  "docs",
  "server",
  "tests",
  "tools",
  "types",
}

local NON_GIT_FILES = {
  ".agents/skills.json",
  ".vscode/launch.json",
}

local IGNORED_ROOT_FILES = {
  [".DS_Store"] = true,
  ["Thumbs.db"] = true,
  ["desktop.ini"] = true,
  ["log.txt"] = true,
  ["luacov.report.out"] = true,
  ["luacov.stats.out"] = true,
  ["decisions.tsv"] = true,
  ["EggyEditorAPI.lua"] = true,
}

function M.classify(path)
  local p = tostring(path or ""):gsub("\\", "/"):gsub("^%./", "")
  for _, b in ipairs(M.BUCKETS) do
    local excluded = false
    for _, pat in ipairs(b.except or {}) do
      if p:match(pat) then excluded = true end
    end
    if not excluded then
      for _, pat in ipairs(b.patterns) do
        if p:match(pat) then return b.name, b.tier end
      end
    end
  end
  return nil, nil
end

-- 纯聚合：输入 { { path = ..., bytes = ... }, ... }，返回每桶统计与未分类清单。
function M.aggregate(entries)
  local buckets = {}
  for _, b in ipairs(M.BUCKETS) do
    buckets[b.name] = { name = b.name, tier = b.tier, label = b.label, files = 0, bytes = 0 }
  end
  local unclassified = {}
  local total_files, total_bytes = 0, 0
  for _, item in ipairs(entries or {}) do
    local bytes = tonumber(item.bytes) or 0
    total_files = total_files + 1
    total_bytes = total_bytes + bytes
    local bname = M.classify(item.path)
    if bname then
      local stat = buckets[bname]
      stat.files = stat.files + 1
      stat.bytes = stat.bytes + bytes
    else
      unclassified[#unclassified + 1] = item.path
    end
  end
  table.sort(unclassified)
  return {
    buckets = buckets,
    unclassified = unclassified,
    total_files = total_files,
    total_bytes = total_bytes,
  }
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  if not f then return nil, err end
  local body = f:read("a")
  f:close()
  return body
end

-- 解析基线文本：每行 `桶名:级别:上限字节:上限文件`（上限文件可为 `*` 表示不限）。
function M.parse_baseline(text)
  local map = {}
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    local trimmed = line:match("^%s*(.-)%s*$")
    if trimmed ~= "" and trimmed:sub(1, 2) ~= "--" then
      local name, tier, bytes_str, files_str = trimmed:match("^(%S+):(%a+):(%d+):(%S+)$")
      local max_bytes = tonumber(bytes_str)
      local max_files
      if files_str == "*" then
        max_files = false
      else
        max_files = tonumber(files_str)
      end
      if not name or not BUCKET_BY_NAME[name] or BUCKET_BY_NAME[name].tier ~= tier
        or not max_bytes or max_bytes < 0
        or (files_str ~= "*" and (not max_files or max_files < 0))
      then
        return nil, "仓库体积基线行无效: " .. trimmed
      end
      if map[name] then
        return nil, "仓库体积基线重复条目: " .. name
      end
      map[name] = {
        name = name,
        tier = tier,
        max_bytes = max_bytes,
        max_files = max_files,
      }
    end
  end
  return map
end

function M.read_baseline(root)
  local path = root .. "/" .. M.BASELINE
  if lfs.attributes(path) == nil then return {}, true end
  local body, err = read_file(path)
  if not body then return nil, "读取仓库体积基线失败: " .. tostring(err) end
  local map, perr = M.parse_baseline(body)
  if not map then return nil, perr end
  return map, false
end

function M.format_baseline(stats, prev_baseline)
  local lines = {
    "-- 三级仓库体积预算基线：产品分级上限 / 开发区分级上限 / 非知识类趋零。",
    "-- 逐行格式：桶名:级别:上限字节:上限文件（上限文件为 * 表示不限文件数）。",
    "-- 棘轮只许收窄：lua tools/cli.lua size --update-baseline 拒绝调高任何上限。",
  }
  for _, b in ipairs(M.BUCKETS) do
    local cur = stats.buckets[b.name]
    local prev = prev_baseline and prev_baseline[b.name]
    local max_bytes, max_files
    if (b.tier == "product" or b.tier == "dev") and prev then
      -- 产品与开发区分级上限在 --update-baseline 时保持设定上限，避免把日常迭代与合规拆文件余量压死。
      max_bytes = prev.max_bytes
      max_files = prev.max_files
    else
      max_bytes = cur.bytes
      max_files = cur.files
    end
    lines[#lines + 1] = string.format("%s:%s:%d:%s",
      b.name, b.tier, max_bytes, max_files == false and "*" or tostring(max_files))
  end
  return table.concat(lines, "\n") .. "\n"
end

function M.write_baseline(root, stats, prev_baseline)
  local text = M.format_baseline(stats, prev_baseline)
  local f, err = io.open(root .. "/" .. M.BASELINE, "wb")
  if not f then return nil, err end
  local ok, werr = f:write(text)
  f:close()
  if not ok then return nil, werr end
  return true
end

-- 纯比对：校验未分类路径、缺失基线条目、字节超限、文件数超限。
function M.check(stats, baseline)
  local violations = {}
  for _, path in ipairs(stats.unclassified or {}) do
    violations[#violations + 1] = {
      kind = "unclassified",
      bucket = path,
      message = "未归入三级体积预算的受管路径: " .. path,
    }
  end
  for _, b in ipairs(M.BUCKETS) do
    local cur = stats.buckets[b.name]
    local limit = baseline and baseline[b.name]
    if not limit then
      violations[#violations + 1] = {
        kind = "missing_baseline",
        bucket = b.name,
        message = "基线缺少桶定义: " .. b.name,
      }
    else
      if cur.bytes > limit.max_bytes then
        violations[#violations + 1] = {
          kind = "bytes_exceeded",
          bucket = b.name,
          tier = b.tier,
          actual = cur.bytes,
          limit = limit.max_bytes,
          message = string.format("%s（%s）字节超限: %d B > 上限 %d B（超 +%d B）",
            b.name, b.tier, cur.bytes, limit.max_bytes, cur.bytes - limit.max_bytes),
        }
      end
      if limit.max_files ~= false and cur.files > limit.max_files then
        violations[#violations + 1] = {
          kind = "files_exceeded",
          bucket = b.name,
          tier = b.tier,
          actual = cur.files,
          limit = limit.max_files,
          message = string.format("%s（%s）文件数超限: %d > 上限 %d（超 +%d）",
            b.name, b.tier, cur.files, limit.max_files, cur.files - limit.max_files),
        }
      end
    end
  end
  return #violations == 0, violations
end

local function has_git(root)
  if lfs.attributes(root .. "/.git/HEAD", "mode") == "file" then return true end
  local body = read_file(root .. "/.git")
  return type(body) == "string" and body:match("^gitdir:") ~= nil
end

local function is_ignored_rel(rel)
  return rel:find("/__pycache__/", 1, true) ~= nil
    or rel:match("^__pycache__/") ~= nil
    or (rel:match("^docs/design/") ~= nil and rel:match("^docs/design/[^/]+%.md$") == nil)
    or rel:match("^docs/uml/") ~= nil
    or rel:match("%.py[co]$") ~= nil
    or rel:match("%.log$") ~= nil
    or rel:match("%.swp$") ~= nil
    or rel:sub(-1) == "~"
end

-- 采集仓库内受管文件与精确字节数。
-- 有 .git 时以 git ls-files 为真源（规避 Windows ANSI 下中文路径打不开的问题：
-- lfs.attributes 返回 nil 时按 git 索引 blob SHA 查精确大小），并补扫三端磁盘文件以拦截未 git add 的多带文件。
function M.measure(root)
  root = seam.normalize(root or ".")
  local entries = {}
  local seen = {}

  local function add_entry(rel, fallback_sha, git_exe)
    if seen[rel] then return true end
    seen[rel] = true
    local size = lfs.attributes(root .. "/" .. rel, "size")
    if not size and fallback_sha and git_exe then
      local code, out = seam.capture({ argv = { git_exe, "cat-file", "-s", fallback_sha }, cwd = root })
      if code == 0 then size = tonumber((out:match("%d+"))) end
    end
    if not size then
      return nil, "无法读取文件大小: " .. rel
    end
    entries[#entries + 1] = { path = rel, bytes = size }
    return true
  end

  if has_git(root) then
    local git = seam.which("git")
    if not git then return nil, "PATH 上找不到 git" end
    local code, out = seam.capture({
      argv = { git, "-c", "core.quotepath=false", "ls-files", "-s" },
      cwd = root,
    })
    if code ~= 0 then return nil, "git ls-files 失败: " .. tostring(out) end
    for line in (out .. "\n"):gmatch("([^\n]+)\n") do
      local sha, rel = line:match("^%d+ (%x+) %d\t(.-)\r?$")
      if sha and rel and rel ~= "" then
        local ok, err = add_entry(rel, sha, git)
        if not ok then return nil, err end
      end
    end
    -- 同步扫描三端真实磁盘文件，防止未 git add 的文件绕过产品体积预算。
    for _, realm in ipairs(deploy_plan.REALMS) do
      local files = seam.list_files(root .. "/" .. realm)
      for _, sub in ipairs(files or {}) do
        local ok, err = add_entry(realm .. "/" .. sub)
        if not ok then return nil, err end
      end
    end
  else
    for _, entry in ipairs(seam.list_entries(root)) do
      if not entry.dir and not IGNORED_ROOT_FILES[entry.name] and not is_ignored_rel(entry.name) then
        local ok, err = add_entry(entry.name)
        if not ok then return nil, err end
      end
    end
    for _, rel in ipairs(NON_GIT_FILES) do
      if lfs.attributes(root .. "/" .. rel, "mode") == "file" then
        local ok, err = add_entry(rel)
        if not ok then return nil, err end
      end
    end
    for _, tree in ipairs(NON_GIT_TREES) do
      for _, sub in ipairs(seam.list_files(root .. "/" .. tree) or {}) do
        local rel = tree .. "/" .. sub
        if not is_ignored_rel(rel) then
          local ok, err = add_entry(rel)
          if not ok then return nil, err end
        end
      end
    end
  end

  return M.aggregate(entries)
end

function M.format_report(stats, baseline)
  local lines = {
    string.format("repo-budget: 全仓 %d 文件 / %d B（%.2f MiB）",
      stats.total_files, stats.total_bytes, stats.total_bytes / 1048576),
  }
  for _, b in ipairs(M.BUCKETS) do
    local cur = stats.buckets[b.name]
    local lim = baseline and baseline[b.name]
    local lim_str = lim and string.format("%d B / %s",
      lim.max_bytes, lim.max_files == false and "*" or (tostring(lim.max_files) .. " 文件"))
      or "无基线"
    lines[#lines + 1] = string.format("  [%-7s] %-18s %4d 文件  %9d B (%7.2f KiB)  上限 %s",
      b.tier, b.name, cur.files, cur.bytes, cur.bytes / 1024, lim_str)
  end
  if #stats.unclassified > 0 then
    lines[#lines + 1] = "  未分类受管路径: " .. table.concat(stats.unclassified, ", ")
  end
  return table.concat(lines, "\n")
end

return M
