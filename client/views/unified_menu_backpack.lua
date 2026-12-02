-- 统一菜单「背包」页内嵌适配层（归属 L2 client.views）：
-- 将统一菜单内容区尺寸换算为局部 rect，委托 MainHudBackpackPanel.mount_content 渲染两栏背包与跨容器拖拽。

local Layout = require("client.ui.layout")
local MainHudBackpackPanel = require("client.views.main_hud_backpack_panel")

local UnifiedMenuBackpack = {}

--- 挂载统一菜单背包页内容区。
---@param scope table
---@param ctx table
---@param parent any
---@param opts table|nil { width?, height?, pad?, top_offset?, bottom_pad?, screen_origin?, resolve_drop_target?, on_drop_resolver? }
function UnifiedMenuBackpack.mount_content(scope, ctx, parent, opts)
  opts = opts or {}
  local area_w = opts.width or 960
  local area_h = opts.height or 520
  local pad = opts.pad or 24
  local top_y = opts.top_offset or 8
  local bottom_pad = opts.bottom_pad or 16
  local content_w = Layout.snap4(math.max(320, area_w - pad * 2), 320)
  local content_h = Layout.snap4(math.max(180, area_h - top_y - bottom_pad), 180)
  local rect = Layout.from_top_left(area_h, pad, top_y, content_w, content_h)
  return MainHudBackpackPanel.mount_content(scope, ctx, parent, rect, opts)
end

return UnifiedMenuBackpack
