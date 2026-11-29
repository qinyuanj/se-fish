local GameCfg = require("common.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local RescueView = require("client.views.rescue_view")

local SquadView = {}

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
      local panel = Primitives.container(scope, ctx, {
        name = "PartyHud",
        rect = Layout.from_top_right(screen.x, screen.y, right_offset, hud.MarginTop, hud.RowWidth, panel_h),
        z_order = Tokens.Z.HUD_CONTENT,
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

      local send = ctx.services and ctx.services.send_party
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
        es:d(ctx.clock.second)
        panel.Visible = party.state == "party"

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

return SquadView
