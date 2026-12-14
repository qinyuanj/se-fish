local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")

local InventoryStack = { DEFAULT_MAX_STACK = 99 }

local STACKABLE_TYPES = { ["属性道具"] = true, ["自救道具"] = true, ["爆炸物"] = true, ["鱼饵"] = true }
local FISH_ITEM_TYPES = { ["食物"] = true, ["极品食物"] = true }
local RARE_TIERS = { rare = true, elite = true, boss = true }
local TIER_RANK = { boss = 4, elite = 3, rare = 2, normal = 1 }
local SPECIAL_TOOL_TYPES = { ["鱼竿"] = true, ["特殊道具"] = true, ["过关道具"] = true }

local TOKEN_SET = {}
for _, chain in ipairs((GameCfg.Content and GameCfg.Content.Exchanges) or {}) do
  if type(chain.EliteToken) == "string" then TOKEN_SET[chain.EliteToken] = true end
  if type(chain.BossToken) == "string" then TOKEN_SET[chain.BossToken] = true end
end

local function is_positive_int(n)
  return Number.is_finite_number(n) and n >= 1 and n == math.floor(n)
end

local function item_def(item_id)
  return type(item_id) == "string" and GameCfg.Items.Definitions[item_id] or nil
end

local function fish_def(item_id)
  return type(item_id) == "string" and GameCfg.Fish and GameCfg.Fish[item_id] or nil
end

---@param item_id any
---@return boolean
function InventoryStack.is_token(item_id)
  return type(item_id) == "string" and TOKEN_SET[item_id] == true
end

---@param item_id any
---@return boolean
function InventoryStack.is_fish_item(item_id)
  if fish_def(item_id) ~= nil then return true end
  local def = item_def(item_id)
  return type(def) == "table" and FISH_ITEM_TYPES[def.Type] == true
end

---@param item_id any
---@return boolean
function InventoryStack.is_rare_fish(item_id)
  local fish = fish_def(item_id)
  if type(fish) == "table" and RARE_TIERS[fish.Tier] == true then return true end
  local def = item_def(item_id)
  return type(def) == "table" and def.Type == "极品食物"
end

---@param item_id any
---@return integer
function InventoryStack.max_stack(item_id)
  local def = item_def(item_id)
  if type(def) ~= "table" then return 1 end
  ---@cast def table<string, any>
  if def.Container == GameCfg.Items.ContainerId.Bait or def.Type == "近战武器" or def.Type == "远程武器"
    or InventoryStack.is_fish_item(item_id) then
    return 1
  end
  local has_cap = is_positive_int(def.MaxStack)
  if not (STACKABLE_TYPES[def.Type] or def.Stackable == true or (has_cap and def.MaxStack > 1)) then
    return 1
  end
  return has_cap and math.floor(def.MaxStack) or InventoryStack.DEFAULT_MAX_STACK
end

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

---@param raw any
---@param max_allowed? integer
---@return integer|nil
function InventoryStack.normalize_count(raw, max_allowed)
  if raw == nil then return 1 end
  if not is_positive_int(raw) then return nil end
  local count = math.floor(raw)
  return (max_allowed == nil or count <= max_allowed) and count or nil
end

---@param raw any
---@return string|nil
function InventoryStack.normalize_container_id(raw)
  local ids = GameCfg.Items.ContainerId
  if raw == ids.ItemBar or raw == "item_bar" then return ids.ItemBar end
  return raw == ids.Backpack and ids.Backpack or nil
end

---@param container_id any
---@return string|nil
function InventoryStack.source_label(container_id)
  local norm = InventoryStack.normalize_container_id(container_id)
  if norm == GameCfg.Items.ContainerId.ItemBar then return "item_bar" end
  return norm == GameCfg.Items.ContainerId.Backpack and "backpack" or nil
end

local function entry_count(entry)
  if type(entry) ~= "table" or type(entry.itemId) ~= "string" then return nil end
  return InventoryStack.normalize_count(entry.count)
end

---@param entry any
---@return boolean, number|nil
function InventoryStack.is_sell_all_fish_candidate(entry)
  local count = entry_count(entry)
  if not count or not InventoryStack.is_fish_item(entry.itemId)
    or InventoryStack.is_token(entry.itemId) or InventoryStack.is_rare_fish(entry.itemId) then
    return false, nil
  end
  local price = GameCfg.Items.sale_price(entry.itemId, entry.mult, GameCfg.Items.cook_rate(entry))
  if type(price) ~= "number" or price <= 0 then return false, nil end
  return true, price * count
end

---@param entry any
---@return boolean
function InventoryStack.is_protected_fish_or_token(entry)
  if not entry_count(entry) then return false end
  return InventoryStack.is_token(entry.itemId)
    or (InventoryStack.is_fish_item(entry.itemId) and InventoryStack.is_rare_fish(entry.itemId))
end

local function category_rank(entry)
  local item_id = entry.itemId
  if InventoryStack.is_token(item_id) and GameCfg.Items.cook_rate(entry) == nil then return 1 end
  if InventoryStack.is_fish_item(item_id) then return 2 end
  if InventoryStack.max_stack(item_id) > 1 then return 3 end
  local def = item_def(item_id)
  return (type(def) == "table" and SPECIAL_TOOL_TYPES[def.Type]) and 4 or 5
end

local function tier_rank(entry)
  local fish = fish_def(entry.itemId)
  if type(fish) == "table" and TIER_RANK[fish.Tier] then return TIER_RANK[fish.Tier] end
  local def = item_def(entry.itemId)
  return (type(def) == "table" and def.Type == "极品食物") and 2 or 1
end

local function entry_value(entry)
  local unit_price = GameCfg.Items.sale_price(entry.itemId, entry.mult, GameCfg.Items.cook_rate(entry)) or 0
  return unit_price * (entry.count or 1)
end

local function clone_entry(entry, container_id, count)
  local saved = nil
  if type(entry.saved) == "table" then
    saved = {}
    for k, v in pairs(entry.saved) do saved[k] = v end
  end
  return {
    itemId = entry.itemId, count = count, containerId = container_id,
    mult = entry.mult, cooked = entry.cooked, saved = saved,
  }
end

local function compare_merged(a, b)
  local ea, eb = a.entry, b.entry
  local ca, cb = category_rank(ea), category_rank(eb)
  if ca ~= cb then return ca < cb end
  local ta, tb = tier_rank(ea), tier_rank(eb)
  if ta ~= tb then return ta > tb end
  local va, vb = entry_value(ea), entry_value(eb)
  if va ~= vb then return va > vb end
  local da, db = item_def(ea.itemId), item_def(eb.itemId)
  local sa = type(da) == "table" and da.SourceId or math.maxinteger
  local sb = type(db) == "table" and db.SourceId or math.maxinteger
  if sa ~= sb then return sa < sb end
  if ea.itemId ~= eb.itemId then return ea.itemId < eb.itemId end
  if ea.count ~= eb.count then return ea.count > eb.count end
  return a.origin < b.origin
end

---@param items table<integer, table>
---@param capacity integer
---@param container_id string
---@return table<integer, table>, integer
function InventoryStack.sort_entries(items, capacity, container_id)
  local merged, stack_buckets = {}, {}
  for index = 1, capacity do
    local entry = items[index]
    local count = entry_count(entry)
    if entry and count then
      if InventoryStack.is_stackable(entry.itemId, entry) then
        local cap = InventoryStack.max_stack(entry.itemId)
        ---@type number
        local remaining = count
        local bucket = stack_buckets[entry.itemId]
        if not bucket then
          bucket = {}
          stack_buckets[entry.itemId] = bucket
        end
        for _, target in ipairs(bucket) do
          if remaining <= 0 then break end
          local add = math.min(cap - target.entry.count, remaining)
          if add > 0 then
            target.entry.count = target.entry.count + add
            remaining = remaining - add
          end
        end
        while remaining > 0 do
          local chunk = math.min(cap, remaining)
          local item = { entry = clone_entry(entry, container_id, chunk), origin = index }
          merged[#merged + 1], bucket[#bucket + 1] = item, item
          remaining = remaining - chunk
        end
      else
        merged[#merged + 1] = { entry = clone_entry(entry, container_id, count), origin = index }
      end
    end
  end
  table.sort(merged, compare_merged)
  local out = {}
  for i, item in ipairs(merged) do out[i] = item.entry end
  return out, #merged
end

return InventoryStack
