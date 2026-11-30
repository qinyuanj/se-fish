local GameCfg = require("common.game_cfg")
local BodyScale = require("common.body_scale")
local Spoke = require("common.packages.spoke.api")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")

local State = Spoke.State

local FerryView = {}

local BUBBLE_W = 160
local BUBBLE_H = 56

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
      if result.seconds == nil then
        ViewUtil.notify(ctx, "已经到" .. zone_name(result.route_id) .. "了")
      else
        ViewUtil.notify(ctx, "船票已交，" .. tostring(result.seconds) .. " 秒后开船")
      end
    elseif result.action == "Return" then
      ViewUtil.notify(ctx, "已经回到" .. zone_name(result.route_id, "Return") .. "，金币 -" .. tostring(result.price))
    end
    return
  end
  local reasons = {
    route = "找不到这条航线，请重进本图",
    ticket = "需要本区船票（本区首领信物喂钓鱼佬可换）",
    coin = "金币不够，船家不开船",
    range = "离船太远了",
    sailing = "这条航线已经在倒计时了，等下一班",
    pending = "上一趟摆渡还没结清，稍后再试",
    teleport = result.action == "Board" and "传送失败，船票已退" or "传送失败，金币已退",
    not_aboard = "没赶上船，船票已退",
    anchor = "航班取消，船票已退",
    interrupted = "上次航班已取消，船票已退",
  }
  ViewUtil.notify(ctx, reasons[result.reason] or "摆渡暂时不可用")
end

-- 剩余秒数更短者优先；同秒按 route_id 字典序取小，保证多班同秒时标签稳定。
local function is_sooner(remaining, route_id, soonest)
  if soonest == nil then return true end
  if remaining ~= soonest.remaining then return remaining < soonest.remaining end
  return route_id < soonest.route_id
end

-- 倒计时表的一次剪枝：返回最近一班 { route_id, operation, remaining } 或 nil。
local function prune_and_select(countdowns, now)
  local soonest
  for route_id, row in pairs(countdowns) do
    local remaining = row.ends_at - now
    if remaining <= 0 then
      countdowns[route_id] = nil
    elseif is_sooner(remaining, route_id, soonest) then
      soonest = { route_id = route_id, operation = row.operation, remaining = remaining }
    end
  end
  return soonest
end

-- 同步 has_countdown 相位信号，并在有航班时推进 version 触发标签重算。
local function sync_phase(view, ctx)
  local soonest = prune_and_select(view.countdowns, ctx.clock.now())
  local active = soonest ~= nil
  if view.has_countdown:now() ~= active then
    view.has_countdown:set(active)
  end
  if active then
    view.version:set(view.version:now() + 1)
  end
end

-- countdown 事件：按服务端给的秒数记到期时间，缺省 5 秒。
local function start_countdown(view, ctx, snapshot, route_id)
  local seconds = tonumber(snapshot.seconds) or 5
  view.countdowns[route_id] = { ends_at = ctx.clock.now() + seconds, operation = snapshot.operation }
end

-- departed/cancelled 事件：仅当 operation 对得上才出列，返回是否真的出列。
local function clear_countdown(view, snapshot, route_id)
  local current = view.countdowns[route_id]
  if not current or current.operation ~= snapshot.operation then return false end
  view.countdowns[route_id] = nil
  return true
end

-- 服务端摆渡状态事件：countdown 入列、departed/cancelled 出列，随后同步相位。
local function apply_state(view, ctx, snapshot)
  if type(snapshot) ~= "table" or type(snapshot.route_id) ~= "string" then return end
  local route_id = snapshot.route_id
  if snapshot.phase == "countdown" then
    start_countdown(view, ctx, snapshot, route_id)
  elseif snapshot.phase == "departed" or snapshot.phase == "cancelled" then
    if not clear_countdown(view, snapshot, route_id) then return end
  else
    return
  end
  sync_phase(view, ctx)
end

-- server_event 分发：FerryState 走状态、FerryResult 走提示，其余通道忽略。
local function dispatch_server_event(view, ctx, event)
  if type(event) ~= "table" then return end
  if event.channel == "FerryState" then
    apply_state(view, ctx, event.payload)
  elseif event.channel == "FerryResult" then
    on_result(ctx, event.payload)
  end
end

local function build_countdown_label(soonest)
  ---@diagnostic disable-next-line: undefined-field
  return string.format("前往%s %d 秒", zone_name(soonest.route_id), math.ceil(soonest.remaining))
end

-- 标签文本：重算最近一班，无航班则清相位，文本没变就不写 Text。
local function render_label(view, ctx, label_state, label)
  local soonest = prune_and_select(view.countdowns, ctx.clock.now())
  if soonest == nil then
    if view.has_countdown:now() then
      view.has_countdown:set(false)
    end
    return
  end
  local text = build_countdown_label(soonest)
  if text ~= label_state.last_text then
    label_state.last_text = text
    label.Text = text
  end
end

-- 顶部胶囊 + 文本标签；无分辨率时不建点。
local function build_countdown_pill(ps, ctx)
  local resolution = ViewUtil.get_resolution(ctx)
  if resolution == nil then return nil end
  local layout = MainHudLayout.compute({ width = resolution.x, height = resolution.y })
  local pill_rect = layout.rects.hint_primary or Layout.top_center(resolution.x, resolution.y, 20, 520, 56)
  local bg = Primitives.capsule(ps, ctx, {
    name = "FerryCountdownBg",
    rect = pill_rect,
    z_order = Tokens.Z.HUD_ACCENT,
  })
  return Primitives.label(ps, ctx, {
    name = "FerryCountdown",
    parent = bg,
    rect = Layout.rect(pill_rect.w / 2, pill_rect.h / 2, pill_rect.w - 32, pill_rect.h - 8),
    text = "",
    font_size = Tokens.FONT_SIZE.BUTTON,
    bold = true,
    color = Tokens.COLOR.WHITE,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    z_order = 1,
  })
end

function FerryView.mount(scope, ctx)
  ---@type { countdowns: table<string, table>, has_countdown: any, version: any }
  local view = {
    countdowns = {},
    has_countdown = State.new("FerryView.has_countdown", false),
    version = State.new("FerryView.version", 0),
  }

  scope:subscribe(ctx.store.on_server_event, function(event)
    dispatch_server_event(view, ctx, event)
  end)

  scope:phase("FerryCountdownPhase", view.has_countdown, function(ps)
    local label = build_countdown_pill(ps, ctx)
    if label == nil then return end
    local label_state = { last_text = nil }
    ps:effect("FerryCountdownText", function(es)
      es:d(view.version)
      render_label(view, ctx, label_state, label)
    end)
    ps:subscribe(ctx.clock.on_second, function()
      render_label(view, ctx, label_state, label)
    end)
  end)

  scope:on_cleanup(function() view.countdowns = {} end)
end

function FerryView.spec()
  return ViewUtil.hud_spec("Ferry", FerryView.mount)
end

local function anchor_of(anchor_name)
  for _, zone in ipairs(GameCfg.Zones) do
    ---@cast zone table
    for _, entity in ipairs(zone.Scene and zone.Scene.Entities or {}) do
      if entity.role == "Ferry" and entity.Name == anchor_name then return entity.Position end
    end
  end
  return nil
end

local function near(position, center, radius)
  local dist_sq = ViewUtil.distance_sq_xz(position, center)
  return dist_sq ~= nil and dist_sq <= radius * radius
end

--- 船点是否可交互：进了交互半径，且交互提示仲裁允许独占。
local function leg_available(position, character, point)
  local center = anchor_of(point.AnchorName)
  local radius = BodyScale.interaction_radius(character, point.Radius)
  return center, near(position, center, radius)
      and InteractPromptArbiter.is_exclusive(position, character, point.AnchorName)
end

--- 场景节点创建器：优先精确建点，缺省回落到普通建点。
local function scene_node_creator(services)
  return services.create_scene_node_at or services.create_scene_node
end

function FerryView.legs_spec()
  local seq = 0
  return {
    items = function(es, store)
      local position = es:d(store.position)
      local character = es:d(store.local_character)
      if not position then return {} end
      local list = {}
      for index, route in ipairs(GameCfg.Ferry.Routes) do
        for _, leg in ipairs({
          { point = route.Outbound, action = "Board", text = "乘船" },
          { point = route.Return, action = "Return", text = "返程" },
        }) do
          local center, available = leg_available(position, character, leg.point)
          if available then
            list[#list + 1] = { key = "ferry:" .. index .. ":" .. leg.action,
              route_id = route.Id, action = leg.action, text = leg.text,
              point = leg.point, center = center }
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
      local parent = nil
      local services = ctx.services or {}
      local create_at = scene_node_creator(services)
      if type(create_at) == "function" then
        parent = create_at(position, "FerryLeg:" .. key)
        ctx.own_node(scope, parent)
      end
      Controls.button(scope, ctx, {
        name = "BtnFerry" .. item.point.AnchorName,
        parent = parent,
        rect = Layout.rect(BUBBLE_W / 2, BUBBLE_H / 2, BUBBLE_W, BUBBLE_H),
        text = item.text,
        variant = "gold",
        font_size = Tokens.FONT_SIZE.BUTTON,
        z_order = 1,
        on_click = function()
          seq = seq + 1
          local payload = { action = item.action, route_id = item.route_id, seq = seq }
          if type(services.send_ferry) == "function" then services.send_ferry(payload) end
        end,
      })
    end,
  }
end

return FerryView
