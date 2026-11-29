-- 活鱼战斗血条、精英/首领逃跑倒计时条、世界空间招式预警与鳄雀鳝弱点边界（L2 client.views）。
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")

local FishCombatView = {}

local CARD_W, CARD_GAP, BAR_H, FLEE_H, TAG_H, TOP_Y_OFF = 280, 16, 32, 24, 24, 160
local DOT_SZ, LBL_W, LBL_H, FALLBACK_Y_OFF = 28, 240, 36, 108
local COL_FRIENDLY = { 84, 224, 255, 255 }
local COL_SLEEP = { 140, 212, 255, 255 }
local COL_BACK = Tokens.COLOR.REEL_FILL

local TITLES = {
  discharge = "放电", bossDischarge = "放电", bite = "头部追咬", claw = "蟹钳攻击",
  tail = "甩尾", rain = "雨云", dive = "高空俯冲", jab = "前方乱刺", pinch = "正面双击",
  charge = "直线冲撞", spin = "旋转攻击", jump = "高跃落点", roar = "虎啸",
  stomp = "跺脚", bossStomp = "跺脚", breath = "原子吐息", bossBreath = "原子吐息",
  playerBreath = "原子吐息走廊", airDive = "高空俯冲", airThrow = "空中投掷",
  mosasaurLeap = "跃起砸击", mosasaurHead = "落地甩头",
}

local function fin(v) return type(v) == "number" and v == v and math.abs(v) < math.huge end
local function pt(x, y, z) return { x = x, y = y, z = z } end
local function vec3_ok(v) return type(v) == "table" and fin(v.x) and fin(v.y) and fin(v.z) end
local function v3(x, y, z) return (Vector3 and Vector3.New) and Vector3.New(x, y, z) or pt(x, y, z) end
local function pct_of(v, maxv) return (fin(maxv) and maxv > 0) and math.max(0, math.min(100, (fin(v) and v or 0) * 100 / maxv)) or 0 end

local function rows_of(snapshot, key)
  local list = {}
  if type(snapshot) ~= "table" then return list end
  local src = type(snapshot[key]) == "table" and snapshot[key] or (key == "list" and snapshot or nil)
  if type(src) ~= "table" then return list end
  for _, row in pairs(src) do
    if type(row) == "table" and row.id ~= nil then list[#list + 1] = row end
  end
  table.sort(list, function(a, b) return tostring(a.id) < tostring(b.id) end)
  for i, row in ipairs(list) do
    local c = {}
    for k, v in pairs(row) do c[k] = v end
    c._slot_index, c._slot_total = i, #list
    list[i] = c
  end
  return list
end

local function flee_info(row, now)
  local raw = math.max(0, (row.flee_at or 0) - (now or 0))
  local sec = math.max(0, math.ceil(raw - 1e-9))
  return pct_of(raw, row.flee_sec), "逃跑 " .. tostring(sec) .. "秒"
end

local function tag_text(row, now)
  if fin(row.wake_at) and fin(now) then
    return "睡眠 " .. tostring(math.max(0, math.ceil(row.wake_at - now - 1e-9))) .. "秒"
  end
  return tostring(row.label)
end

local function slot_x(res_w, idx, total)
  local n = math.max(1, total or 1)
  local left = (res_w - (n * CARD_W + (n - 1) * CARD_GAP)) / 2 + ((idx or 1) - 1) * (CARD_W + CARD_GAP)
  return Layout.snap4(left + CARD_W / 2)
end

local function make_bar(scope, ctx, bg_name, bar_name, r, color, pct)
  local bg = Primitives.image(scope, ctx, {
    name = bg_name, rect = r, image = Tokens.ASSET.BAR_BG,
    color = Tokens.COLOR.HUD_BAR_BG, opacity = Tokens.OPACITY.SOLID, z_order = Tokens.Z.HUD_BG,
  })
  local fill = ctx.create_node(scope, "EUILoadingBar", {
    Name = bar_name, Parent = bg, Position = Tokens.vec2(r.w / 2, r.h / 2),
    Size = Tokens.vec2(math.max(4, r.w - 8), math.max(4, r.h - 8)),
    Image = Tokens.ASSET.BAR_FILL, Direction = 0, Percent = pct, Visible = true, LocalZOrder = 1,
  })
  fill.Percent, fill.Color = pct, Tokens.color(color)
  fill.TouchEnabled, fill.SwallowTouchEnabled = false, false
  return fill
end

local function hud_label(scope, ctx, name, r, text, size, bold, color)
  return Primitives.label(scope, ctx, {
    name = name, rect = r, text = text, font_size = size, bold = bold, color = color,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_CONTENT,
  })
end

function FishCombatView.bar_spec()
  return {
    items = function(es, store) return rows_of(es:d(store.fish_combat), "list") end,
    key_of = function(item) return "fish:" .. tostring(item.id) end,
    mount = function(scope, ctx, item_signal)
      scope:effect("FishBar", function(es)
        local row = es:d(item_signal) or {}
        local id = tostring(row.id)
        local res = Primitives.resolution(ctx) or { x = 1920, y = 1080 }
        local cx = slot_x(res.x, row._slot_index, row._slot_total)
        local top_y = Layout.snap4(res.y - TOP_Y_OFF)
        local hp_rect = Layout.rect(cx, top_y - BAR_H / 2, CARD_W, BAR_H)
        local hp, max_hp = row.health or 0, row.max_health or row.health or 0
        local hp_text = tostring(row.name or row.fishId or "鱼") .. " " .. tostring(hp) .. "/" .. tostring(max_hp)

        make_bar(es, ctx, "FishHpBg_" .. id, "FishHpBar_" .. id, hp_rect, Tokens.COLOR.HEALTH, pct_of(hp, max_hp))
        hud_label(es, ctx, "FishBar_" .. id, hp_rect, hp_text, Tokens.FONT_SIZE.BODY, true, Tokens.COLOR.WHITE)

        local y_bot = top_y - BAR_H
        local now0 = ctx.clock and ctx.clock.now and ctx.clock.now() or 0
        local has_flee = fin(row.flee_at) and fin(row.flee_sec) and row.flee_sec > 0
        ---@type any, any
        local flee_bar, flee_lbl = nil, nil
        if has_flee then
          local fr = Layout.rect(cx, y_bot - Tokens.SPACE.XS - FLEE_H / 2, CARD_W, FLEE_H)
          local fp, ft = flee_info(row, now0)
          flee_bar = make_bar(es, ctx, "FishFleeBg_" .. id, "FishFleeBar_" .. id, fr, Tokens.COLOR.HUNGER, fp)
          flee_lbl = hud_label(es, ctx, "FishFleeText_" .. id, fr, ft, Tokens.FONT_SIZE.MICRO, true, Tokens.COLOR.WHITE)
          y_bot = y_bot - Tokens.SPACE.XS - FLEE_H
        end

        ---@type any
        local tag_lbl = nil
        if row.label ~= nil then
          local tr = Layout.rect(cx, y_bot - Tokens.SPACE.XS - TAG_H / 2, CARD_W, TAG_H)
          tag_lbl = hud_label(es, ctx, "FishTag_" .. id, tr, tag_text(row, now0), Tokens.FONT_SIZE.CAPTION, false, Tokens.COLOR.TEXT_GOLD)
        end

        if (has_flee or fin(row.wake_at)) and ctx.clock then
          local function tick()
            local now = ctx.clock.now()
            if flee_bar and flee_lbl then
              local fp, ft = flee_info(row, now)
              flee_bar.Percent, flee_lbl.Text = fp, ft
            end
            if tag_lbl and fin(row.wake_at) then tag_lbl.Text = tag_text(row, now) end
          end
          es:effect("FishFleeClock", function(cs) cs:d(ctx.clock.second); tick() end)
          if ctx.clock.on_frame then es:subscribe(ctx.clock.on_frame, tick) end
        end
      end, { item_signal })
    end,
  }
end

-- ===== 世界空间招式预警、鳄雀鳝头尾弱点边界与睡眠提示 =====

local function resolve_shape(item)
  if item.shape == "circle" or item.shape == "line" or item.shape == "cone" then return item.shape end
  if fin(item.halfAngleDeg) and item.halfAngleDeg >= 179 then return "circle" end
  local mv = item.move or item.notice or item.kind
  if mv == "jump" or mv == "discharge" or mv == "bossDischarge" or mv == "spin" or mv == "stomp" or mv == "bossStomp" then return "circle" end
  if mv == "breath" or mv == "bossBreath" or mv == "playerBreath" or mv == "charge" then return "line" end
  return "cone"
end

local function warn_text(item, shape)
  local key = item.move or item.notice or item.kind
  local title = (type(key) == "string" and TITLES[key]) or "范围预警"
  local pre = (item.move == "playerBreath" or item.notice == "playerBreath") and "★ " or "⚠ "
  if not fin(item.range) or item.range <= 0 then return pre .. title end
  local r = math.floor(item.range * 10 + 0.5) / 10
  local ds = (r == math.floor(r) and tostring(math.floor(r)) or tostring(r)) .. "m"
  return pre .. title .. (shape == "circle" and " R=" or " ") .. ds
end

local function warn_geometry(item)
  if type(item) ~= "table" or not vec3_ok(item.position) then return nil end
  local p = item.position
  local oy = p.y + 0.1
  local shape = resolve_shape(item)
  local range = (fin(item.range) and item.range > 0) and item.range or 3
  local yaw = fin(item.yaw) and item.yaw or 0
  local fx, fz = math.sin(yaw), math.cos(yaw)
  local edges = {}

  if shape == "circle" then
    for i = 0, 7 do
      local th = i * math.pi / 4
      edges[#edges + 1] = pt(p.x + math.cos(th) * range, oy, p.z + math.sin(th) * range)
    end
    return { shape = "circle", center = pt(p.x, oy, p.z), edges = edges }
  end

  if shape == "line" then
    local len = range
    if vec3_ok(item.landingPoint) then
      local dx, dz = item.landingPoint.x - p.x, item.landingPoint.z - p.z
      local d = math.sqrt(dx * dx + dz * dz)
      if d > 1e-4 then fx, fz, len = dx / d, dz / d, d end
    end
    local rx, rz = fz, -fx
    local hw = (fin(item.width) and item.width > 0) and item.width or 2
    local steps = math.max(3, math.min(6, math.ceil(len / 5) + 1))
    for i = 0, steps - 1 do
      local t = i / (steps - 1)
      local bx, bz = p.x + fx * len * t, p.z + fz * len * t
      edges[#edges + 1] = pt(bx - rx * hw, oy, bz - rz * hw)
      edges[#edges + 1] = pt(bx + rx * hw, oy, bz + rz * hw)
      if i == 0 or i == steps - 1 then edges[#edges + 1] = pt(bx, oy, bz) end
    end
    return { shape = "line", center = pt(p.x + fx * len * 0.5, oy, p.z + fz * len * 0.5), edges = edges }
  end

  local hrad = math.rad((fin(item.halfAngleDeg) and item.halfAngleDeg > 0) and item.halfAngleDeg or 60)
  local la, ra = yaw - hrad, yaw + hrad
  edges[1] = pt(p.x + math.sin(la) * range * 0.5, oy, p.z + math.cos(la) * range * 0.5)
  edges[2] = pt(p.x + math.sin(ra) * range * 0.5, oy, p.z + math.cos(ra) * range * 0.5)
  for i = 0, 4 do
    local a = la + (ra - la) * (i / 4)
    edges[#edges + 1] = pt(p.x + math.sin(a) * range, oy, p.z + math.cos(a) * range)
  end
  return { shape = "cone", center = pt(p.x + fx * range * 0.55, oy, p.z + fz * range * 0.55), edges = edges }
end

local function scene_parent_at(scope, ctx, pos, name)
  local fn = type(ctx) == "table" and ctx.services and ctx.services.create_scene_node_at
  if type(fn) ~= "function" or not vec3_ok(pos) then return nil end
  local ok, node = pcall(fn, v3(pos.x, pos.y, pos.z), name)
  if ok and node then ctx.own_node(scope, node); return node end
  return nil
end

local function world_dot(scope, ctx, pos, name, color, idx)
  local par = scene_parent_at(scope, ctx, pos, "Scene_" .. name)
  local r = par and Layout.rect(0, 0, DOT_SZ, DOT_SZ) or Layout.rect(Layout.snap4(64 + idx * 32), 1016, DOT_SZ, DOT_SZ)
  local dot = Primitives.image(scope, ctx, {
    name = name, parent = par, rect = r, image = Tokens.ASSET.CIRCLE,
    color = color, opacity = 0.85, z_order = Tokens.Z.HUD_FLASH, visible = true,
  })
  Primitives.safe_write(dot, "WorldPosition", pt(pos.x, pos.y, pos.z))
end

local function world_lbl(scope, ctx, pos, name, text, color, scene_name)
  local par = scene_parent_at(scope, ctx, pos, scene_name or ("Scene_" .. name))
  local res = Primitives.resolution(ctx) or { x = 1920, y = 1080 }
  local r = par and Layout.rect(0, 0, LBL_W, LBL_H) or Layout.rect(Layout.snap4(res.x / 2), Layout.snap4(res.y - FALLBACK_Y_OFF), LBL_W, LBL_H)
  local lbl = Primitives.label(scope, ctx, {
    name = name, parent = par, rect = r, text = text, font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = color, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_FLASH,
  })
  if vec3_ok(pos) then Primitives.safe_write(lbl, "WorldPosition", pt(pos.x, pos.y, pos.z)) end
  return lbl, par
end

local function mount_warning(scope, ctx, item_sig)
  local init = item_sig:now() or {}
  local id = tostring(init.id)
  local g0 = warn_geometry(init)
  local s0 = g0 and g0.shape or resolve_shape(init)
  local c0 = (init.move == "playerBreath" or init.notice == "playerBreath") and COL_FRIENDLY or Tokens.COLOR.DANGER
  local lbl, par = world_lbl(scope, ctx, g0 and g0.center, "FishWarn_" .. id, warn_text(init, s0), c0, "SceneWarn_" .. id)

  scope:effect("WorldWarnProjection", function(es)
    local row = es:d(item_sig) or {}
    local g = warn_geometry(row)
    local sh = g and g.shape or resolve_shape(row)
    local col = (row.move == "playerBreath" or row.notice == "playerBreath") and COL_FRIENDLY or Tokens.COLOR.DANGER
    lbl.Text, lbl.TextColor = warn_text(row, sh), Tokens.color(col)
    if g then
      if par then Primitives.safe_write(par, "Position", v3(g.center.x, g.center.y, g.center.z)) end
      Primitives.safe_write(lbl, "WorldPosition", pt(g.center.x, g.center.y, g.center.z))
      for i, ep in ipairs(g.edges) do world_dot(es, ctx, ep, "WarnEdge_" .. id .. "_" .. tostring(i), col, i) end
    end
  end, { item_sig })
end

local function mount_weak_zone(scope, ctx, item_sig)
  scope:effect("WeakZoneProjection", function(es)
    local row = es:d(item_sig) or {}
    if not vec3_ok(row.position) then return end
    local p, id = row.position, tostring(row.id)
    local oy = p.y + (fin(row.ground_offset) and row.ground_offset or 0.1)
    local r = (fin(row.range) and row.range > 0) and row.range or 2.5
    local yaw = fin(row.yaw) and row.yaw or 0
    local fx, fz = math.sin(yaw), math.cos(yaw)
    local hd = (fin(row.halfAngleDeg) and row.halfAngleDeg > 0) and row.halfAngleDeg or 90
    local hr = math.rad(hd)
    world_lbl(es, ctx, pt(p.x + fx * r * 0.65, oy, p.z + fz * r * 0.65), "WeakZoneHead_" .. id, "⚠ 头部咬击区", Tokens.COLOR.DANGER)
    world_lbl(es, ctx, pt(p.x - fx * r * 0.65, oy, p.z - fz * r * 0.65), "WeakZoneBack_" .. id, "★ 后身弱点", COL_BACK)
    for i = 0, 4 do
      local a = (yaw - hr) + (2 * hr) * (i / 4)
      world_dot(es, ctx, pt(p.x + math.sin(a) * r, oy, p.z + math.cos(a) * r), "WeakEdge_" .. id .. "_H" .. tostring(i + 1), Tokens.COLOR.DANGER, i + 1)
    end
    local by, bs = yaw + math.pi, math.rad(math.max(45, 180 - hd) * 0.65)
    for i = 0, 2 do
      local a = (by - bs) + (2 * bs) * (i / 2)
      world_dot(es, ctx, pt(p.x + math.sin(a) * r, oy, p.z + math.cos(a) * r), "WeakEdge_" .. id .. "_B" .. tostring(i + 1), COL_BACK, i + 9)
    end
  end, { item_sig })
end

local function collect_warnings(es, store)
  local list, seen = {}, {}
  local function push_copy(src, rk, dk)
    local c = {}
    for k, v in pairs(src) do c[k] = v end
    c._rk, c._dk = rk, dk
    list[#list + 1] = c
  end
  local ww = store.world_warnings and es:d(store.world_warnings)
  if type(ww) == "table" then
    for _, e in pairs(ww) do
      if type(e) == "table" and e.id ~= nil then
        seen[tostring(e.id)] = true
        push_copy(e, "warn", "warn:" .. tostring(e.id))
      end
    end
  end
  local cb = store.fish_combat and es:d(store.fish_combat)
  if type(cb) == "table" then
    if type(cb.warnings) == "table" then
      for _, r in pairs(cb.warnings) do
        if type(r) == "table" and r.id ~= nil and not seen[tostring(r.id)] then
          seen[tostring(r.id)] = true
          push_copy(r, "warn", "warn:" .. tostring(r.id))
        end
      end
    end
    if type(cb.list) == "table" then
      for _, r in pairs(cb.list) do
        if type(r) == "table" and r.id ~= nil and r.grounded ~= false and r.phase ~= "escape" and vec3_ok(r.position) then
          local wz = r.weak_zone
          if type(wz) == "table" and fin(wz.range) and wz.range > 0 then
            list[#list + 1] = {
              _rk = "weak", _dk = "weak:" .. tostring(r.id), id = r.id, position = r.position,
              yaw = fin(r.yaw) and r.yaw or 0, range = wz.range, halfAngleDeg = wz.half_angle_deg, ground_offset = wz.ground_offset,
            }
          end
          if r.state == "sleeping" or fin(r.wake_at) then
            list[#list + 1] = { _rk = "sleep", _dk = "sleep:" .. tostring(r.id), id = r.id, position = r.position }
          end
        end
      end
    end
  end
  table.sort(list, function(a, b) return a._dk < b._dk end)
  return list
end

function FishCombatView.warning_spec()
  return {
    items = collect_warnings,
    key_of = function(item) return item._dk end,
    mount = function(scope, ctx, item_sig)
      local rk = (item_sig:now() or {})._rk
      if rk == "weak" then
        mount_weak_zone(scope, ctx, item_sig)
      elseif rk == "sleep" then
        scope:effect("SleepZoneProjection", function(es)
          local r = es:d(item_sig) or {}
          if vec3_ok(r.position) then
            world_lbl(es, ctx, { x = r.position.x, y = r.position.y + 1.8, z = r.position.z }, "SleepZone_" .. tostring(r.id), "睡眠 · 安全输出", COL_SLEEP)
          end
        end, { item_sig })
      else
        mount_warning(scope, ctx, item_sig)
      end
    end,
  }
end

return FishCombatView
