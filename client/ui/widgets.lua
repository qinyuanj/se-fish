-- 声明式复合 UI 控件构造器（归属 L3 client.ui，复用 Layout / Primitives / Controls）：
-- 统一收拢可滚动列表、页签栏、按钮网格、声明式标签组、分页槽网格、触摸事件绑定与 HUD 入口 spec。

local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")

local Widgets = {}

local function pick(value, fallback)
  if value ~= nil then return value end
  return fallback
end

--- 构造规范化 EUIListView 滚动列表（可选内嵌 content 容器与高度同步方法）。
---@param scope table
---@param ctx table
---@param opts table
---@return { list: any, content: any, width: number, height: number, set_content_height: fun(h: number): number }
function Widgets.scroll_list(scope, ctx, opts)
  local r, z, dir = opts.rect, opts.z_order or 1, opts.direction or 1
  local list = ctx.create_node(scope, "EUIListView", {
    Name = opts.name, Parent = opts.parent or ctx.root_node,
    Position = Tokens.vec2(r.x, r.y), Size = Tokens.vec2(r.w, r.h),
    Direction = dir, BackgroundImage = Tokens.ASSET.BLOCK, BackgroundOpacity = 0,
    Visible = opts.visible ~= false, TouchEnabled = true, SwallowTouchEnabled = false, LocalZOrder = z,
  })
  Primitives.safe_write(list, "Direction", dir)
  if opts.scroll_props ~= false then
    Primitives.safe_write(list, "ScrollDirection", dir)
    Primitives.safe_write(list, "ScrollEnabled", true)
    Primitives.safe_write(list, "ClippingEnabled", true)
  end
  Primitives.safe_write(list, "BackgroundImage", Tokens.ASSET.BLOCK)
  Primitives.safe_write(list, "BackgroundOpacity", 0)
  local content = nil
  if opts.content_name ~= nil then
    local ch = opts.content_h or r.h
    content = Primitives.container(scope, ctx, {
      name = opts.content_name, parent = list,
      rect = Layout.rect(r.w / 2, ch / 2, r.w, ch),
      z_order = 1, visible = true, touch = false, swallow = false,
    })
  end
  return {
    list = list, content = content, width = r.w, height = r.h,
    set_content_height = function(h)
      if content ~= nil then Layout.apply(content, Layout.rect(r.w / 2, h / 2, r.w, h)) end
      return h
    end,
  }
end

--- 构造页签栏（支持选中样式切换、可选底部指示条与右上角红点）。
---@param scope table
---@param ctx table
---@param opts table
---@return table
function Widgets.tab_bar(scope, ctx, opts)
  local active_var, inactive_var = opts.active_variant or "tab_active", opts.inactive_variant or "tab"
  local font_size, z = opts.font_size or Tokens.FONT_SIZE.CAPTION, opts.z_order or 2
  local buttons, by_index, indicators, dots, ids = {}, {}, {}, {}, {}
  for idx, item in ipairs(opts.items) do
    local id = item.id ~= nil and item.id or idx
    ids[idx] = id
    local rect = opts.rect_fn(idx, item)
    local is_active = opts.active_id ~= nil and id == opts.active_id
    local btn = Controls.button(scope, ctx, {
      name = item.name, parent = opts.parent, rect = rect,
      text = item.text or item.label or tostring(id), label_name = item.label_name,
      variant = is_active and active_var or inactive_var, font_size = font_size, z_order = z,
      on_click = item.on_click or function()
        if type(opts.on_select) == "function" then opts.on_select(id, idx, item) end
      end,
    })
    buttons[id], by_index[idx] = btn, btn
    if opts.indicator ~= nil then
      local ind = opts.indicator
      indicators[idx] = Primitives.image(scope, ctx, {
        name = ind.name_prefix .. tostring(idx), parent = opts.parent,
        rect = ind.rect_fn(idx, item, rect), image = Tokens.ASSET.BLOCK,
        color = ind.color or Tokens.COLOR.GOLD, visible = is_active, z_order = z,
      })
    end
    if opts.red_dot ~= nil and item.red_dot then
      local rd = opts.red_dot
      local sz, off = rd.size or 12, rd.offset or 4
      dots[id] = Primitives.image(scope, ctx, {
        name = rd.name_prefix .. tostring(id), parent = btn,
        rect = Layout.from_top_right(rect.w, rect.h, off, off, sz, sz),
        image = Tokens.ASSET.CIRCLE, color = Tokens.COLOR.DANGER, opacity = Tokens.OPACITY.SOLID,
        z_order = z + 1, visible = false, touch = false, swallow = false,
      })
    end
  end
  return {
    buttons = buttons, by_index = by_index, indicators = indicators, dots = dots,
    set_active = function(cur_id)
      for idx, id in ipairs(ids) do
        local active = id == cur_id
        Controls.set_button_style(by_index[idx], active and active_var or inactive_var)
        if indicators[idx] ~= nil then indicators[idx].Visible = active end
      end
    end,
    set_dots = function(dot_map)
      for id, dot in pairs(dots) do dot.Visible = type(dot_map) == "table" and dot_map[id] == true end
    end,
  }
end

--- 按声明表批量构造按钮行或网格，返回按键/下标索引的按钮表。
---@param scope table
---@param ctx table
---@param opts table
---@return table<any, any>
function Widgets.button_grid(scope, ctx, opts)
  local out, items = {}, opts.items
  local n = items ~= nil and #items or (opts.count or 0)
  for idx = 1, n do
    local item = items and items[idx] or nil
    local is_tbl = type(item) == "table"
    local key = opts.key_of and opts.key_of(item, idx) or idx
    local name = opts.name_of and opts.name_of(item, idx) or (is_tbl and (item.name or item[1]) or nil)
    local text = opts.text_of and opts.text_of(item, idx) or (is_tbl and (item.text or item.label or item[2]) or "")
    local variant = opts.variant_of and opts.variant_of(item, idx) or (is_tbl and item.variant) or opts.variant or "card"
    local click = (is_tbl and type(item.on_click) == "function") and item.on_click
      or (type(opts.on_click) == "function" and function() opts.on_click(item, idx) end or nil)
    out[key] = Controls.button(scope, ctx, {
      name = name, parent = opts.parent, rect = opts.rect_fn(idx, item), text = text,
      label_name = is_tbl and item.label_name or nil, variant = variant,
      font_size = (is_tbl and item.font_size) or opts.font_size or Tokens.FONT_SIZE.CAPTION,
      z_order = opts.z_order or 2,
      visible = pick(is_tbl and item.visible or nil, opts.visible),
      touch = pick(is_tbl and item.touch or nil, opts.touch),
      on_click = click,
    })
  end
  return out
end

--- 按紧凑声明表批量创建标签（共享 parent / parent_h / 默认样式），返回按键索引的表。
---@param scope table
---@param ctx table
---@param parent any
---@param parent_h number
---@param specs table[]
---@param defaults table|nil
---@return table<string, any>
function Widgets.labels(scope, ctx, parent, parent_h, specs, defaults)
  defaults = defaults or {}
  local out = {}
  for _, s in ipairs(specs) do
    local w, h = s.w or defaults.w, s.h or defaults.h
    local top = s.top or defaults.top or 0
    local rect = s.rect or (s.right ~= nil
      and Layout.from_top_right(s.parent_w or defaults.parent_w, parent_h, s.right, top, w, h)
      or Layout.from_top_left(parent_h, s.left or defaults.left or 0, top, w, h))
    out[s.key or s.name] = Primitives.label(scope, ctx, {
      name = s.name, parent = s.parent or parent, rect = rect,
      text = pick(s.text, defaults.text or ""),
      font_size = s.font_size or defaults.font_size or Tokens.FONT_SIZE.CAPTION,
      bold = pick(s.bold, defaults.bold),
      color = s.color or defaults.color or Tokens.COLOR.TEXT_DARK,
      outline = pick(s.outline, defaults.outline),
      outline_color = s.outline_color or defaults.outline_color,
      align_x = pick(s.align_x, defaults.align_x), align_y = pick(s.align_y, defaults.align_y),
      z_order = s.z_order or defaults.z_order or 2, visible = pick(s.visible, defaults.visible),
    })
  end
  return out
end

--- 构造「上一页 / 页码 / 下一页」+ 固定槽位按钮网格（供 GM 抽屉与弹窗分页复用）。
---@param scope table
---@param ctx table
---@param opts table
---@return { page_label: any, buttons: any[], sync: fun(page_text: string, entries: table, label_of: fun(entry: any): string) }
function Widgets.paged_grid(scope, ctx, opts)
  local fs, nav_var, slot_var = opts.font_size or Tokens.FONT_SIZE.MICRO, opts.nav_variant or "surface", opts.slot_variant or "card"
  local page_label = Primitives.label(scope, ctx, {
    name = opts.page_name, parent = opts.parent, rect = opts.page_rect,
    text = opts.page_text or "1/1", font_size = fs, bold = true,
    color = opts.page_color or Tokens.COLOR.TEXT_SOFT_WHITE, align_x = 1, align_y = 1, z_order = 2,
  })
  Controls.button(scope, ctx, {
    name = opts.prev_name, parent = opts.parent, rect = opts.prev_rect,
    text = opts.prev_text or "上一页", variant = nav_var, font_size = fs, z_order = 2, on_click = opts.on_prev,
  })
  Controls.button(scope, ctx, {
    name = opts.next_name, parent = opts.parent, rect = opts.next_rect,
    text = opts.next_text or "下一页", variant = nav_var, font_size = fs, z_order = 2, on_click = opts.on_next,
  })
  local slot_entries = {}
  local buttons = Widgets.button_grid(scope, ctx, {
    parent = opts.parent, count = opts.slot_count,
    name_of = function(_, idx) return opts.slot_name_prefix .. tostring(idx) end,
    rect_fn = opts.slot_rect_fn, variant = slot_var, font_size = fs,
    on_click = function(_, idx)
      local entry = slot_entries[idx]
      if entry ~= nil then opts.on_slot(entry, idx) end
    end,
  })
  return {
    page_label = page_label, buttons = buttons,
    sync = function(page_text, entries, label_of)
      page_label.Text = page_text
      for idx = 1, opts.slot_count do
        local entry, btn = entries[idx], buttons[idx]
        slot_entries[idx] = entry
        btn.Visible = entry ~= nil
        Controls.set_button_enabled(btn, entry ~= nil, slot_var)
        Controls.set_button_text(btn, entry ~= nil and label_of(entry) or "")
      end
    end,
  }
end

--- 批量绑定按钮触摸与点击信号（兼容引擎可选的 OnTouchCanceled 属性）。
---@param scope table
---@param ctx table
---@param node any
---@param handlers table { on_began?, on_moved?, on_ended?, on_canceled?, on_clicked? }
function Widgets.bind_touch(scope, ctx, node, handlers)
  if node == nil or type(handlers) ~= "table" then return end
  if type(handlers.on_began) == "function" and node.OnTouchBegan ~= nil then
    ctx.connect(scope, node.OnTouchBegan, handlers.on_began)
  end
  if type(handlers.on_moved) == "function" and node.OnTouchMoved ~= nil then
    ctx.connect(scope, node.OnTouchMoved, handlers.on_moved)
  end
  if type(handlers.on_ended) == "function" and node.OnTouchEnded ~= nil then
    ctx.connect(scope, node.OnTouchEnded, handlers.on_ended)
  end
  if type(handlers.on_canceled) == "function" then
    local ok, sig = pcall(function() return node.OnTouchCanceled end) -- 宿主引擎可能未暴露 OnTouchCanceled
    if ok and sig ~= nil then ctx.connect(scope, sig, handlers.on_canceled) end
  end
  if type(handlers.on_clicked) == "function" and node.OnClicked ~= nil then
    ctx.connect(scope, node.OnClicked, handlers.on_clicked)
  end
end

--- 构造通用 HUD 入口按钮 spec（统一查 services.hud_entry_rect + 打开弹窗）。
---@param opts table { name, entry_key, button_name, text, default_rect, modal_id, after_open? }
---@return table spec
function Widgets.hud_entry_spec(opts)
  return {
    name = opts.name,
    mount = function(scope, ctx)
      local services = ctx.services or {}
      local rect = type(services.hud_entry_rect) == "function" and services.hud_entry_rect(opts.entry_key) or nil
      local btn = Controls.button(scope, ctx, {
        name = opts.button_name, parent = ctx.root_node, rect = rect or opts.default_rect,
        text = opts.text, variant = "hud", font_size = Tokens.FONT_SIZE.BODY, z_order = Tokens.Z.HUD_CONTENT,
        on_click = function()
          if type(services.open_modal) == "function" then services.open_modal(opts.modal_id) end
          if type(opts.after_open) == "function" then opts.after_open(services) end
        end,
      })
      if rect then Layout.apply(btn, rect) end
    end,
  }
end

return Widgets
