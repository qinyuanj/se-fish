local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local RateLimit = require("common.rules.rate_limit")
local ReelDisplay = require("common.rules.reel_display")
local Spoke = require("common.packages.spoke.api")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State
local ReelOverlayView = {}

local active_mounts = 0
local active_state = State.new("ReelOverlayView.active", false)
local last_closed_session = State.new("ReelOverlayView.last_closed", nil)

--- 清理卷线覆盖层模块级状态（重连重建或会话复位时调用）。
function ReelOverlayView.reset_state()
  active_mounts = 0
  active_state:set(false)
  last_closed_session:set(nil)
end

local function reset_view_state(view)
  ReelOverlayView.reset_state()
  if view ~= nil then
    view.closed:set(nil)
    view.last_payload = nil
    view.current_progress = GameCfg.Reel.Initial
  end
end

-- 中下方安全带（y ∈ [176, 272]）：稳避 EquipBottom (<=168) 与两档分辨率下的 CenterClear (>=283.5)。
local PANEL_MAX_W = 720
local PANEL_H = 96
local PANEL_BOTTOM = 176
local CLOSE_W = 160
local PAD_X = 20

---@class ReelOverlayHandle: table<string, any>
---@type ReelOverlayHandle
local ReelBehavior = {}

local function valid_session(id)
  return type(id) == "string" and id ~= ""
end

local function new_aggregator(id)
  return RateLimit.new_aggregator({ session_id = id, AggregateSec = GameCfg.HighFreqInput.AggregateSec })
end

--- 浮层可见性判据：存活、处于上钩态，且不是已关闭的收线会话。
---@param self ReelOverlayHandle
---@param ms table
---@param store table
---@return boolean
function ReelBehavior.visible(self, ms, store)
  local cast = ms:d(store.cast)
  local survival = ms:d(store.survival)
  local closed_session = ms:d(self.closed)
  local alive = type(survival) ~= "table" or survival.phase == nil or survival.phase == "alive"
  return alive and type(cast) == "table" and cast.phase == "hooked"
    and valid_session(cast.reelSession) and cast.reelSession ~= closed_session
end

--- 读取注入时钟的当前时刻，失败返回 nil。
---@param self ReelOverlayHandle
---@return number|nil
function ReelBehavior.now_of(self)
  return ViewUtil.read_now(self.clock_now, "ReelOverlayView")
end

--- 把百分比写进进度条与提示行（仅在数值/文案变化时写节点）。
---@param self ReelOverlayHandle
---@param value number
---@param current_cast table|nil
function ReelBehavior.render_progress(self, value, current_cast)
  local current = current_cast or self.ctx.store.cast:now() or {}
  local pct_int = math.floor(value + 0.5)
  if self.bar ~= nil and value ~= self.last_percent then
    self.last_percent = value
    self.bar.Percent = value
    if self.bar_label ~= nil then self.bar_label.Text = tostring(pct_int) .. "%" end
  end
  local payload = self.last_payload
  local hint_text = current.phase == "landed" and "鱼已上岸"
    or (payload ~= nil and payload.action == "started" and GameCfg.HookAlert.Text)
    or "连续点击收线"
  if self.hint ~= nil and hint_text ~= self.last_hint_text then
    self.last_hint_text = hint_text
    self.hint.Text = hint_text
  end
end

--- 夹紧并记录当前收线百分比，非有限数值直接忽略。
---@param self ReelOverlayHandle
---@param value any
function ReelBehavior.set_progress(self, value)
  if type(value) == "number" and value == value then
    self.current_progress = math.max(0, math.min(100, value))
    self:render_progress(self.current_progress)
  end
end

local function resolve_reel_cfg(self, payload)
  local gain = type(payload) == "table" and payload.clickGain or nil
  local cast = self.ctx and self.ctx.store and self.ctx.store.cast and self.ctx.store.cast:now() or nil
  local fish_id = (type(payload) == "table" and payload.fishId) or (type(cast) == "table" and cast.fishId) or nil
  if type(GameCfg.reel_cfg_for_fish) == "function" then
    return GameCfg.reel_cfg_for_fish(fish_id, gain)
  end
  return GameCfg.Reel
end

--- 懒建收线显示插值；时钟缺失时返回 nil。
---@param self ReelOverlayHandle
---@param now number|nil
---@param payload table|nil
---@return table|nil
function ReelBehavior.ensure_display(self, now, payload)
  local cfg = resolve_reel_cfg(self, payload)
  if self.display == nil and now ~= nil then
    self.display = ReelDisplay.new(now, cfg)
  elseif self.display ~= nil and cfg ~= nil and self.display.cfg ~= cfg then
    self.display.cfg = cfg
  end
  return self.display
end

--- 切到新的收线会话；会话非法或已关闭时返回 false。
---@param self ReelOverlayHandle
---@param id string
---@param payload table|nil
---@return boolean
function ReelBehavior.set_session(self, id, payload)
  if not valid_session(id) or self.closed:now() == id then return false end
  local cfg = resolve_reel_cfg(self, payload)
  if self.session == id then
    if self.display ~= nil and cfg ~= nil then self.display.cfg = cfg end
    return true
  end
  self.session = id
  self.aggregator = new_aggregator(id)
  local now = self:now_of()
  self.display = now ~= nil and ReelDisplay.new(now, cfg) or nil
  self:set_progress(cfg.Initial)
  return true
end

--- 把当前聚合的点击量发给服务端；final 为真时强制冲刷剩余计数。
---@param self ReelOverlayHandle
---@param final boolean
function ReelBehavior.flush(self, final)
  local aggregator = self.aggregator
  if not aggregator then return end
  local now = self:now_of()
  local payload = final and aggregator:flush() or (now ~= nil and aggregator:collect(now) or nil)
  if payload then
    if self.display and now ~= nil then self.display:sent(payload.q, payload.n, now) end
    local services = type(self.ctx) == "table" and self.ctx.services or nil
    if type(services) == "table" and type(services.send_reel) == "function" then services.send_reel(payload) end
  end
end

--- 结束当前会话并标记已关闭；id 与会话不符时不动。
---@param self ReelOverlayHandle
---@param id string|nil
---@param notify_server boolean
---@return boolean
function ReelBehavior.clear(self, id, notify_server)
  if not self.session or (id ~= nil and id ~= self.session) then return false end
  if notify_server then
    self:flush(true)
    local services = type(self.ctx) == "table" and self.ctx.services or nil
    if type(services) == "table" and type(services.send_close) == "function" then
      services.send_close({ session = self.session })
    end
  end
  local closed_id = self.session
  last_closed_session:set(closed_id)
  self.closed:set(closed_id)
  self.session, self.aggregator, self.display = nil, nil, nil
  return true
end

--- 记一次收线点击并推进显示进度。
---@param self ReelOverlayHandle
---@param id string|nil
---@return boolean
function ReelBehavior.click(self, id)
  if not self.session or (id ~= nil and id ~= self.session) or not self.aggregator then return false end
  local now = self:now_of(); if now == nil then return false end
  self.aggregator:click(now)
  local active_display = self:ensure_display(now)
  if active_display then active_display:click(now); self:set_progress(active_display:value(now)) end
  return true
end

--- 结束收线并向服务端确认。
---@param self ReelOverlayHandle
---@param id string|nil
---@return boolean
function ReelBehavior.request_close(self, id)
  return self:clear(id, true)
end

--- 当前是否有活跃会话（id 为 nil 时只看有无会话）。
---@param self ReelOverlayHandle
---@param id string|nil
---@return boolean
function ReelBehavior.is_active(self, id)
  return self.session ~= nil and (id == nil or id == self.session)
end

--- 读取当前收线百分比：优先用插值显示值，没有则用本地记录值。
---@param self ReelOverlayHandle
---@return number
function ReelBehavior.progress(self)
  local now = self.display and self:now_of() or nil
  if self.display and now ~= nil then return self.display:value(now) end
  return self.current_progress
end

--- 把点击 / 结束 / 活跃 / 进度四类回调挂到外部 controller 上，同时记住函数身份便于清理比对。
---@param self ReelOverlayHandle
function ReelBehavior.bind_controller(self)
  local controller = self.controller
  local fns = {
    click = function(id) return self:click(id) end,
    close = function(id) return self:request_close(id) end,
    active = function(id) return self:is_active(id) end,
    progress = function() return self:progress() end,
  }
  self.controller_fns = fns
  for key, fn in pairs(fns) do controller[key] = fn end
end

--- 只清掉仍然是自己挂上去的回调，避免覆盖外部替换过的实现。
---@param self ReelOverlayHandle
function ReelBehavior.release_controller(self)
  local controller, fns = self.controller, self.controller_fns
  if controller == nil or fns == nil then return end
  for key, fn in pairs(fns) do
    if controller[key] == fn then controller[key] = nil end
  end
end

--- 按设备分辨率建纯 EUILayout 全屏点击层、深海蓝进度胶囊与「结束收线」按钮；分辨率不可用时整层不建。
---@param self ReelOverlayHandle
function ReelBehavior.create_nodes(self)
  local scope, ctx = self.scope, self.ctx
  local resolution = ViewUtil.get_resolution(ctx, self.options)
  if resolution == nil then return end

  -- 全屏收线点击捕获层：唯一合法实现为纯 EUILayout（杜绝左下角黑块）。
  Primitives.dismiss_mask(scope, ctx, {
    name = "ReelMask", width = resolution.x, height = resolution.y,
    z_order = Tokens.Z.OVERLAY_MASK, swallow = false,
    on_click = function() self:click(nil) end,
  })

  local panel_w = math.min(PANEL_MAX_W, Layout.snap4(resolution.x - 64, 480))
  local panel = Primitives.capsule(scope, ctx, {
    name = "ReelPanel",
    rect = Layout.bottom_center(resolution.x, PANEL_BOTTOM, panel_w, PANEL_H),
    z_order = Tokens.Z.OVERLAY_PANEL, visible = true,
  })
  panel.TouchEnabled = true
  panel.SwallowTouchEnabled = true

  local left_w = panel_w - PAD_X * 2 - CLOSE_W - 16
  self.hint = Primitives.label(scope, ctx, {
    name = "HookHint", parent = panel,
    rect = Layout.from_top_left(PANEL_H, PAD_X, 8, left_w, 32),
    text = GameCfg.HookAlert.Text, font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.TEXT_GOLD, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK,
    align_x = 0, align_y = 1, z_order = 1,
  })

  local init_pct = GameCfg.Reel.Initial
  local progress = Controls.progress_bar(scope, ctx, {
    name = "ReelBar", parent = panel,
    rect = Layout.from_top_left(PANEL_H, PAD_X, 48, left_w, 36),
    fill_color = Tokens.COLOR.REEL_FILL, percent = init_pct,
    text = tostring(math.floor(init_pct + 0.5)) .. "%",
    font_size = Tokens.FONT_SIZE.CAPTION, z_order = 1,
  })
  self.bar, self.bar_label = progress.fill, progress.label

  self.close = Controls.button(scope, ctx, {
    name = "BtnReelClose", parent = panel,
    rect = Layout.from_top_right(panel_w, PANEL_H, PAD_X, 20, CLOSE_W, 56),
    text = "结束收线", variant = "blue", font_size = Tokens.FONT_SIZE.BODY, z_order = 2,
    on_click = function() self:request_close(nil) end,
  })
end

--- CastState 上行：上钩进新会话，离开上钩清会话（不回声服务端）。
---@param self ReelOverlayHandle
---@param next_cast any
function ReelBehavior.apply_cast_state(self, next_cast)
  if type(next_cast) ~= "table" then return end
  if next_cast.phase == "hooked" and valid_session(next_cast.reelSession) then
    if next_cast.reelSession ~= self.closed:now() then self:set_session(next_cast.reelSession, next_cast) end
  elseif next_cast.phase ~= "hooked" then
    self:clear(self.session, false)
  end
end

--- ReelState 下行：权威进度覆盖插值，结算 / 脱钩即清会话。
---@param self ReelOverlayHandle
---@param payload any
function ReelBehavior.apply_reel_payload(self, payload)
  if type(payload) ~= "table" or not valid_session(payload.session) then return end
  local accepted = payload.action == "started" and (self:set_session(payload.session, payload) == true)
    or (self.session == payload.session)
  if not accepted then return end
  self.last_payload = payload
  if payload.action == "progress" or payload.action == "started" then
    local now = self:now_of()
    local active_display = now ~= nil and self:ensure_display(now, payload) or nil
    if active_display and now ~= nil then active_display:authority(now, payload.progress, payload.q) end
  end
  self:set_progress(payload.progress)
  if payload.action == "landed" or payload.action == "unhooked" then
    self:clear(payload.session, false)
  end
end

--- 服务端下行分发：CastState 与 ReelState 各自处理，其余通道忽略。
---@param self ReelOverlayHandle
---@param event any
function ReelBehavior.on_server_event(self, event)
  if type(event) ~= "table" then return end
  if event.channel == Protocol.S2C.CastState then
    self:apply_cast_state(event.payload)
  elseif event.channel == Protocol.S2C.ReelState then
    self:apply_reel_payload(event.payload)
  end
end

--- 每帧：冲刷聚合点击，并按插值推进进度条。
---@param self ReelOverlayHandle
function ReelBehavior.on_frame(self)
  self:flush(false)
  if self.display then
    local now = self:now_of()
    if now ~= nil then self:set_progress(self.display:value(now)) end
  end
end

--- 收线下行状态变化时重绘提示行（不重建节点）。
---@param self ReelOverlayHandle
---@param es table
function ReelBehavior.on_cast_refresh(self, es)
  local current = es:d(self.ctx.store.cast) or {}
  self:render_progress(self.current_progress, current)
end

--- 卸载：冲刷剩余点击、摘掉自己挂的 controller 回调、释放本地聚合与显示状态。
---@param self ReelOverlayHandle
function ReelBehavior.release(self)
  self:flush(true)
  self:release_controller()
  self.aggregator, self.display, self.session = nil, nil, nil
  if self.mount_counted then
    self.mount_counted = false
    active_mounts = math.max(0, active_mounts - 1)
    active_state:set(active_mounts > 0)
  end
end

--- 装配浮层：建节点、挂回调、订阅上行与帧更新，全部由 scope 托管。
---@param self ReelOverlayHandle
---@param scope table
---@param ctx table
function ReelBehavior.mount_view(self, scope, ctx)
  self.scope, self.ctx = scope, ctx
  if not self.root_bound and type(ctx.store) == "table" and ctx.store.on_reconnect ~= nil then
    scope:subscribe(ctx.store.on_reconnect, function() reset_view_state(self) end)
  end
  self.mount_counted = true
  active_mounts = active_mounts + 1
  active_state:set(true)
  self.clock_now = ViewUtil.resolve_clock(ctx, "ReelOverlayView")
  local cast = ctx.store.cast:now()
  local session = (type(cast) == "table" and valid_session(cast.reelSession)) and cast.reelSession or nil
  self.session = session
  self.aggregator = session ~= nil and new_aggregator(session) or nil
  local now = session ~= nil and self:now_of() or nil
  self.display = now ~= nil and ReelDisplay.new(now, resolve_reel_cfg(self, cast)) or nil
  local ui_coord = type(ctx) == "table" and ctx.ui_coord or nil
  self.controller = self.options.controller
    or (type(ui_coord) == "table" and ui_coord.reel)
    or {}

  self:create_nodes()
  self:bind_controller()

  scope:subscribe(ctx.store.on_server_event, function(event) self:on_server_event(event) end)
  scope:subscribe(ctx.clock.on_frame, function() self:on_frame() end)
  scope:effect("ReelOverlayCastRefresh", function(es) self:on_cast_refresh(es) end)
  scope:on_cleanup(function() self:release() end)
end

--- 返回可供 RootView.mount({ overlays = { reel = ... } }) 直接注册的浮层 spec。
---@param options table|nil
---@return table
function ReelOverlayView.spec(options)
  ---@type ReelOverlayHandle
  local view = ViewUtil.merge_methods({
    options = type(options) == "table" and options or {},
    closed = State.new("ReelOverlay.closedSession", nil),
    current_progress = GameCfg.Reel.Initial,
  }, ReelBehavior)
  local function reset_view() reset_view_state(view) end
  return {
    name = "ReelOverlay",
    bind_root = function(bs, ctx)
      view.root_bound = true
      if type(ctx.store) == "table" and ctx.store.on_reconnect ~= nil then
        bs:subscribe(ctx.store.on_reconnect, reset_view)
      end
      bs:on_cleanup(function()
        view.root_bound = false
        reset_view()
      end)
    end,
    when = function(ms, store) return view:visible(ms, store) end,
    mount = function(scope, ctx) view:mount_view(scope, ctx) end,
  }
end

--- 查询当前是否处于收线进行中（供 GrillPanel 等底部面板互斥避让）。
---@param ms table MemoScope
---@param store table|nil
---@return boolean
function ReelOverlayView.is_reeling(ms, store)
  if ms:d(active_state) then return true end
  if type(store) ~= "table" or store.cast == nil then return false end
  local cast = ms:d(store.cast)
  local survival = store.survival ~= nil and ms:d(store.survival) or nil
  local closed_id = ms:d(last_closed_session)
  local alive = type(survival) ~= "table" or survival.phase == nil or survival.phase == "alive"
  return alive and type(cast) == "table" and cast.phase == "hooked"
    and valid_session(cast.reelSession) and cast.reelSession ~= closed_id
end

return ReelOverlayView
