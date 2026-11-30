local EngineRead = require("common.engine_read")
local Number = require("common.number")
local BodyScale = require("common.body_scale")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")

local GroundLootInventory = {}

local function distance(read_pos, a, b)
  local ax, ay, az = read_pos(a)
  local bx, by, bz = read_pos(b)
  if ax == nil or bx == nil then return math.huge end
  local dx, dy, dz = ax - bx, ay - by, az - bz
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function item_kind(items_cfg, item_id)
  local def = type(item_id) == "string" and items_cfg.Definitions[item_id]
  if type(def) ~= "table" then return nil end
  if def.Container == items_cfg.ContainerId.Bait then return "bait" end
  if def.Type == "近战武器" or def.Type == "远程武器" then return "weapon" end
  return "item"
end

local function capacities(items_cfg, tree)
  local level = tree.states.upgrade_level and tree.states.upgrade_level:now() or 0
  if not Number.is_finite_number(level) or level < 0 then level = 0 end
  level = math.floor(level)
  return math.min(items_cfg.ItemBarSlots, items_cfg.InitialItemBarSlots + level),
    math.min(items_cfg.MaxBackpackSlots, items_cfg.InitialBackpackSlots + level * items_cfg.BackpackSlotsPerUpgrade)
end

local function free_slots(items, capacity)
  local free, used = 0, {}
  for index, entry in pairs(type(items) == "table" and items or {}) do
    if type(index) == "number" and type(entry) == "table" and (entry.count or 0) > 0 then used[index] = true end
  end
  for index = 1, capacity do
    if not used[index] then free = free + 1 end
  end
  return free
end

local function can_accept(items_cfg, tree, item_id, count)
  local kind = item_kind(items_cfg, item_id)
  if kind == nil or not Number.is_finite_number(count) or count < 1 or count ~= math.floor(count) then return false end
  if kind == "bait" or kind == "weapon" then return true end
  if count > 1 then return false end
  local bar_cap, pack_cap = capacities(items_cfg, tree)
  return free_slots(tree.states.item_bar:now(), bar_cap) + free_slots(tree.states.backpack:now(), pack_cap) >= 1
end

local function put_into(items, capacity, entry)
  local next_items = {}
  for index = 1, capacity do
    if items[index] ~= nil then next_items[index] = items[index] end
  end
  for index = 1, capacity do
    local current = next_items[index]
    if type(current) ~= "table" or (current.count or 0) <= 0 then
      next_items[index] = entry
      return next_items, true
    end
  end
  return items, false
end

local function bumped(src, item_id, count)
  local out = {}
  for k, v in pairs(src) do out[k] = v end
  out[item_id] = (out[item_id] or 0) + count
  return out
end

local function grant(items_cfg, tree, spec)
  local kind, count = item_kind(items_cfg, spec.itemId), spec.count or 1
  if kind == "bait" then
    tree:set_bait(bumped(tree.states.bait:now() or {}, spec.itemId, count))
    return true
  elseif kind == "weapon" then
    tree:set_weapons(bumped(tree.states.weapons:now() or {}, spec.itemId, count))
    return true
  elseif kind ~= "item" or count > 1 then
    return false
  end
  local container_ids = items_cfg.ContainerId
  local bar_cap, pack_cap = capacities(items_cfg, tree)
  local entry = {
    itemId = spec.itemId, count = 1, containerId = container_ids.ItemBar,
    mult = spec.mult, cooked = spec.cooked, saved = spec.cooked ~= nil and { k = spec.cooked } or nil,
  }
  local bar, ok_bar = put_into(tree.states.item_bar:now() or {}, bar_cap, entry)
  if ok_bar then tree:set_item_bar(bar); return true end
  entry.containerId = container_ids.Backpack
  local pack, ok_pack = put_into(tree.states.backpack:now() or {}, pack_cap, entry)
  if ok_pack then tree:set_backpack(pack); return true end
  return false
end

local function take_slot(items_cfg, tree, container, index)
  local is_pack = container == items_cfg.ContainerId.Backpack
  local state = is_pack and tree.states.backpack or tree.states.item_bar
  local source = state:now() or {}
  local entry = source[index]
  if type(entry) ~= "table" or (entry.count or 0) <= 0 or type(entry.itemId) ~= "string" then return nil end
  local next_items = {}
  for slot, value in pairs(source) do
    if slot ~= index then next_items[slot] = value end
  end
  if is_pack then
    tree:set_backpack(next_items)
  else
    tree:set_item_bar(next_items)
    if tree.states.selected_slot:now() == index then tree:set_selected_slot(nil) end
    local held = tree.states.held:now()
    if type(held) == "table" and held.kind == "slot" and held.slot == index then tree:set_held(nil) end
  end
  return { itemId = entry.itemId, count = entry.count or 1, mult = entry.mult, cooked = entry.cooked, kind = "item" }
end

local function player_can_act(tree)
  return tree ~= nil and tree.memos and tree.memos.can_act and tree.memos.can_act:now() == true
end

local function save_busy(env, player)
  local save, uid = env.opts.save, player and player.UserId
  if save == nil or uid == nil then return false end
  if type(save.is_paused) == "function" and save:is_paused(uid) then return true end
  local pd = env.opts.player_data
  return pd ~= nil and type(pd.get_data_inst) == "function" and pd:get_data_inst(player) == nil
end

local function persist_player_inventory(helpers, env, player, reason)
  local save, uid = env.opts.save, player and player.UserId
  if save == nil or uid == nil or type(save.save) ~= "function" then return end
  local pd = env.opts.player_data
  local data = pd ~= nil and type(pd.get_data_inst) == "function" and pd:get_data_inst(player) or nil
  if data == nil then
    local tree = helpers.lookup_tree(env, player)
    data = tree and tree.data or nil
  end
  if data == nil or not data.inited or type(data.serialize) ~= "function" then return end
  save:save(uid, data:serialize(), reason)
end

local function try_pickup(helpers, self, player, loot_id)
  local env, game_cfg = self.ground_loot_env, helpers.game_cfg
  local items_cfg, loot_cfg = game_cfg.Items, game_cfg.Loot
  if self:is_disposed() then return false, "disposed" end
  if type(loot_id) ~= "string" and type(loot_id) ~= "number" then return false, "bad" end
  local id = tostring(loot_id)
  local row = env.records[id]
  if row == nil then return false, "missing" end
  local tree = helpers.lookup_tree(env, player)
  if not player_can_act(tree) then return false, "cannot-act" end
  if save_busy(env, player) then
    helpers.reply(env, player, { ok = false, action = "Pickup", id = id, reason = "save-busy" })
    return false, "save-busy"
  end
  local ok_ch, character = EngineRead.read_character(player, "GroundLoot.within_reach")
  if not ok_ch or character == nil then return false, "far" end
  local ok_pos, pos = EngineRead.read_position(character, "GroundLoot.within_reach")
  if not ok_pos or pos == nil then return false, "far" end
  local radius = BodyScale.interaction_radius(character, loot_cfg.PickupRadius) + (loot_cfg.PickupSlack or 0)
  if distance(helpers.read_pos, pos, { x = row.x, y = row.y, z = row.z }) > radius then return false, "far" end
  if not can_accept(items_cfg, tree, row.itemId, row.kind == "bait" and (row.count or 1) or 1) then return false, "full" end

  local committed = false
  SpokeRuntime.batch(function()
    local current = env.records[id]
    if current == nil or not player_can_act(tree) or save_busy(env, player) then return end
    if not can_accept(items_cfg, tree, current.itemId, current.kind == "bait" and (current.count or 1) or 1) then return end
    if not grant(items_cfg, tree, current) then return end
    -- 拾取事实与库存、地面清理同批落账：旧 MgrLoot 的 PickBait 通知在 #301 拆分时漏迁。
    if tree.quest then
      tree.quest:notify("PickBait", player, {
        itemId = current.itemId,
        count = current.kind == "bait" and (current.count or 1) or 1,
        eventId = "loot:" .. id,
      })
    end
    local zone = helpers.zone_of(env.zones, current.zoneId)
    if zone and zone.ground_loot then zone.ground_loot:drop(current.key) end
    committed = env.records[id] == nil
  end)
  if not committed then
    helpers.reply(env, player, { ok = false, action = "Pickup", id = id, reason = "rejected" })
    return false, "rejected"
  end
  persist_player_inventory(helpers, env, player, "loot:pickup")
  helpers.publish(env)
  helpers.reply(env, player, { ok = true, action = "Pickup", id = id })
  return true
end

local function try_drop(helpers, self, player, container, index, pre_taken)
  local env, game_cfg = self.ground_loot_env, helpers.game_cfg
  local items_cfg, loot_cfg = game_cfg.Items, game_cfg.Loot
  if self:is_disposed() then return false, "disposed" end
  local tree = helpers.lookup_tree(env, player)
  if not player_can_act(tree) then return false, "cannot-act" end
  if pre_taken == nil and save_busy(env, player) then
    helpers.reply(env, player, { ok = false, action = "Drop", index = index, reason = "save-busy" })
    return false, "save-busy"
  end
  local container_ids = items_cfg.ContainerId
  local state = container == container_ids.ItemBar and tree.states.item_bar
    or (container == container_ids.Backpack and tree.states.backpack or nil)
  if state == nil or not Number.is_finite_number(index) or index ~= math.floor(index) or index < 1 then
    return false, "bad"
  end
  local entry = (state:now() or {})[index]
  if pre_taken == nil and (type(entry) ~= "table" or (entry.count or 0) <= 0) then return false, "empty" end
  local ok_pos, pos = EngineRead.read_player_position(player, { context = "GroundLoot.try_drop", logger = env.opts.logger })
  local x, y, z = helpers.read_pos(ok_pos and pos or nil)
  if x == nil then return false, "no-character" end
  local zone_id = tree.states.zone_id:now()
  if helpers.zone_of(env.zones, zone_id) == nil then zone_id = self.zone_list[1] and self.zone_list[1].id end
  if helpers.zone_of(env.zones, zone_id) == nil then return false, "no-zone" end

  local dropped = false
  SpokeRuntime.batch(function()
    if not player_can_act(tree) or (pre_taken == nil and save_busy(env, player)) then return end
    local taken = take_slot(items_cfg, tree, container, index) or pre_taken
    if taken == nil then return end
    dropped = helpers.place_row(env, zone_id, {
      kind = "item", itemId = taken.itemId, count = taken.count or 1, mult = taken.mult,
      cooked = taken.cooked, x = x + loot_cfg.DropOffset, y = y, z = z,
    }) ~= nil
  end)
  if dropped and pre_taken == nil then persist_player_inventory(helpers, env, player, "loot:drop") end
  helpers.reply(env, player, { ok = dropped == true, action = "Drop", index = index })
  return dropped
end

function GroundLootInventory.install(host, helpers)
  for _, key in ipairs({ "read_pos", "zone_of", "lookup_tree", "reply", "publish", "place_row" }) do
    assert(type(helpers[key]) == "function", "GroundLootInventory.install: 缺少 " .. key)
  end
  assert(type(helpers.game_cfg) == "table", "GroundLootInventory.install: 缺少 game_cfg")
  function host.try_pickup(self, player, loot_id)
    return try_pickup(helpers, self, player, loot_id)
  end
  function host.try_drop(self, player, container, index, pre_taken)
    return try_drop(helpers, self, player, container, index, pre_taken)
  end
end

return GroundLootInventory
