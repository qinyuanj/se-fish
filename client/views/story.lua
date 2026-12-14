-- 剧情底部对话框视图（归属 L2 client.views）：
-- 复用 DialogueBoxView，强制 backdrop_dismiss = false（防止误触点背关闭关键剧情）。

local ViewUtil = require("client.views.view_util")
local DialogueBoxView = require("client.views.dialogue_box")

local StoryView = {}

local function story_lines(payload)
  local raw = payload.lines
  return (type(raw) == "table" and #raw > 0) and raw or { payload.text or payload.fallbackText or "" }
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
    local mp, sp = ctx.store.modal_payload:now(), ctx.store.story:now()
    local state = { payload = (type(mp) == "table" and mp) or (type(sp) == "table" and sp) or {} }
    local function finish() send_read(ctx, state.payload) end
    local box = DialogueBoxView.mount(scope, ctx, {
      name = "ScreenStory", title_name = "DialogueTitle", body_name = "DialogueBody",
      speaker = story_speaker(state.payload), lines = story_lines(state.payload),
      backdrop_dismiss = false, get_resolution = function() return resolution end,
      confirm_button = { name = "BtnStoryConfirm", text = state.payload.read_key and "已读，开始钓鱼" or "知道了", width = 240, variant = "gold" },
      confirm_text = function(dlg)
        if dlg.revealed < #dlg.chars then return "继续" end
        if dlg.page < #dlg.lines then return "下一段" end
        return state.payload.read_key and "已读，开始钓鱼" or "知道了"
      end,
      on_finish = finish, on_skip = finish,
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
