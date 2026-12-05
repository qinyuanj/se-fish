local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local SwingRegistry = require("server.rules.swing_registry")
local State = require("common.packages.spoke.api").State
local WeaponShared = require("server.gameplay.player_tree.weapon.shared")
local WeaponCombat = require("server.gameplay.player_tree.weapon.combat")
local WeaponThrow = require("server.gameplay.player_tree.weapon.throw")

local PlayerWeapon = {}

local DEFAULT_THROW_VISUAL_MESH = "official://mesh/400814"

---@param item_id string|nil
---@return string
local function resolve_throw_mesh(item_id)
  local def = type(item_id) == "string" and GameCfg.Items.Definitions[item_id] or nil
  ---@cast def table<string, any>?
  local mesh = def and def.Visual and def.Visual.Mesh
  if type(mesh) ~= "string" or mesh == "" then
    local cat = GameCfg.PlaceholderAssets and GameCfg.PlaceholderAssets.Categories and GameCfg.PlaceholderAssets.Categories["爆炸物"]
    mesh = cat and cat.Mesh or nil
  end
  if type(mesh) == "string" and mesh ~= "" then
    return mesh
  end
  return DEFAULT_THROW_VISUAL_MESH
end

---@param item_id string|nil
---@return number, number, number
local function resolve_throw_scale(item_id)
  local def = type(item_id) == "string" and GameCfg.Items.Definitions[item_id] or nil
  ---@cast def table<string, any>?
  local vs = def and def.Visual and def.Visual.Scale
  if vs == nil then
    local cat = GameCfg.PlaceholderAssets and GameCfg.PlaceholderAssets.Categories and GameCfg.PlaceholderAssets.Categories["爆炸物"]
    vs = cat and cat.Scale or nil
  end
  if Number.is_finite_number(vs) and vs > 0 then
    return vs, vs, vs
  end
  if type(vs) == "table" and Number.is_finite_number(vs.x) and Number.is_finite_number(vs.y) and Number.is_finite_number(vs.z)
      and vs.x > 0 and vs.y > 0 and vs.z > 0 then
    return vs.x, vs.y, vs.z
  end
  return 0.25, 0.25, 0.25
end

---@param opts table<string, any>
---@param player any
---@param seq integer
---@param pos { x: number, y: number, z: number }
---@param item_id string|nil
---@return any|nil
local function create_throw_visual(opts, player, seq, pos, item_id)
  local world = WeaponShared.service("World", opts.world)
  if world and type(world.CreateUnit) == "function" then
    local pos_vec = WeaponShared.vec(pos.x, pos.y, pos.z, "PlayerWeapon.create_visual.pos")
    local sx, sy, sz = resolve_throw_scale(item_id)
    local scale_vec = WeaponShared.vec(sx, sy, sz, "PlayerWeapon.create_visual.scale")
    if pos_vec and scale_vec then
      local ok, visual = pcall(world.CreateUnit, world, "WorldUnit", {
        Name = "ThrowProjectile_" .. tostring(player.UserId) .. "_" .. tostring(seq),
        RenderMeshId = resolve_throw_mesh(item_id),
        Position = pos_vec,
        Scale = scale_vec,
        PhysicsActive = false,
        GravityEnabled = false,
        CanCollide = false,
        CanTouch = false,
        CanTrigger = false,
        CanQuery = false,
        Liftable = false,
        ModelVisible = true,
      })
      if ok and visual then return visual end
      print("[PlayerWeapon] 投掷物视觉创建失败（不影响结算）", tostring(visual))
    end
  end
  return nil
end

local ACTION_HANDLERS = {
  attack = function(session, player, payload) return WeaponCombat.handle_attack(session, player, payload) end,
  reload = function(session, player) return WeaponCombat.handle_reload(session, player) end,
  throw = function(session, player, payload) return WeaponThrow.handle_throw(session, player, payload) end,
}

--- 在玩家 Spoke 会话上挂载武器与投掷物系统。
---@param scope any
---@param tree table<string, any>
---@param opts? table<string, any>
---@return { handle: fun(self: any, payload: any): boolean, guard: fun(self: any, unit: any, index: any): boolean }
function PlayerWeapon.mount(scope, tree, opts)
  opts = type(opts) == "table" and opts or {}
  local player = tree.player
  local has_flights = State.new("PlayerWeapon.has_flights", false)
  ---@type PlayerWeaponFlight[]
  local flying = {}
  ---@type PlayerWeaponSession
  local session = {
    tree = tree, opts = opts, remote = opts.remote,
    now = function() return tree.clock.now() end,
    melee_at = {}, fire_at = {}, mags = {}, flying = flying, has_flights = has_flights,
    tracks = setmetatable({}, { __mode = "k" }), throw_seq = 0, equipped = WeaponShared.equipped_weapon(tree),
    create_throw_visual = create_throw_visual,
  }

  local function dispatch(payload)
    if type(payload) ~= "table" then return false end
    local handler = ACTION_HANDLERS[payload.action]
    return handler and handler(session, player, payload) or false
  end

  scope:phase("ThrowFlightPhase", has_flights, function(fs)
    fs:subscribe(tree.clock.on_frame, function() WeaponThrow.step_flights(session, session.now()) end)
  end)

  scope:effect("WeaponEquipWatch", function(es)
    es:d(tree.states.held); es:d(tree.states.selected_weapon); es:d(tree.states.weapons)
    local weapon_id = WeaponShared.equipped_weapon(tree)
    if session.equipped ~= weapon_id then
      SwingRegistry.clear_swing(player.UserId)
      session.equipped = weapon_id
      local cfg = weapon_id and GameCfg.Ability.Guns[weapon_id]
      if weapon_id and cfg then
        local now = session.now()
        local mag, size = WeaponCombat.gun_mag(session, weapon_id, cfg, now)
        WeaponShared.reply(session.remote, player, WeaponCombat.ammo_extra(weapon_id, mag, size, now, { ok = true, action = "ammo" }))
      end
    end
  end)

  if tree.actions and tree.actions.weapon then
    scope:subscribe(tree.actions.weapon, function(event) event.result = dispatch(event.payload) end)
  end

  scope:on_cleanup(function()
    for _, mag in pairs(session.mags) do mag.reload_until = nil end
    SwingRegistry.clear_swing(player.UserId)
    session.cleaned = true
    for index = #session.flying, 1, -1 do
      local flight = session.flying[index]
      if flight.visual then EngineRead.destroy_unit(flight.visual, "PlayerWeapon.on_cleanup") end
      session.flying[index] = nil
    end
    session.has_flights:set(false)
  end)

  return {
    handle = function(_, payload) return dispatch(payload) end,
    guard = function(_, unit, index)
      if index ~= WeaponCombat.melee_index(opts) then return true end
      local players = WeaponShared.service("Players", opts.players_service)
      local owner = (players and type(players.GetPlayerFromCharacter) == "function") and players:GetPlayerFromCharacter(unit) or nil
      if owner == nil and WeaponShared.character_of(player) == unit then owner = player end
      return owner == nil or SwingRegistry.peek_swing(owner.UserId) ~= nil
    end,
  }
end

PlayerWeapon.handle_attack = WeaponCombat.handle_attack

return PlayerWeapon
