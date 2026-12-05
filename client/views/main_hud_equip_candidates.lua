-- 主 HUD 装备浮层的候选清单构建（#412 从 main_hud_equip_popups 拆出，归属 L2 client.views）：
-- 产出候选数据（武器/鱼饵候选、物品名与库存）与选择回调 `choose`；
-- 上行函数 send_operate / send_action 由视图注入、在视图内执行，节点与 Effect 也留在视图里。

local GameCfg = require("common.rules.game_cfg")
local InventoryStack = require("common.rules.inventory_stack")
local ViewUtil = require("client.views.view_util")

local MainHudEquipCandidates = {}

local function is_boss_bait(id)
  if type(id) ~= "string" then return false end
  local def = GameCfg.Items.Definitions[id]
  if type(def) == "table" and def.BossBait == true then return true end
  local boss_map = GameCfg.Casting and GameCfg.Casting.BossBait
  return type(boss_map) == "table" and boss_map[id] ~= nil
end

local function slot_boss_bait_counts(state)
  local counts = {}
  local slots = type(state) == "table" and type(state.slots) == "table" and state.slots or nil
  if slots == nil then return counts end
  for _, entry in pairs(slots) do
    if type(entry) == "table" and is_boss_bait(entry.itemId) then
      local n = InventoryStack.normalize_count(entry.count) or 0
      if n > 0 then
        counts[entry.itemId] = (counts[entry.itemId] or 0) + n
      end
    end
  end
  return counts
end

--- 物品显示名；配置缺项时退回 id 字符串。
---@param id any
---@return string
function MainHudEquipCandidates.item_name(id)
  local def = GameCfg.Items.Definitions[id]
  return def and def.Name or tostring(id)
end

--- 某种鱼饵的库存数（服务端快照已将道具栏首领饵并入 state.bait，缺失时再回退槽位统计）；状态非法按 0。
---@param state any
---@param id any
---@return number
function MainHudEquipCandidates.bait_stock(state, id)
  local bait = type(state) == "table" and type(state.bait) == "table" and state.bait or nil
  local raw = (bait ~= nil and id ~= nil) and bait[id] or nil
  if type(raw) == "number" then return raw end
  if is_boss_bait(id) then
    local slot_counts = slot_boss_bait_counts(state)
    local extra = slot_counts[id]
    if type(extra) == "number" then return extra end
  end
  return 0
end

--- 解析武器栏/鱼饵栏当前展示物品的 id 与库存（供长按详情浮窗使用）。
---@param state any
---@param kind string
---@return string|nil, number|nil
function MainHudEquipCandidates.resolve_bar_detail_item(state, kind)
  if type(state) ~= "table" then return nil, nil end
  if kind == "Weapon" then
    local weapon = ViewUtil.equipped_weapon(state)
    if weapon == nil then return nil, nil end
    local weapons = type(state.weapons) == "table" and state.weapons or {}
    return weapon, weapons[weapon] or 1
  end
  if kind == "Bait" then
    local bait_id = state.selectedBait
    if type(bait_id) ~= "string" then return nil, nil end
    return bait_id, MainHudEquipCandidates.bait_stock(state, bait_id)
  end
  return nil, nil
end

local function worm_count(state)
  return MainHudEquipCandidates.bait_stock(state, GameCfg.Items.Id.Worm)
end

--- 武器候选：按 id 排序，装备中的武器标记选中，末尾补「空手」卸下选项。
---@param state any
---@param send_operate fun(payload: table)
---@param send_action? fun(action: string, value?: any)
---@return table
function MainHudEquipCandidates.build_weapon_candidates(state, send_operate, send_action)
  local weapons = type(state) == "table" and type(state.weapons) == "table" and state.weapons or {}
  local ids = {}
  for id, count in pairs(weapons) do
    if type(count) == "number" then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  local equipped = ViewUtil.equipped_weapon(state)
  local list = {}
  for _, id in ipairs(ids) do
    local weapon_id = id
    list[#list + 1] = {
      key = weapon_id,
      name = MainHudEquipCandidates.item_name(weapon_id),
      count = weapons[weapon_id],
      enabled = weapons[weapon_id] > 0,
      selected = weapon_id == equipped,
      choose = function()
        if type(send_action) == "function" then
          send_action("EquipWeapon", weapon_id)
        elseif type(send_operate) == "function" then
          send_operate({ op = "attack", weapon = weapon_id })
        end
      end,
    }
  end
  list[#list + 1] = {
    key = "Unarmed",
    name = "空手",
    enabled = true,
    selected = equipped == nil,
    choose = function()
      if type(send_action) == "function" then
        send_action("UnequipWeapon")
      end
    end,
  }
  return list
end

--- 固定鱼饵的有序 id 列表：蚯蚓、香肠、鸭子。
---@return table
local function fixed_bait_ids()
  local ids = GameCfg.Items.Id
  return { ids.Worm, ids.Sausage, ids.Duck }
end

--- 固定鱼饵 id 集合，用于把库存表里的固定项从动态项剔除。
---@param fixed table
---@return table
local function fixed_bait_set(fixed)
  local set = {}
  for _, id in ipairs(fixed) do
    set[id] = true
  end
  return set
end

--- 背包中存放的首领饵计数（不可直接挂饵，但在鱼饵栏浮层可见并提示先转入道具栏）。
---@param state any
---@return table<string, integer>
local function backpack_boss_bait_counts(state)
  local counts = {}
  local backpack = type(state) == "table" and state.backpack or nil
  if type(backpack) ~= "table" then return counts end
  for _, entry in pairs(backpack) do
    if type(entry) == "table" and type(entry.itemId) == "string" and is_boss_bait(entry.itemId) then
      local c = type(entry.count) == "number" and entry.count or 1
      if c > 0 then
        counts[entry.itemId] = (counts[entry.itemId] or 0) + math.floor(c)
      end
    end
  end
  return counts
end

--- 有库存的非固定鱼饵 id（合并 state.bait、道具栏与背包里的首领饵），按 id 排序。
---@param state any
---@param is_fixed table
---@return table
local function dynamic_bait_ids(state, is_fixed)
  local bait = type(state) == "table" and state.bait or nil
  local bait_map = type(bait) == "table" and bait or {}
  local slot_boss = slot_boss_bait_counts(state)
  local bag_boss = backpack_boss_bait_counts(state)
  local seen = {}
  local dynamic = {}
  local function consider(id)
    if seen[id] or is_fixed[id] then return end
    if MainHudEquipCandidates.bait_stock(state, id) > 0 or (bag_boss[id] or 0) > 0 then
      seen[id] = true
      dynamic[#dynamic + 1] = id
    end
  end
  for id in pairs(bait_map) do consider(id) end
  for id in pairs(slot_boss) do consider(id) end
  for id in pairs(bag_boss) do consider(id) end
  table.sort(dynamic)
  return dynamic
end

--- 单个鱼饵候选条目：名称、库存、可选状态与选择回调。
---@param state any
---@param id any
---@param send_action fun(action: string, value: any)
---@return table
local function bait_entry(state, id, send_action)
  local bait_id = id
  local count = MainHudEquipCandidates.bait_stock(state, bait_id)
  if count <= 0 and is_boss_bait(bait_id) then
    local bag_count = backpack_boss_bait_counts(state)[bait_id] or 0
    if bag_count > 0 then
      return {
        key = bait_id,
        name = MainHudEquipCandidates.item_name(bait_id) .. "（背包，先转入道具栏）",
        count = bag_count,
        enabled = false,
        selected = false,
        choose = function() end,
      }
    end
  end
  return {
    key = bait_id,
    name = MainHudEquipCandidates.item_name(bait_id),
    count = count,
    enabled = count > 0,
    selected = type(state) == "table" and state.selectedBait == bait_id,
    choose = function()
      send_action("SelectBait", bait_id)
    end,
  }
end

--- 末尾两个特殊候选：「不挂鱼饵」与「吃蚯蚓」。
---@param state any
---@param worm_id any
---@param send_action fun(action: string, value: any)
---@return table
local function special_bait_entries(state, worm_id, send_action)
  return {
    {
      key = "NoBait",
      name = "不挂鱼饵",
      enabled = true,
      selected = type(state) ~= "table" or state.selectedBait == nil,
      choose = function()
        send_action("SelectBait")
      end,
    },
    {
      key = "EatWorm",
      name = "吃蚯蚓",
      enabled = worm_count(state) > 0,
      choose = function()
        send_action("EatBait", worm_id)
      end,
    },
  }
end

--- 鱼饵候选：固定三种在前、有库存的动态鱼饵在后，再补「不挂鱼饵」与「吃蚯蚓」。
---@param state any
---@param send_action fun(action: string, value: any)
---@return table
function MainHudEquipCandidates.build_bait_candidates(state, send_action)
  local ids = GameCfg.Items.Id
  local fixed = fixed_bait_ids()
  local dynamic = dynamic_bait_ids(state, fixed_bait_set(fixed))
  local list = {}
  for _, id in ipairs(fixed) do
    list[#list + 1] = bait_entry(state, id, send_action)
  end
  for _, id in ipairs(dynamic) do
    list[#list + 1] = bait_entry(state, id, send_action)
  end
  for _, entry in ipairs(special_bait_entries(state, ids.Worm, send_action)) do
    list[#list + 1] = entry
  end
  return list
end

return MainHudEquipCandidates
