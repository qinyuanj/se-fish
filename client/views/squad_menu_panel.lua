-- 统一菜单「组队」页内嵌内容（归属 L2 client.views）：
-- 展示当前小队成员、退出小队按钮（BtnSquadLeave）与附近可邀请玩家列表。

local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")

local SquadMenuPanel = {}

local function squad_send(send, action)
  if type(send) == "function" then send({ action = action }) end
end

--- 挂载统一菜单内的「组队」页内容。
---@param scope table
---@param ctx table
---@param parent any
---@param opts table|nil { width?, height?, pad?, top_offset?, invite_state? }
function SquadMenuPanel.mount_content(scope, ctx, parent, opts)
  opts = opts or {}
  local area_w, area_h = opts.width or 960, opts.height or 520
  local pad, top_y = opts.pad or 24, opts.top_offset or 8
  local content_w = area_w - pad * 2
  local card_h = Layout.snap4(area_h - top_y - 16, 200)
  local col_w = Layout.snap4(math.floor((content_w - 20) / 2), 240)
  local send = ctx.services and ctx.services.send_squad

  local left_card = Primitives.image(scope, ctx, {
    name = "SquadMembersCard", parent = parent,
    rect = Layout.from_top_left(area_h, pad, top_y, col_w, card_h),
    image = Tokens.ASSET.BLOCK, color = Tokens.COLOR.MODAL_SURFACE, z_order = 1,
  })
  Primitives.label(scope, ctx, {
    name = "LabelSquadMembersTitle", parent = left_card,
    rect = Layout.from_top_left(card_h, 20, 16, col_w - 40, 32),
    text = "当前小队", font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.TEXT_DARK, align_x = 0, align_y = 1, z_order = 2,
  })
  local members_label = Primitives.label(scope, ctx, {
    name = "LabelSquadMembersList", parent = left_card,
    rect = Layout.from_top_left(card_h, 20, 56, col_w - 40, math.max(80, card_h - 140)),
    text = "当前未加入小队", font_size = Tokens.FONT_SIZE.CAPTION,
    color = Tokens.COLOR.TEXT_DARK, align_x = 0, align_y = 0, z_order = 2,
  })
  local leave_btn = Controls.button(scope, ctx, {
    name = "BtnSquadLeave", parent = left_card,
    rect = Layout.from_top_left(card_h, 20, card_h - 68, 160, 48),
    text = "退出小队", variant = "danger", font_size = Tokens.FONT_SIZE.CAPTION,
    z_order = 2, visible = false, touch = false,
    on_click = function() squad_send(send, "Leave") end,
  })

  local right_w = content_w - col_w - 20
  local right_card = Primitives.image(scope, ctx, {
    name = "SquadNearbyCard", parent = parent,
    rect = Layout.from_top_left(area_h, pad + col_w + 20, top_y, right_w, card_h),
    image = Tokens.ASSET.BLOCK, color = Tokens.COLOR.MODAL_SURFACE, z_order = 1,
  })
  Primitives.label(scope, ctx, {
    name = "LabelSquadNearbyTitle", parent = right_card,
    rect = Layout.from_top_left(card_h, 20, 16, right_w - 40, 32),
    text = "附近可邀请玩家", font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.TEXT_DARK, align_x = 0, align_y = 1, z_order = 2,
  })
  local nearby_empty = Primitives.label(scope, ctx, {
    name = "LabelSquadNearbyEmpty", parent = right_card,
    rect = Layout.from_top_left(card_h, 20, 60, right_w - 40, 40),
    text = "附近暂无可邀请玩家", font_size = Tokens.FONT_SIZE.CAPTION,
    color = Tokens.COLOR.TEXT_MUTED, align_x = 0, align_y = 1, z_order = 2,
  })

  local invite_rows = {}
  local row_btn_w = 104
  local row_name_w = Layout.snap4(right_w - 40 - row_btn_w - 12, 120)
  for i = 1, 5 do
    local row_top = 60 + (i - 1) * 56
    if row_top + 48 <= card_h - 12 then
      local name_lbl = Primitives.label(scope, ctx, {
        name = "LabelSquadNearby_" .. tostring(i), parent = right_card,
        rect = Layout.from_top_left(card_h, 20, row_top, row_name_w, 48),
        text = "", font_size = Tokens.FONT_SIZE.CAPTION, color = Tokens.COLOR.TEXT_DARK,
        align_x = 0, align_y = 1, visible = false, z_order = 2,
      })
      local entry_ref = { uid = nil }
      local inv_btn = Controls.button(scope, ctx, {
        name = "BtnSquadInviteRow_" .. tostring(i), parent = right_card,
        rect = Layout.from_top_left(card_h, right_w - 20 - row_btn_w, row_top, row_btn_w, 48),
        text = "邀请", variant = "gold", font_size = Tokens.FONT_SIZE.CAPTION,
        visible = false, touch = false, z_order = 2,
        on_click = function()
          if entry_ref.uid ~= nil and type(send) == "function" then
            send({ action = "Invite", targetUserId = entry_ref.uid })
          end
        end,
      })
      invite_rows[#invite_rows + 1] = { label = name_lbl, btn = inv_btn, ref = entry_ref }
    end
  end

  scope:effect("UnifiedSquadProjection", function(es)
    local squad = es:d(ctx.store.squad)
    local in_squad = type(squad) == "table" and squad.state == "squad"
    leave_btn.Visible = in_squad
    Controls.set_button_enabled(leave_btn, in_squad, "danger")
    if in_squad and type(squad.members) == "table" and #squad.members > 0 then
      local lines = {}
      for _, m in ipairs(squad.members) do
        local tag = m.self and "（自己）" or ""
        local hp = (m.health ~= nil and m.max_health ~= nil)
          and string.format("  HP %d/%d", math.floor(m.health), math.floor(m.max_health)) or ""
        lines[#lines + 1] = string.format("%s%s%s", tostring(m.name or m.userId), tag, hp)
      end
      members_label.Text = table.concat(lines, "\n")
    else
      members_label.Text = "当前未加入小队，靠近其他玩家可发起组队邀请。"
    end

    local invite_state = opts.invite_state
    local nearby = (type(invite_state) == "table" and invite_state.rows ~= nil) and es:d(invite_state.rows) or {}
    nearby_empty.Visible = #nearby == 0
    for i, slot in ipairs(invite_rows) do
      local target = nearby[i]
      if target ~= nil then
        slot.ref.uid = target.userId
        local display_name = type(target.name) == "string" and target.name ~= "" and target.name or "附近玩家"
        slot.label.Text = display_name
        slot.label.Visible = true
        slot.btn.Visible = true
        Controls.set_button_enabled(slot.btn, true, "gold")
      else
        slot.ref.uid = nil
        slot.label.Visible = false
        slot.btn.Visible = false
        slot.btn.TouchEnabled = false
      end
    end
  end)
end

return SquadMenuPanel
