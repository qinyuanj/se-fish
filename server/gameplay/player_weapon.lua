local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local MathWaterJudge = require("common.math_water_judge")
local SwingRegistry = require("server.swing_registry")
local State = require("common.packages.spoke.api").State

local PlayerWeapon = {}

local ATTACK_ANIM_FILTER = 30
local ATTACK_ANIM_PRIORITY = 2
local THROW_VISUAL_MESH = 57450

local function ability()
  return GameCfg.Ability
end

local function finite(value)
  return Number.is_finite_number(value)
end

local function vec(x, y, z, context)
  local ok, v = EngineRead.new_vector3(x, y, z, context or "PlayerWeapon.vec")
  if ok then return v end
  return nil
end

local function distance2d(a, b)
  local dx, dz = (a.x or 0) - (b.x or 0), (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dz * dz)
end

-- 失败下发带模块标签与用户标识，逻辑见 EngineRead.client_sender。
local reply = EngineRead.client_sender({
  tag = "PlayerWeapon", channel = "WeaponResult", context = "PlayerWeapon.reply", field = "action",
})

local function fail(remote, player, action, reason, extra)
  print("[PlayerWeapon] 拒绝", player and player.UserId, tostring(action), reason)
  local payload = { ok = false, action = action, reason = reason }
  if type(extra) == "table" then
    for key, value in pairs(extra) do payload[key] = value end
  end
  return reply(remote, player, payload)
end

-- 读取单个 Spoke State 的当前值；状态缺失或值为假时回退到 fallback。
local function state_value(state, fallback)
  return (state and state:now()) or fallback
end

local function owned_weapon(weapons, id)
  return id ~= nil and (weapons[id] or 0) > 0
end

local function equipped_weapon(tree)
  local held = state_value(tree.states.held, nil)
  local weapons = state_value(tree.states.weapons, {})
  if type(held) == "table" and held.kind == "weapon" and owned_weapon(weapons, held.id) then
    return held.id
  end
  local selected = state_value(tree.states.selected_weapon, nil)
  if owned_weapon(weapons, selected) then return selected end
  return nil
end

local function magazine_size(data, base)
  if data and type(data.magazine_size) == "function" then
    local ok, size = pcall(data.magazine_size, data, base)
    if ok and finite(size) then return size end
    print("[PlayerWeapon] magazine_size 计算失败，回退基础弹匣",
      data.Player and data.Player.UserId, ok and ("invalid=" .. tostring(size)) or tostring(size))
  end
  return base
end

local function damage_scale(tree, kind)
  local scales = tree.memos.weapon_damage_scales and tree.memos.weapon_damage_scales:now() or nil
  local scale = scales and scales[kind] or 1
  if not finite(scale) or scale <= 0 then return 1 end
  return scale
end

local function character_of(player)
  local _, character = EngineRead.read_character(player, "PlayerWeapon.character_of")
  return character
end

local function fail_fwd(uid, reason)
  print("[PlayerWeapon] 角色朝向读取失败", tostring(uid), tostring(reason))
  return nil
end

local function forward_of(character, user_id)
  if not EngineRead.is_object(character) then return fail_fwd(user_id, "no-character") end
  local ok_rot, rotation, rot_reason = EngineRead.read_field(character, "Rotation", "PlayerWeapon.forward_of")
  if not ok_rot then return fail_fwd(user_id, rot_reason) end
  local ok_fwd, forward, fwd_reason = EngineRead.call_method(rotation, "GetForward", "PlayerWeapon.forward_of")
  if not ok_fwd then return fail_fwd(user_id, fwd_reason) end
  local ok_v, v, vec_reason = EngineRead.read_vec3(forward, "PlayerWeapon.forward_of")
  if not ok_v or not v then return fail_fwd(user_id, vec_reason) end
  local fx, fy, fz = v.x, v.y, v.z
  local length = math.sqrt(fx * fx + fy * fy + fz * fz)
  if not finite(length) or length < 1e-6 then return fail_fwd(user_id, "zero-forward") end
  return fx / length, fy / length, fz / length
end

local function play_anim(tracks, player, anim)
  local character = character_of(player)
  local ok_anim, animator = EngineRead.read_field(character, "Animator", "PlayerWeapon.play_anim")
  if not (anim and ok_anim and animator) then return false end
  local ok, err = pcall(function()
    local by_character = tracks[character]
    if not by_character then
      by_character = {}
      tracks[character] = by_character
    end
    local track = by_character[anim]
    if not track then
      track = animator:LoadAnimation(anim)
      track.FilterType = ATTACK_ANIM_FILTER
      track.Looped = false
      local priority_ok = EngineRead.write_field(track, "Priority", ATTACK_ANIM_PRIORITY, "PlayerWeapon.play_anim")
      if not priority_ok then
        print("[PlayerWeapon] 出手动作优先级设置失败，按默认优先级播", tostring(anim))
      end
      by_character[anim] = track
    end
    track:Play(0.05, 1, 1)
  end)
  if not ok then
    print("[PlayerWeapon] 出手动作播放失败", player.UserId, tostring(anim), tostring(err))
  end
  return ok
end

local function normalize_aim(aim)
  if aim == nil then return nil, true end
  if type(aim) ~= "table" or not finite(aim.x) or not finite(aim.y) or not finite(aim.z) then
    return nil, false
  end
  local length = math.sqrt(aim.x * aim.x + aim.y * aim.y + aim.z * aim.z)
  if not finite(length) or length < 1e-6 then return nil, false end
  return { x = aim.x / length, y = aim.y / length, z = aim.z / length }, true
end

local function service(name, injected)
  if injected ~= nil then return injected end
  local ok, value, reason = EngineRead.get_service(name, "PlayerWeapon.service:" .. tostring(name))
  if ok then return value end
  print("[PlayerWeapon] 获取服务失败", tostring(name), tostring(reason))
  return nil
end

local function melee_index(opts)
  if opts.ability and type(opts.ability.MeleeIndex) == "function" then
    return opts.ability.MeleeIndex()
  end
  for _, entry in ipairs(ability().InitialAbilities or {}) do
    if entry.AnchorBehavior == "melee_hit" then return entry.Index end
  end
  return nil
end

local function cast_melee(opts, player)
  local index = melee_index(opts)
  local character = character_of(player)
  if index == nil or not character then return false end
  local caster = opts.ability and opts.ability.cast_ability
  if type(caster) ~= "function" then return false end
  local ok, cast = pcall(caster, character, index)
  if not ok then
    print("[PlayerWeapon] 挥砍施法失败", player.UserId, tostring(cast))
    return false
  end
  return cast == true
end

local function apply_effect(opts, source, target, effect)
  if type(effect) ~= "table" or type(effect.Kind) ~= "string" then return end
  if type(opts.apply_effect) == "function" then
    local ok, err = pcall(opts.apply_effect, source, target, effect.Kind)
    if not ok then print("[PlayerWeapon] 武器特效应用失败", tostring(err)) end
  end
end

-- 在线玩家列表；服务不可用返回空表，读取异常按原语义记录日志。
local function online_players(opts)
  local players = opts.players_service or service("Players", nil)
  if not players or type(players.GetPlayers) ~= "function" then return {} end
  local ok, got = pcall(players.GetPlayers, players)
  if not ok then
    print("[PlayerWeapon] radial_damage 读取在线玩家失败", tostring(got))
    return {}
  end
  if type(got) ~= "table" then
    print("[PlayerWeapon] radial_damage 读取在线玩家失败", "invalid=" .. type(got))
    return {}
  end
  return got
end

-- skip 既支持单个豁免对象，也支持非空数组形式。
local function skipped_target(skip, target)
  if type(skip) == "table" and skip[1] ~= nil then
    for _, entry in ipairs(skip) do
      if entry == target then return true end
    end
    return false
  end
  return target == skip
end

-- 位置已知且落在半径内时结算一次伤害，返回计入的命中数。
local function apply_radial_hit(opts, center, radius, amount, hit, target, pos)
  if not pos or distance2d(center, pos) > radius then return 0 end
  if opts.apply_hit(hit, target, amount) == true then return 1 end
  return 0
end

local function damage_players_in_radius(opts, center, radius, amount, hit, skip)
  local damaged = 0
  for _, target in ipairs(online_players(opts)) do
    if not skipped_target(skip, target) then
      local ok_pos, pos = EngineRead.read_player_position(target, "PlayerWeapon.radial_damage")
      damaged = damaged + apply_radial_hit(opts, center, radius, amount, hit, target, ok_pos and pos or nil)
    end
  end
  return damaged
end

local function damage_fish_in_radius(opts, center, radius, amount, hit)
  local fish = opts.fish_unit
  if not fish or type(fish.Fish) ~= "table" then return 0 end
  local damaged = 0
  for _, entry in pairs(fish.Fish) do
    local body = entry.carrier and entry.carrier.body
    local ok_pos, pos = EngineRead.read_position(body, "PlayerWeapon.radial_damage.fish")
    damaged = damaged + apply_radial_hit(opts, center, radius, amount, hit, entry.carrier, ok_pos and pos or nil)
  end
  return damaged
end

local function radial_damage(opts, center, radius, amount, hit, skip)
  if not hit or not center or type(opts.apply_hit) ~= "function" then return 0 end
  return damage_players_in_radius(opts, center, radius, amount, hit, skip)
    + damage_fish_in_radius(opts, center, radius, amount, hit)
end

-- 射线方向：优先客户端 aim，否则取角色前向。
local function gun_aim_direction(player, character, aim)
  if aim then return aim end
  local _, uid = EngineRead.read_user_id(player, "PlayerWeapon.gun_hit")
  local fx, fy, fz = forward_of(character, uid)
  if not fx then return nil end
  return { x = fx, y = fy, z = fz }
end

-- 过滤自身角色的射线参数；引擎未提供或构造失败时退回 nil，由调用方继续以无参数射线结算。
local function new_raycast_params(player, character)
  if not RaycastParams then return nil end
  local ok, created = pcall(RaycastParams.New)
  if not ok or not created then
    print("[PlayerWeapon] RaycastParams.New 失败", player and player.UserId, tostring(created))
    return nil
  end
  created.FilterDescendantsInstances = { character }
  return created
end

-- 发起一次射线检测；服务不可用、向量构造失败或调用异常都按未命中处理。
local function cast_weapon_ray(opts, player, character, origin, dir, range)
  local physics = service("PhysicsService", opts.physics)
  if not physics or type(physics.Raycast) ~= "function" then return nil end
  local params = new_raycast_params(player, character)
  local ray_origin = vec(origin.x, origin.y, origin.z, "PlayerWeapon.gun_hit.origin")
  local ray_dir = vec(dir.x * range, dir.y * range, dir.z * range, "PlayerWeapon.gun_hit.dir")
  if not ray_origin or not ray_dir then return nil end
  -- 仅使用 SE 引擎 PhysicsService:Raycast 冒号签名
  local ok, hit = pcall(function() return physics:Raycast(ray_origin, ray_dir, params) end)
  if not ok then
    print("[PlayerWeapon] 射线检测失败", player and player.UserId, tostring(hit))
    return nil
  end
  return hit
end

-- 命中实例先按玩家角色解析，再退回鱼携带者。
local function resolve_gun_target(opts, hit_inst)
  local players = service("Players", opts.players_service)
  if players and type(players.GetPlayerFromCharacter) == "function" then
    local target = players:GetPlayerFromCharacter(hit_inst)
    if target then return target end
  end
  if opts.fish_carrier and type(opts.fish_carrier.resolve_carrier) == "function" then
    return opts.fish_carrier:resolve_carrier(hit_inst)
  end
  return nil
end

local function gun_hit_result(opts, hit, end_pos)
  local ok_inst, hit_inst = EngineRead.read_field(hit, "Instance", "PlayerWeapon.gun_hit")
  if not ok_inst or not hit_inst then return nil, end_pos end
  local hit_pos = select(2, EngineRead.read_position(hit, "PlayerWeapon.gun_hit")) or end_pos
  return resolve_gun_target(opts, hit_inst), hit_pos
end

local function gun_hit(opts, player, aim)
  local character = character_of(player)
  local ok_pos, pos = EngineRead.read_position(character, "PlayerWeapon.gun_hit")
  if not ok_pos or not pos then return nil, nil end
  local dir = gun_aim_direction(player, character, aim)
  if not dir then return nil, nil end
  local range = ability().GunShared.Range or 30
  local origin = { x = pos.x, y = pos.y + 1, z = pos.z }
  local end_pos = { x = origin.x + dir.x * range, y = origin.y + dir.y * range, z = origin.z + dir.z * range }
  local hit = cast_weapon_ray(opts, player, character, origin, dir, range)
  if not hit then return nil, end_pos end
  return gun_hit_result(opts, hit, end_pos)
end

local function water_zone_at(x, z)
  for _, zone in ipairs(GameCfg.Water.Zones or {}) do
    if MathWaterJudge.in_zone(zone, { x = x, y = zone.SurfaceY, z = z }) then return zone end
  end
  return nil
end

-- 投掷落点要么是 nil（由角色朝向推算），要么是三个分量都有限的坐标表。
local function valid_throw_target(target)
  return type(target) == "table" and finite(target.x) and finite(target.y) and finite(target.z)
end

local function valid_slot(slot)
  return finite(slot) and slot == math.floor(slot) and slot >= 1
end

-- 角色水平朝向的单位向量；读取失败或长度退化时返回 nil 并记录日志。
local function horizontal_forward(character, uid)
  local fx, _, fz = forward_of(character, uid)
  if not fx or not fz then return nil end
  local len = math.sqrt(fx * fx + fz * fz)
  if not finite(len) or len < 1e-6 then
    print("[PlayerWeapon] 角色水平朝向无效，取消投掷落点计算", tostring(uid))
    return nil
  end
  return fx / len, fz / len
end

local function forward_landing(player, character, pos, throw_cfg)
  local fx, fz = horizontal_forward(character, player and player.UserId)
  if not fx then return nil end
  local ox, oy, oz = 0, 0, 0
  if pos then ox, oy, oz = pos.x, pos.y, pos.z end
  return ox + fx * throw_cfg.Range, oy, oz + fz * throw_cfg.Range
end

local function clamp_throw_range(pos, tx, tz, range)
  if not pos then return tx, tz end
  local dx, dz = tx - pos.x, tz - pos.z
  local dist = math.sqrt(dx * dx + dz * dz)
  if dist > range then
    local scale = range / dist
    return pos.x + dx * scale, pos.z + dz * scale
  end
  return tx, tz
end

local function resolve_landing(player, target)
  local character = character_of(player)
  local ok_pos, raw_pos = EngineRead.read_position(character, "PlayerWeapon.resolve_landing")
  local pos = ok_pos and raw_pos or nil
  local throw_cfg = ability().Throw
  local tx, ty, tz
  if valid_throw_target(target) then
    tx, ty, tz = target.x, target.y, target.z
  else
    tx, ty, tz = forward_landing(player, character, pos, throw_cfg)
    if not tx then return nil, nil end
  end
  tx, tz = clamp_throw_range(pos, tx, tz, throw_cfg.Range)
  local zone = water_zone_at(tx, tz)
  if zone then ty = zone.SurfaceY end
  return { x = tx, y = ty, z = tz }, zone
end

-- 鱼条目的有效鱼饵：条目自带优先，否则退回鱼种配置。
local function summon_bait(row, species)
  return row.Bait ~= nil and row.Bait or (species and species.Bait)
end

local function boss_map_matches(map, bait, has_bait, row_id)
  if type(map) ~= "table" then return false end
  if has_bait and map[bait] ~= nil then return true end
  for _, boss_id in pairs(map) do
    if boss_id == row_id then return true end
  end
  return false
end

local function is_boss_summon_row(row, species)
  local casting = GameCfg.Casting
  if not casting then return false end
  local bait = summon_bait(row, species)
  local has_bait = bait ~= nil and bait ~= 0
  return boss_map_matches(casting.BossBait, bait, has_bait, row.Id)
    or boss_map_matches(casting.BossBaitCatalog, bait, has_bait, row.Id)
end

local function blast_candidates(rows)
  local out = {}
  local rod = ability().Throw.FishRodLevel
  for _, row in ipairs(rows or {}) do
    local species = row.Id and GameCfg.Fish[row.Id]
    if species and type(row.RodLevel) == "number" and row.RodLevel <= rod
      and not is_boss_summon_row(row, species) then
      out[#out + 1] = { id = row.Id, weight = row.DrawWeight or 1 }
    end
  end
  return out
end

local function blast_weight(candidate)
  return candidate.weight or 1
end

local function total_blast_weight(candidates)
  local total = 0
  for _, candidate in ipairs(candidates) do total = total + blast_weight(candidate) end
  return total
end

local function pick_blast_fish(candidates, random)
  local total = total_blast_weight(candidates)
  if total <= 0 then return nil end
  local roll = (random or math.random)() * total
  for _, candidate in ipairs(candidates) do
    roll = roll - blast_weight(candidate)
    if roll <= 0 then return candidate.id end
  end
  local last = candidates[#candidates]
  return last and last.id or nil
end

local function spawn_blast_fish(opts, zone, landing, player)
  if not opts.fish_unit or type(opts.fish_unit.spawn_blast_fish) ~= "function" then return 0 end
  local rows = GameCfg.Casting and GameCfg.Casting.Zones and GameCfg.Casting.Zones[zone.Id]
  local candidates = blast_candidates(rows)
  if #candidates == 0 then
    print("[PlayerWeapon] 爆炸落水但该水区没有 1 级竿候选鱼", zone.Id)
    return 0
  end
  local throw_cfg = ability().Throw
  local random = opts.random or math.random
  local count = random(throw_cfg.FishMin, throw_cfg.FishMax)
  for _ = 1, count do
    local fish_id = pick_blast_fish(candidates, random)
    local angle = random() * math.pi * 2
    local radius = 0.5 + random() * 1.5
    opts.fish_unit:spawn_blast_fish(fish_id, 1, {
      x = landing.x + math.cos(angle) * radius,
      y = zone.SurfaceY,
      z = landing.z + math.sin(angle) * radius,
    }, player)
  end
  return count
end

local function detonate(session, flight)
  local explosive = ability().Explosives[flight.item_id]
  if not explosive or not flight.landing then return 0 end
  local tree = session.tree
  local scale = damage_scale(tree, "explosive")
  local damage = explosive.Damage * scale
  if flight.zone then
    local ok, err = pcall(spawn_blast_fish, session.opts, flight.zone, flight.landing, flight.player)
    if ok then print("[PlayerWeapon] 爆炸落水", flight.zone.Id, flight.item_id, "保底鱼=" .. tostring(err))
    else print("[PlayerWeapon] 爆炸落水保底鱼失败", flight.zone.Id, flight.item_id, tostring(err)) end
  end
  local hit = session.opts.new_hit and session.opts.new_hit(flight.player, "explosive") or nil
  local damaged = radial_damage(session.opts, flight.landing, ability().Throw.ExplosionRadius,
    damage, hit, flight.player)
  print("[PlayerWeapon] 爆炸", flight.item_id, flight.zone and "water" or "land",
    "damage=" .. tostring(damage), "命中=" .. tostring(damaged))
  return damaged
end

local function flight_position(flight, t)
  local from, to = flight.from, flight.landing
  if not from then return { x = to.x, y = to.y, z = to.z } end
  local arc = ability().Throw.ArcHeight or 3
  return {
    x = from.x + (to.x - from.x) * t,
    y = from.y + (to.y - from.y) * t + math.sin(t * math.pi) * arc,
    z = from.z + (to.z - from.z) * t,
  }
end

-- 飞行结束：先移出在飞表并销毁视觉，再按原顺序结算落地爆炸。
local function finish_flight(session, index, flight)
  table.remove(session.flying, index)
  if flight.visual then
    local ok_d, _, reason_d = EngineRead.destroy_unit(flight.visual, "PlayerWeapon.step_flights")
    if not ok_d then print("[PlayerWeapon] 视觉销毁失败", flight.player and flight.player.UserId, flight.item_id, reason_d) end
  end
  detonate(session, flight)
end

local function move_flight_visual(flight, t)
  local next_pos = flight_position(flight, math.max(0, t))
  local pos_vec = vec(next_pos.x, next_pos.y, next_pos.z, "PlayerWeapon.step_flights.pos")
  if not pos_vec then
    print("[PlayerWeapon] 投掷物视觉位姿构造失败", flight.player and flight.player.UserId, flight.item_id)
    return
  end
  local ok_pos, _, reason_pos = EngineRead.write_field(flight.visual, "Position", pos_vec, "PlayerWeapon.step_flights")
  if not ok_pos then print("[PlayerWeapon] 投掷物视觉位姿更新失败", flight.player and flight.player.UserId, flight.item_id, tostring(reason_pos)) end
end

local function step_flights(session, now)
  for index = #session.flying, 1, -1 do
    local flight = session.flying[index]
    local t = (now - flight.start_at) / (flight.flight_sec or 0.8)
    if t >= 1 then
      finish_flight(session, index, flight)
    elseif flight.visual then
      move_flight_visual(flight, t)
    end
  end
  if #session.flying == 0 and session.has_flights then session.has_flights:set(false) end
end

local function create_visual(session, player, flight)
  session.throw_seq = session.throw_seq + 1
  local world = service("World", session.opts.world)
  if not world or type(world.CreateUnit) ~= "function" then return nil end
  local p = flight_position(flight, 0)
  local pos_vec, scale_vec = vec(p.x, p.y, p.z, "PlayerWeapon.create_visual.pos"), vec(1, 1, 1, "PlayerWeapon.create_visual.scale")
  if not pos_vec or not scale_vec then return nil end
  local ok, visual = pcall(world.CreateUnit, world, "TriggerUnit", {
    Name = "ThrowProjectile_" .. tostring(player.UserId) .. "_" .. tostring(session.throw_seq),
    PhysicsMeshId = THROW_VISUAL_MESH, Position = pos_vec, Scale = scale_vec,
  })
  if ok and visual then return visual end
  print("[PlayerWeapon] 投掷物视觉创建失败（不影响结算）", tostring(visual))
  return nil
end

local function launch(session, player, item_id, target, pre_landing, pre_zone)
  local landing, zone = pre_landing, pre_zone
  if not landing then landing, zone = resolve_landing(player, target) end
  if not landing then return nil end
  local ok_pos, from_pos = EngineRead.read_player_position(player, "PlayerWeapon.launch")
  local flight = {
    player = player, item_id = item_id, from = ok_pos and from_pos or nil,
    landing = landing, zone = zone, start_at = session.now(), flight_sec = ability().Throw.FlightSec or 0.8,
  }
  flight.visual = create_visual(session, player, flight)
  session.flying[#session.flying + 1] = flight
  if session.has_flights then session.has_flights:set(true) end
  play_anim(session.tracks, player, ability().Throw.Anim)
  print("[PlayerWeapon] 投掷", player.UserId, item_id, zone and ("落水 " .. zone.Id) or "落地")
  return flight
end

local function mag_of(session, weapon_id, size)
  local mag = session.mags[weapon_id]
  if not mag then
    mag = { ammo = size, reload_until = nil }
    session.mags[weapon_id] = mag
  end
  return mag
end

local function refresh_mag(mag, size, now)
  if mag.reload_until and now >= mag.reload_until then
    mag.reload_until = nil
    mag.ammo = size
  end
end

local function gun_mag(session, weapon_id, cfg, now)
  local size = magazine_size(session.tree.data, cfg.Magazine)
  local mag = mag_of(session, weapon_id, size)
  refresh_mag(mag, size, now)
  return mag, size
end

local function ammo_extra(weapon_id, mag, size, now, extra)
  local out = { weapon = weapon_id, ammo = mag.ammo, maxAmmo = size }
  if mag.reload_until and now then out.reloadSec = math.max(0, mag.reload_until - now) end
  if extra then for k, v in pairs(extra) do out[k] = v end end
  return out
end

local function push_ammo(session, player, weapon_id)
  local cfg = weapon_id and ability().Guns[weapon_id]
  if not cfg then return end
  local now = session.now()
  local mag, size = gun_mag(session, weapon_id, cfg, now)
  reply(session.remote, player, ammo_extra(weapon_id, mag, size, now, { ok = true, action = "ammo" }))
end

local function clear_reload(session, weapon_id)
  if weapon_id == nil then
    for _, mag in pairs(session.mags) do mag.reload_until = nil end
    return
  end
  local mag = session.mags[weapon_id]
  if mag then mag.reload_until = nil end
end

local function melee_config(weapon_id)
  return weapon_id and ability().MeleeWeapons[weapon_id] or ability().Unarmed
end

-- 徒手不吃近战伤害加成。
local function melee_scale(tree, weapon_id)
  if not weapon_id then return 1 end
  return damage_scale(tree, "melee")
end

local function attack_melee(session, player, weapon_id)
  local cfg = melee_config(weapon_id)
  if not cfg then return fail(session.remote, player, "attack", "bad-weapon", { weapon = weapon_id }) end
  local now = session.now()
  local key = weapon_id or "unarmed"
  if now - (session.melee_at[key] or 0) < cfg.IntervalSec then
    return fail(session.remote, player, "attack", "cooldown", { weapon = weapon_id })
  end
  local damage = cfg.Damage * melee_scale(session.tree, weapon_id)
  if not SwingRegistry.stage_swing(player.UserId, { damage = damage, range = cfg.Range, effect = cfg.Effect }) then
    return fail(session.remote, player, "attack", "swing-unavailable", { weapon = weapon_id })
  end
  session.melee_at[key] = now
  if not cast_melee(session.opts, player) then
    SwingRegistry.clear_swing(player.UserId)
    return fail(session.remote, player, "attack", "cast-failed", { weapon = weapon_id })
  end
  play_anim(session.tracks, player, cfg.Anim)
  print("[PlayerWeapon] 挥砍发起", player.UserId, tostring(key),
    "damage=" .. tostring(damage), "range=" .. tostring(cfg.Range))
  return reply(session.remote, player, {
    ok = true, action = "attack", weapon = weapon_id, damage = damage, range = cfg.Range,
  })
end

local function pellet_directions(fx, fy, fz, pellets, spread_deg)
  if pellets <= 1 or not finite(spread_deg) or spread_deg <= 0 then
    return { { x = fx, y = fy, z = fz } }
  end
  local dirs = {}
  for i = 1, pellets do
    local offset_deg = -spread_deg / 2 + spread_deg * (i - 1) / (pellets - 1)
    local rad = math.rad(offset_deg)
    local c, s = math.cos(rad), math.sin(rad)
    dirs[i] = { x = fx * c + fz * s, y = fy, z = -fx * s + fz * c }
  end
  return dirs
end

-- 换弹中、冷却中、空匣三类拒绝；空匣同时启动自动换弹。第一个返回值表示是否拦截。
local function gun_block(session, player, weapon_id, cfg, now, mag, size)
  if mag.reload_until then
    return true, fail(session.remote, player, "attack", "reloading", ammo_extra(weapon_id, mag, size, now))
  end
  if now - (session.fire_at[weapon_id] or 0) < cfg.IntervalSec then
    return true, fail(session.remote, player, "attack", "cooldown", ammo_extra(weapon_id, mag, size))
  end
  if mag.ammo > 0 then return false, nil end
  mag.reload_until = now + ability().GunShared.ReloadSec
  print("[PlayerWeapon] 空匣自动换弹", player.UserId, weapon_id)
  return true, fail(session.remote, player, "attack", "empty",
    ammo_extra(weapon_id, mag, size, now, { autoReload = true }))
end

local function attack_aim_direction(player, aim)
  if aim then return aim end
  local fx, fy, fz = forward_of(character_of(player), player and player.UserId)
  if not fx then return nil end
  return { x = fx, y = fy, z = fz }
end

-- 同一发子弹的效果只对每个目标挂一次。
local function apply_gun_effect(session, player, cfg, target, effect_targets)
  if not cfg.Effect or effect_targets[target] then return end
  effect_targets[target] = true
  apply_effect(session.opts, player, target, cfg.Effect)
end

local function gun_splash(session, player, cfg, target, hit_pos, scale)
  if not cfg.Splash or not hit_pos then return end
  local splash_hit = session.opts.new_hit(player, "weapon")
  local skipped = target and { player, target } or { player }
  radial_damage(session.opts, hit_pos, cfg.Splash.Radius, cfg.Splash.Damage * scale, splash_hit, skipped)
end

-- 单颗弹丸：直射命中结算一次伤害与效果，落点另算溅射。
local function fire_pellet(session, player, cfg, dir, damage, scale, effect_targets)
  local target, hit_pos = gun_hit(session.opts, player, dir)
  local hits = 0
  if target then
    local hit = session.opts.new_hit(player, "weapon")
    if session.opts.apply_hit(hit, target, damage) == true then
      hits = 1
      apply_gun_effect(session, player, cfg, target, effect_targets)
    end
  end
  gun_splash(session, player, cfg, target, hit_pos, scale)
  return hits
end

local function attack_gun(session, player, weapon_id, cfg, aim)
  local now = session.now()
  local mag, size = gun_mag(session, weapon_id, cfg, now)
  local blocked, response = gun_block(session, player, weapon_id, cfg, now, mag, size)
  if blocked then return response end
  local dir = attack_aim_direction(player, aim)
  if not dir then return fail(session.remote, player, "attack", "no-forward", { weapon = weapon_id }) end
  mag.ammo = mag.ammo - 1
  session.fire_at[weapon_id] = now
  play_anim(session.tracks, player, cfg.Anim)
  local scale = damage_scale(session.tree, "ranged")
  local dirs = pellet_directions(dir.x, dir.y, dir.z, cfg.Pellets or 1, cfg.SpreadDeg)
  local damage = cfg.Damage * scale
  local hit_count, effect_targets = 0, {}
  for _, d in ipairs(dirs) do
    hit_count = hit_count + fire_pellet(session, player, cfg, d, damage, scale, effect_targets)
  end
  print(hit_count > 0 and "[PlayerWeapon] 枪击命中" or "[PlayerWeapon] 枪击未命中",
    player.UserId, weapon_id, "ammo=" .. tostring(mag.ammo))
  return reply(session.remote, player, ammo_extra(weapon_id, mag, size, nil, { ok = true, action = "attack" }))
end

local function item_bar_entry(tree, slot)
  if not tree.get_item_bar_snapshot then return nil end
  local snapshot = tree:get_item_bar_snapshot()
  if not snapshot or not snapshot.slots then return nil end
  return snapshot.slots[slot]
end

local function explosive_at_slot(tree, slot)
  local entry = item_bar_entry(tree, slot)
  if not entry or (entry.count or 0) <= 0 then return nil end
  local definition = GameCfg.Items.Definitions[entry.itemId]
  if not definition or definition.Type ~= "爆炸物" then return nil end
  return entry.itemId
end

local function item_bar_container(data)
  return data.data and data.data.containers and data.data.containers[GameCfg.Items.ContainerId.ItemBar]
end

-- 槽位中确有指定投掷物且数量大于 0。
local function usable_throwable(entry, item_id)
  return entry ~= nil and (entry.count or 0) > 0 and entry.itemId == item_id
end

-- 扣掉一个槽位道具；扣完移除该槽位。
local function decrement_slot(container, slot)
  local current = container[slot]
  if current and current.count > 1 then current.count = current.count - 1 else container[slot] = nil end
end

local function consume_without_save(session, player, slot, item_id, payload)
  local container = item_bar_container(session.tree.data)
  local entry = container and container[slot]
  if not usable_throwable(entry, item_id) then
    return fail(session.remote, player, "throw", "empty", { slot = slot })
  end
  local landing, zone = resolve_landing(player, payload.target)
  if not landing then return fail(session.remote, player, "throw", "no-forward", { slot = slot }) end
  decrement_slot(container, slot)
  launch(session, player, item_id, payload.target, landing, zone)
  return reply(session.remote, player, { ok = true, action = "throw", itemId = item_id, slot = slot, landing = landing })
end

local function replay_throw(session, player, save, data, operation)
  return save:execute(player, data, operation, function() return nil, "expired" end, function(ok, result)
    if ok then
      result.operation = operation
      reply(session.remote, player, result)
    end
  end) == true
end

local function run_throw(session, player, slot, item_id, payload, save, data, operation)
  local landing, zone = resolve_landing(player, payload.target)
  if not landing then
    fail(session.remote, player, "throw", "no-forward", { slot = slot })
    return false
  end
  local bar_id = GameCfg.Items.ContainerId.ItemBar
  return save:execute(player, data, operation, function(draft)
    local entry = draft.data.containers[bar_id] and draft.data.containers[bar_id][slot]
    if not usable_throwable(entry, item_id) then return nil, "empty" end
    if type(draft.UpdateData) == "function" then
      draft:UpdateData(function(stored)
        decrement_slot(stored.containers[bar_id], slot)
      end, true)
    end
    return { ok = true, action = "throw", itemId = item_id, slot = slot, landing = landing }
  end, function(written, result)
    if not written then
      fail(session.remote, player, "throw", result, { slot = slot })
      return
    end
    result.operation = operation
    reply(session.remote, player, result)
    launch(session, player, item_id, payload.target, landing, zone)
  end) == true
end

-- 有存档：解析幂等请求，重放直接回放结果，否则走隔离 draft 结算。
local function consume_with_save(session, player, slot, item_id, payload, save, data)
  local request_id = payload.operation
  if request_id ~= nil and type(request_id) ~= "table" then
    return fail(session.remote, player, "throw", "bad-operation")
  end
  if request_id == nil then request_id = payload.seq end
  local operation, mode = save:resolve_request(player, data, "throw", request_id)
  if not operation then
    if mode == "replay" then return true end
    return fail(session.remote, player, "throw", "unavailable")
  end
  if mode == "replay" then return replay_throw(session, player, save, data, operation) end
  return run_throw(session, player, slot, item_id, payload, save, data, operation)
end

local function consume_throwable(session, player, slot, item_id, payload)
  local save = session.opts.save
  local data = session.tree.data
  if not save then return consume_without_save(session, player, slot, item_id, payload) end
  if type(save.resolve_request) ~= "function" or type(save.execute) ~= "function" then
    return fail(session.remote, player, "throw", "unavailable")
  end
  return consume_with_save(session, player, slot, item_id, payload, save, data)
end

local function handle_attack(session, player, payload)
  local aim, aim_ok = normalize_aim(payload.aim)
  if not aim_ok then
    fail(session.remote, player, "attack", "bad-aim")
    return false
  end
  if session.tree.memos.can_act:now() ~= true then
    SwingRegistry.clear_swing(player.UserId)
    fail(session.remote, player, "attack", "cannot-act")
    return true
  end
  if not character_of(player) then
    fail(session.remote, player, "attack", "unavailable")
    return true
  end
  local weapon_id = equipped_weapon(session.tree)
  local guns, melee = ability().Guns, ability().MeleeWeapons
  if weapon_id and guns[weapon_id] then attack_gun(session, player, weapon_id, guns[weapon_id], aim)
  elseif weapon_id and melee[weapon_id] then attack_melee(session, player, weapon_id)
  else
    if weapon_id then print("[PlayerWeapon] 武器未配置攻击数值，回落空手", player.UserId, weapon_id) end
    attack_melee(session, player, nil)
  end
  return true
end

local function handle_reload(session, player)
  if session.tree.memos.can_act:now() ~= true then
    fail(session.remote, player, "reload", "cannot-act")
    return true
  end
  local weapon_id = equipped_weapon(session.tree)
  local gun = weapon_id and ability().Guns[weapon_id]
  if not gun then return fail(session.remote, player, "reload", "not-a-gun", { weapon = weapon_id }) and true end
  local now = session.now()
  local mag, size = gun_mag(session, weapon_id, gun, now)
  if mag.reload_until then return fail(session.remote, player, "reload", "reloading", ammo_extra(weapon_id, mag, size, now)) and true end
  if mag.ammo >= size then return fail(session.remote, player, "reload", "mag-full", ammo_extra(weapon_id, mag, size)) and true end
  mag.reload_until = now + ability().GunShared.ReloadSec
  print("[PlayerWeapon] 手动换弹", player.UserId, weapon_id)
  reply(session.remote, player, ammo_extra(weapon_id, mag, size, now, { ok = true, action = "reload" }))
  return true
end

local function handle_throw(session, player, payload)
  if session.tree.memos.can_act:now() ~= true then
    fail(session.remote, player, "throw", "cannot-act")
    return true
  end
  local slot = payload.slot
  if not valid_slot(slot) then
    fail(session.remote, player, "throw", "bad-slot")
    return true
  end
  local item_id = explosive_at_slot(session.tree, slot)
  if not item_id then
    fail(session.remote, player, "throw", "bad-throwable", { slot = slot })
    return true
  end
  local target = payload.target
  if target ~= nil and not valid_throw_target(target) then
    fail(session.remote, player, "throw", "bad-target")
    return true
  end
  consume_throwable(session, player, slot, item_id, payload)
  return true
end

local function on_action(session, player, payload)
  if type(payload) ~= "table" then return false end
  if payload.action == "attack" then return handle_attack(session, player, payload) end
  if payload.action == "reload" then return handle_reload(session, player) end
  if payload.action == "throw" then return handle_throw(session, player, payload) end
  return false
end

local function cleanup_session(session, player)
  clear_reload(session)
  SwingRegistry.clear_swing(player.UserId)
  session.cleaned = true
  for index = #session.flying, 1, -1 do
    local flight = session.flying[index]
    if flight.visual then
      EngineRead.destroy_unit(flight.visual, "PlayerWeapon.on_cleanup")
    end
    session.flying[index] = nil
  end
  session.has_flights:set(false)
end

-- 近战施法门卫：只对近战槽位生效，且要求命中单位的所属玩家有已登记挥砍。
local function swing_guard(opts, player, unit, index)
  if index ~= melee_index(opts) then return true end
  local owner = nil
  local players = service("Players", opts.players_service)
  if players and type(players.GetPlayerFromCharacter) == "function" then
    owner = players:GetPlayerFromCharacter(unit)
  end
  if owner == nil and character_of(player) == unit then owner = player end
  if owner == nil then return true end
  return SwingRegistry.peek_swing(owner.UserId) ~= nil
end

function PlayerWeapon.mount(scope, tree, opts)
  opts = type(opts) == "table" and opts or {}
  local player = tree.player
  local has_flights = State.new("PlayerWeapon.has_flights", false)
  ---@type table<integer, table<string, any>>
  local flying = {}
  local session = {
    tree = tree,
    opts = opts,
    remote = opts.remote,
    now = function() return tree.clock.now() end,
    melee_at = {},
    fire_at = {},
    mags = {},
    flying = flying,
    has_flights = has_flights,
    tracks = setmetatable({}, { __mode = "k" }),
    throw_seq = 0,
    equipped = equipped_weapon(tree),
  }

  scope:phase("ThrowFlightPhase", has_flights, function(fs)
    fs:subscribe(tree.clock.on_frame, function()
      step_flights(session, session.now())
    end)
  end)

  scope:effect("WeaponEquipWatch", function(es)
    es:d(tree.states.held)
    es:d(tree.states.selected_weapon)
    es:d(tree.states.weapons)
    local weapon_id = equipped_weapon(tree)
    if session.equipped ~= weapon_id then
      SwingRegistry.clear_swing(player.UserId)
      session.equipped = weapon_id
      push_ammo(session, player, weapon_id)
    end
  end)

  if tree.actions and tree.actions.weapon then
    scope:subscribe(tree.actions.weapon, function(event)
      event.result = on_action(session, player, event.payload)
    end)
  end

  scope:on_cleanup(function()
    cleanup_session(session, player)
  end)

  return {
    handle = function(_, payload) return on_action(session, player, payload) end,
    guard = function(_, unit, index)
      return swing_guard(opts, player, unit, index)
    end,
  }
end

return PlayerWeapon
