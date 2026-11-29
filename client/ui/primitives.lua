-- 统一 UI 底层安全原语（归属 L3 client.ui）：
-- 经实机取证与资产真源核验确立的硬不变量：
--   1. 全屏透明点击收起层必须用 EUILayout（零图像渲染，杜绝 EUIButton 空图 / Color.a=0 黑屏）；
--   2. 模态半透明遮罩统一用 EUIImage + official://image/14588 + 显式 Opacity（绝不靠 Color.a）；
--   3. 所有 EUITextLabel 只写 TextColor（绝不写 Color），统一内置圆体 Font，显式禁用 ShadowEnabled，
--      纯展示节点强制 TouchEnabled = false, SwallowTouchEnabled = false；
--   4. 所有带九宫格的贴图均经 Primitives.safe_stretch 按实际宽高自动钳制（top+bottom < h, left+right < w），
--      数学上杜绝九宫格折叠爆裂变形；
--   5. HUD 轻文字条采用横向羽化渐变 15009（零硬圆角框），HUD 浮层采用深海玻璃平铺 11017（零拉伸变形）。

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

--- 按资产元信息与控件实际宽高计算安全的九宫格 StretchArea（严格满足 top+bottom < h、left+right < w）。
---@param asset_uri string|nil
---@param w number|nil
---@param h number|nil
---@param custom_stretch table|nil { top, bottom, left, right }
---@return any
function Primitives.safe_stretch(asset_uri, w, h, custom_stretch)
  local raw = custom_stretch
  if raw == nil and asset_uri ~= nil then
    local meta = Tokens.ASSET_META[asset_uri]
    raw = meta and meta.stretch or nil
  end
  if type(raw) ~= "table" then
    return nil
  end
  local cw = (type(w) == "number" and w > 0) and w or 0
  local ch = (type(h) == "number" and h > 0) and h or 0
  local max_v = ch > 0 and math.max(0, math.floor(ch * 0.40)) or raw[1]
  local max_h = cw > 0 and math.max(0, math.floor(cw * 0.40)) or raw[3]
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

--- 标记节点为纯展示被动节点（绝不抢占摇杆或按钮触控）。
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

--- 安全淡入动画（0.15~0.25s + override=true）；无 Tween 方法时直接设为目标不透明度。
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

--- 安全位移过渡（0.15~0.25s + override=true）；无 Tween 方法时直接赋值。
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

--- 读回设备分辨率；无有效分辨率返回 nil。
---@param ctx table
---@param options table|nil
---@return { x: number, y: number }|nil
function Primitives.resolution(ctx, options)
  local raw = nil
  if type(options) == "table" and type(options.get_resolution) == "function" then
    local ok, v = pcall(options.get_resolution)
    if ok then raw = v end
  end
  if raw == nil and type(ctx) == "table" and type(ctx.services) == "table" then
    if type(ctx.services.get_device_resolution) == "function" then
      local ok, v = pcall(ctx.services.get_device_resolution)
      if ok then raw = v end
    elseif ctx.services.resolution ~= nil then
      raw = type(ctx.services.resolution) == "function" and ctx.services.resolution() or ctx.services.resolution
    end
  end
  if raw == nil and type(ctx) == "table" and ctx.root_node ~= nil then
    local ok, sz = pcall(function() return ctx.root_node.Size end)
    if ok then raw = sz end
  end
  local src = raw
  if src ~= nil and (type(src) == "table" or type(src) == "userdata") then
    ---@param v table
    local function read_xy(v)
      return v.x or v.X, v.y or v.Y
    end
    local ok, x, y = pcall(read_xy, src)
    if ok and type(x) == "number" and type(y) == "number" and x > 0 and y > 0 then
      return { x = x, y = y }
    end
  end
  return nil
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
  local mask = ctx.create_node(scope, "EUILayout", {
    Name = opts.name or "mask_dismiss",
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(w / 2, h / 2),
    Size = Tokens.vec2(w, h),
    Visible = opts.visible ~= false,
    TouchEnabled = true,
    SwallowTouchEnabled = opts.swallow ~= false,
    LocalZOrder = opts.z_order or Tokens.Z.HUD_POPUP_MASK,
  })
  mask.TouchEnabled = true
  mask.SwallowTouchEnabled = opts.swallow ~= false
  mask.LocalZOrder = opts.z_order or Tokens.Z.HUD_POPUP_MASK
  if type(opts.on_click) == "function" and mask.OnClicked ~= nil then
    ctx.connect(scope, mask.OnClicked, opts.on_click)
  end
  if type(opts.on_touch_ended) == "function" and mask.OnTouchEnded ~= nil then
    ctx.connect(scope, mask.OnTouchEnded, opts.on_touch_ended)
  end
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
    LocalZOrder = opts.z_order or Tokens.Z.MODAL_MASK,
  })
  mask.Image = Tokens.ASSET.MODAL_MASK
  mask.TouchEnabled = true
  mask.SwallowTouchEnabled = true
  mask.LocalZOrder = opts.z_order or Tokens.Z.MODAL_MASK
  if opts.animate ~= false then
    Primitives.tween_fade_in(mask, opacity, Tokens.ANIM.FAST)
  else
    mask.Opacity = opacity
  end
  if type(opts.on_dismiss) == "function" and mask.OnClicked ~= nil then
    ctx.connect(scope, mask.OnClicked, opts.on_dismiss)
  end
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

--- 静态图片 / 官方贴图表面（按 ASSET_META 与实际宽高自动钳制安全九宫格，默认禁止触控）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, image?, color?, opacity?, stretch?, z_order?, visible?, touch?, swallow? }
---@return any
function Primitives.image(scope, ctx, opts)
  local r = opts.rect
  local img = opts.image or Tokens.ASSET.BLOCK
  local node = ctx.create_node(scope, "EUIImage", {
    Name = opts.name,
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(r.x, r.y),
    Size = Tokens.vec2(r.w, r.h),
    Image = img,
    Visible = opts.visible ~= false,
    Opacity = opts.opacity or Tokens.OPACITY.SOLID,
    LocalZOrder = opts.z_order or 0,
  })
  node.Image = img
  if opts.color ~= nil then
    node.Color = Tokens.color(opts.color)
  end
  node.Opacity = opts.opacity or Tokens.OPACITY.SOLID
  node.TouchEnabled = opts.touch == true
  node.SwallowTouchEnabled = opts.swallow == true
  node.LocalZOrder = opts.z_order or 0
  if opts.stretch ~= nil then
    local st = type(opts.stretch) == "table" and Primitives.safe_stretch(img, r.w, r.h, opts.stretch) or opts.stretch
    safe_write(node, "StretchArea", st)
  else
    local auto_st = Primitives.safe_stretch(img, r.w, r.h)
    if auto_st ~= nil then
      safe_write(node, "StretchArea", auto_st)
    end
  end
  return node
end

--- HUD 横向羽化渐变文字条（15009 + 深海半透染色，无硬圆角框，文字自然融入 3D 场景）。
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

--- HUD 深海玻璃态轻量浮层底板（11017 纯平铺 + 深海半透色，任意长宽比零变形）。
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

--- HUD 轻底条 / 浮层底板兼容入口：矮条委托羽化渐变 strip，厚面板委托深海玻璃 hud_panel（弃用 11140 / 31008）。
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

--- 规范化文本标签（圆体、TextColor、无阴影、按需轻量描边、强制穿透触控）。
---@param scope table
---@param ctx table
---@param opts table { name, parent?, rect, text?, font_size?, bold?, color?, align_x?, align_y?, outline?, outline_color?, outline_width?, z_order?, visible? }
---@return any
function Primitives.label(scope, ctx, opts)
  local r = opts.rect
  local font_size = Layout.snap4(opts.font_size or Tokens.FONT_SIZE.BODY, Tokens.FONT_SIZE.MICRO)
  local text_color = Tokens.color(opts.color or Tokens.COLOR.TEXT_DARK)
  local node = ctx.create_node(scope, "EUITextLabel", {
    Name = opts.name,
    Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(r.x, r.y),
    Size = Tokens.vec2(r.w, r.h),
    Text = opts.text or "",
    FontSize = font_size,
    TextColor = text_color,
    Visible = opts.visible ~= false,
    LocalZOrder = opts.z_order or 0,
  })
  node.FontSize = font_size
  node.TextColor = text_color
  safe_write(node, "Font", Tokens.font(opts.bold == true))
  safe_write(node, "TextHorizontalAlignment", opts.align_x ~= nil and opts.align_x or 1)
  safe_write(node, "TextVerticalAlignment", opts.align_y ~= nil and opts.align_y or 1)
  safe_write(node, "ShadowEnabled", false)
  if opts.outline == true then
    safe_write(node, "OutlineEnabled", true)
    safe_write(node, "OutlineWidth", opts.outline_width or 2)
    safe_write(node, "OutlineColor", Tokens.color(opts.outline_color or Tokens.COLOR.OUTLINE_DARK))
    safe_write(node, "OutlineOpacity", opts.outline_opacity or 0.85)
  else
    safe_write(node, "OutlineEnabled", false)
  end
  node.TouchEnabled = false
  node.SwallowTouchEnabled = false
  node.LocalZOrder = opts.z_order or 0
  return node
end

local function make_vec3(x, y, z)
  return (Vector3 and Vector3.New) and Vector3.New(x, y, z) or { x = x, y = y, z = z }
end

--- 在世界坐标处挂载 3D 场景节点并交给 scope 托管；未提供服务或创建失败返回 nil。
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
