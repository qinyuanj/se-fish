local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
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
local FerryCopy = require("client.views.ferry_copy")

local State = Spoke.State
local Phase = FerryVehicleRules.Phase
local FerryView = {}

local BUBBLE_W, BUBBLE_H = 260, 56

-- 按 zone_snapshot 弱键缓存各去程航线的停泊甲板计划，避免移动热路径重复规划。
local route_plans_by_snap = setmetatable({}, { __mode = "k" })

local function get_route_plan(route, snap)
  if type(route) ~= "table" or type(route.Id) ~= "string" or type(snap) ~= "table" then return nil end
  local cache = route_plans_by_snap[snap]
  if cache == nil then
    cache = {}
    route_plans_by_snap[snap] = cache
  end
  local cached = cache[route.Id]
  if cached ~= nil then return cached ~= false and cached or nil end
  local plan = FerryVehicleRules.build_route_plan(route, snap)
  cache[route.Id] = plan or false
  return plan
end

local function is_on_docked_deck(position, plan)
  if position == nil or plan == nil then return false end
  return FerryVehicleRules.is_on_deck(plan.dock_start, position, nil, plan.vehicle_spec, plan.dock_yaw)
end

local function get_route_phases_store(ctx_or_coord, create_if_missing)
  if type(ctx_or_coord) ~= "table" then return nil end
  local ui_coord = type(ctx_or_coord.ui_coord) == "table" and ctx_or_coord.ui_coord or nil
  local target = ui_coord or (ctx_or_coord.ferry_route_phases ~= nil and ctx_or_coord or nil)
  if target == nil then return nil end
  if target.ferry_route_phases == nil and create_if_missing then
    target.ferry_route_phases = {
      phases = {},
      revision = State.new("FerryView.route_phases_rev", 0),
    }
  end
  return target.ferry_route_phases
end

local function set_route_phase(view, ctx, route_id, phase, operation)
  local normalized = (type(phase) == "string" and phase ~= "" and phase ~= Phase.Docked) and phase or nil
  local store = view.route_phases
  local prev = store.phases[route_id]
  local prev_phase = prev and prev.phase or nil
  local prev_op = prev and prev.operation or nil
  if prev_phase ~= normalized or prev_op ~= operation then
    store.phases[route_id] = normalized ~= nil and { phase = normalized, operation = operation } or nil
    store.revision:set(store.revision:now() + 1)
  end
  local arbiter = type(ctx) == "table" and type(ctx.ui_coord) == "table" and ctx.ui_coord.interact_arbiter or nil
  if arbiter and type(arbiter.set_ferry_phase) == "function" then
    arbiter:set_ferry_phase(route_id, normalized)
  end
end

local function route_phase_of(ctx, route_id)
  local store = get_route_phases_store(ctx, false)
  local entry = store and store.phases[route_id] or nil
  return (entry and entry.phase) or Phase.Docked
end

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
local function next_ferry_seq(ctx)
  if type(ctx) == "table" then
    local coord = type(ctx.ui_coord) == "table" and ctx.ui_coord or ctx
    coord._ferry_seq = (coord._ferry_seq or 0) + 1
    return coord._ferry_seq
  end
  return 1
end

local function on_result(ctx, result)
  if type(result) ~= "table" then return end
  local msg = FerryCopy.result_notice(result)
  if msg ~= nil then ViewUtil.notify(ctx, msg) end
end

local function prune_countdowns(view, ctx)
  local now = ctx.clock.now()
  ---@type { route_id: string, operation: any, remaining: number }|nil
  local soonest
  for route_id, row in pairs(view.countdowns) do
    local remaining = row.ends_at - now
    if remaining <= 0 then
      view.countdowns[route_id] = nil
      -- sailing 阶段本地估算倒计时归零时不把 route_phases 清回 docked，
      -- 继续保持 sailing 隐藏去程气泡，等待服务端 departed / cancelled / docked 终结。
      if row.phase ~= Phase.Sailing then
        local entry = view.route_phases.phases[route_id]
        if entry ~= nil and entry.phase == row.phase and entry.operation == row.operation then
          set_route_phase(view, ctx, route_id, nil, nil)
        end
      end
    elseif soonest == nil or remaining < soonest.remaining
      or (remaining == soonest.remaining and route_id < soonest.route_id) then
      soonest = { route_id = route_id, operation = row.operation, remaining = remaining }
    end
  end
  return soonest
end

local function sync_phase(view, ctx)
  local active = prune_countdowns(view, ctx) ~= nil
  if view.has_countdown:now() ~= active then view.has_countdown:set(active) end
  if active then view.version:set(view.version:now() + 1) end
end

local function render_label(view, ctx, label_state, label, dismount_btn)
  local soonest = prune_countdowns(view, ctx)
  if soonest == nil then
    if view.has_countdown:now() then view.has_countdown:set(false) end
    return
  end
  local row = view.countdowns[soonest.route_id]
  local text, dismount_text = FerryCopy.countdown_texts(soonest.route_id, row and row.phase or nil, soonest.remaining)
  if text ~= label_state.last_text then
    label_state.last_text = text
    label.Text = text
  end
  if dismount_btn ~= nil and dismount_text ~= label_state.last_dismount_text then
    label_state.last_dismount_text = dismount_text
    Controls.set_button_text(dismount_btn, dismount_text)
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

-- 在载具甲板或登乘范围内且目的区已载入时每秒上报一次；服务端只拿它缩短等待，重复上报幂等，丢包由下一秒补上。
local function report_preloaded(view, ctx)
  local services = ctx.services or {}
  if type(services.send_ferry) ~= "function" or type(services.zone_loaded) ~= "function" then return end
  local position = ctx.store.position:now()
  if not position then return end
  local arbiter = type(ctx.ui_coord) == "table" and ctx.ui_coord.interact_arbiter or nil
  local snap = services.zone_snapshot or (arbiter and arbiter:get_snapshot())
  for route_id, row in pairs(view.countdowns) do
    local route = row.operation ~= nil and FerryVehicleRules.is_hitchhike_phase(row.phase)
      and GameCfg.Ferry.route(route_id) or nil
    local point = route and route.Outbound
    if route and point then
      local on_deck = is_on_docked_deck(position, get_route_plan(route, snap))
      local dist_sq = not on_deck and ViewUtil.distance_sq_xz(position, anchor_of(point.AnchorName, snap)) or nil
      local aboard = on_deck or (dist_sq ~= nil and dist_sq <= point.BoatRange * point.BoatRange)
      if aboard and services.zone_loaded(route.ToZoneId) then
        services.send_ferry({ action = "Preloaded", route_id = route_id, operation = row.operation })
      end
    end
  end
end

function FerryView.mount(scope, ctx)
  local has_countdown = get_countdown_state(ctx, true) or State.new("FerryView.has_countdown", false)
  has_countdown:set(false)
  local route_phases = get_route_phases_store(ctx, true) or {
    phases = {},
    revision = State.new("FerryView.route_phases_rev", 0),
  }
  if next(route_phases.phases) ~= nil then
    route_phases.phases = {}
    route_phases.revision:set(route_phases.revision:now() + 1)
  end
  local mount_arbiter = type(ctx) == "table" and type(ctx.ui_coord) == "table" and ctx.ui_coord.interact_arbiter or nil
  if mount_arbiter and type(mount_arbiter.clear_ferry_phases) == "function" then
    mount_arbiter:clear_ferry_phases()
  end
  ---@type { countdowns: table<string, table>, has_countdown: any, version: any, route_phases: table }
  local view = {
    countdowns = {},
    has_countdown = has_countdown,
    version = State.new("FerryView.version", 0),
    route_phases = route_phases,
  }

  scope:subscribe(ctx.store.on_server_event, function(event)
    if type(event) ~= "table" then return end
    if event.channel == Protocol.S2C.FerryState then
      local snapshot = event.payload
      if type(snapshot) ~= "table" or type(snapshot.route_id) ~= "string" then return end
      local route_id = snapshot.route_id
      local phase = snapshot.phase
      if phase == Phase.Countdown or phase == Phase.Waiting or phase == Phase.Sailing then
        local sec = tonumber(snapshot.seconds)
        if phase == Phase.Sailing and sec ~= nil and sec <= 0 then
          view.countdowns[route_id] = nil
          set_route_phase(view, ctx, route_id, phase, snapshot.operation)
          sync_phase(view, ctx)
        else
          view.countdowns[route_id] = {
            ends_at = ctx.clock.now() + (sec or 5),
            operation = snapshot.operation, phase = phase,
          }
          set_route_phase(view, ctx, route_id, phase, snapshot.operation)
          sync_phase(view, ctx)
          if phase ~= Phase.Sailing then report_preloaded(view, ctx) end
        end
      elseif phase == "departed" then
        local current = view.countdowns[route_id]
        local entry = view.route_phases.phases[route_id]
        local active_op = (current and current.operation) or (entry and entry.operation)
        if active_op ~= nil and active_op ~= snapshot.operation then return end
        if current ~= nil then
          view.countdowns[route_id] = nil
          sync_phase(view, ctx)
        end
        local unload_sec = tonumber(snapshot.unloading_seconds)
        if unload_sec ~= nil and unload_sec > 0 then
          set_route_phase(view, ctx, route_id, Phase.Unloading, nil)
        else
          set_route_phase(view, ctx, route_id, nil, nil)
        end
      elseif phase == Phase.Unloading or phase == Phase.ReturningEmpty then
        -- 卸客与空载返航不激活顶栏乘客倒计时，仅隐藏去程 3D 气泡
        if view.countdowns[route_id] == nil then
          set_route_phase(view, ctx, route_id, phase, nil)
        end
      elseif phase == Phase.Docked then
        if view.countdowns[route_id] == nil then
          set_route_phase(view, ctx, route_id, nil, nil)
        end
      elseif phase == "cancelled" then
        local current = view.countdowns[route_id]
        if current ~= nil and current.operation ~= snapshot.operation then return end
        if current ~= nil then
          view.countdowns[route_id] = nil
          sync_phase(view, ctx)
          set_route_phase(view, ctx, route_id, nil, nil)
        else
          local entry = view.route_phases.phases[route_id]
          if entry ~= nil and (entry.operation == nil or entry.operation == snapshot.operation) then
            set_route_phase(view, ctx, route_id, nil, nil)
          end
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
    -- EUI 子节点 Y 向上为正：警告常驻于倒计时胶囊上方，下车/下船按钮位于胶囊下方以避开顶部 Toast
    Primitives.label(ps, ctx, {
      name = "FerryCountdownWarning", parent = bg,
      rect = Layout.rect(pill_rect.w / 2, pill_rect.h + 18, pill_rect.w, 24),
      text = FerryCopy.WARNING_TEXT, font_size = Tokens.FONT_SIZE.CAPTION, bold = true,
      color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1,
    })
    local dismount_btn = Controls.button(ps, ctx, {
      name = "BtnFerryDismount", parent = bg,
      rect = Layout.rect(pill_rect.w / 2, -28, 128, 40),
      text = "", variant = "danger", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
      on_click = function()
        local services = ctx.services or {}
        local soonest = prune_countdowns(view, ctx)
        if soonest == nil then
          if view.has_countdown:now() then view.has_countdown:set(false) end
          return
        end
        if type(services.send_ferry) == "function" then
          services.send_ferry({
            action = "Dismount", route_id = soonest.route_id, seq = next_ferry_seq(ctx),
          })
        end
      end,
    })
    local label_state = { last_text = nil, last_dismount_text = nil }
    ps:effect("FerryCountdownText", function(es)
      es:d(view.version)
      render_label(view, ctx, label_state, label, dismount_btn)
    end)
    ps:subscribe(ctx.clock.on_second, function()
      render_label(view, ctx, label_state, label, dismount_btn)
    end)
  end)

  scope:phase("FerryPreloadPhase", view.has_countdown, function(ps)
    ps:subscribe(ctx.clock.on_second, function() report_preloaded(view, ctx) end)
  end)

  scope:on_cleanup(function()
    view.countdowns = {}
    view.has_countdown:set(false)
    if next(view.route_phases.phases) ~= nil then
      view.route_phases.phases = {}
      view.route_phases.revision:set(view.route_phases.revision:now() + 1)
    end
    local arbiter = type(ctx) == "table" and type(ctx.ui_coord) == "table" and ctx.ui_coord.interact_arbiter or nil
    if arbiter and type(arbiter.clear_ferry_phases) == "function" then
      arbiter:clear_ferry_phases()
    end
  end)
end

function FerryView.spec()
  return ViewUtil.hud_spec("Ferry", FerryView.mount)
end

local function bubble_world_pos(center, point)
  return Vector3.New(center.x, center.y + point.BubbleHeight, center.z)
end

function FerryView.legs_spec(options)
  options = type(options) == "table" and options or {}
  return {
    items = function(es, store, ctx)
      local arbiter = type(ctx) == "table" and type(ctx.ui_coord) == "table" and ctx.ui_coord.interact_arbiter or nil
      if arbiter then arbiter:watch(es) end
      local phases_store = get_route_phases_store(ctx, true)
      if phases_store then es:d(phases_store.revision) end
      local position, character = es:d(store.position), es:d(store.local_character)
      if not position then return {} end
      local snap = options.zone_snapshot or (ctx and ctx.services and ctx.services.zone_snapshot)
        or (arbiter and arbiter:get_snapshot())
      local list = {}
      for index, route in ipairs(GameCfg.Ferry.Routes) do
        local outbound = route.Outbound
        local out_center = outbound and anchor_of(outbound.AnchorName, snap) or nil
        if outbound ~= nil and out_center ~= nil then
          local phase = route_phase_of(ctx, route.Id)
          if not FerryVehicleRules.is_outbound_prompt_hidden(phase) then
            local plan = get_route_plan(route, snap)
            local on_deck = is_on_docked_deck(position, plan)
            local in_anchor = FacilityAnchor.in_range(position, character, out_center, outbound.Radius)
            ---@type string|nil
            local action = nil
            ---@type "outbound"|"hitchhike"|nil
            local prompt_role = nil
            local center = out_center
            if FerryVehicleRules.is_hitchhike_phase(phase) then
              if not on_deck and in_anchor then
                action = "Embark"
                prompt_role = "hitchhike"
              end
            elseif in_anchor or on_deck then
              action = "Board"
              prompt_role = "outbound"
              if on_deck and not in_anchor and plan and plan.dock_start then
                center = plan.dock_start
              end
            end
            if action ~= nil and prompt_role ~= nil
              and (not arbiter or arbiter:is_exclusive(position, character, outbound.AnchorName, snap)) then
              list[#list + 1] = {
                key = "ferry:" .. index .. ":Outbound", route_id = route.Id,
                action = action, text = FerryCopy.prompt_text(route, prompt_role),
                point = outbound, center = center,
              }
            end
          end
        end

        local inbound = route.Return
        local ret_center = inbound and anchor_of(inbound.AnchorName, snap) or nil
        if inbound ~= nil and ret_center ~= nil
          and FacilityAnchor.in_range(position, character, ret_center, inbound.Radius)
          and (not arbiter or arbiter:is_exclusive(position, character, inbound.AnchorName, snap)) then
          list[#list + 1] = {
            key = "ferry:" .. index .. ":Return", route_id = route.Id,
            action = "Return", text = FerryCopy.prompt_text(route, "return"),
            point = inbound, center = ret_center,
          }
        end
      end
      return list
    end,
    key_of = function(item) return item.key end,
    mount = function(scope, ctx, item_signal, key)
      local item = item_signal:now()
      local services = ctx.services or {}
      local create_at = services.create_scene_node_at or services.create_scene_node
      ---@type any
      local parent = nil
      if type(create_at) == "function" then
        parent = create_at(bubble_world_pos(item.center, item.point), "FerryLeg:" .. key)
        ctx.own_node(scope, parent)
      end
      local btn = Controls.button(scope, ctx, {
        name = "BtnFerry" .. item.point.AnchorName, parent = parent,
        rect = Layout.rect(BUBBLE_W / 2, BUBBLE_H / 2, BUBBLE_W, BUBBLE_H),
        text = item.text, variant = "gold", font_size = Tokens.FONT_SIZE.BUTTON, z_order = 1,
        on_click = function()
          local current = item_signal:now()
          if current and type(services.send_ferry) == "function" then
            services.send_ferry({ action = current.action, route_id = current.route_id, seq = next_ferry_seq(ctx) })
          end
        end,
      })
      local last_text = item.text
      local last_cx, last_cy, last_cz = item.center.x, item.center.y, item.center.z
      scope:effect("FerryLegSync:" .. key, function(es)
        local current = item_signal:d(es)
        if type(current) ~= "table" then return end
        if current.text ~= last_text then
          last_text = current.text
          Controls.set_button_text(btn, current.text)
        end
        local c = current.center
        if parent ~= nil and c ~= nil and (c.x ~= last_cx or c.y ~= last_cy or c.z ~= last_cz) then
          last_cx, last_cy, last_cz = c.x, c.y, c.z
          parent.Position = bubble_world_pos(c, current.point)
        end
      end)
    end,
  }
end

return FerryView
