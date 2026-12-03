-- 三端源码守卫：原 CODING_STANDARDS.md 里能机械判定的条目搬到这里（人审只留判断类规则）。
-- 失败方式先列：
--   1. require 少写工程前缀 → 裸名不在宿主的模块搜索路径里，运行期才炸；
--   2. require 的大小写与文件名不一致 → 本机（不区分大小写）能跑，换环境或宿主后炸；
--   3. require 到不存在的文件 → 模块改名或删除后只在运行时报错；
--   4. 业务代码 require 引擎存根 EggyAPI / EggyEditorAPI → 类型存根被当模块加载；
--   5. 业务代码出现 io / os / package / debug 调用 → SE 沙盒里这些是 nil，调用即崩；
-- 三端 packages/ 是整包交付的外来件（ADR-0022 / ADR-0043），不吃第 5、6 条；第 2、3 条照查（包按原始字节交付，路径同样不能错）。
-- 这边只管源码文本的卫生，所以两边各自独立，改登记表不必动这里。
local fs = require("tests.support.fs_fixture")
local Arch = require("tools.arch_policy")
local lfs = require("lfs")

local BUSINESS_ROOTS = { "client", "common", "server" }
local VOCABULARY_ROOTS = { "client", "common", "server", "tools", "tests" }
local SEAM_FILE_ALLOWLIST = {
  ["tools/seam.lua"] = true,
  ["tests/native/ability_seams_test.lua"] = true,
  ["tests/native/platform_seam_test.lua"] = true,
  ["tests/native/guards/seam_cli_test.lua"] = true,
}
local SEAM_LABEL_PATTERNS = {
  "%-%-%s*接缝[：:]",
  "%-%-%s*被测接缝[：:]",
  "%-%-%s*测试接缝",
  "%-%-%s*[Ss][Ee][Aa][Mm][：:]",
  "describe%s*%(%s*[\"'][^\"']*宿主接缝",
}
local BANNED_GLOBALS = { "io", "os", "package", "debug" }
local TARGET_GLOBAL_RANKS = { [1] = true, [2] = true, [4] = true, [5] = true }
local FORBIDDEN_GLOBAL_PATTERNS = {
  { id = "game:", pattern = "%f[%w_]game%s*:" },
  { id = "GetService", pattern = "%f[%w_]GetService%f[^%w_]" },
  { id = "_G", pattern = "%f[%w_]_G%f[^%w_]" },
  { id = "RunService", pattern = "%f[%w_]RunService%f[^%w_]" },
  { id = "LocalPlayer", pattern = "%f[%w_]LocalPlayer%f[^%w_]" },
}
-- L2/L3/L5/L6 引擎全局符号只减不增基线（实测 3 文件 7 处；新模块默认 0，清零后须删基线项）
local ENGINE_GLOBAL_BASELINE = {
  ["server/gameplay/fish_tree.lua"] = 2,
  ["server/gameplay/life_facade.lua"] = 3,
  ["server/gameplay/player_fisherman.lua"] = 2,
}
local REENTRANT_ENTRIES = {
  mount = true,
  on_player_added = true,
  Attach = true,
  bind = true,
  bind_host = true,
  watch_character = true,
}

local function is_reentrant_entry(path, name)
  if REENTRANT_ENTRIES[name] then return true end
  if path:match("^client/views/") and (name == "spec" or name:match("_spec$")) then
    return true
  end
  return false
end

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

local function is_dir(path)
  return lfs.attributes(path, "mode") == "directory"
end

local function walk(dir, out, all_files, skip_packages)
  for _, name in ipairs(fs.list_dir(dir)) do
    local full = dir .. "/" .. name
    if is_dir(full) then
      if not (skip_packages and name == "packages") then
        walk(full, out, all_files, skip_packages)
      end
    elseif all_files or name:match("%.lua$") then
      out[#out + 1] = full
    end
  end
  return out
end

local source_files_memo
local function source_files()
  if source_files_memo then return source_files_memo end
  local out = {}
  for _, root in ipairs(BUSINESS_ROOTS) do walk(root, out) end
  table.sort(out)
  source_files_memo = out
  return out
end

local function vocabulary_files()
  local out = {}
  for _, root in ipairs(VOCABULARY_ROOTS) do walk(root, out, true, true) end
  table.sort(out)
  return out
end

local function business_files()
  local out = {}
  for _, path in ipairs(source_files()) do
    if not path:find("/packages/", 1, true) then out[#out + 1] = path end
  end
  return out
end

local sources_memo
local function source_of(path)
  sources_memo = sources_memo or {}
  if not sources_memo[path] then
    sources_memo[path] = assert(fs.slurp(path), "读不到源码 " .. path)
  end
  return sources_memo[path]
end

local requires_memo = {}
local function requires_of(path)
  if not requires_memo[path] then
    requires_memo[path] = Arch.requires(source_of(path))
  end
  return requires_memo[path]
end

local code_only_memo = {}
local function code_only_of(path)
  if not code_only_memo[path] then
    code_only_memo[path] = Arch.code_only(source_of(path))
  end
  return code_only_memo[path]
end

local function shadows_local(code, name)
  for decl in code:gmatch("local%s+([%w_,%s]+)") do
    for candidate in decl:gmatch("[%w_]+") do
      if candidate == name then return true end
    end
  end
  return false
end

local function line_of(text, position)
  return select(2, text:sub(1, position):gsub("\n", "")) + 1
end

local function arch_rank_of(path)
  local id = path:sub(1, -5):gsub("/", ".")
  for index, group in ipairs(Arch.policy.levels) do
    for _, mod in ipairs(group.modules or {}) do
      if id == mod then return index - 1 end
    end
    for _, prefix in ipairs(group.ids or {}) do
      if id == prefix or id:sub(1, #prefix + 1) == prefix .. "." then
        return index - 1
      end
    end
  end
  return nil
end

local function count_forbidden_globals(code)
  local count, hits, line_no = 0, {}, 0
  for line in (code .. "\n"):gmatch("([^\n]*)\n") do
    line_no = line_no + 1
    for _, rule in ipairs(FORBIDDEN_GLOBAL_PATTERNS) do
      for _ in line:gmatch(rule.pattern) do
        count = count + 1
        hits[#hits + 1] = line_no .. ":" .. rule.id
      end
    end
  end
  return count, hits
end

local LUA_STOP_KEYWORDS = {
  ["and"] = true, ["break"] = true, ["do"] = true, ["else"] = true,
  ["elseif"] = true, ["end"] = true, ["false"] = true, ["for"] = true,
  ["function"] = true, ["goto"] = true, ["if"] = true, ["in"] = true,
  ["local"] = true, ["nil"] = true, ["not"] = true, ["or"] = true,
  ["repeat"] = true, ["return"] = true, ["then"] = true, ["true"] = true,
  ["until"] = true, ["while"] = true,
}

local function skip_spaces_back(text, pos)
  while pos >= 1 and text:sub(pos, pos):match("%s") do
    pos = pos - 1
  end
  return pos
end

local function skip_balanced_back(text, pos, close_ch, open_ch)
  local depth = 0
  while pos >= 1 do
    local ch = text:sub(pos, pos)
    if ch == close_ch then
      depth = depth + 1
    elseif ch == open_ch then
      depth = depth - 1
      if depth == 0 then return pos - 1 end
    end
    pos = pos - 1
  end
  return nil
end

local function read_lhs_item_back(text, pos)
  pos = skip_spaces_back(text, pos)
  local item_end = pos
  if pos < 1 then return nil, pos end

  local expect_prefix = false
  local cur = pos
  while cur >= 1 do
    cur = skip_spaces_back(text, cur)
    if cur < 1 then break end
    local ch = text:sub(cur, cur)
    if ch == "]" then
      local before = skip_balanced_back(text, cur, "]", "[")
      if not before then return nil, cur end
      cur = before
      expect_prefix = true
    elseif ch == ")" then
      local before = skip_balanced_back(text, cur, ")", "(")
      if not before then return nil, cur end
      cur = before
      expect_prefix = true
    elseif ch:match("[%w_]") then
      local word_end = cur
      while cur >= 1 and text:sub(cur, cur):match("[%w_]") do
        cur = cur - 1
      end
      local word = text:sub(cur + 1, word_end)
      if LUA_STOP_KEYWORDS[word] then
        if expect_prefix then return nil, cur end
        cur = word_end
        break
      end
      local prev = skip_spaces_back(text, cur)
      if prev >= 1 and (text:sub(prev, prev) == "." or text:sub(prev, prev) == ":") then
        cur = prev - 1
        expect_prefix = true
      else
        cur = prev
        break
      end
    else
      if expect_prefix then return nil, cur end
      break
    end
  end

  local item_start = cur + 1
  while item_start <= item_end and text:sub(item_start, item_start):match("%s") do
    item_start = item_start + 1
  end
  if item_start > item_end then return nil, cur end
  return text:sub(item_start, item_end), cur, item_start, item_end
end

-- 检查单条多重赋值是否同时写 MaxHealth 与 Health（点号或字符串下标写法；ADR-0045：SE 引擎会按旧上限截断初始血量）。
local function health_multi_assign_lines(code, raw_src)
  local src = (type(raw_src) == "string" and #raw_src == #code) and raw_src or code
  local lines, from = {}, 1
  while true do
    local eq = code:find("=", from, true)
    if not eq then break end
    local prev = eq > 1 and code:sub(eq - 1, eq - 1) or ""
    local next_ch = code:sub(eq + 1, eq + 1)
    if next_ch ~= "=" and not prev:match("[=~<>]") then
      local has_max_health, has_health, count = false, false, 0
      local cur = eq - 1
      while cur >= 1 do
        local item, next_cur, item_start, item_end = read_lhs_item_back(code, cur)
        if not item then break end
        count = count + 1
        local raw_item = src:sub(item_start, item_end)
        if item:match("%.%s*MaxHealth$") or raw_item:match("%[%s*[\"']MaxHealth[\"']%s*%]$") then
          has_max_health = true
        end
        if item:match("%.%s*Health$") or raw_item:match("%[%s*[\"']Health[\"']%s*%]$") then
          has_health = true
        end
        local sep = skip_spaces_back(code, next_cur)
        if sep < 1 or code:sub(sep, sep) ~= "," then break end
        cur = sep - 1
      end
      if count >= 2 and has_max_health and has_health then
        lines[#lines + 1] = line_of(code, eq)
      end
    end
    from = eq + 1
  end
  return lines
end

-- 每条断言都是同一形状：逐文件收问题，排序后要求为空。collect 返回 nil 或问题列表，
-- 这样一条违规不会掩盖同一文件里的下一条，失败消息也自带文件路径。
local function scan(files, collect)
  local bad = {}
  for _, path in ipairs(files) do
    for _, why in ipairs(collect(path, source_of(path)) or {}) do
      bad[#bad + 1] = why
    end
  end
  table.sort(bad)
  assert.same({}, bad)
end

describe("三端源码守卫", function()
  it("test_scans_the_whole_business_tree", function()
    assert.is_true(#source_files() > 200,
      "三端只扫到 " .. #source_files() .. " 个模块文件，扫描口径坏了")
  end)

  it("test_requires_carry_project_prefix", function()
    scan(business_files(), function(path, src)
      local bad = {}
      for _, mod in ipairs(requires_of(path)) do
        if not mod:match("^client%.") and not mod:match("^common%.") and not mod:match("^server%.") then
          bad[#bad + 1] = path .. " → " .. mod
        end
      end
      return bad
    end)
  end)

  it("test_require_paths_match_file_case", function()
    local exact = {}
    for _, path in ipairs(source_files()) do exact[path] = true end
    scan(source_files(), function(path, src)
      local bad = {}
      for _, mod in ipairs(requires_of(path)) do
        local want = mod:gsub("%.", "/") .. ".lua"
        if not exact[want] then
          local near
          for candidate in pairs(exact) do
            if candidate:lower() == want:lower() then
              near = candidate
              break
            end
          end
          if near then
            bad[#bad + 1] = path .. " → " .. mod .. "（实际文件是 " .. near .. "）"
          else
            bad[#bad + 1] = path .. " → " .. mod .. "（没有这个文件）"
          end
        end
      end
      return bad
    end)
  end)

  it("test_business_code_does_not_require_engine_stubs", function()
    local stubs = { EggyAPI = true, EggyEditorAPI = true }
    scan(business_files(), function(path, src)
      local bad = {}
      for _, mod in ipairs(requires_of(path)) do
        if stubs[mod] or stubs[mod:match("[^.]+$")] then
          bad[#bad + 1] = path .. " → " .. mod
        end
      end
      return bad
    end)
  end)

  it("test_business_code_avoids_sandbox_removed_globals", function()
    scan(business_files(), function(path, src)
      local code = code_only_of(path)
      local bad = {}
      for _, name in ipairs(BANNED_GLOBALS) do
        -- 同名 local 会遮蔽全局（如 server/data/player_data.lua 的 local debug = GameCfg.Debug），
        -- 这类文件整份放行：宁可漏报，不误伤。
        local position = not shadows_local(code, name) and code:find("%f[%w_]" .. name .. "%s*[%.:]")
        if position then
          bad[#bad + 1] = path .. ":" .. line_of(code, position) .. " 用了 " .. name
        end
      end
      return bad
    end)
  end)

  it("test_reentrant_entrypoints_keep_connection_handles", function()
    local matched_entries = 0
    scan(business_files(), function(path, src)
      local code = code_only_of(path)
      local bad = {}
      local entry, entry_indent
      local number = 0
      for line in (code .. "\n"):gmatch("([^\n]*)\n") do
        number = number + 1
        local indent, opened = line:match("^([ \t]*)function%s+[%w_.]+[.:]([%w_]+)%s*%(")
        if opened then
          if is_reentrant_entry(path, opened) then
            entry = opened
            entry_indent = indent
            matched_entries = matched_entries + 1
          elseif entry and #indent <= #entry_indent then
            entry = nil
            entry_indent = nil
          end
        elseif entry then
          local fn_indent = line:match("^([ \t]*)function%s")
          if line:match("^" .. entry_indent .. "end%s*$")
              or line:match("^" .. entry_indent .. "end%s*;")
              or (fn_indent and #fn_indent <= #entry_indent) then
            entry = nil
            entry_indent = nil
          else
            local position = line:find(":%s*Connect%s*%(")
            if position then
              local prefix = line:sub(1, position - 1):match("[^;]*$") or ""
              if not has_assignment(prefix) and not prefix:find("%f[%w_]return%f[^%w_]") then
                bad[#bad + 1] = path .. ":" .. number .. " " .. entry .. " 里的 Connect 没存句柄"
              end
            end
          end
        end
      end
      return bad
    end)
    assert.is_true(matched_entries > 0, "未扫到任何可重入口函数，扫描口径失效")
  end)

  it("test_remote_event_creation_stays_inside_reutil", function()
    scan(business_files(), function(path, src)
      local code, bad = code_only_of(path), {}
      local old = code:find("game%s*:%s*CreateRemoteEvent%s*%(")
      if old then
        bad[#bad + 1] = path .. ":" .. line_of(code, old) .. " 使用未公开 game:CreateRemoteEvent"
      end
      -- 官方零改动共享测试底座（common/test/framework.lua）负责创建 QATestCommand/QATestReport（ADR-0047）。
      if path ~= "common/re_util.lua" and path ~= "common/test/framework.lua" then
        local direct = code:find("RemoteEvent%s*%.%s*New%s*%(")
        if direct then
          bad[#bad + 1] = path .. ":" .. line_of(code, direct) .. " 绕过 REUtil 直接调用 RemoteEvent.New"
        end
      end
      return bad
    end)
  end)

  it("test_realm_specific_services_stay_on_their_realm", function()
    local banned = {
      client = { DataStoreService = true, MemoryStoreService = true },
      server = { UserInputService = true },
    }
    scan(business_files(), function(path, src)
      local realm = path:match("^([^/]+)/")
      if not banned[realm] then return {} end
      local code, bad, from = code_only_of(path), {}, 1
      while true do
        local first, last = code:find("GetService%s*%(", from)
        if not first then break end
        local service = src:sub(first):match("^GetService%s*%(%s*['\"]([^'\"]+)['\"]")
        if service and banned[realm][service] then
          bad[#bad + 1] = path .. ":" .. line_of(code, first) .. " 在 " .. realm .. " 使用 " .. service
        end
        from = last + 1
      end
      if realm == "server" then
        local local_player = code:find("Players%s*%.%s*LocalPlayer%f[^%w_]")
        if local_player then
          bad[#bad + 1] = path .. ":" .. line_of(code, local_player) .. " 在 server 访问 Players.LocalPlayer"
        end
      end
      return bad
    end)
  end)

  it("test_last_seq_is_cleared_on_player_removing", function()
    local checked = 0
    scan(business_files(), function(path, src)
      if not path:match("^server/") then return {} end
      local code = code_only_of(path)
      if not code:find("self%s*%.%s*last_seq%f[^%w_]") then return {} end
      checked = checked + 1
      local padded = "\n" .. code
      local first, last, indent = padded:find("\n([ \t]*)function%s+[%w_.]+%s*:%s*on_player_removing%s*%b()")
      if not first then
        return { path .. " 使用 self.last_seq 但没有 on_player_removing" }
      end
      local body_end = padded:find("\n" .. indent .. "end%f[^%w_]", last + 1)
        or padded:find("\n" .. indent .. "function%s", last + 1)
      local body = padded:sub(last + 1, body_end)
      local cleared = false
      for line in (body .. "\n"):gmatch("([^\n]*)\n") do
        for statement in line:gmatch("[^;]+") do
          local from = 1
          while true do
            local equal = statement:find("=", from, true)
            if not equal then break end
            if statement:sub(equal + 1, equal + 1) ~= "="
                and not statement:sub(equal - 1, equal - 1):match("[=~<>]") then
              local lhs, rhs = statement:sub(1, equal - 1), statement:sub(equal + 1)
              if lhs:find("self%s*%.%s*last_seq%f[^%w_]") and rhs:find("nil%f[^%w_]") then
                cleared = true
              end
            end
            from = equal + 1
          end
        end
      end
      if not cleared then return { path .. " 的 on_player_removing 没有给 self.last_seq 赋 nil" } end
      return {}
    end)
    assert.is_true(checked > 0, "未扫到任何使用 self.last_seq 的服务端模块，扫描口径失效")
  end)

  it("test_max_health_and_health_are_not_multi_assigned", function()
    local bad_samples = {
      "controller.MaxHealth, controller.Health = max_health, max_health",
      "controller.Health, controller.MaxHealth = max_health, max_health",
      "carrier.Controller.MaxHealth, carrier.Controller.Health = hp, hp",
      "ctrl.MaxHealth, ctrl.Health, ctrl.Tag = hp, hp, 'fish'",
      "ctrl.Other, ctrl.Health, ctrl.MaxHealth = 1, hp, hp",
      "ctrl.MaxHealth,\n  ctrl.Health = hp, hp",
      "units[1].MaxHealth, get_ctrl().Health = hp, hp",
      "do_something(); ctrl.MaxHealth, ctrl.Health = hp, hp",
      'ctrl["MaxHealth"], ctrl["Health"] = hp, hp',
      "ctrl['Health'], ctrl['MaxHealth'] = hp, hp",
    }
    for _, sample in ipairs(bad_samples) do
      local hits = health_multi_assign_lines(Arch.code_only(sample), sample)
      assert.is_true(#hits > 0, "应当拦截多重赋值：" .. sample)
    end

    local ok_samples = {
      "controller.MaxHealth = max_health\ncontroller.Health = max_health",
      "controller.MaxHealth = max_health; controller.Health = max_health",
      "-- controller.MaxHealth, controller.Health = max_health, max_health",
      "--[[ controller.Health, controller.MaxHealth = max_health, max_health ]]",
      "controller.MaxHealth = max_health -- , controller.Health = max_health",
      'local msg = "controller.MaxHealth, controller.Health = 200, 200"',
      "local carrier = { MaxHealth = max_health, Health = max_health }",
      "local payload = { Health = fish.carrier.Health, MaxHealth = fish.carrier.MaxHealth }",
      "local max_hp, hp = controller.MaxHealth, controller.Health",
      "local max_hp = controller.MaxHealth\ncontroller.Health = max_hp",
      "if a.MaxHealth == b.Health then end",
      "controller.MaxHealth, ready = max_health, true",
      "controller.MaxHealthCap, controller.HealthBar = 10, 20",
      'ctrl["MaxHealth"] = hp\nctrl["Health"] = hp',
    }
    for _, sample in ipairs(ok_samples) do
      local hits = health_multi_assign_lines(Arch.code_only(sample), sample)
      assert.same({}, hits, "不应误报合法写法：" .. sample)
    end

    scan(business_files(), function(path, src)
      local bad = {}
      for _, line in ipairs(health_multi_assign_lines(code_only_of(path), src)) do
        bad[#bad + 1] = path .. ":" .. line .. " 禁止单条多重赋值同时写 MaxHealth 与 Health（须先 MaxHealth 后 Health 分两条语句写）"
      end
      return bad
    end)
  end)

  it("test_l2_l3_l5_l6_avoid_engine_globals_within_baseline", function()
    assert.are.equal(0, (count_forbidden_globals(Arch.code_only('-- game:GetService("World") _G.RunService LocalPlayer'))))
    assert.are.equal(0, (count_forbidden_globals(Arch.code_only('local msg = "_G.RunService game:GetService LocalPlayer"'))))
    assert.are.equal(5, (count_forbidden_globals(Arch.code_only('local _ = game:GetService("World"), _G, RunService, LocalPlayer'))))

    local scanned, seen = 0, {}
    scan(business_files(), function(path)
      if path:find("/test/", 1, true) or path:find("/_trigger/", 1, true) then
        return {}
      end
      local rank = arch_rank_of(path)
      if not rank or not TARGET_GLOBAL_RANKS[rank] then
        return {}
      end
      scanned = scanned + 1
      seen[path] = true
      local count, hits = count_forbidden_globals(code_only_of(path))
      local limit = ENGINE_GLOBAL_BASELINE[path] or 0
      if count > limit then
        return {
          string.format("%s(L%d) 禁用引擎全局符号超基线：%d > %d（%s）",
            path, 7 - rank, count, limit, table.concat(hits, ", "))
        }
      end
      if ENGINE_GLOBAL_BASELINE[path] and count == 0 then
        return { path .. " 已清零禁用引擎全局符号，请从 ENGINE_GLOBAL_BASELINE 移除过期基线项" }
      end
      return {}
    end)
    assert.is_true(scanned > 100, "L2/L3/L5/L6 模块扫描口径失效: " .. scanned)
    local stale = {}
    for path in pairs(ENGINE_GLOBAL_BASELINE) do
      if not seen[path] then
        stale[#stale + 1] = path .. " 已不在 L2/L3/L5/L6 扫描范围，请从 ENGINE_GLOBAL_BASELINE 移除"
      end
    end
    table.sort(stale)
    assert.same({}, stale)
  end)

  it("test_tests_avoid_deep_spoke_runtime_require", function()
    local allow = {
      ["tests/native/guards/package_types_guard_test.lua"] = true,
    }
    local test_files = walk("tests", {})
    assert.is_true(#test_files > 0, "测试目录扫描为空，扫描口径失效")
    scan(test_files, function(path, src)
      if allow[path] then return {} end
      local bad = {}
      for _, mod in ipairs(Arch.requires(src)) do
        if (mod:match("^common%.packages%.spoke%.") or mod:match("^common%.packages%.spoke_eggy%."))
            and mod ~= "common.packages.spoke.api"
            and mod ~= "common.packages.spoke_eggy.api" then
          bad[#bad + 1] = path .. " → " .. mod
        end
      end
      return bad
    end)
  end)

  it("test_client_avoids_hardcoded_protocol_channel_literals", function()
    local Protocol = require("common.protocol")
    local channel_set = {}
    for _, tbl in ipairs({ Protocol.C2S, Protocol.S2C }) do
      for _, name in pairs(tbl) do channel_set[name] = true end
    end
    local function find_literals(src)
      local bad, ln = {}, 0
      for line in (src .. "\n"):gmatch("([^\n]*)\n") do
        ln = ln + 1
        local no_comment = line:gsub("%-%-.*$", "")
        for lit in no_comment:gmatch("[\"']([%w_]+)[\"']") do
          if channel_set[lit] then bad[#bad + 1] = ln .. ":" .. lit end
        end
      end
      return bad
    end
    assert.same({ "1:ShopAction", "2:ItemBarState" }, find_literals('send("ShopAction")\nif ch == \'ItemBarState\' then end'))
    assert.same({}, find_literals('send(Protocol.C2S.ShopAction) -- "ItemBarState"'))
    scan(business_files(), function(path, src)
      if not path:match("^client/") or path:match("^client/test/") then return {} end
      local out = {}
      for _, hit in ipairs(find_literals(src)) do out[#out + 1] = path .. ":" .. hit end
      return out
    end)
  end)

  it("test_client_avoids_mutating_ctx_services", function()
    local function writes(code)
      local hits, ln = {}, 0
      for line in (code .. "\n"):gmatch("([^\n]*)\n") do
        ln = ln + 1
        if (line .. " "):find("ctx%.services%.[%w_]+%s*=[^=]") then hits[#hits + 1] = ln end
      end
      return hits
    end
    assert.same({ 1 }, writes("ctx.services.reel = {}"))
    assert.same({}, writes("if ctx.services.reel == nil then end"))
    scan(business_files(), function(path)
      if path ~= "client/main.lua" and not path:match("^client/views/") then return {} end
      local out = {}
      for _, ln in ipairs(writes(code_only_of(path))) do out[#out + 1] = path .. ":" .. ln end
      return out
    end)
  end)
end)

local function seam_label_violation(src)
  for _, pattern in ipairs(SEAM_LABEL_PATTERNS) do
    if src:match(pattern) then return pattern end
  end
  return nil
end

describe("工程用语守卫", function()
  it("test_seam_file_names_stay_within_allowlist", function()
    local files = vocabulary_files()
    assert.is_true(#files > 0, "工程用语文件名扫描为空，扫描口径失效")
    local bad, seen = {}, {}
    for _, path in ipairs(files) do
      if path:lower():find("seam", 1, true) then
        seen[path] = true
        if not SEAM_FILE_ALLOWLIST[path] then
          bad[#bad + 1] = path .. " 不在 seam 文件名白名单内"
        end
      end
    end
    for path in pairs(SEAM_FILE_ALLOWLIST) do
      if not seen[path] then
        bad[#bad + 1] = path .. " 已不存在或不含 seam，请从 SEAM_FILE_ALLOWLIST 移除"
      end
    end
    table.sort(bad)
    assert.same({}, bad)
  end)

  it("test_generic_seam_labels_are_rejected", function()
    local bad_samples = {
      "-- " .. "接缝：被测入口",
      "-- 被测" .. "接缝：AbilityAPI",
      "-- 测试" .. "接缝",
      "-- " .. "Seam: tools.seam",
      'describe("业务' .. '宿主接缝（#1）")',
    }
    for _, src in ipairs(bad_samples) do
      assert.is_true(seam_label_violation(src) ~= nil)
    end
    assert.is_nil(seam_label_violation("-- 拼接接缝：几何拼合处"))
    assert.is_nil(seam_label_violation('describe("宿主入口（#1）")'))

    local test_files = walk("tests", {})
    assert.is_true(#test_files > 0, "测试接缝标签扫描为空，扫描口径失效")
    scan(test_files, function(path, src)
      local pattern = seam_label_violation(src)
      if pattern then return { path .. " 含泛化接缝标签：" .. pattern } end
      return {}
    end)
  end)
end)
