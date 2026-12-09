local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local RescueView = require("client.views.rescue")
local SquadMenuPanel = require("client.views.squad_menu_panel")

local SquadView = {}

local SAFE_ZONE_ID = GameCfg.Zones[1].Id
local EXCLUDED_INVITE_PHASES = { downed = true, rescuing = true, dead = true }
local INVITE_BUBBLE_HEIGHT = 2.0
local INVITE_ARBITER_SOURCE = "squad_invite"

local NOTICE_TEXT = {
  disbanded = "DisbandText", left = "LeftText", restored = "RestoredText",
  full = "RestoreFullText", joined = "", ["save-failed"] = "UnavailableText",
}
local REASON_TEXT = {
  ["too-far"] = "TooFarText", full = "FullText", offline = "OfflineText",
  ["target-in-squad"] = "TargetInSquadText", ["no-invite"] = "NoInviteText",
  expired = "NoInviteText", ["save-failed"] = "UnavailableText",
  ["already-in-squad"] = "UnavailableText", invalid = "UnavailableText",
}

local function panel_height(hud)
  local count = math.max(1, hud.MaxRows or 2)
  return count * hud.RowHeight + math.max(0, count - 1) * hud.RowGap
end

local function resolve_zone_display_name(zone_id, zone_name)
  if type(zone_name) == "string" and zone_name ~= "" then return zone_name end
  for _, zone in ipairs(GameCfg.Zones or {}) do
    if zone.Id == zone_id and type(zone.Name) == "string" and zone.Name ~= "" then
      return zone.Name
    end
  end
  return tostring(zone_id)
end

local function squad_send(send, action)
  if type(send) == "function" then send({ action = action }) end
end

local function apply_zone_badge(ctx, view, zone_id, zone_name, hud_visible)
  if type(zone_id) ~= "string" or zone_id == "" then
    view.badge.Visible = false
    view.badge_text.Visible = false
    view.badge_text.Text = ""
    return
  end
  local is_safe = zone_id == SAFE_ZONE_ID
  local kind = is_safe and "safe" or "pk"
  local last_kind = view.zone_state.last_kind
  if last_kind ~= nil and last_kind ~= kind then
    ViewUtil.notify(ctx, is_safe and "已回到鱼塘安全免伤区" or "已进入可PK区：非同队玩家可互相攻击")
  end
  view.zone_state.last_kind = kind
  if is_safe then
    view.badge.Visible = false
    view.badge_text.Visible = false
    view.badge_text.Text = ""
    return
  end
  view.badge.Color = Tokens.color(Tokens.COLOR.ZONE_PK_BG)
  view.badge_text.TextColor = Tokens.color(Tokens.COLOR.ZONE_PK_TEXT)
  view.badge_text.Text = resolve_zone_display_name(zone_id, zone_name) .. " · 可PK区（同队免伤）"
  view.badge.Visible = hud_visible
  view.badge_text.Visible = hud_visible
end

-- 邀请倒计时复用首次到期时刻。
local function apply_invitation(ctx, view, invitation, hud)
  local memo = view.invite_memo
  local visible = false
  if invitation then
    local identity = tostring(invitation.fromUserId) .. ":" .. tostring(invitation.expiresAt or "local")
    if identity ~= memo.identity then
      memo.identity = identity
      memo.expires_at = invitation.expiresAt or (ctx.clock.now() + invitation.expiresInSec)
    end
    local left = math.max(0, math.ceil(memo.expires_at - ctx.clock.now()))
    visible = left > 0
    view.invite_text.Text = tostring(invitation.fromName or invitation.fromUserId) .. hud.InviteText
    view.invite_countdown.Text = tostring(left) .. hud.InviteCountdownText
  else
    memo.identity, memo.expires_at = nil, nil
    view.invite_text.Text, view.invite_countdown.Text = "", ""
  end
  view.invite.Visible = visible
  Controls.set_button_enabled(view.accept, visible, "gold")
  Controls.set_button_enabled(view.decline, visible, "blue")
end

local function apply_squad_hud(ctx, view, hud, squad, hud_visible)
  local in_squad = hud_visible and squad.state == "squad"
  view.panel.Visible = in_squad
  apply_invitation(ctx, view, squad.invite, hud)
end

local function notice_from_event(ctx, event)
  if type(event) ~= "table" or type(event.payload) ~= "table" then return end
  local payload = event.payload
  if event.channel == Protocol.S2C.SquadResult then
    if payload.ok then return end
    local field = REASON_TEXT[payload.reason]
    if field then ViewUtil.notify(ctx, GameCfg.Squad.HUD[field]) end
  elseif event.channel == Protocol.S2C.SquadState then
    local field = NOTICE_TEXT[payload.notice]
    if field then ViewUtil.notify(ctx, GameCfg.Squad.HUD[field] or "") end
  end
end

function SquadView.hud_spec()
  return {
    name = "SquadHud",
    mount = function(scope, ctx)
      local hud = GameCfg.Squad.HUD
      local screen = ViewUtil.get_resolution(ctx)
      if screen == nil then return end

      local panel_h = panel_height(hud)
      local right_offset = Layout.snap4(math.min(hud.MarginRight, math.max(Tokens.SPACE.SAFE_EDGE, screen.x - hud.RowWidth - Tokens.SPACE.SAFE_EDGE)))
      local squad_rect = Layout.from_top_right(screen.x, screen.y, right_offset, hud.MarginTop, hud.RowWidth, panel_h)
      local panel = Primitives.container(scope, ctx, {
        name = "SquadHud", rect = squad_rect, z_order = Tokens.Z.HUD_CONTENT, visible = false,
      })

      local send = ctx.services and ctx.services.send_squad
      local zone_badge_w = screen.x >= 1600 and 296 or 256
      local zone_badge_h = 40
      local zone_badge = Primitives.strip(scope, ctx, {
        name = "ZonePvpBadge", parent = ctx.root_node,
        rect = Layout.from_top_right(screen.x, screen.y, Tokens.SPACE.SAFE_EDGE, Tokens.SPACE.SAFE_EDGE, zone_badge_w, zone_badge_h),
        color = Tokens.COLOR.ZONE_PK_BG, opacity = Tokens.OPACITY.HUD_CAPSULE,
        z_order = Tokens.Z.HUD_CONTENT, visible = false,
      })
      local zone_badge_label = Primitives.label(scope, ctx, {
        name = "ZonePvpBadgeText", parent = zone_badge,
        rect = Layout.rect(zone_badge_w / 2, zone_badge_h / 2, zone_badge_w - Tokens.SPACE.XXL, zone_badge_h - Tokens.SPACE.SM),
        text = "", font_size = Tokens.FONT_SIZE.MICRO, bold = true,
        color = Tokens.COLOR.ZONE_PK_TEXT, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK,
        align_x = 1, align_y = 1, z_order = 1, visible = false,
      })

      local invite = Primitives.hud_panel(scope, ctx, {
        name = "SquadInvite",
        rect = Layout.top_center(screen.x, screen.y, hud.InviteTop, hud.InviteWidth, hud.InviteHeight),
        z_order = Tokens.Z.HUD_POPUP_BG, visible = false,
      })
      invite.TouchEnabled = true
      invite.SwallowTouchEnabled = true

      local text = Primitives.label(scope, ctx, {
        name = "SquadInviteText", parent = invite,
        rect = Layout.from_top_left(hud.InviteHeight, 16, 8, hud.InviteWidth - 32, 28),
        text = "", font_size = Tokens.FONT_SIZE.CAPTION, bold = true,
        color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1,
      })
      local countdown = Primitives.label(scope, ctx, {
        name = "SquadInviteCountdown", parent = invite,
        rect = Layout.from_top_left(hud.InviteHeight, 16, 40, hud.InviteWidth - 32, 24),
        text = "", font_size = Tokens.FONT_SIZE.MICRO, bold = false,
        color = Tokens.COLOR.TEXT_GOLD, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1,
      })

      local btn_slots = Layout.centered_row(
        hud.InviteWidth, hud.InviteButtonY, 2, hud.InviteButtonWidth, hud.InviteButtonHeight, hud.InviteButtonGap
      )
      local accept = Controls.button(scope, ctx, {
        name = "SquadInviteAccept", parent = invite, rect = btn_slots[1],
        text = hud.AcceptText, variant = "gold", font_size = Tokens.FONT_SIZE.CAPTION,
        z_order = 2, touch = false, on_click = function() squad_send(send, "Accept") end,
      })
      local decline = Controls.button(scope, ctx, {
        name = "SquadInviteDecline", parent = invite, rect = btn_slots[2],
        text = hud.DeclineText, variant = "blue", font_size = Tokens.FONT_SIZE.CAPTION,
        z_order = 2, touch = false, on_click = function() squad_send(send, "Decline") end,
      })

      scope:subscribe(ctx.store.on_server_event, function(event) notice_from_event(ctx, event) end)

      local hud_view = {
        panel = panel,
        invite = invite, invite_text = text, invite_countdown = countdown,
        accept = accept, decline = decline, badge = zone_badge, badge_text = zone_badge_label,
        invite_memo = {}, zone_state = {},
      }

      scope:effect("SquadHudProjection", function(es)
        local squad = es:d(ctx.store.squad)
        local hud_visible = es:d(ctx.store.hud_visible) ~= false
        es:d(ctx.clock.second)
        apply_squad_hud(ctx, hud_view, hud, squad, hud_visible)
      end)

      scope:effect("ZonePvpBadgeProjection", function(es)
        local zone_id = es:d(ctx.store.zone_id)
        local zone_name = es:d(ctx.store.zone_name)
        local hud_visible = es:d(ctx.store.hud_visible) ~= false
        apply_zone_badge(ctx, hud_view, zone_id, zone_name, hud_visible)
      end)
    end,
  }
end

function SquadView.member_spec()
  return {
    items = function(es, store)
      local squad = es:d(store.squad)
      if squad.state ~= "squad" then return {} end
      local max_rows = GameCfg.Squad.HUD.MaxRows
      local rows = {}
      for _, row in ipairs(squad.members) do
        if not row.self and #rows < max_rows then
          rows[#rows + 1] = {
            userId = row.userId, name = row.name, health = row.health, max_health = row.max_health,
            phase = row.phase, index = #rows + 1,
          }
        end
      end
      return rows
    end,
    key_of = function(row) return tostring(row.userId) end,
    mount = function(scope, ctx, item_signal)
      local hud = GameCfg.Squad.HUD
      local panel = ctx.root_node:FindFirstChild("SquadHud", true) or ctx.root_node
      local uid = tostring(item_signal:now().userId)
      local total_h = panel_height(hud)
      local row_w, row_h, row_gap = hud.RowWidth, hud.RowHeight, hud.RowGap
      local bar_w, bar_h = hud.BarWidth, hud.BarHeight

      local row = Primitives.capsule(scope, ctx, {
        name = "SquadMember" .. uid, parent = panel,
        rect = Layout.from_top_left(total_h, 0, 0, row_w, row_h), z_order = 1, visible = true,
      })
      local name = Primitives.label(scope, ctx, {
        name = "SquadMemberName" .. uid, parent = row,
        rect = Layout.from_top_left(row_h, 12, 4, 116, 24),
        text = "", font_size = Tokens.FONT_SIZE.MICRO, bold = true, color = Tokens.COLOR.WHITE,
        outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, align_x = 0, align_y = 1, z_order = 1,
      })
      local health_text = Primitives.label(scope, ctx, {
        name = "SquadHealthText" .. uid, parent = row,
        rect = Layout.from_top_right(row_w, row_h, 12, 4, 88, 24),
        text = "", font_size = Tokens.FONT_SIZE.MICRO, bold = false, color = Tokens.COLOR.TEXT_SOFT_WHITE,
        outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, align_x = 2, align_y = 1, z_order = 1,
      })
      local bar_bg = Primitives.image(scope, ctx, {
        name = "SquadHealthBar" .. uid, parent = row,
        rect = Layout.from_top_left(row_h, 12, 32, bar_w, bar_h),
        image = Tokens.ASSET.BAR_BG, color = Tokens.COLOR.HUD_BAR_BG, opacity = Tokens.OPACITY.SOLID, z_order = 1,
      })
      local fill = ctx.create_node(scope, "EUILoadingBar", {
        Name = "SquadHealthFill" .. uid, Parent = bar_bg,
        Position = Tokens.vec2(bar_w / 2, bar_h / 2), Size = Tokens.vec2(bar_w - 4, bar_h - 4),
        Image = Tokens.ASSET.BAR_FILL, Direction = 0, Percent = 100, Visible = true, LocalZOrder = 1,
      })
      fill.Color = ViewUtil.color(Tokens.COLOR.HEALTH)
      fill.TouchEnabled = false
      fill.SwallowTouchEnabled = false

      scope:effect("SquadMemberProjection", function(es)
        local value = es:d(item_signal)
        local health, maximum = value.health or 0, value.max_health or 0
        Layout.apply(row, Layout.from_top_left(total_h, 0, (value.index - 1) * (row_h + row_gap), row_w, row_h))
        row.Visible = true
        name.Text = value.name
        health_text.Text = tostring(health) .. " / " .. tostring(maximum)
        fill.Percent = (maximum > 0 and math.max(0, math.min(1, health / maximum)) or 0) * 100
      end)
    end,
  }
end

local RescueApi = RescueView.view_api("squad")
SquadView.rescue_state = RescueApi.state
SquadView.rescue_driver_spec = RescueApi.driver_spec
SquadView.rescue_bubble_spec = RescueApi.bubble_spec

local function build_squad_context(squad)
  local members, is_full = {}, false
  if type(squad) == "table" and squad.state == "squad" and type(squad.members) == "table" then
    is_full = #squad.members >= GameCfg.Squad.MaxMembers
    for _, row in ipairs(squad.members) do
      if type(row) == "table" and row.userId ~= nil then members[row.userId] = true end
    end
  end
  return members, is_full
end

local function shared_call(shared, name, fallback)
  local fn = shared[name]
  return type(fn) == "function" and fn() or fallback
end

local function read_player_name(player)
  local ok, name = EngineRead.read_field(player, "Name", "SquadView.read_player_name")
  if ok and type(name) == "string" and name ~= "" then return name end
  local ok_nick, nick = EngineRead.read_field(player, "NickName", "SquadView.read_player_name")
  if ok_nick and type(nick) == "string" and nick ~= "" then return nick end
  return nil
end

local function collect_invite_targets(shared, squad, position, hud_visible)
  if hud_visible == false then return {}, false end
  local member_ids, is_full = build_squad_context(squad)
  if is_full then return {}, false end

  local me = shared_call(shared, "get_local_player", nil)
  local me_uid = me ~= nil and RescueView.read_player_user_id(me) or nil
  local range_sq = GameCfg.Squad.InviteRange * GameCfg.Squad.InviteRange
  local list, has_candidates = {}, false

  for _, player in ipairs(shared_call(shared, "get_players", {})) do
    local user_id = player ~= me and RescueView.read_player_user_id(player) or nil
    if user_id ~= nil and user_id ~= me_uid and not member_ids[user_id]
      and not EXCLUDED_INVITE_PHASES[RescueView.read_player_phase(player)] then
      has_candidates = true
      local target_pos = position ~= nil and RescueView.read_player_position(player) or nil
      if target_pos ~= nil and ViewUtil.distance_sq_xz(position, target_pos) <= range_sq then
        list[#list + 1] = { userId = user_id, name = read_player_name(player), position = target_pos }
      end
    end
  end

  table.sort(list, function(a, b) return a.userId < b.userId end)
  return list, has_candidates
end

local function sync_invite_node_positions(shared, list)
  if Vector3 == nil or type(Vector3.New) ~= "function" then return end
  local scene_nodes = shared.scene_nodes
  if type(scene_nodes) ~= "table" then return end
  for _, row in ipairs(list) do
    local node, pos = scene_nodes[row.userId], row.position
    if node ~= nil and pos ~= nil then
      ViewUtil.write_field(
        node, "Position", Vector3.New(pos.x, pos.y + INVITE_BUBBLE_HEIGHT, pos.z),
        "SquadView.sync_invite_node_positions"
      )
    end
  end
end

function SquadView.invite_state(options)
  local state = RescueView.create_state("SquadView.invite_rows", options)
  state.scene_nodes = {}
  return state
end

function SquadView.invite_driver_spec(shared)
  return {
    name = "SquadInviteDriver",
    mount = function(scope, ctx)
      local watch_active = RescueView.create_flag_state("SquadInviteDriver.watch_active", false)
      local arbiter = ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil

      local function refresh()
        local list, has_candidates = collect_invite_targets(
          shared, ctx.store.squad:now(), ctx.store.position:now(), ctx.store.hud_visible:now()
        )
        shared.rows:set(list)
        local candidates = {}
        for _, row in ipairs(list) do
          candidates[#candidates + 1] = {
            id = tostring(row.userId),
            position = row.position,
            radius = GameCfg.Squad.InviteRange,
            kind = "squad_invite",
          }
        end
        if arbiter then arbiter:set_source(INVITE_ARBITER_SOURCE, candidates) end
        sync_invite_node_positions(shared, list)
        if watch_active:now() ~= has_candidates then watch_active:set(has_candidates) end
      end

      scope:effect("SquadInviteDriverSync", function(es)
        es:d(ctx.store.squad); es:d(ctx.store.position); es:d(ctx.store.hud_visible); es:d(ctx.clock.second)
        refresh()
      end)
      scope:phase("SquadInviteDriverWatchPhase", watch_active, function(ps)
        ps:subscribe(ctx.clock.on_frame, refresh)
      end)
      scope:on_cleanup(function()
        if arbiter then arbiter:clear_source(INVITE_ARBITER_SOURCE) end
      end)
    end,
  }
end

function SquadView.invite_bubble_spec(shared)
  return {
    items = function(es, store, ctx)
      local arbiter = ctx and ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil
      if arbiter then arbiter:watch(es) end
      local rows = es:d(shared.rows)
      local position, character = es:d(store.position), es:d(store.local_character)
      if position == nil or type(rows) ~= "table" or #rows == 0 then return {} end
      local winners = {}
      for _, row in ipairs(rows) do
        if not arbiter or arbiter:is_winner(INVITE_ARBITER_SOURCE, tostring(row.userId), position, character) then
          winners[#winners + 1] = row
        end
      end
      return winners
    end,
    key_of = function(row) return "squad_invite:" .. tostring(row.userId) end,
    mount = function(scope, ctx, item_signal)
      local row = item_signal:now()
      local uid_str = tostring(row.userId)
      local scene_name = "SceneNodeSquadInvite_" .. uid_str
      ---@type any
      local node = ViewUtil.create_anchor_scene_node(
        scope, ctx, row, INVITE_BUBBLE_HEIGHT, "squad_invite", scene_name
      )
      if node ~= nil then
        ViewUtil.write_field(node, "Name", scene_name, "SquadView.invite_bubble_spec")
        if type(shared.scene_nodes) == "table" then
          shared.scene_nodes[row.userId] = node
          scope:on_cleanup(function()
            if shared.scene_nodes[row.userId] == node then shared.scene_nodes[row.userId] = nil end
          end)
        end
      end

      local ok, err = pcall(function()
        Controls.button(scope, ctx, {
          name = "BtnSquadInvite" .. uid_str, parent = node,
          rect = Layout.rect(0, 0, 144, 48),
          text = "邀请组队", variant = "gold", font_size = Tokens.FONT_SIZE.BODY,
          z_order = Tokens.Z.HUD_CONTENT,
          on_click = function()
            local latest = item_signal:now() or row
            local send = ctx.services and ctx.services.send_squad
            if type(send) == "function" then send({ action = "Invite", targetUserId = latest.userId }) end
          end,
        })
      end)
      if not ok then
        if node ~= nil then pcall(function() node:Destroy() end) end
        print("[SquadView] 组队邀请按钮创建失败", uid_str, tostring(err))
      end
    end,
  }
end

SquadView.mount_content = SquadMenuPanel.mount_content

return SquadView
