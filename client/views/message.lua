-- Spoke 主 HUD 顶部临时消息胶囊 Toast 视图（归属 L2 client.views）：
-- 位于顶部安全区（MainHudLayout hint_primary 矩形），居中半透明深海蓝胶囊（z = Tokens.Z.TOAST）；
-- 支持消息队列连续播放、每条 3 秒自动消失（由 ctx.store.clock 驱动，无阻塞 sleep）、淡入过渡与触控穿透。

local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local ViewUtil = require("client.views.view_util")

local MessageView = {}

local DEFAULT_DISPLAY_SEC = 3
local MAX_QUEUE_SIZE = 20
local TOAST_OPACITY = 0.92

MessageView.DEFAULT_DISPLAY_SEC = DEFAULT_DISPLAY_SEC

--- 消息快照 → 文本：只有 { text = "..." } 形态的消息算有效输入。
---@param message any
---@return string|nil
local function message_text(message)
  if type(message) ~= "table" then return nil end
  return message.text
end

--- 文本 → 可显示文本：非字符串与空串都不上屏。
---@param text any
---@return string|nil
local function visible_text(text)
  if type(text) ~= "string" then return nil end
  if text == "" then return nil end
  return text
end

--- 创建纯内存消息队列状态。
---@param display_sec number|nil
---@return { display_sec: number, current: { text: string, started_at: number, expires_at: number, seq: number }|nil, queue: string[], seq: number }
function MessageView.new_queue(display_sec)
  local dur = type(display_sec) == "number" and display_sec > 0 and display_sec or DEFAULT_DISPLAY_SEC
  return {
    display_sec = dur,
    current = nil,
    queue = {},
    seq = 0,
  }
end

--- 推进队列时钟：清理到期项并按 FIFO 顺序切到下一条。
---@param state table
---@param now number
---@return boolean changed 当前展示条目是否发生变化
function MessageView.advance(state, now)
  if type(state) ~= "table" or type(now) ~= "number" then return false end
  local prev_seq = state.current and state.current.seq or nil
  while state.current ~= nil and now >= state.current.expires_at do
    local next_text = table.remove(state.queue, 1)
    if next_text ~= nil then
      local started_at = state.current.expires_at
      state.seq = state.seq + 1
      state.current = {
        text = next_text,
        started_at = started_at,
        expires_at = started_at + state.display_sec,
        seq = state.seq,
      }
    else
      state.current = nil
    end
  end
  local next_seq = state.current and state.current.seq or nil
  return prev_seq ~= next_seq
end

--- 推入一条新消息；当前空闲时立即上屏，否则排队等待。
---@param state table
---@param raw_text any
---@param now number
---@return boolean changed 当前展示条目是否发生变化
function MessageView.enqueue(state, raw_text, now)
  local text = visible_text(raw_text)
  if type(state) ~= "table" or text == nil then return false end
  local ts = type(now) == "number" and now or 0
  local changed = MessageView.advance(state, ts)
  if state.current == nil then
    state.seq = state.seq + 1
    state.current = {
      text = text,
      started_at = ts,
      expires_at = ts + state.display_sec,
      seq = state.seq,
    }
    return true
  end
  if #state.queue >= MAX_QUEUE_SIZE then
    table.remove(state.queue, 1)
  end
  state.queue[#state.queue + 1] = text
  return changed
end

--- 清空队列与当前展示项。
---@param state table
function MessageView.clear(state)
  if type(state) ~= "table" then return end
  state.current = nil
  state.queue = {}
end

local function resolve_clock(ctx)
  if type(ctx) ~= "table" then return nil end
  if type(ctx.store) == "table" and type(ctx.store.clock) == "table" then
    return ctx.store.clock
  end
  return ctx.clock
end

function MessageView.mount(scope, ctx, options)
  options = options or {}
  local resolution = ViewUtil.get_resolution(ctx, options)
    or Primitives.resolution(ctx, options)
    or { x = 1920, y = 1080 }
  local layout = MainHudLayout.compute({
    width = resolution.x,
    height = resolution.y,
    itemBarSlots = 0,
    reeling = false,
  })
  local toast_rect = layout.rects.hint_primary
    or Layout.top_center(resolution.x, resolution.y, 20, 520, 56)

  local toast = Primitives.capsule(scope, ctx, {
    name = "MessageToast",
    parent = ctx.root_node,
    rect = toast_rect,
    color = Tokens.COLOR.TOAST_BG,
    opacity = TOAST_OPACITY,
    z_order = Tokens.Z.TOAST,
    visible = false,
  })

  local label_w = Layout.snap4(toast_rect.w - Tokens.SPACE.XXL * 2, 64)
  local label_h = Layout.snap4(toast_rect.h - Tokens.SPACE.SM, 24)
  local label = Primitives.label(scope, ctx, {
    name = "LabelMessage",
    parent = toast,
    rect = Layout.rect(toast_rect.w / 2, toast_rect.h / 2, label_w, label_h),
    text = "",
    font_size = Tokens.FONT_SIZE.BODY,
    bold = true,
    color = Tokens.COLOR.WHITE,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    align_x = 1,
    align_y = 1,
    z_order = 1,
    visible = false,
  })

  local clock = resolve_clock(ctx)
  local function read_now()
    if type(clock) == "table" and type(clock.now) == "function" then
      local val = clock.now()
      if type(val) == "number" then return val end
    end
    return 0
  end

  local queue_state = MessageView.new_queue(options.display_sec)
  local last_seen_msg = nil
  local last_rendered_seq = nil

  local function render()
    local cur = queue_state.current
    if cur == nil then
      label.Text = ""
      toast.Visible = false
      label.Visible = false
      last_rendered_seq = nil
      return
    end
    label.Text = cur.text
    toast.Visible = true
    label.Visible = true
    if cur.seq ~= last_rendered_seq then
      last_rendered_seq = cur.seq
      Primitives.tween_fade_in(toast, TOAST_OPACITY, Tokens.ANIM.FAST)
    end
  end

  scope:effect("MessageProjection", function(es)
    local msg = es:d(ctx.store.message)
    if msg == nil then
      last_seen_msg = nil
      MessageView.clear(queue_state)
      render()
      return
    end
    if msg == last_seen_msg then return end
    last_seen_msg = msg
    local text = visible_text(message_text(msg))
    if text ~= nil then
      MessageView.enqueue(queue_state, text, read_now())
      render()
    end
  end)

  if type(clock) == "table" then
    local function on_tick()
      if MessageView.advance(queue_state, read_now()) then
        render()
      end
    end
    if clock.on_frame ~= nil then
      scope:subscribe(clock.on_frame, on_tick)
    end
    if clock.on_second ~= nil then
      scope:subscribe(clock.on_second, on_tick)
    end
  end

  scope:on_cleanup(function()
    MessageView.clear(queue_state)
    last_seen_msg = nil
    last_rendered_seq = nil
    render()
  end)
end

function MessageView.spec(options)
  return ViewUtil.hud_spec("Message", MessageView.mount, options)
end

return MessageView
