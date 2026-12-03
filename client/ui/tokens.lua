-- 统一 UI Design Token（归属 L3 client.ui，单一真相）：
-- 暖光海岛 · 蛋仔原生质感设计语言（Eggy Island Crisp）：
--   1. 三层表面严格分工：
--      - L1 3D 场景 HUD 轻文字条采用横向羽化渐变条 15009（无硬圆角框），浮层采用深海玻璃平铺 11017；
--      - L2 模态弹窗采用蛋仔立体框架 31003/16347 + 暖米平铺内容区 + 极简页签/列表行（零嵌套圆角框）；
--      - L3 物品格仅限 1:1 正方形实木格 11089，禁止横拉作宽文字按钮；
--   2. 全部资产 URI 均在官方 eui_img_presets 实证存在，配 ASSET_META 尺寸与安全九宫格；
--   3. 所有尺寸、间距与字号严格取 4 的整数倍，仅使用内置圆体（YUANTI_BOLD / YUANTI_REGULAR）；
--   4. 全局单调递增 Z-Layer 分层表，杜绝同层 ZOrder 冲突。

local Tokens = {}

-- 4px 栅格间距与安全留白
Tokens.GRID = 4
Tokens.SPACE = {
  XS = 4,
  SM = 8,
  MD = 12,
  LG = 16,
  XL = 20,
  XXL = 24,
  PANEL_PAD = 32,
  SAFE_EDGE = 16,
}

-- 字号阶梯（全部为 4 的整数倍）
Tokens.FONT_SIZE = {
  TITLE = 40,
  SUBTITLE = 32,
  BUTTON = 28,
  BODY = 24,
  CAPTION = 20,
  MICRO = 16,
}

-- 全局 Z-Layer 分层表（所有视图必须引用，禁止手写魔术数字）
Tokens.Z = {
  HUD_BG = 10,
  HUD_CONTENT = 20,
  HUD_ACCENT = 24,
  HUD_FLASH = 30,
  HUD_POPUP_MASK = 40,
  HUD_POPUP_BG = 44,
  HUD_POPUP_CONTENT = 48,
  HUD_POPUP_LABEL = 52,
  BACKPACK_MASK = 60,
  BACKPACK_PANEL = 64,
  BACKPACK_CONTENT = 68,
  BACKPACK_LABEL = 72,
  MODAL_MASK = 100,
  MODAL_PANEL = 110,
  MODAL_CONTENT = 114,
  MODAL_LABEL = 118,
  LOOT_FEED = 120,
  POPOVER_MASK = 124,
  POPOVER_PANEL = 128,
  OVERLAY_MASK = 140,
  OVERLAY_PANEL = 150,
  OVERLAY_CONTENT = 154,
  OVERLAY_LABEL = 158,
  TOAST = 200,
}

-- 面板开关与位置过渡时长（DESIGN.md：0.15~0.25s + override=true）
Tokens.ANIM = {
  FAST = 0.16,
  NORMAL = 0.20,
  SLOW = 0.24,
}

-- 常用不透明度（0~1，与 Color alpha 区分）
Tokens.OPACITY = {
  MODAL_MASK = 0.56,
  OVERLAY_MASK = 0.64,
  HUD_STRIP = 0.82,
  HUD_CAPSULE = 0.84,
  HUD_SURFACE = 0.90,
  SOLID = 1.0,
}

-- 100% 经官方 eui_img_presets 核验存在的资产协议 URI（严禁臆造 ID 或裸数字）
Tokens.ASSET = {
  -- 基础平铺色块、圆形、半透遮罩、羽化渐变条与装饰线
  BLOCK = "official://image/11017",
  CIRCLE = "official://image/11018",
  MODAL_MASK = "official://image/14588",
  GRADIENT_H = "official://image/15009",
  DECOR_LINE = "official://image/15014",
  -- 蛋仔官方立体弹窗框架
  MODAL_SMALL = "official://image/16347",
  MODAL_MEDIUM = "official://image/31003",
  MODAL_COMPACT = "official://image/31007",
  -- 金属高光主辅大按钮（274x122）
  BTN_GOLD = "official://image/10066",
  BTN_BLUE = "official://image/10067",
  -- 卡通渐变胶囊双态按钮（252x82，适合 HUD 动作键、中矮按钮与世界气泡）
  BTN_PILL_GOLD = "official://image/10049",
  BTN_PILL_GOLD_PRESS = "official://image/10050",
  BTN_PILL_BLUE = "official://image/10047",
  BTN_PILL_BLUE_PRESS = "official://image/10048",
  -- 紧凑小号双态按钮（110x69）
  BTN_SM_GOLD = "official://image/10053",
  BTN_SM_GOLD_PRESS = "official://image/10054",
  BTN_SM_BLUE = "official://image/10051",
  BTN_SM_BLUE_PRESS = "official://image/10052",
  -- 官方禁用灰胶囊按钮（200x96，Class 1 实证存在）
  BTN_DISABLED = "official://image/10100",
  -- 正圆动作按钮（130x130，攻击大圆键等）
  BTN_CIRCLE_GOLD = "official://image/10059",
  BTN_CIRCLE_GOLD_PRESS = "official://image/10060",
  BTN_CIRCLE_BLUE = "official://image/10057",
  BTN_CIRCLE_BLUE_PRESS = "official://image/10058",
  -- 官方独立关闭图标按钮（105x85）
  BTN_CLOSE = "official://image/10011",
  BTN_CLOSE_PRESS = "official://image/10012",
  -- 海岛实木与金属物品格体系（100x100，仅限 1:1 正方形格位）
  SLOT_WOOD_BG = "official://image/11089",
  SLOT_WOOD_FRAME = "official://image/11094",
  SLOT_METAL_BG = "official://image/11090",
  SLOT_METAL_FRAME = "official://image/11086",
  -- 官方进度条与状态图标
  BAR_FILL = "official://image/30007",
  BAR_BG = "official://image/30008",
  BAR_MED_FILL = "official://image/30003",
  BAR_MED_BG = "official://image/30004",
  RING_FILL = "official://image/30013",
  RING_BG = "official://image/30014",
  COIN = "official://image/16878",
  ICON_HEART = "official://image/11007",
  ICON_FOOD = "official://image/11154",
}

-- 官方资产元信息真源：{ w, h, stretch = { top, bottom, left, right }?, free_aspect? }
-- StretchArea 遵循引擎 Vector4.New(top, bottom, left, right) 顺序，并在 Primitives.safe_stretch 自动按尺寸钳制。
Tokens.ASSET_META = {
  [Tokens.ASSET.BLOCK] = { w = 120, h = 120, free_aspect = true },
  [Tokens.ASSET.CIRCLE] = { w = 120, h = 120 },
  [Tokens.ASSET.MODAL_MASK] = { w = 104, h = 174, free_aspect = true },
  [Tokens.ASSET.GRADIENT_H] = { w = 478, h = 83, free_aspect = true },
  [Tokens.ASSET.DECOR_LINE] = { w = 1180, h = 22, free_aspect = true },
  [Tokens.ASSET.MODAL_SMALL] = { w = 1477, h = 580, stretch = { 56, 56, 56, 56 } },
  [Tokens.ASSET.MODAL_MEDIUM] = { w = 1449, h = 906, stretch = { 68, 68, 68, 68 } },
  [Tokens.ASSET.MODAL_COMPACT] = { w = 300, h = 436, stretch = { 40, 40, 40, 40 } },
  [Tokens.ASSET.BTN_GOLD] = { w = 274, h = 122, stretch = { 24, 24, 36, 36 } },
  [Tokens.ASSET.BTN_BLUE] = { w = 274, h = 122, stretch = { 24, 24, 36, 36 } },
  [Tokens.ASSET.BTN_PILL_GOLD] = { w = 252, h = 82, stretch = { 18, 18, 36, 36 } },
  [Tokens.ASSET.BTN_PILL_GOLD_PRESS] = { w = 252, h = 82, stretch = { 18, 18, 36, 36 } },
  [Tokens.ASSET.BTN_PILL_BLUE] = { w = 252, h = 82, stretch = { 18, 18, 36, 36 } },
  [Tokens.ASSET.BTN_PILL_BLUE_PRESS] = { w = 252, h = 82, stretch = { 18, 18, 36, 36 } },
  [Tokens.ASSET.BTN_SM_GOLD] = { w = 110, h = 69, stretch = { 16, 16, 20, 20 } },
  [Tokens.ASSET.BTN_SM_GOLD_PRESS] = { w = 110, h = 69, stretch = { 16, 16, 20, 20 } },
  [Tokens.ASSET.BTN_SM_BLUE] = { w = 110, h = 69, stretch = { 16, 16, 20, 20 } },
  [Tokens.ASSET.BTN_SM_BLUE_PRESS] = { w = 110, h = 69, stretch = { 16, 16, 20, 20 } },
  [Tokens.ASSET.BTN_DISABLED] = { w = 200, h = 96, stretch = { 18, 18, 28, 28 } },
  [Tokens.ASSET.BTN_CIRCLE_GOLD] = { w = 130, h = 130 },
  [Tokens.ASSET.BTN_CIRCLE_GOLD_PRESS] = { w = 130, h = 130 },
  [Tokens.ASSET.BTN_CIRCLE_BLUE] = { w = 130, h = 130 },
  [Tokens.ASSET.BTN_CIRCLE_BLUE_PRESS] = { w = 130, h = 130 },
  [Tokens.ASSET.BTN_CLOSE] = { w = 105, h = 85 },
  [Tokens.ASSET.BTN_CLOSE_PRESS] = { w = 105, h = 85 },
  [Tokens.ASSET.SLOT_WOOD_BG] = { w = 100, h = 100, stretch = { 16, 16, 16, 16 } },
  [Tokens.ASSET.SLOT_WOOD_FRAME] = { w = 100, h = 100, stretch = { 16, 16, 16, 16 } },
  [Tokens.ASSET.SLOT_METAL_BG] = { w = 100, h = 100, stretch = { 16, 16, 16, 16 } },
  [Tokens.ASSET.SLOT_METAL_FRAME] = { w = 100, h = 100, stretch = { 16, 16, 16, 16 } },
  [Tokens.ASSET.BAR_FILL] = { w = 506, h = 40, stretch = { 8, 8, 16, 16 } },
  [Tokens.ASSET.BAR_BG] = { w = 506, h = 40, stretch = { 8, 8, 16, 16 } },
  [Tokens.ASSET.BAR_MED_FILL] = { w = 346, h = 42, stretch = { 8, 8, 16, 16 } },
  [Tokens.ASSET.BAR_MED_BG] = { w = 346, h = 42, stretch = { 8, 8, 16, 16 } },
  [Tokens.ASSET.RING_FILL] = { w = 128, h = 128 },
  [Tokens.ASSET.RING_BG] = { w = 128, h = 128 },
  [Tokens.ASSET.COIN] = { w = 156, h = 156 },
  [Tokens.ASSET.ICON_HEART] = { w = 95, h = 74 },
  [Tokens.ASSET.ICON_FOOD] = { w = 156, h = 156 },
}

-- 4 元素 RGBA 配色表（全部 0~255，贴图原色 TINT_WHITE 与语义色严格分离）
Tokens.COLOR = {
  -- 贴图原色叠色与按压微反馈
  TINT_WHITE = { 255, 255, 255, 255 },
  GOLD_PRESS = { 232, 224, 208, 255 },
  BLUE_PRESS = { 220, 232, 248, 255 },
  -- 浅色弹窗底板、暖米子面板与扁平列表行
  MODAL_BG = { 255, 255, 255, 255 },
  MODAL_SURFACE = { 245, 240, 230, 255 },
  MODAL_CARD = { 255, 255, 255, 255 },
  MODAL_CARD_MUTED = { 236, 231, 221, 255 },
  MODAL_CARD_ACTIVE = { 255, 240, 200, 255 },
  MODAL_CARD_PRESS = { 248, 228, 180, 255 },
  MODAL_DIVIDER = { 224, 212, 190, 255 },
  -- 浅底深色字（高对比）
  TEXT_DARK = { 44, 48, 60, 255 },
  TEXT_MUTED = { 104, 108, 122, 255 },
  TEXT_GOLD_DARK = { 164, 96, 14, 255 },
  -- 深底/彩色底白字与强调字
  WHITE = { 255, 255, 255, 255 },
  TEXT_GOLD = { 255, 214, 86, 255 },
  TEXT_SOFT_WHITE = { 236, 242, 248, 255 },
  -- 语义强调色（纯色指示条、危险按钮、选中态）
  GOLD = { 246, 184, 46, 255 },
  BLUE = { 64, 152, 240, 255 },
  SELECTED = { 255, 226, 148, 255 },
  SELECTED_PRESS = { 244, 204, 116, 255 },
  DANGER = { 220, 68, 68, 255 },
  DANGER_PRESS = { 188, 48, 48, 255 },
  DISABLED = { 196, 202, 212, 255 },
  SURFACE_BTN = { 236, 231, 221, 255 },
  SURFACE_BTN_PRESS = { 224, 218, 206, 255 },
  -- 3D 场景 HUD 配色（深海蓝柔和渐变条、玻璃浮层与实木物品格）
  HUD_STRIP = { 18, 32, 54, 255 },
  HUD_PANEL = { 20, 34, 56, 255 },
  HUD_CAPSULE = { 18, 32, 54, 255 },
  HUD_SLOT = { 255, 255, 255, 255 },
  HUD_SLOT_PRESS = { 228, 220, 208, 255 },
  HUD_SLOT_EMPTY = { 212, 204, 192, 255 },
  HUD_BAR_BG = { 255, 255, 255, 255 },
  HEALTH = { 236, 76, 84, 255 },
  HUNGER = { 248, 172, 48, 255 },
  REEL_FILL = { 64, 204, 124, 255 },
  TOAST_BG = { 18, 32, 54, 255 },
  -- 描边色
  OUTLINE_DARK = { 18, 28, 44, 255 },
  OUTLINE_GOLD = { 132, 74, 12, 255 },
  OUTLINE_BLUE = { 20, 66, 126, 255 },
  -- 警告闪烁红边与战斗/区域状态语义色
  STARVE_FLASH = { 228, 52, 52, 255 },
  FRIENDLY_CYAN = { 84, 224, 255, 255 },
  SLEEP_ICE = { 140, 212, 255, 255 },
  ZONE_SAFE_BG = { 18, 72, 60, 255 },
  ZONE_SAFE_TEXT = { 156, 248, 192, 255 },
  ZONE_PK_BG = { 96, 30, 36, 255 },
  ZONE_PK_TEXT = { 255, 208, 124, 255 },
}

-- 统一 4 元素表转引擎 Color；离线无 Color 构造器时返回原表。
---@param rgba table|userdata
---@return any
function Tokens.color(rgba)
  if type(rgba) ~= "table" then
    return rgba
  end
  if Color ~= nil and type(Color.New) == "function" then
    return Color.New(rgba[1], rgba[2], rgba[3], rgba[4] or 255)
  end
  return rgba
end

--- 读取内置圆体字体枚举；离线测试无 Enums 时退回字面量名。
---@param bold boolean|nil
---@return any
function Tokens.font(bold)
  local font_enum = Enums and Enums.TextFontType or nil
  if bold then
    return (font_enum and font_enum.YUANTI_BOLD) or "YUANTI_BOLD"
  end
  return (font_enum and font_enum.YUANTI_REGULAR) or "YUANTI_REGULAR"
end

--- 构造 Vector2；离线无 Vector2 构造器时退回 { x, y }。
---@param x number
---@param y number
---@return any
function Tokens.vec2(x, y)
  if Vector2 ~= nil and type(Vector2.New) == "function" then
    return Vector2.New(x, y)
  end
  return { x = x, y = y }
end

--- 构造 Vector4（九宫格 StretchArea，严格遵循引擎 top, bottom, left, right 顺序）。
---@param top number
---@param bottom number
---@param left number
---@param right number
---@return any
function Tokens.vec4(top, bottom, left, right)
  if Vector4 ~= nil and type(Vector4.New) == "function" then
    return Vector4.New(top, bottom, left, right)
  end
  return { x = top, y = bottom, z = left, w = right }
end

-- 需在 RootView 启动时统一隐藏的旧编辑器预置业务画布（绝不销毁，仅隐藏避免黑幕与重名冲突）。
Tokens.LEGACY_PRESET_SCREENS = {
  "ScreenMain",
  "ScreenShop",
  "DialogNoticeConfirm",
  "ScreenMsg",
}

return Tokens
