-- 文档锚点解析：两个文档守卫共用，规则只写一份。
-- 支持五种形态：<a id="X">、GitHub 标题 slug、数字节号（#15）、节号加对象名（#8.1-鱼塘）、表格行 id（| Q10 |）。
local fs = require('tests.support.fs_fixture')
local seam = require('tools.seam')

local M = {}
local cache = {}
local tracked_cache

local NON_GIT_TREES = {
  '.agents/skills/verify-se-fish',
  '.dsh/skills/spoke',
  '.github',
  '.metrics',
  'client',
  'common',
  'data',
  'docs',
  'evidence',
  'server',
  'tests',
  'tools',
  'types',
}

local NON_GIT_FILES = {
  '.agents/skills.json',
  '.vscode/launch.json',
}

local IGNORED_ROOT_NAMES = {
  ['.DS_Store'] = true,
  ['Thumbs.db'] = true,
  ['desktop.ini'] = true,
  ['log.txt'] = true,
  ['luacov.report.out'] = true,
  ['luacov.stats.out'] = true,
}

local function is_ignored_rel(rel)
  return rel:find('/__pycache__/', 1, true) ~= nil
    or rel:match('^__pycache__/') ~= nil
    or rel:match('%.py[co]$') ~= nil
    or rel:match('%.log$') ~= nil
    or rel:match('%.swp$') ~= nil
    or rel:sub(-1) == '~'
end

-- mutator 在 Windows 上以无 .git 的隔离副本运行 fast 车道；此时回退受控目录枚举，保持文档守卫可用。
local function list_without_git(root)
  local list = {}
  for _, entry in ipairs(seam.list_entries(root)) do
    if not entry.dir and not IGNORED_ROOT_NAMES[entry.name] and not is_ignored_rel(entry.name) then
      list[#list + 1] = entry.name
    end
  end
  for _, file in ipairs(NON_GIT_FILES) do
    if fs.exists(root .. '/' .. file) then list[#list + 1] = file end
  end
  for _, tree in ipairs(NON_GIT_TREES) do
    for _, rel in ipairs(seam.list_files(root .. '/' .. tree) or {}) do
      local path = tree .. '/' .. rel
      if not is_ignored_rel(path) then list[#list + 1] = path end
    end
  end
  table.sort(list)
  return list
end

local function has_git_repo(root)
  if fs.exists(root .. '/.git/HEAD') then return true end
  local head = fs.slurp(root .. '/.git')
  return type(head) == 'string' and head:match('^gitdir:') ~= nil
end

function M.tracked_files()
  if tracked_cache then return tracked_cache end
  local root = fs.repo_root()
  if not has_git_repo(root) then
    tracked_cache = list_without_git(root)
    return tracked_cache
  end
  local git = assert(seam.which('git'), 'PATH 上找不到 git')
  local code, output = seam.capture({
    argv = { git, '-c', 'core.quotepath=false', 'ls-files' },
    cwd = root,
  })
  assert(code == 0, 'git ls-files 失败: ' .. tostring(output))
  local list = {}
  for line in (output .. '\n'):gmatch('([^\n]+)\n') do
    local path = line:gsub('\r$', '')
    if path ~= '' then list[#list + 1] = path end
  end
  tracked_cache = list
  return list
end

local function index()
  local entries = {}
  local root = fs.repo_root()
  if not has_git_repo(root) then return entries end
  local git = seam.which('git')
  if not git then return entries end
  local code, listing = seam.capture({
    argv = { git, '-c', 'core.quotepath=false', 'ls-files', '-s' },
    cwd = root,
  })
  if code ~= 0 then return entries end
  for line in (listing .. '\n'):gmatch('([^\n]+)\n') do
    local sha, path = line:match('^%d+ (%x+) %d\t(.*)$')
    if sha then entries[path] = sha end
  end
  return entries
end

-- 读文档正文。Windows 上 fopen 走系统 ANSI 代码页，中文路径可能打不开。
-- 兜底改从 git 索引取 blob SHA 再按 SHA 读：路径只用于与 ls-files 的输出逐字节比较，不作为 argv 传给 git。
local function read_from_index(path)
  local object = index()[path]
  if not object then return nil end
  local git = seam.which('git')
  local code, body = seam.capture({ argv = { git, 'cat-file', 'blob', object }, cwd = fs.repo_root() })
  if code ~= 0 then return nil end
  return body
end

function M.read(path)
  if cache[path] ~= nil then return cache[path] or nil end
  local handle = io.open(path, 'rb')
  if handle then
    local body = handle:read('a')
    handle:close()
    cache[path] = body
    return body
  end
  local body = read_from_index(path)
  cache[path] = body or false
  return body
end

local function headings(text)
  local list = {}
  for hashes, body in text:gmatch('\n(#+)%s+([^\n]+)') do
    list[#list + 1] = { level = #hashes, text = (body:gsub('%s+$', '')) }
  end
  return list
end

-- GitHub 标题 slug：去掉标点，空格换连字符，转小写；中文原样保留。
function M.github_slug(text)
  local slug = text:gsub('^%s+', ''):gsub('%s+$', '')
  slug = slug:gsub('[*_~`%[%]%(%){}<>|\\/!%?%.,:;%\'"@#$%%^&+=]', '')
  slug = slug:gsub('%s', '-')
  return slug:lower()
end

-- 节号对应的正文，从该标题下一行到下一个同级或更高级标题之前。
function M.section_body(text, number)
  local lines = {}
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do lines[#lines + 1] = line end
  local escaped = number:gsub('%.', '%%.')
  for i, line in ipairs(lines) do
    local hashes, body = line:match('^(#+)%s+(.+)$')
    if hashes then
      local trimmed = body:gsub('%s+$', '')
      if trimmed:match('^' .. escaped .. '[%s%.]') or trimmed == number then
        local buffer = {}
        for j = i + 1, #lines do
          local next_hashes = lines[j]:match('^(#+)%s+')
          if next_hashes and #next_hashes <= #hashes then break end
          buffer[#buffer + 1] = lines[j]
        end
        return table.concat(buffer, '\n')
      end
    end
  end
  return nil
end

-- opts.table_rows 与 opts.section_objects 只对代码里的锚点开放；Markdown 链接按 GitHub 规则解析。
function M.exists(source, anchor, opts)
  opts = opts or {}
  local text = '\n' .. source
  if text:find('<a id="' .. anchor .. '"', 1, true) then return true end
  local list = headings(text)
  for _, heading in ipairs(list) do
    if M.github_slug(heading.text) == anchor then return true end
  end
  for _, heading in ipairs(list) do
    local number = heading.text:match('^(%d+%.%d+)[%s%.]') or heading.text:match('^(%d+)%.%s')
    if number == anchor then return true end
  end
  local section, name = anchor:match('^(%d+%.%d+)%-(.+)$')
  if opts.section_objects and section and name ~= '' then
    local body = M.section_body(text, section)
    if body and body:find(name, 1, true) then return true end
  end
  if opts.table_rows and text:find('| ' .. anchor .. ' |', 1, true) then return true end
  return false
end

return M
