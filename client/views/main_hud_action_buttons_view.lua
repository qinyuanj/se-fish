-- Spoke 主 HUD 右侧动作键视图（ADR-0032 / #297-B3b1，归属 L2 client.views）：
-- 负责右侧主动作键 ItemAction2 装配、呼吸与上钩高亮、backpack_open 展开遮挡隐藏（ItemDiscard 已下线）。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local MainHudLayout = require("client.rules.main_hud_layout")
local ViewUtil = require("client.views.view_util")
local MainHudActionButtonsProjection = require("client.views.main_hud_action_buttons_projection")

local State = Spoke.State

local MainHudActionButtonsView = {}

local COLORS = MainHudActionButtonsProjection.COLORS
local make_color = ViewUtil.color
local resolve_mode = MainHudActionButtonsProjection.resolve_mode
local cast_action_color = MainHudActionButtonsProjection.cast_action_color

---@class MainHudActionButtonsHandle: table<string, any>
---@type MainHudActionButtonsHandle
local ActionBehavior = {}

---@param self MainHudActionButtonsHandle
---@param payload table
function ActionBehavior.emit_operate(self, payload)
  local services = type(self.ctx) == "table" and self.ctx.services or nil
  if type(services) ~= "table" then return end
  if type(services.send_hud_operate) == "function" then
    services.send_hud_operate(payload)
    return
  end
  if type(services.send_item_bar) ~= "function" then return end
  self.op_seq = self.op_seq + 1
  local body = { action = "Operate", seq = self.op_seq }
  for k, v in pairs(payload) do body[k] = v end
  services.send_item_bar(body)
end

---@param self MainHudActionButtonsHandle
---@return number
function ActionBehavior.breath_remaining(self)
  return self.breath_until == nil and 0 or math.max(0, self.breath_until - self.ctx.clock.now())
end

---@param self MainHudActionButtonsHandle
---@return boolean
function ActionBehavior.is_interactive(self)
  if self.ctx.store.hud_visible:now() == false then return false end
  if self.backpack_open ~= nil and self.backpack_open:now() == true then return false end
  return true
end

---@param self MainHudActionButtonsHandle
---@param cast any
---@return boolean
function ActionBehavior.current_reel_active(self, cast)
  if self.reel_active_sig ~= nil then return self.reel_active_sig:now() == true end
  return self.is_reel_active_fn(cast) == true
end

---@param self MainHudActionButtonsHandle
function ActionBehavior.apply_breath_ui(self)
  if not self:is_interactive() then return end
  local mode, _, special_effect = resolve_mode(
    self.ctx.store.item_bar:now(), self.ctx.store.cast:now(), self.ctx.store.special_item:now()
  )
  if mode ~= "special" or special_effect ~= "godzilla" then return end
  local left = self:breath_remaining()
  self.label_action.Text = left > 0 and string.format("吐息冷却 %d秒", math.ceil(left)) or "原子吐息"
  self.btn_action.TouchEnabled = left <= 0
end

---@param self MainHudActionButtonsHandle
function ActionBehavior.apply_hook_alert_color(self)
  if not self:is_interactive() then return end
  local cast = self.ctx.store.cast:now()
  local mode, phase = resolve_mode(self.ctx.store.item_bar:now(), cast, self.ctx.store.special_item:now())
  if mode ~= "hooked" then return end
  local reel_flag = self:current_reel_active(cast)
  local now = self.ctx.clock.now()
  local alert_now = (reel_flag and self.hook_alert_until ~= nil and now < self.hook_alert_until) and now or nil
  local normal_color = cast_action_color(phase, alert_now)
  self.btn_action.ButtonNormalColor = normal_color
  self.btn_action.ButtonPressColor = alert_now ~= nil and normal_color or make_color(COLORS.PRESS)
end

---@param self MainHudActionButtonsHandle
---@param es table
function ActionBehavior.sync_breath(self, es)
  local special_item = es:d(self.ctx.store.special_item)
  if type(special_item) == "table" and special_item.effect == "godzilla"
      and Number.is_finite_number(special_item.breathRemaining) and special_item.breathRemaining > 0 then
    self.breath_until = self.ctx.clock.now() + special_item.breathRemaining
    self.breath_active:set(true)
  else
    self.breath_until = nil
    self.breath_active:set(false)
  end
end

---@param self MainHudActionButtonsHandle
---@param ps table
function ActionBehavior.run_breath_phase(self, ps)
  local clock = self.ctx.clock
  ps:subscribe(clock.on_second, function()
    if self.breath_until == nil or clock.now() >= self.breath_until then
      self.breath_until = nil
      self.breath_active:set(false)
    end
    self:apply_breath_ui()
  end)
end

---@param self MainHudActionButtonsHandle
---@param es table
function ActionBehavior.sync_hook_alert(self, es)
  local cast = es:d(self.ctx.store.cast)
  local phase = type(cast) == "table" and cast.phase or "idle"
  local session = type(cast) == "table" and cast.reelSession or nil
  if phase == "hooked" and session ~= nil then
    if session ~= self.alerted_session then
      self.alerted_session = session
      self.hook_alert_until = self.ctx.clock.now() + GameCfg.HookAlert.DurationSec
    end
    self.hook_alert_active:set(self.hook_alert_until ~= nil and self.ctx.clock.now() < self.hook_alert_until)
  else
    self.hook_alert_until = nil
    self.hook_alert_active:set(false)
  end
end

---@param self MainHudActionButtonsHandle
---@param ps table
function ActionBehavior.run_hook_alert_phase(self, ps)
  local clock = self.ctx.clock
  self:apply_hook_alert_color()
  ps:subscribe(clock.on_frame, function()
    if self.hook_alert_until == nil or clock.now() >= self.hook_alert_until then
      self.hook_alert_until = nil
      self.hook_alert_active:set(false)
    end
    self:apply_hook_alert_color()
  end)
  ps:on_cleanup(function() self:apply_hook_alert_color() end)
end

---@param self MainHudActionButtonsHandle
function ActionBehavior.bind_state_sync(self)
  local s = self.s
  s:effect("BreathCooldownSync", function(es) self:sync_breath(es) end)
  s:phase("BreathCooldownPhase", self.breath_active, function(ps) self:run_breath_phase(ps) end)
  s:effect("HookAlertSync", function(es) self:sync_hook_alert(es) end)
  s:phase("HookAlertPhase", self.hook_alert_active, function(ps) self:run_hook_alert_phase(ps) end)
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table
---@param resolution table|nil
---@return MainHudActionButtonsHandle
local function new_view(s, ctx, options, resolution)
  ---@type MainHudActionButtonsHandle
  local view = {
    s = s, ctx = ctx, options = options, resolution = resolution, op_seq = 0,
    backpack_open = options.backpack_open, reel_active_sig = options.reel_active,
    is_reel_active_fn = options.is_reel_active or function(cast)
      return type(cast) == "table" and cast.phase == "hooked" and cast.reelSession ~= nil
    end,
    on_reel_click = options.on_reel_click or function() end,
    btn_action = nil, label_action = nil,
    custom_send_operate = options.send_operate ~= nil,
    breath_until = nil, breath_active = State.new("MainHudActionButtonsView.breath_active", false),
    alerted_session = nil, hook_alert_until = nil,
    hook_alert_active = State.new("MainHudActionButtonsView.hook_alert_active", false),
    flying_held = false,
  }
  ViewUtil.merge_methods(view, ActionBehavior)
  ViewUtil.merge_methods(view, MainHudActionButtonsProjection.Behavior)
  view.send_operate = options.send_operate or function(payload) view:emit_operate(payload) end
  view.send_eat_slot = options.send_eat_slot or function(slot)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) == "table" and type(services.send_item_bar) == "function" then
      services.send_item_bar({ action = "EatSlot", value = slot })
      return true
    end
    return false
  end
  view.send_cast = options.send_cast or function(action, extra)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) ~= "table" or type(services.send_cast) ~= "function" then return end
    local body = { action = action }
    for k, v in pairs(extra or {}) do body[k] = v end
    services.send_cast(body)
  end
  view.send_special = options.send_special or function(payload)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) == "table" and type(services.send_special) == "function" then services.send_special(payload) end
  end
  view.layout_sig = options.layout or s:memo("ActionButtonsLayout", function(ms)
    return MainHudLayout.from_resolution(resolution, ViewUtil.item_bar_slots(ms:d(ctx.store.item_bar), true))
  end)
  view.initial_layout = (options.layout ~= nil and options.layout:now())
    or MainHudLayout.from_resolution(resolution, ViewUtil.item_bar_slots(ctx.store.item_bar:now(), true))
  return view
end

---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table|nil
function MainHudActionButtonsView.mount(s, ctx, options)
  options = options or {}
  local resolution = ViewUtil.get_resolution(ctx, options); if resolution == nil and options.layout == nil then return end
  local view = new_view(s, ctx, options, resolution)
  view:create_nodes()
  view:bind_state_sync()
  view:bind_projection()
  view:bind_interactions()
end

function MainHudActionButtonsView.spec(options)
  return ViewUtil.hud_spec("MainHudActionButtons", MainHudActionButtonsView.mount, options)
end

return MainHudActionButtonsView
