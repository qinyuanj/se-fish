-- pcall 三分类统计与静默基线门禁（CODING_STANDARDS.md L31 / SPEC.md §4.5 D）。
-- 扫描范围：
--   1. server/（排除 server/packages/、server/_trigger/、server/test/）
--   2. client/ L4（client/host/host_adapter.lua、client/host/weapon_aim.lua、client/host/game_ui.lua、client/ui/）
-- 三分类口径（以 Arch.code_only 剥除注释与字符串字面量，保留原始行尾注释供识别）：
--   - commented：pcall 调用起止行带有非空 `-- <理由>` 行尾注释；
--   - logged：pcall 返回变量在后续合理窗口内有 print/log/logger/warn 输出或明确失败信号（return false, ... / ok == false / error(）；
--   - silent：既无同行理由又无失败日志/错误状态返回的 pcall（唯一进基线且只减不增的一类）。
-- 退出码：0 通过或基线已收窄 / 1 基线缺失或实测超限 / 2 参数错误或棘轮拒绝。

local loaded_as = ...

local function derive_repo_root()
  local script = (arg and arg[0] or "tools/pcall_audit.lua"):gsub("\\", "/")
  local dir = script:match("^(.*)/[^/]*$") or "."
  local root = dir == "." and ".." or (dir:match("^(.*)/[^/]*$") or ".")
  if root == "" then root = "/" end
  local absolute = root:match("^%a:/") ~= nil or root:sub(1, 2) == "//" or root:sub(1, 1) == "/"
  if not absolute then
    local cwd = require("lfs").currentdir()
    if cwd then
      cwd = cwd:gsub("\\", "/")
      root = root == "." and cwd or (cwd .. "/" .. root)
    end
  end
  return (root:gsub("\\", "/"))
end

if loaded_as ~= "tools.pcall_audit" then
  local root = derive_repo_root()
  local prefix = root .. "/?.lua;" .. root .. "/?/init.lua;"
  if package.path:sub(1, #prefix) ~= prefix then
    package.path = prefix .. package.path
  end
end

local lfs = require("lfs")
local Arch = require("tools.arch_policy")
local exit_code = require("tools.exit_code")

local M = {}

M.BASELINE = "tools/pcall_baseline.txt"
M.SERVER_ROOT = "server"
M.SERVER_SKIP_DIRS = { packages = true, _trigger = true, test = true }
M.CLIENT_L4_FILES = {
  "client/host/host_adapter.lua",
  "client/host/weapon_aim.lua",
  "client/host/game_ui.lua",
}
M.CLIENT_L4_DIRS = { "client/ui" }
M.WINDOW_LINES = 10

local function normalize_path(path)
  local p = tostring(path or ""):gsub("\\", "/")
  return (p:gsub("^%./", ""))
end

local function read_file(path)
  local file, err = io.open(path, "rb")
  if not file then return nil, err end
  local body = file:read("a")
  file:close()
  return body
end

local function split_lines(text)
  local lines = {}
  for line in (tostring(text or "") .. "\n"):gmatch("(.-)\r?\n") do
    lines[#lines + 1] = line
  end
  return lines
end

--- 收集扫描范围内的 Lua 文件，返回按路径字典序排列的 `{ { path = ..., group = "server"|"client_l4" }, ... }`。
function M.collect_files(root)
  root = normalize_path(root or ".")
  local rows = {}
  local seen = {}

  local function add_file(rel, group)
    rel = normalize_path(rel)
    if seen[rel] then return end
    local full = root == "." and rel or (root .. "/" .. rel)
    if lfs.attributes(full, "mode") == "file" then
      seen[rel] = true
      rows[#rows + 1] = { path = rel, group = group }
    end
  end

  local function scan_dir(rel_dir, group, skip_dirs)
    local full_dir = root == "." and rel_dir or (root .. "/" .. rel_dir)
    if lfs.attributes(full_dir, "mode") ~= "directory" then return end
    for entry in lfs.dir(full_dir) do
      if entry ~= "." and entry ~= ".." then
        local rel = rel_dir .. "/" .. entry
        local full = full_dir .. "/" .. entry
        local mode = lfs.attributes(full, "mode")
        if mode == "directory" then
          if not (skip_dirs and skip_dirs[entry]) then
            scan_dir(rel, group, skip_dirs)
          end
        elseif mode == "file" and entry:match("%.lua$") then
          add_file(rel, group)
        end
      end
    end
  end

  scan_dir(M.SERVER_ROOT, "server", M.SERVER_SKIP_DIRS)
  for _, rel in ipairs(M.CLIENT_L4_FILES) do
    add_file(rel, "client_l4")
  end
  for _, rel_dir in ipairs(M.CLIENT_L4_DIRS) do
    scan_dir(rel_dir, "client_l4", nil)
  end

  table.sort(rows, function(a, b) return a.path < b.path end)
  return rows
end

local function find_call_end(code_lines, start_line, open_col)
  local depth = 0
  for l = start_line, #code_lines do
    local line = code_lines[l]
    local c_start = l == start_line and open_col or 1
    for c = c_start, #line do
      local ch = line:sub(c, c)
      if ch == "(" then
        depth = depth + 1
      elseif ch == ")" then
        depth = depth - 1
        if depth == 0 then return l, c end
      end
    end
  end
  return start_line, #code_lines[start_line]
end

local function has_line_comment(raw_line, code_line)
  local last_code = code_line:match("^(.*%S)")
  local from = last_code and (#last_code + 1) or 1
  local tail = raw_line:sub(from)
  local body = tail:match("^%s*%-%-(.*)$")
  if not body then return false end
  return body:gsub("^%-+", ""):match("%S") ~= nil
end

local function has_ident(text, ident)
  return ident ~= nil and text:find("%f[%w_]" .. ident .. "%f[^%w_]") ~= nil
end

local function extract_vars(lhs)
  local stmt = lhs
  local best = 0
  for _, pat in ipairs({ ";", "%f[%w_]then%f[^%w_]", "%f[%w_]do%f[^%w_]", "%f[%w_]else%f[^%w_]" }) do
    local pos = 1
    while true do
      local s, e = stmt:find(pat, pos)
      if not s then break end
      if e > best then best = e end
      pos = e + 1
    end
  end
  if best > 0 then stmt = stmt:sub(best + 1) end
  local assign = stmt:match("^%s*(.-)%s*=%s*$")
  if not assign or assign:match("[=<>~]$") then return {} end
  assign = assign:gsub("^%s*local%s+", "")
  local vars = {}
  for v in assign:gmatch("[%w_]+") do
    vars[#vars + 1] = v
  end
  return vars
end

local function has_log_or_fail_signal(line)
  return (line:match("%f[%w_]print%s*%(")
    or line:match("%f[%w_]warn%s*%(")
    or line:match("%f[%w_]log%s*%(")
    or line:match("%f[%w_]log_[%w_]*%s*%(")
    or line:match("%f[%w_]report_error%s*%(")
    or line:match("%f[%w_]projection_log%s*%(")
    or line:match("%.log_error%s*%(")
    or line:match("%.log%s*%(")
    or line:match("%f[%w_]logger[%.:]")
    or line:match("%f[%w_]error%s*%(")
    or line:match("return%s+false%s*,")
    or line:match("return%s+{[^}]*Ok%s*=%s*false")) ~= nil
end

local KEYWORDS = {
  ["and"] = true, ["break"] = true, ["do"] = true, ["else"] = true, ["elseif"] = true,
  ["end"] = true, ["false"] = true, ["for"] = true, ["function"] = true, ["goto"] = true,
  ["if"] = true, ["in"] = true, ["local"] = true, ["nil"] = true, ["not"] = true,
  ["or"] = true, ["repeat"] = true, ["return"] = true, ["then"] = true, ["true"] = true,
  ["until"] = true, ["while"] = true,
}

local function is_reassigned(line, ok_var)
  if not has_ident(line, ok_var) then return false end
  local stmt = line:gsub("^%s*local%s+", "")
  local lhs = stmt:match("^%s*([^=<>~]-)=%s*[^=]")
  if not lhs then return false end
  local matched = false
  for part in (lhs .. ","):gmatch("([^,]*),") do
    local ident = part:match("^%s*([%w_]+)%s*$")
    if not ident or KEYWORDS[ident] then return false end
    if ident == ok_var then matched = true end
  end
  return matched
end

local function is_logged_after(code_lines, end_l, end_c, vars)
  local ok_var = vars[1]
  if not ok_var then return false end
  local err_var = vars[2]
  local win_end = math.min(#code_lines, end_l + M.WINDOW_LINES)
  local in_fail_branch = false
  local saw_ok_guard = false
  local guard_returned = false

  local snippets = {}
  local tail = code_lines[end_l]:sub(end_c + 1)
  if tail:match("%S") then
    snippets[#snippets + 1] = { line_no = end_l, text = tail }
  end
  for l = end_l + 1, win_end do
    snippets[#snippets + 1] = { line_no = l, text = code_lines[l] }
  end

  local idx = 1
  while idx <= #snippets do
    local item = snippets[idx]
    local l, line = item.line_no, item.text
    if l > end_l and (line:match("^%s*local%s+function%s") or line:match("^%s*function%s")) then
      break
    end
    if l > end_l and is_reassigned(line, ok_var) then
      break
    end

    -- 遇到后续 pcall( 时：若后续窗口不再引用当前 ok_var / err_var，则停止搜索；否则跳过该 pcall 内部函数体。
    local ns, ne = line:find("%f[%w_]pcall%s*%(")
    if ns and (ns == 1 or not line:sub(1, ns - 1):match("[%.:]%s*$")) then
      local rest_parts = {}
      for j = idx + 1, #snippets do
        rest_parts[#rest_parts + 1] = snippets[j].text
      end
      local rest_text = table.concat(rest_parts, "\n")
      if not (has_ident(rest_text, ok_var) or has_ident(rest_text, err_var)) then
        break
      end
      local sub_end_l = find_call_end(code_lines, l, ne)
      if sub_end_l > l then
        while idx <= #snippets and snippets[idx].line_no <= sub_end_l do
          idx = idx + 1
        end
        goto continue
      end
    end

    local tests_not_ok = line:find("not%s+%(?[%w_%s%.,]*%f[%w_]" .. ok_var .. "%f[^%w_]") ~= nil
      or line:find("%f[%w_]" .. ok_var .. "%s*==%s*false%f[^%w_]") ~= nil
    local tests_ok_guard = has_ident(line, ok_var) and (line:match("^%s*if%s") ~= nil or line:match("^%s*elseif%s") ~= nil)

    if tests_not_ok then
      in_fail_branch = true
      saw_ok_guard = true
    elseif tests_ok_guard then
      saw_ok_guard = true
      if line:match("return%s") then guard_returned = true end
    elseif line:match("^%s*else%s*$") or line:match("^%s*else%s") then
      if saw_ok_guard then in_fail_branch = true end
    elseif line:match("^%s*elseif%s") and saw_ok_guard then
      if not tests_not_ok then in_fail_branch = false end
    end

    if (in_fail_branch or guard_returned or (err_var and has_ident(line, err_var)))
      and has_log_or_fail_signal(line)
    then
      return true
    end
    if in_fail_branch and line:match("%f[%w_]end%f[^%w_]")
      and (line:match("^%s*if%s") or line:match("^%s*elseif%s"))
    then
      in_fail_branch = false
    end

    idx = idx + 1
    ::continue::
  end
  return false
end

--- 对单份源码执行 pcall 三分类统计。
function M.classify_source(source)
  local code = Arch.code_only(source)
  local raw_lines = split_lines(source)
  local code_lines = split_lines(code)
  local res = { total = 0, commented = 0, logged = 0, silent = 0, entries = {} }

  for i, cl in ipairs(code_lines) do
    local pos = 1
    while true do
      local s, e = cl:find("%f[%w_]pcall%s*%(", pos)
      if not s then break end
      local prev = cl:sub(1, s - 1)
      if not prev:match("[%.:]%s*$") then
        local end_l, end_c = find_call_end(code_lines, i, e)
        local commented = has_line_comment(raw_lines[i], code_lines[i])
          or (end_l ~= i and has_line_comment(raw_lines[end_l], code_lines[end_l]))
        local kind
        if commented then
          kind = "commented"
        else
          local vars = extract_vars(prev)
          kind = is_logged_after(code_lines, end_l, end_c, vars) and "logged" or "silent"
        end
        res.total = res.total + 1
        res[kind] = res[kind] + 1
        res.entries[#res.entries + 1] = {
          line = i,
          end_line = end_l,
          kind = kind,
          snippet = raw_lines[i]:match("^%s*(.-)%s*$"),
        }
      end
      pos = e + 1
    end
  end

  return res
end

local function new_bucket()
  return { total = 0, logged = 0, commented = 0, silent = 0 }
end

local function add_bucket(dst, src)
  dst.total = dst.total + src.total
  dst.logged = dst.logged + src.logged
  dst.commented = dst.commented + src.commented
  dst.silent = dst.silent + src.silent
end

--- 扫描全部目标文件并汇总三分类计数。
function M.audit(root)
  root = normalize_path(root or ".")
  local targets = M.collect_files(root)
  local by_group = {
    server = new_bucket(),
    client_l4 = new_bucket(),
  }
  local total = new_bucket()
  local files = {}

  for _, item in ipairs(targets) do
    local full = root == "." and item.path or (root .. "/" .. item.path)
    local body, err = read_file(full)
    if not body then return nil, "读取失败: " .. item.path .. ": " .. tostring(err) end
    local res = M.classify_source(body)
    res.path = item.path
    res.group = item.group
    files[#files + 1] = res
    add_bucket(by_group[item.group], res)
    add_bucket(total, res)
  end

  return {
    by_group = by_group,
    total = total,
    files = files,
  }
end

--- 解析基线文本 -> { [相对路径] = silent_count }。
function M.parse_baseline(text)
  local map = {}
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    local trimmed = line:match("^%s*(.-)%s*$")
    if trimmed ~= "" and trimmed:sub(1, 2) ~= "--" then
      local path, count_str = trimmed:match("^(%S+):(%d+)$")
      local count = tonumber(count_str)
      if not path or not count or count < 0 then
        return nil, "基线行格式无效（期望 相对路径:非负整数）: " .. trimmed
      end
      path = normalize_path(path)
      if map[path] ~= nil then
        return nil, "基线存在重复路径: " .. path
      end
      map[path] = count
    end
  end
  return map
end

--- 读取基线文件；不存在时返回 `{}, true`。
function M.read_baseline(root)
  root = normalize_path(root or ".")
  local path = root == "." and M.BASELINE or (root .. "/" .. M.BASELINE)
  if lfs.attributes(path) == nil then return {}, true end
  local body, err = read_file(path)
  if not body then return nil, "读取基线失败: " .. tostring(err) end
  local map, perr = M.parse_baseline(body)
  if not map then return nil, perr end
  return map, false
end

--- 写入基线文件（仅记录 silent > 0 的文件，按路径字典序）。
function M.write_baseline(root, report)
  root = normalize_path(root or ".")
  local path = root == "." and M.BASELINE or (root .. "/" .. M.BASELINE)
  local lines = {
    "-- 静默 pcall 基线（CODING_STANDARDS.md L31 / SPEC.md §4.5 D）：由 lua tools/pcall_audit.lua --update-baseline 写入。",
    "-- 逐行格式：相对路径:静默 pcall 计数；棘轮只许减少，超限由 lua tools/pcall_audit.lua --check 拦住。",
  }
  for _, row in ipairs(report.files or {}) do
    if row.silent > 0 then
      lines[#lines + 1] = row.path .. ":" .. tostring(row.silent)
    end
  end
  local file, err = io.open(path, "wb")
  if not file then return nil, err end
  local ok, werr = file:write(table.concat(lines, "\n") .. "\n")
  file:close()
  if not ok then return nil, werr end
  return true
end

--- 逐文件比对实测 silent 与基线；返回超限明细数组（为空表示合规）与收窄文件数组。
function M.check(report, baseline)
  local violations = {}
  local narrowed = {}
  local seen = {}

  for _, row in ipairs(report.files or {}) do
    seen[row.path] = true
    local base = (baseline and baseline[row.path]) or 0
    if row.silent > base then
      local lines = {}
      for _, entry in ipairs(row.entries) do
        if entry.kind == "silent" then
          lines[#lines + 1] = entry.line
        end
      end
      violations[#violations + 1] = {
        path = row.path,
        group = row.group,
        actual = row.silent,
        baseline = base,
        delta = row.silent - base,
        lines = lines,
      }
    elseif row.silent < base then
      narrowed[#narrowed + 1] = {
        path = row.path,
        actual = row.silent,
        baseline = base,
        delta = base - row.silent,
      }
    end
  end

  for path, base in pairs(baseline or {}) do
    if not seen[path] and base > 0 then
      narrowed[#narrowed + 1] = {
        path = path,
        actual = 0,
        baseline = base,
        delta = base,
      }
    end
  end

  table.sort(violations, function(a, b) return a.path < b.path end)
  table.sort(narrowed, function(a, b) return a.path < b.path end)
  return violations, narrowed
end

local function format_bucket(label, b)
  return string.format("%-10s total=%d  logged=%d  commented=%d  silent=%d",
    label, b.total, b.logged, b.commented, b.silent)
end

--- 格式化默认统计报告（含 server 与 client L4 三分类汇总及 silent 文件明细）。
function M.format_report(report)
  local lines = {
    "pcall 审计统计：",
    "  " .. format_bucket("server", report.by_group.server),
    "  " .. format_bucket("client L4", report.by_group.client_l4),
    "  " .. format_bucket("total", report.total),
    "",
    "silent 文件明细：",
  }
  local any_silent = false
  for _, row in ipairs(report.files) do
    if row.silent > 0 then
      any_silent = true
      local line_nums = {}
      for _, entry in ipairs(row.entries) do
        if entry.kind == "silent" then
          line_nums[#line_nums + 1] = tostring(entry.line)
        end
      end
      lines[#lines + 1] = string.format("  [%s] %s  silent=%d (L%s)",
        row.group == "server" and "server" or "client L4",
        row.path, row.silent, table.concat(line_nums, ", L"))
    end
  end
  if not any_silent then
    lines[#lines + 1] = "  （无 silent pcall）"
  end
  return table.concat(lines, "\n") .. "\n"
end

function M.usage()
  return table.concat({
    "用法: lua tools/pcall_audit.lua [--check|--update-baseline|--help]",
    "",
    "扫描 server/（排除 packages/_trigger/test）与 client/ L4（host/host_adapter、host/weapon_aim、host/game_ui、ui）中的 pcall：",
    "  无参数              打印 server 与 client L4 三分类汇总及 silent 文件明细",
    "  --check             逐文件比对 " .. M.BASELINE .. "，任一文件 silent > 基线返回退出码 1",
    "  --update-baseline   人工显式收窄基线（棘轮只许减少，有超限文件时拒绝更新并返回 2）",
  }, "\n") .. "\n"
end

function M.parse(args)
  local opts = { mode = "report" }
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      opts.help = true
    elseif a == "--check" then
      if opts.mode ~= "report" then return nil, "参数互斥: " .. a end
      opts.mode = "check"
    elseif a == "--update-baseline" then
      if opts.mode ~= "report" then return nil, "参数互斥: " .. a end
      opts.mode = "update"
    else
      return nil, "未知参数: " .. tostring(a)
    end
  end
  return opts
end

local function write_violations(prefix, violations)
  io.stderr:write(prefix .. "\n")
  for _, v in ipairs(violations) do
    io.stderr:write(string.format("  %s  实测 silent=%d > 基线=%d（+%d，行号 L%s）\n",
      v.path, v.actual, v.baseline, v.delta, table.concat(v.lines, ", L")))
  end
end

function M.main(args, env)
  local opts, perr = M.parse(args or {})
  if not opts then
    io.stderr:write("pcall_audit: " .. tostring(perr) .. "\n\n" .. M.usage())
    return exit_code.USAGE
  end
  if opts.help then
    io.write(M.usage())
    return exit_code.OK
  end

  local root = (env and env.repo_root) or "."
  local report, aerr = M.audit(root)
  if not report then
    io.stderr:write("pcall_audit: " .. tostring(aerr) .. "\n")
    return exit_code.FAILURE
  end

  if opts.mode == "report" then
    io.write(M.format_report(report))
    return exit_code.OK
  end

  local baseline, missing = M.read_baseline(root)
  if not baseline then
    io.stderr:write("pcall_audit: " .. tostring(missing) .. "\n")
    return exit_code.FAILURE
  end

  if opts.mode == "update" then
    if not missing then
      local violations = M.check(report, baseline)
      if #violations > 0 then
        write_violations("pcall_audit: 拒绝更新基线，存在超限文件（棘轮只许减少）：", violations)
        return exit_code.USAGE
      end
    end
    local ok, werr = M.write_baseline(root, report)
    if not ok then
      io.stderr:write("pcall_audit: 写入基线失败: " .. tostring(werr) .. "\n")
      return exit_code.FAILURE
    end
    print(string.format("pcall_audit: 基线已写入 %s（server silent=%d, client L4 silent=%d）",
      M.BASELINE, report.by_group.server.silent, report.by_group.client_l4.silent))
    return exit_code.OK
  end

  if missing then
    io.stderr:write("pcall_audit: 缺少基线文件 " .. M.BASELINE
      .. "，请先运行 lua tools/pcall_audit.lua --update-baseline\n")
    return exit_code.FAILURE
  end

  local violations, narrowed = M.check(report, baseline)
  if #violations > 0 then
    write_violations(string.format("pcall_audit: 发现 %d 个文件 silent pcall 超出基线：", #violations), violations)
    return exit_code.FAILURE
  end

  print(string.format(
    "pcall_audit: 基线检查通过（server total=%d logged=%d commented=%d silent=%d; client L4 total=%d logged=%d commented=%d silent=%d%s）",
    report.by_group.server.total, report.by_group.server.logged,
    report.by_group.server.commented, report.by_group.server.silent,
    report.by_group.client_l4.total, report.by_group.client_l4.logged,
    report.by_group.client_l4.commented, report.by_group.client_l4.silent,
    #narrowed > 0 and string.format("；可收窄 %d 个文件，可运行 --update-baseline", #narrowed) or ""
  ))
  return exit_code.OK
end

if loaded_as ~= "tools.pcall_audit" and arg and arg[0] and arg[0]:find("pcall_audit", 1, true) then
  local argv = {}
  for i = 1, #arg do argv[#argv + 1] = arg[i] end
  os.exit(M.main(argv, { repo_root = derive_repo_root() }))
end

return M
