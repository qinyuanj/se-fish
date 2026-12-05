-- 背包/道具栏消耗品堆叠、排序与一键卖鱼纯规则（L5，零引擎 I/O；契约见 ADR-0048）。
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")

local InventoryStack = {}

InventoryStack.DEFAULT_MAX_STACK = 99

local STACKABLE_TYPES = {
  ["属性道具"] = true,
  ["自救道具"] = true,
  ["爆炸物"] = true,
  ["鱼饵"] = true,
}

local FISH_ITEM_TYPES = {
  ["食物"] = true,
  ["极品食物"] = true,
}

local RARE_GRADES = {
  rare = true,
  elite = true,
  boss = true,
}

local GRADE_RANK = {
  boss = 4,
  elite = 3,
  rare = 2,
  normal = 1,
}

local TOKEN_SET = {}
for _, chain in ipairs((GameCfg.Content and GameCfg.Content.Exchanges) or {}) do
  if type(chain.EliteToken) == "string" then TOKEN_SET[chain.EliteToken] = true end
  if type(chain.BossToken) == "string" then TOKEN_SET[chain.BossToken] = true end
end

local function is_positive_int(n)
  return Number.is_finite_number(n) and n >= 1 and n == math.floor(n)
end

---@param item_id any
---@return boolean
function InventoryStack.is_token(item_id)
  return type(item_id) == "string" and TOKEN_SET[item_id] == true
end

---@param item_id any
---@return boolean
function InventoryStack.is_fish_item(item_id)
  if type(item_id) ~= "string" then return false end
  if GameCfg.Fish and GameCfg.Fish[item_id] ~= nil then return true end
  local def = GameCfg.Items.Definitions[item_id]
  return type(def) == "table" and FISH_ITEM_TYPES[def.Type] == true
end

---@param item_id any
---@return boolean
function InventoryStack.is_rare_fish(item_id)
  if type(item_id) ~= "string" then return false end
  local fish = GameCfg.Fish and GameCfg.Fish[item_id]
  if type(fish) == "table" and RARE_GRADES[fish.Grade] == true then return true end
  local def = GameCfg.Items.Definitions[item_id]
  return type(def) == "table" and def.Type == "极品食物"
end

--- 返回物品在背包/道具栏格位中的单格堆叠上限（不含鱼类、独立鱼饵栏与武器）。
---@param item_id any
---@return integer
function InventoryStack.max_stack(item_id)
  if type(item_id) ~= "string" then return 1 end
  local def = GameCfg.Items.Definitions[item_id]
  if type(def) ~= "table" then return 1 end
  ---@cast def table<string, any>
  if def.Container == GameCfg.Items.ContainerId.Bait then return 1 end
  if def.Type == "近战武器" or def.Type == "远程武器" then return 1 end
  if InventoryStack.is_fish_item(item_id) then return 1 end
  local stackable = STACKABLE_TYPES[def.Type] == true
    or def.Stackable == true
    or (is_positive_int(def.MaxStack) and def.MaxStack > 1)
  if not stackable then return 1 end
  if is_positive_int(def.MaxStack) then return math.floor(def.MaxStack) end
  return InventoryStack.DEFAULT_MAX_STACK
end

--- 判定物品（及可选实例）是否允许在格位中堆叠。
---@param item_id any
---@param entry? table
---@return boolean
function InventoryStack.is_stackable(item_id, entry)
  if InventoryStack.max_stack(item_id) <= 1 then return false end
  if type(entry) == "table" then
    if entry.mult ~= nil or entry.cooked ~= nil then return false end
    if type(entry.saved) == "table" and entry.saved.k ~= nil then return false end
  end
  return true
end

--- 判定两条格位数据是否可合并到同一格。
---@param a any
---@param b any
---@return boolean
function InventoryStack.can_merge(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  if type(a.itemId) ~= "string" or a.itemId ~= b.itemId then return false end
  return InventoryStack.is_stackable(a.itemId, a) and InventoryStack.is_stackable(b.itemId, b)
end

--- 归一化格位数量：历史缺失（nil）按 1 处理；非法值返回 nil。
---@param raw any
---@param max_allowed? integer
---@return integer|nil
function InventoryStack.normalize_count(raw, max_allowed)
  if raw == nil then return 1 end
  if not is_positive_int(raw) then return nil end
  local count = math.floor(raw)
  if max_allowed ~= nil and count > max_allowed then return nil end
  return count
end

--- 规范化容器名：兼容 "item_bar" / "itemBar" -> ItemBar，"backpack" -> Backpack。
---@param raw any
---@return string|nil
function InventoryStack.normalize_container_id(raw)
  local ids = GameCfg.Items.ContainerId
  if raw == ids.ItemBar or raw == "item_bar" then return ids.ItemBar end
  if raw == ids.Backpack then return ids.Backpack end
  return nil
end

--- 面向客户端的来源位置标签（"item_bar" / "backpack"）。
---@param container_id any
---@return string|nil
function InventoryStack.source_label(container_id)
  local ids = GameCfg.Items.ContainerId
  if container_id == ids.ItemBar or container_id == "item_bar" then return "item_bar" end
  if container_id == ids.Backpack then return "backpack" end
  return nil
end

--- 判定格位条目是否属于渔夫一键出售对象（仅普通鱼，严格排除稀有鱼与信物）。
---@param entry any
---@return boolean, number|nil
function InventoryStack.is_sell_all_fish_candidate(entry)
  if type(entry) ~= "table" or type(entry.itemId) ~= "string" then return false, nil end
  local count = InventoryStack.normalize_count(entry.count)
  if not count then return false, nil end
  if not InventoryStack.is_fish_item(entry.itemId) then return false, nil end
  if InventoryStack.is_token(entry.itemId) or InventoryStack.is_rare_fish(entry.itemId) then
    return false, nil
  end
  local rate = GameCfg.Items.cook_rate(entry)
  local price = GameCfg.Items.sale_price(entry.itemId, entry.mult, rate)
  if type(price) ~= "number" or price <= 0 then return false, nil end
  return true, price * count
end

--- 判定格位条目是否属于一键出售中受保护的稀有鱼或信物（用于 kept_count 统计）。
---@param entry any
---@return boolean
function InventoryStack.is_protected_fish_or_token(entry)
  if type(entry) ~= "table" or type(entry.itemId) ~= "string" then return false end
  if not InventoryStack.normalize_count(entry.count) then return false end
  if InventoryStack.is_token(entry.itemId) then return true end
  return InventoryStack.is_fish_item(entry.itemId) and InventoryStack.is_rare_fish(entry.itemId)
end

local function category_rank(entry)
  local item_id = entry.itemId
  local def = GameCfg.Items.Definitions[item_id]
  if InventoryStack.is_token(item_id) and GameCfg.Items.cook_rate(entry) == nil then
    return 1
  end
  if InventoryStack.is_fish_item(item_id) then
    return 2
  end
  if InventoryStack.max_stack(item_id) > 1 then
    return 3
  end
  if type(def) == "table" and (def.Type == "鱼竿" or def.Type == "特殊道具" or def.Type == "过关道具") then
    return 4
  end
  return 5
end

local function grade_rank(entry)
  local item_id = entry.itemId
  local fish = GameCfg.Fish and GameCfg.Fish[item_id]
  if type(fish) == "table" and GRADE_RANK[fish.Grade] then
    return GRADE_RANK[fish.Grade]
  end
  local def = GameCfg.Items.Definitions[item_id]
  if type(def) == "table" and def.Type == "极品食物" then return 2 end
  return 1
end

local function entry_value(entry)
  local rate = GameCfg.Items.cook_rate(entry)
  local unit_price = GameCfg.Items.sale_price(entry.itemId, entry.mult, rate) or 0
  return unit_price * (entry.count or 1)
end

local function clone_entry(entry, container_id, count)
  local saved = nil
  if type(entry.saved) == "table" then
    saved = {}
    for k, v in pairs(entry.saved) do saved[k] = v end
  end
  return {
    itemId = entry.itemId,
    count = count,
    containerId = container_id,
    mult = entry.mult,
    cooked = entry.cooked,
    saved = saved,
  }
end

--- 一键整理容器：先合并同类可堆叠消耗品，再按种类/品级/价值/SourceId 稳定排序。
---@param items table<integer, table>
---@param capacity integer
---@param container_id string
---@return table<integer, table>, integer
function InventoryStack.sort_entries(items, capacity, container_id)
  local merged = {}
  local stack_buckets = {}
  for index = 1, capacity do
    local entry = items[index]
    local count = type(entry) == "table" and InventoryStack.normalize_count(entry.count) or nil
    if entry and count and type(entry.itemId) == "string" then
      if InventoryStack.is_stackable(entry.itemId, entry) then
        local cap = InventoryStack.max_stack(entry.itemId)
        ---@type number
        local remaining = count
        local bucket = stack_buckets[entry.itemId]
        if bucket == nil then
          bucket = {}
          stack_buckets[entry.itemId] = bucket
        end
        for _, target in ipairs(bucket) do
          if remaining <= 0 then break end
          local space = cap - target.entry.count
          if space > 0 then
            local add = math.min(space, remaining)
            target.entry.count = target.entry.count + add
            remaining = remaining - add
          end
        end
        while remaining > 0 do
          local chunk = math.min(cap, remaining)
          local item = { entry = clone_entry(entry, container_id, chunk), origin = index }
          merged[#merged + 1] = item
          bucket[#bucket + 1] = item
          remaining = remaining - chunk
        end
      else
        merged[#merged + 1] = { entry = clone_entry(entry, container_id, count), origin = index }
      end
    end
  end

  table.sort(merged, function(a, b)
    local ca, cb = category_rank(a.entry), category_rank(b.entry)
    if ca ~= cb then return ca < cb end
    local ga, gb = grade_rank(a.entry), grade_rank(b.entry)
    if ga ~= gb then return ga > gb end
    local va, vb = entry_value(a.entry), entry_value(b.entry)
    if va ~= vb then return va > vb end
    local da = GameCfg.Items.Definitions[a.entry.itemId]
    local db = GameCfg.Items.Definitions[b.entry.itemId]
    local sa = type(da) == "table" and da.SourceId or math.maxinteger
    local sb = type(db) == "table" and db.SourceId or math.maxinteger
    if sa ~= sb then return sa < sb end
    if a.entry.itemId ~= b.entry.itemId then return a.entry.itemId < b.entry.itemId end
    if a.entry.count ~= b.entry.count then return a.entry.count > b.entry.count end
    return a.origin < b.origin
  end)

  local out = {}
  for i, item in ipairs(merged) do
    out[i] = item.entry
  end
  return out, #merged
end

return InventoryStack
