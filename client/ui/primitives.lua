-- 统一 UI 底层安全原语（归属 L3 client.ui）：
-- 硬不变量（实机取证 + 资产真源核验）：
--   1. 透明点击收起层只用 EUILayout（零图像，禁空图与 Color.a=0）；
--   2. 模态遮罩用 EUIImage + official://image/14588 + 显式 Opacity；
--   3. 标签只写 TextColor，统一内置圆体 Font，禁 ShadowEnabled，纯展示节点禁触控；
--   4. 九宫格一律经 Primitives.safe_stretch 按实际宽高钳制（top+bottom < h）；
--   5. HUD 文字条用羽化渐变 15009，浮层用深海玻璃平铺 11017。

local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")

local Primitives = {}

function Primitives.safe_write(node, key, value)
  if node == nil or value == nil then
    return
  end
  pcall(function() node[key] = value end) -- 兼容离线测试替身缺少部分引擎专属字段
end
local safe_write = Primitives.safe_write

-- 自定义优先，其次资产元信息。
local function raw_stretch(asset_uri, custom_stretch)
  local raw = custom_stretch
  if raw == nil and asset_uri ~= nil then
    local meta = Tokens.ASSET_META[asset_uri]
    raw = meta and meta.stretch or nil
  end
  return type(raw) == "table" and raw or nil
end

-- 单边上限取实际尺寸的 40%；尺寸未知或非正时回退到原始值。
local function edge_limit(size, fallback)
  if type(size) ~= "number" or size <= 0 then
    return fallback
  end
  return math.max(0, math.floor(size * 0.40))
end

--- 按资产元信息与控件实际宽高计算安全的九宫格 StretchArea（top+bottom < h、left+right < w）。
---@param asset_uri string|nil
---@param w number|nil
---@param h number|nil
---@param custom_stretch table|nil { top, bottom, left, right }
---@return any
function Primitives.safe_stretch(asset_uri, w, h, custom_stretch)
  local raw = raw_stretch(asset_uri, custom_stretch)
  if raw == nil then
    return nil
  end
  local max_v = edge_limit(h, raw[1])
  local max_h = edge_limit(w, raw[3])
  local top = math.min(raw[1] or 0, max_v)
  local bottom = math.min(raw[2] or 0, max_v)
  local left = math.min(raw[3] or 0, max_h)
  local right = math.min(raw[4] or 0, max_h)
  return Tokens.vec4(top, bottom, left, right)
end

local function easing_out_quad()
  local dir = Enums and Enums.EasingDirection and Enums.EasingDirection.Out or nil
  local style = Enums and Enums.EasingStyle and Enums.EasingStyle.Quad or nil
  return dir, style
end

--- 标记节点为纯展示被动节点（不抢触控）。
---@param node any
---@return any
function Primitives.passive(node)
  if node == nil then
    return nil
  end
  node.TouchEnabled = false
  node.SwallowTouchEnabled = false
  return node
end

--- 安全淡入动画（0.15~0.25s，override=true）；无 Tween 时直写目标不透明度。
---@param node any
---@param target_opacity number
---@param duration number|nil
function Primitives.tween_fade_in(node, target_opacity, duration)
  if node == nil then
    return
  end
  local target = target_opacity or Tokens.OPACITY.SOLID
  local dur = duration or Tokens.ANIM.NORMAL
  if type(node.TweenOpacity) == "function" then
    local dir, style = easing_out_quad()
    node.Opacity = 0
    local ok = pcall(function()
      node:TweenOpacity(target, dir, style, dur, true, function()
        pcall(function() node.Opacity = target end)
      end)
    end) -- 引擎 Tween 异常时回退直写目标 Opacity
    if ok then
      return
    end
  end
  node.Opacity = target
end

--- 安全位移过渡（0.15~0.25s，override=true）；无 Tween 时直接赋值。
---@param node any
---@param x number
---@param y number
---@param duration number|nil
function Primitives.tween_position(node, x, y, duration)
  if node == nil then
    return
  end
  local pos = Tokens.vec2(x, y)
  local dur = duration or Tokens.ANIM.NORMAL
  if type(node.TweenPosition) == "function" then
    local dir, style = easing_out_quad()
    local ok = pcall(function()
      node:TweenPosition(pos, dir, style, dur, true, function()
        pcall(function() node.Position = pos end)
      end)
    end) -- 引擎 Tween 异常时回退直写目标 Position
    if ok then
      return
    end
  end
  node.Position = pos
end

-- 取源值：函数走 pcall。
local function probe(source)
  if type(source) ~= "function" then
    return source
  end
  local ok, value = pcall(source)
  return ok and value or nil
end

-- 调用方注入的解析器。
local function option_resolution(options)
  if type(options) ~= "table" or type(options.get_resolution) ~= "function" then
    return nil
  end
  return probe(options.get_resolution)
end

-- 设备分辨率优先，其次 resolution。
local function service_resolution(ctx)
  local services = type(ctx) == "table" and ctx.services or nil
  if type(services) ~= "table" then
    return nil
  end
  if type(services.get_device_resolution) == "function" then
    return probe(services.get_device_resolution)
  end
  if type(services.resolution) == "function" then
    return services.resolution()
  end
  return services.resolution
end

-- 根节点尺寸兜底。
local function root_size(ctx)
  if type(ctx) ~= "table" or ctx.root_node == nil then
    return nil
  end
  local ok, size = pcall(function()
    return ctx.root_node.Size
  end)
  return ok and size or nil
end

-- 尺寸对象取 x、y。
local function read_xy(value)
  return value.x or value.X, value.y or value.Y
end

-- 归一化为正整数分辨率。
local function normalize_resolution(raw)
  if type(raw) ~= "table" and type(raw) ~= "userdata" then
    return nil
  end
  local ok, x, y = pcall(read_xy, raw)
  if not ok or type(x) ~= "number" or type(y) ~= "number" or x <= 0 or y <= 0 then
    return nil
  end
  return { x = x, y = y }
end

--- 读回设备分辨率；无有效分辨率返回 nil。
---@param ctx table
---@param options table|nil
---@return { x: number, y: number }|nil
function Primitives.resolution(ctx, options)
  local raw = option_resolution(options) or service_resolution(ctx) or root_size(ctx)
  return normalize_resolution(raw)
end

-- 有事件字段且回调是函数时才接线。
local function connect_if_present(scope, ctx, signal, callback)
  if type(callback) ~= "function" or signal == nil then
    return
  end
  ctx.connect(scope, signal, callback)
end

--- 无视觉变暗的全屏透明点击收起 / 捕获层（唯一合法实现：纯 EUILayout）。
--- 严禁用 EUIButton 空贴图或 EUIImage Color.a=0 替代！
---@param scope table
---@param ctx table
---@param opts table { name?, width, height, z_order?, swallow?, on_click?, on_touch_ended?, visible? }
---@return any
function Primitives.dismiss_mask(scope, ctx, opts)
  opts = opts or {}
  local w, h = opts.width, opts.height
  local swallow = opts.swallow ~= false
  local z_order = opts.z_order or Tokens.Z.HUD_POPUP_MASK
  local mask = ctx.create_node(scope, "EUILayout", {
    Name = opts.name or "mask_dismiss",
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(w / 2, h / 2),
    Size = Tokens.vec2(w, h),
    Visible = opts.visible ~= false,
    TouchEnabled = true,
    SwallowTouchEnabled = swallow,
    LocalZOrder = z_order,
  })
  mask.TouchEnabled = true
  mask.SwallowTouchEnabled = swallow
  mask.LocalZOrder = z_order
  connect_if_present(scope, ctx, mask.OnClicked, opts.on_click)
  connect_if_present(scope, ctx, mask.OnTouchEnded, opts.on_touch_ended)
  return mask
end

--- 模态弹窗半透明暗色背景遮罩（统一 official://image/14588 + 显式 Opacity）。
---@param scope table
---@param ctx table
---@param opts table { name?, width, height, opacity?, z_order?, on_dismiss?, animate? }
---@return any
function Primitives.modal_backdrop(scope, ctx, opts)
  opts = opts or {}
  local w, h = opts.width, opts.height
  local opacity = opts.opacity or Tokens.OPACITY.MODAL_MASK
  local z_order = opts.z_order or Tokens.Z.MODAL_MASK
  local mask = ctx.create_node(scope, "EUIImage", {
    Name = opts.name or "mask_modal",
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(w / 2, h / 2),
    Size = Tokens.vec2(w, h),
    Image = Tokens.ASSET.MODAL_MASK,
    Visible = opts.visible ~= false,
    Opacity = opacity,
    TouchEnabled = true,
    SwallowTouchEnabled = true,
    LocalZOrder = z_order,
  })
  mask.Image = Tokens.ASSET.MODAL_MASK
  mask.TouchEnabled = true
  mask.SwallowTouchEnabled = true
  mask.LocalZOrder = z_order
  if opts.animate ~= false then
    Primitives.tween_fade_in(mask, opacity, Tokens.ANIM.FAST)
  else
    mask.Opacity = opacity
  end
  connect_if_present(scope, ctx, mask.OnClicked, opts.on_dismiss)
  return mask
end

--- 纯容器（无背景图，用于分组与裁切）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, z_order?, clipping?, visible?, touch?, swallow? }
---@return any
function Primitives.container(scope, ctx, opts)
  local r = opts.rect
  local node = ctx.create_node(scope, "EUILayout", {
    Name = opts.name,
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(r.x, r.y),
    Size = Tokens.vec2(r.w, r.h),
    Visible = opts.visible ~= false,
    LocalZOrder = opts.z_order or 0,
  })
  node.TouchEnabled = opts.touch == true
  node.SwallowTouchEnabled = opts.swallow == true
  node.LocalZOrder = opts.z_order or 0
  if opts.clipping ~= nil then
    safe_write(node, "ClippingEnabled", opts.clipping == true)
  end
  return node
end

-- 显式九宫格优先，否则自动钳制。
local function apply_image_stretch(node, img, rect, stretch)
  if stretch ~= nil then
    local value = type(stretch) == "table" and Primitives.safe_stretch(img, rect.w, rect.h, stretch) or stretch
    safe_write(node, "StretchArea", value)
    return
  end
  local auto = Primitives.safe_stretch(img, rect.w, rect.h)
  if auto ~= nil then
    safe_write(node, "StretchArea", auto)
  end
end

--- 静态图片 / 官方贴图表面（自动钳制安全九宫格，默认禁触控）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, image?, color?, opacity?, stretch?, z_order?, visible?, touch?, swallow? }
---@return any
function Primitives.image(scope, ctx, opts)
  local r = opts.rect
  local img = opts.image or Tokens.ASSET.BLOCK
  local opacity = opts.opacity or Tokens.OPACITY.SOLID
  local z_order = opts.z_order or 0
  local node = ctx.create_node(scope, "EUIImage", {
    Name = opts.name,
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(r.x, r.y),
    Size = Tokens.vec2(r.w, r.h),
    Image = img,
    Visible = opts.visible ~= false,
    Opacity = opacity,
    LocalZOrder = z_order,
  })
  node.Image = img
  if opts.color ~= nil then
    node.Color = Tokens.color(opts.color)
  end
  node.Opacity = opacity
  node.TouchEnabled = opts.touch == true
  node.SwallowTouchEnabled = opts.swallow == true
  node.LocalZOrder = z_order
  apply_image_stretch(node, img, r, opts.stretch)
  return node
end

--- HUD 横向羽化渐变文字条（15009 + 深海半透染色）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, color?, opacity?, z_order?, visible? }
---@return any
function Primitives.strip(scope, ctx, opts)
  return Primitives.image(scope, ctx, {
    name = opts.name,
    parent = opts.parent,
    rect = opts.rect,
    image = opts.image or Tokens.ASSET.GRADIENT_H,
    color = opts.color or Tokens.COLOR.HUD_STRIP,
    opacity = opts.opacity or Tokens.OPACITY.HUD_STRIP,
    z_order = opts.z_order or Tokens.Z.HUD_BG,
    visible = opts.visible,
    touch = false,
    swallow = false,
  })
end

--- HUD 深海玻璃浮层底板（11017 平铺，任意长宽比零变形）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, color?, opacity?, z_order?, visible?, touch?, swallow? }
---@return any
function Primitives.hud_panel(scope, ctx, opts)
  return Primitives.image(scope, ctx, {
    name = opts.name,
    parent = opts.parent,
    rect = opts.rect,
    image = opts.image or Tokens.ASSET.BLOCK,
    color = opts.color or Tokens.COLOR.HUD_PANEL,
    opacity = opts.opacity or Tokens.OPACITY.HUD_SURFACE,
    z_order = opts.z_order or Tokens.Z.HUD_BG,
    visible = opts.visible,
    touch = opts.touch == true,
    swallow = opts.swallow == true,
  })
end

--- HUD 底条兼容入口：矮条走 strip，厚面板走 hud_panel（弃用 11140 / 31008）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, image?, z_order?, opacity?, visible?, color?, touch?, swallow? }
---@return any
function Primitives.capsule(scope, ctx, opts)
  local r = opts.rect
  local is_strip = (r.h <= 64) and (r.h > 0) and ((r.w / r.h) >= 2.2)
  if is_strip then
    return Primitives.strip(scope, ctx, opts)
  end
  return Primitives.hud_panel(scope, ctx, opts)
end

-- 对齐：缺省居中。
local function apply_label_alignment(node, opts)
  local align_x = opts.align_x ~= nil and opts.align_x or 1
  local align_y = opts.align_y ~= nil and opts.align_y or 1
  safe_write(node, "TextHorizontalAlignment", align_x)
  safe_write(node, "TextVerticalAlignment", align_y)
end

-- 描边：显式要求才开。
local function apply_label_outline(node, opts)
  if opts.outline ~= true then
    safe_write(node, "OutlineEnabled", false)
    return
  end
  safe_write(node, "OutlineEnabled", true)
  safe_write(node, "OutlineWidth", opts.outline_width or 2)
  safe_write(node, "OutlineColor", Tokens.color(opts.outline_color or Tokens.COLOR.OUTLINE_DARK))
  safe_write(node, "OutlineOpacity", opts.outline_opacity or 0.85)
end

--- 规范化文本标签（圆体、TextColor、无阴影、描边可选、禁触控）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, text?, font_size?, bold?, color?, align_x?, align_y?, outline?, outline_color?, outline_width?, z_order?, visible? }
---@return any
function Primitives.label(scope, ctx, opts)
  local r = opts.rect
  local font_size = Layout.snap4(opts.font_size or Tokens.FONT_SIZE.BODY, Tokens.FONT_SIZE.MICRO)
  local text_color = Tokens.color(opts.color or Tokens.COLOR.TEXT_DARK)
  local z_order = opts.z_order or 0
  local node = ctx.create_node(scope, "EUITextLabel", {
    Name = opts.name,
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(r.x, r.y),
    Size = Tokens.vec2(r.w, r.h),
    Text = opts.text or "",
    FontSize = font_size,
    TextColor = text_color,
    Visible = opts.visible ~= false,
    LocalZOrder = z_order,
  })
  node.FontSize = font_size
  node.TextColor = text_color
  safe_write(node, "Font", Tokens.font(opts.bold == true))
  apply_label_alignment(node, opts)
  safe_write(node, "ShadowEnabled", false)
  apply_label_outline(node, opts)
  node.TouchEnabled = false
  node.SwallowTouchEnabled = false
  node.LocalZOrder = z_order
  return node
end

local function make_vec3(x, y, z)
  return (Vector3 and Vector3.New) and Vector3.New(x, y, z) or { x = x, y = y, z = z }
end

--- 在世界坐标挂载 3D 场景节点并交 scope 托管；失败返回 nil。
---@param scope table
---@param ctx table
---@param pos { x: number, y: number, z: number }
---@param name string
---@return any
function Primitives.scene_node_at(scope, ctx, pos, name)
  local create_fn = type(ctx) == "table" and ctx.services and ctx.services.create_scene_node_at
  if type(create_fn) ~= "function" or type(pos) ~= "table" then return nil end
  local ok, node = pcall(create_fn, make_vec3(pos.x, pos.y, pos.z), name) -- 宿主场景节点未就绪时跳过
  if ok and node then
    ctx.own_node(scope, node)
    return node
  end
  return nil
end

--- 原地更新世界空间节点（{ scene, node }）的位置、显隐与可选颜色。
---@param entry table|nil
---@param pos { x: number, y: number, z: number }|nil
---@param visible boolean
---@param color table|nil
function Primitives.update_world_node(entry, pos, visible, color)
  if not entry then return end
  if visible == false or type(pos) ~= "table" then
    entry.node.Visible = false
    if entry.scene then safe_write(entry.scene, "Visible", false) end
    return
  end
  if entry.scene then
    safe_write(entry.scene, "Position", make_vec3(pos.x, pos.y, pos.z))
    safe_write(entry.scene, "Visible", true)
  end
  safe_write(entry.node, "WorldPosition", { x = pos.x, y = pos.y, z = pos.z })
  entry.node.Visible = true
  if color then entry.node.Color = Tokens.color(color) end
end

--- 新建或原地更新带底槽、填充条与居中文案的 HUD 进度条。
---@param scope table
---@param ctx table
---@param entry table|nil
---@param opts table { bg_name, bar_name, label_name, rect, color, percent, text, font_size }
---@return table
function Primitives.progress_bar(scope, ctx, entry, opts)
  local rect = opts.rect
  if not entry then
    local bg = Primitives.image(scope, ctx, {
      name = opts.bg_name, rect = rect, image = Tokens.ASSET.BAR_BG,
      color = Tokens.COLOR.HUD_BAR_BG, opacity = Tokens.OPACITY.SOLID, z_order = Tokens.Z.HUD_BG,
    })
    local fill = ctx.create_node(scope, "EUILoadingBar", {
      Name = opts.bar_name, Parent = bg, Position = Tokens.vec2(rect.w / 2, rect.h / 2),
      Size = Tokens.vec2(math.max(4, rect.w - 8), math.max(4, rect.h - 8)),
      Image = Tokens.ASSET.BAR_FILL, Direction = 0, Percent = opts.percent, Visible = true, LocalZOrder = 1,
    })
    fill.Percent, fill.Color = opts.percent, Tokens.color(opts.color)
    fill.TouchEnabled, fill.SwallowTouchEnabled = false, false
    local label = Primitives.label(scope, ctx, {
      name = opts.label_name, rect = rect, text = opts.text, font_size = opts.font_size, bold = true,
      color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_CONTENT,
    })
    return { bg = bg, fill = fill, label = label }
  end
  Layout.apply(entry.bg, rect)
  Layout.apply(entry.label, rect)
  entry.bg.Visible, entry.fill.Visible, entry.label.Visible = true, true, true
  entry.fill.Percent, entry.label.Text = opts.percent, opts.text
  return entry
end

return Primitives
