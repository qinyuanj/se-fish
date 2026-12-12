-- 玩家快照与存档镜像的纯数据投影；State 收集、引擎写入与离场时序归 Player。
local DeepCopy = require("common.rules.deep_copy")
local GameCfg = require("common.rules.game_cfg")

local PlayerProjection = {}

--- 归一化手持物（kind / id / slot）：存档镜像（Player）与运行时快照共用同一形状。
---@param raw any
---@return table
function PlayerProjection.normalize_held(raw)
  if type(raw) ~= "table" then
    return { kind = nil, id = nil, slot = nil }
  end
  return {
    kind = raw.kind,
    id = raw.id,
    slot = raw.slot,
  }
end
local normalize_held = PlayerProjection.normalize_held

local function copy_slots(items, capacity)
  local slots = {}
  if type(items) ~= "table" then
    return slots
  end
  for index = 1, capacity do
    local entry = items[index]
    if type(entry) == "table" and type(entry.itemId) == "string" then
      local count = entry.count == nil and 1 or entry.count
      if type(count) == "number" and count > 0 then
        slots[index] = {
          itemId = entry.itemId,
          count = count,
          containerId = entry.containerId,
          mult = entry.mult,
          cooked = entry.cooked,
        }
      end
    end
  end
  return slots
end

-- 单个格位对某 id 的计数：不是表、id 不符或数量非正都记 0，不参与累加。
local function entry_count(entry, item_id)
  if type(entry) ~= "table" then
    return 0
  end
  if entry.itemId ~= item_id then
    return 0
  end
  local count = entry.count or 0
  if count <= 0 then
    return 0
  end
  return count
end

-- 容器里某 id 的总数：同一 id 可分散在多格，非表容器当作空。
local function count_item_in_bar(container, item_id)
  local total = 0
  for _, entry in pairs(type(container) == "table" and container or {}) do
    total = total + entry_count(entry, item_id)
  end
  return total
end

-- 首领饵不占饵料表：数量合并道具栏与背包现有库存回填（ADR-0050 支持直接挂背包内首领饵）。
local function boss_bait_counts(item_bar, backpack, boss_bait)
  local totals = {}
  if type(boss_bait) ~= "table" then
    return totals
  end
  local bosses = {}
  for item_id in pairs(boss_bait) do
    bosses[#bosses + 1] = item_id
  end
  table.sort(bosses)
  for _, item_id in ipairs(bosses) do
    local total = count_item_in_bar(item_bar, item_id) + count_item_in_bar(backpack, item_id)
    if total >= 1 then
      totals[item_id] = total
    end
  end
  return totals
end

-- 饵料表浅拷贝：非表当作空表，避免下游拿到宿主表原地改。
local function copy_bait(bait)
  local bait_out = {}
  for item_id, count in pairs(type(bait) == "table" and bait or {}) do
    bait_out[item_id] = count
  end
  return bait_out
end

function PlayerProjection.build_item_bar_snapshot(values)
  local bait_out = copy_bait(values.bait)
  local boss_bait = GameCfg.Casting and GameCfg.Casting.BossBait
  for item_id, total in pairs(boss_bait_counts(values.item_bar, values.backpack, boss_bait)) do
    bait_out[item_id] = total
  end

  return {
    slots = copy_slots(values.item_bar, values.slot_count),
    slotCount = values.slot_count,
    backpack = copy_slots(values.backpack, values.backpack_count),
    backpackCount = values.backpack_count,
    upgrade_level = values.upgrade_level,
    bait = bait_out,
    coin = values.coin,
    selectedSlot = values.selected_slot,
    selectedBait = values.selected_bait,
    weapons = DeepCopy.copy(type(values.weapons) == "table" and values.weapons or {}),
    selectedWeapon = values.selected_weapon,
    held = normalize_held(values.held),
    shopPurchases = DeepCopy.copy(type(values.shop_purchases) == "table" and values.shop_purchases or {}),
    shopUpgrades = DeepCopy.copy(type(values.shop_upgrades) == "table" and values.shop_upgrades or {}),
  }
end

local function put(patch, path, value)
  patch[#patch + 1] = { path = path, value = value }
end

-- 返回有序赋值补丁。嵌套路径保留存档其他字段，叶子 table 整体替换以避免残留旧键。
function PlayerProjection.build_save_mirror(values, container_ids)
  local patch = {}
  put(patch, { "data", "coin" }, values.coin)
  put(patch, { "data", "Zone" }, values.zone_id)
  put(patch, { "data", "upgrade_level" }, values.upgrade_level)
  put(patch, { "data", "containers", container_ids.ItemBar }, DeepCopy.copy(values.item_bar or {}))
  put(patch, { "data", "containers", container_ids.Backpack }, DeepCopy.copy(values.backpack or {}))
  put(patch, { "data", "Bait" }, DeepCopy.copy(values.bait or {}))
  put(patch, { "data", "weapons" }, DeepCopy.copy(values.weapons or {}))
  put(patch, { "data", "selected_slot" }, values.selected_slot)
  put(patch, { "data", "selected_bait" }, values.selected_bait)
  put(patch, { "data", "selected_weapon" }, values.selected_weapon)

  put(patch, { "extra", "inventory", "weapons" }, DeepCopy.copy(values.weapons or {}))
  put(patch, { "extra", "inventory", "selection", "slot" }, values.selected_slot)
  put(patch, { "extra", "inventory", "selection", "bait" }, values.selected_bait)
  put(patch, { "extra", "inventory", "selection", "weapon" }, values.selected_weapon)
  put(patch, { "extra", "inventory", "selection", "held" }, normalize_held(values.held))

  put(patch, { "extra", "growth", "potions", "item168" }, values.potion_big_count)
  put(patch, { "extra", "growth", "potions", "item167" }, values.potion_speed_count)
  put(patch, { "extra", "growth", "upgrades" }, DeepCopy.copy(values.shop_upgrades or {}))
  put(patch, { "extra", "growth", "purchases" }, DeepCopy.copy(values.shop_purchases or {}))
  put(patch, { "extra", "cooldowns" }, DeepCopy.copy(values.cooldowns or {}))
  return patch
end

return PlayerProjection
