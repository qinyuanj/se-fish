-- 双端鱼体放下 / 位移 / 攻击采样探针模板（纯 Lua 5.4，零外部 require / 零文件 I/O，符合 ADR-0035 exec 沙盒约束）。
-- 全文使用单引号，避免被外层双引号参数或跨壳转义破坏；不纳入 busted 自动测试车道。
--
-- 覆盖采样维度：
--   1. 服务端 / 客户端 body（FishCarrier*）与 receiver（FishHitReceiver*）坐标、Parent、Visible、
--      BodyType、Liftable、GravityEnabled、PhysicsActive、ModelColor1；
--   2. 鱼体高度轨迹（y_first / y_min / y_max / y_last / max_step_dy / 相对玩家高度差）；
--   3. 受击体 receiver.Controller 血量（Health / MaxHealth）及与 body 的坐标偏差（兼容 replace_body 换体后 UnitId 变化）；
--   4. 客户端 UI 节点 BtnAttack（可见性、可触控、按钮文案）与 DamageFloat（出现次数、文案、坐标、透明度）。
--
-- 复跑方式（试玩态）：
--   可选先覆写参数（同端执行一次即可，不写则用默认 CONFIG）：
--     editor-cli exec --platform server "_G.FISH_DROP_PROBE_CONFIG={duration_sec=10,interval_sec=0.2,unit_id=nil}" --json
--   服务端启动采样：
--     editor-cli exec --platform server --file tests/probes/fish_drop_dual_probe.lua --json
--   客户端启动采样：
--     editor-cli exec --platform client --file tests/probes/fish_drop_dual_probe.lua --json
--   日志收集（有界轮询直到出现 SUMMARY 与 END）：
--     editor-cli log grep "PROBE_FISH_DROP:" --play-session <play_session> --max-matches 200

local DEFAULT_CONFIG = {
  prefix = 'PROBE_FISH_DROP:',
  duration_sec = 8.0,            -- 采样总时长（秒）
  interval_sec = 0.25,           -- 两次采样最小间隔（秒）
  max_samples = 40,              -- 最大采样帧数上限
  body_prefix = 'FishCarrier',
  receiver_prefix = 'FishHitReceiver',
  unit_id = nil,                 -- 可选：只追踪指定 body UnitId（数字或字符串）
  player_name = nil,             -- 可选：服务端优先参照的玩家名
  sample_player = true,          -- 是否同时采样玩家坐标，方便对照鱼体相对高度
  sample_ui = true,              -- 客户端是否采样 BtnAttack / DamageFloat UI 状态
  nearest_receiver_max_dist = 4.0, -- replace_body 换体后旧名 receiver 的最近邻配对上限（米）
  max_world_nodes = 4000,        -- 遍历 World 后代时的节点访问上限，防大场景卡顿
  max_ui_nodes = 1500,           -- 遍历 UI 树时的节点访问上限
}

local function merge_config(base, override)
  local cfg = {}
  for k, v in pairs(base) do cfg[k] = v end
  if type(override) == 'table' then
    for k, v in pairs(override) do cfg[k] = v end
  end
  return cfg
end

local CONFIG = merge_config(DEFAULT_CONFIG, rawget(_G, 'FISH_DROP_PROBE_CONFIG'))

local function emit(...)
  local parts = { CONFIG.prefix }
  local count = select('#', ...)
  for i = 1, count do
    parts[#parts + 1] = tostring(select(i, ...))
  end
  print(table.concat(parts, ' '))
end

local host_game = rawget(_G, 'game')
if host_game == nil then
  emit('ABORT', 'reason=no_engine_game_global')
  emit('SUMMARY', 'side=none', 'carriers=0', 'samples=0', 'elapsed=0.00', 'reason=no_engine_game_global')
  emit('END', 'side=none', 'reason=no_engine_game_global', 'samples=0', 'elapsed=0.00')
  return
end

local function safe_service(name)
  local ok, svc = pcall(function() return host_game:GetService(name) end)
  return ok and svc or nil
end

local function safe_get(obj, key)
  if obj == nil then return nil end
  local ok, val = pcall(function() return obj[key] end)
  return ok and val or nil
end

local function safe_call(obj, method_name, ...)
  if obj == nil then return false, nil end
  local fn = safe_get(obj, method_name)
  if type(fn) ~= 'function' then return false, nil end
  local args = { ... }
  local argc = select('#', ...)
  local ok, r1, r2 = pcall(function() return fn(obj, table.unpack(args, 1, argc)) end)
  if not ok then return false, nil end
  return true, r1, r2
end

local function read_vec3(v)
  if v == nil then return nil end
  local x = safe_get(v, 'x')
  local y = safe_get(v, 'y')
  local z = safe_get(v, 'z')
  if type(x) ~= 'number' then x = safe_get(v, 'X') end
  if type(y) ~= 'number' then y = safe_get(v, 'Y') end
  if type(z) ~= 'number' then z = safe_get(v, 'Z') end
  if type(x) == 'number' and type(y) == 'number' and type(z) == 'number' then
    return x, y, z
  end
  return nil
end

local function fmt_vec3(v)
  local x, y, z = read_vec3(v)
  if x == nil then return 'nil' end
  return string.format('(%.2f,%.2f,%.2f)', x, y, z)
end

local function fmt_vec2(v)
  if v == nil then return 'nil' end
  local x = safe_get(v, 'x') or safe_get(v, 'X')
  local y = safe_get(v, 'y') or safe_get(v, 'Y')
  if type(x) == 'number' and type(y) == 'number' then
    return string.format('(%.1f,%.1f)', x, y)
  end
  return tostring(v)
end

local function fmt_color(c)
  if c == nil then return 'nil' end
  local r = safe_get(c, 'r') or safe_get(c, 'R')
  local g = safe_get(c, 'g') or safe_get(c, 'G')
  local b = safe_get(c, 'b') or safe_get(c, 'B')
  local a = safe_get(c, 'a') or safe_get(c, 'A')
  if type(r) == 'number' and type(g) == 'number' and type(b) == 'number' then
    if type(a) == 'number' then
      return string.format('rgba(%.2f,%.2f,%.2f,%.2f)', r, g, b, a)
    end
    return string.format('rgb(%.2f,%.2f,%.2f)', r, g, b)
  end
  return tostring(c)
end

local function fmt_num(n)
  if type(n) ~= 'number' then return 'nil' end
  return string.format('%.2f', n)
end

local function read_unit_pos(unit)
  local ok, pos = safe_call(unit, 'GetPosition')
  if ok and pos ~= nil then return pos end
  return safe_get(unit, 'Position')
end

-- 客户端 2D UI 节点不在 World 下（PlayerGui 无 GetDescendants），仅对 EUI 树逐层读 GetChildren。
local function get_ui_children(node)
  local ok, list = safe_call(node, 'GetChildren')
  if ok and type(list) == 'table' then return list end
  local direct = safe_get(node, 'Children')
  if type(direct) == 'table' then return direct end
  return {}
end

local function starts_with(str, prefix)
  if type(str) ~= 'string' or type(prefix) ~= 'string' or prefix == '' then return false end
  return str:sub(1, #prefix) == prefix
end

local function detect_side(run_service, players_service)
  local ok_s, is_server = safe_call(run_service, 'IsServer')
  if ok_s and is_server == true then return 'server' end
  local ok_c, is_client = safe_call(run_service, 'IsClient')
  if ok_c and is_client == true then return 'client' end
  if safe_get(players_service, 'LocalPlayer') ~= nil then return 'client' end
  return 'server'
end

local function read_player_ref(players_service, side)
  if not CONFIG.sample_player or players_service == nil then return nil end
  local player
  if side == 'client' then
    player = safe_get(players_service, 'LocalPlayer')
  else
    local ok, list = safe_call(players_service, 'GetPlayers')
    if ok and type(list) == 'table' then
      for _, p in ipairs(list) do
        if CONFIG.player_name == nil or tostring(safe_get(p, 'Name')) == tostring(CONFIG.player_name) then
          player = p
          break
        end
      end
      if player == nil then player = list[1] end
    end
  end
  if player == nil then return nil end
  local char = safe_get(player, 'Character')
  local pos = read_unit_pos(char)
  local px, py, pz = read_vec3(pos)
  local ctrl = safe_get(char, 'Controller')
  return {
    name = tostring(safe_get(player, 'Name') or 'player'),
    pos = pos,
    x = px,
    y = py,
    z = pz,
    hp = safe_get(ctrl, 'Health'),
    max_hp = safe_get(ctrl, 'MaxHealth'),
  }
end

-- ADR-0035：试玩服务端禁用 World:GetChildren()，世界节点一律经 World:GetDescendants() 枚举。
local function scan_world_carriers(world)
  local bodies = {}
  local receivers = {}
  local receiver_by_body_id = {}
  if world == nil then return bodies, receivers, receiver_by_body_id end

  local ok, descendants = safe_call(world, 'GetDescendants')
  if not ok or type(descendants) ~= 'table' then
    return bodies, receivers, receiver_by_body_id
  end

  local wanted_id = CONFIG.unit_id ~= nil and tostring(CONFIG.unit_id) or nil
  local receiver_pat = '^' .. CONFIG.receiver_prefix:gsub('(%W)', '%%%1') .. '_(.+)$'
  local limit = math.min(#descendants, CONFIG.max_world_nodes)

  for i = 1, limit do
    local node = descendants[i]
    local name = tostring(safe_get(node, 'Name') or '')
    local uid = safe_get(node, 'UnitId')
    local uid_str = uid ~= nil and tostring(uid) or nil

    if starts_with(name, CONFIG.body_prefix) or (wanted_id ~= nil and uid_str == wanted_id) then
      if wanted_id == nil or uid_str == wanted_id then
        bodies[#bodies + 1] = node
      end
    elseif starts_with(name, CONFIG.receiver_prefix) then
      receivers[#receivers + 1] = node
      local suffix = name:match(receiver_pat)
      if suffix then
        receiver_by_body_id[suffix] = node
      end
    end
  end
  return bodies, receivers, receiver_by_body_id
end

local function find_ui_root(players_service)
  local lp = safe_get(players_service, 'LocalPlayer')
  local player_gui = safe_get(lp, 'PlayerGui')
  local eui_mgr = safe_get(player_gui, 'EuiManager')
  local ok, root = safe_call(eui_mgr, 'GetRootNode')
  if ok and root ~= nil then return root end
  return player_gui
end

local function sample_client_ui(players_service)
  local root = find_ui_root(players_service)
  if root == nil then
    return { root_found = false, btn_attack = nil, damage_floats = {} }
  end
  local btn_attack, attack_label
  local damage_floats = {}
  local queue = { root }
  local head, visited = 1, 0

  while head <= #queue and visited < CONFIG.max_ui_nodes do
    local node = queue[head]
    head = head + 1
    visited = visited + 1
    local name = tostring(safe_get(node, 'Name') or '')
    if name == 'BtnAttack' and btn_attack == nil then
      btn_attack = node
    elseif name == 'AttackLabel' and attack_label == nil then
      attack_label = node
    elseif name == 'DamageFloat' then
      damage_floats[#damage_floats + 1] = node
    end
    local children = get_ui_children(node)
    for i = 1, #children do
      queue[#queue + 1] = children[i]
    end
  end

  local btn_info
  if btn_attack ~= nil then
    local label_text = safe_get(attack_label, 'Text') or safe_get(btn_attack, 'Text')
    btn_info = {
      visible = safe_get(btn_attack, 'Visible'),
      touch_enabled = safe_get(btn_attack, 'TouchEnabled'),
      text = label_text,
      pos = fmt_vec2(safe_get(btn_attack, 'Position')),
    }
  end

  local float_infos = {}
  for i = 1, #damage_floats do
    local node = damage_floats[i]
    float_infos[#float_infos + 1] = {
      visible = safe_get(node, 'Visible'),
      text = tostring(safe_get(node, 'Text') or ''),
      pos = fmt_vec2(safe_get(node, 'Position')),
      opacity = safe_get(node, 'Opacity'),
    }
  end
  return { root_found = true, btn_attack = btn_info, damage_floats = float_infos }
end

local function distance_3d(x1, y1, z1, x2, y2, z2)
  if x1 == nil or x2 == nil then return nil end
  local dx, dy, dz = x1 - x2, y1 - y2, z1 - z2
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- 两段式配对 body ↔ receiver：
--   1) 优先按精确命名 FishHitReceiver_<body.UnitId> 绑定；
--   2) FishCarrier:replace_body 换体后 new_body.UnitId 改变而旧 receiver 保留原名，按未匹配 receiver 最近邻兜底。
local function pair_receivers(bodies, receivers, receiver_by_body_id)
  local paired = {}
  local matched_receivers = {}
  local body_coords = {}
  for i = 1, #bodies do
    local body = bodies[i]
    local uid = safe_get(body, 'UnitId')
    local key = uid ~= nil and tostring(uid) or tostring(safe_get(body, 'Name') or ('body_' .. i))
    local bpos = read_unit_pos(body)
    local bx, by, bz = read_vec3(bpos)
    body_coords[i] = { key = key, pos = bpos, x = bx, y = by, z = bz }
    local exact = receiver_by_body_id[key]
    if exact ~= nil and not matched_receivers[exact] then
      matched_receivers[exact] = true
      paired[i] = { receiver = exact, match_kind = 'id' }
    end
  end

  local max_dist = type(CONFIG.nearest_receiver_max_dist) == 'number' and CONFIG.nearest_receiver_max_dist or 4.0
  for i = 1, #bodies do
    if paired[i] == nil then
      local c = body_coords[i]
      if c.x ~= nil then
        local best_r, best_d
        for j = 1, #receivers do
          local r = receivers[j]
          if not matched_receivers[r] then
            local rx, ry, rz = read_vec3(read_unit_pos(r))
            local d = distance_3d(c.x, c.y, c.z, rx, ry, rz)
            if d ~= nil and d <= max_dist and (best_d == nil or d < best_d) then
              best_r, best_d = r, d
            end
          end
        end
        if best_r ~= nil then
          matched_receivers[best_r] = true
          paired[i] = { receiver = best_r, match_kind = 'nearest' }
        end
      end
    end
  end
  return body_coords, paired, matched_receivers
end

local run_service = safe_service('RunService')
local world_service = safe_service('World')
local players_service = safe_service('Players')
local side = detect_side(run_service, players_service)

-- 若同一端上次探针还在运行，先停掉旧连接避免叠加。
local prev_stop = rawget(_G, '__FISH_DROP_DUAL_PROBE_STOP')
if type(prev_stop) == 'function' then
  pcall(prev_stop, 'replaced')
end

local trajectories = {}
local ui_stats = {
  btn_seen_samples = 0,
  btn_touch_true = 0,
  damage_float_hits = 0,
  last_damage_text = 'none',
}

local function update_trajectory(key, name, y, body_type, hp, max_hp, dist_br, dy_player)
  local traj = trajectories[key]
  if not traj then
    traj = {
      key = key,
      name = name,
      samples = 0,
      y_first = y,
      y_min = y,
      y_max = y,
      y_last = y,
      max_step_dy = 0,
      body_types = {},
      hp_first = hp,
      hp_last = hp,
      max_hp = max_hp,
      max_dist_br = dist_br,
      dy_player_last = dy_player,
    }
    trajectories[key] = traj
  end
  traj.samples = traj.samples + 1
  if type(y) == 'number' then
    if traj.y_first == nil then traj.y_first = y end
    if traj.y_min == nil or y < traj.y_min then traj.y_min = y end
    if traj.y_max == nil or y > traj.y_max then traj.y_max = y end
    if type(traj.y_last) == 'number' then
      local step = math.abs(y - traj.y_last)
      if step > traj.max_step_dy then traj.max_step_dy = step end
    end
    traj.y_last = y
  end
  if body_type ~= nil then
    traj.body_types[tostring(body_type)] = true
  end
  if hp ~= nil then
    if traj.hp_first == nil then traj.hp_first = hp end
    traj.hp_last = hp
  end
  if max_hp ~= nil then traj.max_hp = max_hp end
  if type(dist_br) == 'number' and (traj.max_dist_br == nil or dist_br > traj.max_dist_br) then
    traj.max_dist_br = dist_br
  end
  if dy_player ~= nil then traj.dy_player_last = dy_player end
end

local function keys_sorted(map)
  local out = {}
  for k in pairs(map) do out[#out + 1] = tostring(k) end
  table.sort(out)
  return out
end

local function sample_once(sample_idx, elapsed_sec)
  local player_ref = read_player_ref(players_service, side)
  if player_ref then
    emit(
      'PLAYER',
      'side=' .. side,
      'n=' .. tostring(sample_idx),
      't=' .. fmt_num(elapsed_sec),
      'name=' .. player_ref.name,
      'pos=' .. fmt_vec3(player_ref.pos),
      'hp=' .. fmt_num(player_ref.hp) .. '/' .. fmt_num(player_ref.max_hp)
    )
  end

  local bodies, receivers, receiver_by_body_id = scan_world_carriers(world_service)
  local body_coords, paired, matched_receivers = pair_receivers(bodies, receivers, receiver_by_body_id)
  for i = 1, #bodies do
    local body = bodies[i]
    local coord = body_coords[i]
    local key = coord.key
    local bname = tostring(safe_get(body, 'Name') or '')
    local bpos = coord.pos
    local bx, by, bz = coord.x, coord.y, coord.z
    local btype = safe_get(body, 'BodyType')
    local liftable = safe_get(body, 'Liftable')
    local gravity = safe_get(body, 'GravityEnabled')
    local phys_active = safe_get(body, 'PhysicsActive')
    local visible = safe_get(body, 'Visible')
    local color1 = fmt_color(safe_get(body, 'ModelColor1'))
    local parent_name = tostring(safe_get(safe_get(body, 'Parent'), 'Name') or 'nil')

    local pair = paired[i]
    local receiver = pair and pair.receiver or nil
    local match_kind = pair and pair.match_kind or 'none'
    local rpos, rx, ry, rz, rparent, rhp, rmax_hp, dist_br
    if receiver ~= nil then
      rpos = read_unit_pos(receiver)
      rx, ry, rz = read_vec3(rpos)
      rparent = tostring(safe_get(safe_get(receiver, 'Parent'), 'Name') or 'nil')
      local rctrl = safe_get(receiver, 'Controller')
      rhp = safe_get(rctrl, 'Health')
      rmax_hp = safe_get(rctrl, 'MaxHealth')
      dist_br = distance_3d(bx, by, bz, rx, ry, rz)
    end
    local dy_player = (type(by) == 'number' and player_ref and type(player_ref.y) == 'number')
      and (by - player_ref.y) or nil

    update_trajectory(key, bname, by, btype, rhp, rmax_hp, dist_br, dy_player)
    emit(
      'CARRIER',
      'side=' .. side,
      'n=' .. tostring(sample_idx),
      't=' .. fmt_num(elapsed_sec),
      'id=' .. key,
      'name=' .. bname,
      'parent=' .. parent_name,
      'pos=' .. fmt_vec3(bpos),
      'bodyType=' .. tostring(btype),
      'liftable=' .. tostring(liftable),
      'grav=' .. tostring(gravity),
      'phys=' .. tostring(phys_active),
      'vis=' .. tostring(visible),
      'color1=' .. color1,
      'dyPlayer=' .. fmt_num(dy_player),
      'recvMatch=' .. match_kind,
      'recvParent=' .. tostring(rparent),
      'recvPos=' .. fmt_vec3(rpos),
      'distBR=' .. fmt_num(dist_br),
      'hp=' .. fmt_num(rhp) .. '/' .. fmt_num(rmax_hp)
    )
  end

  for i = 1, #receivers do
    local receiver = receivers[i]
    if not matched_receivers[receiver] then
      local rctrl = safe_get(receiver, 'Controller')
      emit(
        'ORPHAN_RECEIVER',
        'side=' .. side,
        'n=' .. tostring(sample_idx),
        't=' .. fmt_num(elapsed_sec),
        'id=' .. tostring(safe_get(receiver, 'UnitId')),
        'name=' .. tostring(safe_get(receiver, 'Name')),
        'parent=' .. tostring(safe_get(safe_get(receiver, 'Parent'), 'Name') or 'nil'),
        'pos=' .. fmt_vec3(read_unit_pos(receiver)),
        'hp=' .. fmt_num(safe_get(rctrl, 'Health')) .. '/' .. fmt_num(safe_get(rctrl, 'MaxHealth'))
      )
    end
  end

  if side == 'client' and CONFIG.sample_ui then
    local ui = sample_client_ui(players_service)
    local btn = ui.btn_attack
    if btn ~= nil then
      ui_stats.btn_seen_samples = ui_stats.btn_seen_samples + 1
      if btn.touch_enabled == true then
        ui_stats.btn_touch_true = ui_stats.btn_touch_true + 1
      end
    end
    if #ui.damage_floats > 0 then
      ui_stats.damage_float_hits = ui_stats.damage_float_hits + #ui.damage_floats
      ui_stats.last_damage_text = ui.damage_floats[#ui.damage_floats].text
    end
    local df_summary = 'none'
    if #ui.damage_floats > 0 then
      local items = {}
      for i = 1, #ui.damage_floats do
        local f = ui.damage_floats[i]
        items[#items + 1] = string.format('%s@%s(vis=%s,op=%s)',
          f.text, f.pos, tostring(f.visible), fmt_num(f.opacity))
      end
      df_summary = table.concat(items, ';')
    end
    emit(
      'UI',
      'side=' .. side,
      'n=' .. tostring(sample_idx),
      't=' .. fmt_num(elapsed_sec),
      'root=' .. tostring(ui.root_found),
      'btnFound=' .. tostring(btn ~= nil),
      'btnVis=' .. tostring(btn and btn.visible),
      'btnTouch=' .. tostring(btn and btn.touch_enabled),
      'btnText=' .. tostring(btn and btn.text),
      'damageFloats=' .. tostring(#ui.damage_floats),
      'dfDetail=' .. df_summary
    )
  end
end

local connection
local finished = false
local elapsed = 0
local since_last = CONFIG.interval_sec
local sample_count = 0

local function finish(reason)
  if finished then return end
  finished = true
  if connection ~= nil then
    pcall(function() connection:Disconnect() end)
    connection = nil
  end
  if rawget(_G, '__FISH_DROP_DUAL_PROBE_STOP') == finish then
    rawset(_G, '__FISH_DROP_DUAL_PROBE_STOP', nil)
  end

  local ids = keys_sorted(trajectories)
  for _, key in ipairs(ids) do
    local traj = trajectories[key]
    emit(
      'TRAJ',
      'side=' .. side,
      'id=' .. key,
      'name=' .. traj.name,
      'samples=' .. tostring(traj.samples),
      'yFirst=' .. fmt_num(traj.y_first),
      'yMin=' .. fmt_num(traj.y_min),
      'yMax=' .. fmt_num(traj.y_max),
      'yLast=' .. fmt_num(traj.y_last),
      'maxStepDy=' .. fmt_num(traj.max_step_dy),
      'bodyTypes=' .. table.concat(keys_sorted(traj.body_types), ','),
      'hp=' .. fmt_num(traj.hp_first) .. '->' .. fmt_num(traj.hp_last) .. '/' .. fmt_num(traj.max_hp),
      'maxDistBR=' .. fmt_num(traj.max_dist_br),
      'dyPlayerLast=' .. fmt_num(traj.dy_player_last)
    )
  end
  if side == 'client' and CONFIG.sample_ui then
    emit(
      'UI_SUM',
      'side=' .. side,
      'btnSeen=' .. tostring(ui_stats.btn_seen_samples),
      'btnTouchTrue=' .. tostring(ui_stats.btn_touch_true),
      'damageFloatHits=' .. tostring(ui_stats.damage_float_hits),
      'lastDamageText=' .. tostring(ui_stats.last_damage_text)
    )
  end
  emit(
    'SUMMARY',
    'side=' .. side,
    'carriers=' .. tostring(#ids),
    'samples=' .. tostring(sample_count),
    'elapsed=' .. fmt_num(elapsed),
    'uiBtnSeen=' .. tostring(ui_stats.btn_seen_samples),
    'damageFloats=' .. tostring(ui_stats.damage_float_hits)
  )
  emit('END', 'side=' .. side, 'reason=' .. tostring(reason), 'samples=' .. tostring(sample_count), 'elapsed=' .. fmt_num(elapsed))
end

rawset(_G, '__FISH_DROP_DUAL_PROBE_STOP', finish)
emit(
  'START',
  'side=' .. side,
  'duration=' .. fmt_num(CONFIG.duration_sec),
  'interval=' .. fmt_num(CONFIG.interval_sec),
  'maxSamples=' .. tostring(CONFIG.max_samples),
  'unitId=' .. tostring(CONFIG.unit_id)
)

-- 先立采第 1 帧，确保即使持续时间极短也能留下快照。
sample_count = 1
sample_once(sample_count, 0)
since_last = 0

local heartbeat = safe_get(run_service, 'Heartbeat')
if heartbeat ~= nil and type(safe_get(heartbeat, 'Connect')) == 'function'
    and CONFIG.duration_sec > 0 and CONFIG.max_samples > 1 then
  connection = heartbeat:Connect(function(dt)
    if finished then return end
    local step = type(dt) == 'number' and dt > 0 and dt or 0.033
    elapsed = elapsed + step
    since_last = since_last + step
    if since_last >= CONFIG.interval_sec then
      since_last = 0
      sample_count = sample_count + 1
      sample_once(sample_count, elapsed)
    end
    if elapsed >= CONFIG.duration_sec or sample_count >= CONFIG.max_samples then
      finish('completed')
    end
  end)
else
  finish('single_shot')
end
