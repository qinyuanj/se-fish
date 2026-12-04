-- 玩家投掷物抛物线飞行、落水爆炸与保底鱼结算（L2 server.gameplay）。
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local MathWaterJudge = require("common.rules.math_water_judge")
local Number = require("common.rules.number")
local WeaponShared = require("server.gameplay.player_tree.player_weapon_shared")

local PlayerWeaponThrow = {}

local finite = Number.is_finite_number
local vec = WeaponShared.vec
local reply = WeaponShared.reply
local fail = WeaponShared.fail
local character_of = WeaponShared.character_of
local damage_scale = WeaponShared.damage_scale
local forward_of = WeaponShared.forward_of
local play_anim = WeaponShared.play_anim
local radial_damage = WeaponShared.radial_damage

---@param target any
---@return boolean
local function valid_throw_target(target)
  return type(target) == "table" and finite(target.x) and finite(target.y) and finite(target.z)
end

---@param player any
---@param target any
---@param zone_snapshot? table
---@return { x: number, y: number, z: number }|nil landing
---@return table|nil hit_zone
local function resolve_landing(player, target, zone_snapshot)
  local character = character_of(player)
  local ok_pos, raw_pos = EngineRead.read_position(character, "PlayerWeapon.resolve_landing")
  local pos = ok_pos and raw_pos or nil
  local throw_cfg = GameCfg.Ability.Throw
  local tx, ty, tz
  if valid_throw_target(target) then
    tx, ty, tz = target.x, target.y, target.z
  else
    local uid = player and player.UserId
    local fx, _, fz = forward_of(character, uid)
    if not fx or not fz then return nil, nil end
    local len = math.sqrt(fx * fx + fz * fz)
    if not finite(len) or len < 1e-6 then
      print("[PlayerWeapon] 角色水平朝向无效，取消投掷落点计算", tostring(uid))
      return nil, nil
    end
    local ox, oy, oz = pos and pos.x or 0, pos and pos.y or 0, pos and pos.z or 0
    tx, ty, tz = ox + (fx / len) * throw_cfg.Range, oy, oz + (fz / len) * throw_cfg.Range
  end
  if pos then
    local dx, dz = tx - pos.x, tz - pos.z
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist > throw_cfg.Range then
      local s = throw_cfg.Range / dist
      tx, tz = pos.x + dx * s, pos.z + dz * s
    end
  end
  local hit_zone
  local waters = (type(zone_snapshot) == "table" and zone_snapshot.Waters) or (GameCfg.Water and GameCfg.Water.Zones) or {}
  for _, zone in ipairs(waters) do
    if MathWaterJudge.in_zone(zone, { x = tx, y = zone.SurfaceY, z = tz }) then
      hit_zone = zone
      ty = zone.SurfaceY
      break
    end
  end
  return { x = tx, y = ty, z = tz }, hit_zone
end

---@param map table|nil
---@param bait any
---@param has_bait boolean
---@param row_id string
---@return boolean
local function boss_map_matches(map, bait, has_bait, row_id)
  if type(map) ~= "table" then return false end
  if has_bait and map[bait] ~= nil then return true end
  for _, boss_id in pairs(map) do
    if boss_id == row_id then return true end
  end
  return false
end

---@param opts table<string, any>
---@param zone table
---@param landing { x: number, y: number, z: number }
---@param player any
---@return integer
local function spawn_blast_fish(opts, zone, landing, player)
  if not opts.fish_unit or type(opts.fish_unit.spawn_blast_fish) ~= "function" then return 0 end
  local rows = (opts.zone_snapshot and opts.zone_snapshot.Casting and opts.zone_snapshot.Casting[zone.Id])
    or (GameCfg.Casting and GameCfg.Casting.Zones and GameCfg.Casting.Zones[zone.Id])
  local throw_cfg = GameCfg.Ability.Throw
  local casting = GameCfg.Casting
  local candidates, total = {}, 0
  for _, row in ipairs(rows or {}) do
    local species = row.Id and GameCfg.Fish[row.Id]
    if species and type(row.RodLevel) == "number" and row.RodLevel <= throw_cfg.FishRodLevel then
      local bait = row.Bait ~= nil and row.Bait or species.Bait
      local has_bait = bait ~= nil and bait ~= 0
      local is_boss = casting and (boss_map_matches(casting.BossBait, bait, has_bait, row.Id)
        or boss_map_matches(casting.BossBaitCatalog, bait, has_bait, row.Id))
      if not is_boss then
        local w = row.DrawWeight or 1
        candidates[#candidates + 1] = { id = row.Id, weight = w }
        total = total + w
      end
    end
  end
  if #candidates == 0 then
    print("[PlayerWeapon] 爆炸落水但该水区没有 1 级竿候选鱼", zone.Id)
    return 0
  end
  local random = opts.random or math.random
  local count = random(throw_cfg.FishMin, throw_cfg.FishMax)
  for _ = 1, count do
    local fish_id
    if total > 0 then
      local roll = random() * total
      for _, candidate in ipairs(candidates) do
        roll = roll - candidate.weight
        if roll <= 0 then fish_id = candidate.id; break end
      end
      fish_id = fish_id or candidates[#candidates].id
    end
    local angle, radius = random() * math.pi * 2, 0.5 + random() * 1.5
    opts.fish_unit:spawn_blast_fish(fish_id, 1, {
      x = landing.x + math.cos(angle) * radius, y = zone.SurfaceY, z = landing.z + math.sin(angle) * radius,
    }, player)
  end
  return count
end

---@param flight PlayerWeaponFlight
---@param t number
---@return { x: number, y: number, z: number }
local function flight_position(flight, t)
  local from, to = flight.from, flight.landing
  if not from then return { x = to.x, y = to.y, z = to.z } end
  local arc = GameCfg.Ability.Throw.ArcHeight or 3
  return {
    x = from.x + (to.x - from.x) * t,
    y = from.y + (to.y - from.y) * t + math.sin(t * math.pi) * arc,
    z = from.z + (to.z - from.z) * t,
  }
end

--- 推进投掷物飞行并在落地/落水时结算保底鱼与爆炸伤害。
---@param session PlayerWeaponSession
---@param now number
function PlayerWeaponThrow.step_flights(session, now)
  for index = #session.flying, 1, -1 do
    local flight = session.flying[index]
    local t = (now - flight.start_at) / (flight.flight_sec or 0.8)
    if t >= 1 then
      table.remove(session.flying, index)
      if flight.visual then
        local ok_d, _, reason_d = EngineRead.destroy_unit(flight.visual, "PlayerWeapon.step_flights")
        if not ok_d then print("[PlayerWeapon] 视觉销毁失败", flight.player and flight.player.UserId, flight.item_id, reason_d) end
      end
      local explosive = GameCfg.Ability.Explosives[flight.item_id]
      if explosive and flight.landing then
        local damage = explosive.Damage * damage_scale(session.tree, "explosive")
        if flight.zone then
          local ok, err = pcall(spawn_blast_fish, session.opts, flight.zone, flight.landing, flight.player)
          if ok then print("[PlayerWeapon] 爆炸落水", flight.zone.Id, flight.item_id, "保底鱼=" .. tostring(err))
          else print("[PlayerWeapon] 爆炸落水保底鱼失败", flight.zone.Id, flight.item_id, tostring(err)) end
        end
        local hit = session.opts.new_hit and session.opts.new_hit(flight.player, "explosive") or nil
        local damaged = radial_damage(session.opts, flight.landing, GameCfg.Ability.Throw.ExplosionRadius, damage, hit, flight.player)
        print("[PlayerWeapon] 爆炸", flight.item_id, flight.zone and "water" or "land", "damage=" .. tostring(damage), "命中=" .. tostring(damaged))
      end
    elseif flight.visual then
      local p = flight_position(flight, math.max(0, t))
      local pos_vec = vec(p.x, p.y, p.z, "PlayerWeapon.step_flights.pos")
      if not pos_vec then
        print("[PlayerWeapon] 投掷物视觉位姿构造失败", flight.player and flight.player.UserId, flight.item_id)
      else
        local ok_pos, _, reason_pos = EngineRead.write_field(flight.visual, "Position", pos_vec, "PlayerWeapon.step_flights")
        if not ok_pos then print("[PlayerWeapon] 投掷物视觉位姿更新失败", flight.player and flight.player.UserId, flight.item_id, tostring(reason_pos)) end
      end
    end
  end
  if #session.flying == 0 and session.has_flights then session.has_flights:set(false) end
end

---@param session PlayerWeaponSession
---@param player any
---@param item_id string
---@param target any
---@param landing { x: number, y: number, z: number }|nil
---@param zone table|nil
---@return PlayerWeaponFlight|nil
local function launch(session, player, item_id, target, landing, zone)
  if not landing then landing, zone = resolve_landing(player, target) end
  if not landing then return nil end
  local ok_pos, from_pos = EngineRead.read_player_position(player, "PlayerWeapon.launch")
  ---@type PlayerWeaponFlight
  local flight = {
    player = player, item_id = item_id, from = ok_pos and from_pos or nil,
    landing = landing, zone = zone, start_at = session.now(), flight_sec = GameCfg.Ability.Throw.FlightSec or 0.8,
  }
  session.throw_seq = session.throw_seq + 1
  if type(session.create_throw_visual) == "function" then
    flight.visual = session.create_throw_visual(session.opts, player, session.throw_seq, flight_position(flight, 0), item_id)
  end
  session.flying[#session.flying + 1] = flight
  if session.has_flights then session.has_flights:set(true) end
  play_anim(session.tracks, player, GameCfg.Ability.Throw.Anim)
  print("[PlayerWeapon] 投掷", player.UserId, item_id, zone and ("落水 " .. zone.Id) or "落地")
  return flight
end

---@param entry table|nil
---@param item_id string
---@return boolean
local function usable_throwable(entry, item_id)
  return entry ~= nil and (entry.count or 0) > 0 and entry.itemId == item_id
end

---@param container table<integer, table|nil>
---@param slot integer
local function decrement_slot(container, slot)
  local current = container[slot]
  if current and current.count > 1 then current.count = current.count - 1 else container[slot] = nil end
end

---@param session PlayerWeaponSession
---@param player any
---@param slot integer
---@param item_id string
---@param payload table<string, any>
---@return any
local function consume_throwable(session, player, slot, item_id, payload)
  local save, data = session.opts.save, session.tree.data
  local bar_id = GameCfg.Items.ContainerId.ItemBar
  if not save then
    local container = data.data and data.data.containers and data.data.containers[bar_id]
    if not usable_throwable(container and container[slot], item_id) then
      return fail(session.remote, player, "throw", "empty", { slot = slot })
    end
    local landing, zone = resolve_landing(player, payload.target, session.opts and session.opts.zone_snapshot)
    if not landing then return fail(session.remote, player, "throw", "no-forward", { slot = slot }) end
    decrement_slot(container, slot)
    launch(session, player, item_id, payload.target, landing, zone)
    return reply(session.remote, player, { ok = true, action = "throw", itemId = item_id, slot = slot, landing = landing })
  end
  if type(save.resolve_request) ~= "function" or type(save.execute) ~= "function" then
    return fail(session.remote, player, "throw", "unavailable")
  end
  local request_id = payload.operation
  if request_id ~= nil and type(request_id) ~= "table" then return fail(session.remote, player, "throw", "bad-operation") end
  if request_id == nil then request_id = payload.seq end
  local operation, mode = save:resolve_request(player, data, "throw", request_id)
  if not operation then
    return mode == "replay" or fail(session.remote, player, "throw", "unavailable")
  end
  if mode == "replay" then
    return save:execute(player, data, operation, function() return nil, "expired" end, function(ok, result)
      if ok then result.operation = operation; reply(session.remote, player, result) end
    end) == true
  end
  local landing, zone = resolve_landing(player, payload.target, session.opts and session.opts.zone_snapshot)
  if not landing then
    fail(session.remote, player, "throw", "no-forward", { slot = slot })
    return false
  end
  return save:execute(player, data, operation, function(draft)
    local entry = draft.data.containers[bar_id] and draft.data.containers[bar_id][slot]
    if not usable_throwable(entry, item_id) then return nil, "empty" end
    if type(draft.update_data) == "function" then
      draft:update_data(function(stored) decrement_slot(stored.containers[bar_id], slot) end, true)
    end
    return { ok = true, action = "throw", itemId = item_id, slot = slot, landing = landing }
  end, function(written, result)
    if not written then fail(session.remote, player, "throw", result, { slot = slot }); return end
    result.operation = operation
    reply(session.remote, player, result)
    launch(session, player, item_id, payload.target, landing, zone)
  end) == true
end

--- 处理投掷爆炸物请求。
---@param session PlayerWeaponSession
---@param player any
---@param payload table<string, any>
---@return boolean
function PlayerWeaponThrow.handle_throw(session, player, payload)
  if session.tree.memos.can_act:now() ~= true then
    fail(session.remote, player, "throw", "cannot-act"); return true
  end
  local slot = payload.slot
  if not (finite(slot) and slot == math.floor(slot) and slot >= 1) then
    fail(session.remote, player, "throw", "bad-slot"); return true
  end
  local snapshot = session.tree.get_item_bar_snapshot and session.tree:get_item_bar_snapshot()
  local entry = snapshot and snapshot.slots and snapshot.slots[slot]
  local def = entry and (entry.count or 0) > 0 and GameCfg.Items.Definitions[entry.itemId]
  local item_id = (def and def.Type == "爆炸物") and entry.itemId or nil
  if not item_id then
    fail(session.remote, player, "throw", "bad-throwable", { slot = slot }); return true
  end
  if payload.target ~= nil and not valid_throw_target(payload.target) then
    fail(session.remote, player, "throw", "bad-target"); return true
  end
  consume_throwable(session, player, slot, item_id, payload)
  return true
end

return PlayerWeaponThrow
