-- 剧情底部对话框视图（归属 L2 client.views）：
-- 复用 DialogueBoxView，强制 backdrop_dismiss = false（防止误触点背关闭关键剧情）。

local Tokens = require("client.ui.tokens")
local ViewUtil = require("client.views.view_util")
local DialogueBoxView = require("client.views.dialogue_box_view")

local StoryView = {}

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

local function story_speaker(payload)
  if type(payload) ~= "table" then return "" end
  if type(payload.title) == "string" and payload.title ~= "" then return payload.title end
  if type(payload.speaker) == "string" and payload.speaker ~= "" then return payload.speaker end
  return ""
end

local function send_read(ctx, payload)
  local services = type(ctx) == "table" and ctx.services or nil
  if type(services) == "table" and type(services.send_story) == "function" then
    services.send_story({ action = "read", read_key = payload.read_key or "opening" })
  end
end

function StoryView.modal_spec(options)
  options = options or {}
  return function(scope, ctx)
    local resolution = ViewUtil.get_resolution(ctx, options)
    if resolution == nil then return end

    local state = {
      payload = as_payload(ctx.store.modal_payload:now()) or as_payload(ctx.store.story:now()) or {},
    }

    local box = DialogueBoxView.mount(scope, ctx, {
      name = "ScreenStory",
      title_name = "DialogueTitle",
      body_name = "DialogueBody",
      speaker = story_speaker(state.payload),
      portrait_text = "剧",
      portrait_color = Tokens.COLOR.GOLD,
      lines = story_lines(state.payload),
      backdrop_dismiss = false,
      get_resolution = function() return resolution end,
      confirm_button = {
        name = "BtnStoryConfirm",
        text = state.payload.read_key and "已读，开始钓鱼" or "知道了",
        width = 240,
        variant = "gold",
      },
      confirm_text = function(dlg)
        if dlg.revealed < #dlg.chars then return "继续" end
        if dlg.page < #dlg.lines then return "下一段" end
        return state.payload.read_key and "已读，开始钓鱼" or "知道了"
      end,
      on_finish = function()
        send_read(ctx, state.payload)
      end,
      on_skip = function()
        send_read(ctx, state.payload)
      end,
    })

    scope:effect("StoryProjection", function(es)
      local value = es:d(ctx.store.story)
      if type(value) == "table" and value ~= state.payload then
        state.payload = value
        box.set_dialogue(story_speaker(value), story_lines(value), false)
      end
    end)
  end
end

return StoryView
