local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local BodyScale = require("common.body_scale")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")

local GroundLoot = {}
local ITEMS_CFG = GameCfg.Items
local CONTAINER_IDS = ITEMS_CFG.ContainerId

local function read_pos(pos)
  local ok, vec = EngineRead.read_vec3(pos, "GroundLoot.read_pos")
  if not ok or vec == nil then return nil end
  return vec.x, vec.y, vec.z
end

local function distance(a, b)
  local ax, ay, az = read_pos(a)
  local bx, by, bz = read_pos(b)
  if ax == nil or bx == nil then return math.huge end
  local dx, dy, dz = ax - bx, ay - by, az - bz
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function zone_of(zones, zone_id)
  if type(zones) ~= "table" then return nil end
  if zones[zone_id] ~= nil then return zones[zone_id] end
  for _, zone in ipairs(zones) do
    if type(zone) == "table" and zone.id == zone_id then return zone end
  end
  return nil
end

local function item_kind(item_id)
  local def = type(item_id) == "string" and ITEMS_CFG.Definitions[item_id]
  if type(def) ~= "table" then return nil end
  if def.Container == CONTAINER_IDS.Bait then return "bait" end
  if def.Type == "近战武器" or def.Type == "远程武器" then return "weapon" end
  return "item"
end

local function capacities(tree)
  local level = tree.states.upgrade_level and tree.states.upgrade_level:now() or 0
  if not Number.is_finite_number(level) or level < 0 then level = 0 end
  level = math.floor(level)
  return math.min(ITEMS_CFG.ItemBarSlots, ITEMS_CFG.InitialItemBarSlots + level),
    math.min(ITEMS_CFG.MaxBackpackSlots, ITEMS_CFG.InitialBackpackSlots + level * ITEMS_CFG.BackpackSlotsPerUpgrade)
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

local function can_accept(tree, item_id, count)
  local kind = item_kind(item_id)
  if kind == nil or not Number.is_finite_number(count) or count < 1 or count ~= math.floor(count) then return false end
  if kind == "bait" or kind == "weapon" then return true end
  if count > 1 then return false end
  local bar_cap, pack_cap = capacities(tree)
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

local function grant(tree, spec)
  local kind, count = item_kind(spec.itemId), spec.count or 1
  if kind == "bait" then
    tree:set_bait(bumped(tree.states.bait:now() or {}, spec.itemId, count))
    return true
  elseif kind == "weapon" then
    tree:set_weapons(bumped(tree.states.weapons:now() or {}, spec.itemId, count))
    return true
  elseif kind ~= "item" or count > 1 then
    return false
  end
  local bar_cap, pack_cap = capacities(tree)
  local entry = {
    itemId = spec.itemId, count = 1, containerId = CONTAINER_IDS.ItemBar,
    mult = spec.mult, cooked = spec.cooked, saved = spec.cooked ~= nil and { k = spec.cooked } or nil,
  }
  local bar, ok_bar = put_into(tree.states.item_bar:now() or {}, bar_cap, entry)
  if ok_bar then tree:set_item_bar(bar); return true end
  entry.containerId = CONTAINER_IDS.Backpack
  local pack, ok_pack = put_into(tree.states.backpack:now() or {}, pack_cap, entry)
  if ok_pack then tree:set_backpack(pack); return true end
  return false
end

local function take_slot(tree, container, index)
  local is_pack = container == CONTAINER_IDS.Backpack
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

local function remote_of(env)
  local remote = env.opts.remote
  return (type(remote) == "table" and type(remote.get_re) == "function") and remote or nil
end

local function lookup_tree(env, player)
  return type(env.opts.lookup_tree) == "function" and env.opts.lookup_tree(player) or nil
end

local function save_busy(env, player)
  local save, uid = env.opts.save, player and player.UserId
  if save == nil or uid == nil then return false end
  if type(save.is_paused) == "function" and save:is_paused(uid) then return true end
  local pd = env.opts.player_data
  return pd ~= nil and type(pd.get_data_inst) == "function" and pd:get_data_inst(player) == nil
end

local function persist_player_inventory(env, player, reason)
  local save, uid = env.opts.save, player and player.UserId
  if save == nil or uid == nil or type(save.Save) ~= "function" then return end
  local pd = env.opts.player_data
  local data = pd ~= nil and type(pd.get_data_inst) == "function" and pd:get_data_inst(player) or nil
  if data == nil then
    local tree = lookup_tree(env, player)
    data = tree and tree.data or nil
  end
  if data == nil or not data.inited or type(data.Serialize) ~= "function" then return end
  save:Save(uid, data:Serialize(), reason)
end

local function reply(env, player, payload)
  local remote = remote_of(env)
  if remote == nil then return end
  local event = remote:get_re("LootResult")
  if event and type(event.FireClient) == "function" then event:FireClient(player, payload) end
end

local function build_loot_list(env, full)
  local list = {}
  for _, id in ipairs(env.order) do
    local row = env.records[id]
    if row ~= nil then
      local entry = {
        id = row.id, kind = row.kind, itemId = row.itemId,
        x = row.x, y = row.y, z = row.z,
        zoneId = row.zoneId, spotId = row.spotId, warn = row.warn == true,
      }
      if full then entry.count, entry.mult, entry.cooked = row.count, row.mult, row.cooked end
      list[#list + 1] = entry
    end
  end
  return list
end

local function publish(env)
  local remote = remote_of(env)
  if remote == nil or env.broadcasting then return end
  local payload = { list = build_loot_list(env, true) }
  env.broadcasting = true
  local ok, err = pcall(function() remote:get_re("LootState"):FireAllClients(payload) end)
  env.broadcasting = false
  if not ok then
    local logger = env.opts.logger
    if logger and type(logger.error) == "function" then logger.error("[GroundLoot] LootState 下发失败", err) end
  end
end

local function place_row(env, zone_id, spec)
  if type(spec) ~= "table" or type(spec.itemId) ~= "string" then return nil end
  if spec.Position ~= nil or spec.Count ~= nil or spec.SpotId ~= nil then return nil end
  local count = spec.count == nil and 1 or spec.count
  if not Number.is_finite_number(count) or count < 1 or count ~= math.floor(count) then return nil end
  if spec.spotId ~= nil and type(spec.spotId) ~= "string" then return nil end
  local zone = zone_of(env.zones, zone_id)
  if zone == nil or zone.ground_loot == nil then return nil end
  local x, y, z = read_pos(spec)
  if x == nil then x, y, z = read_pos(spec.position) end
  if x == nil or y == nil or z == nil then return nil end

  env.next_id = env.next_id + 1
  local id = tostring(env.next_id)
  local row = {
    id = id, key = "loot:" .. id, kind = spec.kind or "item", itemId = spec.itemId, count = count,
    mult = spec.mult, cooked = spec.cooked, x = x, y = y, z = z, zoneId = zone_id, spotId = spec.spotId,
    warn = false, recycle_at = nil,
  }
  env.records[id] = row
  env.order[#env.order + 1] = id

  zone.ground_loot:effect(row.key, function(es)
    local unit
    if type(env.create_unit) == "function" then
      local mesh, scale = GameCfg.Loot.ItemMesh, GameCfg.Loot.ItemScale
      if row.kind == "bait" then
        mesh, scale = env.spots_cfg.Mesh, env.spots_cfg.Scale or GameCfg.BaitSpots.Scale
      end
      unit = env.create_unit("WorldUnit", {
        Name = (row.kind == "bait" and "BaitSpot_" or "GroundLoot_") .. row.id,
        Position = Vector3.New(row.x, row.y + GameCfg.Loot.Height, row.z),
        RenderMeshId = mesh, Scale = Vector3.New(scale, scale, scale),
        PhysicsActive = false, GravityEnabled = false, CanCollide = false, Liftable = false,
      })
    end
    row.unit = unit
    es:on_cleanup(function()
      if unit ~= nil then
        EngineRead.destroy_unit(unit, { context = "GroundLoot.cleanup:" .. tostring(row.id), logger = env.opts.logger })
      end
      if env.records[id] == row then
        env.records[id] = nil
        for index, value in ipairs(env.order) do
          if value == id then table.remove(env.order, index); break end
        end
      end
      local spot = row.spotId and env.spot_state[row.spotId]
      if spot and spot.loot_id == id then
        spot.loot_id = nil
        spot.respawn_at = math.floor(env.clock.now()) + env.respawn_sec
      end
    end)
  end)

  local live_count, oldest = 0, nil
  for _, existing_id in ipairs(env.order) do
    local existing = env.records[existing_id]
    if existing and existing.zoneId == zone_id and existing.recycle_at == nil then
      live_count = live_count + 1
      if oldest == nil then oldest = existing end
    end
  end
  if live_count > env.cap and oldest then
    oldest.warn = true
    oldest.recycle_at = math.floor(env.clock.now()) + env.flash_sec
  end
  publish(env)
  return row.id
end

local function spawn_spot(env, spot)
  local state = env.spot_state[spot.Id]
  if state == nil or state.loot_id ~= nil then return nil end
  local zone_id = spot.ZoneId
  if zone_id == nil then
    if type(spot.Position) ~= "table" or spot.Position.x == nil then return nil end
    local first = env.world.zone_list and env.world.zone_list[1]
    zone_id = first and first.id or nil
  end
  if zone_id == nil or zone_of(env.zones, zone_id) == nil then return nil end
  local pos = spot.Position or { x = 0, y = 0, z = 0 }
  local id = place_row(env, zone_id, {
    kind = "bait", itemId = spot.ItemId, count = spot.Count or 1,
    x = pos.x, y = pos.y or 0, z = pos.z, spotId = spot.Id,
  })
  if id ~= nil then state.loot_id, state.respawn_at = id, nil end
  return id
end

local function allow_remote(env, player, channel, skip_cd)
  local tree = lookup_tree(env, player)
  if not env.remote_active or env.world:is_disposed() or not tree or tree:is_disposed() then return false end
  local remote = env.opts.remote
  if not skip_cd and type(remote) == "table" and type(remote.check_recd) == "function"
      and remote:check_recd(player, channel, ITEMS_CFG.ActionCooldownSec) then
    return false
  end
  return true
end

local GroundLootHost = {}

function GroundLootHost.place_ground_item(self, zone_id, spec)
  if self:is_disposed() then return false end
  return place_row(self.ground_loot_env, zone_id, spec or {}) ~= nil
end

function GroundLootHost.place_delivery(self, key, zone_id, spec)
  local env = self.ground_loot_env
  if type(key) ~= "string" or key == "" then return nil, "bad-key" end
  local prior = env.deliveries[key]
  if prior ~= nil then return prior end
  if self:is_disposed() then return nil, "disposed" end
  local id = place_row(env, zone_id, spec or {})
  if id == nil then return nil, "rejected" end
  local receipt = { Id = id }
  env.deliveries[key] = receipt
  return receipt
end

function GroundLootHost.ground_snapshot(self)
  local env = self.ground_loot_env
  local list = {}
  for _, id in ipairs(env.order) do
    local row = env.records[id]
    if row then
      local out = {}
      for k, v in pairs(row) do
        if type(v) ~= "function" then out[k] = v end
      end
      list[#list + 1] = out
    end
  end
  return { list = list }
end

function GroundLootHost.handle_item_bar_action(self, player, payload, skip_cd)
  if type(payload) ~= "table" or (payload.action ~= "Pickup" and payload.action ~= "Drop") then return false end
  if not allow_remote(self.ground_loot_env, player, "ItemBarAction", skip_cd) then return false end
  if payload.action == "Pickup" then return self:try_pickup(player, payload.value) end
  return self:try_drop(player, payload.container, payload.index)
end

function GroundLootHost.handle_loot_request(self, player, skip_cd)
  local env = self.ground_loot_env
  if not allow_remote(env, player, "RequestLoot", skip_cd) then return false end
  local remote = remote_of(env)
  if remote == nil then return false end
  local state = remote:get_re("LootState")
  if state and type(state.FireClient) == "function" then
    state:FireClient(player, { list = build_loot_list(env, false) })
    return true
  end
  return false
end

function GroundLootHost.try_pickup(self, player, loot_id)
  local env = self.ground_loot_env
  if self:is_disposed() then return false, "disposed" end
  if type(loot_id) ~= "string" and type(loot_id) ~= "number" then return false, "bad" end
  local id = tostring(loot_id)
  local row = env.records[id]
  if row == nil then return false, "missing" end
  local tree = lookup_tree(env, player)
  if not player_can_act(tree) then return false, "cannot-act" end
  if save_busy(env, player) then
    reply(env, player, { ok = false, action = "Pickup", id = id, reason = "save-busy" })
    return false, "save-busy"
  end
  local ok_ch, character = EngineRead.read_character(player, "GroundLoot.within_reach")
  if not ok_ch or character == nil then return false, "far" end
  local ok_pos, pos = EngineRead.read_position(character, "GroundLoot.within_reach")
  if not ok_pos or pos == nil then return false, "far" end
  local radius = BodyScale.interaction_radius(character, GameCfg.Loot.PickupRadius) + (GameCfg.Loot.PickupSlack or 0)
  if distance(pos, { x = row.x, y = row.y, z = row.z }) > radius then return false, "far" end
  if not can_accept(tree, row.itemId, row.kind == "bait" and (row.count or 1) or 1) then return false, "full" end

  local committed = false
  SpokeRuntime.batch(function()
    local current = env.records[id]
    if current == nil or not player_can_act(tree) or save_busy(env, player) then return end
    if not can_accept(tree, current.itemId, current.kind == "bait" and (current.count or 1) or 1) then return end
    if not grant(tree, current) then return end
    local zone = zone_of(env.zones, current.zoneId)
    if zone and zone.ground_loot then zone.ground_loot:drop(current.key) end
    committed = env.records[id] == nil
  end)
  if not committed then
    reply(env, player, { ok = false, action = "Pickup", id = id, reason = "rejected" })
    return false, "rejected"
  end
  persist_player_inventory(env, player, "loot:pickup")
  publish(env)
  reply(env, player, { ok = true, action = "Pickup", id = id })
  return true
end

function GroundLootHost.on_carrier_killed(self, killed)
  local env = self.ground_loot_env
  if self:is_disposed() or type(killed) ~= "table" or not EngineRead.is_object(killed.position) then return false end
  local species = GameCfg.Fish[killed.fishId]
  if species == nil then return false end
  local zone_id = killed.zoneId
  if zone_of(env.zones, zone_id) == nil then zone_id = self.zone_list[1] and self.zone_list[1].id end
  if zone_of(env.zones, zone_id) == nil then return false end
  local placed, origin, drops = {}, killed.position, species.Drops
  SpokeRuntime.batch(function()
    if type(drops) ~= "table" then
      local id = place_row(env, zone_id, {
        kind = "item", itemId = killed.fishId, count = 1, mult = killed.mult,
        fishId = killed.fishId, x = origin.x, y = origin.y or 0, z = origin.z,
      })
      if id ~= nil then placed[#placed + 1] = id end
      return
    end
    local total, index = 0, 0
    for _, drop in ipairs(drops) do total = total + (drop.Count or 0) end
    for _, drop in ipairs(drops) do
      for _ = 1, drop.Count or 0 do
        index = index + 1
        local id = place_row(env, zone_id, {
          kind = "item", itemId = drop.ItemId, count = 1, mult = killed.mult, fishId = killed.fishId,
          x = origin.x + (index - (total + 1) / 2) * (GameCfg.Loot.DropSpacing or 1), y = origin.y or 0, z = origin.z,
        })
        if id ~= nil then placed[#placed + 1] = id end
      end
    end
  end)
  return #placed > 0, placed
end

function GroundLootHost.try_drop(self, player, container, index, pre_taken)
  local env = self.ground_loot_env
  if self:is_disposed() then return false, "disposed" end
  local tree = lookup_tree(env, player)
  if not player_can_act(tree) then return false, "cannot-act" end
  if pre_taken == nil and save_busy(env, player) then
    reply(env, player, { ok = false, action = "Drop", index = index, reason = "save-busy" })
    return false, "save-busy"
  end
  local state = container == CONTAINER_IDS.ItemBar and tree.states.item_bar
    or (container == CONTAINER_IDS.Backpack and tree.states.backpack or nil)
  if state == nil or not Number.is_finite_number(index) or index ~= math.floor(index) or index < 1 then
    return false, "bad"
  end
  local entry = (state:now() or {})[index]
  if pre_taken == nil and (type(entry) ~= "table" or (entry.count or 0) <= 0) then return false, "empty" end
  local ok_pos, pos = EngineRead.read_player_position(player, { context = "GroundLoot.try_drop", logger = env.opts.logger })
  local x, y, z = read_pos(ok_pos and pos or nil)
  if x == nil then return false, "no-character" end
  local zone_id = tree.states.zone_id:now()
  if zone_of(env.zones, zone_id) == nil then zone_id = self.zone_list[1] and self.zone_list[1].id end
  if zone_of(env.zones, zone_id) == nil then return false, "no-zone" end

  local dropped = false
  SpokeRuntime.batch(function()
    if not player_can_act(tree) or (pre_taken == nil and save_busy(env, player)) then return end
    local taken = take_slot(tree, container, index) or pre_taken
    if taken == nil then return end
    dropped = place_row(env, zone_id, {
      kind = "item", itemId = taken.itemId, count = taken.count or 1, mult = taken.mult,
      cooked = taken.cooked, x = x + GameCfg.Loot.DropOffset, y = y, z = z,
    }) ~= nil
  end)
  if dropped and pre_taken == nil then persist_player_inventory(env, player, "loot:drop") end
  reply(env, player, { ok = dropped == true, action = "Drop", index = index })
  return dropped
end

function GroundLoot.mount(world, opts)
  opts = type(opts) == "table" and opts or {}
  local scope = assert(opts.scope, "GroundLoot 必须由 SharedWorldTree 根作用域持有")
  local spots_cfg = opts.bait_spots or GameCfg.BaitSpots
  local env = {
    world = world, opts = opts, scope = scope, clock = world.clock, create_unit = opts.create_unit,
    zones = world.zones or {}, spots_cfg = spots_cfg, cap = GameCfg.Loot.PerZoneCap,
    flash_sec = GameCfg.Loot.FlashBeforeRecycleSec,
    respawn_sec = spots_cfg.RespawnSec or GameCfg.BaitSpots.RespawnSec,
    records = {}, order = {}, spot_state = {}, next_id = 0, broadcasting = false,
    deliveries = {}, remote_active = false,
  }
  world.ground_loot_env = env
  for name, method in pairs(GroundLootHost) do world[name] = method end

  if env.spots_cfg.Enabled ~= false then
    for _, spot in ipairs(env.spots_cfg.Spots or {}) do
      if type(spot) == "table" and type(spot.Id) == "string" then
        env.spot_state[spot.Id] = { cfg = spot, loot_id = nil, respawn_at = nil }
        spawn_spot(env, spot)
      end
    end
  end

  scope:effect("GroundLootClock", function(es)
    es:subscribe(env.clock.on_second, function()
      local sec, expired = math.floor(env.clock.now()), {}
      for _, id in ipairs(env.order) do
        local row = env.records[id]
        if row and row.recycle_at ~= nil and sec >= row.recycle_at then expired[#expired + 1] = id end
      end
      for _, id in ipairs(expired) do
        local row = env.records[id]
        local zone = row and zone_of(env.zones, row.zoneId)
        if row and zone and zone.ground_loot then zone.ground_loot:drop(row.key) end
      end
      for _, state in pairs(env.spot_state) do
        if state.loot_id == nil and state.respawn_at ~= nil and sec >= state.respawn_at then spawn_spot(env, state.cfg) end
      end
      if #expired > 0 then publish(env) end
    end)
  end)

  scope:effect("GroundLootRemote", function(es)
    env.remote_active = true
    es:on_cleanup(function() env.remote_active = false end)
  end)
  return world
end

return GroundLoot