-- 游戏内开发 GM 框架纯契约与注册表（L5 common.gm_framework，零引擎 I/O）：
-- 统一定义属性锁状态模型、存档预设、物品动态分类目录与可扩展命令注册表，供服务端权威执行与客户端试玩抽屉共用。

local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")

local GmFramework = {}

local is_finite = Number.is_finite_number

local function is_int(value)
  return is_finite(value) and value == math.floor(value)
end

-- ===== 属性锁契约（参考 Dota 2 Demo Hero 开关面板） =====

GmFramework.SPEED_MULT_MIN = 0.5
GmFramework.SPEED_MULT_MAX = 4.0
GmFramework.SPEED_MULT_OPTIONS = { 1, 1.5, 2, 3 }
GmFramework.ITEM_COUNT_OPTIONS = { 1, 5, 10 }
GmFramework.MAX_ITEM_COUNT = 99

GmFramework.LOCK_DEFS = {
  { key = "god_mode", label = "无敌模式", short_label = "无敌", kind = "bool" },
  { key = "lock_health", label = "锁定血量", short_label = "锁血", kind = "vital" },
  { key = "lock_hunger", label = "锁定饥饿", short_label = "锁饱", kind = "vital" },
  { key = "no_cooldown", label = "技能免冷却", short_label = "免CD", kind = "bool" },
  { key = "infinite_ammo", label = "无限弹药", short_label = "无限弹", kind = "bool" },
  { key = "speed_mult", label = "移速倍率", short_label = "移速", kind = "mult" },
}

local LOCK_KEY_SET = {}
for _, def in ipairs(GmFramework.LOCK_DEFS) do
  LOCK_KEY_SET[def.key] = def
end
GmFramework.LOCK_KEY_SET = LOCK_KEY_SET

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
    god_mode = false,
    lock_health = false,
    lock_hunger = false,
    no_cooldown = false,
    infinite_ammo = false,
    speed_mult = false,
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
  if is_finite(raw.lock_health) and raw.lock_health >= 1 then
    out.lock_health = math.floor(raw.lock_health)
  end
  if is_finite(raw.lock_hunger) and raw.lock_hunger >= 0 then
    out.lock_hunger = math.floor(raw.lock_hunger)
  end
  if is_finite(raw.speed_mult) and raw.speed_mult >= GmFramework.SPEED_MULT_MIN and raw.speed_mult <= GmFramework.SPEED_MULT_MAX then
    if math.abs(raw.speed_mult - 1) > 1e-6 then
      out.speed_mult = raw.speed_mult
    end
  end
  return out
end

--- 校验并应用单个属性锁变更；支持 lock_health/lock_hunger 传 true 按当前生命/饥饿锁定。
---@param current GmLocks|nil
---@param key any
---@param value any
---@param ctx? { health?: number, max_health?: number, hunger?: number, max_hunger?: number }
---@return boolean ok
---@return GmLocks|nil next_locks
---@return string|nil reason
function GmFramework.set_lock(current, key, value, ctx)
  local def = type(key) == "string" and LOCK_KEY_SET[key] or nil
  if not def then return false, nil, "未知属性锁：" .. tostring(key) end
  local next_locks = GmFramework.normalize_locks(current)
  ctx = type(ctx) == "table" and ctx or {}

  if def.kind == "bool" then
    if type(value) ~= "boolean" then return false, nil, def.label .. "须为布尔开关" end
    next_locks[key] = value
    return true, next_locks, nil
  end

  if key == "lock_health" then
    if value == false or value == nil then
      next_locks.lock_health = false
      return true, next_locks, nil
    end
    local max_h = ctx.max_health
    local cap = (type(max_h) == "number" and is_finite(max_h) and max_h >= 1) and math.floor(max_h) or GameCfg.Vitals.MaxHealth
    local target = value == true and (is_finite(ctx.health) and ctx.health or cap) or value
    if not is_finite(target) or target < 1 then return false, nil, "锁血目标须为正数" end
    next_locks.lock_health = math.max(1, math.min(cap, math.floor(target)))
    return true, next_locks, nil
  end

  if key == "lock_hunger" then
    if value == false or value == nil then
      next_locks.lock_hunger = false
      return true, next_locks, nil
    end
    local max_hg = ctx.max_hunger
    local cap = (type(max_hg) == "number" and is_finite(max_hg) and max_hg >= 1) and math.floor(max_hg) or GameCfg.Vitals.MaxHunger
    local target = value == true and (is_finite(ctx.hunger) and ctx.hunger or cap) or value
    if not is_finite(target) or target < 0 then return false, nil, "锁饥饿目标须为非负数" end
    next_locks.lock_hunger = math.max(0, math.min(cap, math.floor(target)))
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
---@return boolean ok
---@return GmLocks|nil next_locks
---@return string|nil reason
function GmFramework.patch_locks(current, patch, ctx)
  if type(patch) ~= "table" then return false, nil, "属性锁补丁须为表" end
  local next_locks = GmFramework.normalize_locks(current)
  local changed = 0
  for key, value in pairs(patch) do
    local ok, updated, reason = GmFramework.set_lock(next_locks, key, value, ctx)
    if not ok or not updated then return false, nil, reason end
    next_locks = updated
    changed = changed + 1
  end
  if changed == 0 then return false, nil, "属性锁补丁为空" end
  return true, next_locks, nil
end

--- 统计当前处于开启状态的属性锁个数（用于折叠按钮角标提示）。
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

-- ===== 物品生成分类目录（动态派生自 GameCfg.Items.Definitions） =====

GmFramework.ITEM_CATEGORIES = {
  { id = "rod", label = "鱼竿" },
  { id = "melee", label = "近战" },
  { id = "ranged", label = "远程" },
  { id = "bait", label = "鱼饵" },
  { id = "food", label = "食物" },
  { id = "special", label = "特殊" },
}

GmFramework.CLEAR_SCOPES = {
  all = "全部清空",
  itemBar = "物品栏",
  backpack = "背包",
  weapons = "武器库",
  bait = "鱼饵袋",
}

---@param def table
---@return string
function GmFramework.classify_item(def)
  if type(def) ~= "table" then return "special" end
  local t = def.Type
  if t == "鱼竿" then return "rod" end
  if t == "近战武器" then return "melee" end
  if t == "远程武器" then return "ranged" end
  if def.Container == GameCfg.Items.ContainerId.Bait or t == "鱼饵" then return "bait" end
  if t == "食物" or t == "极品食物" or type(def.EatPercent) == "number" then return "food" end
  return "special"
end

---@param definitions? table<string, table>
---@return { by_category: table<string, table[]>, all: table[] }
function GmFramework.build_item_catalog(definitions)
  local defs = type(definitions) == "table" and definitions or GameCfg.Items.Definitions
  local by_category, all = {}, {}
  for _, cat in ipairs(GmFramework.ITEM_CATEGORIES) do
    by_category[cat.id] = {}
  end
  for id, def in pairs(defs or {}) do
    if type(def) == "table" then
      local cat = GmFramework.classify_item(def)
      local entry = {
        id = id,
        name = def.Name or id,
        category = cat,
        type_name = def.Type or "",
        container = def.Container,
        source_id = is_int(def.SourceId) and def.SourceId or math.maxinteger,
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
---@return table items, number safe_page, number total_pages
function GmFramework.page_slice(list, page, page_size)
  local size = (is_int(page_size) and page_size >= 1) and page_size or 8
  local total = type(list) == "table" and #list or 0
  local total_pages = math.max(1, math.ceil(total / size))
  local safe_page = is_int(page) and math.max(1, math.min(total_pages, page)) or 1
  local first = (safe_page - 1) * size
  local out = {}
  for idx = 1, size do
    local item = list and list[first + idx]
    if item == nil then break end
    out[idx] = item
  end
  return out, safe_page, total_pages
end

-- ===== 存档管理预设与槽位捷径 =====

GmFramework.SAVE_SLOT_PRESETS = {
  { id = "default", label = "默认槽", slot = "" },
  { id = "qa1", label = "QA槽1", slot = "qa1" },
  { id = "qa2", label = "QA槽2", slot = "qa2" },
}

local MAX_UPGRADE_LEVEL = #(GameCfg.Items.UpgradePrices or {})

GmFramework.SAVE_PRESETS = {
  {
    id = "starter",
    label = "开荒初始",
    coin = 0,
    upgrade_level = 0,
    zone = GameCfg.Ferry.HomeZone,
    clear_first = true,
    include_initial_grants = true,
    full_vitals = true,
    items = {},
  },
  {
    id = "rich",
    label = "富豪满容",
    coin = 50000,
    upgrade_level = MAX_UPGRADE_LEVEL,
    clear_first = false,
    full_vitals = true,
    items = {},
  },
  {
    id = "combat",
    label = "满配战斗",
    coin = 50000,
    upgrade_level = MAX_UPGRADE_LEVEL,
    clear_first = true,
    full_vitals = true,
    items = {
      { itemId = "item161", count = 1 },
      { itemId = "item159", count = 1 },
      { itemId = "item165", count = 1 },
      { itemId = "item166", count = 1 },
      { itemId = "item144", count = 3 },
      { itemId = "item171", count = 2 },
      { itemId = "item167", count = 5 },
      { itemId = "item168", count = 3 },
    },
  },
  {
    id = "fishing",
    label = "全套渔具",
    coin = 10000,
    upgrade_level = MAX_UPGRADE_LEVEL,
    clear_first = true,
    full_vitals = true,
    items = {
      { itemId = "unscientificRod", count = 1 },
      { itemId = "proRod", count = 1 },
      { itemId = "worm", count = 30 },
      { itemId = "sausage", count = 30 },
      { itemId = "item115", count = 30 },
      { itemId = "item116", count = 30 },
      { itemId = "item117", count = 30 },
      { itemId = "item118", count = 30 },
      { itemId = "item119", count = 30 },
      { itemId = "duck", count = 2 },
    },
  },
}

local PRESET_BY_ID = {}
for _, preset in ipairs(GmFramework.SAVE_PRESETS) do
  PRESET_BY_ID[preset.id] = preset
end

---@param id any
---@return table|nil
function GmFramework.get_save_preset(id)
  return type(id) == "string" and PRESET_BY_ID[id] or nil
end

-- ===== 可扩展命令注册表 =====

local COMMANDS = {}

local BUILTIN_COMMANDS = {
  { action = "GetState", domain = "save", label = "读取完整状态" },
  { action = "ApplyState", domain = "save", label = "应用状态补丁" },
  { action = "SaveState", domain = "save", label = "显式保存" },
  { action = "ReadState", domain = "save", label = "显式读档" },
  { action = "SelectSaveSlot", domain = "save", label = "切换下局存档槽" },
  { action = "ResetSave", domain = "save", label = "重置存档" },
  { action = "ApplySavePreset", domain = "save", label = "套用存档预设" },
  { action = "SetAutosavePaused", domain = "save", label = "切换自动存暂停" },
  { action = "Coin", domain = "item", label = "增减金币" },
  { action = "Item", domain = "item", label = "生成物品" },
  { action = "ClearInventory", domain = "item", label = "清空物品容器" },
  { action = "SetHealth", domain = "attr", label = "设置生命值" },
  { action = "SetHunger", domain = "attr", label = "设置饥饿度" },
  { action = "AddAttack", domain = "attr", label = "增加近战伤害" },
  { action = "SetAttack", domain = "attr", label = "设置近战伤害加成" },
  { action = "GetAttack", domain = "attr", label = "查询近战伤害" },
  { action = "SetAttrLock", domain = "attr", label = "开关基本属性锁" },
  { action = "ResetAttrLocks", domain = "attr", label = "重置所有属性锁" },
  { action = "FullRestore", domain = "attr", label = "满血满饱并清异常" },
  { action = "KillSelf", domain = "attr", label = "触发倒地或死亡" },
  { action = "NextFish", domain = "world", label = "指定下一条鱼种" },
}

--- 注册或覆写一条 GM 命令元信息（供框架扩展模块挂载自定义调试命令）。
---@param spec { action: string, domain?: string, label?: string }
---@return boolean ok, string|nil reason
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

for _, spec in ipairs(BUILTIN_COMMANDS) do
  GmFramework.register_command(spec)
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
    if domain == nil or spec.domain == domain then
      out[#out + 1] = spec
    end
  end
  table.sort(out, function(a, b) return a.action < b.action end)
  return out
end

return GmFramework
