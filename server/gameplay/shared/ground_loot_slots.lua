-- 地面掉落物与玩家 Spoke 背包/快捷栏之间的格位读写与堆叠合并辅助（L2 server.gameplay）。
local InventoryStack = require("common.rules.inventory_stack")
local Number = require("common.rules.number")

local GroundLootSlots = {}

function GroundLootSlots.item_kind(items_cfg, item_id)
  local def = type(item_id) == "string" and items_cfg.Definitions[item_id]
  if type(def) ~= "table" then return nil end
  if def.Container == items_cfg.ContainerId.Bait then return "bait" end
  if def.Type == "近战武器" or def.Type == "远程武器" then return "weapon" end
  return "item"
end

function GroundLootSlots.display_name(items_cfg, item_id)
  local def = type(item_id) == "string" and items_cfg.Definitions[item_id] or nil
  return (type(def) == "table" and type(def.Name) == "string" and def.Name ~= "") and def.Name or tostring(item_id)
end

local function capacities(items_cfg, tree)
  local level = tree.states.upgrade_level and tree.states.upgrade_level:now() or 0
  if not Number.is_finite_number(level) or level < 0 then level = 0 end
  level = math.floor(level)
  return math.min(items_cfg.ItemBarSlots, items_cfg.InitialItemBarSlots + level),
    math.min(items_cfg.MaxBackpackSlots, items_cfg.InitialBackpackSlots + level * items_cfg.BackpackSlotsPerUpgrade)
end

local function clone_slots(items, capacity)
  local out = {}
  for index = 1, capacity do
    local entry = items[index]
    if type(entry) == "table" and (entry.count or 0) > 0 then
      local copy = {}
      for k, v in pairs(entry) do copy[k] = v end
      out[index] = copy
    end
  end
  return out
end

local function available_space_in(items, capacity, item_id, stackable, max_stack)
  ---@type number
  local total = 0
  for index = 1, capacity do
    local entry = items[index]
    if type(entry) ~= "table" or (entry.count or 0) <= 0 then
      total = total + (stackable and max_stack or 1)
    elseif stackable and entry.itemId == item_id and InventoryStack.is_stackable(item_id, entry) then
      local space = max_stack - (entry.count or 1)
      if space > 0 then total = total + space end
    end
  end
  return total
end

function GroundLootSlots.can_accept(items_cfg, tree, item_id, count, entry_meta)
  local kind = GroundLootSlots.item_kind(items_cfg, item_id)
  if kind == nil or not Number.is_finite_number(count) or count < 1 or count ~= math.floor(count) then return false end
  if kind == "bait" or kind == "weapon" then return true end
  local stackable = InventoryStack.is_stackable(item_id, entry_meta)
  if not stackable and count > 1 then return false end
  local max_stack = stackable and InventoryStack.max_stack(item_id) or 1
  local bar_cap, pack_cap = capacities(items_cfg, tree)
  local total = available_space_in(tree.states.item_bar:now() or {}, bar_cap, item_id, stackable, max_stack)
    + available_space_in(tree.states.backpack:now() or {}, pack_cap, item_id, stackable, max_stack)
  return total >= count
end

local function bumped(src, item_id, count)
  local out = {}
  for k, v in pairs(src) do out[k] = v end
  out[item_id] = (out[item_id] or 0) + count
  return out
end

local function resolve_cooked(spec)
  if type(spec) ~= "table" then return nil end
  if spec.cooked ~= nil then return spec.cooked end
  return type(spec.saved) == "table" and spec.saved.k or nil
end

local function try_place_preferred(items, capacity, container_id, slot, spec, stackable, max_stack)
  if type(slot) ~= "number" or slot < 1 or slot > capacity then return nil, 0 end
  local count = spec.count or 1
  local cooked = resolve_cooked(spec)
  local existing = items[slot]
  if type(existing) ~= "table" or (existing.count or 0) <= 0 then
    local chunk = stackable and math.min(max_stack, count) or 1
    items[slot] = {
      itemId = spec.itemId, count = chunk, containerId = container_id,
      mult = spec.mult, cooked = cooked, saved = cooked ~= nil and { k = cooked } or nil,
    }
    return slot, chunk
  end
  if stackable and existing.itemId == spec.itemId and InventoryStack.is_stackable(spec.itemId, existing) then
    local space = max_stack - (existing.count or 1)
    if space > 0 then
      local add = math.min(space, count)
      existing.count = (existing.count or 1) + add
      return slot, add
    end
  end
  return nil, 0
end

local function merge_and_fill(items, capacity, container_id, spec, remaining, stackable, max_stack)
  local first_slot = nil
  local cooked = resolve_cooked(spec)
  if stackable then
    for index = 1, capacity do
      if remaining <= 0 then break end
      local current = items[index]
      if type(current) == "table" and (current.count or 0) > 0
          and current.itemId == spec.itemId and InventoryStack.is_stackable(spec.itemId, current) then
        local space = max_stack - (current.count or 1)
        if space > 0 then
          local add = math.min(space, remaining)
          current.count = (current.count or 1) + add
          remaining = remaining - add
          if first_slot == nil then first_slot = index end
        end
      end
    end
  end
  for index = 1, capacity do
    if remaining <= 0 then break end
    local current = items[index]
    if type(current) ~= "table" or (current.count or 0) <= 0 then
      local chunk = stackable and math.min(max_stack, remaining) or 1
      items[index] = {
        itemId = spec.itemId, count = chunk, containerId = container_id,
        mult = spec.mult, cooked = cooked, saved = cooked ~= nil and { k = cooked } or nil,
      }
      remaining = remaining - chunk
      if first_slot == nil then first_slot = index end
    end
  end
  return remaining, first_slot
end

function GroundLootSlots.grant(items_cfg, tree, spec, preferred_container, preferred_slot)
  local kind, count = GroundLootSlots.item_kind(items_cfg, spec.itemId), spec.count or 1
  if kind == "bait" then
    tree:set_bait(bumped(tree.states.bait:now() or {}, spec.itemId, count))
    return true, items_cfg.ContainerId.Bait, nil
  elseif kind == "weapon" then
    tree:set_weapons(bumped(tree.states.weapons:now() or {}, spec.itemId, count))
    return true, "weapons", nil
  elseif kind ~= "item" then
    return false
  end
  local stackable = InventoryStack.is_stackable(spec.itemId, spec)
  if not stackable and count > 1 then return false end
  local max_stack = stackable and InventoryStack.max_stack(spec.itemId) or 1
  local ids = items_cfg.ContainerId
  local bar_cap, pack_cap = capacities(items_cfg, tree)
  local bar = clone_slots(tree.states.item_bar:now() or {}, bar_cap)
  local pack = clone_slots(tree.states.backpack:now() or {}, pack_cap)
  local remaining = count
  local placed_container, placed_slot = nil, nil
  local bar_dirty, pack_dirty = false, false

  if preferred_container == ids.ItemBar and preferred_slot ~= nil then
    local slot, added = try_place_preferred(bar, bar_cap, ids.ItemBar, preferred_slot, spec, stackable, max_stack)
    if added > 0 then
      remaining = remaining - added
      placed_container, placed_slot, bar_dirty = ids.ItemBar, slot, true
    end
  elseif preferred_container == ids.Backpack and preferred_slot ~= nil then
    local slot, added = try_place_preferred(pack, pack_cap, ids.Backpack, preferred_slot, spec, stackable, max_stack)
    if added > 0 then
      remaining = remaining - added
      placed_container, placed_slot, pack_dirty = ids.Backpack, slot, true
    end
  end

  if remaining > 0 then
    local before = remaining
    local slot
    remaining, slot = merge_and_fill(bar, bar_cap, ids.ItemBar, spec, remaining, stackable, max_stack)
    if remaining < before then
      bar_dirty = true
      if placed_container == nil then placed_container, placed_slot = ids.ItemBar, slot end
    end
  end
  if remaining > 0 then
    local before = remaining
    local slot
    remaining, slot = merge_and_fill(pack, pack_cap, ids.Backpack, spec, remaining, stackable, max_stack)
    if remaining < before then
      pack_dirty = true
      if placed_container == nil then placed_container, placed_slot = ids.Backpack, slot end
    end
  end
  if remaining > 0 then return false end
  if bar_dirty then tree:set_item_bar(bar) end
  if pack_dirty then tree:set_backpack(pack) end
  return true, placed_container, placed_slot
end

function GroundLootSlots.take_slot(items_cfg, tree, container, index, amount)
  local is_pack = container == items_cfg.ContainerId.Backpack
  local state = is_pack and tree.states.backpack or tree.states.item_bar
  local source = state:now() or {}
  local entry = source[index]
  if type(entry) ~= "table" or (entry.count or 0) <= 0 or type(entry.itemId) ~= "string" then return nil end
  local current = entry.count or 1
  local take = amount == nil and current or amount
  if not Number.is_finite_number(take) or take < 1 or take ~= math.floor(take) or take > current then
    return nil
  end
  local next_items = {}
  for slot, value in pairs(source) do
    if slot ~= index then
      next_items[slot] = value
    elseif current > take then
      local copy = {}
      for k, v in pairs(value) do copy[k] = v end
      copy.count = current - take
      next_items[slot] = copy
    end
  end
  if is_pack then
    tree:set_backpack(next_items)
  else
    tree:set_item_bar(next_items)
    if current <= take then
      if tree.states.selected_slot:now() == index then tree:set_selected_slot(nil) end
      local held = tree.states.held:now()
      if type(held) == "table" and held.kind == "slot" and held.slot == index then tree:set_held(nil) end
    end
  end
  local cooked = resolve_cooked(entry)
  return {
    itemId = entry.itemId,
    count = take,
    mult = entry.mult,
    cooked = cooked,
    saved = cooked ~= nil and { k = cooked } or nil,
    kind = "item",
  }
end

return GroundLootSlots
