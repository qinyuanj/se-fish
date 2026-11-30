-- 唯一坐标系排版器（归属 L3 client.ui）：
-- 统一 EUI 原生坐标语义：
--   - 画布原点在左下角，X 向右为正，Y 向上为正；
--   - 节点默认 Anchor = (0.5, 0.5)，Position 始终表示节点中心点；
--   - 子节点 Position 相对父节点左下角原点（不是父节点中心）。
-- 所有矩形表统一形态为 { x, y, w, h }（中心点 + 宽高）。

local Tokens = require("client.ui.tokens")

local Layout = {}

-- 弱表缓存按钮文字安全内边距配置（不往引擎 userdata 写自定义字段）。
---@type table<any, { x: number, y: number, dy: number }>
local button_label_metrics = setmetatable({}, { __mode = "k" })

--- 对齐到 4px 栅格（四舍五入，保留至少 min_val）。
---@param value number
---@param min_val number|nil
---@return number
function Layout.snap4(value, min_val)
  local snapped = math.floor((tonumber(value) or 0) / 4 + 0.5) * 4
  if min_val ~= nil and snapped < min_val then
    return min_val
  end
  return snapped
end

--- 构造中心点矩形。
---@param x number
---@param y number
---@param w number
---@param h number
---@return { x: number, y: number, w: number, h: number }
function Layout.rect(x, y, w, h)
  return { x = x, y = y, w = w, h = h }
end

--- 按水平/垂直安全内边距与可选光学纵向微调内缩矩形（杜绝文字贴靠边框或圆角弧线）。
---@param r { x: number, y: number, w: number, h: number }
---@param pad_x number
---@param pad_y number
---@param offset_y number|nil
---@return { x: number, y: number, w: number, h: number }
function Layout.inset(r, pad_x, pad_y, offset_y)
  local ix = math.max(0, math.min(pad_x or 0, math.floor(r.w * 0.35)))
  local iy = math.max(0, math.min(pad_y or 0, math.floor(r.h * 0.35)))
  local dy = offset_y or 0
  local max_dy = math.max(0, iy)
  if dy > max_dy then dy = max_dy elseif dy < -max_dy then dy = -max_dy end
  return Layout.rect(r.x, r.y + dy, math.max(4, r.w - ix * 2), math.max(4, r.h - iy * 2))
end

--- 未显式给内边距时按按钮尺寸取默认值（宽按钮 16/8，窄按钮 8/4）。
local function button_label_default_pad(w, h)
  return w >= 96 and 16 or 8, h >= 40 and 6 or 4
end

--- 计算按钮内部子标签局部居中安全矩形（相对按钮左下角原点）。
---@param w number
---@param h number
---@param pad_x number|nil
---@param pad_y number|nil
---@param offset_y number|nil
---@return { x: number, y: number, w: number, h: number }
function Layout.button_label_rect(w, h, pad_x, pad_y, offset_y)
  local default_px, default_py = button_label_default_pad(w, h)
  local px = pad_x ~= nil and pad_x or default_px
  local py = pad_y ~= nil and pad_y or default_py
  return Layout.inset(Layout.rect(w / 2, h / 2, w, h), px, py, offset_y or 0)
end

--- 记录按钮节点对应的子标签安全内边距（供 Layout.apply 重排时保持一致）。
---@param node any
---@param pad_x number
---@param pad_y number
---@param offset_y number|nil
function Layout.set_button_label_metrics(node, pad_x, pad_y, offset_y)
  if node ~= nil then
    button_label_metrics[node] = { x = pad_x, y = pad_y, dy = offset_y or 0 }
  end
end

--- 返回矩形四条边：left, right, bottom, top。
---@param r { x: number, y: number, w: number, h: number }
---@return number, number, number, number
function Layout.edges(r)
  local hw, hh = r.w / 2, r.h / 2
  return r.x - hw, r.x + hw, r.y - hh, r.y + hh
end

--- 从四条边构造中心点矩形。
---@param left number
---@param right number
---@param bottom number
---@param top number
---@return { x: number, y: number, w: number, h: number }
function Layout.from_edges(left, right, bottom, top)
  return Layout.rect((left + right) / 2, (bottom + top) / 2, right - left, top - bottom)
end

--- AABB 重叠检测（带 0.5px 浮点容差）。
---@param a { x: number, y: number, w: number, h: number }
---@param b { x: number, y: number, w: number, h: number }
---@param eps number|nil
---@return boolean
function Layout.overlaps(a, b, eps)
  local e = eps or 0.5
  local al, ar, ab, at = Layout.edges(a)
  local bl, br, bb, bt = Layout.edges(b)
  return al < br - e and bl < ar - e and ab < bt - e and bb < at - e
end

--- 判断 inner 是否完全在 outer 内（带 0.5px 容差）。
---@param inner { x: number, y: number, w: number, h: number }
---@param outer { x: number, y: number, w: number, h: number }
---@param eps number|nil
---@return boolean
function Layout.inside(inner, outer, eps)
  local e = eps or 0.5
  local il, ir, ib, it = Layout.edges(inner)
  local ol, orr, ob, ot = Layout.edges(outer)
  return il >= ol - e and ir <= orr + e and ib >= ob - e and it <= ot + e
end

--- 在父容器 (parent_w, parent_h) 内居中放置尺寸 (w, h)。
---@param parent_w number
---@param parent_h number
---@param w number
---@param h number
---@return { x: number, y: number, w: number, h: number }
function Layout.center_in(parent_w, parent_h, w, h)
  return Layout.rect(parent_w / 2, parent_h / 2, w, h)
end

--- 在父容器内按「距左边 left、距顶边 top」计算 EUI 中心点矩形（Y-up 自动翻转）。
---@param parent_h number 父容器高度（必填，杜绝错读）
---@param left number 距父左边缘像素
---@param top number 距父顶边缘像素
---@param w number
---@param h number
---@return { x: number, y: number, w: number, h: number }
function Layout.from_top_left(parent_h, left, top, w, h)
  return Layout.rect(left + w / 2, parent_h - top - h / 2, w, h)
end

--- 在父容器内按「距右边 right、距顶边 top」计算 EUI 中心点矩形。
---@param parent_w number
---@param parent_h number
---@param right number 距父右边缘像素
---@param top number 距父顶边缘像素
---@param w number
---@param h number
---@return { x: number, y: number, w: number, h: number }
function Layout.from_top_right(parent_w, parent_h, right, top, w, h)
  return Layout.rect(parent_w - right - w / 2, parent_h - top - h / 2, w, h)
end

--- 在父容器内按「距左边 left、距底边 bottom」计算 EUI 中心点矩形。
---@param left number
---@param bottom number
---@param w number
---@param h number
---@return { x: number, y: number, w: number, h: number }
function Layout.from_bottom_left(left, bottom, w, h)
  return Layout.rect(left + w / 2, bottom + h / 2, w, h)
end

--- 在父容器内水平居中、距顶边 top。
---@param parent_w number
---@param parent_h number
---@param top number
---@param w number
---@param h number
---@return { x: number, y: number, w: number, h: number }
function Layout.top_center(parent_w, parent_h, top, w, h)
  return Layout.rect(parent_w / 2, parent_h - top - h / 2, w, h)
end

--- 在父容器内水平居中、距底边 bottom。
---@param parent_w number
---@param bottom number
---@param w number
---@param h number
---@return { x: number, y: number, w: number, h: number }
function Layout.bottom_center(parent_w, bottom, w, h)
  return Layout.rect(parent_w / 2, bottom + h / 2, w, h)
end

--- 网格单元格定位（1-based index，行主序自上而下、从左到右）。
---@param parent_h number
---@param origin_left number
---@param origin_top number
---@param cols number
---@param index number
---@param cell_w number
---@param cell_h number
---@param gap_x number
---@param gap_y number
---@return { x: number, y: number, w: number, h: number }
function Layout.grid_cell(parent_h, origin_left, origin_top, cols, index, cell_w, cell_h, gap_x, gap_y)
  local col = (index - 1) % cols
  local row = math.floor((index - 1) / cols)
  local left = origin_left + col * (cell_w + gap_x)
  local top = origin_top + row * (cell_h + gap_y)
  return Layout.from_top_left(parent_h, left, top, cell_w, cell_h)
end

--- 水平均分按钮行（居中排布 count 个按钮）。
---@param parent_w number
---@param y_center number
---@param count number
---@param btn_w number
---@param btn_h number
---@param gap number
---@return table[]
function Layout.centered_row(parent_w, y_center, count, btn_w, btn_h, gap)
  local total_w = count * btn_w + math.max(0, count - 1) * gap
  local start_left = (parent_w - total_w) / 2
  local rects = {}
  for i = 1, count do
    local left = start_left + (i - 1) * (btn_w + gap)
    rects[i] = Layout.rect(left + btn_w / 2, y_center, btn_w, btn_h)
  end
  return rects
end

--- 取节点上托管的 "LabelButtonText" 子标签；测试替身与引擎节点通用，取不到返回 nil。
---@param node any
---@return any|nil
local function find_label_child(node)
  local ok_find, sub = pcall(function()
    return node.FindFirstChild and node:FindFirstChild("LabelButtonText", false) or nil
  end) -- 兼容测试替身与引擎节点
  if not ok_find then
    return nil
  end
  return sub
end

--- 取按钮文字安全内边距三元组；未登记时给出 nil / nil / 0。
---@param node any
---@return number|nil pad_x, number|nil pad_y, number offset_y
local function label_metrics_triple(node)
  local m = button_label_metrics[node]
  if m == nil then
    return nil, nil, 0
  end
  return m.x, m.y, m.dy
end

--- 按登记的三元组重排子标签（与按钮保持零错位）。
---@param sub any
---@param node any
---@param r { x: number, y: number, w: number, h: number }
local function apply_label_rect(sub, node, r)
  local pad_x, pad_y, offset_y = label_metrics_triple(node)
  local sub_r = Layout.button_label_rect(r.w, r.h, pad_x, pad_y, offset_y)
  sub.Position = Tokens.vec2(sub_r.x, sub_r.y)
  sub.Size = Tokens.vec2(sub_r.w, sub_r.h)
end

--- 把矩形应用到 EUI 节点（同时同步按钮内部托管的子标签安全区，保持零错位）。
---@param node any
---@param r { x: number, y: number, w: number, h: number }
---@return any
function Layout.apply(node, r)
  if node == nil or r == nil then
    return node
  end
  node.Position = Tokens.vec2(r.x, r.y)
  node.Size = Tokens.vec2(r.w, r.h)
  local sub = find_label_child(node)
  if sub ~= nil then
    apply_label_rect(sub, node, r)
  end
  return node
end

return Layout
