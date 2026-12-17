-- 开发试玩 GM 抽屉四大分区 Tab 渲染器（归属 L2 client.views）：
-- 每个渲染器挂载在 Spoke 子 dock 的独立作用域内，切换 Tab 自动卸载旧页面节点与事件连接，零隐藏重叠。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Widgets = require("client.ui.widgets")

local State = Spoke.State
local GmDrawerTabs = {}

local PANEL_H, PAD, CONTENT_W = 600, 12, 392
local COL3_W = { 128, 124, 124 }
local COL3_X = { 12, 148, 280 }
local FS_MICRO = Tokens.FONT_SIZE.MICRO

local function col3_rect(col, top, h)
  return Layout.from_top_left(PANEL_H, COL3_X[col] or PAD, top, COL3_W[col] or 124, h)
end

local ATTR_LOCK_KEYS = { "god_mode", "lock_health", "lock_hunger", "no_cooldown", "infinite_ammo" }
local LOCK_LABEL_BY_KEY = {}
for _, def in ipairs(GmFramework.LOCK_DEFS) do
  LOCK_LABEL_BY_KEY[def.key] = def.short_label or def.label
end

local SPEED_OPTIONS = {
  { id = 1, name = "BtnGMSpeed_1", label = "1x" },
  { id = 1.5, name = "BtnGMSpeed_1_5", label = "1.5x" },
  { id = 2, name = "BtnGMSpeed_2", label = "2x" },
  { id = 3, name = "BtnGMSpeed_3", label = "3x" },
}

local ATTR_BUTTON_ROWS = {
  {
    top = 380,
    items = {
      { "BtnGMFullRestore", "满血满饱", "card", { action = "FullRestore" } },
      { "BtnGMKillSelf", "模拟倒地", "danger", { action = "KillSelf" } },
      { "BtnGMResetLocks", "重置锁", "surface", { action = "ResetAttrLocks" } },
    },
  },
  {
    top = 452,
    items = {
      { "BtnGMAtkAdd", "攻+25", "surface", { action = "AddAttack" } },
      { "BtnGMAtkBig", "攻+100", "surface", function(h)
        h.send_gm({ action = "SetAttack", value = (tonumber(h.gm_state:now().attack_bonus) or 0) + 100 })
      end },
      { "BtnGMAtkReset", "攻归零", "surface", { action = "SetAttack", value = 0 } },
    },
  },
  {
    top = 496,
    items = {
      { "BtnGMQuickCoinSmall", "+100币", "card", { action = "Coin", amount = 100 } },
      { "BtnGMQuickCoinLarge", "+6300币", "card", { action = "Coin", amount = 6300 } },
      { "BtnGMQuickCoinSub", "-1000币", "card", { action = "Coin", amount = -1000 } },
    },
  },
}

local CLEAR_SPECS = {
  { "BtnGMClearBar", "清物品栏", "surface", "itemBar" },
  { "BtnGMClearBackpack", "清背包", "surface", "backpack" },
  { "BtnGMClearAll", "全清包", "danger", "all" },
}

local function ordered_fish_ids()
  local ids, others = { "eel", "alligatorGar" }, {}
  for fish_id in pairs(GameCfg.Fish) do
    if fish_id ~= "eel" and fish_id ~= "alligatorGar" then others[#others + 1] = fish_id end
  end
  table.sort(others)
  for _, fish_id in ipairs(others) do ids[#ids + 1] = fish_id end
  return ids
end

local function lock_is_active(locks, key)
  local v = type(locks) == "table" and locks[key] or false
  return v ~= nil and v ~= false
end

local function active_speed_id(locks)
  local cur = type(locks) == "table" and locks.speed_mult or false
  if type(cur) ~= "number" then return 1 end
  for _, opt in ipairs(SPEED_OPTIONS) do
    if math.abs(cur - opt.id) <= 1e-4 then return opt.id end
  end
  return nil
end

local function section_titles(scope, ctx, panel, specs)
  return Widgets.labels(scope, ctx, panel, PANEL_H, specs, {
    left = PAD, w = CONTENT_W, h = 24, font_size = FS_MICRO, bold = true,
    color = Tokens.COLOR.TEXT_GOLD, align_x = 0, align_y = 1, z_order = 2,
  })
end

--- 属性 Tab：基本属性锁定 + 移速倍率 + 生存恢复 + 攻击力 + 货币。
---@param scope table
---@param ctx table
---@param host table
function GmDrawerTabs.mount_attr(scope, ctx, host)
  local panel = host.panel
  section_titles(scope, ctx, panel, {
    { name = "LabelGMAttrLocksTitle", top = 144, text = "属性锁定" },
    { name = "LabelGMSpeedTitle", top = 304, text = "移速倍率" },
    { name = "LabelGMAtkTitle", top = 424, text = "近战攻击与货币" },
  })

  local lock_buttons = Widgets.button_grid(scope, ctx, {
    parent = panel, items = ATTR_LOCK_KEYS, variant = "card", font_size = FS_MICRO,
    key_of = function(key) return key end,
    name_of = function(key) return "BtnGMLock_" .. key end,
    text_of = function(key) return "○ " .. (LOCK_LABEL_BY_KEY[key] or key) end,
    rect_fn = function(i) return Layout.grid_cell(PANEL_H, PAD, 172, 2, i, 192, 36, 8, 8) end,
    on_click = function(key)
      local active = lock_is_active(host.gm_state:now().locks, key)
      host.send_gm({ action = "SetAttrLock", key = key, value = not active })
    end,
  })

  local speed_tabs = Widgets.tab_bar(scope, ctx, {
    parent = panel, items = SPEED_OPTIONS, active_id = 1,
    active_variant = "selected", inactive_variant = "card", font_size = FS_MICRO,
    rect_fn = function(i) return Layout.grid_cell(PANEL_H, PAD, 332, 4, i, 92, 36, 8, 8) end,
    on_select = function(val) host.send_gm({ action = "SetAttrLock", key = "speed_mult", value = val }) end,
  })

  for _, row in ipairs(ATTR_BUTTON_ROWS) do
    Widgets.button_grid(scope, ctx, {
      parent = panel, items = row.items, font_size = FS_MICRO,
      variant_of = function(it) return it[3] end,
      rect_fn = function(i) return col3_rect(i, row.top, 36) end,
      on_click = function(it)
        if type(it[4]) == "function" then it[4](host) else host.send_gm(it[4]) end
      end,
    })
  end

  scope:effect("GMAttrStateSync", function(es)
    local st = es:d(host.gm_state)
    local locks = type(st) == "table" and st.locks or GmFramework.default_locks()
    for _, key in ipairs(ATTR_LOCK_KEYS) do
      local active = lock_is_active(locks, key)
      Controls.set_button_style(lock_buttons[key], active and "selected" or "card")
      Controls.set_button_text(lock_buttons[key], (active and "✓ " or "○ ") .. (LOCK_LABEL_BY_KEY[key] or key))
    end
    speed_tabs.set_active(active_speed_id(locks))
  end)
end

--- 物品 Tab：动态分类目录 + 数量单选 + 翻页生成 + 清包。
---@param scope table
---@param ctx table
---@param host table
function GmDrawerTabs.mount_item(scope, ctx, host)
  local panel = host.panel
  local catalog = GmFramework.build_item_catalog()
  local cur_cat = State.new("GMDrawerItem.category", GmFramework.ITEM_CATEGORIES[1].id)
  local cur_qty = State.new("GMDrawerItem.qty", GmFramework.ITEM_COUNT_OPTIONS[1])
  local cur_page = State.new("GMDrawerItem.page", 1)

  local cat_items = {}
  for idx, cat in ipairs(GmFramework.ITEM_CATEGORIES) do
    cat_items[idx] = { id = cat.id, name = "BtnGMItemCat_" .. cat.id, label = cat.label }
  end
  local cat_tabs = Widgets.tab_bar(scope, ctx, {
    parent = panel, items = cat_items, active_id = GmFramework.ITEM_CATEGORIES[1].id, font_size = FS_MICRO,
    rect_fn = function(i) return col3_rect(((i - 1) % 3) + 1, 144 + math.floor((i - 1) / 3) * 44, 36) end,
    on_select = function(id) cur_cat:set(id); cur_page:set(1) end,
  })

  section_titles(scope, ctx, panel, { { name = "LabelGMItemQty", top = 236, w = 64, h = 36, text = "数量" } })
  local qty_items = {}
  for idx, qty in ipairs(GmFramework.ITEM_COUNT_OPTIONS) do
    qty_items[idx] = { id = qty, name = "BtnGMItemQty_" .. tostring(qty), text = "×" .. tostring(qty) }
  end
  local qty_tabs = Widgets.tab_bar(scope, ctx, {
    parent = panel, items = qty_items, active_id = GmFramework.ITEM_COUNT_OPTIONS[1],
    active_variant = "selected", inactive_variant = "card", font_size = FS_MICRO,
    rect_fn = function(i) return Layout.from_top_left(PANEL_H, 84 + (i - 1) * 108, 236, 100, 36) end,
    on_select = function(qty) cur_qty:set(qty) end,
  })

  local pager = Widgets.paged_grid(scope, ctx, {
    parent = panel, font_size = FS_MICRO, slot_count = 8,
    prev_name = "BtnGMItemPrev", next_name = "BtnGMItemNext", page_name = "LabelGMItemPage",
    prev_rect = Layout.from_top_left(PANEL_H, PAD, 280, 104, 36),
    page_rect = Layout.from_top_left(PANEL_H, 124, 280, 168, 36),
    next_rect = Layout.from_top_left(PANEL_H, 300, 280, 104, 36),
    slot_name_prefix = "BtnGMItemSlot_",
    slot_rect_fn = function(i) return Layout.grid_cell(PANEL_H, PAD, 324, 2, i, 192, 40, 8, 8) end,
    on_prev = function() cur_page:set(math.max(1, cur_page:now() - 1)) end,
    on_next = function()
      local _, _, total = GmFramework.page_slice(catalog.by_category[cur_cat:now()] or {}, cur_page:now(), 8)
      cur_page:set(math.min(total, cur_page:now() + 1))
    end,
    on_slot = function(entry) host.send_gm({ action = "Item", itemId = entry.id, count = cur_qty:now() }) end,
  })

  Widgets.button_grid(scope, ctx, {
    parent = panel, items = CLEAR_SPECS, font_size = FS_MICRO,
    variant_of = function(it) return it[3] end,
    rect_fn = function(i) return col3_rect(i, 524, 36) end,
    on_click = function(it) host.send_gm({ action = "ClearInventory", scope = it[4] }) end,
  })

  scope:effect("GMItemCatalogSync", function(es)
    local cat_id, qty_val, page_val = es:d(cur_cat), es:d(cur_qty), es:d(cur_page)
    cat_tabs.set_active(cat_id)
    qty_tabs.set_active(qty_val)
    local slice, safe_page, total_pages = GmFramework.page_slice(catalog.by_category[cat_id] or {}, page_val, 8)
    pager.sync(string.format("第 %d/%d 页", safe_page, total_pages), slice, function(e) return e.name end)
  end)
end

local function format_save_info(status)
  if type(status) ~= "table" then return "当前槽：默认  下局槽：默认\n自动存：开启  版本：-" end
  local cur_slot = status.currentSlot or status.slot or ""
  local next_slot = status.nextSlot or cur_slot
  return string.format("当前槽：%s  下局槽：%s\n自动存：%s  版本：%s",
    cur_slot ~= "" and tostring(cur_slot) or "默认",
    next_slot ~= "" and tostring(next_slot) or "默认",
    status.autosavePaused == true and "已暂停" or "开启",
    status.revision ~= nil and tostring(status.revision) or "-")
end

--- 存档 Tab：状态总览 + 一键预设 + 读写重置 + 自动存切换 + 槽位捷径。
---@param scope table
---@param ctx table
---@param host table
function GmDrawerTabs.mount_save(scope, ctx, host)
  local panel = host.panel
  local info_label = Primitives.label(scope, ctx, {
    name = "LabelGMSaveInfo", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 144, CONTENT_W, 52),
    text = format_save_info(nil), font_size = FS_MICRO, bold = false,
    color = Tokens.COLOR.TEXT_SOFT_WHITE, align_x = 0, align_y = 1, z_order = 2,
  })

  section_titles(scope, ctx, panel, {
    { name = "LabelGMPresetTitle", top = 200, text = "一键预设" },
    { name = "LabelGMSaveOpsTitle", top = 316, text = "存档读写与重置" },
    { name = "LabelGMSlotTitle", top = 484, text = "下局存档槽位" },
  })

  Widgets.button_grid(scope, ctx, {
    parent = panel, items = GmFramework.SAVE_PRESETS, variant = "card", font_size = FS_MICRO,
    name_of = function(p) return "BtnGMPreset_" .. p.id end,
    rect_fn = function(i) return Layout.grid_cell(PANEL_H, PAD, 228, 2, i, 192, 36, 8, 8) end,
    on_click = function(p) host.send_gm({ action = "ApplySavePreset", preset = p.id }) end,
  })

  local op_buttons = Widgets.button_grid(scope, ctx, {
    parent = panel, font_size = FS_MICRO,
    items = {
      { key = "save", name = "BtnGMDrawerSave", text = "显式保存", variant = "surface", on_click = function() host.send_gm({ action = "SaveState" }) end },
      { key = "read", name = "BtnGMDrawerRead", text = "显式读档", variant = "surface", on_click = function() host.send_gm({ action = "ReadState" }) end },
      { key = "reset", name = "BtnGMDrawerResetSave", text = "重置存档", variant = "surface", on_click = function() host.send_gm({ action = "ResetSave" }) end },
      { key = "autosave", name = "BtnGMDrawerAutosave", text = "暂停自动存", variant = "surface", on_click = function()
        local status = host.gm_state:now().status
        host.send_gm({ action = "SetAutosavePaused", paused = not (type(status) == "table" and status.autosavePaused == true) })
      end },
    },
    key_of = function(it) return it.key end,
    rect_fn = function(i) return Layout.grid_cell(PANEL_H, PAD, 344, 2, i, 192, 36, 8, 8) end,
  })

  Controls.button(scope, ctx, {
    name = "BtnGMDrawerWipeSave", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 432, CONTENT_W, 40),
    text = "删档重开", variant = "danger", font_size = FS_MICRO, z_order = 2,
    on_click = function() host.send_gm({ action = "WipeSave" }) end,
  })

  local slot_items = {}
  for idx, preset in ipairs(GmFramework.SAVE_SLOT_PRESETS) do
    slot_items[idx] = { id = preset.slot, name = "BtnGMSlot_" .. preset.id, label = preset.label }
  end
  local slot_tabs = Widgets.tab_bar(scope, ctx, {
    parent = panel, items = slot_items, active_variant = "selected", inactive_variant = "card", font_size = FS_MICRO,
    rect_fn = function(i) return col3_rect(i, 512, 36) end,
    on_select = function(slot) host.send_gm({ action = "SelectSaveSlot", slot = slot }) end,
  })

  scope:effect("GMSaveStateSync", function(es)
    local st = es:d(host.gm_state)
    local status = type(st) == "table" and st.status or nil
    info_label.Text = format_save_info(status)
    local paused = type(status) == "table" and status.autosavePaused == true
    Controls.set_button_style(op_buttons.autosave, paused and "selected" or "surface")
    Controls.set_button_text(op_buttons.autosave, paused and "恢复自动存" or "暂停自动存")
    slot_tabs.set_active(type(status) == "table" and (status.nextSlot or status.currentSlot or status.slot or "") or "")
  end)
end

--- 钓鱼 Tab：鱼种翻页指定 + 高级补丁弹窗入口。
---@param scope table
---@param ctx table
---@param host table
function GmDrawerTabs.mount_fish(scope, ctx, host)
  local panel = host.panel
  local fish_ids = ordered_fish_ids()
  local cur_page = State.new("GMDrawerFish.page", 1)

  local pager = Widgets.paged_grid(scope, ctx, {
    parent = panel, font_size = FS_MICRO, slot_count = 8,
    prev_name = "BtnGMDrawerFishPrev", next_name = "BtnGMDrawerFishNext",
    page_name = "LabelGMDrawerFishPage", page_text = "鱼类 1/1",
    prev_rect = Layout.from_top_left(PANEL_H, PAD, 144, 104, 36),
    page_rect = Layout.from_top_left(PANEL_H, 124, 144, 168, 36),
    next_rect = Layout.from_top_left(PANEL_H, 300, 144, 104, 36),
    slot_name_prefix = "BtnGMDrawerFish_",
    slot_rect_fn = function(i) return Layout.grid_cell(PANEL_H, PAD, 192, 2, i, 192, 44, 8, 8) end,
    on_prev = function() cur_page:set(math.max(1, cur_page:now() - 1)) end,
    on_next = function()
      local _, _, total = GmFramework.page_slice(fish_ids, cur_page:now(), 8)
      cur_page:set(math.min(total, cur_page:now() + 1))
    end,
    on_slot = function(fid) host.send_gm({ action = "NextFish", fishId = fid }) end,
  })

  Controls.button(scope, ctx, {
    name = "BtnGMOpenAdvanced", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 524, CONTENT_W, 44),
    text = "打开高级补丁弹窗", variant = "blue", font_size = FS_MICRO, z_order = 2,
    on_click = function()
      host.collapse()
      if type(ctx.services.open_modal) == "function" then ctx.services.open_modal("gm") end
    end,
  })

  scope:effect("GMFishPageSync", function(es)
    local slice, safe_page, total_pages = GmFramework.page_slice(fish_ids, es:d(cur_page), 8)
    pager.sync(string.format("鱼类 %d/%d", safe_page, total_pages), slice, function(fid) return GameCfg.Fish[fid].Name end)
  end)
end

GmDrawerTabs.TAB_SPECS = {
  { id = "attr", name = "BtnGMTabAttr", label = "属性", mount = GmDrawerTabs.mount_attr },
  { id = "item", name = "BtnGMTabItem", label = "物品", mount = GmDrawerTabs.mount_item },
  { id = "save", name = "BtnGMTabSave", label = "存档", mount = GmDrawerTabs.mount_save },
  { id = "fish", name = "BtnGMTabFish", label = "钓鱼", mount = GmDrawerTabs.mount_fish },
}

return GmDrawerTabs
