local GameCfg = require("common.game_cfg")
local BodyScale = require("common.body_scale")
local Dialogue = require("common.npc_dialogue")
local Spoke = require("common.packages.spoke.api")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local RescueView = require("client.views.rescue_view")
local Modal = require("client.views.economy_modal")

local State = Spoke.State
local FishermanView = {}
local PULSE_FRAMES, PULSE_AMPLITUDE = 20, 0.2
local DIALOG_W, DIALOG_H, CONFIRM_W, CONFIRM_H, PAD = 928, 640, 640, 340, Tokens.SPACE.PANEL_PAD

local function bubble_key(entry)
  return "fisherman:" .. tostring(entry.index) .. ":" .. tostring(entry.name)
end

function FishermanView.bubble_spec(options)
  options = type(options) == "table" and options or {}
  return {
    items = function(es, store)
      local position, character = es:d(store.position), es:d(store.local_character)
      local radius = BodyScale.interaction_radius(character, GameCfg.Interact.Fisherman.Radius)
      local radius_sq = radius * radius
      local list = {}
      for _, entry in ipairs(options.anchors or {}) do
        local dist_sq = entry.npc and ViewUtil.distance_sq_xz(position, entry.position) or nil
        if dist_sq ~= nil and dist_sq <= radius_sq
          and InteractPromptArbiter.is_exclusive(position, character, entry.name) then
          list[#list + 1] = entry
        end
      end
      return list
    end,
    key_of = bubble_key,
    mount = function(scope, ctx, item_signal)
      local entry = item_signal:now()
      local suffix = tostring(entry.index) .. "_" .. tostring(entry.name)
      local key = bubble_key(entry)
      local node = ViewUtil.create_anchor_scene_node(
        scope, ctx, entry, GameCfg.Interact.Fisherman.BubbleHeight, "fisherman", "SceneNodeFisherman_" .. suffix
      )
      Controls.button(scope, ctx, {
        name = "BtnFishermanTalk" .. suffix, parent = node, rect = Layout.rect(56, 24, 112, 48),
        text = "对话", variant = "hud", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
        on_click = function() Modal.open_modal(ctx, "fisherman", { zoneId = entry.npc.ZoneId, bubbleKey = key }) end,
      })
      Controls.button(scope, ctx, {
        name = "BtnFishermanFeed" .. suffix, parent = node, rect = Layout.rect(180, 24, 112, 48),
        text = "喂食", variant = "hud_gold", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
        on_click = function()
          if options.shared then options.shared.last_feed_index = entry.index end
          local services = ctx.services or {}
          if type(services.send_interact) ~= "function" then return end
          local seq = type(services.next_seq) == "function" and services.next_seq() or 1
          services.send_interact({ target = "fisherman", action = "Feed", seq = seq })
        end,
      })
      scope:on_cleanup(function()
        local payload = ctx.store.modal_payload:now()
        if ctx.store.active_modal:now() == "fisherman" and type(payload) == "table" and payload.bubbleKey == key then
          Modal.close_modal(ctx, "fisherman")
        end
      end)
    end,
  }
end

function FishermanView.modal_spec()
  return function(scope, ctx)
    local payload = ctx.store.modal_payload:now() or {}
    local shell = Controls.modal_shell(scope, ctx, {
      name = "PanelFisherman", title = "钓鱼佬", title_name = "LabelFishermanTitle",
      close_name = "BtnFishermanClose", width = DIALOG_W, height = DIALOG_H,
      on_close = function() Modal.close_modal(ctx, "fisherman") end,
    })
    local lines = Dialogue.lines(payload.zoneId) or { GameCfg.Interact.Fisherman.DialogText }
    local count = math.max(1, #lines)
    local area_top, area_h, gap = 84, DIALOG_H - 84 - PAD, count > 1 and 4 or 0
    local line_h = math.max(20, math.floor((area_h - gap * (count - 1)) / count / 4) * 4)
    for index, line in ipairs(lines) do
      Primitives.label(scope, ctx, {
        name = "LabelFishermanLine" .. index, parent = shell.panel,
        rect = Layout.from_top_left(DIALOG_H, PAD, area_top + (index - 1) * (line_h + gap), DIALOG_W - PAD * 2, line_h),
        text = tostring(line), font_size = Tokens.FONT_SIZE.CAPTION, color = Tokens.COLOR.TEXT_DARK,
        align_x = 0, align_y = 1, z_order = 2,
      })
    end
  end
end

function FishermanView.confirm_modal_spec()
  return function(scope, ctx)
    local payload = ctx.store.modal_payload:now() or {}
    local shell = Controls.modal_shell(scope, ctx, {
      name = "PanelConfirm", title = tostring(payload.title or "确认提示"),
      title_name = "LabelConfirmTitle", width = CONFIRM_W, height = CONFIRM_H, show_close = false,
    })
    Primitives.label(scope, ctx, {
      name = "LabelText", parent = shell.panel, rect = Layout.from_top_left(CONFIRM_H, PAD, 96, CONFIRM_W - PAD * 2, 120),
      text = tostring(payload.msg or ""), font_size = Tokens.FONT_SIZE.BODY, color = Tokens.COLOR.TEXT_DARK,
      align_x = 1, align_y = 1, z_order = 2,
    })
    local function finish(value)
      if type(payload.call_back) == "function" then
        local ok, err = pcall(payload.call_back, value)
        if not ok then print("[FishermanView] 确认弹窗回调执行失败", tostring(err)) end
      end
      Modal.close_modal(ctx, "confirm")
    end
    local btn_rects = Layout.centered_row(CONFIRM_W, PAD + 28, 2, 200, 56, 40)
    Controls.button(scope, ctx, {
      name = "BtnNo", parent = shell.panel, rect = btn_rects[1], text = tostring(payload.no_text or "否"),
      variant = "blue", font_size = Tokens.FONT_SIZE.BUTTON, z_order = 2, on_click = function() finish(false) end,
    })
    Controls.button(scope, ctx, {
      name = "BtnYes", parent = shell.panel, rect = btn_rects[2], text = tostring(payload.yes_text or "是"),
      variant = "gold", font_size = Tokens.FONT_SIZE.BUTTON, z_order = 2, on_click = function() finish(true) end,
    })
  end
end

local function item_display_name(item_id)
  local defs = GameCfg.Items and GameCfg.Items.Definitions
  local def = type(defs) == "table" and item_id ~= nil and defs[item_id] or nil
  if type(def) == "table" and type(def.Name) == "string" and def.Name ~= "" then return def.Name end
  return tostring(item_id)
end

local function notify_feeding_result(ctx, result)
  if result.action == GameCfg.Rescue.Action and result.reason == "busy" then ViewUtil.notify(ctx, "正在抢救中") end
  local text
  if result.ok then
    if result.achievement then text = "交付完成：解锁新成果"
    elseif result.exchange then
      text = "交付完成：" .. item_display_name(result.exchange.from) .. " → " .. item_display_name(result.exchange.to)
    elseif result.coins and result.coins > 0 then text = "喂食成功，获得 " .. tostring(result.coins) .. " 金币" end
  elseif result.reason == "nothing" then text = "未选中可喂食物品"
  elseif result.reason == "full" then text = "交付失败：产物需要背包空位" end
  if text then ViewUtil.notify(ctx, text) end
end

function FishermanView.presentation_spec(options)
  options = type(options) == "table" and options or {}
  local shared, models, resolve_model = options.shared or {}, options.models or {}, options.resolve_model
  return {
    name = "FishermanPresentation",
    mount = function(scope, ctx)
      local pulse_active = State.new("FishermanView.pulse_active", false)
      scope:subscribe(ctx.store.on_server_event, function(event)
        if event.channel ~= "InteractResult" or type(event.payload) ~= "table" then return end
        notify_feeding_result(ctx, event.payload)
        if event.payload.ok then
          local index = shared.last_feed_index
          if index ~= nil and models[index] == nil and type(resolve_model) == "function" then
            local resolved = resolve_model(index)
            if type(resolved) == "table" and resolved.unit ~= nil then models[index] = resolved end
          end
          shared.pulse_left = PULSE_FRAMES
          pulse_active:set(true)
        end
      end)
      scope:phase("FishermanPulsePhase", pulse_active, function(ps)
        ps:subscribe(ctx.clock.on_frame, function()
          local left = shared.pulse_left or 0
          if left <= 0 then pulse_active:set(false); return end
          left = left - 1
          shared.pulse_left = left
          local index = shared.last_feed_index
          local model = models[index]
          if model then
            local base = model.baseScale or Vector3.New(1, 1, 1)
            local scale = 1 + PULSE_AMPLITUDE * math.sin(math.pi * (1 - left / PULSE_FRAMES))
            local ok, err = pcall(function() model.unit.Scale = Vector3.New(base.x * scale, base.y * scale, base.z * scale) end)
            if not ok then print("[FishermanView] 模型缩放失败", index, tostring(err)); models[index] = nil end
          end
          if left <= 0 then pulse_active:set(false) end
        end)
      end)
      scope:on_cleanup(function()
        for _, model in pairs(models) do
          if model.unit and model.baseScale then
            local ok, err = pcall(function() model.unit.Scale = model.baseScale end)
            if not ok then print("[FishermanView] 模型缩放恢复失败", tostring(err)) end
          end
        end
      end)
    end,
  }
end

local RescueApi = RescueView.view_api("fisherman")
FishermanView.rescue_state = RescueApi.state
FishermanView.rescue_driver_spec = RescueApi.driver_spec
FishermanView.rescue_bubble_spec = RescueApi.bubble_spec

return FishermanView
