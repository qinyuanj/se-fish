-- 统一底部对话框组件（归属 L2 client.views）：
-- 含头像标识、NPC 名字、基于 clock 驱动的逐字打字机正文、点击先补全再下一句、右上角「跳过」与结尾选项行。

local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local DialogueBoxView = {}

local BOX_H = 264
local PAD = Tokens.SPACE.PANEL_PAD
local PORTRAIT_SIZE = 88
local SKIP_W, SKIP_H = 104, 44
local DEFAULT_CHARS_PER_SEC = 28

---@param text string
---@return string[]
local function utf8_chars(text)
  local chars = {}
  for ch in tostring(text or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    chars[#chars + 1] = ch
  end
  return chars
end

---@param lines any
---@return string[]
local function normalize_lines(lines)
  local out = {}
  if type(lines) == "table" then
    for _, line in ipairs(lines) do
      local text = tostring(line or "")
      if text ~= "" then out[#out + 1] = text end
    end
  elseif type(lines) == "string" and lines ~= "" then
    out[1] = lines
  end
  if #out == 0 then out[1] = "" end
  return out
end

local function make_state(opts, body_w)
  local lines = normalize_lines(opts.lines)
  return {
    speaker = opts.speaker ~= nil and tostring(opts.speaker) or "NPC",
    lines = lines,
    page = 1,
    body_w = body_w,
    chars = {},
    revealed = 0,
    elapsed = 0.0,
    chars_per_sec = opts.chars_per_sec or DEFAULT_CHARS_PER_SEC,
    finished = false,
    choice_buttons = {},
    choice_variants = {},
    choice_disabled = {},
    opts = opts,
  }
end

local function prepare_page(state, instant)
  state.page = math.max(1, math.min(state.page, #state.lines))
  local cols = math.max(14, math.floor(state.body_w / Tokens.FONT_SIZE.BODY))
  local wrapped = ViewUtil.wrap_text(state.lines[state.page], cols)
  state.chars = utf8_chars(wrapped)
  state.elapsed = 0
  if instant == true or #state.chars == 0 then
    state.revealed = #state.chars
  else
    state.revealed = math.min(1, #state.chars)
  end
  state.finished = (state.page >= #state.lines) and (state.revealed >= #state.chars)
end

local function render_state(state)
  local total = #state.lines
  local suffix = total > 1 and string.format("%d/%d", state.page, total) or ""
  if state.speaker ~= "" and suffix ~= "" then
    state.title_label.Text = state.speaker .. "  " .. suffix
  else
    state.title_label.Text = state.speaker ~= "" and state.speaker or suffix
  end
  if state.revealed >= #state.chars then
    state.body_label.Text = table.concat(state.chars)
  elseif state.revealed <= 0 then
    state.body_label.Text = ""
  else
    state.body_label.Text = table.concat(state.chars, "", 1, state.revealed)
  end

  local page_done = state.revealed >= #state.chars
  local all_done = page_done and state.page >= total
  state.finished = all_done

  local has_choices = #state.choice_buttons > 0
  for index, btn in ipairs(state.choice_buttons) do
    btn.Visible = all_done
    local enabled = all_done and not state.choice_disabled[index]
    if state.choice_disabled[index] then
      Controls.set_button_enabled(btn, false, state.choice_variants[index] or "blue")
    else
      btn.Disabled = false
      btn.TouchEnabled = enabled
      if state.choice_variants[index] ~= nil then
        Controls.set_button_style(btn, state.choice_variants[index])
      end
    end
  end

  if state.confirm_btn ~= nil then
    state.confirm_btn.Visible = true
    local label_fn = state.opts.confirm_text
    local txt = type(label_fn) == "function" and label_fn(state)
      or (all_done and (state.opts.finish_text or "知道了") or (page_done and "下一句" or "继续"))
    Controls.set_button_text(state.confirm_btn, txt)
    Controls.set_button_enabled(state.confirm_btn, true, "gold")
  end

  if state.next_hint ~= nil then
    if has_choices and all_done then
      state.next_hint.Visible = false
    elseif state.confirm_btn ~= nil then
      state.next_hint.Visible = false
    else
      state.next_hint.Visible = page_done
      state.next_hint.Text = all_done and "点击结束" or "点击继续 ▼"
    end
  end
end

local function handle_advance(state)
  if state.revealed < #state.chars then
    state.revealed = #state.chars
    render_state(state)
    return "completed_line"
  end
  if state.page < #state.lines then
    state.page = state.page + 1
    prepare_page(state, false)
    render_state(state)
    return "next_line"
  end
  if type(state.opts.on_finish) == "function" then
    state.opts.on_finish(state)
  end
  return "finished"
end

local function handle_skip(state)
  state.page = #state.lines
  prepare_page(state, true)
  render_state(state)
  if type(state.opts.on_skip) == "function" then
    state.opts.on_skip(state)
  end
end

local function handle_backdrop_click(state, allow_dismiss)
  if not state.finished then
    return handle_advance(state)
  end
  if allow_dismiss and type(state.opts.on_close) == "function" then
    state.opts.on_close(state)
    return "dismissed"
  end
  return "ignored"
end

--- 挂载底部对话框。
---@param scope table
---@param ctx table
---@param opts table
---@return table handle
function DialogueBoxView.mount(scope, ctx, opts)
  opts = opts or {}
  local res = Primitives.resolution(ctx, opts) or { x = 1920, y = 1080 }
  local box_w = Layout.snap4(math.min(1120, res.x - 96), 640)
  local box_h = BOX_H
  local panel_name = opts.name or "PanelDialogueBox"
  local allow_dismiss = opts.backdrop_dismiss == true

  local backdrop = Primitives.modal_backdrop(scope, ctx, {
    name = panel_name .. "_backdrop",
    width = res.x,
    height = res.y,
    z_order = opts.z_mask or Tokens.Z.MODAL_MASK,
    on_dismiss = nil,
    animate = opts.animate,
  })

  local panel = Primitives.image(scope, ctx, {
    name = panel_name,
    parent = ctx.root_node,
    rect = Layout.bottom_center(res.x, 24, box_w, box_h),
    image = Tokens.ASSET.BLOCK,
    color = Tokens.COLOR.MODAL_BG,
    opacity = Tokens.OPACITY.SOLID,
    z_order = opts.z_panel or Tokens.Z.MODAL_PANEL,
    touch = true,
    swallow = true,
  })
  Primitives.image(scope, ctx, {
    name = panel_name .. "_accent",
    parent = panel,
    rect = Layout.from_top_left(box_h, 0, 0, box_w, 8),
    image = Tokens.ASSET.BLOCK,
    color = Tokens.COLOR.GOLD,
    opacity = Tokens.OPACITY.SOLID,
    z_order = 1,
    touch = false,
    swallow = false,
  })
  if opts.animate ~= false then
    Primitives.tween_fade_in(panel, Tokens.OPACITY.SOLID, Tokens.ANIM.FAST)
  end

  local portrait = Primitives.image(scope, ctx, {
    name = opts.portrait_name or "DialoguePortrait",
    parent = panel,
    rect = Layout.from_top_left(box_h, PAD, 28, PORTRAIT_SIZE, PORTRAIT_SIZE),
    image = Tokens.ASSET.CIRCLE,
    color = opts.portrait_color or Tokens.COLOR.GOLD,
    opacity = Tokens.OPACITY.SOLID,
    z_order = 2,
  })
  Primitives.label(scope, ctx, {
    name = "DialoguePortraitGlyph",
    parent = portrait,
    rect = Layout.center_in(PORTRAIT_SIZE, PORTRAIT_SIZE, 64, 48),
    text = tostring(opts.portrait_text or "谈"),
    font_size = Tokens.FONT_SIZE.SUBTITLE,
    bold = true,
    color = Tokens.COLOR.WHITE,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_GOLD,
    z_order = 1,
  })

  local content_left = PAD + PORTRAIT_SIZE + 20
  local title_w = Layout.snap4(box_w - content_left - SKIP_W - PAD - 12, 200)
  local body_w = Layout.snap4(box_w - content_left - PAD, 320)

  local title_label = Primitives.label(scope, ctx, {
    name = opts.title_name or "DialogueTitle",
    parent = panel,
    rect = Layout.from_top_left(box_h, content_left, 20, title_w, 36),
    text = opts.speaker ~= nil and tostring(opts.speaker) or "NPC",
    font_size = Tokens.FONT_SIZE.BUTTON,
    bold = true,
    color = Tokens.COLOR.TEXT_DARK,
    align_x = 0,
    align_y = 1,
    z_order = 2,
  })

  local state = make_state(opts, body_w)
  state.backdrop = backdrop
  state.panel = panel
  state.title_label = title_label

  state.skip_btn = Controls.button(scope, ctx, {
    name = opts.skip_name or "BtnDialogueSkip",
    parent = panel,
    rect = Layout.from_top_right(box_w, box_h, PAD, 16, SKIP_W, SKIP_H),
    text = "跳过",
    variant = "blue",
    font_size = Tokens.FONT_SIZE.CAPTION,
    z_order = 3,
    on_click = function() handle_skip(state) end,
  })

  local has_detail = opts.detail_text ~= nil or opts.detail_name ~= nil
  local body_top, body_h = has_detail and 64 or 68, has_detail and 72 or 108
  state.body_label = Primitives.label(scope, ctx, {
    name = opts.body_name or "DialogueBody",
    parent = panel,
    rect = Layout.from_top_left(box_h, content_left, body_top, body_w, body_h),
    text = "",
    font_size = Tokens.FONT_SIZE.BODY,
    color = Tokens.COLOR.TEXT_DARK,
    align_x = 0,
    align_y = 0,
    z_order = 2,
  })
  if has_detail then
    state.detail_label = Primitives.label(scope, ctx, {
      name = opts.detail_name or "DialogueDetail",
      parent = panel,
      rect = Layout.from_top_left(box_h, content_left, 144, body_w, 36),
      text = tostring(opts.detail_text or ""),
      font_size = Tokens.FONT_SIZE.CAPTION,
      bold = true,
      color = Tokens.COLOR.TEXT_GOLD_DARK,
      align_x = 0,
      align_y = 1,
      z_order = 2,
    })
  end

  local footer_top, footer_h = 188, 52
  if type(opts.choices) == "table" and #opts.choices > 0 then
    local n = #opts.choices
    local gap = 12
    local raw_w = math.min(208, math.floor((body_w - gap * (n - 1)) / n))
    local btn_w = math.max(96, math.floor(raw_w / 4) * 4)
    for i, choice in ipairs(opts.choices) do
      local bx = content_left + (i - 1) * (btn_w + gap)
      local variant = choice.variant or "blue"
      local btn = Controls.button(scope, ctx, {
        name = choice.name or ("BtnDialogueChoice_" .. tostring(i)),
        parent = panel,
        rect = Layout.from_top_left(box_h, bx, footer_top, btn_w, footer_h),
        text = choice.text or "",
        variant = variant,
        font_size = Tokens.FONT_SIZE.CAPTION,
        z_order = 3,
        visible = false,
        touch = false,
        on_click = function()
          if type(choice.on_click) == "function" then choice.on_click(state) end
        end,
      })
      state.choice_buttons[i] = btn
      state.choice_variants[i] = variant
      state.choice_disabled[i] = choice.disabled == true
    end
  elseif type(opts.confirm_button) == "table" then
    local cb = opts.confirm_button
    local cb_w = cb.width or 240
    state.confirm_btn = Controls.button(scope, ctx, {
      name = cb.name or "BtnDialogueConfirm",
      parent = panel,
      rect = Layout.from_top_right(box_w, box_h, PAD, footer_top, cb_w, footer_h),
      text = cb.text or "继续",
      variant = cb.variant or "gold",
      font_size = Tokens.FONT_SIZE.BUTTON,
      z_order = 3,
      on_click = function() handle_advance(state) end,
    })
  end

  state.next_hint = Primitives.label(scope, ctx, {
    name = "DialogueNextHint",
    parent = panel,
    rect = Layout.from_top_right(box_w, box_h, PAD, footer_top + 12, 200, 28),
    text = "",
    font_size = Tokens.FONT_SIZE.CAPTION,
    bold = true,
    color = Tokens.COLOR.TEXT_GOLD_DARK,
    align_x = 2,
    align_y = 1,
    visible = false,
    z_order = 2,
  })

  if backdrop.OnClicked ~= nil then
    ctx.connect(scope, backdrop.OnClicked, function() handle_backdrop_click(state, allow_dismiss) end)
  end
  if panel.OnClicked ~= nil then
    ctx.connect(scope, panel.OnClicked, function() handle_advance(state) end)
  end

  if type(ctx.clock) == "table" and ctx.clock.on_frame ~= nil then
    scope:subscribe(ctx.clock.on_frame, function(frame)
      if state.revealed >= #state.chars then return end
      local dt = type(frame) == "table" and frame.dt or frame
      if type(dt) ~= "number" or dt <= 0 then return end
      state.elapsed = state.elapsed + dt
      local target = math.min(#state.chars, math.max(1, math.floor(state.elapsed * state.chars_per_sec) + 1))
      if target > state.revealed then
        state.revealed = math.floor(target)
        render_state(state)
      end
    end)
  end

  prepare_page(state, opts.instant == true)
  render_state(state)

  return {
    state = state,
    panel = panel,
    backdrop = backdrop,
    advance = function() return handle_advance(state) end,
    skip = function() handle_skip(state) end,
    set_dialogue = function(speaker, lines, instant)
      state.speaker = speaker ~= nil and tostring(speaker) or state.speaker
      state.lines = normalize_lines(lines)
      state.page = 1
      prepare_page(state, instant == true)
      render_state(state)
    end,
    set_detail = function(text)
      if state.detail_label ~= nil then
        state.detail_label.Text = tostring(text or "")
      end
    end,
    set_choice_enabled = function(index, enabled, variant)
      if variant ~= nil then state.choice_variants[index] = variant end
      state.choice_disabled[index] = not (enabled == true)
      render_state(state)
    end,
  }
end

return DialogueBoxView
