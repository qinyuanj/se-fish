-- 玩家武器共用辅助（L2 server.gameplay）：引擎对象读取、朝向、动画、伤害倍率与范围结算。
local EngineRead = require("common.host.engine_read")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local RemoteSend = require("server.host.remote_send")

local PlayerWeaponShared = {}

local ATTACK_ANIM_FILTER = 30
local ATTACK_ANIM_PRIORITY = 2
local finite = Number.is_finite_number

---@class PlayerWeaponFlight
---@field player any
---@field item_id string
---@field from { x: number, y: number, z: number }|nil
---@field landing { x: number, y: number, z: number }
---@field zone table|nil
---@field start_at number
---@field flight_sec number
---@field visual any

---@class PlayerWeaponMag
---@field ammo number
---@field reload_until number|nil

---@class PlayerWeaponSession
---@field tree table<string, any>
---@field opts table<string, any>
---@field remote any
---@field now fun(): number
---@field melee_at table<string, number>
---@field fire_at table<string, number>
---@field mags table<string, PlayerWeaponMag>
---@field flying PlayerWeaponFlight[]
---@field has_flights any
---@field tracks table<any, table<any, any>>
---@field throw_seq integer
---@field equipped string|nil
---@field cleaned? boolean
---@field create_throw_visual? fun(opts: table<string, any>, player: any, seq: integer, pos: { x: number, y: number, z: number }, item_id?: string): any

local send_reply = RemoteSend.client_sender({
  tag = "PlayerWeapon", channel = Protocol.S2C.WeaponResult, context = "PlayerWeapon.reply", field = "action",
})

--- 构造引擎 Vector3，不可用时返回 nil。
---@param x number
---@param y number
---@param z number
---@param context? string
---@return any|nil
function PlayerWeaponShared.vec(x, y, z, context)
  local ok, v = EngineRead.new_vector3(x, y, z, context or "PlayerWeapon.vec")
  return ok and v or nil
end

--- 向玩家下发武器操作回执。
---@param remote any
---@param player any
---@param payload table|nil
---@return table|nil
function PlayerWeaponShared.reply(remote, player, payload)
  return send_reply(remote, player, payload)
end

--- 记录拒绝日志并向玩家返回失败回执。
---@param remote any
---@param player any
---@param action string
---@param reason string
---@param extra? table<string, any>
---@return table|nil
function PlayerWeaponShared.fail(remote, player, action, reason, extra)
  print("[PlayerWeapon] 拒绝", player and player.UserId, tostring(action), reason)
  local payload = { ok = false, action = action, reason = reason }
  if type(extra) == "table" then
    for k, v in pairs(extra) do payload[k] = v end
  end
  return send_reply(remote, player, payload)
end

--- 获取注入或引擎内置服务。
---@param name string
---@param injected? any
---@return any|nil
function PlayerWeaponShared.service(name, injected)
  if injected ~= nil then return injected end
  local ok, value, reason = EngineRead.get_service(name, "PlayerWeapon.service:" .. tostring(name))
  if ok then return value end
  print("[PlayerWeapon] 获取服务失败", tostring(name), tostring(reason))
  return nil
end

--- 读取玩家当前角色对象。
---@param player any
---@return any|nil
function PlayerWeaponShared.character_of(player)
  local _, character = EngineRead.read_character(player, "PlayerWeapon.character_of")
  return character
end

--- 解析玩家当前持有的有效武器 ID。
---@param tree table<string, any>
---@return string|nil
function PlayerWeaponShared.equipped_weapon(tree)
  local held = tree.states.held and tree.states.held:now() or nil
  local weapons = tree.states.weapons and tree.states.weapons:now() or {}
  if type(held) == "table" and held.kind == "weapon" and held.id ~= nil and (weapons[held.id] or 0) > 0 then
    return held.id
  end
  local selected = tree.states.selected_weapon and tree.states.selected_weapon:now() or nil
  return (selected ~= nil and (weapons[selected] or 0) > 0) and selected or nil
end

--- 读取指定武器类别的伤害倍率。
---@param tree table<string, any>
---@param kind string
---@return number
function PlayerWeaponShared.damage_scale(tree, kind)
  local scales = tree.memos.weapon_damage_scales and tree.memos.weapon_damage_scales:now() or nil
  local scale = scales and scales[kind] or 1
  return (finite(scale) and scale > 0) and scale or 1
end

--- 读取角色单位前向向量分量。
---@param character any
---@param user_id any
---@return number|nil fx
---@return number|nil fy
---@return number|nil fz
function PlayerWeaponShared.forward_of(character, user_id)
  if not EngineRead.is_object(character) then
    print("[PlayerWeapon] 角色朝向读取失败", tostring(user_id), "no-character")
    return nil
  end
  local ok_rot, rotation, rot_reason = EngineRead.read_field(character, "Rotation", "PlayerWeapon.forward_of")
  if not ok_rot then
    print("[PlayerWeapon] 角色朝向读取失败", tostring(user_id), tostring(rot_reason))
    return nil
  end
  local ok_fwd, forward, fwd_reason = EngineRead.call_method(rotation, "GetForward", "PlayerWeapon.forward_of")
  if not ok_fwd then
    print("[PlayerWeapon] 角色朝向读取失败", tostring(user_id), tostring(fwd_reason))
    return nil
  end
  local ok_v, v, vec_reason = EngineRead.read_vec3(forward, "PlayerWeapon.forward_of")
  if not ok_v or not v then
    print("[PlayerWeapon] 角色朝向读取失败", tostring(user_id), tostring(vec_reason))
    return nil
  end
  local length = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
  if not finite(length) or length < 1e-6 then
    print("[PlayerWeapon] 角色朝向读取失败", tostring(user_id), "zero-forward")
    return nil
  end
  return v.x / length, v.y / length, v.z / length
end

--- 播放角色攻击或投掷动作。
---@param tracks table<any, table<any, any>>
---@param player any
---@param anim any
---@return boolean
function PlayerWeaponShared.play_anim(tracks, player, anim)
  local character = PlayerWeaponShared.character_of(player)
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
      if not EngineRead.write_field(track, "Priority", ATTACK_ANIM_PRIORITY, "PlayerWeapon.play_anim") then
        print("[PlayerWeapon] 出手动作优先级设置失败，按默认优先级播", tostring(anim))
      end
      by_character[anim] = track
    end
    track:Play(0.05, 1, 1)
  end)
  if not ok then print("[PlayerWeapon] 出手动作播放失败", player.UserId, tostring(anim), tostring(err)) end
  return ok
end

local function read_official_mesh_scale(carrier, body)
  local fish_id = type(carrier) == "table" and carrier.fish_id or nil
  if type(fish_id) == "string" and fish_id ~= "" and FishCustomAssets.get_species_asset(fish_id) == nil then
    local species = GameCfg.Fish and GameCfg.Fish[fish_id] or nil
    if species ~= nil then
      local os = FishCustomAssets.official_mesh_scale(species)
      if type(os) == "number" and os > 0 and os < 1 then return os end
    end
  end
  if body ~= nil then
    local ok_m, mesh = pcall(function() return body.RenderMeshId end) -- 静默探测官方占位网格 ID，避免无此字段单位刷错
    if ok_m and type(mesh) == "string" and mesh ~= "" then
      local os = FishCustomAssets.OfficialFishScale and FishCustomAssets.OfficialFishScale[mesh] or nil
      if type(os) == "number" and os > 0 and os < 1 then return os end
    end
  end
  return 1.0
end

--- 计算活鱼载体的水平命中包络半径（含官方占位网格逆缩放补偿与真实 Size 兜底）。
---@param carrier any
---@return number
function PlayerWeaponShared.carrier_envelope_radius(carrier)
  local body = type(carrier) == "table" and carrier.body or nil
  local raw_s, half_size = 1.0, 0.0
  if body ~= nil then
    local ok_s, sc = EngineRead.read_field(body, "Scale", "PlayerWeapon.carrier_scale")
    if ok_s and sc ~= nil then
      local ok_v, v = EngineRead.read_vec3(sc, "PlayerWeapon.carrier_scale")
      if ok_v and v then
        local span_s = math.max(v.x or 0, v.z or 0)
        if span_s > 0 then raw_s = span_s end
      end
    end
    local ok_sz, sz = pcall(function() return body.Size end) -- 静默探测引擎包围尺寸，避免无 Size 属性单位刷错
    if ok_sz and sz ~= nil then
      local ok_sv, sv = EngineRead.read_vec3(sz, "PlayerWeapon.carrier_size")
      if ok_sv and sv then
        local span = math.max(sv.x or 0, sv.z or 0)
        if span > 0 then half_size = span * 0.5 end
      end
    end
  end
  local effective_scale = math.max(1.0, raw_s / read_official_mesh_scale(carrier, body))
  return math.min(2.6, math.max(0.8, math.max(effective_scale * 0.65, half_size)))
end

local function is_skipped_target(target, skip)
  if skip == nil then return false end
  if type(skip) == "table" and skip[1] ~= nil then
    for _, entry in ipairs(skip) do
      if entry == target then return true end
    end
    return false
  end
  return target == skip
end

--- 水平半径内范围伤害结算（覆盖在线玩家与活鱼，活鱼自动叠加鱼体包络半径）。
---@param opts table<string, any>
---@param center { x?: number, y?: number, z?: number }|nil
---@param radius number
---@param amount number
---@param hit any
---@param skip? any
---@return integer
function PlayerWeaponShared.radial_damage(opts, center, radius, amount, hit, skip)
  if not hit or not center or type(opts.apply_hit) ~= "function" then return 0 end
  local damaged = 0
  local function try_hit(target, pos, extra_radius)
    if not pos then return end
    local dx, dz = (center.x or 0) - (pos.x or 0), (center.z or 0) - (pos.z or 0)
    local reach = radius + (extra_radius or 0)
    if math.sqrt(dx * dx + dz * dz) <= reach and opts.apply_hit(hit, target, amount) == true then
      damaged = damaged + 1
    end
  end

  local players = opts.players_service or PlayerWeaponShared.service("Players", nil)
  local list = {}
  if players and type(players.GetPlayers) == "function" then
    local ok, got = pcall(players.GetPlayers, players)
    if not ok then print("[PlayerWeapon] radial_damage 读取在线玩家失败", tostring(got))
    elseif type(got) ~= "table" then print("[PlayerWeapon] radial_damage 读取在线玩家失败", "invalid=" .. type(got))
    else list = got end
  end
  for _, target in ipairs(list) do
    if not is_skipped_target(target, skip) then
      local ok_pos, pos = EngineRead.read_player_position(target, "PlayerWeapon.radial_damage")
      try_hit(target, ok_pos and pos or nil, 0)
    end
  end

  local fish = opts.fish_unit
  if fish and type(fish.Fish) == "table" then
    for _, entry in pairs(fish.Fish) do
      local carrier = entry and entry.carrier
      if carrier and not is_skipped_target(carrier, skip) then
        local body = carrier.body
        local ok_pos, pos = EngineRead.read_position(body, "PlayerWeapon.radial_damage.fish")
        local env_r = PlayerWeaponShared.carrier_envelope_radius(carrier)
        try_hit(carrier, ok_pos and pos or nil, env_r)
      end
    end
  end
  return damaged
end

return PlayerWeaponShared
