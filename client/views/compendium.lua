local GameCfg = require("common.rules.game_cfg")
local Records = require("common.rules.records")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ViewUtil = require("client.views.view_util")

local CompendiumView = {}

local PANEL_W, PANEL_H, PAD = 1040, 680, Tokens.SPACE.PANEL_PAD
local ROW_H, ROW_GAP_X, ROW_GAP_Y = 52, 12, 12

local TIERS = { normal = "普通", rare = "极品", elite = "精英", boss = "首领" }
local TIER_ORDER = {
  { id = "normal", label = "普通" },
  { id = "rare", label = "极品" },
  { id = "elite", label = "精英" },
  { id = "boss", label = "首领" },
}
local RANK = { normal = 1, rare = 2, elite = 3, boss = 4 }

function CompendiumView.tier_tabs()
  return TIER_ORDER
end

local function zone_index_of(zone_id)
  for index, zone in ipairs(GameCfg.Zones) do
    if zone.Id == zone_id then return index end
  end
  return nil
end

function CompendiumView.compendium_spec()
  local rows = {}
  for id, fish in pairs(GameCfg.Fish) do
    rows[#rows + 1] = { id = id, fish = fish, zone = zone_index_of(fish.ZoneId) }
  end
  table.sort(rows, function(a, b)
    local zoneA, zoneB = a.zone or 99, b.zone or 99
    if zoneA ~= zoneB then return zoneA < zoneB end
    if RANK[a.fish.Tier] ~= RANK[b.fish.Tier] then return RANK[a.fish.Tier] < RANK[b.fish.Tier] end
    if a.fish.SourceId ~= b.fish.SourceId then return a.fish.SourceId < b.fish.SourceId end
    return a.id < b.id
  end)
  return rows
end

function CompendiumView.page_spec(page, tier)
  local all = CompendiumView.compendium_spec()
  local zone = GameCfg.Zones[page]
  local view = {
    zone = zone and zone.Name or "未知", zoneId = zone and zone.Id or nil,
    total = #all, entries = {},
  }
  for _, row in ipairs(all) do
    if row.zone == page and (tier == nil or row.fish.Tier == tier) then
      view.entries[#view.entries + 1] = {
        id = row.id, fish = row.fish, name = row.fish.Name,
        tier = TIERS[row.fish.Tier] or tostring(row.fish.Tier), zone = view.zone,
      }
    end
  end
  return view
end

---@class CompendiumPanelHandle: table<string, any>
---@type CompendiumPanelHandle
local CompendiumBehavior = {}

local function format_fish_detail(row, is_unlocked, snapshot, record)
  local personal = snapshot.weights and snapshot.weights[row.id] or nil
  local zone_idx = zone_index_of(row.fish.ZoneId)
  local zone = zone_idx and GameCfg.Zones[zone_idx] or nil
  local zone_label = zone and zone.Name or tostring(row.fish.ZoneId or "未知")
  local record_text = Records.describe(record)
  if type(record) == "table" and record.stale then record_text = record_text .. "（数据可能过期）" end
  return string.format(
    "%s｜品级：%s｜钓鱼区：%s\n\n个人最大钓取重量：%s\n\n%s",
    is_unlocked and row.fish.Name or "？？？",
    TIERS[row.fish.Tier] or tostring(row.fish.Tier),
    zone_label,
    type(personal) == "number" and string.format("%.2f 千克", personal) or "尚未钓取",
    record_text
  )
end

---@param self CompendiumPanelHandle
function CompendiumBehavior.refresh(self)
  local snapshot = type(self.snapshot) == "table" and self.snapshot or {}
  local collected = 0
  for _, unlocked in pairs(snapshot.unlocked or {}) do
    if unlocked == true then collected = collected + 1 end
  end
  self.summary.Text = string.format("已收集 %d/%d，累计钓取 %d", collected, #self.views, tonumber(snapshot.total) or 0)
  self.achievement.Text = snapshot.state ~= "ready" and "通关成就：数据暂不可用"
    or (GameCfg.Achievements.final.Name .. (snapshot.completed == true and "：已完成" or "：未完成"))

  local total_pages = math.max(1, #GameCfg.Zones)
  for index, btn in ipairs(self.page_buttons) do
    Controls.set_button_style(btn, index == self.page and "tab_active" or "tab")
  end
  for id, btn in pairs(self.tier_buttons) do
    Controls.set_button_style(btn, id == self.tier and "tab_active" or "tab")
  end
  if self.page_info then
    local zone = GameCfg.Zones[self.page]
    self.page_info.Text = string.format("第 %d/%d 区 · %s", self.page, total_pages, zone and zone.Name or "未知")
  end
  Controls.set_button_enabled(self.prev_btn, self.page > 1, "blue")
  Controls.set_button_enabled(self.next_btn, self.page < total_pages, "blue")

  ---@type number
  local visible_index = 0
  local list_h = self.scroll_h
  local row_w = self.row_w
  for _, row in ipairs(self.views) do
    local is_unlocked = snapshot.unlocked and snapshot.unlocked[row.id] == true
    local is_visible = (row.zone == self.page) and (row.fish.Tier == self.tier)
    row.node.Visible = is_visible
    if is_visible then
      visible_index = visible_index + 1
      Layout.apply(row.node, Layout.grid_cell(list_h, 0, 0, 2, visible_index, row_w, ROW_H, ROW_GAP_X, ROW_GAP_Y))
      Layout.apply(row.button, Layout.center_in(row_w, ROW_H, row_w, ROW_H))
    end
    Controls.set_button_text(row.button, is_unlocked and row.fish.Name or "？？？")
    if row.id == self.selected then
      Controls.set_button_style(row.button, "selected")
      self.detail.Text = format_fish_detail(row, is_unlocked, snapshot, self.record)
    else
      Controls.set_button_style(row.button, is_unlocked and "card" or "surface")
    end
  end
end

--- 选鱼：记下鱼 id、请求纪录并刷新。
---@param self CompendiumPanelHandle
---@param fish_id string
function CompendiumBehavior.select_fish(self, fish_id)
  self.selected, self.record = fish_id, nil
  if type(self.services.request_records) == "function" then self.services.request_records(fish_id) end
  self:refresh()
end

CompendiumBehavior.select_page = ViewUtil.refresh_setter("page")
CompendiumBehavior.select_tier = ViewUtil.refresh_setter("tier")

--- 建内容区节点：顶部页签/品级筛选 + 左侧可滚动列表（EUIListView） + 右侧详情栏 + 底部翻页条。
---@param self CompendiumPanelHandle
function CompendiumBehavior.create_content_nodes(self)
  local scope, ctx, parent = self.scope, self.ctx, self.parent
  local area_w, area_h = self.area_w, self.area_h
  local pad = self.pad
  local top_y = self.top_offset
  local content_w = area_w - pad * 2

  local zone_count = math.max(1, #GameCfg.Zones)
  local zone_gap = 8
  local zone_w = Layout.snap4(math.min(132, math.floor((content_w - zone_gap * (zone_count - 1)) / zone_count)), 88)
  for index, zone in ipairs(GameCfg.Zones) do
    self.page_buttons[index] = Controls.button(scope, ctx, {
      name = "BtnCompendiumPage_" .. tostring(index), parent = parent,
      rect = Layout.from_top_left(area_h, pad + (index - 1) * (zone_w + zone_gap), top_y, zone_w, 40),
      text = zone.Name, variant = "tab", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
      on_click = function() self:select_page(index) end,
    })
  end

  local tier_top = top_y + 48
  for index, item in ipairs(TIER_ORDER) do
    self.tier_buttons[item.id] = Controls.button(scope, ctx, {
      name = "BtnCompendiumTier_" .. item.id, parent = parent,
      rect = Layout.from_top_left(area_h, pad + (index - 1) * 116, tier_top, 104, 36),
      text = item.label, variant = "tab", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
      on_click = function() self:select_tier(item.id) end,
    })
  end

  local summary_top = tier_top + 44
  local half_w = Layout.snap4(math.floor((content_w - 16) / 2), 160)
  self.summary = Primitives.label(scope, ctx, {
    name = "LabelCompendiumSummary", parent = parent,
    rect = Layout.from_top_left(area_h, pad, summary_top, half_w, 32),
    text = "图鉴加载中", font_size = Tokens.FONT_SIZE.CAPTION, color = Tokens.COLOR.TEXT_DARK,
    align_x = 0, align_y = 1, z_order = 2,
  })
  self.achievement = Primitives.label(scope, ctx, {
    name = "LabelCompendiumAchievement", parent = parent,
    rect = Layout.from_top_left(area_h, pad + half_w + 16, summary_top, content_w - half_w - 16, 32),
    text = "通关成就：数据暂不可用", font_size = Tokens.FONT_SIZE.CAPTION, bold = true,
    color = Tokens.COLOR.TEXT_GOLD_DARK, align_x = 2, align_y = 1, z_order = 2,
  })

  local body_top = summary_top + 40
  local footer_h = 48
  local footer_top = area_h - self.bottom_pad - footer_h
  local scroll_h = Layout.snap4(math.max(120, footer_top - body_top - 12), 120)
  local list_w = Layout.snap4(math.min(560, math.floor((content_w - 20) * 0.58)), 280)
  local detail_w = Layout.snap4(content_w - list_w - 20, 200)
  local detail_h = Layout.snap4(area_h - body_top - self.bottom_pad, 160)
  local row_w = Layout.snap4(math.floor((list_w - ROW_GAP_X) / 2), 120)
  self.scroll_h = scroll_h
  self.row_w = row_w

  local scroll_rect = Layout.from_top_left(area_h, pad, body_top, list_w, scroll_h)
  local scroll_list = ctx.create_node(scope, "EUIListView", {
    Name = "CompendiumScrollList",
    Parent = parent,
    Position = Tokens.vec2(scroll_rect.x, scroll_rect.y),
    Size = Tokens.vec2(scroll_rect.w, scroll_rect.h),
    BackgroundImage = Tokens.ASSET.BLOCK,
    BackgroundOpacity = 0,
    Visible = true,
    TouchEnabled = true,
    SwallowTouchEnabled = false,
    LocalZOrder = 2,
  })
  Primitives.safe_write(scroll_list, "Direction", 1)
  Primitives.safe_write(scroll_list, "BackgroundImage", Tokens.ASSET.BLOCK)
  Primitives.safe_write(scroll_list, "BackgroundOpacity", 0)
  self.scroll_list = scroll_list

  for index, item in ipairs(CompendiumView.compendium_spec()) do
    local node = Primitives.container(scope, ctx, {
      name = "CompendiumRow_" .. tostring(index), parent = scroll_list,
      rect = Layout.from_top_left(scroll_h, 0, 0, row_w, ROW_H), visible = false, z_order = 2,
    })
    local button = Controls.button(scope, ctx, {
      name = "BtnCompendiumFish_" .. item.id, parent = node,
      rect = Layout.center_in(row_w, ROW_H, row_w, ROW_H),
      text = item.fish.Name, variant = "card", font_size = Tokens.FONT_SIZE.BODY, z_order = 1,
      on_click = function() self:select_fish(item.id) end,
    })
    self.views[#self.views + 1] = {
      id = item.id, fish = item.fish, zone = item.zone or 1, node = node, button = button,
    }
  end

  local nav_btn_w = 128
  local info_w = Layout.snap4(math.max(120, list_w - nav_btn_w * 2 - 24), 120)
  self.prev_btn = Controls.button(scope, ctx, {
    name = "BtnCompendiumPrevPage", parent = parent,
    rect = Layout.from_top_left(area_h, pad, footer_top, nav_btn_w, footer_h),
    text = "上一区", variant = "blue", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function() if self.page > 1 then self:select_page(self.page - 1) end end,
  })
  self.page_info = Primitives.label(scope, ctx, {
    name = "LabelCompendiumPageInfo", parent = parent,
    rect = Layout.from_top_left(area_h, pad + nav_btn_w + 12, footer_top, info_w, footer_h),
    text = "", font_size = Tokens.FONT_SIZE.CAPTION, bold = true, color = Tokens.COLOR.TEXT_MUTED,
    align_x = 1, align_y = 1, z_order = 2,
  })
  self.next_btn = Controls.button(scope, ctx, {
    name = "BtnCompendiumNextPage", parent = parent,
    rect = Layout.from_top_left(area_h, pad + list_w - nav_btn_w, footer_top, nav_btn_w, footer_h),
    text = "下一区", variant = "blue", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function() if self.page < #GameCfg.Zones then self:select_page(self.page + 1) end end,
  })

  local detail_card = Modal.surface(scope, ctx, parent, "CompendiumDetailCard",
    Layout.from_top_left(area_h, pad + list_w + 20, body_top, detail_w, detail_h), { z_order = 1 })
  self.detail = Primitives.label(scope, ctx, {
    name = "LabelCompendiumDetail", parent = detail_card,
    rect = Layout.from_top_left(detail_h, 20, 20, detail_w - 40, detail_h - 40),
    text = "选择一条鱼查看纪录", font_size = Tokens.FONT_SIZE.BODY, color = Tokens.COLOR.TEXT_DARK,
    align_x = 0, align_y = 0, z_order = 2,
  })
end

---@param self CompendiumPanelHandle
---@param es table EffectScope
function CompendiumBehavior.on_compendium_projection(self, es)
  self.snapshot = es:d(self.ctx.store.compendium)
  self:refresh()
end

---@param self CompendiumPanelHandle
---@param es table EffectScope
function CompendiumBehavior.on_records_projection(self, es)
  local value = es:d(self.ctx.store.records)
  if type(value) == "table" and value.fishId == self.selected then self.record = value end
  self:refresh()
end

--- 挂载图鉴内容区（供统一菜单内嵌与独立弹窗复用）。
---@param scope table
---@param ctx table
---@param parent any
---@param opts table|nil { width?, height?, pad?, top_offset?, bottom_pad? }
---@return CompendiumPanelHandle
function CompendiumView.mount_content(scope, ctx, parent, opts)
  opts = opts or {}
  ---@type CompendiumPanelHandle
  local self = ViewUtil.merge_methods({
    scope = scope, ctx = ctx, services = ctx.services or {},
    parent = parent,
    area_w = opts.width or PANEL_W,
    area_h = opts.height or PANEL_H,
    pad = opts.pad ~= nil and opts.pad or PAD,
    top_offset = opts.top_offset ~= nil and opts.top_offset or 8,
    bottom_pad = opts.bottom_pad ~= nil and opts.bottom_pad or 12,
    page = 1, tier = "normal", selected = "bass",
    views = {}, page_buttons = {}, tier_buttons = {},
  }, CompendiumBehavior)
  self:create_content_nodes()
  scope:effect("CompendiumProjection", function(es) self:on_compendium_projection(es) end)
  scope:effect("RecordsProjection", function(es) self:on_records_projection(es) end)
  self:refresh()
  return self
end

local function mount(scope, ctx)
  local panel = Modal.panel(scope, ctx, "ScreenCompendium", "图鉴与全服纪录", {
    width = PANEL_W, height = PANEL_H, close_name = "BtnCompendiumClose", modal_id = "compendium",
  })
  CompendiumView.mount_content(scope, ctx, panel, {
    width = PANEL_W, height = PANEL_H, pad = PAD, top_offset = 84, bottom_pad = PAD,
  })
end

function CompendiumView.entry_spec()
  return {
    name = "CompendiumEntry",
    mount = function(scope, ctx)
      local services = ctx.services or {}
      local rect = type(services.hud_entry_rect) == "function" and services.hud_entry_rect("CompendiumEntry") or nil
      local btn = Controls.button(scope, ctx, {
        name = "BtnCompendiumEntry", parent = ctx.root_node, rect = rect or Layout.rect(100, 100, 112, 48),
        text = "图鉴", variant = "hud", font_size = Tokens.FONT_SIZE.BODY, z_order = Tokens.Z.HUD_CONTENT,
        on_click = function()
          if type(services.open_modal) == "function" then services.open_modal("compendium") end
          if type(services.request_compendium) == "function" then services.request_compendium() end
        end,
      })
      if rect then Layout.apply(btn, rect) end
    end,
  }
end

function CompendiumView.modal_spec()
  return mount
end

return CompendiumView
