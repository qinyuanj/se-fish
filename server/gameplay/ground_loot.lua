local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local BodyScale = require("common.body_scale")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")

local GroundLoot = {}
local ITEMS_CFG = GameCfg.Items
local CONTAINER_IDS = ITEMS_CFG.ContainerId

local function copy_row(row)
  local out = {}
  for k, v in pairs(row) do
    if type(v) ~= "function" then out[k] = v end
  end
  return out
end

local function vec3(x, y, z)
  return Vector3.New(x, y, z)
end

-- 统一经 EngineRead 读取三维坐标，区分缺失、销毁与异常。
local function read_pos(pos)
  local ok, vec = EngineRead.read_vec3(pos, "GroundLoot.read_pos")
  if not ok or vec == nil then
    return nil
  end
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
  local definition = type(item_id) == "string" and ITEMS_CFG.Definitions[item_id]
  if type(definition) ~= "table" then return nil end
  if definition.Container == CONTAINER_IDS.Bait then return "bait" end
  if definition.Type == "近战武器" or definition.Type == "远程武器" then return "weapon" end
  return "item"
end

-- 槽位条目是否已占格：数字键、表条目、数量为正，三者同时成立才算占用。
local function slot_taken(index, entry)
  return type(index) == "number" and type(entry) == "table" and (entry.count or 0) > 0
end

local function occupied(items, capacity)
  local free = 0
  local used = {}
  for index, entry in pairs(type(items) == "table" and items or {}) do
    if slot_taken(index, entry) then
      used[index] = true
    end
  end
  for index = 1, capacity do
    if not used[index] then free = free + 1 end
  end
  return free
end

local function capacities(tree)
  local level = tree.states.upgrade_level and tree.states.upgrade_level:now() or 0
  if not Number.is_finite_number(level) or level < 0 then level = 0 end
  level = math.floor(level)
  local bar = math.min(ITEMS_CFG.ItemBarSlots, ITEMS_CFG.InitialItemBarSlots + level)
  local pack = math.min(ITEMS_CFG.MaxBackpackSlots, ITEMS_CFG.InitialBackpackSlots + level * ITEMS_CFG.BackpackSlotsPerUpgrade)
  return bar, pack
end

local function can_accept(tree, item_id, count)
  local kind = item_kind(item_id)
  if kind == nil or not Number.is_finite_number(count) or count < 1 or count ~= math.floor(count) then
    return false
  end
  if kind == "bait" or kind == "weapon" then return true end
  if count > 1 then return false end
  local bar_cap, pack_cap = capacities(tree)
  local free = occupied(tree.states.item_bar:now(), bar_cap) + occupied(tree.states.backpack:now(), pack_cap)
  return free >= 1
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

-- 复制「itemId -> 数量」映射并累加一份。
local function bumped(src, item_id, count)
  local out = {}
  for key, amount in pairs(src) do out[key] = amount end
  out[item_id] = (out[item_id] or 0) + count
  return out
end

local function grant_bait(tree, spec, count)
  tree:set_bait(bumped(tree.states.bait:now() or {}, spec.itemId, count))
  return true
end

local function grant_weapon(tree, spec, count)
  tree:set_weapons(bumped(tree.states.weapons:now() or {}, spec.itemId, count))
  return true
end

-- 单份道具入栏：优先快捷栏，满了退背包。
local function grant_item(tree, spec)
  local bar_cap, pack_cap = capacities(tree)
  local entry = {
    itemId = spec.itemId,
    count = 1,
    containerId = CONTAINER_IDS.ItemBar,
    mult = spec.mult,
    cooked = spec.cooked,
    saved = spec.cooked ~= nil and { k = spec.cooked } or nil,
  }
  local bar, ok_bar = put_into(tree.states.item_bar:now() or {}, bar_cap, entry)
  if ok_bar then
    tree:set_item_bar(bar)
    return true
  end
  entry.containerId = CONTAINER_IDS.Backpack
  local pack, ok_pack = put_into(tree.states.backpack:now() or {}, pack_cap, entry)
  if ok_pack then
    tree:set_backpack(pack)
    return true
  end
  return false
end

local function grant(tree, spec)
  local kind = item_kind(spec.itemId)
  local count = spec.count or 1
  if kind == "bait" then return grant_bait(tree, spec, count) end
  if kind == "weapon" then return grant_weapon(tree, spec, count) end
  if kind ~= "item" or count > 1 then return false end
  return grant_item(tree, spec)
end

local function slot_entry(source, index)
  local entry = source[index]
  if type(entry) ~= "table" then return nil end
  if (entry.count or 0) <= 0 then return nil end
  if type(entry.itemId) ~= "string" then return nil end
  return entry
end

local function without_slot(source, index)
  local next_items = {}
  for slot, value in pairs(source) do
    if slot ~= index then next_items[slot] = value end
  end
  return next_items
end

-- 清掉指向被取走槽位的选中态与手持态。
local function clear_slot_refs(tree, index)
  if tree.states.selected_slot:now() == index then tree:set_selected_slot(nil) end
  local held = tree.states.held:now()
  if type(held) == "table" and held.kind == "slot" and held.slot == index then
    tree:set_held(nil)
  end
end

local function take_slot(tree, container, index)
  local is_pack = container == CONTAINER_IDS.Backpack
  local state = is_pack and tree.states.backpack or tree.states.item_bar
  local source = state:now() or {}
  local entry = slot_entry(source, index)
  if entry == nil then return nil end
  local next_items = without_slot(source, index)
  if is_pack then
    tree:set_backpack(next_items)
  else
    tree:set_item_bar(next_items)
    clear_slot_refs(tree, index)
  end
  return {
    itemId = entry.itemId,
    count = entry.count or 1,
    mult = entry.mult,
    cooked = entry.cooked,
    kind = "item",
  }
end

local function player_can_act(tree)
  return tree ~= nil and tree.memos and tree.memos.can_act and tree.memos.can_act:now() == true
end

local function within_reach(player, position)
  local ok_ch, character = EngineRead.read_character(player, "GroundLoot.within_reach")
  if not ok_ch or character == nil then return false end
  local ok_pos, pos = EngineRead.read_position(character, "GroundLoot.within_reach")
  if not ok_pos or pos == nil then return false end
  local radius = BodyScale.interaction_radius(character, GameCfg.Loot.PickupRadius) + (GameCfg.Loot.PickupSlack or 0)
  return distance(pos, position) <= radius
end

-- 战利品句柄的内部行为：self 是挂载句柄（即 world），依赖统一从 self.ground_loot_env 读取。
local GroundLootBehavior = {}

-- 对外方法表：mount 时整体装到 world 上，方法名与签名沿用拆分前的 world 方法。
local GroundLootHost = {}

-- 取远程连接：缺少 get_re 的 remote 视为不可用，调用方静默跳过。
local function remote_of(env)
  local remote = env.opts.remote
  if type(remote) ~= "table" or type(remote.get_re) ~= "function" then return nil end
  return remote
end

local function log_error(env, message, err)
  local logger = env.opts.logger
  if logger and type(logger.error) == "function" then logger.error(message, err) end
end

local function lookup_tree(env, player)
  if type(env.opts.lookup_tree) == "function" then return env.opts.lookup_tree(player) end
  return nil
end

local function save_busy(env, player)
  local save = env.opts.save
  local uid = player and player.UserId
  if save == nil or uid == nil then return false end
  if type(save.is_paused) == "function" and save:is_paused(uid) then
    return true
  end
  local pd = env.opts.player_data
  if pd ~= nil and type(pd.get_data_inst) == "function" and pd:get_data_inst(player) == nil then
    return true
  end
  return false
end

-- 存档写入口：缺 save、UserId 或 Save 方法时返回 nil。
local function save_sink(env, player)
  local save = env.opts.save
  local uid = player and player.UserId
  if save == nil or uid == nil then return nil end
  if type(save.Save) ~= "function" then return nil end
  return save, uid
end

-- 优先取玩家数据实例，其次退到树上挂的 data。
local function persist_target(env, player)
  local pd = env.opts.player_data
  local data = pd ~= nil and type(pd.get_data_inst) == "function" and pd:get_data_inst(player) or nil
  if data ~= nil then return data end
  local tree = lookup_tree(env, player)
  if tree == nil then return nil end
  return tree.data
end

local function persist_player_inventory(env, player, reason)
  local save, uid = save_sink(env, player)
  if save == nil then return end
  local data = persist_target(env, player)
  if data == nil or not data.inited then return end
  if type(data.Serialize) ~= "function" then return end
  save:Save(uid, data:Serialize(), reason)
end

-- 出现 PascalCase 字段即视为旧形态，直接拒绝。
local function has_pascal_case_keys(spec)
  if spec.Position ~= nil then return true end
  if spec.Count ~= nil then return true end
  return spec.SpotId ~= nil
end

local function valid_count(count)
  if not Number.is_finite_number(count) then return false end
  if count < 1 then return false end
  return count == math.floor(count)
end

local function spec_count(spec)
  if spec.count == nil then return 1 end
  return spec.count
end

local function valid_spot_id(spot_id)
  if spot_id == nil then return true end
  return type(spot_id) == "string"
end

-- 校验投放参数：只接受小写字段形态，非法直接拒绝。
local function place_args(spec)
  if type(spec) ~= "table" or type(spec.itemId) ~= "string" then return nil end
  if has_pascal_case_keys(spec) then return nil end
  local count = spec_count(spec)
  if not valid_count(count) then return nil end
  if not valid_spot_id(spec.spotId) then return nil end
  return count
end

-- 统计某区域尚未进入回收倒计时的行数。
local function live_zone_count(env, zone_id)
  local count = 0
  for _, existing_id in ipairs(env.order) do
    local existing = env.records[existing_id]
    if existing and existing.zoneId == zone_id and existing.recycle_at == nil then
      count = count + 1
    end
  end
  return count
end

function GroundLootBehavior.reply(self, player, payload)
  local env = self.ground_loot_env
  local remote = remote_of(env)
  if remote == nil then return end
  local event = remote:get_re("LootResult")
  if event and type(event.FireClient) == "function" then event:FireClient(player, payload) end
end

function GroundLootBehavior.publish(self)
  local env = self.ground_loot_env
  local remote = remote_of(env)
  if remote == nil then return end
  local list = {}
  for _, id in ipairs(env.order) do
    local row = env.records[id]
    if row ~= nil then
      list[#list + 1] = {
        id = row.id,
        kind = row.kind,
        itemId = row.itemId,
        count = row.count,
        mult = row.mult,
        cooked = row.cooked,
        x = row.x,
        y = row.y,
        z = row.z,
        zoneId = row.zoneId,
        spotId = row.spotId,
        warn = row.warn == true,
      }
    end
  end
  local payload = { list = list }
  if env.broadcasting then return end
  env.broadcasting = true
  local ok, err = pcall(function() -- 下行失败不回滚权威地面集合
    remote:get_re("LootState"):FireAllClients(payload)
  end)
  env.broadcasting = false
  if not ok then log_error(env, "[GroundLoot] LootState 下发失败", err) end
end

-- 登记一行战利品：先进 records/order，再返回行本体供作用域持有。
function GroundLootBehavior.register(self, zone_id, spec, count, x, y, z)
  local env = self.ground_loot_env
  env.next_id = env.next_id + 1
  local id = tostring(env.next_id)
  local key = "loot:" .. id
  local row = {
    id = id,
    key = key,
    kind = spec.kind or "item",
    itemId = spec.itemId,
    count = count,
    mult = spec.mult,
    cooked = spec.cooked,
    x = x, y = y, z = z,
    zoneId = zone_id,
    spotId = spec.spotId,
    warn = false,
    recycle_at = nil,
  }
  env.records[id] = row
  env.order[#env.order + 1] = id
  return row
end

-- bait spot 与普通战利品用不同网格与缩放。
local function row_mesh_and_scale(env, row)
  if row.kind ~= "bait" then
    return GameCfg.Loot.ItemMesh, GameCfg.Loot.ItemScale
  end
  return env.spots_cfg.Mesh, env.spots_cfg.Scale or GameCfg.BaitSpots.Scale
end

local function row_unit_name(row)
  if row.kind == "bait" then return "BaitSpot_" .. row.id end
  return "GroundLoot_" .. row.id
end

local function row_unit_options(env, row)
  local mesh, scale = row_mesh_and_scale(env, row)
  return {
    Name = row_unit_name(row),
    Position = vec3(row.x, row.y + GameCfg.Loot.Height, row.z),
    RenderMeshId = mesh,
    Scale = vec3(scale, scale, scale),
    PhysicsActive = false,
    GravityEnabled = false,
    CanCollide = false,
    Liftable = false,
  }
end

local function spawn_row_unit(env, row)
  if type(env.create_unit) ~= "function" then return nil end
  return env.create_unit("WorldUnit", row_unit_options(env, row))
end

-- 退登记：从 records/order 摘掉本行，并让 bait spot 进入刷新倒计时。
local function unregister_row(env, row)
  local id = row.id
  if env.records[id] == row then
    env.records[id] = nil
    for index, value in ipairs(env.order) do
      if value == id then table.remove(env.order, index) break end
    end
  end
  local spot = row.spotId and env.spot_state[row.spotId]
  if spot and spot.loot_id == id then
    spot.loot_id = nil
    spot.respawn_at = math.floor(env.clock.now()) + env.respawn_sec
  end
end

-- 在区域地面挂出单位与清理效果：单位随行销毁，清理时同步退登记与占位。
function GroundLootBehavior.mount_row(self, zone, row)
  local env = self.ground_loot_env
  zone.ground_loot:effect(row.key, function(es)
    local unit = spawn_row_unit(env, row)
    row.unit = unit
    es:on_cleanup(function()
      if unit ~= nil then
        EngineRead.destroy_unit(unit, {
          context = "GroundLoot.cleanup:" .. tostring(row.id),
          logger = env.opts.logger,
        })
      end
      unregister_row(env, row)
    end)
  end)
end

-- 每区上限：超出时给最早一行打回收警告，由 on_second 到点回收。
function GroundLootBehavior.flag_overflow(self, zone_id)
  local env = self.ground_loot_env
  if live_zone_count(env, zone_id) <= env.cap then return end
  for _, existing_id in ipairs(env.order) do
    local existing = env.records[existing_id]
    if existing and existing.zoneId == zone_id and existing.recycle_at == nil then
      existing.warn = true
      existing.recycle_at = math.floor(env.clock.now()) + env.flash_sec
      return
    end
  end
end

-- 投放一行战利品：校验、定位、登记、挂效果、压制超量，最后广播。
function GroundLootBehavior.place(self, zone_id, spec)
  local env = self.ground_loot_env
  local count = place_args(spec)
  if count == nil then return nil end
  local zone = zone_of(env.zones, zone_id)
  if zone == nil or zone.ground_loot == nil then return nil end
  local x, y, z = read_pos(spec)
  if x == nil then x, y, z = read_pos(spec.position) end
  if x == nil then return nil end
  local row = GroundLootBehavior.register(self, zone_id, spec, count, x, y, z)
  GroundLootBehavior.mount_row(self, zone, row)
  GroundLootBehavior.flag_overflow(self, zone_id)
  GroundLootBehavior.publish(self)
  return row.id
end

-- 缺省区域取世界区域表的第一项。
local function first_zone_id(world)
  for _, zone in ipairs(world.zone_list or {}) do
    return zone.id
  end
  return nil
end

local function spot_zone_id(env, spot)
  if spot.ZoneId ~= nil then return spot.ZoneId end
  local pos = spot.Position or {}
  if pos.x == nil then return nil end
  return first_zone_id(env.world)
end

-- 区域必须真实存在，否则这一行挂不出去。
local function spawn_zone_id(env, spot)
  local zone_id = spot_zone_id(env, spot)
  if zone_id == nil then return nil end
  if zone_of(env.zones, zone_id) == nil then return nil end
  return zone_id
end

local function spot_spec(spot, pos)
  return {
    kind = "bait",
    itemId = spot.ItemId,
    count = spot.Count or 1,
    x = pos.x,
    y = pos.y or 0,
    z = pos.z,
    spotId = spot.Id,
  }
end

-- 补一个 bait spot：已有行或区域缺失时跳过，成功则记住行号与下次刷新点。
function GroundLootBehavior.spawn_spot(self, spot)
  local env = self.ground_loot_env
  local state = env.spot_state[spot.Id]
  if state == nil or state.loot_id ~= nil then return nil end
  local zone_id = spawn_zone_id(env, spot)
  if zone_id == nil then return nil end
  local pos = spot.Position or { x = 0, y = 0, z = 0 }
  local id = GroundLootBehavior.place(self, zone_id, spot_spec(spot, pos))
  if id ~= nil then
    state.loot_id = id
    state.respawn_at = nil
  end
  return id
end

-- 初始 bait spot 布点。
function GroundLootBehavior.seed_spots(self)
  local env = self.ground_loot_env
  if env.spots_cfg.Enabled == false then return end
  for _, spot in ipairs(env.spots_cfg.Spots or {}) do
    if type(spot) == "table" and type(spot.Id) == "string" then
      env.spot_state[spot.Id] = { cfg = spot, loot_id = nil, respawn_at = nil }
      GroundLootBehavior.spawn_spot(self, spot)
    end
  end
end

-- 收集到点应回收的行 id。
local function collect_expired(env, sec)
  local expired = {}
  for _, id in ipairs(env.order) do
    local row = env.records[id]
    if row and row.recycle_at ~= nil and sec >= row.recycle_at then
      expired[#expired + 1] = id
    end
  end
  return expired
end

-- 按行 id 退掉区域地面上的对应效果。
local function drop_expired(self, expired)
  local env = self.ground_loot_env
  for _, id in ipairs(expired) do
    local row = env.records[id]
    if row then
      local zone = zone_of(env.zones, row.zoneId)
      if zone and zone.ground_loot then zone.ground_loot:drop(row.key) end
    end
  end
end

-- 补刷到期的 bait spot。
local function respawn_spots(self, sec)
  for _, state in pairs(self.ground_loot_env.spot_state) do
    if state.loot_id == nil and state.respawn_at ~= nil and sec >= state.respawn_at then
      GroundLootBehavior.spawn_spot(self, state.cfg)
    end
  end
end

-- 每秒回收到期行，并补刷空着的 bait spot。
function GroundLootBehavior.on_second(self)
  local env = self.ground_loot_env
  local sec = math.floor(env.clock.now())
  local expired = collect_expired(env, sec)
  drop_expired(self, expired)
  respawn_spots(self, sec)
  if #expired > 0 then GroundLootBehavior.publish(self) end
end

-- 远程入口的前置校验：作用域在、世界未销毁、树可操作，且不在频控冷却里。
function GroundLootBehavior.allow_remote(self, player, channel, skip_cd)
  local env = self.ground_loot_env
  local tree = lookup_tree(env, player)
  if not env.remote_active or env.world:is_disposed() or not tree or tree:is_disposed() then return false end
  local remote = env.opts.remote
  if not skip_cd and type(remote) == "table" and type(remote.check_recd) == "function"
      and remote:check_recd(player, channel, ITEMS_CFG.ActionCooldownSec) then
    return false
  end
  return true
end

-- 无掉落表时整鱼单行落地。
local function place_single_drop(self, zone_id, killed, placed)
  local origin = killed.position
  local id = GroundLootBehavior.place(self, zone_id, {
    kind = "item",
    itemId = killed.fishId,
    count = 1,
    mult = killed.mult,
    fishId = killed.fishId,
    x = origin.x, y = origin.y or 0, z = origin.z,
  })
  if id ~= nil then placed[#placed + 1] = id end
end

local function count_drops(drops)
  local total = 0
  for _, drop in ipairs(drops) do total = total + (drop.Count or 0) end
  return total
end

local function place_drop_row(self, zone_id, killed, drop, index, total, placed)
  local origin = killed.position
  local id = GroundLootBehavior.place(self, zone_id, {
    kind = "item",
    itemId = drop.ItemId,
    count = 1,
    mult = killed.mult,
    fishId = killed.fishId,
    x = origin.x + (index - (total + 1) / 2) * (GameCfg.Loot.DropSpacing or 1),
    y = origin.y or 0,
    z = origin.z,
  })
  if id ~= nil then placed[#placed + 1] = id end
end

-- 按鱼种掉落表铺开：多份掉落沿 X 轴居中排开。
function GroundLootBehavior.place_drops(self, zone_id, killed, species, placed)
  local drops = species.Drops
  if type(drops) ~= "table" then
    place_single_drop(self, zone_id, killed, placed)
    return
  end
  local total = count_drops(drops)
  local index = 0
  for _, drop in ipairs(drops) do
    for _ = 1, drop.Count or 0 do
      index = index + 1
      place_drop_row(self, zone_id, killed, drop, index, total, placed)
    end
  end
end

function GroundLootHost.place_ground_item(self, zone_id, spec)
  if self:is_disposed() then return false end
  local id = GroundLootBehavior.place(self, zone_id, spec or {})
  return id ~= nil
end

function GroundLootHost.place_delivery(self, key, zone_id, spec)
  local env = self.ground_loot_env
  if type(key) ~= "string" or key == "" then return nil, "bad-key" end
  local prior = env.deliveries[key]
  if prior ~= nil then return prior end
  if self:is_disposed() then return nil, "disposed" end
  local id = GroundLootBehavior.place(self, zone_id, spec or {})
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
    if row then list[#list + 1] = copy_row(row) end
  end
  return { list = list }
end

function GroundLootHost.handle_item_bar_action(self, player, payload, skip_cd)
  if type(payload) ~= "table" then return false end
  if payload.action ~= "Pickup" and payload.action ~= "Drop" then return false end
  if not GroundLootBehavior.allow_remote(self, player, "ItemBarAction", skip_cd) then return false end
  if payload.action == "Pickup" then
    return self:try_pickup(player, payload.value)
  end
  return self:try_drop(player, payload.container, payload.index)
end

function GroundLootHost.handle_loot_request(self, player, skip_cd)
  local env = self.ground_loot_env
  if not GroundLootBehavior.allow_remote(self, player, "RequestLoot", skip_cd) then return false end
  local remote = remote_of(env)
  if remote == nil then return false end
  local list = {}
  for _, id in ipairs(env.order) do
    local row = env.records[id]
    if row then
      list[#list + 1] = {
        id = row.id, kind = row.kind, itemId = row.itemId,
        x = row.x, y = row.y, z = row.z,
        warn = row.warn == true, spotId = row.spotId, zoneId = row.zoneId,
      }
    end
  end
  local state = remote:get_re("LootState")
  if state and type(state.FireClient) == "function" then
    state:FireClient(player, { list = list })
    return true
  end
  return false
end

-- bait 整份取走，普通道具每次 1 个。
local function grant_count(spec)
  return spec.kind == "bait" and (spec.count or 1) or 1
end

local function pickup_precheck(self, env, player, tree, row, id)
  if save_busy(env, player) then
    GroundLootBehavior.reply(self, player, { ok = false, action = "Pickup", id = id, reason = "save-busy" })
    return "save-busy"
  end
  if not within_reach(player, { x = row.x, y = row.y, z = row.z }) then return "far" end
  if not can_accept(tree, row.itemId, grant_count(row)) then return "full" end
  return nil
end

-- 落袋：复核同一行还在、仍可操作、仍放得下，然后取出效果并真的塞进背包。
local function pickup_commit(env, player, tree, id)
  local current = env.records[id]
  if current == nil or not player_can_act(tree) or save_busy(env, player) then return false end
  if not can_accept(tree, current.itemId, grant_count(current)) then return false end
  if not grant(tree, current) then return false end
  local zone = zone_of(env.zones, current.zoneId)
  if zone and zone.ground_loot then zone.ground_loot:drop(current.key) end
  return env.records[id] == nil
end

local function reply_pickup(self, env, player, id, committed)
  if not committed then
    GroundLootBehavior.reply(self, player, { ok = false, action = "Pickup", id = id, reason = "rejected" })
    return false, "rejected"
  end
  persist_player_inventory(env, player, "loot:pickup")
  GroundLootBehavior.publish(self)
  GroundLootBehavior.reply(self, player, { ok = true, action = "Pickup", id = id })
  return true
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
  local reason = pickup_precheck(self, env, player, tree, row, id)
  if reason ~= nil then return false, reason end
  local committed = false
  SpokeRuntime.batch(function() committed = pickup_commit(env, player, tree, id) end)
  return reply_pickup(self, env, player, id, committed)
end

function GroundLootHost.on_carrier_killed(self, killed)
  local env = self.ground_loot_env
  if self:is_disposed() or type(killed) ~= "table" or not EngineRead.is_object(killed.position) then return false end
  local species = GameCfg.Fish[killed.fishId]
  if species == nil then return false end
  local zone_id = killed.zoneId
  if zone_of(env.zones, zone_id) == nil then
    zone_id = self.zone_list[1] and self.zone_list[1].id
  end
  if zone_of(env.zones, zone_id) == nil then return false end
  local placed = {}
  SpokeRuntime.batch(function()
    GroundLootBehavior.place_drops(self, zone_id, killed, species, placed)
  end)
  return #placed > 0, placed
end

-- 容器标识 -> 对应的状态；非法容器返回 nil。
local function container_state(tree, container)
  if container == CONTAINER_IDS.ItemBar then return tree.states.item_bar end
  if container == CONTAINER_IDS.Backpack then return tree.states.backpack end
  return nil
end

local function drop_position(env, player)
  local ok_pos, pos = EngineRead.read_player_position(player, { context = "GroundLoot.try_drop", logger = env.opts.logger })
  local x, y, z = read_pos(ok_pos and pos or nil)
  if x == nil then return nil end
  return x, y, z
end

-- 区域不在表里时退到世界区域表的第一项。
local function drop_zone_id(self, env, zone_id)
  if zone_of(env.zones, zone_id) == nil then
    zone_id = self.zone_list[1] and self.zone_list[1].id
  end
  if zone_of(env.zones, zone_id) == nil then return nil end
  return zone_id
end

-- 槽位号必须是 >= 1 的整数。
local function valid_slot_index(index)
  if not Number.is_finite_number(index) then return false end
  if index ~= math.floor(index) then return false end
  return index >= 1
end

local function slot_filled(entry)
  if type(entry) ~= "table" then return false end
  return (entry.count or 0) > 0
end

-- 投放前置校验：容器、槽位、来源快照、角色位置与区域缺一不可。
local function drop_precheck(self, env, tree, player, container, index, pre_taken)
  local state = container_state(tree, container)
  if state == nil then return nil, "bad" end
  if not valid_slot_index(index) then return nil, "bad" end
  local source = state:now() or {}
  if pre_taken == nil and not slot_filled(source[index]) then return nil, "empty" end
  local x, y, z = drop_position(env, player)
  if x == nil then return nil, "no-character" end
  local zone_id = drop_zone_id(self, env, tree.states.zone_id:now())
  if zone_id == nil then return nil, "no-zone" end
  return { x = x, y = y, z = z, zone_id = zone_id }
end

-- 落袋：复核仍可操作、槽位还在，然后把这一格换成地面上的一行。
local function commit_drop(self, env, tree, player, container, index, pre_taken, target)
  if not player_can_act(tree) then return false end
  if pre_taken == nil and save_busy(env, player) then return false end
  local taken = take_slot(tree, container, index) or pre_taken
  if taken == nil then return false end
  local id = GroundLootBehavior.place(self, target.zone_id, {
    kind = "item",
    itemId = taken.itemId,
    count = taken.count or 1,
    mult = taken.mult,
    cooked = taken.cooked,
    x = target.x + GameCfg.Loot.DropOffset,
    y = target.y,
    z = target.z,
  })
  return id ~= nil
end

function GroundLootHost.try_drop(self, player, container, index, pre_taken)
  local env = self.ground_loot_env
  if self:is_disposed() then return false, "disposed" end
  local tree = lookup_tree(env, player)
  if not player_can_act(tree) then return false, "cannot-act" end
  if pre_taken == nil and save_busy(env, player) then
    GroundLootBehavior.reply(self, player, { ok = false, action = "Drop", index = index, reason = "save-busy" })
    return false, "save-busy"
  end
  local target, reason = drop_precheck(self, env, tree, player, container, index, pre_taken)
  if target == nil then return false, reason end
  local dropped = false
  SpokeRuntime.batch(function()
    dropped = commit_drop(self, env, tree, player, container, index, pre_taken, target)
  end)
  if dropped and pre_taken == nil then
    persist_player_inventory(env, player, "loot:drop")
  end
  GroundLootBehavior.reply(self, player, { ok = dropped == true, action = "Drop", index = index })
  return dropped
end

--- 组装战利品句柄：状态与依赖集中在 world.ground_loot_env，方法由 GroundLootHost 提供。
--- 对外方法名、参数顺序与返回值沿用拆分前的 world 方法，调用方照旧用 :method(...)。
function GroundLoot.mount(world, opts)
  opts = type(opts) == "table" and opts or {}
  local scope = assert(opts.scope, "GroundLoot 必须由 SharedWorldTree 根作用域持有")
  local spots_cfg = opts.bait_spots or GameCfg.BaitSpots
  local env = {
    world = world,
    opts = opts,
    scope = scope,
    clock = world.clock,
    create_unit = opts.create_unit,
    zones = world.zones or {},
    spots_cfg = spots_cfg,
    cap = GameCfg.Loot.PerZoneCap,
    flash_sec = GameCfg.Loot.FlashBeforeRecycleSec,
    respawn_sec = spots_cfg.RespawnSec or GameCfg.BaitSpots.RespawnSec,
    records = {},
    order = {},
    spot_state = {},
    next_id = 0,
    broadcasting = false,
    deliveries = {},
    remote_active = false,
  }
  world.ground_loot_env = env
  for name, method in pairs(GroundLootHost) do
    world[name] = method
  end
  GroundLootBehavior.seed_spots(world)
  scope:effect("GroundLootClock", function(es)
    es:subscribe(env.clock.on_second, function() GroundLootBehavior.on_second(world) end)
  end)
  scope:effect("GroundLootRemote", function(es)
    env.remote_active = true
    es:on_cleanup(function()
      env.remote_active = false
    end)
  end)
  return world
end

return GroundLoot
