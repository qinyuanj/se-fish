local EngineRead = require("common.host.engine_read")
local InventoryStack = require("common.rules.inventory_stack")
local Number = require("common.rules.number")
local BodyRead = require("server.host.body_read")
local Spoke = require("common.packages.spoke.api")
local GroundLootSlots = require("server.gameplay.shared.ground_loot.slots")
local GroundLootUndo = require("server.gameplay.shared.ground_loot.undo")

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
  local tree = helpers.lookup_tree(env, player)
  local pd = env.opts.player_data
  local data = pd ~= nil and type(pd.get_data_inst) == "function" and pd:get_data_inst(player) or nil
  if data == nil then
    data = tree and tree.data or nil
  end
  if data == nil or not data.inited or type(data.serialize) ~= "function" then return end
  -- 外层 Spoke batch/trigger 未退出时 reaction 尚未 flush，序列化前显式落入最新状态
  if tree ~= nil and type(tree.flush_to_data) == "function" then
    tree:flush_to_data(true)
  end
  save:save(uid, data:serialize(), reason)
end

local function is_undoing(env, id)
  local undo = env.undo_records and env.undo_records[id] or nil
  return undo ~= nil and undo.undoing == true
end

local function try_pickup(helpers, self, player, loot_id)
  local env, game_cfg = self.ground_loot_env, helpers.game_cfg
  local items_cfg, loot_cfg = game_cfg.Items, game_cfg.Loot
  if self:is_disposed() then return false, "disposed" end
  if type(loot_id) ~= "string" and type(loot_id) ~= "number" then return false, "bad" end
  local id = tostring(loot_id)
  local row = env.records[id]
  if row == nil then return false, "missing" end
  if is_undoing(env, id) then return false, "busy" end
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
  local radius = BodyRead.interaction_radius(character, loot_cfg.PickupRadius) + (loot_cfg.PickupSlack or 0)
  if distance(helpers.read_pos, pos, { x = row.x, y = row.y, z = row.z }) > radius then return false, "far" end
  if not GroundLootSlots.can_accept(items_cfg, tree, row.itemId, row.count or 1, row) then
    helpers.reply(env, player, { ok = false, action = "Pickup", id = id, reason = "full" })
    return false, "full"
  end

  local committed = false
  Spoke.batch(function()
    local current = env.records[id]
    if current == nil or is_undoing(env, id) or not player_can_act(tree) or save_busy(env, player) then return end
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
  helpers.reply(env, player, {
    ok = true,
    action = "Pickup",
    id = id,
    itemId = row.itemId,
    count = row.count or 1,
  })
  return true
end

local function collect_pickup_candidates(helpers, env, pos, radius, ids)
  local candidates = {}
  if ids ~= nil then
    if type(ids) ~= "table" then return nil, "bad" end
    local seen = {}
    for _, raw_id in ipairs(ids) do
      if type(raw_id) == "string" or type(raw_id) == "number" then
        local id = tostring(raw_id)
        if not seen[id] then
          seen[id] = true
          local row = env.records[id]
          if row ~= nil and not is_undoing(env, id) then
            local dist = distance(helpers.read_pos, pos, { x = row.x, y = row.y, z = row.z })
            if dist <= radius then
              candidates[#candidates + 1] = { id = id, dist = dist, order = #candidates + 1 }
            end
          end
        end
      end
    end
    return candidates, nil
  end
  for order_idx, id in ipairs(env.order) do
    local row = env.records[id]
    if row ~= nil and not is_undoing(env, id) then
      local dist = distance(helpers.read_pos, pos, { x = row.x, y = row.y, z = row.z })
      if dist <= radius then
        candidates[#candidates + 1] = { id = id, dist = dist, order = order_idx }
      end
    end
  end
  table.sort(candidates, function(a, b)
    if a.dist ~= b.dist then return a.dist < b.dist end
    return a.order < b.order
  end)
  return candidates, nil
end

local function try_pickup_all(helpers, self, player, ids)
  local env, game_cfg = self.ground_loot_env, helpers.game_cfg
  local items_cfg, loot_cfg = game_cfg.Items, game_cfg.Loot
  local function fail(reason)
    helpers.reply(env, player, {
      ok = false, action = "PickupAll", reason = reason, pickedCount = 0, items = {},
    })
    return false, reason
  end
  if self:is_disposed() then return fail("disposed") end
  local tree = helpers.lookup_tree(env, player)
  if not player_can_act(tree) then return fail("cannot-act") end
  if save_busy(env, player) then return fail("save-busy") end
  local ok_ch, character = EngineRead.read_character(player, "GroundLoot.within_reach")
  if not ok_ch or character == nil then return fail("far") end
  local ok_pos, pos = EngineRead.read_position(character, "GroundLoot.within_reach")
  if not ok_pos or pos == nil then return fail("far") end
  local radius = BodyRead.interaction_radius(character, loot_cfg.PickupRadius) + (loot_cfg.PickupSlack or 0)
  local candidates, collect_err = collect_pickup_candidates(helpers, env, pos, radius, ids)
  if candidates == nil then return fail(collect_err or "bad") end
  if #candidates == 0 then return fail("empty") end

  local picked_rows = {}
  local any_full = false
  Spoke.batch(function()
    if not player_can_act(tree) or save_busy(env, player) then return end
    for _, cand in ipairs(candidates) do
      local id = cand.id
      local current = env.records[id]
      if current ~= nil and not is_undoing(env, id) then
        if GroundLootSlots.can_accept(items_cfg, tree, current.itemId, current.count or 1, current) then
          if GroundLootSlots.grant(items_cfg, tree, current) then
            local zone = helpers.zone_of(env.zones, current.zoneId)
            if zone and zone.ground_loot then zone.ground_loot:drop(current.key) end
            if env.records[id] == nil then
              picked_rows[#picked_rows + 1] = current
              local undo = env.undo_records and env.undo_records[id] or nil
              if undo ~= nil then
                undo.picked_up = true
                undo.picked_up_by = player.UserId
              end
            end
          end
        else
          any_full = true
        end
      end
    end
  end)

  if #picked_rows == 0 then
    return fail(any_full and "full" or "rejected")
  end
  persist_player_inventory(helpers, env, player, "loot:pickup_all")
  local aggregated, index_by_item, picked_ids, total_count = {}, {}, {}, 0
  for _, row in ipairs(picked_rows) do
    local cnt = row.count or 1
    total_count = total_count + cnt
    picked_ids[#picked_ids + 1] = row.id
    local idx = index_by_item[row.itemId]
    if idx == nil then
      idx = #aggregated + 1
      index_by_item[row.itemId] = idx
      aggregated[idx] = { itemId = row.itemId, count = cnt }
    else
      aggregated[idx].count = aggregated[idx].count + cnt
    end
    if row.kind == "bait" and tree.quest then
      tree.quest:notify("PickBait", player, {
        itemId = row.itemId,
        count = cnt,
        eventId = "loot:" .. row.id,
      })
    end
  end
  helpers.publish(env)
  local payload = {
    ok = true,
    action = "PickupAll",
    items = aggregated,
    pickedCount = #picked_rows,
    totalCount = total_count,
    ids = picked_ids,
    partial = any_full == true,
  }
  helpers.reply(env, player, payload)
  return true, payload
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

local function try_drop_counted(helpers, self, player, tree, container, item_id)
  local env, game_cfg = self.ground_loot_env, helpers.game_cfg
  local items_cfg, loot_cfg = game_cfg.Items, game_cfg.Loot
  if type(item_id) ~= "string" or item_id == "" then return false, "bad" end
  local is_bait = container == items_cfg.ContainerId.Bait
  local expected_kind = is_bait and "bait" or "weapon"
  if GroundLootSlots.item_kind(items_cfg, item_id) ~= expected_kind then return false, "bad" end
  local state = is_bait and tree.states.bait or tree.states.weapons
  local current = state and state:now() or {}
  local have = current[item_id] or 0
  if type(have) ~= "number" or have < 1 then return false, "empty" end
  local ok_pos, pos = EngineRead.read_player_position(player, { context = "GroundLoot.try_drop_counted", logger = env.opts.logger })
  local x, y, z = helpers.read_pos(ok_pos and pos or nil)
  if x == nil then return false, "no-character" end
  local zone_id = tree.states.zone_id:now()
  if helpers.zone_of(env.zones, zone_id) == nil then zone_id = self.zone_list[1] and self.zone_list[1].id end
  if helpers.zone_of(env.zones, zone_id) == nil then return false, "no-zone" end

  local drop_id = nil
  Spoke.batch(function()
    if not player_can_act(tree) or save_busy(env, player) then return end
    local updated = {}
    for k, v in pairs(current) do updated[k] = v end
    local remaining = have - 1
    updated[item_id] = remaining > 0 and remaining or nil
    local prev_bait = is_bait and tree.states.selected_bait and tree.states.selected_bait:now() or nil
    local prev_weap = (not is_bait) and tree.states.selected_weapon and tree.states.selected_weapon:now() or nil
    local prev_held = (not is_bait) and tree.states.held and tree.states.held:now() or nil
    if is_bait then
      tree:set_bait(updated)
      if remaining <= 0 and prev_bait == item_id then tree:set_selected_bait(nil) end
    else
      tree:set_weapons(updated)
      if remaining <= 0 then
        if prev_weap == item_id then tree:set_selected_weapon(nil) end
        if type(prev_held) == "table" and prev_held.kind == "weapon" and prev_held.id == item_id then
          tree:set_held(nil)
        end
      end
    end
    drop_id = helpers.place_row(env, zone_id, {
      kind = is_bait and "bait" or "item", itemId = item_id, count = 1,
      x = x + loot_cfg.DropOffset, y = y, z = z,
    })
    if drop_id == nil then
      if is_bait then
        tree:set_bait(current)
        if prev_bait == item_id then tree:set_selected_bait(prev_bait) end
      else
        tree:set_weapons(current)
        if prev_weap == item_id then tree:set_selected_weapon(prev_weap) end
        if type(prev_held) == "table" and prev_held.kind == "weapon" and prev_held.id == item_id then
          tree:set_held(prev_held)
        end
      end
    end
  end)
  if drop_id == nil then
    helpers.reply(env, player, { ok = false, action = "Drop", item_id = item_id, reason = "place-failed" })
    return false, "place-failed"
  end
  persist_player_inventory(helpers, env, player, "loot:drop")
  local item_name = GroundLootSlots.display_name(items_cfg, item_id)
  helpers.reply(env, player, {
    ok = true, action = "Drop", drop_id = drop_id, item_id = item_id,
    item_name = item_name, count = 1, container = container,
  })
  return true, { drop_id = drop_id, item_id = item_id, count = 1, container = container }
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
  if pre_taken == nil and (container == items_cfg.ContainerId.Bait or container == "weapon" or container == "weapons") then
    return try_drop_counted(helpers, self, player, tree, container, index)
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
  Spoke.batch(function()
    if not player_can_act(tree) or (pre_taken == nil and save_busy(env, player)) then return end
    local prev_items, prev_selected, prev_held
    if pre_taken == nil then
      prev_items = state:now()
      prev_selected = tree.states.selected_slot and tree.states.selected_slot:now() or nil
      prev_held = tree.states.held and tree.states.held:now() or nil
    end
    local taken = pre_taken or GroundLootSlots.take_slot(items_cfg, tree, container_id, index, drop_count)
    if taken == nil then return end
    drop_id = helpers.place_row(env, zone_id, {
      kind = "item", itemId = taken.itemId, count = taken.count or 1, mult = taken.mult,
      cooked = taken.cooked, x = x + loot_cfg.DropOffset, y = y, z = z,
    })
    if drop_id ~= nil then
      dropped_spec = taken
    elseif pre_taken == nil then
      -- 地面落点失败时回滚已扣除的容器格位与选中/手持状态，杜绝吞物
      if container_id == container_ids.Backpack then
        tree:set_backpack(prev_items or {})
      else
        tree:set_item_bar(prev_items or {})
        tree:set_selected_slot(prev_selected)
        tree:set_held(prev_held)
      end
    end
  end)
  if drop_id == nil or dropped_spec == nil then
    helpers.reply(env, player, { ok = false, action = "Drop", index = index, slot = index, reason = "place-failed" })
    return false, "place-failed"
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

function GroundLootInventory.install(host, helpers)
  for _, key in ipairs({ "read_pos", "zone_of", "lookup_tree", "reply", "publish", "place_row" }) do
    assert(type(helpers[key]) == "function", "GroundLootInventory.install: 缺少 " .. key)
  end
  assert(type(helpers.game_cfg) == "table", "GroundLootInventory.install: 缺少 game_cfg")
  local undo_helpers = {
    zone_of = helpers.zone_of,
    lookup_tree = helpers.lookup_tree,
    reply = helpers.reply,
    reply_item_bar = helpers.reply_item_bar,
    publish = helpers.publish,
    game_cfg = helpers.game_cfg,
    player_can_act = player_can_act,
    save_busy = save_busy,
    persist_player_inventory = function(env, player, reason)
      persist_player_inventory(helpers, env, player, reason)
    end,
  }
  function host.try_pickup(self, player, loot_id)
    return try_pickup(helpers, self, player, loot_id)
  end
  function host.try_pickup_all(self, player, ids)
    return try_pickup_all(helpers, self, player, ids)
  end
  function host.try_drop(self, player, container, index, pre_taken, drop_opts)
    return try_drop(helpers, self, player, container, index, pre_taken, drop_opts)
  end
  function host.begin_undo_discard(self, player, drop_id)
    return GroundLootUndo.begin_undo_discard(undo_helpers, self, player, drop_id)
  end
  function host.abort_undo_discard(self, player, drop_id, reason, message)
    return GroundLootUndo.abort_undo_discard(undo_helpers, self, player, drop_id, reason, message)
  end
  function host.commit_undo_discard(self, player, drop_id, placed_container, placed_slot)
    return GroundLootUndo.commit_undo_discard(undo_helpers, self, player, drop_id, placed_container, placed_slot)
  end
  function host.try_undo_discard(self, player, drop_id)
    return GroundLootUndo.try_undo_discard(undo_helpers, self, player, drop_id)
  end
end

return GroundLootInventory
