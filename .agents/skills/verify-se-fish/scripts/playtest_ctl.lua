-- 试玩控制与取证辅助 CLI（开发区工具，不进三端出货集）。
-- 沉淀真机实测标定的高频操作：实例发现、双端状态快照、EUI→物理像素零误差转换、
-- HUD 顶级控件重叠扫描、节点精准触控点击与防旧帧截图校验。
--
-- 用法：
--   lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua [--instance <pid>] <subcommand> [args...]
--
-- 子命令：
--   resolve                       自动探测已连接的编辑器实例与当前试玩会话
--   state                         输出服务端玩家生命/饱食/坐标/金币/道具栏与活跃鱼快照
--   ui-probe [--check-overlap]    列出当前可见顶级 HUD 节点、物理像素坐标及 AABB 重叠检查
--   ui-click <node_name>          按实时 EUI→物理像素公式定位节点中心并发送真实 input touch
--   shot <out.png> [--verify-fresh]  调用 tools/screenshot.lua 抓图，并报告是否新鲜帧

package.path = './?.lua;./?/init.lua;' .. package.path

local Seam = require('tools.seam')

local function die(msg, code)
  io.stderr:write('[playtest_ctl] ' .. tostring(msg) .. '\n')
  os.exit(code or 1)
end

local function quote_arg(s)
  return '"' .. tostring(s):gsub('"', '\\"') .. '"'
end

local function run_cmd(cmd)
  local p = io.popen(cmd .. ' 2>&1', 'r')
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
  if pid then return pid end
  local list_out = run_ecli(nil, 'instances --json')
  pid = list_out:match('"pid"%s*:%s*(%d+)')
  return pid
end

local function sleep_ms(ms)
  if package.config:sub(1, 1) == '\\' then
    os.execute(string.format('powershell -NoProfile -Command "Start-Sleep -Milliseconds %d"', math.max(50, ms)))
  else
    os.execute(string.format('sleep %.3f', math.max(0.05, ms / 1000)))
  end
end

local function exec_and_grep(instance, platform, lua_code, marker, wait_ms)
  local out, code = run_ecli(instance, string.format('exec -p %s %s --json', platform, quote_arg(lua_code)))
  if code ~= 0 then die('exec 提交失败: ' .. out, code) end
  sleep_ms(wait_ms or 450)
  local logs = run_ecli(instance, string.format('logs -n 30 -g %s', quote_arg(marker)))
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
local RT = require('server.server_runtime').current()
local PDH = require('server.host.player_data_host')
local p = game:GetService('Players'):GetPlayers()[1]
if not p then print('[%s] no_player'); return end
local pd = PDH:get_data_inst(p)
local pos = p.Character and p.Character.Position
local fishes = {}
for id, f in pairs(RT.runtime_env.fish_host.Fish) do
  fishes[#fishes+1] = tostring(id)..':'..tostring(f.fish_id)..'('..tostring(f.State)..')'
end
print(string.format('[%s] uid=%%s life=%%s hp=%%s pos=%%.1f,%%.1f,%%.1f gold=%%s zone=%%s fishes=%%s',
  tostring(p.UserId), tostring(RT.life:life_status(p)), tostring(RT.life:snapshot_health(p)),
  pos and pos.X or 0, pos and pos.Y or 0, pos and pos.Z or 0,
  tostring(pd and pd.data and pd.data.gold), tostring(pd and pd.data and pd.data.zone),
  table.concat(fishes, ',')))
]], tag, tag)
  print(exec_and_grep(pid, 'server', code, tag, 450))
end

local function cmd_ui_probe(instance, check_overlap)
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local tag = 'PCTL_UI_' .. tostring(os.time() % 100000)
  local code = string.format([[
local UI = require('client.game_ui')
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
  for i = 1, #boxes do
    for j = i + 1, #boxes do
      local a, b = boxes[i], boxes[j]
      if a.w < w_eui * 0.9 and b.w < w_eui * 0.9 then
        local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
        local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
        if ox > 1 and oy > 1 then
          overlaps[#overlaps+1] = a.name .. '<->' .. b.name .. string.format('(%%.0fx%%.0f)', ox, oy)
        end
      end
    end
  end
  print('[%s_OVLP] ' .. (#overlaps == 0 and 'NONE' or table.concat(overlaps, ', ')))
end
]], tag, tag, check_overlap and 'true' or 'false', tag)
  print(exec_and_grep(pid, 'client', code, tag, 500))
end

local function cmd_ui_click(instance, node_name)
  if not node_name or node_name == '' then die('用法: ui-click <node_name>') end
  local pid = resolve_instance(instance)
  if not pid then die('未找到已运行的编辑器实例') end
  local tag = 'PCTL_CLK_' .. tostring(os.time() % 100000)
  local code = string.format([[
local UI = require('client.game_ui')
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
  local nm = tostring(node.Name or '')
  local px = ox + (node.Position and node.Position.X or 0)
  local py = oy + (node.Position and node.Position.Y or 0)
  local sw = node.Size and node.Size.X or 0
  local sh = node.Size and node.Size.Y or 0
  if nm == %q and node.Visible ~= false then return px, py end
  local blx, bly = px - sw / 2, py - sh / 2
  for _, c in ipairs(node:GetChildren()) do
    local fx, fy = find_abs(c, blx, bly)
    if fx then return fx, fy end
  end
end
local cx, cy = root and find_abs(root, root.Size.X / 2, root.Size.Y / 2)
if not cx then
  print('[%s] NOT_FOUND ' .. %q)
else
  local tx = math.floor(cx * (w_px / w_eui) + 0.5)
  local ty = math.floor((h_eui - cy) * (h_px / h_eui) + 0.5)
  print(string.format('[%s] FOUND %%s px=%%d,%%d', %q, tx, ty))
end
]], node_name, tag, node_name, tag, node_name)
  local logs = exec_and_grep(pid, 'client', code, tag, 500)
  local tx, ty = logs:match('px=(%d+),(%d+)')
  if not tx then
    die('未找到可见 EUI 节点: ' .. node_name .. '\n' .. logs)
  end
  local touch_out, code_t = run_ecli(pid, string.format('input touch %s %s --json', tx, ty))
  print(string.format('[playtest_ctl] clicked %s at (%s, %s)', node_name, tx, ty))
  print(touch_out)
  if code_t ~= 0 then os.exit(code_t) end
end

local function cmd_shot(instance, out_path, verify_fresh)
  if not out_path or out_path == '' then die('用法: shot <out.png> [--verify-fresh]') end
  local extra = verify_fresh and ' --verify-fresh' or ''
  local inst = instance and (' --instance ' .. tostring(instance)) or ''
  local out, code = run_cmd('lua tools/cli.lua screenshot ' .. quote_arg(out_path) .. inst .. extra)
  print(out)
  if code ~= 0 then os.exit(code) end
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
    print('用法: lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua [--instance PID] <resolve|state|ui-probe|ui-click|shot> [args]')
    return
  end
  if sub == 'resolve' then
    cmd_resolve(instance)
  elseif sub == 'state' then
    cmd_state(instance)
  elseif sub == 'ui-probe' then
    local ov = false
    for j = i + 1, #argv do if argv[j] == '--check-overlap' then ov = true end end
    cmd_ui_probe(instance, ov)
  elseif sub == 'ui-click' then
    cmd_ui_click(instance, argv[i + 1])
  elseif sub == 'shot' then
    local vf = false
    for j = i + 2, #argv do if argv[j] == '--verify-fresh' then vf = true end end
    cmd_shot(instance, argv[i + 1], vf)
  else
    die('未知子命令: ' .. tostring(sub))
  end
end

main(arg or {})
