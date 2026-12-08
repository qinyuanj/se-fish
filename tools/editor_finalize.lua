-- 编辑器收尾：镜像落盘后执行 code validate --strict --json → （与编辑器有差异时）推送新增/修改文件
-- 与批量删除地图上多余的三端文件 → code diff 复核。validate 的判据是结构化 JSON
-- （ok / data.valid / issues / warnings），不认文本。
-- 新增/修改文件（only-local / differs）走 `code push`（不带 --delete）；
-- 三端（client/common/server）里地图有、宿主没有的文件（本地已删的代码）走编辑时 API
-- `CodeProjService:ApplyChanges` 整批原子删除并 `editor:SaveMap()` 落盘，既避开
-- `code push --delete` 逐条 `script_delete` ~5s RPC 超时，也精准只删三端内文件、不碰三端外
-- （temp/ 等编辑器生成物）。push/删除后仍不一致才报告尚未同步。
--
-- 本模块依赖正在运行的编辑器与宿主侧的 editor-cli.exe（位置由接缝层 tools.seam 解析，顺序见
-- tools/seam 的 editor_cli）。editor-cli 找不到、编辑器没装、宿主未绑定或地图未打开时打印跳过并
-- 带上短原因，磁盘镜像仍算完成，但不宣称编辑器内代码已同步（调用方据此输出 editor_verified 标记）。
-- 宿主必须有自己的 eggy.json，避免 CLI 向上下层目录寻找绑定而读到别的工程。
--
-- 子进程一律走 seam.spawn / seam.capture（argv 形式，不拼整条命令串，也不再有 wslpath）；
-- 需要读输出时用 capture，它内部把 stdout/stderr 重定向到临时文件再读回。
--
-- 纯解析与脚本构造部分单独导出，可脱离编辑器测。
local dkjson = require("dkjson")
local seam = require("tools.seam")
local plan = require("tools.deploy_plan")

local M = {}

M.DELETE_BATCH_SIZE = 100
M.DELETE_TIMEOUT_SEC = 120

local temp_script_counter = 0

-- 跑一条 code 子命令：argv 形式，--workspace 传 Windows 正斜杠路径（ws 由 eggy_workspace 给出）。
-- 必须给 --workspace：不给就按进程 cwd 找绑定，而 cwd 是仓库根。
-- 输出由 seam.capture 落临时文件再读回（接缝只认 argv，不拼命令串）。
local function editor_cli(exe, ws, args)
  local argv = { exe }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  argv[#argv + 1] = "--workspace"
  argv[#argv + 1] = ws
  return seam.capture({ argv = argv })
end

-- `code validate --strict --json` 的结构化判据（#189）：ok=true、data.valid=true、
-- data.issues 与 warnings 均为空。返回 true 或 nil, 可读原因。
-- dkjson 解出的 JSON 空数组是「没有数组部分的 table」，JSON null 是 dkjson.null 哨兵。
local function empty_list(value)
  if value == nil or value == dkjson.null then return true end
  return type(value) == "table" and #value == 0
end

function M.validate_verdict(out)
  local body = out and out:match("%b{}")
  if not body then return nil, "输出里没有 JSON 对象" end
  local parsed, _, json_err = dkjson.decode(body, 1, nil)
  if type(parsed) ~= "table" then
    return nil, "JSON 解析失败: " .. tostring(json_err)
  end
  if parsed.ok ~= true then return nil, "ok 不是 true" end
  local data = parsed.data
  if type(data) ~= "table" then return nil, "缺 data 对象" end
  if data.valid ~= true then return nil, "data.valid 不是 true" end
  if not empty_list(data.issues) then
    return nil, "data.issues 非空: " .. dkjson.encode(data.issues)
  end
  local meta = parsed.meta
  if not empty_list(type(meta) == "table" and meta.warnings or nil) then
    return nil, "meta.warnings 非空: " .. dkjson.encode(meta.warnings)
  end
  if not empty_list(data.warnings) then
    return nil, "data.warnings 非空: " .. dkjson.encode(data.warnings)
  end
  return true
end

-- 解析 `code diff` 文本里的 changelist 行：
-- changelist: only-local=N differs=N only-on-map=N unchanged=N
function M.parse_changelist(out)
  local line = out:match("changelist:[^\r\n]*")
  if not line then return nil end
  local cl = {}
  for k, v in line:gmatch("([%w%-]+)=(%d+)") do cl[k] = tonumber(v) end
  return cl
end

-- 解析 `code diff` 文本里逐行列出的地图独有文件（`  only-on-map  <路径>`）。
-- 清单条数与 changelist 计数对不上时返回 nil, 原因：分不清删除候选就不继续同步。
function M.map_only(out, cl)
  local paths = {}
  for line in out:gmatch("[^\r\n]+") do
    local path = line:match("^%s*only%-on%-map%s+(.-)%s*$")
    if path then paths[#paths + 1] = path end
  end
  local expected = cl["only-on-map"] or 0
  if #paths ~= expected then
    return nil, "code diff 的 only-on-map 计数 " .. expected .. " 与逐行清单 " .. #paths
      .. " 条对不上，分不清删除候选，未推送:\n" .. out
  end
  return paths
end

-- 按部署白名单把地图独有文件分成三端内（本仓库拥有，可删）与三端外（编辑器生成物，保留）。
function M.split_map_only(paths)
  local owned, foreign = {}, {}
  for _, path in ipairs(paths) do
    local realm = path:match("^([^/]+)/")
    local mine = false
    for _, r in ipairs(plan.REALMS) do
      if realm == r then mine = true end
    end
    if mine then owned[#owned + 1] = path else foreign[#foreign + 1] = path end
  end
  return owned, foreign
end

-- 落后编辑器的文件数：本地独有 + 两侧不同 + 三端内的地图独有（本地已删、待从地图删）。
function M.behind_count(cl, owned_map_only)
  return (cl["only-local"] or 0) + (cl["differs"] or 0) + (owned_map_only or 0)
end

-- 读一次 diff 输出：changelist 与三端内外的地图独有清单；任何一步读不出都返回 nil, 原因。
local function read_diff(out)
  local cl = M.parse_changelist(out)
  if not cl then return nil, "读不到 changelist" end
  local paths, err = M.map_only(out, cl)
  if not paths then return nil, err end
  local owned, foreign = M.split_map_only(paths)
  return { cl = cl, owned = owned, foreign = foreign }
end

-- 解析宿主 eggy.json 里的工程绑定：projectID（必填，防多实例误删）与 projectName（可选，定位实例）。
function M.parse_binding(text)
  if type(text) ~= "string" or text == "" then
    return nil, "eggy.json 内容为空"
  end
  local parsed, _, err = dkjson.decode(text, 1, nil)
  if type(parsed) ~= "table" then
    return nil, "eggy.json JSON 解析失败: " .. tostring(err)
  end
  local map_id = parsed.projectID
  if type(map_id) ~= "string" or map_id == "" then
    return nil, "eggy.json 缺少有效的 projectID"
  end
  local name = parsed.projectName
  if type(name) ~= "string" or name == "" then name = nil end
  return { project_id = map_id, project_name = name }
end

-- 构造单批原子删除的编辑器 Lua 脚本：核对 MapId、拉取最新 ManifestHash、只删当前仍存在的目标路径，
-- 整批提交 CodeProjService:ApplyChanges。SaveMap 在全部批次完成后单独执行，避免叠加超时。
function M.build_delete_script(map_id, paths, idempotency_key)
  local quoted = {}
  for i, path in ipairs(paths) do
    quoted[i] = string.format("%q", path)
  end
  local lines = {
    'local svc = editor:GetService("CodeProjService")',
    'if not svc then error("CodeProjService unavailable") end',
    'local info = svc:InitProject()',
    string.format('local expected = %q', map_id),
    'if not info or info.MapId ~= expected then',
    '  error("mapId mismatch: expected " .. expected .. ", got " .. tostring(info and info.MapId))',
    'end',
    'local pulled = svc:Pull(info.MapId, nil, false)',
    'local present = {}',
    'for _, m in ipairs((pulled and pulled.Modules) or {}) do',
    '  if m and m.Name then present[m.Name] = true end',
    'end',
    'local targets = { ' .. table.concat(quoted, ", ") .. ' }',
    'local changes = {}',
    'for _, name in ipairs(targets) do',
    '  if present[name] then changes[#changes + 1] = { Op = "delete", Name = name } end',
    'end',
    'if #changes == 0 then return { deleted = 0 } end',
    string.format('local hash = svc:ApplyChanges(info.MapId, changes, pulled.ManifestHash, %q, true)',
      idempotency_key),
    'return { deleted = #changes, hash = hash }',
  }
  return table.concat(lines, "\n") .. "\n"
end

-- 构造校验 MapId 后保存地图的脚本：把 ApplyChanges 后的内存脚本持久化到本地地图包。
function M.build_save_script(map_id)
  local lines = {
    'local svc = editor:GetService("CodeProjService")',
    'if svc then',
    '  local info = svc:InitProject()',
    string.format('  local expected = %q', map_id),
    '  if not info or info.MapId ~= expected then',
    '    error("mapId mismatch: expected " .. expected .. ", got " .. tostring(info and info.MapId))',
    '  end',
    'end',
    'return { saved = editor:SaveMap() }',
  }
  return table.concat(lines, "\n") .. "\n"
end

-- 是否属于编辑器 MCP exec 的时间预算告警（如 "MCP exec exceeded 5s budget"）：
-- 此时编辑器主线程内的 ApplyChanges 通常仍在/已完成执行，交由后续 code diff 复核作最终裁决。
function M.is_exec_budget_warning(err)
  if type(err) ~= "string" then return false end
  return err:find("exceeded %d+s budget") ~= nil or err:find("Timeout waiting for response", 1, true) ~= nil
end

-- 解析 `editor-cli exec --json` 的结构化返回；非 0 退出或 success ~= true 一律视为失败。
function M.parse_exec_result(code, out)
  local body = out and out:match("%b{}")
  local parsed = body and dkjson.decode(body, 1, nil) or nil
  if code ~= 0 then
    local detail = type(parsed) == "table" and (parsed.error or parsed.message)
    if type(detail) == "table" then detail = dkjson.encode(detail) end
    return nil, "editor-cli exec 失败（退出码 " .. tostring(code) .. "）: "
      .. tostring(detail or out or "")
  end
  if type(parsed) ~= "table" then
    return nil, "editor-cli exec 未返回合法 JSON:\n" .. tostring(out or "")
  end
  if parsed.success ~= true then
    local detail = parsed.error or parsed.message
    if type(detail) == "table" then detail = dkjson.encode(detail) end
    return nil, "editor-cli exec 返回失败: " .. tostring(detail or out or "")
  end
  return parsed
end

local function read_file_text(path)
  local f, err = io.open(path, "rb")
  if not f then return nil, err end
  local body = f:read("a") or ""
  f:close()
  return body
end

-- 通过临时 Lua 文件执行一段编辑器脚本，避免命令行长度超限，执行后立即清理临时文件。
local function run_editor_script(exe, binding, script_body, timeout_sec)
  if seam.ensure_dir then seam.ensure_dir("tmp") end
  temp_script_counter = temp_script_counter + 1
  local script_path = string.format("tmp/editor-finalize-%d-%04d.lua", os.time(), temp_script_counter)
  local f, ferr = io.open(script_path, "wb")
  if not f then
    return nil, "无法创建临时脚本 " .. script_path .. ": " .. tostring(ferr)
  end
  f:write(script_body)
  f:close()

  local argv = { exe }
  if binding.project_name then
    argv[#argv + 1] = "--editor-instance"
    argv[#argv + 1] = binding.project_name
  end
  argv[#argv + 1] = "exec"
  argv[#argv + 1] = "--platform"
  argv[#argv + 1] = "editor"
  argv[#argv + 1] = "--expect-edit-mode"
  argv[#argv + 1] = "--timeout"
  argv[#argv + 1] = tostring(timeout_sec or M.DELETE_TIMEOUT_SEC)
  argv[#argv + 1] = "--json"
  argv[#argv + 1] = "--file"
  argv[#argv + 1] = script_path

  local ok, code, out = pcall(seam.capture, { argv = argv })
  os.remove(script_path)
  if not ok then
    return nil, "编辑器脚本调用异常: " .. tostring(code)
  end
  return M.parse_exec_result(code, out)
end

-- 按批调用 CodeProjService:ApplyChanges 原子删除三端内地图独有文件，不碰三端外生成物；
-- 全部批次完成后统一调一次 SaveMap 持久化。若单批仅触发 MCP exec 时间预算告警，记录提示并交由
-- 随后的 code diff 复核裁决，不提前误报失败。
local function delete_owned_scripts(exe, ws, owned)
  local raw, rerr = read_file_text(ws .. "/eggy.json")
  if not raw then
    return nil, "读取宿主 eggy.json 失败（无法核对地图 ID）: " .. tostring(rerr)
  end
  local binding, berr = M.parse_binding(raw)
  if not binding then
    return nil, "宿主 eggy.json 无效: " .. tostring(berr)
  end

  local batch_size = M.DELETE_BATCH_SIZE
  local batch_index = 0
  for i = 1, #owned, batch_size do
    batch_index = batch_index + 1
    local slice = {}
    for j = i, math.min(i + batch_size - 1, #owned) do
      slice[#slice + 1] = owned[j]
    end
    local key = string.format("deploy-del-%d-%d-%d", os.time(), temp_script_counter + 1, batch_index)
    local res, err = run_editor_script(exe, binding, M.build_delete_script(binding.project_id, slice, key))
    if not res then
      if M.is_exec_budget_warning(err) then
        print("提示: 批量删除第 " .. batch_index .. " 批超过单次 exec 时间预算，待 code diff 复核结果")
      else
        return nil, "批量删除地图上多余的三端脚本失败（第 " .. batch_index .. " 批，"
          .. #slice .. " 个文件）:\n" .. tostring(err)
      end
    end
  end

  local save_res, save_err = run_editor_script(exe, binding, M.build_save_script(binding.project_id), 30)
  if not save_res then
    print("注意: 批量删除后自动保存地图未确认（" .. tostring(save_err) .. "），请留意编辑器保存状态")
  end
  return true
end

-- 跳过收尾：打印中文提示，返回 true + 短原因；deploy 据此输出 editor_verified=false reason=<短原因>。
local function skipped(reason, message)
  print(message)
  return true, reason
end

-- 返回 true 表示收尾完成（编辑器内代码已校验）；跳过时返回 true, <短原因>（editor-cli 找不到、
-- 编辑器没装、宿主没绑定或地图没开，只保证磁盘已最新）。失败返回 nil, 原因。
function M.run(ws)
  ws = seam.normalize(ws)
  local exe, err = seam.editor_cli()
  if not exe then
    return skipped("missing-editor-cli", "编辑器收尾跳过: 找不到 editor-cli.exe（" .. tostring(err) .. "）")
  end
  if not seam.exists(exe) then
    return skipped("missing-editor-cli", "编辑器收尾跳过: 未找到 editor-cli.exe（" .. exe .. "）")
  end
  if not seam.exists(ws .. "/eggy.json") then
    return skipped("missing-eggy-json",
      "编辑器收尾跳过: 宿主目录没有 eggy.json（" .. ws .. " 不是编辑器绑定的 Lua 工程）")
  end

  local code, out = editor_cli(exe, ws, { "code", "validate", "--strict", "--json" })
  local verdict, why = M.validate_verdict(out)
  if not verdict then
    return nil, "code validate --strict 未通过（退出码 " .. tostring(code) .. "）："
      .. tostring(why) .. "\n" .. out
  end
  print("validate: OK")

  code, out = editor_cli(exe, ws, { "code", "diff" })
  if not M.parse_changelist(out) then
    return skipped("map-not-open", "编辑器未打开该地图（diff 给不出 changelist），未校验编辑器内代码"
      .. "（磁盘已是最新）")
  end
  if out:find("channel=offline", 1, true) then
    return skipped("map-offline", "编辑器没开该地图（diff 走的是离线地图目录），未校验编辑器内代码"
      .. "（磁盘已是最新）")
  end
  local d, derr = read_diff(out)
  if not d then return nil, derr end

  local to_push = M.behind_count(d.cl)
  local to_delete = #d.owned
  if to_push + to_delete > 0 then
    if to_push > 0 then
      local pcode, pout = editor_cli(exe, ws, { "code", "push" })
      if pcode ~= 0 then
        return nil, "code push 失败（退出码 " .. tostring(pcode) .. "）:\n" .. pout
      end
    end
    if to_delete > 0 then
      local del_ok, del_err = delete_owned_scripts(exe, ws, d.owned)
      if not del_ok then
        return nil, del_err
      end
    end
    print("push: 已推送 " .. to_push .. " 个本地新增或不同文件，批量删除地图上 "
      .. to_delete .. " 个本地已删的三端文件")

    local dcode, dout = editor_cli(exe, ws, { "code", "diff" })
    if dcode ~= 0 then
      return nil, "code push 后 code diff 复核失败（退出码 " .. tostring(dcode) .. "）:\n" .. dout
    end
    if dout:find("channel=offline", 1, true) then
      return nil, "code push 后 code diff 走离线地图目录，无法确认编辑器内代码:\n" .. dout
    end
    local after, aerr = read_diff(dout)
    if not after then
      return nil, "code push 后" .. aerr .. "，无法确认编辑器内代码（退出码 "
        .. tostring(dcode) .. "）:\n" .. dout
    end
    local left = M.behind_count(after.cl, #after.owned)
    if left > 0 then
      return nil, "code push 后编辑器内仍有 " .. left .. " 个未同步文件"
        .. (#after.owned > 0 and ("（地图仍有本地已删的: " .. table.concat(after.owned, ", ") .. "）") or "")
        .. ":\n" .. dout
    end
    d = after
  end

  print("编辑器: 已同步（unchanged=" .. (d.cl["unchanged"] or 0) .. "）")
  if #d.foreign > 0 then
    print("注意: 地图侧多出 " .. #d.foreign .. " 个三端外的文件（编辑器生成物等），deploy 保留。")
  end
  return true
end

return M
