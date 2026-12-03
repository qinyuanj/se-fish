local EngineRead = require("common.engine_read")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local Protocol = require("common.protocol")
local Spoke = require("common.packages.spoke.api")
local GroundLootInventory = require("server.gameplay.ground_loot_inventory")

local GroundLoot = {}

local function has_explicit_bait_visual(item_id, species, item_def)
  if FishCustomAssets.get_species_asset(species or item_id) ~= nil then return true end
  local visual = type(item_def) == "table" and item_def.Visual or nil
  if type(visual) ~= "table" or type(visual.Mesh) ~= "string" or visual.Mesh == "" then return false end
  local bait_cat = GameCfg.PlaceholderAssets and GameCfg.PlaceholderAssets.Categories
    and GameCfg.PlaceholderAssets.Categories["鱼饵"]
  return visual ~= bait_cat
end

local function build_loot_unit_props(env, row)
  local species = GameCfg.Fish[row.itemId]
  local item_def = GameCfg.Items.Definitions[row.itemId]
  local visual = FishCustomAssets.resolve_context_visual(row.itemId, species, item_def, "ground", row.mult)
  local mesh, scale_vec, color, rot
  if row.kind == "bait" and not has_explicit_bait_visual(row.itemId, species, item_def) then
    local s = env.spots_cfg.Scale or GameCfg.BaitSpots.Scale
    mesh = env.spots_cfg.Mesh or GameCfg.BaitSpots.Mesh or visual.mesh
    scale_vec = Vector3.New(s, s, s)
  else
    mesh = visual.mesh
    scale_vec = Vector3.New(visual.sx, visual.sy, visual.sz)
    rot = EngineRead.make_yaw_rotation(visual.yaw_offset)
    if not visual.is_custom then color = EngineRead.make_color(visual.color) end
  end
  local props = {
    Name = (row.kind == "bait" and "BaitSpot_" or "GroundLoot_") .. row.id,
    Position = Vector3.New(row.x, row.y + GameCfg.Loot.Height, row.z),
    RenderMeshId = mesh,
    Scale = scale_vec,
    PhysicsActive = false, GravityEnabled = false, CanCollide = false, Liftable = false,
  }
  if rot ~= nil then props.Rotation = rot end
  if color ~= nil then props.ModelColor1 = color end
  return props
end

local function read_pos(pos)
  local ok, vec = EngineRead.read_vec3(pos, "GroundLoot.read_pos")
  if not ok or vec == nil then return nil end
  return vec.x, vec.y, vec.z
end

local function zone_of(zones, zone_id)
  if type(zones) ~= "table" then return nil end
  if zones[zone_id] ~= nil then return zones[zone_id] end
  for _, zone in ipairs(zones) do
    if type(zone) == "table" and zone.id == zone_id then return zone end
  end
  return nil
end

local function remote_of(env)
  local remote = env.opts.remote
  return (type(remote) == "table" and type(remote.get_re) == "function") and remote or nil
end

local function lookup_tree(env, player)
  return type(env.opts.lookup_tree) == "function" and env.opts.lookup_tree(player) or nil
end

local function reply(env, player, payload)
  local remote = remote_of(env)
  if remote == nil then return end
  local event = remote:get_re(Protocol.S2C.LootResult)
  if event and type(event.FireClient) == "function" then event:FireClient(player, payload) end
end

local function reply_item_bar(env, player, payload)
  local remote = remote_of(env)
  if remote == nil then return end
  local event = remote:get_re(Protocol.S2C.ItemBarResult)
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
  env.state_seq = (env.state_seq or 0) + 1
  local payload = { seq = env.state_seq, list = build_loot_list(env, true) }
  env.broadcasting = true
  local ok, err = pcall(function() remote:get_re(Protocol.S2C.LootState):FireAllClients(payload) end)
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
    local unit, prime_vfx
    if type(env.create_unit) == "function" then
      local props = build_loot_unit_props(env, row)
      unit = env.create_unit("WorldUnit", props)
      if row.kind ~= "bait" and FishCustomAssets.should_attach_prime_vfx(row.itemId, GameCfg.Fish) then
        local ps = props.Scale
        local vfx_scale = FishCustomAssets.resolve_prime_vfx_scale("ground", ps and ps.x, ps and ps.y, ps and ps.z)
        local vfx_props = FishCustomAssets.build_prime_vfx_props(
          "GroundPrimeVfx_" .. tostring(row.id),
          props.Position,
          vfx_scale
        )
        local vs = vfx_props.Scale
        vfx_props.Scale = Vector3.New(vs.x, vs.y, vs.z)
        local vfx_ok, vfx_or_err = pcall(env.create_unit, "EffectUnit", vfx_props)
        if vfx_ok and vfx_or_err then
          prime_vfx = vfx_or_err
        elseif not vfx_ok then
          local logger = env.opts.logger
          if logger and type(logger.error) == "function" then
            logger.error("[GroundLoot] 极品金色特效创建失败", row.id, vfx_or_err)
          end
        end
      end
    end
    row.unit = unit
    row.prime_vfx = prime_vfx
    es:on_cleanup(function()
      local vfx = row.prime_vfx
      row.prime_vfx = nil
      if vfx ~= nil then
        pcall(EngineRead.destroy_unit, vfx, { context = "GroundLoot.cleanup_vfx:" .. tostring(row.id), logger = env.opts.logger })
      end
      if unit ~= nil then
        pcall(EngineRead.destroy_unit, unit, { context = "GroundLoot.cleanup:" .. tostring(row.id), logger = env.opts.logger })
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
  if not env.remote_active or env.world:is_disposed() or not tree or tree:is_disposed() then
    return false, "unavailable"
  end
  local remote = env.opts.remote
  if not skip_cd and type(remote) == "table" and type(remote.check_recd) == "function"
      and remote:check_recd(player, channel, GameCfg.Items.ActionCooldownSec) then
    return false, "cooldown"
  end
  return true, nil
end

local GroundLootHost = {}

GroundLootInventory.install(GroundLootHost, {
  read_pos = read_pos, zone_of = zone_of, lookup_tree = lookup_tree,
  reply = reply, reply_item_bar = reply_item_bar, publish = publish, place_row = place_row, game_cfg = GameCfg,
})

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
  if type(payload) ~= "table" then return false end
  local action = payload.action
  if action ~= "Pickup" and action ~= "PickupAll" and action ~= "Drop" and action ~= "UndoDiscard" then return false end
  local allowed, reason = allow_remote(self.ground_loot_env, player, Protocol.C2S.ItemBarAction, skip_cd)
  if not allowed then
    if action == "UndoDiscard" then
      local fail = {
        ok = false, action = "UndoDiscard", drop_id = payload.drop_id,
        reason = reason or "unavailable",
        message = reason == "cooldown" and "操作过快，请稍后再试" or "当前无法撤销丢弃",
      }
      reply(self.ground_loot_env, player, fail)
      reply_item_bar(self.ground_loot_env, player, fail)
    elseif action == "PickupAll" then
      reply(self.ground_loot_env, player, {
        ok = false, action = "PickupAll", reason = reason or "unavailable", pickedCount = 0, items = {},
      })
    end
    return false
  end
  if action == "Pickup" then return self:try_pickup(player, payload.value) end
  if action == "PickupAll" then return self:try_pickup_all(player, payload.ids) end
  if action == "UndoDiscard" then return self:try_undo_discard(player, payload.drop_id) end
  local index = payload.index ~= nil and payload.index or payload.slot
  return self:try_drop(player, payload.container, index, nil, { count = payload.count, all = payload.all })
end

function GroundLootHost.clear_player_undo(self, user_id)
  local env = self.ground_loot_env
  if not env or not env.undo_records or user_id == nil then return end
  for drop_id, rec in pairs(env.undo_records) do
    if rec.user_id == user_id then env.undo_records[drop_id] = nil end
  end
end

function GroundLootHost.handle_loot_request(self, player, skip_cd)
  local env = self.ground_loot_env
  if not allow_remote(env, player, Protocol.C2S.RequestLoot, skip_cd) then return false end
  local remote = remote_of(env)
  if remote == nil then return false end
  local state = remote:get_re(Protocol.S2C.LootState)
  if state and type(state.FireClient) == "function" then
    env.state_seq = (env.state_seq or 0) + 1
    state:FireClient(player, { seq = env.state_seq, list = build_loot_list(env, false) })
    return true
  end
  return false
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
  Spoke.batch(function()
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

function GroundLoot.mount(world, opts)
  opts = type(opts) == "table" and opts or {}
  local scope = assert(opts.scope, "GroundLoot 必须由 SharedWorldTree 根作用域持有")
  local spots_cfg = opts.bait_spots or GameCfg.BaitSpots
  local env = {
    world = world, opts = opts, scope = scope, clock = world.clock, create_unit = opts.create_unit,
    zones = world.zones or {}, spots_cfg = spots_cfg, zone_snapshot = opts.zone_snapshot,
    cap = GameCfg.Loot.PerZoneCap,
    flash_sec = GameCfg.Loot.FlashBeforeRecycleSec,
    respawn_sec = spots_cfg.RespawnSec or GameCfg.BaitSpots.RespawnSec,
    records = {}, order = {}, spot_state = {}, next_id = 0, state_seq = 0, broadcasting = false,
    deliveries = {}, remote_active = false,
    undo_records = {}, undo_sec = Number.is_finite_number(opts.undo_sec) and opts.undo_sec or 5,
  }
  world.ground_loot_env = env
  for name, method in pairs(GroundLootHost) do world[name] = method end

  if env.spots_cfg.Enabled ~= false then
    local spots = opts.bait_spots and opts.bait_spots.Spots or nil
    if type(spots) ~= "table" and type(env.zone_snapshot) == "table" then
      spots = env.zone_snapshot.BaitSpots
    end
    spots = spots or env.spots_cfg.Spots
    for _, spot in ipairs(spots or {}) do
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
      local now = env.clock.now()
      for drop_id, rec in pairs(env.undo_records) do
        if now > rec.expires_at then env.undo_records[drop_id] = nil end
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
