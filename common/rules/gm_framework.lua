-- 游戏内开发 GM 框架纯契约与注册表（L4 common.rules.gm_framework，零引擎 I/O）：
-- 统一定义属性锁状态模型、存档预设、物品动态分类目录与可扩展命令注册表，供服务端与客户端共用。

local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")

local GmFramework = {
  SPEED_MULT_MIN = 0.5,
  SPEED_MULT_MAX = 4.0,
  SPEED_MULT_OPTIONS = { 1, 1.5, 2, 3 },
  ITEM_COUNT_OPTIONS = { 1, 5, 10 },
  MAX_ITEM_COUNT = 99,
  LOCK_DEFS = {
    { key = "god_mode", label = "无敌模式", short_label = "无敌", kind = "bool" },
    { key = "lock_health", label = "锁定血量", short_label = "锁血", kind = "vital" },
    { key = "lock_hunger", label = "锁定饥饿", short_label = "锁饱", kind = "vital" },
    { key = "no_cooldown", label = "技能免冷却", short_label = "免CD", kind = "bool" },
    { key = "infinite_ammo", label = "无限弹药", short_label = "无限弹", kind = "bool" },
    { key = "speed_mult", label = "移速倍率", short_label = "移速", kind = "mult" },
  },
  ITEM_CATEGORIES = {
    { id = "rod", label = "鱼竿" }, { id = "melee", label = "近战" }, { id = "ranged", label = "远程" },
    { id = "bait", label = "鱼饵" }, { id = "food", label = "食物" }, { id = "special", label = "特殊" },
  },
  CLEAR_SCOPES = { all = "全部清空", itemBar = "物品栏", backpack = "背包", weapons = "武器库", bait = "鱼饵袋" },
  SAVE_SLOT_PRESETS = {
    { id = "default", label = "默认槽", slot = "" },
    { id = "qa1", label = "QA槽1", slot = "qa1" },
    { id = "qa2", label = "QA槽2", slot = "qa2" },
  },
}

local is_finite = Number.is_finite_number
local function is_int(value) return is_finite(value) and value == math.floor(value) end

local LOCK_KEY_SET = {}
for _, def in ipairs(GmFramework.LOCK_DEFS) do LOCK_KEY_SET[def.key] = def end
GmFramework.LOCK_KEY_SET = LOCK_KEY_SET

local VITAL_LOCKS = {
  lock_health = { cur = "health", max = "max_health", cfg = "MaxHealth", min = 1, err = "锁血目标须为正数" },
  lock_hunger = { cur = "hunger", max = "max_hunger", cfg = "MaxHunger", min = 0, err = "锁饥饿目标须为非负数" },
}

---@class GmLocks
---@field god_mode boolean
---@field lock_health number|false
---@field lock_hunger number|false
---@field no_cooldown boolean
---@field infinite_ammo boolean
---@field speed_mult number|false

---@return GmLocks
function GmFramework.default_locks()
  return {
    god_mode = false, lock_health = false, lock_hunger = false,
    no_cooldown = false, infinite_ammo = false, speed_mult = false,
  }
end

---@param raw any
---@return GmLocks
function GmFramework.normalize_locks(raw)
  local out = GmFramework.default_locks()
  if type(raw) ~= "table" then return out end
  out.god_mode = raw.god_mode == true
  out.no_cooldown = raw.no_cooldown == true
  out.infinite_ammo = raw.infinite_ammo == true
  if is_finite(raw.lock_health) and raw.lock_health >= 1 then out.lock_health = math.floor(raw.lock_health) end
  if is_finite(raw.lock_hunger) and raw.lock_hunger >= 0 then out.lock_hunger = math.floor(raw.lock_hunger) end
  if is_finite(raw.speed_mult) and raw.speed_mult >= GmFramework.SPEED_MULT_MIN
    and raw.speed_mult <= GmFramework.SPEED_MULT_MAX and math.abs(raw.speed_mult - 1) > 1e-6 then
    out.speed_mult = raw.speed_mult
  end
  return out
end

--- 校验并应用单个属性锁变更；支持 lock_health/lock_hunger 传 true 按当前生命/饥饿锁定。
---@param current GmLocks|nil
---@param key any
---@param value any
---@param ctx? { health?: number, max_health?: number, hunger?: number, max_hunger?: number }
---@return boolean, GmLocks?, string?
function GmFramework.set_lock(current, key, value, ctx)
  local def = type(key) == "string" and LOCK_KEY_SET[key] or nil
  if not def then return false, nil, "未知属性锁：" .. tostring(key) end
  local next_locks = GmFramework.normalize_locks(current)
  local vital_ctx = type(ctx) == "table" and ctx or {}
  ---@cast vital_ctx table<string, any>

  if def.kind == "bool" then
    if type(value) ~= "boolean" then return false, nil, def.label .. "须为布尔开关" end
    next_locks[key] = value
    return true, next_locks, nil
  end

  local vital = VITAL_LOCKS[key]
  if vital then
    if value == false or value == nil then
      next_locks[key] = false
      return true, next_locks, nil
    end
    local max_v = vital_ctx[vital.max]
    local cap = (type(max_v) == "number" and is_finite(max_v) and max_v >= 1) and math.floor(max_v) or GameCfg.Vitals[vital.cfg]
    local target = value == true and (is_finite(vital_ctx[vital.cur]) and vital_ctx[vital.cur] or cap) or value
    if not is_finite(target) or target < vital.min then return false, nil, vital.err end
    next_locks[key] = math.max(vital.min, math.min(cap, math.floor(target)))
    return true, next_locks, nil
  end

  if key == "speed_mult" then
    if value == false or value == nil then
      next_locks.speed_mult = false
      return true, next_locks, nil
    end
    if not is_finite(value) or value < GmFramework.SPEED_MULT_MIN or value > GmFramework.SPEED_MULT_MAX then
      return false, nil, string.format("移速倍率须在 %.1f—%.1f 之间", GmFramework.SPEED_MULT_MIN, GmFramework.SPEED_MULT_MAX)
    end
    if math.abs(value - 1) <= 1e-6 then
      next_locks.speed_mult = false
    else
      next_locks.speed_mult = value
    end
    return true, next_locks, nil
  end

  return false, nil, "不支持的属性锁类型"
end

--- 批量应用属性锁补丁（原子校验：任一键非法则整体拒绝）。
---@param current GmLocks|nil
---@param patch any
---@param ctx? { health?: number, max_health?: number, hunger?: number, max_hunger?: number }
---@return boolean, GmLocks?, string?
function GmFramework.patch_locks(current, patch, ctx)
  if type(patch) ~= "table" then return false, nil, "属性锁补丁须为表" end
  local next_locks, changed = GmFramework.normalize_locks(current), 0
  for key, value in pairs(patch) do
    local ok, updated, reason = GmFramework.set_lock(next_locks, key, value, ctx)
    if not ok or not updated then return false, nil, reason end
    next_locks, changed = updated, changed + 1
  end
  if changed == 0 then return false, nil, "属性锁补丁为空" end
  return true, next_locks, nil
end

---@param locks any
---@return integer
function GmFramework.active_lock_count(locks)
  if type(locks) ~= "table" then return 0 end
  local n = 0
  for _, def in ipairs(GmFramework.LOCK_DEFS) do
    local v = locks[def.key]
    if v ~= nil and v ~= false then n = n + 1 end
  end
  return n
end

local ITEM_TYPE_CATEGORY = { ["鱼竿"] = "rod", ["近战武器"] = "melee", ["远程武器"] = "ranged", ["鱼饵"] = "bait" }

---@param def table
---@return string
function GmFramework.classify_item(def)
  if type(def) ~= "table" then return "special" end
  local t = def.Type
  if ITEM_TYPE_CATEGORY[t] then return ITEM_TYPE_CATEGORY[t] end
  if def.Container == GameCfg.Items.ContainerId.Bait then return "bait" end
  if t == "食物" or t == "极品食物" or type(def.EatPercent) == "number" then return "food" end
  return "special"
end

---@param definitions? table<string, table>
---@return { by_category: table<string, table[]>, all: table[] }
function GmFramework.build_item_catalog(definitions)
  local defs = type(definitions) == "table" and definitions or GameCfg.Items.Definitions
  local by_category, all = {}, {}
  for _, cat in ipairs(GmFramework.ITEM_CATEGORIES) do by_category[cat.id] = {} end
  for id, def in pairs(defs or {}) do
    if type(def) == "table" then
      local cat = GmFramework.classify_item(def)
      local entry = {
        id = id, name = def.Name or id, category = cat, type_name = def.Type or "",
        container = def.Container, source_id = is_int(def.SourceId) and def.SourceId or math.maxinteger,
      }
      by_category[cat][#by_category[cat] + 1] = entry
      all[#all + 1] = entry
    end
  end
  local function cmp(a, b)
    if a.source_id ~= b.source_id then return a.source_id < b.source_id end
    return a.id < b.id
  end
  for _, list in pairs(by_category) do table.sort(list, cmp) end
  table.sort(all, cmp)
  return { by_category = by_category, all = all }
end

---@param list table
---@param page number
---@param page_size number
---@return table, number, number
function GmFramework.page_slice(list, page, page_size)
  local size = (is_int(page_size) and page_size >= 1) and page_size or 8
  local total = type(list) == "table" and #list or 0
  local total_pages = math.max(1, math.ceil(total / size))
  local safe_page = is_int(page) and math.max(1, math.min(total_pages, page)) or 1
  local first, out = (safe_page - 1) * size, {}
  for idx = 1, size do
    local item = list and list[first + idx]
    if item == nil then break end
    out[idx] = item
  end
  return out, safe_page, total_pages
end

local function preset_items(rows)
  local out = {}
  for i, row in ipairs(rows) do out[i] = { itemId = row[1], count = row[2] } end
  return out
end

local MAX_UPGRADE_LEVEL = #(GameCfg.Items.UpgradePrices or {})

GmFramework.SAVE_PRESETS = {
  {
    id = "starter", label = "开荒初始", coin = 0, upgrade_level = 0,
    zone = GameCfg.Ferry.HomeZone, clear_first = true, include_initial_grants = true, full_vitals = true, items = {},
  },
  {
    id = "rich", label = "富豪满容", coin = 50000, upgrade_level = MAX_UPGRADE_LEVEL,
    clear_first = false, full_vitals = true, items = {},
  },
  {
    id = "combat", label = "满配战斗", coin = 50000, upgrade_level = MAX_UPGRADE_LEVEL,
    clear_first = true, full_vitals = true,
    items = preset_items({
      { "item161", 1 }, { "item159", 1 }, { "item165", 1 }, { "item166", 1 },
      { "item144", 3 }, { "item171", 2 }, { "item167", 5 }, { "item168", 3 },
    }),
  },
  {
    id = "fishing", label = "全套渔具", coin = 10000, upgrade_level = MAX_UPGRADE_LEVEL,
    clear_first = true, full_vitals = true,
    items = preset_items({
      { "unscientificRod", 1 }, { "proRod", 1 }, { "worm", 30 }, { "sausage", 30 }, { "item115", 30 },
      { "item116", 30 }, { "item117", 30 }, { "item118", 30 }, { "item119", 30 }, { "duck", 2 },
    }),
  },
}

local PRESET_BY_ID = {}
for _, preset in ipairs(GmFramework.SAVE_PRESETS) do PRESET_BY_ID[preset.id] = preset end

---@param id any
---@return table|nil
function GmFramework.get_save_preset(id)
  return type(id) == "string" and PRESET_BY_ID[id] or nil
end

local COMMANDS = {}

---@param spec { action: string, domain?: string, label?: string }
---@return boolean, string?
function GmFramework.register_command(spec)
  if type(spec) ~= "table" or type(spec.action) ~= "string" or spec.action == "" then
    return false, "命令定义缺少有效 action"
  end
  COMMANDS[spec.action] = {
    action = spec.action,
    domain = type(spec.domain) == "string" and spec.domain or "custom",
    label = type(spec.label) == "string" and spec.label or spec.action,
  }
  return true, nil
end

local BUILTIN_COMMANDS_BY_DOMAIN = {
  save = {
    { action = "GetState", label = "读取完整状态" }, { action = "ApplyState", label = "应用状态补丁" },
    { action = "SaveState", label = "显式保存" }, { action = "ReadState", label = "显式读档" },
    { action = "SelectSaveSlot", label = "切换下局存档槽" }, { action = "ResetSave", label = "重置存档" },
    { action = "WipeSave", label = "删档重开" },
    { action = "ApplySavePreset", label = "套用存档预设" }, { action = "SetAutosavePaused", label = "切换自动存暂停" },
  },
  item = {
    { action = "Coin", label = "增减金币" }, { action = "Item", label = "生成物品" },
    { action = "ClearInventory", label = "清空物品容器" },
  },
  attr = {
    { action = "SetHealth", label = "设置生命值" }, { action = "SetHunger", label = "设置饥饿度" },
    { action = "AddAttack", label = "增加近战伤害" }, { action = "SetAttack", label = "设置近战伤害加成" },
    { action = "GetAttack", label = "查询近战伤害" }, { action = "SetAttrLock", label = "开关基本属性锁" },
    { action = "ResetAttrLocks", label = "重置所有属性锁" }, { action = "FullRestore", label = "满血满饱并清异常" },
    { action = "KillSelf", label = "触发倒地或死亡" },
  },
  world = { { action = "NextFish", label = "指定下一条鱼种" } },
}
for domain, list in pairs(BUILTIN_COMMANDS_BY_DOMAIN) do
  for _, row in ipairs(list) do
    GmFramework.register_command({ action = row.action, domain = domain, label = row.label })
  end
end

---@param action any
---@return table|nil
function GmFramework.get_command(action)
  return type(action) == "string" and COMMANDS[action] or nil
end

---@param domain? string
---@return table[]
function GmFramework.list_commands(domain)
  local out = {}
  for _, spec in pairs(COMMANDS) do
    if domain == nil or spec.domain == domain then out[#out + 1] = spec end
  end
  table.sort(out, function(a, b) return a.action < b.action end)
  return out
end

return GmFramework
