local EngineRead = require("common.engine_read")
local InventoryStack = require("common.inventory_stack")
local Number = require("common.number")
local BodyScale = require("common.body_scale")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local GroundLootSlots = require("server.gameplay.ground_loot_slots")

local GroundLootInventory = {}

local function distance(read_pos, a, b)
  local ax, ay, az = read_pos(a)
  local bx, by, bz = read_pos(b)
  if ax == nil or bx == nil then return math.huge end
  local dx, dy, dz = ax - bx, ay - by, az - bz
  return math.sqrt(dx * dx + dy * dy + dz * dz)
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
  if not GroundLootSlots.can_accept(items_cfg, tree, row.itemId, row.count or 1, row) then return false, "full" end

  local committed = false
  SpokeRuntime.batch(function()
    local current = env.records[id]
    if current == nil or not player_can_act(tree) or save_busy(env, player) then return end
    if not GroundLootSlots.can_accept(items_cfg, tree, current.itemId, current.count or 1, current) then return end
    if not GroundLootSlots.grant(items_cfg, tree, current) then return end
    local zone = helpers.zone_of(env.zones, current.zoneId)
    if zone and zone.ground_loot then zone.ground_loot:drop(current.key) end
    committed = env.records[id] == nil
  end)
  if not committed then
    helpers.reply(env, player, { ok = false, action = "Pickup", id = id, reason = "rejected" })
    return false, "rejected"
  end
  local undo = env.undo_records and env.undo_records[id] or nil
  if undo ~= nil then
    undo.picked_up = true
    undo.picked_up_by = player.UserId
  end
  persist_player_inventory(helpers, env, player, "loot:pickup")
  if row.kind == "bait" and tree.quest then
    tree.quest:notify("PickBait", player, {
      itemId = row.itemId,
      count = row.count or 1,
      eventId = "loot:" .. id,
    })
  end
  helpers.publish(env)
  helpers.reply(env, player, { ok = true, action = "Pickup", id = id })
  return true
end

local function resolve_drop_count(entry, drop_opts)
  local current = entry and (entry.count or 1) or 0
  if type(drop_opts) ~= "table" then return 1 end
  if drop_opts.all == true then return current end
  if drop_opts.count == nil then return 1 end
  local n = drop_opts.count
  if not Number.is_finite_number(n) or n < 1 or n ~= math.floor(n) or n > current then
    return nil
  end
  return math.floor(n)
end

local function try_drop(helpers, self, player, container, index, pre_taken, drop_opts)
  local env, game_cfg = self.ground_loot_env, helpers.game_cfg
  local items_cfg, loot_cfg = game_cfg.Items, game_cfg.Loot
  if self:is_disposed() then return false, "disposed" end
  local tree = helpers.lookup_tree(env, player)
  if not player_can_act(tree) then return false, "cannot-act" end
  if pre_taken == nil and save_busy(env, player) then
    helpers.reply(env, player, { ok = false, action = "Drop", index = index, reason = "save-busy" })
    return false, "save-busy"
  end
  local container_id = InventoryStack.normalize_container_id(container)
  local container_ids = items_cfg.ContainerId
  local state = container_id == container_ids.ItemBar and tree.states.item_bar
    or (container_id == container_ids.Backpack and tree.states.backpack or nil)
  if state == nil or not Number.is_finite_number(index) or index ~= math.floor(index) or index < 1 then
    return false, "bad"
  end
  local entry = (state:now() or {})[index]
  if pre_taken == nil and (type(entry) ~= "table" or (entry.count or 0) <= 0) then return false, "empty" end
  local drop_count = pre_taken ~= nil and (pre_taken.count or 1) or resolve_drop_count(entry, drop_opts)
  if drop_count == nil then
    helpers.reply(env, player, { ok = false, action = "Drop", index = index, reason = "bad-count" })
    return false, "bad-count"
  end
  local ok_pos, pos = EngineRead.read_player_position(player, { context = "GroundLoot.try_drop", logger = env.opts.logger })
  local x, y, z = helpers.read_pos(ok_pos and pos or nil)
  if x == nil then return false, "no-character" end
  local zone_id = tree.states.zone_id:now()
  if helpers.zone_of(env.zones, zone_id) == nil then zone_id = self.zone_list[1] and self.zone_list[1].id end
  if helpers.zone_of(env.zones, zone_id) == nil then return false, "no-zone" end

  ---@type string?, table<string, any>?
  local drop_id, dropped_spec = nil, nil
  SpokeRuntime.batch(function()
    if not player_can_act(tree) or (pre_taken == nil and save_busy(env, player)) then return end
    local taken = pre_taken or GroundLootSlots.take_slot(items_cfg, tree, container_id, index, drop_count)
    if taken == nil then return end
    drop_id = helpers.place_row(env, zone_id, {
      kind = "item", itemId = taken.itemId, count = taken.count or 1, mult = taken.mult,
      cooked = taken.cooked, x = x + loot_cfg.DropOffset, y = y, z = z,
    })
    if drop_id ~= nil then dropped_spec = taken end
  end)
  if drop_id == nil or dropped_spec == nil then
    helpers.reply(env, player, { ok = false, action = "Drop", index = index, slot = index })
    return false
  end
  if pre_taken == nil then persist_player_inventory(helpers, env, player, "loot:drop") end
  local undo_sec = env.undo_sec or 5
  local item_name = GroundLootSlots.display_name(items_cfg, dropped_spec.itemId)
  local source_label = InventoryStack.source_label(container_id)
  local drop_info = {
    drop_id = drop_id,
    item_id = dropped_spec.itemId,
    item_name = item_name,
    count = dropped_spec.count or 1,
    source = source_label,
    container = container_id,
    slot = index,
    undo_sec = undo_sec,
  }
  if env.undo_records then
    env.undo_records[drop_id] = {
      drop_id = drop_id,
      user_id = player.UserId,
      item_id = dropped_spec.itemId,
      item_name = item_name,
      count = dropped_spec.count or 1,
      container = container_id,
      source = source_label,
      slot = index,
      expires_at = env.clock.now() + undo_sec,
      picked_up = false,
    }
  end
  helpers.reply(env, player, {
    ok = true,
    action = "Drop",
    drop_id = drop_id,
    item_id = drop_info.item_id,
    item_name = item_name,
    count = drop_info.count,
    source = source_label,
    container = container_id,
    slot = index,
    index = index,
    undo_sec = undo_sec,
  })
  return true, drop_info
end

local function undo_fail(helpers, env, player, drop_id, reason, message)
  helpers.reply(env, player, {
    ok = false, action = "UndoDiscard", drop_id = drop_id, reason = reason, message = message,
  })
  return false, reason
end

local function try_undo_discard(helpers, self, player, drop_id)
  local env, game_cfg = self.ground_loot_env, helpers.game_cfg
  local items_cfg = game_cfg.Items
  if self:is_disposed() then return false, "disposed" end
  if type(drop_id) ~= "string" or drop_id == "" then
    return undo_fail(helpers, env, player, drop_id, "bad", "无效的丢弃编号")
  end
  local tree = helpers.lookup_tree(env, player)
  if not player_can_act(tree) then
    return undo_fail(helpers, env, player, drop_id, "cannot-act", "当前无法撤销丢弃")
  end
  if save_busy(env, player) then
    return undo_fail(helpers, env, player, drop_id, "save-busy", "存档同步中，请稍后再试")
  end
  local rec = env.undo_records and env.undo_records[drop_id] or nil
  if rec == nil or rec.user_id ~= player.UserId then
    return undo_fail(helpers, env, player, drop_id, "expired", "撤销已超时")
  end
  if env.clock.now() > rec.expires_at then
    env.undo_records[drop_id] = nil
    return undo_fail(helpers, env, player, drop_id, "expired", "撤销已超时")
  end
  local row = env.records[drop_id]
  if rec.picked_up == true or row == nil then
    env.undo_records[drop_id] = nil
    return undo_fail(helpers, env, player, drop_id, "already_picked_up", "已被拾取")
  end
  if not GroundLootSlots.can_accept(items_cfg, tree, row.itemId, row.count or 1, row) then
    return undo_fail(helpers, env, player, drop_id, "full", "背包已满")
  end

  local committed, placed_container, placed_slot = false, nil, nil
  SpokeRuntime.batch(function()
    local current = env.records[drop_id]
    if current == nil or not player_can_act(tree) or save_busy(env, player) then return end
    if not GroundLootSlots.can_accept(items_cfg, tree, current.itemId, current.count or 1, current) then return end
    local ok_grant, dst_container, dst_slot = GroundLootSlots.grant(items_cfg, tree, current, rec.container, rec.slot)
    if not ok_grant then return end
    local zone = helpers.zone_of(env.zones, current.zoneId)
    if zone and zone.ground_loot then zone.ground_loot:drop(current.key) end
    committed = env.records[drop_id] == nil
    placed_container, placed_slot = dst_container, dst_slot
  end)
  if not committed then
    return undo_fail(helpers, env, player, drop_id, "already_picked_up", "已被拾取")
  end
  env.undo_records[drop_id] = nil
  persist_player_inventory(helpers, env, player, "loot:undo_discard")
  helpers.publish(env)
  helpers.reply(env, player, {
    ok = true,
    action = "UndoDiscard",
    drop_id = drop_id,
    item_id = rec.item_id,
    item_name = rec.item_name,
    count = rec.count,
    container = placed_container,
    source = InventoryStack.source_label(placed_container),
    slot = placed_slot,
  })
  return true
end

function GroundLootInventory.install(host, helpers)
  for _, key in ipairs({ "read_pos", "zone_of", "lookup_tree", "reply", "publish", "place_row" }) do
    assert(type(helpers[key]) == "function", "GroundLootInventory.install: 缺少 " .. key)
  end
  assert(type(helpers.game_cfg) == "table", "GroundLootInventory.install: 缺少 game_cfg")
  function host.try_pickup(self, player, loot_id)
    return try_pickup(helpers, self, player, loot_id)
  end
  function host.try_drop(self, player, container, index, pre_taken, drop_opts)
    return try_drop(helpers, self, player, container, index, pre_taken, drop_opts)
  end
  function host.try_undo_discard(self, player, drop_id)
    return try_undo_discard(helpers, self, player, drop_id)
  end
end

return GroundLootInventory
