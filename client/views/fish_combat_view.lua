-- 活鱼战斗血条、逃跑倒计时、招式预警与弱点边界（L2 client.views）。
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local WarnGeometry = require("client.views.fish_warning_geometry")

local FishCombatView = {}

local COLOR = Tokens.COLOR
local update_world, progress_bar = Primitives.update_world_node, Primitives.progress_bar
local CARD_W, CARD_GAP, BAR_H, FLEE_H, TAG_H, TOP_Y_OFF = 280, 16, 32, 24, 24, 160
local DOT_RECT, LABEL_RECT, FALLBACK_Y_OFF = Layout.rect(0, 0, 28, 28), Layout.rect(0, 0, 240, 36), 108

local MOVE_TITLES = {
  discharge = "放电", bossDischarge = "放电", spin = "旋转攻击", jump = "高跃落点",
  stomp = "跺脚", bossStomp = "跺脚", breath = "原子吐息", bossBreath = "原子吐息",
  playerBreath = "原子吐息走廊", charge = "直线冲撞", bite = "头部追咬", claw = "蟹钳攻击",
  tail = "甩尾", rain = "雨云", dive = "高空俯冲", jab = "前方乱刺", pinch = "正面双击",
  roar = "虎啸", airDive = "高空俯冲", airThrow = "空中投掷", mosasaurLeap = "跃起砸击", mosasaurHead = "落地甩头",
}
local MOVE_SHAPES = {
  discharge = "circle", bossDischarge = "circle", spin = "circle", jump = "circle", stomp = "circle", bossStomp = "circle",
  breath = "line", bossBreath = "line", playerBreath = "line", charge = "line",
}
local VALID_SHAPES = { circle = true, line = true, cone = true }

local function is_finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function pos_num(value, fallback)
  return (is_finite(value) and value > 0) and value or fallback
end

local function point(x, y, z)
  return { x = x, y = y, z = z }
end

local function is_vec3(value)
  return type(value) == "table" and is_finite(value.x) and is_finite(value.y) and is_finite(value.z)
end

local function clock_now(ctx)
  return ctx.clock and ctx.clock.now and ctx.clock.now() or 0
end

local function screen_res(ctx)
  return Primitives.resolution(ctx) or { x = 1920, y = 1080 }
end

local function copy_row(row)
  local copy = {}
  for k, v in pairs(row) do copy[k] = v end
  return copy
end

local function percent_of(value, maximum)
  if not is_finite(maximum) or maximum <= 0 then return 0 end
  return math.max(0, math.min(100, (is_finite(value) and value or 0) * 100 / maximum))
end

local function arc_points(out, cx, oy, cz, radius, start_a, end_a, steps)
  for i = 0, steps do
    local angle = start_a + (end_a - start_a) * (i / steps)
    out[#out + 1] = point(cx + math.sin(angle) * radius, oy, cz + math.cos(angle) * radius)
  end
  return out
end

--- 快照可能包一层 list；取出行来源。
local function snapshot_source(snapshot)
  return type(snapshot) == "table" and (type(snapshot.list) == "table" and snapshot.list or snapshot) or nil
end

local function rows_of(snapshot)
  local list = {}
  local source = snapshot_source(snapshot)
  if type(source) ~= "table" then return list end
  for _, row in pairs(source) do
    if type(row) == "table" and row.id ~= nil then list[#list + 1] = row end
  end
  table.sort(list, function(a, b) return tostring(a.id) < tostring(b.id) end)
  for index, row in ipairs(list) do
    local copy = copy_row(row)
    copy._slot_index, copy._slot_total = index, #list
    list[index] = copy
  end
  return list
end

local function flee_info(row, now)
  local remaining = math.max(0, (row.flee_at or 0) - (now or 0))
  return percent_of(remaining, row.flee_sec), "逃跑 " .. tostring(math.max(0, math.ceil(remaining - 1e-9))) .. "秒"
end

local function tag_text(row, now)
  if is_finite(row.wake_at) and is_finite(now) then
    return "睡眠 " .. tostring(math.max(0, math.ceil(row.wake_at - now - 1e-9))) .. "秒"
  end
  return tostring(row.label)
end

local function has_flee(row)
  return is_finite(row.flee_at) and is_finite(row.flee_sec) and row.flee_sec > 0
end

local function has_tag(row)
  return row.label ~= nil or is_finite(row.wake_at)
end

local function bar_layout(ctx, row)
  local res = screen_res(ctx)
  local count = math.max(1, row._slot_total or 1)
  local left = (res.x - (count * CARD_W + (count - 1) * CARD_GAP)) / 2 + ((row._slot_index or 1) - 1) * (CARD_W + CARD_GAP)
  local cx, top_y = Layout.snap4(left + CARD_W / 2), Layout.snap4(res.y - TOP_Y_OFF)
  local hp_rect = Layout.rect(cx, top_y - BAR_H / 2, CARD_W, BAR_H)
  local y_bot = top_y - BAR_H
  local flee_rect = nil
  if has_flee(row) then
    flee_rect = Layout.rect(cx, y_bot - Tokens.SPACE.XS - FLEE_H / 2, CARD_W, FLEE_H)
    y_bot = y_bot - Tokens.SPACE.XS - FLEE_H
  end
  return hp_rect, flee_rect, Layout.rect(cx, y_bot - Tokens.SPACE.XS - TAG_H / 2, CARD_W, TAG_H)
end

local function hp_fields(row)
  local hp = row.health or 0
  local max_hp = row.max_health or hp
  return percent_of(hp, max_hp), tostring(row.name or row.fishId or "鱼") .. " " .. tostring(hp) .. "/" .. tostring(max_hp)
end

local function bind_ticked_sync(ps, ctx, item_sig, prefix, sync_fn)
  ps:effect(prefix .. "Sync", function(es) sync_fn(es:d(item_sig) or {}) end, { item_sig })
  if ctx.clock and ctx.clock.second then
    ps:effect(prefix .. "Clock", function(cs) cs:d(ctx.clock.second); sync_fn(item_sig:now() or {}) end)
  end
end

function FishCombatView.bar_spec()
  return {
    items = function(es, store) return rows_of(es:d(store.fish_combat)) end,
    key_of = function(item) return "fish:" .. tostring(item.id) end,
    mount = function(scope, ctx, item_signal)
      local init = item_signal:now() or {}
      local id = tostring(init.id)
      local hp_rect0 = bar_layout(ctx, init)
      local hp_entry = progress_bar(scope, ctx, nil, {
        bg_name = "FishHpBg_" .. id, bar_name = "FishHpBar_" .. id, label_name = "FishBar_" .. id,
        rect = hp_rect0, color = COLOR.HEALTH, percent = 100, text = "", font_size = Tokens.FONT_SIZE.BODY,
      })

      scope:effect("FishBar", function(es)
        local row = es:d(item_signal) or {}
        local hp_pct, hp_text = hp_fields(row)
        progress_bar(scope, ctx, hp_entry, { rect = (bar_layout(ctx, row)), percent = hp_pct, text = hp_text })
      end, { item_signal })

      local flee_on = scope:memo("HasFlee", function(ms) return has_flee(ms:d(item_signal) or {}) end)
      scope:phase("FishFleePhase", flee_on, function(ps)
        local _, rect0 = bar_layout(ctx, item_signal:now() or {})
        local flee_entry = progress_bar(ps, ctx, nil, {
          bg_name = "FishFleeBg_" .. id, bar_name = "FishFleeBar_" .. id, label_name = "FishFleeText_" .. id,
          rect = rect0 or hp_rect0, color = COLOR.HUNGER, percent = 100, text = "", font_size = Tokens.FONT_SIZE.MICRO,
        })
        bind_ticked_sync(ps, ctx, item_signal, "FishFlee", function(row)
          local _, flee_rect = bar_layout(ctx, row)
          if flee_rect then
            local pct, flee_text = flee_info(row, clock_now(ctx))
            progress_bar(ps, ctx, flee_entry, { rect = flee_rect, percent = pct, text = flee_text })
          end
        end)
      end)

      local tag_on = scope:memo("HasTag", function(ms) return has_tag(ms:d(item_signal) or {}) end)
      scope:phase("FishTagPhase", tag_on, function(ps)
        local _, _, rect0 = bar_layout(ctx, item_signal:now() or {})
        local tag_label = Primitives.label(ps, ctx, {
          name = "FishTag_" .. id, rect = rect0, text = "", font_size = Tokens.FONT_SIZE.CAPTION,
          bold = false, color = COLOR.TEXT_GOLD, outline = true,
          outline_color = COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_CONTENT,
        })
        bind_ticked_sync(ps, ctx, item_signal, "FishTag", function(row)
          local _, _, tag_rect = bar_layout(ctx, row)
          Layout.apply(tag_label, tag_rect)
          tag_label.Text = tag_text(row, clock_now(ctx))
        end)
      end)
    end,
  }
end

local function resolve_shape(item)
  if type(item.shape) == "string" and VALID_SHAPES[item.shape] then return item.shape end
  if is_finite(item.halfAngleDeg) and item.halfAngleDeg >= 179 then return "circle" end
  return MOVE_SHAPES[item.move or item.notice or item.kind] or "cone"
end

local function is_player_breath(item)
  return item.move == "playerBreath" or item.notice == "playerBreath"
end

local function warn_color(item)
  return is_player_breath(item) and COLOR.FRIENDLY_CYAN or COLOR.DANGER
end

-- 距离文案：射程非法返回 nil，整数舍去小数。
local function warn_distance_text(range)
  if not is_finite(range) or range <= 0 then return nil end
  local rounded = math.floor(range * 10 + 0.5) / 10
  if rounded == math.floor(rounded) then return math.floor(rounded) .. "m" end
  return tostring(rounded) .. "m"
end

-- 预警文案：星标前缀 + 标题 + 距离（圆形标半径）。
local function warn_text(item, shape)
  local head = (is_player_breath(item) and "★ " or "⚠ ") .. (MOVE_TITLES[item.move or item.notice or item.kind] or "范围预警")
  local dist = warn_distance_text(item.range)
  if not dist then return head end
  return head .. (shape == "circle" and " R=" or " ") .. dist
end

-- 几何换算见 fish_warning_geometry。
local function warn_geometry(item)
  if type(item) ~= "table" or not is_vec3(item.position) then return nil end
  return WarnGeometry.warn(item, resolve_shape(item))
end

local function create_world_dot(scope, ctx, pos, name, color)
  local scene = Primitives.scene_node_at(scope, ctx, pos, "Scene_" .. name)
  if not scene then return nil end
  local entry = {
    scene = scene,
    node = Primitives.image(scope, ctx, {
      name = name, parent = scene, rect = DOT_RECT,
      image = Tokens.ASSET.CIRCLE, color = color, opacity = 0.85, z_order = Tokens.Z.HUD_FLASH, visible = true,
    }),
  }
  update_world(entry, pos, true)
  return entry
end

local function create_world_label(scope, ctx, pos, name, text, color, scene_name)
  local scene = is_vec3(pos) and Primitives.scene_node_at(scope, ctx, pos, scene_name or ("Scene_" .. name)) or nil
  local res = screen_res(ctx)
  local rect = scene and LABEL_RECT or Layout.rect(Layout.snap4(res.x / 2), Layout.snap4(res.y - FALLBACK_Y_OFF), 240, 36)
  local entry = {
    scene = scene,
    node = Primitives.label(scope, ctx, {
      name = name, parent = scene, rect = rect, text = text, font_size = Tokens.FONT_SIZE.BODY, bold = true,
      color = color, outline = true, outline_color = COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_FLASH,
    }),
  }
  if is_vec3(pos) then update_world(entry, pos, true) end
  return entry
end

local function create_dot_pool(scope, ctx, points, prefix, color)
  local pool = {}
  for i, pos in ipairs(points or {}) do
    pool[i] = create_world_dot(scope, ctx, pos, prefix .. tostring(i), color)
  end
  return pool
end

local function update_dot_pool(pool, points, color)
  local count = points and #points or 0
  for i = 1, #pool do
    update_world(pool[i], i <= count and points[i] or nil, i <= count, color)
  end
end

-- 标签文案：按几何形状定分隔符。
local function warning_label_text(row, geom)
  if geom then return warn_text(row, geom.shape) end
  return warn_text(row, resolve_shape(row))
end

-- 标签同步：文案、颜色与位置。
local function sync_warning_label(label_entry, row)
  local geom = warn_geometry(row)
  label_entry.node.Text = warning_label_text(row, geom)
  label_entry.node.TextColor = Tokens.color(warn_color(row))
  if geom then update_world(label_entry, geom.center, true) end
end

-- 边界点数；无几何时为 0。
local function warning_edge_count(geom)
  if not geom then return 0 end
  return #geom.edges
end

-- 点池同步；点集缺失时全隐藏。
local function sync_warning_dots(edge_pool, row)
  local geom = warn_geometry(row)
  if geom then
    update_dot_pool(edge_pool, geom.edges, warn_color(row))
    return
  end
  update_dot_pool(edge_pool, nil, warn_color(row))
end

-- 点池挂载；有点可画才建池。
local function mount_warning_edges(ps, ctx, item_sig, id)
  local r0 = item_sig:now() or {}
  local g0 = warn_geometry(r0)
  if not g0 then return end
  local edge_pool = create_dot_pool(ps, ctx, g0.edges, "WarnEdge_" .. id .. "_", warn_color(r0))
  ps:effect("WorldWarnDots", function(ds)
    sync_warning_dots(edge_pool, ds:d(item_sig) or {})
  end, { item_sig })
end

local function mount_warning(scope, ctx, item_sig)
  local init = item_sig:now() or {}
  local id = tostring(init.id)
  local geom0 = warn_geometry(init)
  local label_entry = create_world_label(scope, ctx, geom0 and geom0.center,
    "FishWarn_" .. id, warning_label_text(init, geom0), warn_color(init), "SceneWarn_" .. id)

  scope:effect("WorldWarnLabel", function(es)
    sync_warning_label(label_entry, es:d(item_sig) or {})
  end, { item_sig })

  local edge_count = scope:memo("WarnEdgeCount", function(ms)
    return warning_edge_count(warn_geometry(ms:d(item_sig) or {}))
  end)
  scope:effect("WarnEdgePool", function(ps)
    if ps:d(edge_count) <= 0 then return end
    mount_warning_edges(ps, ctx, item_sig, id)
  end, { edge_count })
end

local function weak_zone_layout(row)
  local pos = row.position
  if not is_vec3(pos) then return end
  local oy = pos.y + (is_finite(row.ground_offset) and row.ground_offset or 0.1)
  local radius, yaw = pos_num(row.range, 2.5), is_finite(row.yaw) and row.yaw or 0
  local fx, fz, half_deg = math.sin(yaw), math.cos(yaw), pos_num(row.halfAngleDeg, 90)
  local half_rad, back_span = math.rad(half_deg), math.rad(math.max(45, 180 - half_deg) * 0.65)
  return point(pos.x + fx * radius * 0.65, oy, pos.z + fz * radius * 0.65),
    point(pos.x - fx * radius * 0.65, oy, pos.z - fz * radius * 0.65),
    arc_points({}, pos.x, oy, pos.z, radius, yaw - half_rad, yaw + half_rad, 4),
    arc_points({}, pos.x, oy, pos.z, radius, yaw + math.pi - back_span, yaw + math.pi + back_span, 2)
end

local function mount_weak_zone(scope, ctx, item_sig)
  local init = item_sig:now() or {}
  local head0, back0, head_pts0, back_pts0 = weak_zone_layout(init)
  if not head0 then return end
  local id = tostring(init.id)
  local head_entry = create_world_label(scope, ctx, head0, "WeakZoneHead_" .. id, "⚠ 头部咬击区", COLOR.DANGER)
  local back_entry = create_world_label(scope, ctx, back0, "WeakZoneBack_" .. id, "★ 后身弱点", COLOR.REEL_FILL)
  local head_dots = create_dot_pool(scope, ctx, head_pts0, "WeakEdge_" .. id .. "_H", COLOR.DANGER)
  local back_dots = create_dot_pool(scope, ctx, back_pts0, "WeakEdge_" .. id .. "_B", COLOR.REEL_FILL)

  scope:effect("WeakZoneProjection", function(es)
    local head_pos, back_pos, head_pts, back_pts = weak_zone_layout(es:d(item_sig) or {})
    update_world(head_entry, head_pos, head_pos ~= nil)
    update_world(back_entry, back_pos, back_pos ~= nil)
    update_dot_pool(head_dots, head_pts, COLOR.DANGER)
    update_dot_pool(back_dots, back_pts, COLOR.REEL_FILL)
  end, { item_sig })
end

local function mount_sleep_zone(scope, ctx, item_sig)
  local init = item_sig:now() or {}
  if not is_vec3(init.position) then return end
  local entry = create_world_label(
    scope, ctx, point(init.position.x, init.position.y + 1.8, init.position.z),
    "SleepZone_" .. tostring(init.id), "睡眠 · 安全输出", COLOR.SLEEP_ICE
  )
  scope:effect("SleepZoneProjection", function(es)
    local row = es:d(item_sig) or {}
    local pos = is_vec3(row.position) and point(row.position.x, row.position.y + 1.8, row.position.z) or nil
    update_world(entry, pos, pos ~= nil)
  end, { item_sig })
end

-- 复制一条预警行；非表、无 id 或重复 id 时返回 nil。
local function warning_copy(row, seen)
  if type(row) ~= "table" or row.id == nil then return nil end
  local key = tostring(row.id)
  if seen[key] then return nil end
  seen[key] = true
  local copy = copy_row(row)
  copy._render_kind, copy._dock_key = "warn", "warn:" .. key
  return copy
end

-- 收集预警行（世界与战斗共用去重表）。
local function add_warnings(list, seen, source)
  if type(source) ~= "table" then return end
  for _, row in pairs(source) do
    local copy = warning_copy(row, seen)
    if copy then list[#list + 1] = copy end
  end
end

-- 战斗行能否出预警：在地、非逃逸且有位置。
local function warning_row_visible(row)
  return type(row) == "table" and row.id ~= nil and row.grounded ~= false
      and row.phase ~= "escape" and is_vec3(row.position)
end

-- 弱点区行：weak_zone 射程有效才出。
local function weak_warning_row(row, id)
  local wz = row.weak_zone
  if type(wz) ~= "table" or not is_finite(wz.range) or wz.range <= 0 then return nil end
  return {
    _render_kind = "weak", _dock_key = "weak:" .. id, id = row.id, position = row.position,
    yaw = is_finite(row.yaw) and row.yaw or 0,
    range = wz.range, halfAngleDeg = wz.half_angle_deg, ground_offset = wz.ground_offset,
  }
end

-- 睡眠区行：睡眠中或已有唤醒时刻才出。
local function sleep_warning_row(row, id)
  if row.state ~= "sleeping" and not is_finite(row.wake_at) then return nil end
  return { _render_kind = "sleep", _dock_key = "sleep:" .. id, id = row.id, position = row.position }
end

-- 追加单条战斗行的弱点/睡眠预警。
local function append_combat_row(list, row)
  if not warning_row_visible(row) then return end
  local id = tostring(row.id)
  local weak = weak_warning_row(row, id)
  if weak then list[#list + 1] = weak end
  local sleep = sleep_warning_row(row, id)
  if sleep then list[#list + 1] = sleep end
end

local function append_combat_warnings(list, seen, combat)
  add_warnings(list, seen, combat.warnings)
  for _, row in pairs(combat.list or {}) do
    append_combat_row(list, row)
  end
end

local function collect_warnings(es, store)
  local list, seen = {}, {}
  add_warnings(list, seen, store.world_warnings and es:d(store.world_warnings))
  local combat = store.fish_combat and es:d(store.fish_combat)
  if type(combat) == "table" then
    append_combat_warnings(list, seen, combat)
  end
  table.sort(list, function(a, b) return a._dock_key < b._dock_key end)
  return list
end

function FishCombatView.warning_spec()
  return {
    items = collect_warnings,
    key_of = function(item) return item._dock_key end,
    mount = function(scope, ctx, item_sig)
      local render_kind = (item_sig:now() or {})._render_kind
      if render_kind == "weak" then mount_weak_zone(scope, ctx, item_sig)
      elseif render_kind == "sleep" then mount_sleep_zone(scope, ctx, item_sig)
      else mount_warning(scope, ctx, item_sig) end
    end,
  }
end

return FishCombatView
