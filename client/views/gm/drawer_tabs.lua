-- 开发试玩 GM 抽屉四大分区 Tab 渲染器（归属 L2 client.views）：
-- 每个渲染器挂载在 Spoke 子 dock 的独立作用域内，切换 Tab 自动卸载旧页面节点与事件连接，零隐藏重叠。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")

local State = Spoke.State
local GmDrawerTabs = {}

local PANEL_H = 600
local PAD = 12
local CONTENT_W = 392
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
  { value = 1, name = "BtnGMSpeed_1", label = "1x" },
  { value = 1.5, name = "BtnGMSpeed_1_5", label = "1.5x" },
  { value = 2, name = "BtnGMSpeed_2", label = "2x" },
  { value = 3, name = "BtnGMSpeed_3", label = "3x" },
}

local function section_title(scope, ctx, parent, name, top, text)
  return Primitives.label(scope, ctx, {
    name = name, parent = parent, rect = Layout.from_top_left(PANEL_H, PAD, top, CONTENT_W, 24),
    text = text, font_size = FS_MICRO, bold = true,
    color = Tokens.COLOR.TEXT_GOLD, align_x = 0, align_y = 1, z_order = 2,
  })
end

local function make_btn(scope, ctx, parent, name, rect, text, variant, on_click)
  return Controls.button(scope, ctx, {
    name = name, parent = parent, rect = rect, text = text,
    variant = variant, font_size = FS_MICRO, z_order = 2, on_click = on_click,
  })
end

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

local function speed_is_selected(locks, mult)
  local cur = type(locks) == "table" and locks.speed_mult or false
  if cur == false or cur == nil then return mult == 1 end
  return type(cur) == "number" and math.abs(cur - mult) <= 1e-4
end

--- 属性 Tab：基本属性锁定 + 移速倍率 + 生存恢复 + 攻击力 + 货币。
---@param scope table
---@param ctx table
---@param host table
function GmDrawerTabs.mount_attr(scope, ctx, host)
  local panel = host.panel
  section_title(scope, ctx, panel, "LabelGMAttrLocksTitle", 144, "属性锁定")

  local lock_buttons = {}
  for idx, key in ipairs(ATTR_LOCK_KEYS) do
    local short_label = LOCK_LABEL_BY_KEY[key] or key
    lock_buttons[key] = make_btn(scope, ctx, panel, "BtnGMLock_" .. key,
      Layout.grid_cell(PANEL_H, PAD, 172, 2, idx, 192, 36, 8, 8),
      "○ " .. short_label, "card",
      function()
        local cur = host.gm_state:now()
        local active = lock_is_active(cur.locks, key)
        host.send_gm({ action = "SetAttrLock", key = key, value = not active })
      end)
  end

  section_title(scope, ctx, panel, "LabelGMSpeedTitle", 304, "移速倍率")
  local speed_buttons = {}
  for idx, opt in ipairs(SPEED_OPTIONS) do
    speed_buttons[idx] = make_btn(scope, ctx, panel, opt.name,
      Layout.grid_cell(PANEL_H, PAD, 332, 4, idx, 92, 36, 8, 8),
      opt.label, opt.value == 1 and "selected" or "card",
      function() host.send_gm({ action = "SetAttrLock", key = "speed_mult", value = opt.value }) end)
  end

  local survival_specs = {
    { "BtnGMFullRestore", "满血满饱", "card", function() host.send_gm({ action = "FullRestore" }) end },
    { "BtnGMKillSelf", "模拟倒地", "danger", function() host.send_gm({ action = "KillSelf" }) end },
    { "BtnGMResetLocks", "重置锁", "surface", function() host.send_gm({ action = "ResetAttrLocks" }) end },
  }
  for idx, spec in ipairs(survival_specs) do
    make_btn(scope, ctx, panel, spec[1], col3_rect(idx, 380, 36), spec[2], spec[3], spec[4])
  end

  section_title(scope, ctx, panel, "LabelGMAtkTitle", 424, "近战攻击与货币")
  local atk_specs = {
    { "BtnGMAtkAdd", "攻+25", function() host.send_gm({ action = "AddAttack" }) end },
    { "BtnGMAtkBig", "攻+100", function()
      local bonus = tonumber(host.gm_state:now().attack_bonus) or 0
      host.send_gm({ action = "SetAttack", value = bonus + 100 })
    end },
    { "BtnGMAtkReset", "攻归零", function() host.send_gm({ action = "SetAttack", value = 0 }) end },
  }
  for idx, spec in ipairs(atk_specs) do
    make_btn(scope, ctx, panel, spec[1], col3_rect(idx, 452, 36), spec[2], "surface", spec[3])
  end

  local coin_specs = {
    { "BtnGMQuickCoinSmall", "+100币", 100 },
    { "BtnGMQuickCoinLarge", "+6300币", 6300 },
    { "BtnGMQuickCoinSub", "-1000币", -1000 },
  }
  for idx, spec in ipairs(coin_specs) do
    make_btn(scope, ctx, panel, spec[1], col3_rect(idx, 496, 36), spec[2], "card",
      function() host.send_gm({ action = "Coin", amount = spec[3] }) end)
  end

  scope:effect("GMAttrStateSync", function(es)
    local st = es:d(host.gm_state)
    local locks = type(st) == "table" and st.locks or GmFramework.default_locks()
    for _, key in ipairs(ATTR_LOCK_KEYS) do
      local btn = lock_buttons[key]
      local active = lock_is_active(locks, key)
      local short_label = LOCK_LABEL_BY_KEY[key] or key
      Controls.set_button_style(btn, active and "selected" or "card")
      Controls.set_button_text(btn, (active and "✓ " or "○ ") .. short_label)
    end
    for idx, opt in ipairs(SPEED_OPTIONS) do
      Controls.set_button_style(speed_buttons[idx], speed_is_selected(locks, opt.value) and "selected" or "card")
    end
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

  local cat_buttons = {}
  for idx, cat in ipairs(GmFramework.ITEM_CATEGORIES) do
    local col = ((idx - 1) % 3) + 1
    local row = math.floor((idx - 1) / 3)
    cat_buttons[cat.id] = make_btn(scope, ctx, panel, "BtnGMItemCat_" .. cat.id,
      col3_rect(col, 144 + row * 44, 36),
      cat.label, idx == 1 and "tab_active" or "tab",
      function()
        cur_cat:set(cat.id)
        cur_page:set(1)
      end)
  end

  Primitives.label(scope, ctx, {
    name = "LabelGMItemQty", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 236, 64, 36),
    text = "数量", font_size = FS_MICRO, bold = true,
    color = Tokens.COLOR.TEXT_GOLD, align_x = 0, align_y = 1, z_order = 2,
  })
  local qty_buttons = {}
  for idx, qty in ipairs(GmFramework.ITEM_COUNT_OPTIONS) do
    qty_buttons[qty] = make_btn(scope, ctx, panel, "BtnGMItemQty_" .. tostring(qty),
      Layout.from_top_left(PANEL_H, 84 + (idx - 1) * 108, 236, 100, 36),
      "×" .. tostring(qty), idx == 1 and "selected" or "card",
      function() cur_qty:set(qty) end)
  end

  local page_label = Primitives.label(scope, ctx, {
    name = "LabelGMItemPage", parent = panel, rect = Layout.from_top_left(PANEL_H, 124, 280, 168, 36),
    text = "1/1", font_size = FS_MICRO, bold = true,
    color = Tokens.COLOR.TEXT_SOFT_WHITE, align_x = 1, align_y = 1, z_order = 2,
  })
  make_btn(scope, ctx, panel, "BtnGMItemPrev", Layout.from_top_left(PANEL_H, PAD, 280, 104, 36),
    "上一页", "surface", function() cur_page:set(math.max(1, cur_page:now() - 1)) end)
  make_btn(scope, ctx, panel, "BtnGMItemNext", Layout.from_top_left(PANEL_H, 300, 280, 104, 36),
    "下一页", "surface", function()
      local list = catalog.by_category[cur_cat:now()] or {}
      local _, _, total_pages = GmFramework.page_slice(list, cur_page:now(), 8)
      cur_page:set(math.min(total_pages, cur_page:now() + 1))
    end)

  local slot_entries = {}
  local slot_buttons = {}
  for idx = 1, 8 do
    slot_buttons[idx] = make_btn(scope, ctx, panel, "BtnGMItemSlot_" .. tostring(idx),
      Layout.grid_cell(PANEL_H, PAD, 324, 2, idx, 192, 40, 8, 8),
      "", "card",
      function()
        local entry = slot_entries[idx]
        if entry then host.send_gm({ action = "Item", itemId = entry.id, count = cur_qty:now() }) end
      end)
  end

  local clear_specs = {
    { "BtnGMClearBar", "清物品栏", "surface", "itemBar" },
    { "BtnGMClearBackpack", "清背包", "surface", "backpack" },
    { "BtnGMClearAll", "全清包", "danger", "all" },
  }
  for idx, spec in ipairs(clear_specs) do
    make_btn(scope, ctx, panel, spec[1], col3_rect(idx, 524, 36), spec[2], spec[3],
      function() host.send_gm({ action = "ClearInventory", scope = spec[4] }) end)
  end

  scope:effect("GMItemCatalogSync", function(es)
    local cat_id = es:d(cur_cat)
    local qty_val = es:d(cur_qty)
    local page_val = es:d(cur_page)
    for id, btn in pairs(cat_buttons) do
      Controls.set_button_style(btn, id == cat_id and "tab_active" or "tab")
    end
    for qty, btn in pairs(qty_buttons) do
      Controls.set_button_style(btn, qty == qty_val and "selected" or "card")
    end
    local list = catalog.by_category[cat_id] or {}
    local slice, safe_page, total_pages = GmFramework.page_slice(list, page_val, 8)
    page_label.Text = string.format("第 %d/%d 页", safe_page, total_pages)
    for idx = 1, 8 do
      local entry = slice[idx]
      slot_entries[idx] = entry
      local btn = slot_buttons[idx]
      btn.Visible = entry ~= nil
      Controls.set_button_enabled(btn, entry ~= nil, "card")
      Controls.set_button_text(btn, entry and entry.name or "")
    end
  end)
end

local function format_save_info(status)
  if type(status) ~= "table" then
    return "当前槽：默认  下局槽：默认\n自动存：开启  版本：-"
  end
  local cur_slot = status.currentSlot or status.slot or ""
  local next_slot = status.nextSlot or cur_slot
  local paused = status.autosavePaused == true
  local rev = status.revision ~= nil and tostring(status.revision) or "-"
  local cur_name = cur_slot ~= "" and tostring(cur_slot) or "默认"
  local next_name = next_slot ~= "" and tostring(next_slot) or "默认"
  return string.format("当前槽：%s  下局槽：%s\n自动存：%s  版本：%s",
    cur_name, next_name, paused and "已暂停" or "开启", rev)
end

--- 存档 Tab：状态总览 + 一键预设 + 读写重置 + 自动存切换 + 槽位捷径。
---@param scope table
---@param ctx table
---@param host table
function GmDrawerTabs.mount_save(scope, ctx, host)
  local panel = host.panel
  local info_label = Primitives.label(scope, ctx, {
    name = "LabelGMSaveInfo", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 144, CONTENT_W, 56),
    text = format_save_info(nil), font_size = FS_MICRO, bold = false,
    color = Tokens.COLOR.TEXT_SOFT_WHITE, align_x = 0, align_y = 1, z_order = 2,
  })

  section_title(scope, ctx, panel, "LabelGMPresetTitle", 208, "一键预设")
  for idx, preset in ipairs(GmFramework.SAVE_PRESETS) do
    make_btn(scope, ctx, panel, "BtnGMPreset_" .. preset.id,
      Layout.grid_cell(PANEL_H, PAD, 236, 2, idx, 192, 40, 8, 8),
      preset.label, "card",
      function() host.send_gm({ action = "ApplySavePreset", preset = preset.id }) end)
  end

  section_title(scope, ctx, panel, "LabelGMSaveOpsTitle", 336, "存档读写与重置")
  make_btn(scope, ctx, panel, "BtnGMDrawerSave", Layout.grid_cell(PANEL_H, PAD, 364, 2, 1, 192, 40, 8, 8),
    "显式保存", "surface", function() host.send_gm({ action = "SaveState" }) end)
  make_btn(scope, ctx, panel, "BtnGMDrawerRead", Layout.grid_cell(PANEL_H, PAD, 364, 2, 2, 192, 40, 8, 8),
    "显式读档", "surface", function() host.send_gm({ action = "ReadState" }) end)
  make_btn(scope, ctx, panel, "BtnGMDrawerResetSave", Layout.grid_cell(PANEL_H, PAD, 364, 2, 3, 192, 40, 8, 8),
    "重置存档", "danger", function() host.send_gm({ action = "ResetSave" }) end)
  local autosave_btn = make_btn(scope, ctx, panel, "BtnGMDrawerAutosave",
    Layout.grid_cell(PANEL_H, PAD, 364, 2, 4, 192, 40, 8, 8),
    "暂停自动存", "surface",
    function()
      local status = host.gm_state:now().status
      local paused = type(status) == "table" and status.autosavePaused == true
      host.send_gm({ action = "SetAutosavePaused", paused = not paused })
    end)

  section_title(scope, ctx, panel, "LabelGMSlotTitle", 464, "下局存档槽位")
  local slot_buttons = {}
  for idx, preset in ipairs(GmFramework.SAVE_SLOT_PRESETS) do
    slot_buttons[preset.id] = make_btn(scope, ctx, panel, "BtnGMSlot_" .. preset.id,
      col3_rect(idx, 492, 40),
      preset.label, "card",
      function() host.send_gm({ action = "SelectSaveSlot", slot = preset.slot }) end)
  end

  scope:effect("GMSaveStateSync", function(es)
    local st = es:d(host.gm_state)
    local status = type(st) == "table" and st.status or nil
    info_label.Text = format_save_info(status)
    local paused = type(status) == "table" and status.autosavePaused == true
    Controls.set_button_style(autosave_btn, paused and "selected" or "surface")
    Controls.set_button_text(autosave_btn, paused and "恢复自动存" or "暂停自动存")
    local next_slot = type(status) == "table" and (status.nextSlot or status.currentSlot or status.slot or "") or ""
    for _, preset in ipairs(GmFramework.SAVE_SLOT_PRESETS) do
      Controls.set_button_style(slot_buttons[preset.id], next_slot == preset.slot and "selected" or "card")
    end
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

  local page_label = Primitives.label(scope, ctx, {
    name = "LabelGMDrawerFishPage", parent = panel, rect = Layout.from_top_left(PANEL_H, 124, 144, 168, 36),
    text = "鱼类 1/1", font_size = FS_MICRO, bold = true,
    color = Tokens.COLOR.TEXT_SOFT_WHITE, align_x = 1, align_y = 1, z_order = 2,
  })
  make_btn(scope, ctx, panel, "BtnGMDrawerFishPrev", Layout.from_top_left(PANEL_H, PAD, 144, 104, 36),
    "上一页", "surface", function() cur_page:set(math.max(1, cur_page:now() - 1)) end)
  make_btn(scope, ctx, panel, "BtnGMDrawerFishNext", Layout.from_top_left(PANEL_H, 300, 144, 104, 36),
    "下一页", "surface", function()
      local _, _, total_pages = GmFramework.page_slice(fish_ids, cur_page:now(), 8)
      cur_page:set(math.min(total_pages, cur_page:now() + 1))
    end)

  local slot_ids = {}
  local fish_buttons = {}
  for idx = 1, 8 do
    fish_buttons[idx] = make_btn(scope, ctx, panel, "BtnGMDrawerFish_" .. tostring(idx),
      Layout.grid_cell(PANEL_H, PAD, 192, 2, idx, 192, 44, 8, 8),
      "", "card",
      function()
        local fid = slot_ids[idx]
        if fid then host.send_gm({ action = "NextFish", fishId = fid }) end
      end)
  end

  make_btn(scope, ctx, panel, "BtnGMOpenAdvanced", Layout.from_top_left(PANEL_H, PAD, 524, CONTENT_W, 44),
    "打开高级补丁弹窗", "blue",
    function()
      host.collapse()
      if type(ctx.services.open_modal) == "function" then ctx.services.open_modal("gm") end
    end)

  scope:effect("GMFishPageSync", function(es)
    local page_val = es:d(cur_page)
    local slice, safe_page, total_pages = GmFramework.page_slice(fish_ids, page_val, 8)
    page_label.Text = string.format("鱼类 %d/%d", safe_page, total_pages)
    for idx = 1, 8 do
      local fid = slice[idx]
      slot_ids[idx] = fid
      local btn = fish_buttons[idx]
      btn.Visible = fid ~= nil
      Controls.set_button_enabled(btn, fid ~= nil, "card")
      Controls.set_button_text(btn, fid and GameCfg.Fish[fid].Name or "")
    end
  end)
end

GmDrawerTabs.TAB_SPECS = {
  { id = "attr", name = "BtnGMTabAttr", label = "属性", mount = GmDrawerTabs.mount_attr },
  { id = "item", name = "BtnGMTabItem", label = "物品", mount = GmDrawerTabs.mount_item },
  { id = "save", name = "BtnGMTabSave", label = "存档", mount = GmDrawerTabs.mount_save },
  { id = "fish", name = "BtnGMTabFish", label = "钓鱼", mount = GmDrawerTabs.mount_fish },
}

return GmDrawerTabs
