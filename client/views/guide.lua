-- Spoke 主 HUD 左侧任务引导条视图（1A 折叠态单行胶囊 + 展开详情卡片，归属 L2 client.views）：
-- 默认折叠为 1 行当前目标摘要胶囊按钮（QuestToggle），点击切换展开详情面板（QuestBackground + QuestLabel）；
-- 所有文本严格走 Primitives.label（TextColor + 内置圆体，绝不写 Color），显隐对齐 store.hud_visible。

local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Widgets = require("client.ui.widgets")
local ViewUtil = require("client.views.view_util")

local GuideView = {}

local SUMMARY_MAX_CHARS = 25

local function single_line_summary(text)
  local first_line = tostring(text or ""):match("^([^\r\n]+)") or ""
  local out, count = {}, 0
  for ch in first_line:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    if count >= SUMMARY_MAX_CHARS then
      out[#out + 1] = "…"
      break
    end
    out[#out + 1] = ch
    count = count + 1
  end
  return table.concat(out)
end

local function resolve_layout(ctx, options)
  local resolution = ViewUtil.get_resolution(ctx, options or {})
  if resolution == nil then return nil end
  local rects = MainHudLayout.compute({ width = resolution.x, height = resolution.y, itemBarSlots = 0, reeling = false }).rects
  if not rects.quest_panel or not rects.quest_toggle then return nil end
  return rects.quest_panel, rects.quest_toggle
end

local function build_pieces(scope, ctx, panel, toggle_rect)
  local background = Primitives.hud_panel(scope, ctx, {
    name = "QuestBackground", parent = ctx.root_node, rect = panel,
    opacity = Tokens.OPACITY.HUD_SURFACE, z_order = Tokens.Z.HUD_BG, visible = false,
  })
  local label_w, label_h = Layout.snap4(panel.w - Tokens.SPACE.XXL, 32), Layout.snap4(panel.h - Tokens.SPACE.LG, 24)
  local label = Primitives.label(scope, ctx, {
    name = "QuestLabel", parent = ctx.root_node, rect = Layout.rect(panel.x, panel.y, label_w, label_h),
    text = "", font_size = Tokens.FONT_SIZE.CAPTION, bold = false, color = Tokens.COLOR.WHITE,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, align_x = 0, align_y = 1,
    z_order = Tokens.Z.HUD_CONTENT, visible = false,
  })
  local button, toggle_label = Controls.button(scope, ctx, {
    name = "QuestToggle", parent = ctx.root_node, rect = toggle_rect, text = "", variant = "hud",
    font_size = Tokens.FONT_SIZE.CAPTION, bold = true, align_x = 0, z_order = Tokens.Z.HUD_CONTENT,
    visible = false, touch = false, label_name = "QuestToggleLabel",
  })
  button.Opacity = Tokens.OPACITY.HUD_SURFACE
  return { background = background, label = label, label_w = label_w, button = button, toggle_label = toggle_label }
end

local function toggle_text(state)
  return state.shown and ((state.collapsed and "▶ " or "▼ ") .. state.summary) or ""
end

local function make_render(view, state)
  return function(animate_expand)
    local expanded = state.shown and not state.collapsed
    view.background.Visible, view.label.Visible = expanded, expanded
    view.button.Visible, view.button.TouchEnabled = state.shown, state.shown
    if view.toggle_label ~= nil then
      view.toggle_label.Visible, view.toggle_label.Text = state.shown, toggle_text(state)
    end
    if expanded and animate_expand then Primitives.tween_fade_in(view.background, Tokens.OPACITY.HUD_SURFACE, Tokens.ANIM.FAST) end
  end
end

local function quest_is_visible(quest)
  return type(quest) == "table" and type(quest.text) == "string" and quest.text ~= "" and quest.hidden ~= true
end

local function apply_quest(es, ctx, view, state, render)
  local quest, hud_visible = es:d(ctx.store.quest), es:d(ctx.store.hud_visible) ~= false
  local has_quest = quest_is_visible(quest)
  state.shown = hud_visible and has_quest
  if has_quest then
    state.summary = single_line_summary(quest.text)
    view.label.Text = ViewUtil.wrap_text(quest.text, math.max(1, math.floor(view.label_w / Tokens.FONT_SIZE.CAPTION)))
  else
    state.summary, view.label.Text = "", ""
  end
  render(false)
end

function GuideView.mount(scope, ctx, options)
  local panel, toggle_rect = resolve_layout(ctx, options)
  if not panel then return end
  local view = build_pieces(scope, ctx, panel, toggle_rect)
  local state = { shown = false, collapsed = true, summary = "" }
  local render = make_render(view, state)
  ctx.connect(scope, view.button.OnClicked, function()
    if not state.shown then return end
    state.collapsed = not state.collapsed
    render(not state.collapsed)
  end)
  scope:effect("QuestProjection", function(es) apply_quest(es, ctx, view, state, render) end)
end

function GuideView.spec(options)
  return ViewUtil.hud_spec("Guide", GuideView.mount, options)
end

local HELP_TIPS = "1. 靠近水面抛竿钓鱼，上钩后连续点击收线。\n2. 找钓鱼佬可一键出售普通鱼，稀有鱼与信物自动保留。\n3. 商店可购买鱼竿、武器、饵料与扩容升级。\n4. 进入可 PK 区前建议在组队页邀请队友同行。"

function GuideView.mount_help_content(scope, ctx, parent, opts)
  opts = opts or {}
  local area_w, area_h, pad, top_y = opts.width or 960, opts.height or 520, opts.pad or 24, opts.top_offset or 8
  local content_w = area_w - pad * 2
  local card_h, inner_w = Layout.snap4(area_h - top_y - 16, 200), content_w - 40
  local debug_enabled = opts.debug_enabled ~= nil and opts.debug_enabled == true
    or (opts.debug_enabled == nil and GameCfg.Debug ~= nil and GameCfg.Debug.Enabled == true)

  local help_card = Primitives.image(scope, ctx, {
    name = "SettingsHelpCard", parent = parent, rect = Layout.from_top_left(area_h, pad, top_y, content_w, card_h),
    image = Tokens.ASSET.BLOCK, color = Tokens.COLOR.MODAL_SURFACE, z_order = 1,
  })
  local labels = Widgets.labels(scope, ctx, help_card, card_h, {
    { name = "LabelHelpTitle", left = 20, top = 16, w = inner_w, h = 32, text = "当前任务与玩法帮助", font_size = Tokens.FONT_SIZE.BODY, bold = true, align_y = 1 },
    { key = "quest", name = "LabelHelpQuest", left = 20, top = 56, w = inner_w, h = 96, text = "暂无进行中任务", bold = true, color = Tokens.COLOR.TEXT_GOLD_DARK, align_y = 0 },
    { name = "LabelHelpTips", left = 20, top = 160, w = inner_w, h = math.max(120, card_h - 160 - (debug_enabled and 84 or 20)), text = HELP_TIPS, align_y = 0 },
  }, { font_size = Tokens.FONT_SIZE.CAPTION, color = Tokens.COLOR.TEXT_DARK, align_x = 0, z_order = 2 })

  if debug_enabled then
    Controls.button(scope, ctx, {
      name = "BtnMenuGM", parent = help_card, rect = Layout.from_top_left(card_h, content_w - 200, card_h - 64, 180, 48),
      text = "GM 调试", variant = "blue", font_size = Tokens.FONT_SIZE.BODY, z_order = 2,
      on_click = function()
        local services = ctx.services or {}
        if type(services.open_modal) == "function" then services.open_modal("gm") end
      end,
    })
  end

  scope:effect("SettingsQuestProjection", function(es)
    local quest = es:d(ctx.store.quest)
    labels.quest.Text = quest_is_visible(quest)
      and ("当前目标：" .. ViewUtil.wrap_text(quest.text, math.max(12, math.floor(inner_w / Tokens.FONT_SIZE.CAPTION))))
      or "暂无进行中任务"
  end)
end

return GuideView
