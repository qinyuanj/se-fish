local ClientHostAdapter = require("client.host.host_adapter")
local GameCfg = require("common.rules.game_cfg")
local GrillCurve = require("common.rules.grill_curve")
local Protocol = require("common.rules.protocol")
local ZoneMarkers = require("common.rules.zone_markers")
local Spoke = require("common.packages.spoke.api")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local ReelOverlayView = require("client.views.reel_overlay_view")

local State = Spoke.State
local GrillView = {}

local PANEL_W, PANEL_H, PANEL_BOTTOM, PAD_X = 720, 100, 176, 20
local TAKEOUT_W, CLOSE_W, BTN_H, BTN_GAP = 132, 96, 56, 12
local CONFIRM_BTN_W = 96
local TOKEN_CONFIRM_TEXT = "这是信物，确定要烤吗？"
local OUT_OF_RANGE_TEXT = "离烧烤架太远了"

local function held_signature(item_bar)
  if type(item_bar) ~= "table" then return "" end
  local slot = item_bar.selectedSlot
  local slots = type(item_bar.slots) == "table" and item_bar.slots or nil
  local entry = slot ~= nil and slots ~= nil and slots[slot] or nil
  if type(entry) ~= "table" then return tostring(slot or "") .. ":" end
  return tostring(slot or "") .. ":" .. tostring(entry.itemId or "")
end

local function in_grill_range(position, character, anchor_pos)
  if position == nil or anchor_pos == nil then return true end
  local radius = ClientHostAdapter.interaction_radius(character, GameCfg.Grill.Radius)
  local dist_sq = ViewUtil.distance_sq_xz(position, anchor_pos)
  return dist_sq ~= nil and dist_sq <= radius * radius
end

local function in_any_grill_range(position, character, anchors, zone_snapshot, arbiter)
  if position == nil then return true end
  local checked = false
  if type(anchors) == "table" then
    for _, entry in ipairs(anchors) do
      if type(entry) == "table" and entry.position ~= nil then
        checked = true
        if in_grill_range(position, character, entry.position) then return true end
      end
    end
  end
  local snap = zone_snapshot or (arbiter and arbiter:get_snapshot())
  if type(snap) == "table" and snap.ready then
    for _, point in ipairs((GameCfg.Grill and GameCfg.Grill.Points) or {}) do
      local pos = ZoneMarkers.anchor_position_of(snap, point.AnchorName)
      if pos ~= nil then
        checked = true
        if in_grill_range(position, character, pos) then return true end
      end
    end
  end
  return not checked
end

local function item_name(item_id)
  local definition = item_id and GameCfg.Items.Definitions[item_id]
  return definition and definition.Name or tostring(item_id or "")
end

local function active_grill(snapshot)
  return type(snapshot) == "table" and (snapshot.state == "cooking" or snapshot.state == "ready")
end

local function ensure_shared(shared)
  shared = type(shared) == "table" and shared or {}
  if shared.seq == nil then shared.seq = 0 end
  if shared.panel_hidden == nil then shared.panel_hidden = State.new("GrillView.panel_hidden", false) end
  if shared.token_confirm == nil then shared.token_confirm = State.new("GrillView.token_confirm", false) end
  return shared
end

function GrillView.new_shared()
  return ensure_shared({})
end

local function send_grill(ctx, shared, action, confirm)
  local services = ctx.services or {}
  if type(services.send_grill) ~= "function" then return end
  local seq
  if type(services.next_seq) == "function" then
    seq = services.next_seq()
  else
    shared.seq = (shared.seq or 0) + 1
    seq = shared.seq
  end
  local payload = { action = action, seq = seq }
  if confirm then payload.confirm = true end
  services.send_grill(payload)
end

local function sweet_spot_rect(bar_w, bar_h)
  local g = GameCfg.Grill or {}
  local burn_sec = (type(g.BurnSec) == "number" and g.BurnSec > 0) and g.BurnSec or 4.5
  local rise_sec = type(g.RiseSec) == "number" and g.RiseSec or 2.0
  local hold_sec = type(g.HoldSec) == "number" and g.HoldSec or 0.5
  local fill_w, fill_h = math.max(4, bar_w - 8), math.max(4, bar_h - 8)
  local start_ratio = math.max(0, math.min(1, rise_sec / burn_sec))
  local width_ratio = math.max(0, math.min(1 - start_ratio, hold_sec / burn_sec))
  local spot_w = Layout.snap4(fill_w * width_ratio, 12)
  local spot_left = 4 + fill_w * start_ratio
  local spot_cx = math.min(4 + fill_w - spot_w / 2, spot_left + spot_w / 2)
  return Layout.rect(spot_cx, bar_h / 2, spot_w, fill_h)
end

---@class GrillHandle: table<string, any>
---@type GrillHandle
local GrillBehavior = {}

--- 刷新时间、倍率与进度条；文案没变就不写节点。
---@param self GrillHandle
---@param snapshot table|nil
function GrillBehavior.render_progress(self, snapshot)
  if type(snapshot) ~= "table" then return end
  local g = GameCfg.Grill
  ---@type number
  local elapsed = type(snapshot.startedAt) == "number" and math.max(0, self.ctx.clock.now() - snapshot.startedAt) or 0
  local rate = snapshot.rate ~= nil and snapshot.rate or (GrillCurve.rate(elapsed, g) or 0)
  local time_text = "已烤 " .. GrillCurve.format(elapsed) .. " 秒"
  local rate_text = "倍率 " .. GrillCurve.format(rate)
  if time_text ~= self.last_time_text then self.last_time_text = time_text; self.time_label.Text = time_text end
  if rate_text ~= self.last_rate_text then self.last_rate_text = rate_text; self.rate_label.Text = rate_text end
  if self.progress ~= nil then
    local burn_sec = g.BurnSec or 4.5
    local pct = burn_sec > 0 and math.max(0, math.min(100, (elapsed / burn_sec) * 100)) or 0
    self.progress.set_percent(pct)
  end
end

--- 焦糊提示每轮只发一次。
---@param self GrillHandle
function GrillBehavior.notice_burnt(self)
  if self.burnt_noticed then return end
  self.burnt_noticed = true
  ViewUtil.notify(self.ctx, GameCfg.Grill.BurntText)
end

--- 切换面板内「正常烤制」与「信物内联确认」两组控件可见性。
---@param self GrillHandle
---@param confirm_mode boolean
function GrillBehavior.apply_mode(self, confirm_mode)
  local cook_vis = not confirm_mode
  self.title.Visible = cook_vis
  self.time_label.Visible = cook_vis
  self.rate_label.Visible = cook_vis
  self.progress.bg.Visible = cook_vis
  self.takeout_btn.Visible = cook_vis
  self.close_btn.Visible = cook_vis
  Controls.set_button_enabled(self.takeout_btn, cook_vis, "gold")
  Controls.set_button_enabled(self.close_btn, cook_vis, "blue")

  self.confirm_text.Visible = confirm_mode
  self.confirm_yes.Visible = confirm_mode
  self.confirm_no.Visible = confirm_mode
  Controls.set_button_enabled(self.confirm_yes, confirm_mode, "gold")
  Controls.set_button_enabled(self.confirm_no, confirm_mode, "blue")
end

--- 建烤架深海蓝半透明胶囊面板、进度条（含金色最佳区间高亮）、信物内联确认条与操作按钮。
---@param self GrillHandle
---@param ps table phase scope
function GrillBehavior.mount_panel(self, ps)
  local ctx, shared = self.ctx, self.shared
  local res = Primitives.resolution(ctx, self.options) or { x = 1920, y = 1080 }
  local panel_w = math.min(PANEL_W, Layout.snap4(res.x - 64, 560))
  local panel = Primitives.capsule(ps, ctx, {
    name = "GrillPanel", rect = Layout.bottom_center(res.x, PANEL_BOTTOM, panel_w, PANEL_H),
    z_order = Tokens.Z.HUD_POPUP_BG, visible = true,
  })
  panel.TouchEnabled = true
  panel.SwallowTouchEnabled = true

  local left_w = panel_w - PAD_X * 2 - TAKEOUT_W - BTN_GAP - CLOSE_W - 16
  local rate_w, time_w = 116, 144
  local title_w = math.max(88, left_w - time_w - rate_w - 16)

  local title = Primitives.label(ps, ctx, {
    name = "GrillTitle", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD_X, 8, title_w, 32),
    text = "", font_size = Tokens.FONT_SIZE.BODY, bold = true, color = Tokens.COLOR.TEXT_GOLD,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, align_x = 0, align_y = 1, z_order = 1,
  })
  local time_label = Primitives.label(ps, ctx, {
    name = "GrillTime", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD_X + title_w + 8, 8, time_w, 32),
    text = "", font_size = Tokens.FONT_SIZE.CAPTION, bold = true, color = Tokens.COLOR.WHITE,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, align_x = 1, align_y = 1, z_order = 1,
  })
  local rate_label = Primitives.label(ps, ctx, {
    name = "GrillRate", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD_X + title_w + 8 + time_w + 8, 8, rate_w, 32),
    text = "", font_size = Tokens.FONT_SIZE.CAPTION, bold = true, color = Tokens.COLOR.TEXT_GOLD,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, align_x = 2, align_y = 1, z_order = 1,
  })
  local progress = Controls.progress_bar(ps, ctx, {
    name = "GrillProgress", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD_X, 52, left_w, 36),
    fill_color = Tokens.COLOR.HUNGER, percent = 0, text = "", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 1,
  })
  Primitives.image(ps, ctx, {
    name = "GrillSweetSpot", parent = progress.bg,
    rect = sweet_spot_rect(left_w, 36),
    image = Tokens.ASSET.BLOCK, color = Tokens.COLOR.GOLD,
    opacity = 0.52, z_order = 2, touch = false, swallow = false,
  })
  if progress.label ~= nil then progress.label.LocalZOrder = 3 end

  local takeout_btn = Controls.button(ps, ctx, {
    name = "GrillTakeout", parent = panel,
    rect = Layout.from_top_right(panel_w, PANEL_H, PAD_X + CLOSE_W + BTN_GAP, 20, TAKEOUT_W, BTN_H),
    text = GameCfg.Grill.TakeoutText, variant = "gold", font_size = Tokens.FONT_SIZE.BODY, z_order = 2,
    on_click = function() send_grill(ctx, shared, "Takeout") end,
  })
  local close_btn = Controls.button(ps, ctx, {
    name = "GrillClose", parent = panel,
    rect = Layout.from_top_right(panel_w, PANEL_H, PAD_X, 20, CLOSE_W, BTN_H),
    text = "关闭", variant = "blue", font_size = Tokens.FONT_SIZE.BODY, z_order = 2,
    on_click = function() shared.panel_hidden:set(true) end,
  })

  local confirm_text_w = panel_w - PAD_X * 2 - CONFIRM_BTN_W * 2 - BTN_GAP - 16
  local confirm_text = Primitives.label(ps, ctx, {
    name = "GrillTokenConfirmText", parent = panel,
    rect = Layout.from_top_left(PANEL_H, PAD_X, 24, confirm_text_w, 52),
    text = TOKEN_CONFIRM_TEXT, font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.TEXT_GOLD, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK,
    align_x = 0, align_y = 1, z_order = 2, visible = false,
  })
  local confirm_yes = Controls.button(ps, ctx, {
    name = "GrillTokenConfirmYes", parent = panel,
    rect = Layout.from_top_right(panel_w, PANEL_H, PAD_X + CONFIRM_BTN_W + BTN_GAP, 20, CONFIRM_BTN_W, BTN_H),
    text = "烤", variant = "gold", font_size = Tokens.FONT_SIZE.BODY, z_order = 3, visible = false, touch = false,
    on_click = function()
      shared.token_confirm:set(false)
      send_grill(ctx, shared, "Start", true)
    end,
  })
  local confirm_no = Controls.button(ps, ctx, {
    name = "GrillTokenConfirmNo", parent = panel,
    rect = Layout.from_top_right(panel_w, PANEL_H, PAD_X, 20, CONFIRM_BTN_W, BTN_H),
    text = "算了", variant = "blue", font_size = Tokens.FONT_SIZE.BODY, z_order = 3, visible = false, touch = false,
    on_click = function() shared.token_confirm:set(false) end,
  })

  self.panel, self.title, self.time_label, self.rate_label = panel, title, time_label, rate_label
  self.progress, self.takeout_btn, self.close_btn = progress, takeout_btn, close_btn
  self.confirm_text, self.confirm_yes, self.confirm_no = confirm_text, confirm_yes, confirm_no
  self.last_time_text, self.last_rate_text = nil, nil

  ps:effect("GrillLabels", function(es)
    local snapshot = es:d(ctx.store.grill) or {}
    local confirm_mode = es:d(shared.token_confirm) == true and not active_grill(snapshot)
    panel.Visible = true
    self:apply_mode(confirm_mode)
    if not confirm_mode then
      title.Text = item_name(snapshot.itemId)
      self:render_progress(snapshot)
    end
  end)
  ps:subscribe(ctx.clock.on_frame, function()
    local snapshot = ctx.store.grill:now()
    if active_grill(snapshot) and snapshot.rate == nil then self:render_progress(snapshot) end
  end)
end

--- 烤架状态通知：焦糊只提示一次；不在烤制中时把隐藏面板放回来。
---@param self GrillHandle
---@param es table EffectScope
function GrillBehavior.on_notices(self, es)
  local snapshot = es:d(self.ctx.store.grill)
  local state = type(snapshot) == "table" and snapshot.state or nil
  if state == "burnt" then
    self:notice_burnt()
  else
    self.burnt_noticed = false
    if not active_grill(snapshot) and self.shared.panel_hidden:now() then
      self.shared.panel_hidden:set(false)
    end
  end
end

local FAIL_HANDLERS = {
  ["token-warn"] = function(self)
    self.confirm_held_sig = held_signature(self.ctx.store.item_bar and self.ctx.store.item_bar:now() or nil)
    self.shared.panel_hidden:set(false)
    self.shared.token_confirm:set(true)
  end,
  ["no-fish"] = function(self) ViewUtil.notify(self.ctx, GameCfg.Grill.NoFishText) end,
  ["out-of-range"] = function(self)
    self.shared.token_confirm:set(false)
    ViewUtil.notify(self.ctx, GameCfg.Grill.OutOfRangeText or OUT_OF_RANGE_TEXT)
  end,
  full = function(self) ViewUtil.notify(self.ctx, GameCfg.Grill.FullText) end,
  burnt = function(self) self:notice_burnt() end,
  busy = function(self)
    self.shared.panel_hidden:set(false)
    send_grill(self.ctx, self.shared, "Query")
  end,
}

--- GrillResult 回执：成功分支复位标记，失败分支按原因提示。
---@param self GrillHandle
---@param event any
function GrillBehavior.on_server_event(self, event)
  if type(event) ~= "table" or event.channel ~= Protocol.S2C.GrillResult then return end
  local result = event.payload
  if type(result) ~= "table" then return end
  if result.ok then
    if result.action == "Start" then
      self.burnt_noticed = false
      self.shared.token_confirm:set(false)
      self.shared.panel_hidden:set(false)
    elseif result.action == "Takeout" then
      ViewUtil.notify(self.ctx, GameCfg.Grill.CookedPrefix .. item_name(result.itemId)
        .. "（倍率 " .. GrillCurve.format(result.rate or 1) .. "）")
    end
    return
  end
  local handler = FAIL_HANDLERS[result.reason]
  if handler then handler(self) end
end

--- 挂载烤架面板。
---@param scope table
---@param ctx table
---@param options table|nil
function GrillView.mount(scope, ctx, options)
  options = type(options) == "table" and options or {}
  local shared = ensure_shared(options.shared
    or (ctx.ui_coord and ctx.ui_coord.grill_shared)
    or (ctx.services and ctx.services.grill_shared))
  ---@type GrillHandle
  local self = ViewUtil.merge_methods({
    scope = scope, ctx = ctx, options = options, shared = shared, burnt_noticed = false,
  }, GrillBehavior)

  local active = scope:memo("GrillVisible", function(ms)
    if ReelOverlayView.is_reeling(ms, ctx.store) then return false end
    local cooking = active_grill(ms:d(ctx.store.grill))
    local confirming = ms:d(shared.token_confirm) == true
    return (cooking or confirming) and not ms:d(shared.panel_hidden)
  end)
  scope:phase("GrillPanelPhase", active, function(ps) self:mount_panel(ps) end)
  scope:effect("GrillNotices", function(es) self:on_notices(es) end)
  scope:effect("GrillTokenConfirmGuard", function(es)
    local confirming = es:d(shared.token_confirm) == true
    local item_bar = ctx.store.item_bar ~= nil and es:d(ctx.store.item_bar) or nil
    local position = ctx.store.position ~= nil and es:d(ctx.store.position) or nil
    local character = ctx.store.local_character ~= nil and es:d(ctx.store.local_character) or nil
    if not confirming then
      self.confirm_held_sig = nil
      return
    end
    local current_sig = held_signature(item_bar)
    if self.confirm_held_sig ~= nil and current_sig ~= self.confirm_held_sig then
      self.confirm_held_sig = nil
      shared.token_confirm:set(false)
      return
    end
    if position ~= nil and not in_any_grill_range(position, character, options.anchors,
      ctx.services and ctx.services.zone_snapshot, ctx.ui_coord and ctx.ui_coord.interact_arbiter) then
      self.confirm_held_sig = nil
      shared.token_confirm:set(false)
    end
  end)
  scope:subscribe(ctx.store.on_server_event, function(event) self:on_server_event(event) end)
end

function GrillView.spec(options)
  return ViewUtil.hud_spec("Grill", GrillView.mount, options)
end

function GrillView.bubble_spec(options)
  options = type(options) == "table" and options or {}
  return {
    items = function(es, store, ctx)
      local arbiter = ctx and ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil
      if arbiter then arbiter:watch(es) end
      local position, character = es:d(store.position), es:d(store.local_character)
      local list = {}
      if position == nil then return list end
      local radius = ClientHostAdapter.interaction_radius(character, GameCfg.Grill.Radius)
      local radius_sq = radius * radius
      for index, entry in ipairs(options.anchors or {}) do
        local dist_sq = ViewUtil.distance_sq_xz(position, entry.position)
        local name = entry.name or (entry.point and entry.point.AnchorName) or ("Grill_" .. tostring(index))
        if dist_sq ~= nil and dist_sq <= radius_sq
          and (not arbiter or arbiter:is_exclusive(position, character, name)) then
          list[#list + 1] = { index = entry.index or index, name = name, position = entry.position }
        end
      end
      return list
    end,
    key_of = function(entry)
      return "grill:" .. tostring(entry.index) .. ":" .. tostring(entry.name)
    end,
    mount = function(scope, ctx, item_signal)
      local shared = ensure_shared(options.shared
        or (ctx.ui_coord and ctx.ui_coord.grill_shared)
        or (ctx.services and ctx.services.grill_shared))
      local entry = item_signal:now()
      local suffix = tostring(entry.index)
      local node = ViewUtil.create_anchor_scene_node(
        scope, ctx, entry, GameCfg.Grill.BubbleHeight, "grill", "SceneNodeGrill_" .. suffix
      )
      local bw = Layout.snap4(GameCfg.InteractionBubble.Width, 184)
      local bh = Layout.snap4(GameCfg.InteractionBubble.Height, 64)
      Controls.button(scope, ctx, {
        name = "BtnGrill" .. suffix, parent = node, rect = Layout.rect(bw / 2, bh / 2, bw, bh),
        text = InteractPromptArbiter.facility_prompt("grill"), variant = "gold",
        font_size = Tokens.FONT_SIZE.BUTTON, z_order = 1,
        on_click = function()
          if active_grill(ctx.store.grill:now()) then
            shared.panel_hidden:set(false)
            send_grill(ctx, shared, "Query")
          else
            send_grill(ctx, shared, "Start", false)
          end
        end,
      })
      scope:on_cleanup(function()
        if shared.token_confirm:now() ~= true then return end
        local position = ctx.store.position:now()
        local character = ctx.store.local_character:now()
        if position ~= nil and in_grill_range(position, character, entry.position) then return end
        shared.token_confirm:set(false)
      end)
    end,
  }
end

return GrillView
