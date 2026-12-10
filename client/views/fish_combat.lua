-- 活鱼战斗血条、逃跑倒计时、招式预警与弱点边界（L2 client.views）。
local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local WarnGeometry = require("client.views.fish_warning_geometry")

local FishCombatView = {}

local COLOR = Tokens.COLOR
local update_world, progress_bar = Primitives.update_world_node, Primitives.progress_bar
local CARD_W, CARD_GAP, BAR_H, FLEE_H, TAG_H, TOP_Y_OFF = 280, 16, 32, 24, 24, 160
local DOT_RECT, LABEL_RECT = Layout.rect(0, 0, 28, 28), Layout.rect(0, 0, 240, 36)

local MOVE_TITLES = {
  discharge = "放电", bossDischarge = "放电", spin = "旋转攻击", jump = "高跃落点",
  stomp = "跺脚", bossStomp = "跺脚", breath = "原子吐息", bossBreath = "原子吐息",
  playerBreath = "原子吐息走廊", charge = "直线冲撞", bite = "头部追咬", claw = "蟹钳攻击",
  tail = "甩尾", rain = "雨云", dive = "高空俯冲", jab = "前方乱刺", pinch = "正面双击",
  roar = "虎啸", airDive = "高空俯冲", airThrow = "空中投掷", mosasaurLeap = "跃起砸击", mosasaurHead = "落地甩头",
  swing = "挥击", sweep = "横扫",
}
local MOVE_SHAPES = {
  discharge = "circle", bossDischarge = "circle", spin = "circle", jump = "circle", stomp = "circle", bossStomp = "circle",
  breath = "line", bossBreath = "line", playerBreath = "line", charge = "line",
}
local VALID_SHAPES = { circle = true, line = true, cone = true }

local function is_finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function is_vec3(value)
  return type(value) == "table" and is_finite(value.x) and is_finite(value.y) and is_finite(value.z)
end

local function clock_now(ctx)
  return ctx.clock and ctx.clock.now and ctx.clock.now() or 0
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

local function rows_of(snapshot)
  local list = {}
  local source = type(snapshot) == "table" and (type(snapshot.list) == "table" and snapshot.list or snapshot) or nil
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

local function has_flee(row)
  return is_finite(row.flee_at) and is_finite(row.flee_sec) and row.flee_sec > 0
end

local function bar_layout(ctx, row)
  local res = Primitives.resolution(ctx) or { x = 1920, y = 1080 }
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
        local hp, max_hp = row.health or 0, row.max_health or (row.health or 0)
        progress_bar(scope, ctx, hp_entry, {
          rect = (bar_layout(ctx, row)), percent = percent_of(hp, max_hp),
          text = tostring(row.name or row.fishId or "鱼") .. " " .. tostring(hp) .. "/" .. tostring(max_hp),
        })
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
            local rem = math.max(0, (row.flee_at or 0) - clock_now(ctx))
            progress_bar(ps, ctx, flee_entry, {
              rect = flee_rect, percent = percent_of(rem, row.flee_sec),
              text = "逃跑 " .. tostring(math.max(0, math.ceil(rem - 1e-9))) .. "秒",
            })
          end
        end)
      end)

      local tag_on = scope:memo("HasTag", function(ms)
        local row = ms:d(item_signal) or {}
        return row.label ~= nil or is_finite(row.wake_at)
      end)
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
          local now = clock_now(ctx)
          local status_prefix = (row.state == "stunned" or row.label == "眩晕") and "眩晕" or "睡眠"
          tag_label.Text = (is_finite(row.wake_at) and is_finite(now))
            and (status_prefix .. " " .. tostring(math.max(0, math.ceil(row.wake_at - now - 1e-9))) .. "秒")
            or (MOVE_TITLES[row.label] or tostring(row.label))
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

local function warn_color(item)
  return (item.move == "playerBreath" or item.notice == "playerBreath") and COLOR.FRIENDLY_CYAN or COLOR.DANGER
end

local function warn_text(item, shape)
  local head = MOVE_TITLES[item.move or item.notice or item.kind] or "范围预警"
  local range = item.range
  if not is_finite(range) or range <= 0 then return head end
  local rounded = math.floor(range * 10 + 0.5) / 10
  local dist = (rounded == math.floor(rounded) and math.floor(rounded) or tostring(rounded)) .. "m"
  return head .. (shape == "circle" and " R=" or " ") .. dist
end

local function warn_geometry(item)
  if type(item) ~= "table" or not is_vec3(item.position) then return nil end
  return WarnGeometry.warn(item, resolve_shape(item))
end

local function create_world_label(scope, ctx, pos, name, text, color, scene_name)
  if not is_vec3(pos) then return nil end
  local scene = Primitives.scene_node_at(scope, ctx, pos, scene_name or ("Scene_" .. name))
  if scene == nil then return nil end
  local entry = {
    scene = scene,
    node = Primitives.label(scope, ctx, {
      name = name, parent = scene, rect = LABEL_RECT, text = text, font_size = Tokens.FONT_SIZE.BODY, bold = true,
      color = color, outline = true, outline_color = COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_FLASH,
    }),
  }
  update_world(entry, pos, true)
  return entry
end

local function create_dot_pool(scope, ctx, points, prefix, color)
  local pool = {}
  for i, pos in ipairs(points or {}) do
    local name = prefix .. tostring(i)
    local scene = Primitives.scene_node_at(scope, ctx, pos, "Scene_" .. name)
    if scene then
      local entry = {
        scene = scene,
        node = Primitives.image(scope, ctx, {
          name = name, parent = scene, rect = DOT_RECT,
          image = Tokens.ASSET.CIRCLE, color = color, opacity = 0.85, z_order = Tokens.Z.HUD_FLASH, visible = true,
        }),
      }
      update_world(entry, pos, true)
      pool[i] = entry
    end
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
  local label_entry = create_world_label(scope, ctx, geom0 and geom0.center,
    "FishWarn_" .. id, warn_text(init, geom0 and geom0.shape or resolve_shape(init)), warn_color(init), "SceneWarn_" .. id)

  if label_entry then
    scope:effect("WorldWarnLabel", function(es)
      local row = es:d(item_sig) or {}
      local geom = warn_geometry(row)
      label_entry.node.Text = warn_text(row, geom and geom.shape or resolve_shape(row))
      label_entry.node.TextColor = Tokens.color(warn_color(row))
      update_world(label_entry, geom and geom.center or nil, geom ~= nil)
    end, { item_sig })
  end

  local edge_count = scope:memo("WarnEdgeCount", function(ms)
    local geom = warn_geometry(ms:d(item_sig) or {})
    return geom and #geom.edges or 0
  end)
  scope:effect("WarnEdgePool", function(ps)
    if ps:d(edge_count) <= 0 then return end
    local r0 = item_sig:now() or {}
    local g0 = warn_geometry(r0)
    if not g0 then return end
    local edge_pool = create_dot_pool(ps, ctx, g0.edges, "WarnEdge_" .. id .. "_", warn_color(r0))
    ps:effect("WorldWarnDots", function(ds)
      local row = ds:d(item_sig) or {}
      local geom = warn_geometry(row)
      update_dot_pool(edge_pool, geom and geom.edges or nil, warn_color(row))
    end, { item_sig })
  end, { edge_count })
end

local function mount_weak_zone(scope, ctx, item_sig)
  local init = item_sig:now() or {}
  local head0, back0, head_pts0, back_pts0 = WarnGeometry.weak_zone(init)
  if not head0 then return end
  local id = tostring(init.id)
  local head_entry = create_world_label(scope, ctx, head0, "WeakZoneHead_" .. id, "头部咬击区", COLOR.DANGER)
  local back_entry = create_world_label(scope, ctx, back0, "WeakZoneBack_" .. id, "后身弱点", COLOR.REEL_FILL)
  local head_dots = create_dot_pool(scope, ctx, head_pts0, "WeakEdge_" .. id .. "_H", COLOR.DANGER)
  local back_dots = create_dot_pool(scope, ctx, back_pts0, "WeakEdge_" .. id .. "_B", COLOR.REEL_FILL)
  if not head_entry and not back_entry and #head_dots == 0 and #back_dots == 0 then return end

  scope:effect("WeakZoneProjection", function(es)
    local head_pos, back_pos, head_pts, back_pts = WarnGeometry.weak_zone(es:d(item_sig) or {})
    update_world(head_entry, head_pos, head_pos ~= nil)
    update_world(back_entry, back_pos, back_pos ~= nil)
    update_dot_pool(head_dots, head_pts, COLOR.DANGER)
    update_dot_pool(back_dots, back_pts, COLOR.REEL_FILL)
  end, { item_sig })
end

local function safe_window_text(row)
  return (row.state == "stunned" or row.label == "眩晕") and "眩晕 · 安全输出" or "睡眠 · 安全输出"
end

local function mount_sleep_zone(scope, ctx, item_sig)
  local init = item_sig:now() or {}
  if not is_vec3(init.position) then return end
  local entry = create_world_label(
    scope, ctx, { x = init.position.x, y = init.position.y + 1.8, z = init.position.z },
    "SleepZone_" .. tostring(init.id), safe_window_text(init), COLOR.SLEEP_ICE
  )
  if not entry then return end
  scope:effect("SleepZoneProjection", function(es)
    local row = es:d(item_sig) or {}
    entry.node.Text = safe_window_text(row)
    local pos = is_vec3(row.position) and { x = row.position.x, y = row.position.y + 1.8, z = row.position.z } or nil
    update_world(entry, pos, pos ~= nil)
  end, { item_sig })
end

local function resolve_zone_by_pos(pos, zone_snapshot)
  if not is_vec3(pos) or type(zone_snapshot) ~= "table" then return nil end
  for _, zone in ipairs(GameCfg.Zones) do
    local scene = GameCfg.zone_scene(zone.Id, zone_snapshot)
    local bounds = type(scene) == "table" and scene.Boundary or nil
    if type(bounds) == "table"
      and is_finite(bounds.MinX) and is_finite(bounds.MaxX)
      and is_finite(bounds.MinZ) and is_finite(bounds.MaxZ)
      and pos.x >= bounds.MinX and pos.x <= bounds.MaxX
      and pos.z >= bounds.MinZ and pos.z <= bounds.MaxZ then
      return zone.Id
    end
  end
  return nil
end

local function non_empty_string(value)
  return type(value) == "string" and value ~= "" and value or nil
end

local function resolve_item_zone(item, zone_snapshot, fish_zones)
  local by_pos = resolve_zone_by_pos(item.position, zone_snapshot)
  if by_pos then return by_pos end
  local explicit = non_empty_string(item.zoneId) or non_empty_string(item.zone_id)
  if explicit then return explicit end
  if fish_zones and item.id ~= nil then
    local mapped = fish_zones[tostring(item.id)]
    if mapped then return mapped end
  end
  local species = type(item.fishId) == "string" and GameCfg.Fish[item.fishId] or nil
  return type(species) == "table" and non_empty_string(species.ZoneId) or nil
end

local function is_zone_present(item, zone_loaded_fn, zone_snapshot, fish_zones)
  if zone_loaded_fn == nil then return true end
  local zone_id = resolve_item_zone(item, zone_snapshot, fish_zones)
  if zone_id == nil then return true end
  local ok, loaded = pcall(zone_loaded_fn, zone_id)
  return ok and loaded == true
end

local function add_warnings(list, seen, source, zone_loaded_fn, zone_snapshot, fish_zones)
  if type(source) ~= "table" then return end
  for _, row in pairs(source) do
    if type(row) == "table" and row.id ~= nil and is_vec3(row.position)
      and is_zone_present(row, zone_loaded_fn, zone_snapshot, fish_zones) then
      local key = tostring(row.id)
      if not seen[key] then
        seen[key] = true
        local copy = copy_row(row)
        copy._render_kind, copy._dock_key = "warn", "warn:" .. key
        list[#list + 1] = copy
      end
    end
  end
end

local function collect_warnings(es, store, ctx)
  local services = type(ctx) == "table" and ctx.services or nil
  local zone_loaded_fn = type(services) == "table" and type(services.zone_loaded) == "function"
    and services.zone_loaded or nil
  local zone_snapshot = type(services) == "table" and services.zone_snapshot or nil
  if zone_loaded_fn ~= nil then
    if store.zone_id then es:d(store.zone_id) end
    local clock = (type(ctx) == "table" and ctx.clock) or store.clock
    if type(clock) == "table" and clock.second then es:d(clock.second) end
  end

  local world_warnings = store.world_warnings and es:d(store.world_warnings)
  local combat = store.fish_combat and es:d(store.fish_combat)
  local fish_zones = nil
  if zone_loaded_fn ~= nil and type(combat) == "table" and type(combat.list) == "table" then
    fish_zones = {}
    for _, row in pairs(combat.list) do
      if type(row) == "table" and row.id ~= nil then
        local z = resolve_item_zone(row, zone_snapshot, nil)
        if z then fish_zones[tostring(row.id)] = z end
      end
    end
  end

  local list, seen = {}, {}
  add_warnings(list, seen, world_warnings, zone_loaded_fn, zone_snapshot, fish_zones)
  if type(combat) == "table" then
    add_warnings(list, seen, combat.warnings, zone_loaded_fn, zone_snapshot, fish_zones)
    for _, row in pairs(combat.list or {}) do
      if type(row) == "table" and row.id ~= nil and row.grounded ~= false
        and row.phase ~= "escape" and is_vec3(row.position)
        and is_zone_present(row, zone_loaded_fn, zone_snapshot, fish_zones) then
        local id, wz = tostring(row.id), row.weak_zone
        if type(wz) == "table" and is_finite(wz.range) and wz.range > 0 then
          list[#list + 1] = {
            _render_kind = "weak", _dock_key = "weak:" .. id, id = row.id, position = row.position,
            yaw = is_finite(row.yaw) and row.yaw or 0,
            range = wz.range, halfAngleDeg = wz.half_angle_deg, ground_offset = wz.ground_offset,
          }
        end
        if row.state == "sleeping" or row.state == "stunned" or is_finite(row.wake_at) then
          list[#list + 1] = {
            _render_kind = "sleep", _dock_key = "sleep:" .. id,
            id = row.id, position = row.position, state = row.state, label = row.label,
          }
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
