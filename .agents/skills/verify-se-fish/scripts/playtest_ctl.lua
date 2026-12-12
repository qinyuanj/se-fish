-- 试玩控制与取证辅助 CLI（开发区工具，不进三端出货集）。
-- 沉淀真机实测标定的高频操作：实例发现、双端状态快照、EUI→物理像素零误差转换、
-- HUD 顶级控件重叠扫描、节点精准触控点击与防旧帧截图校验。
--
-- 用法：
--   lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua [--instance <pid>] <subcommand> [args...]
--
-- 子命令：
--   resolve                          自动探测已连接的编辑器实例与当前试玩会话
--   state                            输出服务端玩家生命/饱食/坐标/金币/道具栏与活跃鱼快照
--   ui-probe [--check-overlap]       列出当前可见顶级 HUD 节点、物理像素坐标及 AABB 重叠检查
--   ui-click <node_name>             按实时 EUI→物理像素公式定位节点中心并发送真实 input touch
--   exec <server|client> <lua|@file> [marker]  提交 Lua 脚本并等待 marker 日志行返回
--   errors [session_id]              检查试玩会话中的 error 级日志数量与摘要
--   shot <out.png> [--verify-fresh]  调用 tools/screenshot.lua 抓图，并报告是否新鲜帧
--   studio-test <mode> [suite] [--timeout <sec>]
--                                    一键触发 SE Studio 运行时测试框架（framework|framework-server|
--                                    framework-client|server-int|client-int|e2e|e2e-start|e2e-stop|e2e-diag）
--                                    并按会话与父子 run 关系有界轮询解析 [TEST][...] 结构化结果

package.path = './?.lua;./?/init.lua;.agents/skills/verify-se-fish/scripts/?.lua;' .. package.path

local Seam = require('tools.seam')
local StudioTestLog = require('studio_test_log')

local IS_WIN = package.config:sub(1, 1) == '\\'

local function die(msg, code)
  io.stderr:write('[playtest_ctl] ' .. tostring(msg) .. '\n')
  os.exit(code or 1)
end

local function quote_arg(s)
  return '"' .. tostring(s):gsub('"', '\\"') .. '"'
end

local function run_cmd(cmd)
  -- Windows cmd.exe 遇到首字符为引号且内部含更多引号时会剥离首尾引号；外包一层引号可避免脱壳。
  local exec_cmd = IS_WIN and ('"' .. cmd .. ' 2>&1"') or (cmd .. ' 2>&1')
  local p = io.popen(exec_cmd, 'r')
  if not p then return '', 1 end
  local out = p:read('*a') or ''
  local ok, _, code = p:close()
  if type(ok) == 'number' then return out, ok end
  return out, ok and 0 or (code or 1)
end

local function editor_cli_path()
  local home = os.getenv('USERPROFILE') or os.getenv('HOME') or ''
  local rel = (Seam and Seam.EDITOR_CLI_REL) or '.eggitor/cli/editor-cli.exe'
  return (home:gsub('\\', '/') .. '/' .. rel)
end

local function run_ecli(instance, subargs)
  local cli = editor_cli_path()
  local inst_part = instance and (' --editor-instance ' .. tostring(instance)) or ''
  local cmd = quote_arg(cli) .. inst_part .. ' ' .. subargs
  return run_cmd(cmd)
end

local function resolve_instance(explicit)
  if explicit and explicit ~= '' then return explicit end
  local out = run_ecli(nil, 'status --json')
  local pid = out:match('"pid"%s*:%s*(%d+)')
    or out:match('editor_(%d+)%.log')
  return pid
end

local function current_session(instance)
  local st = run_ecli(instance, 'status --json')
  return st:match('"play_session"%s*:%s*"([^"]+)"')
end

local function write_temp_lua(code)
  local tmp_dir = os.getenv('TEMP') or os.getenv('TMP') or '/tmp'
  local path = (tmp_dir:gsub('\\', '/')) .. '/playtest_ctl_' .. tostring(os.time()) .. '_' .. tostring(math.random(10000, 99999)) .. '.lua'
  local f, err = io.open(path, 'wb')
  if not f then die('写入临时 Lua 脚本失败: ' .. tostring(err)) end
  f:write(code)
  f:close()
  return path
end

local function exec_and_grep(instance, platform, lua_code, marker, wait_sec)
  math.randomseed(os.time() + math.floor(os.clock() * 1000))
  local tmp = write_temp_lua(lua_code)
  local out, code = run_ecli(instance, string.format('exec -p %s --file %s --json', platform, quote_arg(tmp)))
  os.remove(tmp)
  if code ~= 0 then die('exec 提交失败: ' .. out, code) end
  if not marker or marker == '' then return out end
  local sess = current_session(instance)
  local sess_part = sess and (' --play-session ' .. quote_arg(sess)) or ''
  local logs = run_ecli(instance, string.format('log grep %s --context 0 --wait %d%s', quote_arg(marker), wait_sec or 4, sess_part))
  return logs
end

local function cmd_resolve(instance)
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local st = run_ecli(pid, 'status --json')
  print('instance=' .. pid)
  print(st)
end

local function cmd_state(instance)
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local tag = 'PCTL_ST_' .. tostring(os.time() % 100000)
  local code = string.format([[
local RT = require('server.runtime.server_runtime').current()
local PDH = require('server.host.player_data_host')
local p = game:GetService('Players'):GetPlayers()[1]
if not p then print('[%s] no_player'); return end
local pd = PDH:get_data_inst(p)
local pos = p.Character and p.Character.Position
local fishes = {}
for id, f in pairs(RT.runtime_env.fish_host.Fish) do
  fishes[#fishes+1] = tostring(id)..':'..tostring(f.fish_id)..'('..tostring(f.State)..')'
end
print(string.format('[%s] uid=%%s life=%%s hp=%%s hunger=%%s pos=%%.1f,%%.1f,%%.1f coin=%%s zone=%%s fishes=%%s',
  tostring(p.UserId), tostring(RT.life:life_status(p)), tostring(RT.life:snapshot_health(p)),
  tostring(p:GetAttribute('Hunger')),
  pos and pos.X or 0, pos and pos.Y or 0, pos and pos.Z or 0,
  tostring(pd and pd.data and pd.data.coin), tostring(pd and pd.data and (pd.data.Zone or pd.data.CurrentZone)),
  table.concat(fishes, ',')))
]], tag, tag)
  print(exec_and_grep(pid, 'server', code, tag, 4))
end

local function cmd_ui_probe(instance, check_overlap)
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local tag = 'PCTL_UI_' .. tostring(os.time() % 100000)
  local code = string.format([[
local UI = require('client.host.game_ui')
local root = UI:get_ui_root()
local cam = game:GetService('CameraService')
local live = cam and (cam.LiveCamera or cam.MainCamera)
local w_eui = root and root.Size and root.Size.X or 1920
local h_eui = root and root.Size and root.Size.Y or 1080
local w_px, h_px = w_eui, h_eui
if live and cam.WorldToScreenPoint then
  local ok, pt = pcall(function() return cam:WorldToScreenPoint(live.Position + live.Rotation:GetForward() * 10) end)
  if ok and pt and pt.X and pt.Y and pt.X > 10 and pt.Y > 10 then
    w_px, h_px = pt.X * 2, pt.Y * 2
  end
end
local boxes = {}
if root then
  for _, ch in ipairs(root:GetChildren()) do
    if ch.Visible ~= false and ch.Size and ch.Size.X > 0 and ch.Size.Y > 0 and ch.Position then
      local cx, cy, sw, sh = ch.Position.X, ch.Position.Y, ch.Size.X, ch.Size.Y
      local px = math.floor(cx * (w_px / w_eui) + 0.5)
      local py = math.floor((h_eui - cy) * (h_px / h_eui) + 0.5)
      boxes[#boxes+1] = { name = tostring(ch.Name), x1 = cx - sw/2, x2 = cx + sw/2, y1 = cy - sh/2, y2 = cy + sh/2, px = px, py = py, w = sw, h = sh }
    end
  end
end
print(string.format('[%s] eui=%%.0fx%%.0f px=%%.0fx%%.0f visible_top=%%d', w_eui, h_eui, w_px, h_px, #boxes))
for _, b in ipairs(boxes) do
  print(string.format('[%s_NODE] %%s sz=%%.0fx%%.0f px=(%%d,%%d)', b.name, b.w, b.h, b.px, b.py))
end
if %s then
  local overlaps = {}
  local function is_contained(outer, inner)
    return inner.x1 >= outer.x1 - 1 and inner.x2 <= outer.x2 + 1
      and inner.y1 >= outer.y1 - 1 and inner.y2 <= outer.y2 + 1
  end
  for i = 1, #boxes do
    for j = i + 1, #boxes do
      local a, b = boxes[i], boxes[j]
      if a.w < w_eui * 0.9 and b.w < w_eui * 0.9 then
        local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
        local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
        if ox > 1 and oy > 1 then
          local sub_label = (is_contained(a, b) and (b.name:find('Label') or b.name:find('Icon')))
            or (is_contained(b, a) and (a.name:find('Label') or a.name:find('Icon')))
          if not sub_label then
            overlaps[#overlaps+1] = a.name .. '<->' .. b.name .. string.format('(%%.0fx%%.0f)', ox, oy)
          end
        end
      end
    end
  end
  print('[%s_OVLP] ' .. (#overlaps == 0 and 'NONE' or table.concat(overlaps, ', ')))
end
]], tag, tag, check_overlap and 'true' or 'false', tag)
  print(exec_and_grep(pid, 'client', code, tag, 4))
end

local function cmd_ui_click(instance, node_name)
  if not node_name or node_name == '' then die('用法: ui-click <node_name>') end
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local tag = 'PCTL_CLK_' .. tostring(os.time() % 100000)
  local code = string.format([[
local UI = require('client.host.game_ui')
local root = UI:get_ui_root()
local cam = game:GetService('CameraService')
local live = cam and (cam.LiveCamera or cam.MainCamera)
local w_eui = root and root.Size and root.Size.X or 1920
local h_eui = root and root.Size and root.Size.Y or 1080
local w_px, h_px = w_eui, h_eui
if live and cam.WorldToScreenPoint then
  local ok, pt = pcall(function() return cam:WorldToScreenPoint(live.Position + live.Rotation:GetForward() * 10) end)
  if ok and pt and pt.X and pt.Y and pt.X > 10 and pt.Y > 10 then
    w_px, h_px = pt.X * 2, pt.Y * 2
  end
end
local function find_abs(node, ox, oy)
  if node.Visible == false then return nil end
  local nm = tostring(node.Name or '')
  local px = ox + (node.Position and node.Position.X or 0)
  local py = oy + (node.Position and node.Position.Y or 0)
  local sw = node.Size and node.Size.X or 0
  local sh = node.Size and node.Size.Y or 0
  local target_name = %q
  local matched = (nm == target_name)
  if not matched and target_name:sub(-1) == '*' then
    local pfx = target_name:sub(1, -2)
    matched = nm:sub(1, #pfx) == pfx
  end
  if matched then return px, py end
  local blx, bly = px - sw / 2, py - sh / 2
  for _, c in ipairs(node:GetChildren()) do
    local fx, fy = find_abs(c, blx, bly)
    if fx then return fx, fy end
  end
end
local cx, cy
if root then
  for _, ch in ipairs(root:GetChildren()) do
    cx, cy = find_abs(ch, 0, 0)
    if cx then break end
  end
end
if not cx then
  print('[%s] NOT_FOUND ' .. %q)
else
  local tx = math.floor(cx * (w_px / w_eui) + 0.5)
  local ty = math.floor((h_eui - cy) * (h_px / h_eui) + 0.5)
  print(string.format('[%s] FOUND %%s eui=(%%.0f,%%.0f) px=%%d,%%d', %q, cx, cy, tx, ty))
end
]], node_name, tag, node_name, tag, node_name)
  local logs = exec_and_grep(pid, 'client', code, tag, 4)
  local tx, ty = logs:match('px=(%d+),(%d+)')
  if not tx then
    die('未找到可见 EUI 节点: ' .. node_name .. '\n' .. logs)
  end
  local touch_out, code_t = run_ecli(pid, string.format('input touch %s %s --json', tx, ty))
  print(string.format('[playtest_ctl] clicked %s at (%s, %s)', node_name, tx, ty))
  print(touch_out)
  if code_t ~= 0 then os.exit(code_t) end
end

local function cmd_exec(instance, platform, source, marker)
  if not platform or not source then die('用法: exec <server|client> <lua|@file> [marker]') end
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local code = source
  if source:sub(1, 1) == '@' then
    local path = source:sub(2)
    local f, err = io.open(path, 'rb')
    if not f then die('读取 Lua 文件失败: ' .. tostring(err)) end
    code = f:read('*a')
    f:close()
  end
  print(exec_and_grep(pid, platform, code, marker, 6))
end

local function cmd_errors(instance, session_id)
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local sess = session_id or current_session(pid)
  local sess_part = sess and (' --play-session ' .. quote_arg(sess)) or ''
  local out = run_ecli(pid, 'log grep "." --level error --context 0 --max-matches 50' .. sess_part)
  print('session=' .. tostring(sess))
  print(out)
end

local function cmd_inv(instance)
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local tag = 'PCTL_INV_' .. tostring(os.time() % 100000)
  local code = string.format([[
local RT = require('server.runtime.server_runtime').current()
local PDH = require('server.host.player_data_host')
local GameCfg = require('common.rules.game_cfg')
local p = game:GetService('Players'):GetPlayers()[1]
if not p then print('[%s] no_player'); return end
local pd = PDH:get_data_inst(p)
local d = pd and pd.data or {}
local c = d.containers or {}
local ids = GameCfg.Items.ContainerId
local function fmt_c(tbl)
  local out = {}
  for slot, e in pairs(tbl or {}) do
    if type(e) == 'table' and e.itemId and (e.count or 0) > 0 then
      out[#out+1] = tostring(slot)..':'..tostring(e.itemId)..'x'..tostring(e.count)..(e.cooked and '(c)' or '')
    end
  end
  table.sort(out)
  return table.concat(out, ',')
end
local loots = {}
local gl = RT.runtime_env and RT.runtime_env.ground_loot
local pos = p.Character and p.Character.Position
if gl and gl.ground_loot_env and gl.ground_loot_env.records then
  for id, r in pairs(gl.ground_loot_env.records) do
    local lx = r.x or (r.position and r.position.X) or 0
    local lz = r.z or (r.position and r.position.Z) or 0
    local dist = pos and math.sqrt((lx - pos.X)^2 + (lz - pos.Z)^2) or 999
    if dist <= 60 then
      loots[#loots+1] = string.format('%%s:%%s@%%.0f,%%.0f(d=%%.1f)', tostring(id), tostring(r.itemId), lx, lz, dist)
    end
  end
end
table.sort(loots)
print(string.format('[%s] coin=%%s zone=%%s rod=%%s bait=%%s wep=%%s bar=[%%s] bag=[%%s] near_loot=[%%s]',
  tostring(d.coin), tostring(d.Zone or d.CurrentZone),
  tostring(d.RodId or d.rod), tostring(d.BaitId or d.bait), tostring(d.WeaponId or d.weapon),
  fmt_c(c[ids.ItemBar]), fmt_c(c[ids.Backpack]), table.concat(loots, ';')))
]], tag, tag)
  print(exec_and_grep(pid, 'server', code, tag, 4))
end

local function cmd_walk(instance, xs, ys, zs, tols)
  if not xs or not ys or not zs then die('用法: walk <x> <y> <z> [tol]') end
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local tx, ty, tz = tonumber(xs), tonumber(ys), tonumber(zs)
  local tol = tonumber(tols) or 3.0
  local out, code = run_ecli(pid, string.format('input move-to %.2f %.2f %.2f --json', tx, ty, tz))
  if code ~= 0 then die('move-to 失败: ' .. out, code) end
  local deadline = os.time() + 14
  local last_d = 9999
  while os.time() <= deadline do
    local tag = 'PCTL_WK_' .. tostring(os.time() % 100000) .. '_' .. tostring(math.random(100, 999))
    local probe = string.format([[
local p = game:GetService('Players'):GetPlayers()[1]
local pos = p and p.Character and p.Character.Position
if pos then print(string.format('[%s] pos=%%.2f,%%.2f,%%.2f', pos.X, pos.Y, pos.Z)) end
]], tag)
    local logs = exec_and_grep(pid, 'server', probe, tag, 3)
    local px, py, pz = logs:match('pos=([%-%.%d]+),([%-%.%d]+),([%-%.%d]+)')
    if px then
      local dx, dz = tonumber(px) - tx, tonumber(pz) - tz
      last_d = math.sqrt(dx * dx + dz * dz)
      if last_d <= tol then
        print(string.format('[playtest_ctl] arrived pos=(%s,%s,%s) dist=%.2f', px, py, pz, last_d))
        return
      end
    end
  end
  print(string.format('[playtest_ctl] walk timeout target=(%.1f,%.1f,%.1f) last_dist=%.2f', tx, ty, tz, last_d))
end

local function cmd_shot(instance, out_path, verify_fresh)
  if not out_path or out_path == '' then die('用法: shot <out.png> [--verify-fresh]') end
  local extra = verify_fresh and ' --verify-fresh' or ''
  local inst = instance and (' --editor-instance ' .. tostring(instance)) or ''
  local out, code = run_cmd('lua tools/cli.lua screenshot --backend auto' .. inst .. extra .. ' --out ' .. quote_arg(out_path))
  print(out)
  if code ~= 0 then os.exit(code) end
end

local function fetch_test_logs(pid, sess, wait_sec)
  local sess_part = sess and (' --play-session ' .. quote_arg(sess)) or ''
  local wait_part = (wait_sec and wait_sec > 0) and (' --wait ' .. tostring(wait_sec)) or ''
  local cmd = 'log grep "\\[TEST\\]\\[" --context 0 --max-matches 200' .. wait_part .. sess_part
  return run_ecli(pid, cmd)
end

local function snapshot_known_runs(pid, sess)
  local logs = fetch_test_logs(pid, sess, 0)
  local parsed = StudioTestLog.parse_logs(logs)
  local known = {}
  for _, id in ipairs(parsed.run_order) do known[id] = true end
  return known
end

local function submit_lua(pid, platform, code)
  math.randomseed(os.time() + math.floor(os.clock() * 1000))
  local tmp = write_temp_lua(code)
  local out, code_ret = run_ecli(pid, string.format('exec -p %s --file %s --json', platform, quote_arg(tmp)))
  os.remove(tmp)
  if code_ret ~= 0 then die('exec 提交失败 (' .. platform .. '): ' .. out, code_ret) end
  return out
end

local function wait_studio_test_run(pid, sess, known_runs, filter, timeout_sec)
  local deadline = os.time() + (timeout_sec or 20)
  local last_parsed = nil
  local target_run_id = nil
  while true do
    local logs = fetch_test_logs(pid, sess, 1)
    local parsed = StudioTestLog.parse_logs(logs)
    last_parsed = parsed
    local rec = target_run_id and parsed.runs[target_run_id] or StudioTestLog.latest_run(parsed, filter, known_runs)
    if rec then
      target_run_id = rec.run
      if rec.complete then
        return StudioTestLog.evaluate_run(parsed, rec.run), parsed
      end
    end
    if os.time() >= deadline then
      if target_run_id then
        return StudioTestLog.evaluate_run(last_parsed, target_run_id), last_parsed
      end
      return {
        ok = false,
        complete = false,
        verdict = 'INCOMPLETE',
        reason = 'NO_TEST_LOG_RECEIVED',
        run = '-',
        children = {},
      }, last_parsed
    end
  end
end

local function format_eval(label, eval)
  local line = string.format(
    '[studio-test] %s run=%s realm=%s kind=%s verdict=%s cases=%s/%s cleanup=%s restore=%s reason=%s',
    tostring(label), tostring(eval.run), tostring(eval.realm or '-'), tostring(eval.kind or '-'),
    tostring(eval.verdict), tostring(eval.cases_passed or 0), tostring(eval.cases_total or 0),
    tostring(eval.cleanup or '-'), tostring(eval.restore or '-'), tostring(eval.reason or '-')
  )
  print(line)
  for _, child in ipairs(eval.children or {}) do
    print(string.format(
      '  [child] run=%s parent=%s realm=%s status=%s cases=%s/%s cleanup=%s restore=%s',
      tostring(child.run), tostring(child.parent), tostring(child.realm),
      tostring(child.status), tostring(child.cases_passed or 0), tostring(child.cases_total or 0),
      tostring(child.cleanup or '-'), tostring(child.restore or '-')
    ))
  end
end

local function run_framework_self_test(pid, sess, realm, timeout_sec)
  local known = snapshot_known_runs(pid, sess)
  local platform = realm == 'SERVER' and 'server' or 'client'
  submit_lua(pid, platform, "local FT = require('common.test.framework_test'); FT.RunForTest()\n")
  local eval = wait_studio_test_run(pid, sess, known, { kind = 'UNIT', realm = realm, root_only = true }, timeout_sec)
  format_eval('framework:' .. platform, eval)
  return eval.ok
end

local function cmd_studio_test(instance, mode, arg_list)
  if not mode or mode == '' then
    die('用法: studio-test <framework|framework-server|framework-client|server-int|client-int|e2e|e2e-start|e2e-stop|e2e-diag> [suite] [--timeout <sec>]')
  end
  local suite = nil
  local timeout_sec = 25
  local idx = 1
  while idx <= #arg_list do
    local tok = arg_list[idx]
    if tok == '--timeout' and arg_list[idx + 1] then
      timeout_sec = tonumber(arg_list[idx + 1]) or timeout_sec
      idx = idx + 2
    elseif not suite then
      suite = tok
      idx = idx + 1
    else
      idx = idx + 1
    end
  end

  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local sess = current_session(pid)
  local suite_literal = suite and string.format('%q', suite) or 'nil'

  if mode == 'framework-server' then
    if not run_framework_self_test(pid, sess, 'SERVER', timeout_sec) then os.exit(1) end
  elseif mode == 'framework-client' then
    if not run_framework_self_test(pid, sess, 'CLIENT', timeout_sec) then os.exit(1) end
  elseif mode == 'framework' then
    local ok_s = run_framework_self_test(pid, sess, 'SERVER', timeout_sec)
    local ok_c = run_framework_self_test(pid, sess, 'CLIENT', timeout_sec)
    if not (ok_s and ok_c) then os.exit(1) end
  elseif mode == 'server-int' then
    local known = snapshot_known_runs(pid, sess)
    local code = string.format(
      "game:GetService('Task'):Spawn(function()\n  local T = require('server.test.integration_test')\n  local p = game:GetService('Players'):GetPlayers()[1]\n  T.RunForTest(p, {}, %s)\nend)\n",
      suite_literal
    )
    submit_lua(pid, 'server', code)
    local eval = wait_studio_test_run(pid, sess, known, { kind = 'INTEGRATION', realm = 'SERVER', root_only = true }, timeout_sec)
    format_eval('server-int', eval)
    if not eval.ok then os.exit(1) end
  elseif mode == 'client-int' then
    local known = snapshot_known_runs(pid, sess)
    local code = string.format(
      "game:GetService('Task'):Spawn(function()\n  local T = require('client.test.integration_test')\n  T.RunForTest({}, %s)\nend)\n",
      suite_literal
    )
    submit_lua(pid, 'client', code)
    local eval = wait_studio_test_run(pid, sess, known, { kind = 'INTEGRATION', realm = 'CLIENT', root_only = true }, timeout_sec)
    format_eval('client-int', eval)
    if not eval.ok then os.exit(1) end
  elseif mode == 'e2e-start' then
    local tag = 'STUDIO_E2E_START_' .. tostring(os.time() % 100000)
    local code = string.format(
      "local C = require('client.test.e2e_client')\nlocal r = C.StartForTest()\nprint('[%s] started=' .. tostring(r.started) .. ' reused=' .. tostring(r.reused) .. ' epoch=' .. tostring(r.epoch) .. ' listeners=' .. tostring(r.listener_count))\n",
      tag
    )
    print(exec_and_grep(pid, 'client', code, tag, 4))
  elseif mode == 'e2e-stop' then
    local tag = 'STUDIO_E2E_STOP_' .. tostring(os.time() % 100000)
    local code = string.format(
      "local C = require('client.test.e2e_client')\nlocal r = C.StopForTest()\nprint('[%s] stopped=' .. tostring(r.stopped) .. ' has_conn=' .. tostring(r.has_connection) .. ' epoch=' .. tostring(r.epoch))\n",
      tag
    )
    print(exec_and_grep(pid, 'client', code, tag, 4))
  elseif mode == 'e2e-diag' then
    local tag = 'STUDIO_E2E_DIAG_' .. tostring(os.time() % 100000)
    local code = string.format(
      "local C = require('client.test.e2e_client')\nlocal d = C.GetDiagnosticsForTest()\nprint('[%s] started=' .. tostring(d.started) .. ' conn=' .. tostring(d.has_connection) .. ' epoch=' .. tostring(d.epoch) .. ' listeners=' .. tostring(d.listener_count) .. ' errs=' .. tostring(d.error_count))\n",
      tag
    )
    print(exec_and_grep(pid, 'client', code, tag, 4))
  elseif mode == 'e2e' then
    -- 先确保客户端 E2E 监听已启动（重复 Start 幂等，不叠加连接）。
    local start_tag = 'STUDIO_E2E_READY_' .. tostring(os.time() % 100000)
    local start_code = string.format(
      "local C = require('client.test.e2e_client')\nlocal r = C.StartForTest()\nprint('[%s] started=' .. tostring(r.started) .. ' listeners=' .. tostring(r.listener_count))\n",
      start_tag
    )
    print(exec_and_grep(pid, 'client', start_code, start_tag, 4))
    local known = snapshot_known_runs(pid, sess)
    local code = string.format(
      "game:GetService('Task'):Spawn(function()\n  local E = require('server.test.e2e_test')\n  local p = game:GetService('Players'):GetPlayers()[1]\n  E.RunForTest(p, {}, %s)\nend)\n",
      suite_literal
    )
    submit_lua(pid, 'server', code)
    local eval = wait_studio_test_run(pid, sess, known, { kind = 'E2E', realm = 'SERVER', root_only = true }, timeout_sec)
    format_eval('e2e', eval)
    if not eval.ok then os.exit(1) end
  else
    die('未知 studio-test 模式: ' .. tostring(mode))
  end
end

local function main(argv)
  local instance, i = nil, 1
  while i <= #argv do
    if argv[i] == '--instance' and argv[i + 1] then
      instance = argv[i + 1]
      i = i + 2
    else
      break
    end
  end
  local sub = argv[i]
  if not sub or sub == '-h' or sub == '--help' then
    print('用法: lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua [--instance PID] <resolve|state|inv|walk|ui-probe|ui-click|exec|errors|shot|studio-test> [args]')
    return
  end
  if sub == 'resolve' then
    cmd_resolve(instance)
  elseif sub == 'state' then
    cmd_state(instance)
  elseif sub == 'inv' then
    cmd_inv(instance)
  elseif sub == 'walk' then
    cmd_walk(instance, argv[i + 1], argv[i + 2], argv[i + 3], argv[i + 4])
  elseif sub == 'ui-probe' then
    local ov = false
    for j = i + 1, #argv do if argv[j] == '--check-overlap' then ov = true end end
    cmd_ui_probe(instance, ov)
  elseif sub == 'ui-click' then
    cmd_ui_click(instance, argv[i + 1])
  elseif sub == 'exec' then
    cmd_exec(instance, argv[i + 1], argv[i + 2], argv[i + 3])
  elseif sub == 'errors' then
    cmd_errors(instance, argv[i + 1])
  elseif sub == 'shot' then
    local vf = false
    for j = i + 2, #argv do if argv[j] == '--verify-fresh' then vf = true end end
    cmd_shot(instance, argv[i + 1], vf)
  elseif sub == 'studio-test' then
    local rest = {}
    for j = i + 2, #argv do rest[#rest + 1] = argv[j] end
    cmd_studio_test(instance, argv[i + 1], rest)
  else
    die('未知子命令: ' .. tostring(sub))
  end
end

main(arg or {})
