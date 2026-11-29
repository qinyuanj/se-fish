-- 活鱼战斗血条、精英/首领逃跑倒计时条、世界空间招式预警与鳄雀鳝弱点边界（L2 client.views）。
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")

local FishCombatView = {}

local COLOR = Tokens.COLOR
local update_world = Primitives.update_world_node
local CARD_W, CARD_GAP, BAR_H, FLEE_H, TAG_H, TOP_Y_OFF = 280, 16, 32, 24, 24, 160
local EDGE_DOT_SIZE, LABEL_WIDTH, LABEL_HEIGHT, FALLBACK_Y_OFF = 28, 240, 36, 108

-- 招式字典：{ 显示名, 默认几何形状（缺省为 cone） }
local MOVES = {
  discharge = { "放电", "circle" }, bossDischarge = { "放电", "circle" },
  spin = { "旋转攻击", "circle" }, jump = { "高跃落点", "circle" },
  stomp = { "跺脚", "circle" }, bossStomp = { "跺脚", "circle" },
  breath = { "原子吐息", "line" }, bossBreath = { "原子吐息", "line" },
  playerBreath = { "原子吐息走廊", "line" }, charge = { "直线冲撞", "line" },
  bite = { "头部追咬" }, claw = { "蟹钳攻击" }, tail = { "甩尾" },
  rain = { "雨云" }, dive = { "高空俯冲" }, jab = { "前方乱刺" },
  pinch = { "正面双击" }, roar = { "虎啸" }, airDive = { "高空俯冲" },
  airThrow = { "空中投掷" }, mosasaurLeap = { "跃起砸击" }, mosasaurHead = { "落地甩头" },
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

local function percent_of(value, maximum)
  if not is_finite(maximum) or maximum <= 0 then return 0 end
  return math.max(0, math.min(100, (is_finite(value) and value or 0) * 100 / maximum))
end

local function arc_points(out, cx, oy, cz, radius, start_a, end_a, steps)
  for i = 0, steps do
    local a = start_a + (end_a - start_a) * (i / steps)
    out[#out + 1] = point(cx + math.sin(a) * radius, oy, cz + math.cos(a) * radius)
  end
  return out
end

local function rows_of(snapshot, key)
  local list = {}
  if type(snapshot) ~= "table" then return list end
  local source = type(snapshot[key]) == "table" and snapshot[key] or (key == "list" and snapshot or nil)
  if type(source) ~= "table" then return list end
  for _, row in pairs(source) do
    if type(row) == "table" and row.id ~= nil then list[#list + 1] = row end
  end
  table.sort(list, function(a, b) return tostring(a.id) < tostring(b.id) end)
  for index, row in ipairs(list) do
    local copy = {}
    for k, v in pairs(row) do copy[k] = v end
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

local function slot_x(res_w, index, total)
  local count = math.max(1, total or 1)
  local left = (res_w - (count * CARD_W + (count - 1) * CARD_GAP)) / 2 + ((index or 1) - 1) * (CARD_W + CARD_GAP)
  return Layout.snap4(left + CARD_W / 2)
end

local function has_flee(row)
  return is_finite(row.flee_at) and is_finite(row.flee_sec) and row.flee_sec > 0
end

local function bar_layout(ctx, row)
  local res = Primitives.resolution(ctx) or { x = 1920, y = 1080 }
  local cx = slot_x(res.x, row._slot_index, row._slot_total)
  local top_y = Layout.snap4(res.y - TOP_Y_OFF)
  local hp_rect = Layout.rect(cx, top_y - BAR_H / 2, CARD_W, BAR_H)
  local y_bot = top_y - BAR_H
  local flee_rect = nil
  if has_flee(row) then
    flee_rect = Layout.rect(cx, y_bot - Tokens.SPACE.XS - FLEE_H / 2, CARD_W, FLEE_H)
    y_bot = y_bot - Tokens.SPACE.XS - FLEE_H
  end
  local tag_rect = Layout.rect(cx, y_bot - Tokens.SPACE.XS - TAG_H / 2, CARD_W, TAG_H)
  return hp_rect, flee_rect, tag_rect
end

local function hp_fields(row)
  local hp = row.health or 0
  local max_hp = row.max_health or hp
  return percent_of(hp, max_hp), tostring(row.name or row.fishId or "鱼") .. " " .. tostring(hp) .. "/" .. tostring(max_hp)
end

function FishCombatView.bar_spec()
  return {
    items = function(es, store) return rows_of(es:d(store.fish_combat), "list") end,
    key_of = function(item) return "fish:" .. tostring(item.id) end,
    mount = function(scope, ctx, item_signal)
      local init = item_signal:now() or {}
      local id = tostring(init.id)
      local now0 = ctx.clock and ctx.clock.now and ctx.clock.now() or 0
      local hp_rect0, flee_rect0, tag_rect0 = bar_layout(ctx, init)
      local hp_pct0, hp_text0 = hp_fields(init)

      local hp_entry = Primitives.progress_bar(scope, ctx, nil, {
        bg_name = "FishHpBg_" .. id, bar_name = "FishHpBar_" .. id, label_name = "FishBar_" .. id,
        rect = hp_rect0, color = COLOR.HEALTH, percent = hp_pct0, text = hp_text0, font_size = Tokens.FONT_SIZE.BODY,
      })

      local flee_entry = nil
      if flee_rect0 then
        local pct0, text0 = flee_info(init, now0)
        flee_entry = Primitives.progress_bar(scope, ctx, nil, {
          bg_name = "FishFleeBg_" .. id, bar_name = "FishFleeBar_" .. id, label_name = "FishFleeText_" .. id,
          rect = flee_rect0, color = COLOR.HUNGER, percent = pct0, text = text0, font_size = Tokens.FONT_SIZE.MICRO,
        })
      end

      local tag_label = nil
      if init.label ~= nil then
        tag_label = Primitives.label(scope, ctx, {
          name = "FishTag_" .. id, rect = tag_rect0, text = tag_text(init, now0), font_size = Tokens.FONT_SIZE.CAPTION,
          bold = false, color = COLOR.TEXT_GOLD, outline = true,
          outline_color = COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_CONTENT,
        })
      end

      local latest_row = init
      local function refresh_timers()
        local now = ctx.clock and ctx.clock.now and ctx.clock.now() or 0
        if flee_entry and has_flee(latest_row) then
          flee_entry.fill.Percent, flee_entry.label.Text = flee_info(latest_row, now)
        end
        if tag_label and is_finite(latest_row.wake_at) then
          tag_label.Text = tag_text(latest_row, now)
        end
      end

      scope:effect("FishBar", function(es)
        local row = es:d(item_signal) or {}
        latest_row = row
        local hp_rect, flee_rect, tag_rect = bar_layout(ctx, row)
        local hp_pct, hp_text = hp_fields(row)
        Primitives.progress_bar(scope, ctx, hp_entry, { rect = hp_rect, percent = hp_pct, text = hp_text })

        local now = ctx.clock and ctx.clock.now and ctx.clock.now() or 0
        if flee_entry then
          if flee_rect then
            local pct, flee_text = flee_info(row, now)
            Primitives.progress_bar(scope, ctx, flee_entry, { rect = flee_rect, percent = pct, text = flee_text })
          else
            flee_entry.bg.Visible, flee_entry.fill.Visible, flee_entry.label.Visible = false, false, false
          end
        end

        if tag_label then
          if row.label ~= nil then
            Layout.apply(tag_label, tag_rect)
            tag_label.Visible, tag_label.Text = true, tag_text(row, now)
          else
            tag_label.Visible = false
          end
        end
      end, { item_signal })

      if ctx.clock and ctx.clock.second then
        scope:effect("FishFleeClock", function(cs)
          cs:d(ctx.clock.second)
          refresh_timers()
        end)
      end
    end,
  }
end

-- ===== 世界空间招式预警、鳄雀鳝头尾弱点边界与睡眠提示 =====

local function resolve_shape(item)
  if type(item.shape) == "string" and VALID_SHAPES[item.shape] then return item.shape end
  if is_finite(item.halfAngleDeg) and item.halfAngleDeg >= 179 then return "circle" end
  local move = MOVES[item.move or item.notice or item.kind]
  return (move and move[2]) or "cone"
end

local function is_player_breath(item)
  return item.move == "playerBreath" or item.notice == "playerBreath"
end

local function warn_text(item, shape)
  local move = MOVES[item.move or item.notice or item.kind]
  local title = (move and move[1]) or "范围预警"
  local prefix = is_player_breath(item) and "★ " or "⚠ "
  if not is_finite(item.range) or item.range <= 0 then return prefix .. title end
  local rounded = math.floor(item.range * 10 + 0.5) / 10
  local dist = (rounded == math.floor(rounded) and tostring(math.floor(rounded)) or tostring(rounded)) .. "m"
  return prefix .. title .. (shape == "circle" and " R=" or " ") .. dist
end

local function warn_geometry(item)
  if type(item) ~= "table" or not is_vec3(item.position) then return nil end
  local p = item.position
  local oy, shape, range = p.y + 0.1, resolve_shape(item), pos_num(item.range, 3)
  local yaw = is_finite(item.yaw) and item.yaw or 0
  local fx, fz = math.sin(yaw), math.cos(yaw)
  local edges = {}

  if shape == "circle" then
    arc_points(edges, p.x, oy, p.z, range, 0, math.pi * 7 / 4, 7)
    return { shape = "circle", center = point(p.x, oy, p.z), edges = edges }
  end

  if shape == "line" then
    local len = range
    if is_vec3(item.landingPoint) then
      local dx, dz = item.landingPoint.x - p.x, item.landingPoint.z - p.z
      local d = math.sqrt(dx * dx + dz * dz)
      if d > 1e-4 then fx, fz, len = dx / d, dz / d, d end
    end
    local rx, rz, half_w = fz, -fx, pos_num(item.width, 2)
    local steps = math.max(3, math.min(6, math.ceil(len / 5) + 1))
    for i = 0, steps - 1 do
      local t = i / (steps - 1)
      local bx, bz = p.x + fx * len * t, p.z + fz * len * t
      edges[#edges + 1] = point(bx - rx * half_w, oy, bz - rz * half_w)
      edges[#edges + 1] = point(bx + rx * half_w, oy, bz + rz * half_w)
      if i == 0 or i == steps - 1 then edges[#edges + 1] = point(bx, oy, bz) end
    end
    return { shape = "line", center = point(p.x + fx * len * 0.5, oy, p.z + fz * len * 0.5), edges = edges }
  end

  local half_rad = math.rad(pos_num(item.halfAngleDeg, 60))
  local left_a, right_a = yaw - half_rad, yaw + half_rad
  edges[1] = point(p.x + math.sin(left_a) * range * 0.5, oy, p.z + math.cos(left_a) * range * 0.5)
  edges[2] = point(p.x + math.sin(right_a) * range * 0.5, oy, p.z + math.cos(right_a) * range * 0.5)
  arc_points(edges, p.x, oy, p.z, range, left_a, right_a, 4)
  return { shape = "cone", center = point(p.x + fx * range * 0.55, oy, p.z + fz * range * 0.55), edges = edges }
end

local function create_world_dot(scope, ctx, pos, name, color)
  local scene = Primitives.scene_node_at(scope, ctx, pos, "Scene_" .. name)
  if not scene then return nil end
  local node = Primitives.image(scope, ctx, {
    name = name, parent = scene, rect = Layout.rect(0, 0, EDGE_DOT_SIZE, EDGE_DOT_SIZE),
    image = Tokens.ASSET.CIRCLE, color = color, opacity = 0.85, z_order = Tokens.Z.HUD_FLASH, visible = true,
  })
  Primitives.safe_write(node, "WorldPosition", point(pos.x, pos.y, pos.z))
  return { scene = scene, node = node }
end

local function create_world_label(scope, ctx, pos, name, text, color, scene_name)
  local scene = is_vec3(pos) and Primitives.scene_node_at(scope, ctx, pos, scene_name or ("Scene_" .. name)) or nil
  local res = Primitives.resolution(ctx) or { x = 1920, y = 1080 }
  local rect = scene and Layout.rect(0, 0, LABEL_WIDTH, LABEL_HEIGHT)
    or Layout.rect(Layout.snap4(res.x / 2), Layout.snap4(res.y - FALLBACK_Y_OFF), LABEL_WIDTH, LABEL_HEIGHT)
  local node = Primitives.label(scope, ctx, {
    name = name, parent = scene, rect = rect, text = text, font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = color, outline = true, outline_color = COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_FLASH,
  })
  if is_vec3(pos) then Primitives.safe_write(node, "WorldPosition", point(pos.x, pos.y, pos.z)) end
  return { scene = scene, node = node }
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

local function mount_warning(scope, ctx, item_sig)
  local init = item_sig:now() or {}
  local id = tostring(init.id)
  local geom0 = warn_geometry(init)
  local color0 = is_player_breath(init) and COLOR.FRIENDLY_CYAN or COLOR.DANGER
  local label_entry = create_world_label(scope, ctx, geom0 and geom0.center,
    "FishWarn_" .. id, warn_text(init, geom0 and geom0.shape or resolve_shape(init)), color0, "SceneWarn_" .. id)
  local edge_pool = create_dot_pool(scope, ctx, geom0 and geom0.edges, "WarnEdge_" .. id .. "_", color0)

  scope:effect("WorldWarnProjection", function(es)
    local row = es:d(item_sig) or {}
    local geom = warn_geometry(row)
    local color = is_player_breath(row) and COLOR.FRIENDLY_CYAN or COLOR.DANGER
    label_entry.node.Text = warn_text(row, geom and geom.shape or resolve_shape(row))
    label_entry.node.TextColor = Tokens.color(color)
    if geom then update_world(label_entry, geom.center, true) end
    update_dot_pool(edge_pool, geom and geom.edges or nil, color)
  end, { item_sig })
end

local function weak_zone_layout(row)
  local p = row.position
  local oy = p.y + (is_finite(row.ground_offset) and row.ground_offset or 0.1)
  local r, yaw = pos_num(row.range, 2.5), is_finite(row.yaw) and row.yaw or 0
  local fx, fz, half_deg = math.sin(yaw), math.cos(yaw), pos_num(row.halfAngleDeg, 90)
  local half_rad, back_span = math.rad(half_deg), math.rad(math.max(45, 180 - half_deg) * 0.65)
  return point(p.x + fx * r * 0.65, oy, p.z + fz * r * 0.65),
    point(p.x - fx * r * 0.65, oy, p.z - fz * r * 0.65),
    arc_points({}, p.x, oy, p.z, r, yaw - half_rad, yaw + half_rad, 4),
    arc_points({}, p.x, oy, p.z, r, yaw + math.pi - back_span, yaw + math.pi + back_span, 2)
end

local function mount_weak_zone(scope, ctx, item_sig)
  local init = item_sig:now() or {}
  if not is_vec3(init.position) then return end
  local id = tostring(init.id)
  local head0, back0, head_pts0, back_pts0 = weak_zone_layout(init)
  local head_entry = create_world_label(scope, ctx, head0, "WeakZoneHead_" .. id, "⚠ 头部咬击区", COLOR.DANGER)
  local back_entry = create_world_label(scope, ctx, back0, "WeakZoneBack_" .. id, "★ 后身弱点", COLOR.REEL_FILL)
  local head_dots = create_dot_pool(scope, ctx, head_pts0, "WeakEdge_" .. id .. "_H", COLOR.DANGER)
  local back_dots = create_dot_pool(scope, ctx, back_pts0, "WeakEdge_" .. id .. "_B", COLOR.REEL_FILL)

  scope:effect("WeakZoneProjection", function(es)
    local row = es:d(item_sig) or {}
    local head_pos, back_pos, head_pts, back_pts = nil, nil, nil, nil
    if is_vec3(row.position) then
      head_pos, back_pos, head_pts, back_pts = weak_zone_layout(row)
    end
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

local function collect_warnings(es, store)
  local list, seen = {}, {}
  local function add_warnings(source)
    if type(source) ~= "table" then return end
    for _, row in pairs(source) do
      if type(row) == "table" and row.id ~= nil then
        local key = tostring(row.id)
        if not seen[key] then
          seen[key] = true
          local copy = {}
          for k, v in pairs(row) do copy[k] = v end
          copy._render_kind, copy._dock_key = "warn", "warn:" .. key
          list[#list + 1] = copy
        end
      end
    end
  end
  add_warnings(store.world_warnings and es:d(store.world_warnings))
  local combat = store.fish_combat and es:d(store.fish_combat)
  if type(combat) == "table" then
    add_warnings(combat.warnings)
    if type(combat.list) == "table" then
      for _, row in pairs(combat.list) do
        if type(row) == "table" and row.id ~= nil and row.grounded ~= false and row.phase ~= "escape" and is_vec3(row.position) then
          local wz = row.weak_zone
          if type(wz) == "table" and is_finite(wz.range) and wz.range > 0 then
            list[#list + 1] = {
              _render_kind = "weak", _dock_key = "weak:" .. tostring(row.id), id = row.id, position = row.position,
              yaw = is_finite(row.yaw) and row.yaw or 0,
              range = wz.range, halfAngleDeg = wz.half_angle_deg, ground_offset = wz.ground_offset,
            }
          end
          if row.state == "sleeping" or is_finite(row.wake_at) then
            list[#list + 1] = { _render_kind = "sleep", _dock_key = "sleep:" .. tostring(row.id), id = row.id, position = row.position }
          end
        end
      end
    end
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
