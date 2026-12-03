-- test 子命令：按测试车道跑 busted（#145）。`lua tools/cli.lua test [fast|full|guards|spec] [--jobs N] [--compact] [-- <busted 参数>...]`。
-- 车道从三条扩到四条（#243）：新增 spec（条款断言车道），并让它随 full 一起跑。
-- 车道名与 .busted 的任务名同名，始终显式传 --run=<车道>（不依赖 .busted 的 default）。
-- 进程调用只经 tools/seam.lua（唯一接缝）：seam.which 找 busted，seam.spawn / seam.spawn_bg 在仓库根执行。
-- 退出码：busted 通过 0；busted 非 0 一律收成 1（业务失败）——busted 的退出码是失败数加错误数，
-- 原样透传时恰好 3 个失败会与「工具不可用」的 3 冲突；未知车道或参数 2；busted 不在 PATH 上 3。
--
-- 分片并行：--jobs N 把一段车道按文件分给 N 个 busted 进程并跑，缺省 1（串行，行为与以前完全一致：
-- 一条命令、busted 自己按 .busted 发现文件、输出直接到控制台）。
-- 并行时文件表从 .busted 现读（车道真源只有这一份，这里不抄第二份），按文件字节数做 LPT 装箱；
-- 写固定路径的车道段（slow）不分片，单独成段串行跑。段序与 .busted 的 ROOT 顺序一致；
-- 每片内部仍按文件名字典序跑，但跨片是并发的，所以用例的整体交错顺序与串行跑时不同
-- （文件级隔离靠 .busted 的 auto-insulate，不靠顺序）。
-- 并行时末行是聚合出来的 `N successes / M failures / E errors / P pending : T seconds`，
-- T 是两位小数的墙钟：分片互相争用，各分片自报的时间求和没有意义。
local seam = require("tools.seam")
local exit_code = require("tools.exit_code")

local M = {}

M.LANES = {
  { name = "fast", summary = "日常车道：tests/native 加 tests/native/guards" },
  { name = "full", summary = "收尾车道：fast 加 tests/native/slow 与 tests/native/spec" },
  { name = "guards", summary = "门禁型车道：tests/native/guards，随 fast 与 full 运行" },
  { name = "spec", summary = "条款断言车道：tests/native/spec，随 full 运行" },
  { name = "mutate", summary = "变异测试车道：tests/native 加 tests/native/spec（不含 guards 与 slow）" },
}
M.DEFAULT_LANE = "fast"
M.DEFAULT_JOBS = 1
M.DEFAULT_SHARD_TIMEOUT = 120

-- 并行上限 8：12 逻辑核上实测 4 路 5.7 秒、6 路 4.5 秒、8 路 4.3 秒、10 路与 12 路仍在 4.3 秒上下。
-- 再往上只是把同一次读盘争用摊薄（每个 busted 进程都要重新读一遍文件，过一遍防病毒过滤），
-- 墙钟不再下降，所以封顶。
M.MAX_JOBS = 8

-- 写固定路径、不能与别的段并跑的 ROOT，连同原因。加车道时先看这张表。
M.SERIAL_ROOTS = {
  ["tests/native/slow"] = "写固定路径 tmp/sync-transport-test 与 tmp/deploy-transport-test，并改写 qa_slot 的真实配置",
}

local function lane_names()
  local names = {}
  for i, l in ipairs(M.LANES) do names[i] = l.name end
  return table.concat(names, ", ")
end

function M.usage()
  local lines = {
    "用法: lua tools/cli.lua test [fast|full|guards|spec|mutate] [--jobs N] [--shard-timeout SEC] [--compact] [-- <busted 参数>...]",
    "",
    "在仓库根按测试车道跑 busted（显式 --run=<车道>），测试通过退出码 0、有失败或错误 1。缺省车道 " .. M.DEFAULT_LANE .. "。",
    "",
    "车道（与 .busted 任务同名）：",
  }
  for _, l in ipairs(M.LANES) do
    lines[#lines + 1] = string.format("  %-6s %s", l.name, l.summary)
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = string.format("--jobs N   把车道分给 N 个 busted 进程并跑（1..%d），缺省 %d 即串行；",
    M.MAX_JOBS, M.DEFAULT_JOBS)
  lines[#lines + 1] = "           写固定路径的车道段（slow）始终串行，段序与 .busted 的 ROOT 顺序相同。"
  lines[#lines + 1] = string.format("--shard-timeout SEC  并行模式下单段墙钟上限（正整数秒，缺省 %d）。",
    M.DEFAULT_SHARD_TIMEOUT)
  lines[#lines + 1] = "--compact  紧凑输出模式：通过时只输出末行汇总统计，失败/报错时完整输出失败详情与汇总（支持串行与并行）。"
  lines[#lines + 1] = "-- 之后的参数原样追加给 busted，例如: lua tools/cli.lua test fast -- --filter=<用例名>"
  lines[#lines + 1] = "并行时 -- 之后只能给 busted 的选项：再给 ROOT 参数与分片冲突，直接按用法错误退出。"
  lines[#lines + 1] = "busted 不在 PATH 上时退出码 3。"
  return table.concat(lines, "\n") .. "\n"
end

local function is_lane(name)
  for _, l in ipairs(M.LANES) do
    if l.name == name then return true end
  end
  return false
end

-- 仓库根：CLI 入口给的是 Windows 绝对路径（cli.lua 已用 lfs.currentdir 推导，不读 PWD）。
-- 直接跑本模块时没有 env，用接缝按当前目录绝对化兜底。
local function repo_root(env)
  local root = env and env.repo_root
  if root and (root:match("^%a:/") or root:sub(1, 2) == "//") then return root end
  return assert(seam.absolute("."))
end

-- 解析参数；用法错误返回 nil, 原因。
local function parse(args)
  local opts = {
    lane = M.DEFAULT_LANE,
    rest = {},
    jobs = tostring(M.DEFAULT_JOBS),
    shard_timeout = tostring(M.DEFAULT_SHARD_TIMEOUT),
    compact = false,
  }
  local seen_lane = false
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--" then
      for j = i + 1, #args do opts.rest[#opts.rest + 1] = args[j] end
      break
    elseif a == "--help" or a == "-h" then
      opts.help = true
    elseif a == "--compact" then
      opts.compact = true
    elseif a == "--jobs" then
      if args[i + 1] == nil then return nil, "--jobs 后面要跟并发数" end
      opts.jobs, i = args[i + 1], i + 1
    elseif a:sub(1, 7) == "--jobs=" then
      opts.jobs = a:sub(8)
    elseif a == "--shard-timeout" then
      if args[i + 1] == nil then return nil, "--shard-timeout 后面要跟超时秒数" end
      opts.shard_timeout, i = args[i + 1], i + 1
    elseif a:sub(1, 16) == "--shard-timeout=" then
      opts.shard_timeout = a:sub(17)
    elseif a:sub(1, 1) == "-" then
      return nil, "未知参数: " .. a .. "（busted 参数写在 -- 之后）"
    elseif seen_lane then
      return nil, "只能指定一个车道（已有 " .. opts.lane .. "）: " .. a
    elseif not is_lane(a) then
      return nil, "未知车道: " .. a .. "（可用车道: " .. lane_names() .. "）"
    else
      opts.lane, seen_lane = a, true
    end
    i = i + 1
  end
  local jobs = tonumber(opts.jobs)
  if jobs == nil or jobs ~= math.floor(jobs) or jobs < 1 or jobs > M.MAX_JOBS then
    return nil, string.format("--jobs 要 1 到 %d 的整数（给了 %s）", M.MAX_JOBS, tostring(opts.jobs))
  end
  local timeout = tonumber(opts.shard_timeout)
  if timeout == nil or timeout ~= math.floor(timeout) or timeout < 1 then
    return nil, string.format("--shard-timeout 要正整数秒（给了 %s）", tostring(opts.shard_timeout))
  end
  opts.jobs = math.floor(jobs)
  opts.shard_timeout = math.floor(timeout)
  return opts
end

-- 读 .busted：它是纯 Lua，文件里写明「便于工具以 dofile 读取真实配置」。
local function load_config(root)
  local path = root .. "/.busted"
  local ok, cfg = pcall(dofile, path)
  if not ok then return nil, "读取 " .. path .. " 失败: " .. tostring(cfg) end
  if type(cfg) ~= "table" then return nil, path .. " 没有返回配置表" end
  return cfg
end

-- 车道分段：连续的、可以并跑的 ROOT 合成一段；不能并跑的 ROOT 各自成段（段内可以多个）。
-- 段序与 .busted 的 ROOT 顺序一致；跨段是有先后的，段内分片是并发的。
local function segments_of(task)
  local segments = {}
  for _, dir in ipairs(task.ROOT) do
    local blocked = M.SERIAL_ROOTS[dir]
    local last = segments[#segments]
    if last and last.blocked == blocked then
      last.roots[#last.roots + 1] = dir
    else
      segments[#segments + 1] = { blocked = blocked, roots = { dir } }
    end
  end
  return segments
end

-- SERIAL_ROOTS 的键抄的是 .busted ROOT 的目录字面量：车道改名或换目录后这里会静默失配，
-- 本该串行的段就会悄悄并行，回到跨进程抢写固定路径。所以每次并行前核对一遍。
local function stale_serial_roots(cfg)
  local seen = {}
  for _, task in pairs(cfg) do
    if type(task) == "table" and type(task.ROOT) == "table" then
      for _, dir in ipairs(task.ROOT) do seen[dir] = true end
    end
  end
  local stale = {}
  for dir in pairs(M.SERIAL_ROOTS) do
    if not seen[dir] then stale[#stale + 1] = dir end
  end
  table.sort(stale)
  return stale
end

-- lane 级可以覆盖 _all 的发现口径：busted 是 _all 与任务级合并、任务级优先，
-- 这里只看 _all 会在车道写了 pattern/recursive 时与 busted 自己的发现分叉（静默少跑）。
local function lane_setting(task, all, key, default)
  local value = task[key]
  if value == nil then value = all[key] end
  if value == nil then return default end
  return value
end

-- 一个 ROOT 下的测试文件（相对仓库根，按名排序）。
-- 发现口径对齐 busted 2.3.0 的 test_file_loader：recursive=false 只看一级文件，
-- basename 命中 pattern 才算（busted 是 basename:find(pattern)，不是整条路径），再由 lua 加载器认 .lua。
-- busted 版本由 ci-toolchain-v1 固定，升级时这里要跟着复核。
local function root_files(root, dir, recursive, pattern)
  local abs = dir:match("^%a:/") and dir or (root .. "/" .. dir)
  local names = {}
  if seam.is_dir(abs) then
    if recursive then
      names = seam.list_files(abs) or {}
    else
      for _, entry in ipairs(seam.list_entries(abs)) do
        if not entry.dir then names[#names + 1] = entry.name end
      end
    end
  elseif seam.exists(abs) then
    return { dir }
  else
    return nil, "找不到车道目录: " .. dir
  end
  local matched = {}
  for _, name in ipairs(names) do
    local base = name:match("[^/]*$")
    if base:find(pattern) and base:match("%.lua$") then matched[#matched + 1] = name end
  end
  table.sort(matched)
  local files = {}
  for _, name in ipairs(matched) do files[#files + 1] = dir .. "/" .. name end
  return files
end

-- LPT 装箱：大文件先落，每次都进当前最轻的分片。权重取文件字节数——现算、不会过期，
-- 与用例体量的相关性也够用；已知偏差是 guards 下扫全树的门禁用例（耗时与自身大小无关），
-- 被 MAX_JOBS 的均摊盖住。
local function shard(root, files, jobs)
  local weighted = {}
  for _, file in ipairs(files) do
    weighted[#weighted + 1] = { file = file, weight = seam.size(root .. "/" .. file) or 0 }
  end
  table.sort(weighted, function(a, b)
    if a.weight == b.weight then return a.file < b.file end
    return a.weight > b.weight
  end)
  local buckets = {}
  for i = 1, math.min(jobs, #weighted) do buckets[i] = { weight = 0, files = {} } end
  for _, item in ipairs(weighted) do
    local lightest = buckets[1]
    for i = 2, #buckets do
      if buckets[i].weight < lightest.weight then lightest = buckets[i] end
    end
    lightest.weight = lightest.weight + item.weight
    lightest.files[#lightest.files + 1] = item.file
  end
  for _, bucket in ipairs(buckets) do table.sort(bucket.files) end
  return buckets
end

-- busted 的汇总行：`12 successes / 0 failures / 0 errors / 0 pending : 0.123 seconds`。
local SUMMARY = "(%d+) successes? / (%d+) failures? / (%d+) errors? / (%d+) pending : ([%d%.]+) second"

-- 取最后一次命中：分片输出里本该只有一条，留出「输出里恰好引用了这句话」的余地。
local function summary_of(text)
  local found
  -- 第 5 个捕获（各分片自报的秒数）只用来确认这一行是汇总行：分片互相争用，求和没有意义，
  -- 末行的 T 用本进程的墙钟差值。
  for successes, failures, errors, pending in text:gmatch(SUMMARY) do
    found = {
      successes = tonumber(successes),
      failures = tonumber(failures),
      errors = tonumber(errors),
      pending = tonumber(pending),
    }
  end
  return found
end

local function print_block(header, output)
  if header ~= "" then io.stdout:write(header .. "\n") end
  if output == nil or output == "" then return end
  io.stdout:write(output)
  if output:sub(-1) ~= "\n" then io.stdout:write("\n") end
end

local function is_clean_pass(code, output)
  if code ~= 0 then return false end
  local sum = summary_of(output or "")
  return sum ~= nil and sum.failures == 0 and sum.errors == 0
end

-- 分片并跑：先全部起来，再按完成顺序收。哪片先完就先打哪片，失败现场不必等别的分片。
-- 分片卡死时 done.txt 永不出现，整段受 shard_timeout 墙钟上限保护（缺省 120s），
-- 超时分片按崩溃计（code=nil → 无汇总行 → errors+1），打印其文件清单并保留日志目录。
local function run_shards(root, tmp_dir, plans, compact, shard_timeout)
  local timeout = shard_timeout or M.DEFAULT_SHARD_TIMEOUT
  local started = os.clock()
  local items = {}
  for i, plan in ipairs(plans) do
    items[i] = {
      index = i,
      count = #plan.files,
      files = plan.files,
      handle = seam.spawn_bg({ argv = plan.argv, cwd = root, tmp_dir = tmp_dir, env = plan.env }),
    }
  end
  local finished = 0
  while finished < #items do
    if os.clock() - started > timeout then
      for _, item in ipairs(items) do
        if not item.reported then
          item.reported = true
          item.code = nil
          item.output = seam.bg_output(item.handle)
          finished = finished + 1
          print_block(string.format(
            "--- 分片 %d/%d（%d 个文件）超过 %d 秒没有完成，按崩溃计 ---\n--- 日志目录 %s ---\n--- 文件清单: %s ---",
            item.index, #items, item.count, timeout, item.handle.dir, table.concat(item.files, ", ")), item.output)
        end
      end
      break
    end
    for _, item in ipairs(items) do
      if not item.reported then
        local code = seam.bg_done(item.handle)
        if code ~= nil then
          item.reported = true
          item.code = code
          item.output = seam.bg_output(item.handle)
          finished = finished + 1
          local clean = is_clean_pass(code, item.output)
          local header = string.format("--- 分片 %d/%d（%d 个文件）退出码 %d ---",
            item.index, #items, item.count, code)
          -- 失败的分片留日志目录，成功的不留（tmp/ 不堆东西）。
          if code ~= 0 then
            header = header .. "\n--- 日志目录 " .. item.handle.dir .. " ---"
          else
            seam.bg_close(item.handle)
          end
          if not compact or not clean then
            print_block(header, item.output)
          end
        end
      end
    end
    -- 50 ms 一轮：分片是秒级的，多等几十毫秒不影响墙钟，却少空转一些。
    if finished < #items then seam.sleep(50) end
  end
  return items
end

function M.main(args, env)
  local opts, err = parse(args or {})
  if not opts then
    io.stderr:write("test: " .. err .. "\n\n" .. M.usage())
    return 2
  end
  if opts.help then
    io.stdout:write(M.usage())
    return 0
  end
  local busted = seam.which("busted")
  if not busted then
    io.stderr:write("test: 找不到 busted。按固定版本用 luarocks 安装（luarocks --local install busted），"
      .. "并确认 %APPDATA%\\luarocks\\bin 在 PATH 中\n")
    return exit_code.UNAVAILABLE
  end
  local root = repo_root(env)
  -- 子进程身份：夹具要一个「同一次跑批里每个分片都不同」的标记。时钟给不了这个保证
  -- （MSVC 的 clock() 只有毫秒粒度，并起的进程会撞在同一毫秒），所以由跑批的人显式发号。
  local run_token = string.format("%d-%d", os.time(), math.floor(os.clock() * 1000 + 0.5))
  local function child_env(shard)
    return { SE_TEST_PROCESS = shard and (run_token .. "-" .. shard) or run_token }
  end
  local base_argv = { busted, "--run=" .. opts.lane }
  for _, a in ipairs(opts.rest) do base_argv[#base_argv + 1] = a end

  -- 串行：缺省保持原来的行为（直接透传到控制台）；--compact 时捕获输出，通过仅打末行汇总，失败全量打印。
  if opts.jobs <= 1 then
    if not opts.compact then
      if seam.spawn({ argv = base_argv, cwd = root, env = child_env() }) ~= 0 then return exit_code.FAILURE end
      return exit_code.OK
    end
    local started = os.clock()
    local code, output = seam.capture({ argv = base_argv, cwd = root, tmp_dir = root .. "/tmp", env = child_env() })
    local sum = summary_of(output or "")
    local failed = code ~= 0 or not sum or sum.failures > 0 or sum.errors > 0
    if failed then
      print_block("", output)
      if not sum then
        io.stdout:write("test: 没有输出汇总行（没跑完或超时），已计入 errors\n")
        io.stdout:write(string.format("0 successes / 0 failures / 1 errors / 0 pending : %.2f seconds\n", os.clock() - started))
      end
      return exit_code.FAILURE
    end
    if sum.successes == 0 then
      io.stdout:write("test: 这次一条用例都没有跑到（--filter 是否写错？），0 成功不等于通过\n")
    end
    io.stdout:write(string.format("%d successes / %d failures / %d errors / %d pending : %.2f seconds\n",
      sum.successes, sum.failures, sum.errors, sum.pending, os.clock() - started))
    return exit_code.OK
  end

  -- 并行：busted 的 ROOT 参数交给分片后就没法按车道发现文件了，宁可报用法错误也不猜。
  -- 只拦「确实是路径」的参数：busted 还有空格取值的写法（如 `--filter pat`），值不以 - 开头，
  -- 按「不以 - 开头就是 ROOT」判会把人引到错误的改法上。
  for _, a in ipairs(opts.rest) do
    if seam.is_dir(root .. "/" .. a) or seam.is_dir(a) then
      io.stderr:write("test: -- 之后的 " .. a .. " 是 busted 的 ROOT 参数，与 --jobs 分片冲突；"
        .. "去掉 --jobs，或去掉这个参数\n")
      return 2
    end
  end

  local cfg, cfg_err = load_config(root)
  if not cfg then
    io.stderr:write("test: " .. cfg_err .. "\n")
    return exit_code.FAILURE
  end
  local task = cfg[opts.lane] or cfg.default
  local all = cfg._all or {}
  if type(task) ~= "table" or type(task.ROOT) ~= "table" or #task.ROOT == 0 then
    io.stderr:write("test: .busted 的车道 " .. opts.lane .. " 没有 ROOT，无法分片\n")
    return exit_code.FAILURE
  end

  local stale = stale_serial_roots(cfg)
  if #stale > 0 then
    io.stderr:write("test: SERIAL_ROOTS 里有 .busted 已经不用的 ROOT（改车道时漏了同步）："
      .. table.concat(stale, ", ") .. "\n")
    return exit_code.FAILURE
  end

  local tmp_dir = root .. "/tmp"
  -- 墙钟用 os.clock：本仓只跑 Windows（ADR-0017），MSVC 的 clock() 是「进程启动至今的墙钟」而不是
  -- CPU 时间（实测空跑 ping 2 秒差值 2.07）。os.time 只有整秒，2.7 秒的运行会被写成 2 秒。
  local started = os.clock()
  -- crashed 计入 errors：分片没跑完（busted 起不来、Lua 崩溃、被信号打断）时输出里没有汇总行，
  -- 此时宁可让末行难看，也不能让它看起来全绿。
  local totals = { successes = 0, failures = 0, errors = 0, pending = 0, crashed = 0 }
  local failed = false

  local function account(code, output)
    local sum = summary_of(output or "")
    if sum then
      totals.successes = totals.successes + sum.successes
      totals.failures = totals.failures + sum.failures
      totals.errors = totals.errors + sum.errors
      totals.pending = totals.pending + sum.pending
    else
      totals.crashed = totals.crashed + 1
      totals.errors = totals.errors + 1
    end
    if code ~= 0 then failed = true end
  end

  for _, segment in ipairs(segments_of(task)) do
    local dirs = table.concat(segment.roots, ", ")
    if segment.blocked then
      -- 串行段：一条命令跑这段的全部 ROOT（busted 自己发现文件），输出收齐再打，好让末行能聚合它。
      if not opts.compact then
        io.stdout:write(string.format("--- 串行段 %s（%s）---\n", dirs, segment.blocked))
      end
      local argv = { busted, "--run=" .. opts.lane }
      for _, a in ipairs(opts.rest) do argv[#argv + 1] = a end
      for _, dir in ipairs(segment.roots) do argv[#argv + 1] = dir end
      local code, output = seam.capture({ argv = argv, cwd = root, tmp_dir = tmp_dir, env = child_env() })
      if not opts.compact then
        print_block("", output)
      elseif not is_clean_pass(code, output) then
        print_block(string.format("--- 串行段 %s（%s）退出码 %s ---", dirs, segment.blocked, tostring(code)), output)
      end
      account(code, output)
    else
      local files = {}
      local recursive = lane_setting(task, all, "recursive", false) == true
      local pattern = lane_setting(task, all, "pattern", "_spec")
      for _, dir in ipairs(segment.roots) do
        local found, find_err = root_files(root, dir, recursive, pattern)
        if not found then
          io.stderr:write("test: " .. find_err .. "\n")
          return exit_code.FAILURE
        end
        for _, file in ipairs(found) do files[#files + 1] = file end
      end
      if #files == 0 then
        io.stderr:write("test: 并行段 " .. dirs .. " 没有找到任何测试文件\n")
        return exit_code.FAILURE
      end
      local plans = {}
      for _, bucket in ipairs(shard(root, files, opts.jobs)) do
        local argv = { busted, "--run=" .. opts.lane }
        for _, a in ipairs(opts.rest) do argv[#argv + 1] = a end
        for _, file in ipairs(bucket.files) do argv[#argv + 1] = file end
        plans[#plans + 1] = { argv = argv, files = bucket.files, env = child_env(tostring(#plans + 1)) }
      end
      if not opts.compact then
        io.stdout:write(string.format("--- 并行段 %s：%d 个文件分 %d 片 ---\n", dirs, #files, #plans))
      end
      for _, item in ipairs(run_shards(root, tmp_dir, plans, opts.compact, opts.shard_timeout)) do
        account(item.code, item.output)
      end
    end
  end

  -- 提示写在契约行之前、走 stdout：末行必须始终是契约行（`2>&1` 收流时也一样），
  -- 崩片场景恰恰最需要那行被脚本判读。
  if totals.crashed > 0 then
    io.stdout:write(string.format("test: %d 个分片没有输出汇总行（没跑完或超时），已计入 errors\n", totals.crashed))
  end
  if totals.successes + totals.failures + totals.errors == 0 then
    io.stdout:write("test: 这次一条用例都没有跑到（--filter 是否写错？），0 成功不等于通过\n")
  end
  io.stdout:write(string.format("%d successes / %d failures / %d errors / %d pending : %.2f seconds\n",
    totals.successes, totals.failures, totals.errors, totals.pending, os.clock() - started))
  if failed or totals.failures + totals.errors > 0 then return exit_code.FAILURE end
  return exit_code.OK
end

return M
