--- HUD 通用节点构造器（L2 client.views，委托 L3 client.ui 统一原语层）。
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local ViewUtil = require("client.views.view_util")

local HudWidgets = {}

HudWidgets.DEFAULT_Z_ORDER = Tokens.Z.HUD_CONTENT
HudWidgets.BUTTON_COLORS = {
  NORMAL = Tokens.COLOR.HUD_SLOT,
  PRESS = Tokens.COLOR.HUD_SLOT_PRESS,
  DISABLED = Tokens.COLOR.DISABLED,
}
HudWidgets.passive = Primitives.passive
HudWidgets.place = Layout.apply

--- HUD 按钮（默认 11089 实木格，自动钳制安全九宫格，严禁写 ButtonText）。
---@param ctx table
---@param scope table
---@param spec table
---@return table button
function HudWidgets.button(ctx, scope, spec)
  local img = spec.image or Tokens.ASSET.SLOT_WOOD_BG
  local press_img, disable_img = spec.press_image or img, spec.disable_image or img
  local stretch = spec.stretch ~= false and Primitives.safe_stretch(img, spec.w, spec.h, spec.stretch) or nil
  local props = {
    Name = spec.name, Parent = spec.parent or ctx.root_node,
    Position = Tokens.vec2(spec.x, spec.y), Size = Tokens.vec2(spec.w, spec.h),
    ButtonText = "", NormalImage = img, PressImage = press_img, DisableImage = disable_img,
    StretchArea = stretch,
  }
  local btn = ctx.create_node(scope, "EUIButton", props)
  btn.TouchEnabled, btn.SwallowTouchEnabled = spec.touch ~= false, spec.swallow ~= false
  btn.ButtonText = ""
  btn.NormalImage, btn.PressImage, btn.DisableImage = img, press_img, disable_img
  if stretch ~= nil then btn.StretchArea = stretch end
  btn.ButtonNormalColor = ViewUtil.color(spec.normal or HudWidgets.BUTTON_COLORS.NORMAL)
  btn.ButtonPressColor = ViewUtil.color(spec.press or HudWidgets.BUTTON_COLORS.PRESS)
  btn.ButtonDisableColor = ViewUtil.color(spec.disabled or HudWidgets.BUTTON_COLORS.DISABLED)
  if spec.visible ~= nil then btn.Visible = spec.visible end
  btn.LocalZOrder = spec.z_order or Tokens.Z.HUD_CONTENT
  return btn
end

--- HUD 标签（委托 Primitives.label，默认圆体白字 + 轻量描边 + 禁用阴影与触控）。
---@param ctx table
---@param scope table
---@param spec table
---@return table label
function HudWidgets.label(ctx, scope, spec)
  return Primitives.label(scope, ctx, {
    name = spec.name, parent = spec.parent, rect = Layout.rect(spec.x, spec.y, spec.w, spec.h),
    text = spec.text, font_size = spec.font_size or Tokens.FONT_SIZE.CAPTION,
    bold = spec.bold ~= false, color = spec.text_color or Tokens.COLOR.WHITE,
    outline = spec.outline ~= false, outline_color = spec.outline_color or Tokens.COLOR.OUTLINE_DARK,
    align_x = spec.align_x ~= nil and spec.align_x or 1,
    align_y = spec.align_y ~= nil and spec.align_y or 1,
    z_order = spec.z_order or HudWidgets.DEFAULT_Z_ORDER, visible = spec.visible,
  })
end

return HudWidgets
