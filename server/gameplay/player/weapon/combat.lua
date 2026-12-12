-- 玩家武器近战挥砍、枪械射击与换弹逻辑（L2 server.gameplay）。
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local SwingRegistry = require("server.rules.swing_registry")
local WeaponShared = require("server.gameplay.player.weapon.shared")

local PlayerWeaponCombat = {}

local finite = Number.is_finite_number
local vec = WeaponShared.vec
local reply = WeaponShared.reply
local fail = WeaponShared.fail
local service = WeaponShared.service
local character_of = WeaponShared.character_of
local equipped_weapon = WeaponShared.equipped_weapon
local damage_scale = WeaponShared.damage_scale
local forward_of = WeaponShared.forward_of
local play_anim = WeaponShared.play_anim
local radial_damage = WeaponShared.radial_damage

--- 查找近战挥砍技能索引。
---@param opts table<string, any>
---@return integer|nil
function PlayerWeaponCombat.melee_index(opts)
  if opts.ability and type(opts.ability.MeleeIndex) == "function" then return opts.ability.MeleeIndex() end
  for _, entry in ipairs(GameCfg.Ability.InitialAbilities or {}) do
    if entry.AnchorBehavior == "melee_hit" then return entry.Index end
  end
  return nil
end

local function carrier_envelope_radius(carrier)
  local body = type(carrier) == "table" and carrier.body or nil
  local max_s = 1.0
  if body ~= nil then
    local ok_s, sc = EngineRead.read_field(body, "Scale", "PlayerWeapon.carrier_scale")
    if ok_s and sc ~= nil then
      local ok_v, v = EngineRead.read_vec3(sc, "PlayerWeapon.carrier_scale")
      if ok_v and v then
        max_s = math.max(max_s, v.x or 1, v.z or 1)
      end
    end
  end
  return math.min(2.4, math.max(0.8, max_s * 0.65))
end

local function scan_ray_fish_envelope(opts, origin, dir, max_dist)
  local fc = opts.fish_carrier
  local carriers = type(fc) == "table" and fc.carriers or nil
  if type(carriers) ~= "table" then return nil, nil end
  local best_carrier, best_t, best_pos = nil, max_dist, nil
  for _, carrier in pairs(carriers) do
    if type(carrier) == "table" and carrier.dead ~= true then
      local unit = carrier.receiver or carrier.body
      local ok_fp, fp = EngineRead.read_position(unit, "PlayerWeapon.gun_envelope")
      if ok_fp and fp then
        local vx, vy, vz = fp.x - origin.x, fp.y - origin.y, fp.z - origin.z
        local t = vx * dir.x + vy * dir.y + vz * dir.z
        if t >= 0 and t <= best_t then
          local cx, cy, cz = origin.x + dir.x * t, origin.y + dir.y * t, origin.z + dir.z * t
          local dx, dy, dz = fp.x - cx, fp.y - cy, fp.z - cz
          local radius = carrier_envelope_radius(carrier)
          if (dx * dx + dz * dz) <= (radius * radius) and math.abs(dy) <= (radius + 1.2) then
            best_carrier, best_t, best_pos = carrier, t, { x = cx, y = cy, z = cz }
          end
        end
      end
    end
  end
  return best_carrier, best_pos
end

---@param opts table<string, any>
---@param player any
---@param aim { x: number, y: number, z: number }|nil
---@return any|nil target
---@return { x: number, y: number, z: number }|nil hit_pos
local function gun_hit(opts, player, aim)
  local character = character_of(player)
  local ok_pos, pos = EngineRead.read_position(character, "PlayerWeapon.gun_hit")
  if not ok_pos or not pos then return nil, nil end
  local dir = aim
  if not dir then
    local _, uid = EngineRead.read_user_id(player, "PlayerWeapon.gun_hit")
    local fx, fy, fz = forward_of(character, uid)
    if not fx or not fy or not fz then return nil, nil end
    dir = { x = fx, y = fy, z = fz }
  end
  local range = GameCfg.Ability.GunShared.Range or 30
  local origin = { x = pos.x, y = pos.y + 1, z = pos.z }
  local end_pos = { x = origin.x + dir.x * range, y = origin.y + dir.y * range, z = origin.z + dir.z * range }

  local physics = service("PhysicsService", opts.physics)
  local hit
  if physics and type(physics.Raycast) == "function" then
    local params
    if RaycastParams then
      local ok_rp, created = pcall(RaycastParams.New)
      if ok_rp and created then
        created.FilterDescendantsInstances = { character }
        params = created
      else
        print("[PlayerWeapon] RaycastParams.New 失败", player and player.UserId, tostring(created))
      end
    end
    local ray_origin = vec(origin.x, origin.y, origin.z, "PlayerWeapon.gun_hit.origin")
    local ray_dir = vec(dir.x * range, dir.y * range, dir.z * range, "PlayerWeapon.gun_hit.dir")
    if ray_origin and ray_dir then
      local ok_ray, res = pcall(function() return physics:Raycast(ray_origin, ray_dir, params) end)
      if ok_ray then hit = res
      else print("[PlayerWeapon] 射线检测失败", player and player.UserId, tostring(res)) end
    end
  end
  if not hit then
    local env_target, env_pos = scan_ray_fish_envelope(opts, origin, dir, range)
    if env_target then return env_target, env_pos end
    return nil, end_pos
  end

  local ok_inst, hit_inst = EngineRead.read_field(hit, "Instance", "PlayerWeapon.gun_hit")
  if not ok_inst or not hit_inst then return nil, end_pos end
  local hit_pos = select(2, EngineRead.read_position(hit, "PlayerWeapon.gun_hit")) or end_pos
  local players = service("Players", opts.players_service)
  local target = (players and type(players.GetPlayerFromCharacter) == "function") and players:GetPlayerFromCharacter(hit_inst) or nil
  if not target and opts.fish_carrier and type(opts.fish_carrier.resolve_carrier) == "function" then
    target = opts.fish_carrier:resolve_carrier(hit_inst)
  end
  if not target then
    local dx, dy, dz = hit_pos.x - origin.x, hit_pos.y - origin.y, hit_pos.z - origin.z
    local wall_dist = math.min(range, math.sqrt(dx * dx + dy * dy + dz * dz))
    local env_target, env_pos = scan_ray_fish_envelope(opts, origin, dir, wall_dist)
    if env_target then return env_target, env_pos end
  end
  return target, hit_pos
end

--- 读取并推进指定枪械弹匣状态。
---@param session PlayerWeaponSession
---@param weapon_id string
---@param cfg table<string, any>
---@param now number
---@return PlayerWeaponMag mag
---@return number size
function PlayerWeaponCombat.gun_mag(session, weapon_id, cfg, now)
  local data = session.tree.data
  local size = cfg.Magazine
  if data and type(data.magazine_size) == "function" then
    local ok, computed = pcall(data.magazine_size, data, cfg.Magazine)
    if ok and finite(computed) then size = computed
    else
      print("[PlayerWeapon] magazine_size 计算失败，回退基础弹匣",
        data.Player and data.Player.UserId, ok and ("invalid=" .. tostring(computed)) or tostring(computed))
    end
  end
  local mag = session.mags[weapon_id]
  if not mag then
    mag = { ammo = size, reload_until = nil }
    session.mags[weapon_id] = mag
  end
  if mag.reload_until and now >= mag.reload_until then
    mag.reload_until = nil
    mag.ammo = size
  end
  return mag, size
end

--- 组装武器弹药与换弹回执附加载荷。
---@param weapon_id string
---@param mag PlayerWeaponMag
---@param size number
---@param now? number|nil
---@param extra? table<string, any>
---@return table<string, any>
function PlayerWeaponCombat.ammo_extra(weapon_id, mag, size, now, extra)
  local out = { weapon = weapon_id, ammo = mag.ammo, maxAmmo = size }
  if mag.reload_until and now then out.reloadSec = math.max(0, mag.reload_until - now) end
  if extra then for k, v in pairs(extra) do out[k] = v end end
  return out
end

local gun_mag = PlayerWeaponCombat.gun_mag
local ammo_extra = PlayerWeaponCombat.ammo_extra

---@param session PlayerWeaponSession
---@return table<string, any>|nil
local function read_gm_locks(session)
  local states = session and session.tree and session.tree.states
  local sig = type(states) == "table" and states.gm_locks or nil
  if type(sig) == "table" and type(sig.now) == "function" then
    local locks = sig:now()
    return type(locks) == "table" and locks or nil
  end
  return nil
end

---@param session PlayerWeaponSession
---@param player any
---@param weapon_id string|nil
---@return table|nil
local function attack_melee(session, player, weapon_id)
  local cfg = weapon_id and GameCfg.Ability.MeleeWeapons[weapon_id] or GameCfg.Ability.Unarmed
  if not cfg then return fail(session.remote, player, "attack", "bad-weapon", { weapon = weapon_id }) end
  local now, key = session.now(), weapon_id or "unarmed"
  local locks = read_gm_locks(session)
  local no_cooldown = locks ~= nil and locks.no_cooldown == true
  if not no_cooldown and now - (session.melee_at[key] or 0) < cfg.IntervalSec then
    return fail(session.remote, player, "attack", "cooldown", { weapon = weapon_id })
  end
  local damage = cfg.Damage * (weapon_id and damage_scale(session.tree, "melee") or 1)
  if not SwingRegistry.stage_swing(player.UserId, { damage = damage, range = cfg.Range, effect = cfg.Effect }) then
    return fail(session.remote, player, "attack", "swing-unavailable", { weapon = weapon_id })
  end
  session.melee_at[key] = now
  local index, character = PlayerWeaponCombat.melee_index(session.opts), character_of(player)
  local caster = session.opts.ability and session.opts.ability.cast_ability
  local cast_ok = false
  if index ~= nil and character and type(caster) == "function" then
    local ok, cast = pcall(caster, character, index)
    if ok then cast_ok = cast == true
    else print("[PlayerWeapon] 挥砍施法失败", player.UserId, tostring(cast)) end
  end
  if not cast_ok then
    SwingRegistry.clear_swing(player.UserId)
    return fail(session.remote, player, "attack", "cast-failed", { weapon = weapon_id })
  end
  play_anim(session.tracks, player, cfg.Anim)
  print("[PlayerWeapon] 挥砍发起", player.UserId, tostring(key), "damage=" .. tostring(damage), "range=" .. tostring(cfg.Range))
  return reply(session.remote, player, { ok = true, action = "attack", weapon = weapon_id, damage = damage, range = cfg.Range })
end

---@param session PlayerWeaponSession
---@param player any
---@param weapon_id string
---@param cfg table<string, any>
---@param aim { x: number, y: number, z: number }|nil
---@return table|nil
local function attack_gun(session, player, weapon_id, cfg, aim)
  local now = session.now()
  local locks = read_gm_locks(session)
  local no_cooldown = locks ~= nil and locks.no_cooldown == true
  local infinite_ammo = locks ~= nil and locks.infinite_ammo == true
  local mag, size = gun_mag(session, weapon_id, cfg, now)
  if infinite_ammo and (mag.reload_until or mag.ammo <= 0) then
    mag.reload_until = nil
    mag.ammo = size
  end
  if mag.reload_until then
    return fail(session.remote, player, "attack", "reloading", ammo_extra(weapon_id, mag, size, now))
  end
  if not no_cooldown and now - (session.fire_at[weapon_id] or 0) < cfg.IntervalSec then
    return fail(session.remote, player, "attack", "cooldown", ammo_extra(weapon_id, mag, size))
  end
  if mag.ammo <= 0 then
    mag.reload_until = now + GameCfg.Ability.GunShared.ReloadSec
    print("[PlayerWeapon] 空匣自动换弹", player.UserId, weapon_id)
    return fail(session.remote, player, "attack", "empty", ammo_extra(weapon_id, mag, size, now, { autoReload = true }))
  end
  local dir = aim
  if not dir then
    local fx, fy, fz = forward_of(character_of(player), player and player.UserId)
    if not fx or not fy or not fz then return fail(session.remote, player, "attack", "no-forward", { weapon = weapon_id }) end
    dir = { x = fx, y = fy, z = fz }
  end
  if not infinite_ammo then
    mag.ammo = mag.ammo - 1
  end
  session.fire_at[weapon_id] = now
  play_anim(session.tracks, player, cfg.Anim)
  local scale = damage_scale(session.tree, "ranged")
  local pellets, spread = cfg.Pellets or 1, cfg.SpreadDeg
  local dirs = { { x = dir.x, y = dir.y, z = dir.z } }
  if pellets > 1 and finite(spread) and spread > 0 then
    dirs = {}
    for i = 1, pellets do
      local rad = math.rad(-spread / 2 + spread * (i - 1) / (pellets - 1))
      local c, s = math.cos(rad), math.sin(rad)
      dirs[i] = { x = dir.x * c + dir.z * s, y = dir.y, z = -dir.x * s + dir.z * c }
    end
  end
  local damage, hit_count, effect_targets = cfg.Damage * scale, 0, {}
  for _, d in ipairs(dirs) do
    local target, hit_pos = gun_hit(session.opts, player, d)
    if target and session.opts.apply_hit(session.opts.new_hit(player, "weapon"), target, damage) == true then
      hit_count = hit_count + 1
      if cfg.Effect and not effect_targets[target] then
        effect_targets[target] = true
        if type(cfg.Effect) == "table" and type(cfg.Effect.Kind) == "string" and type(session.opts.apply_effect) == "function" then
          local ok, err = pcall(session.opts.apply_effect, player, target, cfg.Effect.Kind)
          if not ok then print("[PlayerWeapon] 武器特效应用失败", tostring(err)) end
        end
      end
    end
    if cfg.Splash and hit_pos then
      radial_damage(session.opts, hit_pos, cfg.Splash.Radius, cfg.Splash.Damage * scale,
        session.opts.new_hit(player, "weapon"), target and { player, target } or { player })
    end
  end
  print(hit_count > 0 and "[PlayerWeapon] 枪击命中" or "[PlayerWeapon] 枪击未命中", player.UserId, weapon_id, "ammo=" .. tostring(mag.ammo))
  return reply(session.remote, player, ammo_extra(weapon_id, mag, size, nil, { ok = true, action = "attack" }))
end

--- 处理近战/枪械攻击请求。
---@param session PlayerWeaponSession
---@param player any
---@param payload table<string, any>
---@return boolean
function PlayerWeaponCombat.handle_attack(session, player, payload)
  local aim = payload.aim
  if aim ~= nil then
    if type(aim) ~= "table" or not finite(aim.x) or not finite(aim.y) or not finite(aim.z) then
      fail(session.remote, player, "attack", "bad-aim"); return false
    end
    local length = math.sqrt(aim.x * aim.x + aim.y * aim.y + aim.z * aim.z)
    if not finite(length) or length < 1e-6 then
      fail(session.remote, player, "attack", "bad-aim"); return false
    end
    aim = { x = aim.x / length, y = aim.y / length, z = aim.z / length }
  end
  if session.tree.memos.can_act:now() ~= true then
    SwingRegistry.clear_swing(player.UserId)
    fail(session.remote, player, "attack", "cannot-act"); return true
  end
  if not character_of(player) then
    fail(session.remote, player, "attack", "unavailable"); return true
  end
  local weapon_id = equipped_weapon(session.tree)
  local guns, melee = GameCfg.Ability.Guns, GameCfg.Ability.MeleeWeapons
  if weapon_id and (guns[weapon_id] or melee[weapon_id]) and type(session.tree.set_held) == "function" then
    local held = session.tree.states and session.tree.states.held and session.tree.states.held:now() or nil
    if type(held) ~= "table" or held.kind ~= "weapon" or held.id ~= weapon_id then
      session.tree:set_held({ kind = "weapon", id = weapon_id })
    end
  end
  if weapon_id and guns[weapon_id] then attack_gun(session, player, weapon_id, guns[weapon_id], aim)
  elseif weapon_id and melee[weapon_id] then attack_melee(session, player, weapon_id)
  else
    if weapon_id then print("[PlayerWeapon] 武器未配置攻击数值，回落空手", player.UserId, weapon_id) end
    attack_melee(session, player, nil)
  end
  return true
end

--- 处理手动换弹请求。
---@param session PlayerWeaponSession
---@param player any
---@return boolean
function PlayerWeaponCombat.handle_reload(session, player)
  if session.tree.memos.can_act:now() ~= true then
    fail(session.remote, player, "reload", "cannot-act"); return true
  end
  local weapon_id = equipped_weapon(session.tree)
  local gun = weapon_id and GameCfg.Ability.Guns[weapon_id]
  if not weapon_id or not gun then
    fail(session.remote, player, "reload", "not-a-gun", { weapon = weapon_id })
    return true
  end
  local now = session.now()
  local mag, size = gun_mag(session, weapon_id, gun, now)
  if mag.reload_until then
    fail(session.remote, player, "reload", "reloading", ammo_extra(weapon_id, mag, size, now))
    return true
  end
  if mag.ammo >= size then
    fail(session.remote, player, "reload", "mag-full", ammo_extra(weapon_id, mag, size))
    return true
  end
  mag.reload_until = now + GameCfg.Ability.GunShared.ReloadSec
  print("[PlayerWeapon] 手动换弹", player.UserId, weapon_id)
  reply(session.remote, player, ammo_extra(weapon_id, mag, size, now, { ok = true, action = "reload" }))
  return true
end

return PlayerWeaponCombat
