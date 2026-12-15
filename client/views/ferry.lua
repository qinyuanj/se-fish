local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local Spoke = require("common.packages.spoke.api")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local FacilityAnchor = require("client.views.facility_anchor")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")

local State = Spoke.State
local FerryView = {}

local BUBBLE_W, BUBBLE_H = 200, 56

local function get_countdown_state(ctx_or_coord, create_if_missing)
  if type(ctx_or_coord) ~= "table" then return nil end
  if type(ctx_or_coord.now) == "function" then return ctx_or_coord end
  local ui_coord = type(ctx_or_coord.ui_coord) == "table" and ctx_or_coord.ui_coord or nil
  local target = ui_coord or (ctx_or_coord.ferry_countdown ~= nil and ctx_or_coord or nil)
  if target == nil then return nil end
  if target.ferry_countdown == nil and create_if_missing then
    target.ferry_countdown = State.new("FerryView.store_countdown", false)
  end
  return target.ferry_countdown
end

--- 查询当前作用域是否正在展示渡船倒计时（供 SurvivalWeakBg 在 hint_secondary 避让防重叠）。
---@param es table|nil
---@param ctx_or_coord table|nil
---@return boolean
function FerryView.is_countdown_active(es, ctx_or_coord)
  local state = get_countdown_state(ctx_or_coord, true)
  if state == nil then return false end
  if type(es) == "table" and type(es.d) == "function" then
    return es:d(state) == true
  end
  return state:now() == true
end
local FAIL_REASONS = {
  route = "当前航线暂不可用，请稍后再试",
  ticket = "需要本区船票（本区首领信物喂钓鱼佬可换）",
  coin = "金币不够，船家不开船",
  range = "离船太远了",
  sailing = "这条航线已经在航行或倒计时了，等下一班",
  pending = "上一趟摆渡还没结清，稍后再试",
  not_aboard = "没赶上船，船票已退",
  anchor = "航班取消，船票已退",
  interrupted = "上次航班已取消，船票已退",
  mid_voyage = "中途下车（船），概不负责！已送回出发区",
  downed_evac = "乘船途中倒地，已送回出发区",
  cooldown = "操作太快了，稍后再试",
  downed = "当前状态无法登船",
  watchdog = "航行异常，船票已退",
}

local function next_ferry_seq(ctx)
  if type(ctx) == "table" then
    local coord = type(ctx.ui_coord) == "table" and ctx.ui_coord or ctx
    coord._ferry_seq = (coord._ferry_seq or 0) + 1
    return coord._ferry_seq
  end
  return 1
end

local function zone_name(route_id, action)
  local route = GameCfg.Ferry.route(route_id)
  if not route then return "目的地" end
  local zone_id = action == "Return" and route.FromZoneId or route.ToZoneId
  for _, zone in ipairs(GameCfg.Zones) do
    if zone.Id == zone_id then return zone.Name end
  end
  return zone_id
end

local function on_result(ctx, result)
  if type(result) ~= "table" then return end
  if result.ok then
    if result.action == "Board" then
      ViewUtil.notify(ctx, result.seconds == nil
        and ("已经到" .. zone_name(result.route_id) .. "了")
        or ("船票已交，" .. tostring(result.seconds) .. " 秒后开船"))
    elseif result.action == "Return" then
      ViewUtil.notify(ctx, "已经回到" .. zone_name(result.route_id, "Return") .. "，金币 -" .. tostring(result.price))
    elseif result.action == "Embark" then
      ViewUtil.notify(ctx, "已登上摆渡船")
    elseif result.action == "Dismount" then
      ViewUtil.notify(ctx, "已下船")
    end
    return
  end
  local msg = result.reason == "teleport"
    and (result.action == "Board" and "传送失败，船票已退" or "传送失败，金币已退")
    or (result.action == "Dismount" and result.reason == "not_aboard" and "你当前不在船上")
    or FAIL_REASONS[result.reason] or "摆渡暂时不可用"
  ViewUtil.notify(ctx, msg)
end

local function prune_and_select(countdowns, now)
  ---@type { route_id: string, operation: any, remaining: number }|nil
  local soonest
  for route_id, row in pairs(countdowns) do
    local remaining = row.ends_at - now
    if remaining <= 0 then
      countdowns[route_id] = nil
    elseif soonest == nil or remaining < soonest.remaining
      or (remaining == soonest.remaining and route_id < soonest.route_id) then
      soonest = { route_id = route_id, operation = row.operation, remaining = remaining }
    end
  end
  return soonest
end

local function sync_phase(view, ctx)
  local active = prune_and_select(view.countdowns, ctx.clock.now()) ~= nil
  if view.has_countdown:now() ~= active then view.has_countdown:set(active) end
  if active then view.version:set(view.version:now() + 1) end
end

local function render_label(view, ctx, label_state, label)
  local soonest = prune_and_select(view.countdowns, ctx.clock.now())
  if soonest == nil then
    if view.has_countdown:now() then view.has_countdown:set(false) end
    return
  end
  local row = view.countdowns[soonest.route_id]
  local format
  if row and row.phase == "sailing" then
    format = "前往%s航行中 %d 秒"
  elseif row and row.phase == "waiting" then
    format = "等同船乘客载入%s %d 秒"
  else
    format = "前往%s %d 秒"
  end
  local text = string.format(format, zone_name(soonest.route_id), math.ceil(soonest.remaining))
  if text ~= label_state.last_text then
    label_state.last_text = text
    label.Text = text
  end
end

local function anchor_of(anchor_name, zone_snapshot)
  local zones = type(zone_snapshot) == "table" and zone_snapshot.Zones or nil
  if type(zones) == "table" then
    local pos = zone_snapshot.AnchorPositions and zone_snapshot.AnchorPositions[anchor_name]
    if pos ~= nil then return pos end
    for _, scene in pairs(zones) do
      for _, entity in ipairs(scene and scene.Entities or {}) do
        if entity.role == "Ferry" and entity.Name == anchor_name then return entity.Position end
      end
    end
  end
  for _, zone in ipairs(GameCfg.Zones) do
    ---@cast zone table
    for _, entity in ipairs(zone.Scene and zone.Scene.Entities or {}) do
      if entity.role == "Ferry" and entity.Name == anchor_name then return entity.Position end
    end
  end
  return nil
end

-- 在船且目的区已载入时每秒上报一次；服务端只拿它缩短等待，重复上报幂等，丢包由下一秒补上。
local function report_preloaded(view, ctx)
  local services = ctx.services or {}
  if type(services.send_ferry) ~= "function" or type(services.zone_loaded) ~= "function" then return end
  local position = ctx.store.position:now()
  if not position then return end
  local arbiter = type(ctx.ui_coord) == "table" and ctx.ui_coord.interact_arbiter or nil
  local snap = services.zone_snapshot or (arbiter and arbiter:get_snapshot())
  for route_id, row in pairs(view.countdowns) do
    local route = row.operation ~= nil and row.phase ~= "sailing" and GameCfg.Ferry.route(route_id) or nil
    local point = route and route.Outbound
    if route and point then
      local dist_sq = ViewUtil.distance_sq_xz(position, anchor_of(point.AnchorName, snap))
      if dist_sq ~= nil and dist_sq <= point.BoatRange * point.BoatRange and services.zone_loaded(route.ToZoneId) then
        services.send_ferry({ action = "Preloaded", route_id = route_id, operation = row.operation })
      end
    end
  end
end

function FerryView.mount(scope, ctx)
  local has_countdown = get_countdown_state(ctx, true) or State.new("FerryView.has_countdown", false)
  has_countdown:set(false)
  ---@type { countdowns: table<string, table>, has_countdown: any, version: any }
  local view = {
    countdowns = {},
    has_countdown = has_countdown,
    version = State.new("FerryView.version", 0),
  }

  scope:subscribe(ctx.store.on_server_event, function(event)
    if type(event) ~= "table" then return end
    if event.channel == Protocol.S2C.FerryState then
      local snapshot = event.payload
      if type(snapshot) ~= "table" or type(snapshot.route_id) ~= "string" then return end
      local route_id = snapshot.route_id
      if snapshot.phase == "countdown" or snapshot.phase == "waiting" or snapshot.phase == "sailing" then
        view.countdowns[route_id] = {
          ends_at = ctx.clock.now() + (tonumber(snapshot.seconds) or 5),
          operation = snapshot.operation, phase = snapshot.phase,
        }
        sync_phase(view, ctx)
        if snapshot.phase ~= "sailing" then report_preloaded(view, ctx) end
      elseif snapshot.phase == "departed" or snapshot.phase == "cancelled" then
        local current = view.countdowns[route_id]
        if current and current.operation == snapshot.operation then
          view.countdowns[route_id] = nil
          sync_phase(view, ctx)
        end
      end
    elseif event.channel == Protocol.S2C.FerryResult then
      on_result(ctx, event.payload)
    end
  end)

  scope:phase("FerryCountdownPhase", view.has_countdown, function(ps)
    local resolution = ViewUtil.get_resolution(ctx)
    if resolution == nil then return end
    local layout = MainHudLayout.compute({ width = resolution.x, height = resolution.y })
    local pill_rect = layout.rects.hint_secondary or Layout.top_center(resolution.x, resolution.y, 84, 520, 48)
    local bg = Primitives.capsule(ps, ctx, { name = "FerryCountdownBg", rect = pill_rect, z_order = Tokens.Z.HUD_ACCENT })
    local label = Primitives.label(ps, ctx, {
      name = "FerryCountdown", parent = bg,
      rect = Layout.rect(pill_rect.w / 2, pill_rect.h / 2, pill_rect.w - 32, pill_rect.h - 8),
      text = "", font_size = Tokens.FONT_SIZE.BUTTON, bold = true, color = Tokens.COLOR.WHITE,
      outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1,
    })
    Primitives.label(ps, ctx, {
      name = "FerryCountdownWarning", parent = bg,
      rect = Layout.rect(pill_rect.w / 2, -16, pill_rect.w, 24),
      text = "中途下车（船），概不负责！", font_size = Tokens.FONT_SIZE.CAPTION, bold = true,
      color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1,
    })
    Controls.button(ps, ctx, {
      name = "BtnFerryDismount", parent = bg,
      rect = Layout.rect(pill_rect.w / 2, pill_rect.h + 28, 128, 40),
      text = "下船", variant = "danger", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
      on_click = function()
        local services = ctx.services or {}
        local soonest = prune_and_select(view.countdowns, ctx.clock.now())
        if soonest and type(services.send_ferry) == "function" then
          services.send_ferry({
            action = "Dismount", route_id = soonest.route_id, seq = next_ferry_seq(ctx),
          })
        end
      end,
    })
    local label_state = { last_text = nil }
    ps:effect("FerryCountdownText", function(es) es:d(view.version); render_label(view, ctx, label_state, label) end)
    ps:subscribe(ctx.clock.on_second, function() render_label(view, ctx, label_state, label) end)
  end)

  scope:phase("FerryPreloadPhase", view.has_countdown, function(ps)
    ps:subscribe(ctx.clock.on_second, function() report_preloaded(view, ctx) end)
  end)

  scope:on_cleanup(function()
    view.countdowns = {}
    view.has_countdown:set(false)
  end)
end

function FerryView.spec()
  return ViewUtil.hud_spec("Ferry", FerryView.mount)
end

function FerryView.legs_spec(options)
  options = type(options) == "table" and options or {}
  return {
    items = function(es, store, ctx)
      local arbiter = type(ctx) == "table" and type(ctx.ui_coord) == "table" and ctx.ui_coord.interact_arbiter or nil
      if arbiter then arbiter:watch(es) end
      local position, character = es:d(store.position), es:d(store.local_character)
      if not position then return {} end
      local snap = options.zone_snapshot or (ctx and ctx.services and ctx.services.zone_snapshot)
        or (arbiter and arbiter:get_snapshot())
      local list = {}
      for index, route in ipairs(GameCfg.Ferry.Routes) do
        for _, leg in ipairs({
          { point = route.Outbound, action = "Board", text = InteractPromptArbiter.facility_prompt("ferry") },
          { point = route.Return, action = "Return", text = InteractPromptArbiter.facility_prompt("ferry_return") },
        }) do
          local point = leg.point
          local center = anchor_of(point.AnchorName, snap)
          if center ~= nil and FacilityAnchor.in_range(position, character, center, point.Radius)
            and (not arbiter or arbiter:is_exclusive(position, character, point.AnchorName, snap)) then
            list[#list + 1] = {
              key = "ferry:" .. index .. ":" .. leg.action, route_id = route.Id,
              action = leg.action, text = leg.text, point = point, center = center,
            }
          end
        end
      end
      return list
    end,
    key_of = function(item) return item.key end,
    mount = function(scope, ctx, item_signal, key)
      local item = item_signal:now()
      local center = item.center
      local position = Vector3.New(center.x, center.y + item.point.BubbleHeight, center.z)
      local services = ctx.services or {}
      local create_at = services.create_scene_node_at or services.create_scene_node
      local parent = nil
      if type(create_at) == "function" then
        parent = create_at(position, "FerryLeg:" .. key)
        ctx.own_node(scope, parent)
      end
      Controls.button(scope, ctx, {
        name = "BtnFerry" .. item.point.AnchorName, parent = parent,
        rect = Layout.rect(BUBBLE_W / 2, BUBBLE_H / 2, BUBBLE_W, BUBBLE_H),
        text = item.text, variant = "gold", font_size = Tokens.FONT_SIZE.BUTTON, z_order = 1,
        on_click = function()
          if type(services.send_ferry) == "function" then
            services.send_ferry({ action = item.action, route_id = item.route_id, seq = next_ferry_seq(ctx) })
          end
        end,
      })
      if item.action == "Board" then
        Controls.button(scope, ctx, {
          name = "BtnFerryEmbark" .. item.point.AnchorName, parent = parent,
          rect = Layout.rect(BUBBLE_W / 2, -BUBBLE_H * 0.55, 132, 44),
          text = "上船", variant = "secondary", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 1,
          on_click = function()
            if type(services.send_ferry) == "function" then
              services.send_ferry({ action = "Embark", route_id = item.route_id, seq = next_ferry_seq(ctx) })
            end
          end,
        })
      end
    end,
  }
end

return FerryView
