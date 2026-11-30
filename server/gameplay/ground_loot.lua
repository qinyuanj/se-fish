local EngineRead = require("common.engine_read")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local GroundLootInventory = require("server.gameplay.ground_loot_inventory")

local GroundLoot = {}

local function make_color(rgba)
  if type(rgba) ~= "table" then return nil end
  local color_ctor = rawget(_G, "Color")
  if type(color_ctor) == "table" and type(color_ctor.New) == "function" then
    return color_ctor.New(rgba[1], rgba[2], rgba[3], rgba[4])
  end
  return nil
end

local function clamp_scale(value, max_scale)
  if not Number.is_finite_number(value) or value <= 0 then return max_scale end
  if value > max_scale then return max_scale end
  return value
end

local function species_body_factor(species)
  local weight = species and species.BaseWeight
  if not Number.is_finite_number(weight) or weight <= 10 then return 1 end
  return 1 + math.log(weight / 10, 10) * 0.5
end

local function resolve_custom_scale(entry, species, mult, default_scale, max_scale)
  local base = (entry and Number.is_finite_number(entry.GroundScale) and entry.GroundScale > 0)
    and entry.GroundScale or default_scale
  local m = (Number.is_finite_number(mult) and mult > 0) and mult or 1
  local factor = base * m * species_body_factor(species)
  local cal = entry and entry.Calibration and entry.Calibration.Scale
  if type(cal) == "table" then
    return Vector3.New(
      clamp_scale(factor * (Number.is_finite_number(cal.x) and cal.x > 0 and cal.x or 1), max_scale),
      clamp_scale(factor * (Number.is_finite_number(cal.y) and cal.y > 0 and cal.y or 1), max_scale),
      clamp_scale(factor * (Number.is_finite_number(cal.z) and cal.z > 0 and cal.z or 1), max_scale)
    )
  end
  local cal_n = (Number.is_finite_number(cal) and cal > 0) and cal or 1
  local s = clamp_scale(factor * cal_n, max_scale)
  return Vector3.New(s, s, s)
end

local function build_loot_unit_props(env, row)
  local mesh, scale_vec, color
  if row.kind == "bait" then
    local s = env.spots_cfg.Scale or GameCfg.BaitSpots.Scale
    mesh = env.spots_cfg.Mesh
    scale_vec = Vector3.New(s, s, s)
  else
    local species = GameCfg.Fish[row.itemId]
    ---@cast species table<string, any>?
    local custom = species and FishCustomAssets.get_species_asset(row.itemId) or nil
    if custom then
      mesh = custom.Mesh
      scale_vec = resolve_custom_scale(
        custom, species, row.mult,
        FishCustomAssets.Scale.GroundScale, FishCustomAssets.Scale.GroundMaxScale
      )
    elseif species then
      local s = GameCfg.Loot.ItemScale
      mesh = FishCustomAssets.resolve_mesh(species) or GameCfg.Loot.ItemMesh
      scale_vec = Vector3.New(s, s, s)
      color = make_color(species.VisualColor)
    else
      local s = GameCfg.Loot.ItemScale
      mesh = GameCfg.Loot.ItemMesh
      scale_vec = Vector3.New(s, s, s)
    end
  end
  local props = {
    Name = (row.kind == "bait" and "BaitSpot_" or "GroundLoot_") .. row.id,
    Position = Vector3.New(row.x, row.y + GameCfg.Loot.Height, row.z),
    RenderMeshId = mesh,
    Scale = scale_vec,
    PhysicsActive = false, GravityEnabled = false, CanCollide = false, Liftable = false,
  }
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
    local unit, prime_vfx
    if type(env.create_unit) == "function" then
      local props = build_loot_unit_props(env, row)
      unit = env.create_unit("WorldUnit", props)
      if row.kind ~= "bait" and FishCustomAssets.should_attach_prime_vfx(row.itemId, GameCfg.Fish) then
        local vfx_props = FishCustomAssets.build_prime_vfx_props(
          "GroundPrimeVfx_" .. tostring(row.id),
          props.Position,
          FishCustomAssets.PrimeVfx.GroundScale
        )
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
  if not env.remote_active or env.world:is_disposed() or not tree or tree:is_disposed() then return false end
  local remote = env.opts.remote
  if not skip_cd and type(remote) == "table" and type(remote.check_recd) == "function"
      and remote:check_recd(player, channel, GameCfg.Items.ActionCooldownSec) then
    return false
  end
  return true
end

local GroundLootHost = {}

GroundLootInventory.install(GroundLootHost, {
  read_pos = read_pos, zone_of = zone_of, lookup_tree = lookup_tree,
  reply = reply, publish = publish, place_row = place_row, game_cfg = GameCfg,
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
