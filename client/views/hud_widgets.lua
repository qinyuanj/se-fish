--- HUD 通用节点构造器（L4 client.views，委托 L3 client.ui 统一原语层）。
--- 保持常驻 HUD 各视图简洁构造入口，并严格遵守圆体、4px 栅格、零 ButtonText 双重重影与触控穿透约定。
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local ViewUtil = require("client.views.view_util")

local HudWidgets = {}

--- 标签默认层级；按全局 Z-Layer 分层表取值。
HudWidgets.DEFAULT_Z_ORDER = Tokens.Z.HUD_CONTENT

--- 按钮默认底色（深海蓝半透明 HUD 槽位风格）；特例用 spec.normal / spec.press 覆盖。
HudWidgets.BUTTON_COLORS = {
  NORMAL = Tokens.COLOR.HUD_SLOT,
  PRESS = Tokens.COLOR.HUD_SLOT_PRESS,
  DISABLED = Tokens.COLOR.DISABLED,
}

local BUTTON_IMAGE = Tokens.ASSET.SLOT_WOOD_BG

-- 三态贴图：未给按压/禁用贴图时逐级回落主贴图。
local function button_images(spec)
  local img = spec.image or BUTTON_IMAGE
  return img, spec.press_image or img, spec.disable_image or img
end

-- spec.stretch == false 显式关掉九宫格；表值走自定义九宫格，其余按尺寸自动钳制。
local function button_stretch(spec, img)
  if spec.stretch == false then
    return nil
  end
  return Primitives.safe_stretch(img, spec.w, spec.h, spec.stretch)
end

-- 建点属性（与建点后的显式回填双写：EUI 替身不认 props 里的字段）。
local function button_props(ctx, spec, img, press_img, disable_img, stretch)
  local props = {
    Name = spec.name,
    Parent = spec.parent or ctx.root_node,
    Position = Tokens.vec2(spec.x, spec.y),
    Size = Tokens.vec2(spec.w, spec.h),
    ButtonText = "",
    NormalImage = img,
    PressImage = press_img,
    DisableImage = disable_img,
  }
  if stretch ~= nil then
    props.StretchArea = stretch
  end
  return props
end

-- 三态贴图与九宫格回填（ButtonText 恒为空，文字由同级标签承担）。
local function apply_button_images(btn, img, press_img, disable_img, stretch)
  btn.ButtonText = ""
  btn.NormalImage = img
  btn.PressImage = press_img
  btn.DisableImage = disable_img
  if stretch ~= nil then
    btn.StretchArea = stretch
  end
end

-- 三态底色：spec 覆盖优先，缺省走 HUD 槽位配色。
local function apply_button_colors(btn, spec)
  btn.ButtonNormalColor = ViewUtil.color(spec.normal or HudWidgets.BUTTON_COLORS.NORMAL)
  btn.ButtonPressColor = ViewUtil.color(spec.press or HudWidgets.BUTTON_COLORS.PRESS)
  btn.ButtonDisableColor = ViewUtil.color(spec.disabled or HudWidgets.BUTTON_COLORS.DISABLED)
end

-- 显隐只在显式给了值时写（保留替身默认），层级缺省取 HUD 内容层。
local function apply_button_layer(btn, spec)
  if spec.visible ~= nil then
    btn.Visible = spec.visible
  end
  btn.LocalZOrder = spec.z_order or Tokens.Z.HUD_CONTENT
end

--- 静态展示节点不接收触摸，避免挡住下面的按钮。
function HudWidgets.passive(node)
  return Primitives.passive(node)
end

--- 按中心点矩形摆放节点的位置与尺寸（同步刷新按钮内子 LabelButtonText 尺寸）。
---@param node any
---@param rect any { x, y, w, h }
function HudWidgets.place(node, rect)
  Layout.apply(node, rect)
end

--- HUD 按钮（1:1 物品格默认 11089 实木格，非正方形动作键显式传入胶囊贴图或纯色块；
--- 自动按尺寸钳制安全九宫格，严禁写 ButtonText，文字独立于同级高 ZOrder 标签）。
---@param ctx table RootView 上下文
---@param scope table EffectBuilder
---@param spec table { name, x, y, w, h, parent?, image?, press_image?, disable_image?, stretch?, normal?, press?, disabled?, touch?, swallow?, visible?, z_order? }
---@return table button
function HudWidgets.button(ctx, scope, spec)
  local img, press_img, disable_img = button_images(spec)
  local stretch = button_stretch(spec, img)
  local btn = ctx.create_node(scope, "EUIButton",
    button_props(ctx, spec, img, press_img, disable_img, stretch))
  btn.TouchEnabled = spec.touch ~= false
  btn.SwallowTouchEnabled = spec.swallow ~= false
  apply_button_images(btn, img, press_img, disable_img, stretch)
  apply_button_colors(btn, spec)
  apply_button_layer(btn, spec)
  return btn
end

--- HUD 标签（委托 Primitives.label，默认圆体白字 + 轻量描边 + 禁用阴影与触控）。
---@param ctx table RootView 上下文
---@param scope table EffectBuilder
---@param spec table { name, x, y, w, h, parent?, text?, font_size?, bold?, text_color?, outline?, outline_color?, align_x?, align_y?, z_order?, visible? }
---@return table label
function HudWidgets.label(ctx, scope, spec)
  return Primitives.label(scope, ctx, {
    name = spec.name,
    parent = spec.parent,
    rect = Layout.rect(spec.x, spec.y, spec.w, spec.h),
    text = spec.text,
    font_size = spec.font_size or Tokens.FONT_SIZE.CAPTION,
    bold = spec.bold ~= false,
    color = spec.text_color or Tokens.COLOR.WHITE,
    outline = spec.outline ~= false,
    outline_color = spec.outline_color or Tokens.COLOR.OUTLINE_DARK,
    align_x = spec.align_x ~= nil and spec.align_x or 1,
    align_y = spec.align_y ~= nil and spec.align_y or 1,
    z_order = spec.z_order or HudWidgets.DEFAULT_Z_ORDER,
    visible = spec.visible,
  })
end

return HudWidgets
