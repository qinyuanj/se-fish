local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local StoryView = {}

local PANEL_H = 440
local PAD = Tokens.SPACE.PANEL_PAD

local function as_payload(value)
  return type(value) == "table" and value or nil
end

local function story_lines(payload)
  local raw = payload.lines
  if type(raw) == "table" and #raw > 0 then
    return raw
  end
  return { payload.text or payload.fallbackText or "" }
end

local function render_story(state)
  local payload = state.payload
  local lines = story_lines(payload)
  state.page = math.max(1, math.min(state.page, #lines))
  local suffix = #lines > 1 and ("  " .. state.page .. "/" .. #lines) or ""
  state.title.Text = tostring(payload.title or "钓鱼佬") .. suffix
  state.body.Text = ViewUtil.wrap_text(lines[state.page], math.max(12, math.floor(state.body_w / Tokens.FONT_SIZE.BODY)))
  local btn_text = state.page < #lines and "下一段"
    or (payload.read_key and "已读，开始钓鱼" or "知道了")
  Controls.set_button_text(state.confirm_btn, btn_text)
  Controls.set_button_enabled(state.confirm_btn, true, "gold")
end

local function advance_story(state, ctx)
  local lines = story_lines(state.payload)
  if state.page < #lines then
    state.page = state.page + 1
    render_story(state)
    return
  end
  local services = ctx.services or {}
  if type(services.send_story) == "function" then
    services.send_story({ action = "read", read_key = state.payload.read_key or "opening" })
  end
end

function StoryView.modal_spec(options)
  options = options or {}
  return function(scope, ctx)
    local resolution = ViewUtil.get_resolution(ctx, options)
    if resolution == nil then return end

    local width = Layout.snap4(math.min(928, resolution.x - PAD * 2), 480)
    local shell = Controls.modal_shell(scope, ctx, {
      name = "ScreenStory",
      title = "钓鱼佬",
      title_name = "DialogueTitle",
      width = width,
      height = PANEL_H,
      show_close = false,
      get_resolution = function() return resolution end,
    })

    local body_w = width - PAD * 2
    local body = Primitives.label(scope, ctx, {
      name = "DialogueBody",
      parent = shell.panel,
      rect = Layout.from_top_left(PANEL_H, PAD, 96, body_w, 224),
      text = "",
      font_size = Tokens.FONT_SIZE.BODY,
      color = Tokens.COLOR.TEXT_DARK,
      align_x = 0,
      align_y = 0,
      z_order = 2,
    })

    local state = {
      payload = as_payload(ctx.store.modal_payload:now()) or as_payload(ctx.store.story:now()) or {},
      page = 1,
      body_w = body_w,
      title = shell.title_label,
      body = body,
      confirm_btn = nil,
    }
    state.confirm_btn = Controls.button(scope, ctx, {
      name = "BtnStoryConfirm",
      parent = shell.panel,
      rect = Layout.bottom_center(width, PAD, 300, 64),
      text = "已读，开始钓鱼",
      variant = "gold",
      font_size = Tokens.FONT_SIZE.BUTTON,
      z_order = 2,
      on_click = function()
        advance_story(state, ctx)
      end,
    })

    render_story(state)
    scope:effect("StoryProjection", function(es)
      local value = es:d(ctx.store.story)
      if type(value) == "table" then
        if value ~= state.payload then state.payload, state.page = value, 1 end
        render_story(state)
      end
    end)
  end
end

return StoryView
