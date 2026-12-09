-- 统一 UI 复合交互控件（归属 L3 client.ui，暖光海岛 · 蛋仔原生质感体系）：
--   1. 按钮变体 100% 用官方已核验资产，配 Primitives.safe_stretch 安全九宫格，杜绝变形爆裂；
--   2. 子标签自动预留呼吸内边距与光学居中微调，字号夹紧防顶边，零 ButtonText 双字重影；
--   3. 严格区分「立体 CTA（gold/blue/hud/hud_gold）」、「极简页签（tab/tab_active）」与
--      「扁平列表行（card/surface/selected/danger）」，根治圆角嵌套与文字挤压。

local EngineRead = require("common.host.engine_read")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")

local Controls = {}

local BUTTON_LABEL_NAME = "LabelButtonText"
Controls.BUTTON_LABEL_NAME = BUTTON_LABEL_NAME

local MODAL_DEFAULT_RES = { x = 1920, y = 1080 }
local MODAL_DARK_BG = { 44, 56, 76, 255 }
local MODAL_DARK_OPACITY = 0.96
local MODAL_CLOSE_W, MODAL_CLOSE_H = 68, 64
local MODAL_CLOSE_RIGHT, MODAL_CLOSE_TOP = 20, 8

---@type table<string, table<string, any>>
local BUTTON_VARIANTS
do
  local A, C = Tokens.ASSET, Tokens.COLOR

  local function pill(img, press_img, outline_col, ix, iy, extra)
    local s = {
      image = img, press_image = press_img, disable_image = A.BTN_DISABLED,
      normal = C.TINT_WHITE, press = C.TINT_WHITE, disabled = C.TINT_WHITE,
      text_color = C.WHITE, outline = true, outline_color = outline_col,
      bold = true, inset_x = ix or 16, inset_y = iy or 6, label_dy = 2,
    }
    for k, v in pairs(extra or {}) do s[k] = v end
    return s
  end

  local function flat(normal, press, text_col, ix, iy, extra)
    local s = {
      image = A.BLOCK, press_image = A.BLOCK, disable_image = A.BLOCK,
      normal = normal, press = press, disabled = C.DISABLED,
      text_color = text_col, outline = false, bold = false,
      inset_x = ix or 12, inset_y = iy or 4, label_dy = 0,
    }
    for k, v in pairs(extra or {}) do s[k] = v end
    return s
  end

  BUTTON_VARIANTS = {
    gold = pill(A.BTN_PILL_GOLD, A.BTN_PILL_GOLD_PRESS, C.OUTLINE_GOLD, 20, 8, {
      large_image = A.BTN_GOLD, large_press_image = A.BTN_GOLD, press = C.GOLD_PRESS,
    }),
    blue = pill(A.BTN_PILL_BLUE, A.BTN_PILL_BLUE_PRESS, C.OUTLINE_BLUE, 20, 8, {
      large_image = A.BTN_BLUE, large_press_image = A.BTN_BLUE, press = C.BLUE_PRESS,
    }),
    primary = pill(A.BTN_PILL_GOLD, A.BTN_PILL_GOLD_PRESS, C.OUTLINE_GOLD, 16, 6, {
      compact_image = A.BTN_SM_GOLD, compact_press_image = A.BTN_SM_GOLD_PRESS,
    }),
    secondary = pill(A.BTN_PILL_BLUE, A.BTN_PILL_BLUE_PRESS, C.OUTLINE_BLUE, 16, 6, {
      compact_image = A.BTN_SM_BLUE, compact_press_image = A.BTN_SM_BLUE_PRESS,
    }),
    hud = pill(A.BTN_PILL_BLUE, A.BTN_PILL_BLUE_PRESS, C.OUTLINE_BLUE, 16, 6, { disabled = C.DISABLED }),
    hud_gold = pill(A.BTN_PILL_GOLD, A.BTN_PILL_GOLD_PRESS, C.OUTLINE_GOLD, 16, 6, { disabled = C.DISABLED }),
    circle_gold = pill(A.BTN_CIRCLE_GOLD, A.BTN_CIRCLE_GOLD_PRESS, C.OUTLINE_GOLD, 24, 24, {
      disable_image = A.BTN_CIRCLE_BLUE, disabled = C.DISABLED,
    }),
    circle_blue = pill(A.BTN_CIRCLE_BLUE, A.BTN_CIRCLE_BLUE_PRESS, C.OUTLINE_BLUE, 24, 24, {
      disable_image = A.BTN_CIRCLE_BLUE, disabled = C.DISABLED,
    }),
    tab = flat(C.MODAL_CARD_MUTED, C.SURFACE_BTN_PRESS, C.TEXT_MUTED, 12, 4),
    tab_active = flat(C.MODAL_CARD_ACTIVE, C.MODAL_CARD_PRESS, C.TEXT_GOLD_DARK, 12, 4, { bold = true }),
    selected = flat(C.MODAL_CARD_ACTIVE, C.MODAL_CARD_PRESS, C.TEXT_GOLD_DARK, 16, 6, { bold = true }),
    danger = flat(C.DANGER, C.DANGER_PRESS, C.WHITE, 12, 4, {
      outline = true, outline_color = C.OUTLINE_DARK, bold = true,
    }),
    surface = flat(C.MODAL_CARD_MUTED, C.SURFACE_BTN_PRESS, C.TEXT_DARK, 12, 6),
    card = flat(C.MODAL_CARD, C.MODAL_CARD_ACTIVE, C.TEXT_DARK, 16, 6, { disabled = C.MODAL_CARD_MUTED }),
    close = {
      image = A.BTN_CLOSE, press_image = A.BTN_CLOSE_PRESS, disable_image = A.BTN_CLOSE,
      icon_only = true, normal = C.TINT_WHITE, press = C.TINT_WHITE, disabled = C.DISABLED,
      text_color = C.WHITE, outline = false, bold = true,
    },
    disabled = pill(A.BTN_DISABLED, A.BTN_DISABLED, C.OUTLINE_DARK, 16, 6, {
      text_color = C.TEXT_SOFT_WHITE, outline = false, bold = false,
    }),
  }
end

local safe_write = Primitives.safe_write

-- 弱表记录自定义 label_name 按钮的子标签，供运行时切样式/文案同步字色。
---@type table<any, any>
local button_labels = setmetatable({}, { __mode = "kv" })

local function find_button_label(button)
  local ok, sub = pcall(function()
    return button.FindFirstChild and button:FindFirstChild(BUTTON_LABEL_NAME, false) or nil
  end) -- 兼容离线测试替身无 FindFirstChild 或引擎节点查询异常
  if ok and sub ~= nil then return sub end
  return button_labels[button]
end

local function pick(value, fallback)
  if value ~= nil then return value end
  return fallback
end

local function resolve_images(style, w, h)
  local img_key, press_key, disable_key = "image", "press_image", nil
  if type(w) == "number" and type(h) == "number" then
    if w >= 180 and h >= 60 and style.large_image ~= nil then
      img_key, press_key, disable_key = "large_image", "large_press_image", "large_disable_image"
    elseif w <= 132 and h >= 44 and style.compact_image ~= nil then
      img_key, press_key = "compact_image", "compact_press_image"
    end
  end
  local img = style[img_key]
  local press = style[press_key] or img
  local disable = (disable_key ~= nil and style[disable_key]) or style.disable_image or img
  return img, press, disable
end

local function compute_insets(style, w, h)
  local ix = style.inset_x or 12
  local iy = style.inset_y or 6
  if type(w) == "number" and w > 0 then ix = math.min(ix, math.max(8, math.floor(w * 0.22))) end
  if type(h) == "number" and h > 0 then iy = math.min(iy, math.max(4, math.floor(h * 0.22))) end
  return ix, iy, style.label_dy or 0
end

local function read_button_size(button)
  local ok, sz = pcall(function() return button.Size end) -- 兼容测试替身或未挂载节点缺少 Size 属性
  if not ok or not EngineRead.is_object(sz) then return nil, nil end
  ---@cast sz table
  return sz.x or sz.X, sz.y or sz.Y
end

local function apply_style_skin(node, style, w, h)
  local img_n, img_p, img_d = resolve_images(style, w, h)
  node.NormalImage, node.PressImage, node.DisableImage = img_n, img_p, img_d
  node.ButtonNormalColor = Tokens.color(style.normal)
  node.ButtonPressColor = Tokens.color(style.press)
  node.ButtonDisableColor = Tokens.color(style.disabled)
  local st = Primitives.safe_stretch(img_n, w, h, style.stretch)
  if st ~= nil then safe_write(node, "StretchArea", st) end
  local ix, iy, dy = compute_insets(style, w, h)
  Layout.set_button_label_metrics(node, ix, iy, dy)
  return ix, iy, dy
end

local function apply_label_skin(sub, style, w, h, ix, iy, dy)
  sub.TextColor = Tokens.color(style.text_color)
  safe_write(sub, "Font", Tokens.font(style.bold == true))
  if type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
    local label_rect = Layout.button_label_rect(w, h, ix, iy, dy)
    sub.Position = Tokens.vec2(label_rect.x, label_rect.y)
    sub.Size = Tokens.vec2(label_rect.w, label_rect.h)
  end
  safe_write(sub, "OutlineEnabled", style.outline == true)
  if style.outline then
    safe_write(sub, "OutlineWidth", 2)
    safe_write(sub, "OutlineColor", Tokens.color(style.outline_color or Tokens.COLOR.OUTLINE_DARK))
    safe_write(sub, "OutlineOpacity", 0.85)
  end
end

--- 套用按钮外观变体（运行期切换选中/禁用/页签态，更新九宫格与留白）。
---@param button any
---@param variant_name string
function Controls.set_button_style(button, variant_name)
  if button == nil then return end
  local style = BUTTON_VARIANTS[variant_name] or BUTTON_VARIANTS.secondary
  local w, h = read_button_size(button)
  local ix, iy, dy = apply_style_skin(button, style, w, h)
  local sub = find_button_label(button)
  if sub ~= nil then apply_label_skin(sub, style, w, h, ix, iy, dy) end
end

--- 设置按钮文本（唯一写子 LabelButtonText，强制清空原生 ButtonText 防重影）。
---@param button any
---@param text string|nil
function Controls.set_button_text(button, text)
  if button == nil then return end
  button.ButtonText = ""
  local sub = find_button_label(button)
  if sub ~= nil then sub.Text = text or "" end
end

--- 设置按钮可用态（兼容 #235 引擎 Disabled=true 会关闭 TouchEnabled 的宿主行为）。
---@param button any
---@param enabled boolean
---@param active_variant string|nil
function Controls.set_button_enabled(button, enabled, active_variant)
  if button == nil then return end
  local is_enabled = enabled == true
  button.Disabled = not is_enabled
  button.TouchEnabled = is_enabled
  if not is_enabled then
    Controls.set_button_style(button, "disabled")
  elseif active_variant ~= nil then
    Controls.set_button_style(button, active_variant)
  end
end

--- 规范化按钮（强制 ButtonText="" + 带内边距与光学居中的单源子 EUITextLabel）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, text?, variant?, font_size?, bold?, text_color?, outline?, z_order?, visible?, touch?, on_click?, label_name?, icon_only? }
---@return any, any
function Controls.button(scope, ctx, opts)
  local r = opts.rect
  local style = BUTTON_VARIANTS[opts.variant or "secondary"] or BUTTON_VARIANTS.secondary
  local z = opts.z_order or 0
  local touch = opts.touch ~= false
  local btn = ctx.create_node(scope, "EUIButton", {
    Name = opts.name,
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(r.x, r.y),
    Size = Tokens.vec2(r.w, r.h),
    ButtonText = "",
    Visible = opts.visible ~= false,
    TouchEnabled = touch,
    SwallowTouchEnabled = true,
    LocalZOrder = z,
  })
  -- 建点后显式回填：EUI 替身不认 props 里的字段，可观察状态须与 props 双写。
  btn.ButtonText = ""
  btn.TouchEnabled = touch
  btn.SwallowTouchEnabled = true
  btn.LocalZOrder = z
  local ix, iy, dy = apply_style_skin(btn, style, r.w, r.h)
  local sub_label = nil
  if opts.icon_only ~= true and style.icon_only ~= true then
    local sub_rect = Layout.button_label_rect(r.w, r.h, ix, iy, dy)
    local base_fs = Layout.snap4(opts.font_size or Tokens.FONT_SIZE.BUTTON, Tokens.FONT_SIZE.MICRO)
    local font_size = (type(sub_rect.h) == "number" and sub_rect.h > 0)
      and math.min(base_fs, math.max(Tokens.FONT_SIZE.MICRO, math.floor(sub_rect.h / 4) * 4)) or base_fs
    sub_label = Primitives.label(scope, ctx, {
      name = opts.label_name or BUTTON_LABEL_NAME,
      parent = btn,
      rect = sub_rect,
      text = opts.text or "",
      font_size = font_size,
      bold = pick(opts.bold, style.bold),
      color = opts.text_color or style.text_color,
      outline = pick(opts.outline, style.outline),
      outline_color = opts.outline_color or style.outline_color,
      align_x = pick(opts.align_x, 1),
      align_y = pick(opts.align_y, 1),
      z_order = 1,
      visible = true,
    })
    button_labels[btn] = sub_label
  end
  if type(opts.on_click) == "function" and btn.OnClicked ~= nil then
    ctx.connect(scope, btn.OnClicked, opts.on_click)
  end
  return btn, sub_label
end

--- 标准模态弹窗壳（14588 遮罩 + 31003/16347 立体弹窗 + 标题 + 可选 15014 装饰线 + 10011 关闭键）。
---@param scope table
---@param ctx table
---@param opts table { name, title, width?, height?, close_name?, title_name?, on_close?, backdrop_dismiss?, show_close?, show_divider?, theme?, z_mask?, z_panel? }
---@return table
function Controls.modal_shell(scope, ctx, opts)
  local res = Primitives.resolution(ctx, opts) or MODAL_DEFAULT_RES
  local panel_w, panel_h = Layout.snap4(opts.width or 928, 320), Layout.snap4(opts.height or 640, 240)
  local pad = Tokens.SPACE.PANEL_PAD
  local allow_backdrop_dismiss = opts.backdrop_dismiss ~= false
  local backdrop = Primitives.modal_backdrop(scope, ctx, {
    name = (opts.name or "modal") .. "_backdrop",
    width = res.x, height = res.y,
    z_order = opts.z_mask or Tokens.Z.MODAL_MASK,
    on_dismiss = allow_backdrop_dismiss and opts.on_close or nil,
    animate = opts.animate,
  })
  local dark = opts.theme == "dark"
  local panel_opacity = dark and MODAL_DARK_OPACITY or Tokens.OPACITY.SOLID
  local panel = Primitives.image(scope, ctx, {
    name = opts.name,
    parent = ctx.root_node,
    rect = Layout.center_in(res.x, res.y, panel_w, panel_h),
    image = panel_h <= 440 and Tokens.ASSET.MODAL_SMALL or Tokens.ASSET.MODAL_MEDIUM,
    color = dark and MODAL_DARK_BG or Tokens.COLOR.MODAL_BG,
    opacity = panel_opacity,
    z_order = opts.z_panel or Tokens.Z.MODAL_PANEL,
    touch = true, swallow = true,
  })
  if opts.animate ~= false then
    Primitives.tween_fade_in(panel, panel_opacity, Tokens.ANIM.NORMAL)
  end
  local close_btn = nil
  if opts.show_close ~= false then
    close_btn = Controls.button(scope, ctx, {
      name = opts.close_name or "btn_close",
      parent = panel,
      rect = Layout.from_top_right(panel_w, panel_h, MODAL_CLOSE_RIGHT, MODAL_CLOSE_TOP, MODAL_CLOSE_W, MODAL_CLOSE_H),
      variant = "close",
      z_order = 3,
      on_click = opts.on_close,
    })
  end
  local title_w = panel_w - pad - (close_btn ~= nil and (MODAL_CLOSE_RIGHT + MODAL_CLOSE_W + Tokens.SPACE.LG) or pad)
  local title_label = Primitives.label(scope, ctx, {
    name = opts.title_name or "label_title",
    parent = panel,
    rect = Layout.from_top_left(panel_h, pad, 20, title_w, 48),
    text = opts.title or "",
    font_size = Tokens.FONT_SIZE.SUBTITLE,
    bold = true,
    color = dark and Tokens.COLOR.TEXT_GOLD or Tokens.COLOR.TEXT_DARK,
    align_x = 0, align_y = 1, z_order = 2,
  })
  local divider = nil
  if opts.show_divider ~= false then
    divider = Primitives.image(scope, ctx, {
      name = (opts.name or "modal") .. "_divider",
      parent = panel,
      rect = Layout.from_top_left(panel_h, pad, 72, panel_w - pad * 2, 8),
      image = Tokens.ASSET.DECOR_LINE,
      color = Tokens.COLOR.MODAL_DIVIDER,
      opacity = 0.72, z_order = 1, touch = false, swallow = false,
    })
  end
  return {
    backdrop = backdrop, panel = panel, title_label = title_label, close_button = close_btn,
    divider = divider, width = panel_w, height = panel_h, pad = pad, content_top = 84,
  }
end

--- 进度条（30008 底槽 + 30007 高光填充 + 可选图标 + 居中白字轻描边）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, fill_color?, bg_color?, percent?, text?, font_size?, z_order?, visible?, opacity?, icon? }
---@return table
function Controls.progress_bar(scope, ctx, opts)
  local r = opts.rect
  local bg = Primitives.image(scope, ctx, {
    name = opts.name .. "_bg",
    parent = opts.parent,
    rect = r,
    image = opts.bg_image or Tokens.ASSET.BAR_BG,
    color = opts.bg_color or Tokens.COLOR.HUD_BAR_BG,
    opacity = opts.opacity or Tokens.OPACITY.SOLID,
    z_order = opts.z_order or Tokens.Z.HUD_BG,
    visible = opts.visible,
  })
  local fill_w, fill_h = math.max(4, r.w - 8), math.max(4, r.h - 8)
  local fill = ctx.create_node(scope, "EUILoadingBar", {
    Name = opts.name,
    Parent = bg,
    Position = Tokens.vec2(r.w / 2, r.h / 2),
    Size = Tokens.vec2(fill_w, fill_h),
    Image = opts.fill_image or Tokens.ASSET.BAR_FILL,
    Direction = 0,
    Percent = opts.percent or 100,
    Visible = true,
    LocalZOrder = 1,
  })
  fill.Color = Tokens.color(opts.fill_color or Tokens.COLOR.HEALTH)
  fill.TouchEnabled, fill.SwallowTouchEnabled = false, false
  local icon_node, label_x, label_w = nil, r.w / 2, fill_w
  if opts.icon ~= nil and opts.icon ~= "" then
    local icon_s = Layout.snap4(math.min(r.h - 8, 28), 20)
    icon_node = Primitives.image(scope, ctx, {
      name = opts.name .. "_icon", parent = bg,
      rect = Layout.rect(8 + icon_s / 2, r.h / 2, icon_s, icon_s),
      image = opts.icon, color = Tokens.COLOR.WHITE, z_order = 2,
    })
    local offset = 8 + icon_s + 4
    label_w = math.max(4, r.w - offset - 8)
    label_x = offset + label_w / 2
  end
  local lbl = Primitives.label(scope, ctx, {
    name = opts.name .. "_label",
    parent = bg,
    rect = Layout.rect(label_x, r.h / 2, label_w, fill_h),
    text = opts.text or "",
    font_size = opts.font_size or Tokens.FONT_SIZE.CAPTION,
    bold = true,
    color = Tokens.COLOR.WHITE,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    z_order = 2,
  })
  return {
    bg = bg, fill = fill, icon = icon_node, label = lbl,
    set_percent = function(pct)
      fill.Percent = math.max(0, math.min(100, tonumber(pct) or 0))
    end,
  }
end

return Controls
