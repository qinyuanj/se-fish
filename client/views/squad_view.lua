local GameCfg = require("common.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local RescueView = require("client.views.rescue_view")

local SquadView = {}

local SAFE_ZONE_ID = "fishPond"
local LEAVE_BTN_WIDTH = 88
local LEAVE_BTN_HEIGHT = 36
local LEAVE_BTN_GAP = 8
local LEAVE_BTN_TEXT = "离队"
local ZONE_BADGE_WIDTH = 256
local ZONE_BADGE_HEIGHT = 36
local ZONE_BADGE_SAFE_BG = { 180, 255, 212, 255 }
local ZONE_BADGE_SAFE_TEXT = { 144, 244, 176, 255 }
local ZONE_BADGE_PK_BG = { 255, 184, 148, 255 }
local ZONE_BADGE_PK_TEXT = { 255, 196, 104, 255 }
local ZONE_NOTICE_ENTER_PK = "已进入可PK区：非同队玩家可互相攻击"
local ZONE_NOTICE_ENTER_SAFE = "已回到鱼塘安全免伤区"
local INVITE_BUBBLE_HEIGHT = 2.0
local INVITE_BTN_WIDTH = 144
local INVITE_BTN_HEIGHT = 48
local INVITE_PROMPT_TEXT = "邀请组队"
local EXCLUDED_INVITE_PHASES = { downed = true, rescuing = true, dead = true }

-- 小队 HUD 与邀请卡片尺寸统一读取 GameCfg.Party.HUD 真源（全部对齐 4px 栅格，EUI Y-up 中心坐标，零重叠 StatusTopLeft / QuestLeft / HintTop / MenuEntry / CenterClear）。
local NOTICE_TEXT = {
  disbanded = "DisbandText", left = "LeftText", restored = "RestoredText",
  full = "RestoreFullText", joined = "", ["save-failed"] = "UnavailableText",
}
local REASON_TEXT = {
  ["too-far"] = "TooFarText", full = "FullText", offline = "OfflineText",
  ["target-in-party"] = "TargetInPartyText", ["no-invite"] = "NoInviteText",
  expired = "NoInviteText", ["save-failed"] = "UnavailableText",
  ["already-in-party"] = "UnavailableText", invalid = "UnavailableText",
}

local function panel_height(hud)
  local count = math.max(1, hud.MaxRows or 2)
  return count * hud.RowHeight + math.max(0, count - 1) * hud.RowGap
end

local function resolve_zone_display_name(zone_id, zone_name)
  if type(zone_name) == "string" and zone_name ~= "" then
    return zone_name
  end
  for _, zone in ipairs(GameCfg.Zones or {}) do
    if zone.Id == zone_id and type(zone.Name) == "string" and zone.Name ~= "" then
      return zone.Name
    end
  end
  return tostring(zone_id)
end

local function notice_from_event(ctx, event)
  if type(event) ~= "table" then return end
  local payload = event.payload
  if event.channel == "PartyResult" and type(payload) == "table" then
    if payload.ok then return end
    local field = REASON_TEXT[payload.reason]
    if field then ViewUtil.notify(ctx, GameCfg.Party.HUD[field]) end
  elseif event.channel == "PartyState" and type(payload) == "table" then
    local field = NOTICE_TEXT[payload.notice]
    if field then ViewUtil.notify(ctx, GameCfg.Party.HUD[field] or "") end
  end
end

function SquadView.hud_spec()
  return {
    name = "SquadHud",
    mount = function(scope, ctx)
      local hud = GameCfg.Party.HUD
      local screen = ViewUtil.get_resolution(ctx)
      if screen == nil then return end

      local panel_h = panel_height(hud)
      local right_offset = Layout.snap4(math.min(hud.MarginRight, math.max(Tokens.SPACE.SAFE_EDGE, screen.x - hud.RowWidth - Tokens.SPACE.SAFE_EDGE)))
      local party_rect = Layout.from_top_right(screen.x, screen.y, right_offset, hud.MarginTop, hud.RowWidth, panel_h)
      local panel = Primitives.container(scope, ctx, {
        name = "PartyHud",
        rect = party_rect,
        z_order = Tokens.Z.HUD_CONTENT,
        visible = false,
      })

      local send = ctx.services and ctx.services.send_party
      local leave_left = Layout.snap4(party_rect.x - party_rect.w / 2)
      local leave_top = Layout.snap4(hud.MarginTop + panel_h + LEAVE_BTN_GAP)
      local leave_btn, leave_label = Controls.button(scope, ctx, {
        name = "BtnPartyLeave",
        parent = ctx.root_node,
        rect = Layout.from_top_left(screen.y, leave_left, leave_top, LEAVE_BTN_WIDTH, LEAVE_BTN_HEIGHT),
        text = LEAVE_BTN_TEXT,
        variant = "danger",
        font_size = Tokens.FONT_SIZE.CAPTION,
        z_order = Tokens.Z.HUD_CONTENT,
        visible = false,
        touch = false,
        on_click = function()
          if type(send) == "function" then send({ action = "Leave" }) end
        end,
      })

      local zone_badge_rect = Layout.from_top_right(
        screen.x,
        screen.y,
        Tokens.SPACE.SAFE_EDGE,
        Tokens.SPACE.SAFE_EDGE,
        ZONE_BADGE_WIDTH,
        ZONE_BADGE_HEIGHT
      )
      local zone_badge = Primitives.capsule(scope, ctx, {
        name = "ZonePvpBadge",
        parent = ctx.root_node,
        rect = zone_badge_rect,
        opacity = Tokens.OPACITY.HUD_SURFACE,
        z_order = Tokens.Z.HUD_CONTENT,
        visible = false,
      })
      local zone_badge_label = Primitives.label(scope, ctx, {
        name = "ZonePvpBadgeText",
        parent = zone_badge,
        rect = Layout.rect(
          ZONE_BADGE_WIDTH / 2,
          ZONE_BADGE_HEIGHT / 2,
          ZONE_BADGE_WIDTH - Tokens.SPACE.LG,
          ZONE_BADGE_HEIGHT - Tokens.SPACE.SM
        ),
        text = "",
        font_size = Tokens.FONT_SIZE.MICRO,
        bold = true,
        color = ZONE_BADGE_SAFE_TEXT,
        outline = true,
        outline_color = Tokens.COLOR.OUTLINE_DARK,
        align_x = 1,
        align_y = 1,
        z_order = 1,
        visible = false,
      })

      local invite = Primitives.capsule(scope, ctx, {
        name = "PartyInvite",
        rect = Layout.top_center(screen.x, screen.y, hud.InviteTop, hud.InviteWidth, hud.InviteHeight),
        z_order = Tokens.Z.HUD_POPUP_BG,
        visible = false,
      })
      invite.TouchEnabled = true
      invite.SwallowTouchEnabled = true

      local text = Primitives.label(scope, ctx, {
        name = "PartyInviteText",
        parent = invite,
        rect = Layout.from_top_left(hud.InviteHeight, 16, 8, hud.InviteWidth - 32, 28),
        text = "",
        font_size = Tokens.FONT_SIZE.CAPTION,
        bold = true,
        color = Tokens.COLOR.WHITE,
        outline = true,
        outline_color = Tokens.COLOR.OUTLINE_DARK,
        z_order = 1,
      })

      local countdown = Primitives.label(scope, ctx, {
        name = "PartyInviteCountdown",
        parent = invite,
        rect = Layout.from_top_left(hud.InviteHeight, 16, 40, hud.InviteWidth - 32, 24),
        text = "",
        font_size = Tokens.FONT_SIZE.MICRO,
        bold = false,
        color = Tokens.COLOR.TEXT_GOLD,
        outline = true,
        outline_color = Tokens.COLOR.OUTLINE_DARK,
        z_order = 1,
      })

      local btn_slots = Layout.centered_row(
        hud.InviteWidth,
        hud.InviteButtonY,
        2,
        hud.InviteButtonWidth,
        hud.InviteButtonHeight,
        hud.InviteButtonGap
      )
      local accept = Controls.button(scope, ctx, {
        name = "PartyInviteAccept",
        parent = invite,
        rect = btn_slots[1],
        text = hud.AcceptText,
        variant = "gold",
        font_size = Tokens.FONT_SIZE.CAPTION,
        z_order = 2,
        touch = false,
        on_click = function()
          if type(send) == "function" then send({ action = "Accept" }) end
        end,
      })
      local decline = Controls.button(scope, ctx, {
        name = "PartyInviteDecline",
        parent = invite,
        rect = btn_slots[2],
        text = hud.DeclineText,
        variant = "blue",
        font_size = Tokens.FONT_SIZE.CAPTION,
        z_order = 2,
        touch = false,
        on_click = function()
          if type(send) == "function" then send({ action = "Decline" }) end
        end,
      })

      scope:subscribe(ctx.store.on_server_event, function(event) notice_from_event(ctx, event) end)

      local invite_identity, fallback_expires_at = nil, nil
      scope:effect("PartyHudProjection", function(es)
        local party = es:d(ctx.store.party)
        local hud_visible = es:d(ctx.store.hud_visible) ~= false
        es:d(ctx.clock.second)
        local in_party = hud_visible and party.state == "party"
        panel.Visible = in_party
        leave_btn.Visible = in_party
        if leave_label ~= nil then leave_label.Visible = in_party end
        Controls.set_button_enabled(leave_btn, in_party, "danger")

        local invitation = party.invite
        if invitation then
          local identity = tostring(invitation.fromUserId) .. ":" .. tostring(invitation.expiresAt or "local")
          if identity ~= invite_identity then
            invite_identity = identity
            fallback_expires_at = invitation.expiresAt or (ctx.clock.now() + invitation.expiresInSec)
          end
          local left = math.max(0, math.ceil(fallback_expires_at - ctx.clock.now()))
          local visible = left > 0
          invite.Visible = visible
          Controls.set_button_enabled(accept, visible, "gold")
          Controls.set_button_enabled(decline, visible, "blue")
          text.Text = tostring(invitation.fromName or invitation.fromUserId) .. hud.InviteText
          countdown.Text = tostring(left) .. hud.InviteCountdownText
        else
          invite_identity, fallback_expires_at = nil, nil
          invite.Visible = false
          Controls.set_button_enabled(accept, false, "gold")
          Controls.set_button_enabled(decline, false, "blue")
          text.Text, countdown.Text = "", ""
        end
      end)

      local last_zone_kind = nil
      scope:effect("ZonePvpBadgeProjection", function(es)
        local zone_id = es:d(ctx.store.zone_id)
        local zone_name = es:d(ctx.store.zone_name)
        local hud_visible = es:d(ctx.store.hud_visible) ~= false
        local has_zone = type(zone_id) == "string" and zone_id ~= ""
        if not has_zone then
          zone_badge.Visible = false
          zone_badge_label.Visible = false
          zone_badge_label.Text = ""
          return
        end

        local is_safe = zone_id == SAFE_ZONE_ID
        local kind = is_safe and "safe" or "pk"
        if last_zone_kind ~= nil and last_zone_kind ~= kind then
          ViewUtil.notify(ctx, is_safe and ZONE_NOTICE_ENTER_SAFE or ZONE_NOTICE_ENTER_PK)
        end
        last_zone_kind = kind

        local display_name = resolve_zone_display_name(zone_id, zone_name)
        zone_badge.Color = Tokens.color(is_safe and ZONE_BADGE_SAFE_BG or ZONE_BADGE_PK_BG)
        zone_badge_label.TextColor = Tokens.color(is_safe and ZONE_BADGE_SAFE_TEXT or ZONE_BADGE_PK_TEXT)
        zone_badge_label.Text = is_safe
          and (display_name .. " · 安全免伤区")
          or (display_name .. " · 可PK区（同队免伤）")
        zone_badge.Visible = hud_visible
        zone_badge_label.Visible = hud_visible
      end)
    end,
  }
end

function SquadView.member_spec()
  return {
    items = function(es, store)
      local party = es:d(store.party)
      if party.state ~= "party" then return {} end
      local rows = {}
      for _, row in ipairs(party.members) do
        if not row.self and #rows < GameCfg.Party.HUD.MaxRows then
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
      local hud = GameCfg.Party.HUD
      local panel = ctx.root_node:FindFirstChild("PartyHud", true) or ctx.root_node
      local uid = tostring(item_signal:now().userId)
      local total_h = panel_height(hud)
      local row_w, row_h, row_gap = hud.RowWidth, hud.RowHeight, hud.RowGap
      local bar_w, bar_h = hud.BarWidth, hud.BarHeight

      local row = Primitives.capsule(scope, ctx, {
        name = "PartyMember" .. uid,
        parent = panel,
        rect = Layout.from_top_left(total_h, 0, 0, row_w, row_h),
        z_order = 1,
        visible = true,
      })

      local name = Primitives.label(scope, ctx, {
        name = "PartyMemberName" .. uid,
        parent = row,
        rect = Layout.from_top_left(row_h, 12, 4, 116, 24),
        text = "",
        font_size = Tokens.FONT_SIZE.MICRO,
        bold = true,
        color = Tokens.COLOR.WHITE,
        outline = true,
        outline_color = Tokens.COLOR.OUTLINE_DARK,
        align_x = 0,
        align_y = 1,
        z_order = 1,
      })

      local health_text = Primitives.label(scope, ctx, {
        name = "PartyHealthText" .. uid,
        parent = row,
        rect = Layout.from_top_right(row_w, row_h, 12, 4, 88, 24),
        text = "",
        font_size = Tokens.FONT_SIZE.MICRO,
        bold = false,
        color = Tokens.COLOR.TEXT_SOFT_WHITE,
        outline = true,
        outline_color = Tokens.COLOR.OUTLINE_DARK,
        align_x = 2,
        align_y = 1,
        z_order = 1,
      })

      local bar_bg = Primitives.image(scope, ctx, {
        name = "PartyHealthBar" .. uid,
        parent = row,
        rect = Layout.from_top_left(row_h, 12, 32, bar_w, bar_h),
        image = Tokens.ASSET.BAR_BG,
        color = Tokens.COLOR.HUD_BAR_BG,
        opacity = Tokens.OPACITY.SOLID,
        z_order = 1,
      })

      local fill = ctx.create_node(scope, "EUILoadingBar", {
        Name = "PartyHealthFill" .. uid,
        Parent = bar_bg,
        Position = Tokens.vec2(bar_w / 2, bar_h / 2),
        Size = Tokens.vec2(bar_w - 4, bar_h - 4),
        Image = Tokens.ASSET.BAR_FILL,
        Direction = 0,
        Percent = 100,
        Visible = true,
        LocalZOrder = 1,
      })
      fill.Color = ViewUtil.color(Tokens.COLOR.HEALTH)
      fill.TouchEnabled = false
      fill.SwallowTouchEnabled = false

      scope:effect("PartyMemberProjection", function(es)
        local value = es:d(item_signal)
        local health = value.health or 0
        local maximum = value.max_health or 0
        local top = (value.index - 1) * (row_h + row_gap)
        Layout.apply(row, Layout.from_top_left(total_h, 0, top, row_w, row_h))
        row.Visible = true
        name.Text = value.name
        health_text.Text = tostring(health) .. " / " .. tostring(maximum)
        local ratio = maximum > 0 and math.max(0, math.min(1, health / maximum)) or 0
        fill.Percent = ratio * 100
      end)
    end,
  }
end

-- 抢救入口（state / driver_spec / bubble_spec）的参数集中在 RescueView 的预设里，这里只绑定本视图的入口。
local RescueApi = RescueView.view_api("squad")

SquadView.rescue_state = RescueApi.state
SquadView.rescue_driver_spec = RescueApi.driver_spec
SquadView.rescue_bubble_spec = RescueApi.bubble_spec

local function read_player_user_id(player)
  if not ViewUtil.is_record(player) then
    return nil
  end
  local ok, user_id = pcall(function() return player.UserId end)
  if not ok then
    print("[SquadView] 读取玩家 UserId 失败", tostring(user_id))
    return nil
  end
  return type(user_id) == "number" and user_id or nil
end

local function read_player_phase(player)
  if not ViewUtil.is_record(player) then
    return nil
  end
  local ok, phase = pcall(function()
    if type(player.GetAttribute) == "function" then
      return player:GetAttribute("SurvivalPhase")
    end
    return nil
  end) -- 兼容测试替身未实现 GetAttribute
  if not ok then
    print("[SquadView] 读取玩家 SurvivalPhase 失败", tostring(phase))
    return nil
  end
  return phase
end

local function read_player_position(player)
  if not ViewUtil.is_record(player) then
    return nil
  end
  local ok, pos = pcall(function()
    local character = player.Character
    return character and character.Position or nil
  end)
  if not ok or pos == nil then
    if not ok then
      print("[SquadView] 读取玩家位置失败", tostring(pos))
    end
    return nil
  end
  local x, y, z = ViewUtil.read_vec3(pos)
  if x == nil then
    return nil
  end
  return { x = x, y = y, z = z }
end

local function build_party_context(party)
  local members = {}
  local is_full = false
  if type(party) == "table" and party.state == "party" and type(party.members) == "table" then
    if #party.members >= GameCfg.Party.MaxMembers then
      is_full = true
    end
    for _, row in ipairs(party.members) do
      if type(row) == "table" and row.userId ~= nil then
        members[row.userId] = true
      end
    end
  end
  return members, is_full
end

local function collect_invite_targets(shared, party, position, hud_visible)
  if hud_visible == false then
    return {}, false
  end
  local member_ids, is_full = build_party_context(party)
  if is_full then
    return {}, false
  end

  local me = type(shared.get_local_player) == "function" and shared.get_local_player() or nil
  local me_uid = me ~= nil and read_player_user_id(me) or nil
  local players = type(shared.get_players) == "function" and shared.get_players() or {}
  local range = GameCfg.Party.InviteRange
  local range_sq = range * range
  local list = {}
  local has_candidates = false

  for _, player in ipairs(players) do
    if player ~= me then
      local user_id = read_player_user_id(player)
      if user_id ~= nil and user_id ~= me_uid and not member_ids[user_id] then
        local phase = read_player_phase(player)
        if not EXCLUDED_INVITE_PHASES[phase] then
          has_candidates = true
          if position ~= nil then
            local target_pos = read_player_position(player)
            local dist_sq = target_pos ~= nil and ViewUtil.distance_sq_xz(position, target_pos) or nil
            if dist_sq ~= nil and dist_sq <= range_sq then
              list[#list + 1] = { userId = user_id, position = target_pos }
            end
          end
        end
      end
    end
  end

  table.sort(list, function(a, b)
    return a.userId < b.userId
  end)
  return list, has_candidates
end

local function sync_invite_node_positions(shared, list)
  if Vector3 == nil or type(Vector3.New) ~= "function" then
    return
  end
  local scene_nodes = shared.scene_nodes
  if type(scene_nodes) ~= "table" then
    return
  end
  for _, row in ipairs(list) do
    local node = scene_nodes[row.userId]
    local pos = row.position
    if node ~= nil and pos ~= nil then
      pcall(function()
        node.Position = Vector3.New(pos.x, pos.y + INVITE_BUBBLE_HEIGHT, pos.z)
      end) -- 兼容测试替身与已销毁场景节点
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
      local watch_active = RescueView.create_state("SquadInviteDriver.watch_active").rows
      watch_active:set(false)

      local function refresh()
        local list, has_candidates = collect_invite_targets(
          shared,
          ctx.store.party:now(),
          ctx.store.position:now(),
          ctx.store.hud_visible:now()
        )
        shared.rows:set(list)
        sync_invite_node_positions(shared, list)
        if watch_active:now() ~= has_candidates then
          watch_active:set(has_candidates)
        end
      end

      scope:effect("SquadInviteDriverSync", function(es)
        es:d(ctx.store.party)
        es:d(ctx.store.position)
        es:d(ctx.store.hud_visible)
        es:d(ctx.clock.second)
        refresh()
      end)

      scope:phase("SquadInviteDriverWatchPhase", watch_active, function(ps)
        ps:subscribe(ctx.clock.on_frame, refresh)
      end)
    end,
  }
end

function SquadView.invite_bubble_spec(shared)
  return {
    items = function(es)
      return es:d(shared.rows)
    end,
    key_of = function(row)
      return "party_invite:" .. tostring(row.userId)
    end,
    mount = function(scope, ctx, item_signal)
      local row = item_signal:now()
      local uid_str = tostring(row.userId)
      local scene_name = "SceneNodePartyInvite_" .. uid_str
      ---@type any
      local node = ViewUtil.create_anchor_scene_node(
        scope,
        ctx,
        row,
        INVITE_BUBBLE_HEIGHT,
        "party_invite",
        scene_name
      )
      if node ~= nil then
        pcall(function() node.Name = scene_name end) -- 确保宿主场景节点名字统一
        if type(shared.scene_nodes) == "table" then
          shared.scene_nodes[row.userId] = node
          scope:on_cleanup(function()
            if shared.scene_nodes[row.userId] == node then
              shared.scene_nodes[row.userId] = nil
            end
          end)
        end
      end

      local ok, err = pcall(function()
        Controls.button(scope, ctx, {
          name = "BtnPartyInvite" .. uid_str,
          parent = node,
          rect = Layout.rect(0, 0, INVITE_BTN_WIDTH, INVITE_BTN_HEIGHT),
          text = INVITE_PROMPT_TEXT,
          variant = "gold",
          font_size = Tokens.FONT_SIZE.BODY,
          z_order = Tokens.Z.HUD_CONTENT,
          on_click = function()
            local latest = item_signal:now() or row
            local send = ctx.services and ctx.services.send_party
            if type(send) == "function" then
              send({ action = "Invite", targetUserId = latest.userId })
            end
          end,
        })
      end)
      if not ok then
        if node ~= nil then
          pcall(function() node:Destroy() end) -- 按钮创建失败时回收已建场景节点
        end
        print("[SquadView] 组队邀请按钮创建失败", uid_str, tostring(err))
      end
    end,
  }
end

return SquadView
