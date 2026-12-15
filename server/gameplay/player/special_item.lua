-- 特殊道具相位入口（L2 server.gameplay）：协调选中道具、占位兜底与 Spoke 相位生命周期。
local BodyRead = require("server.host.body_read")
local BodyScale = require("common.rules.body_scale")
local EngineRead = require("common.host.engine_read")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local SpecialItem = require("common.rules.special_item")
local SpecialItemGodzilla = require("server.gameplay.player.special_item.godzilla")
local SpecialItemShared = require("server.gameplay.player.special_item.shared")
local SpecialItemWings = require("server.gameplay.player.special_item.wings")
local State = require("common.packages.spoke.api").State

local SpecialItemPhase = {}

local CLEANUP_RETRY_SEC = SpecialItemShared.CLEANUP_RETRY_SEC
local CLEANUP_RETRIES = SpecialItemShared.CLEANUP_RETRIES
local breath_remaining = SpecialItemShared.breath_remaining
local character_of = SpecialItemShared.character_of
local destroy_unit = SpecialItemShared.destroy_unit
local engine_call = SpecialItemShared.engine_call
local publish = SpecialItemShared.publish
local rate_limited = SpecialItemShared.rate_limited
local reset_flight_state = SpecialItemShared.reset_flight_state

local function resolve_placeholder_transform(desired, visual, scale_factor)
  local entry = desired == "godzilla" and FishCustomAssets.Entries.fish_056 or nil
  local off = BodyScale.scale_offset(visual.Offset, scale_factor)
  local sx, sy, sz = visual.Scale.x, visual.Scale.y, visual.Scale.z
  if entry then
    sx, sy, sz = FishCustomAssets.apply_calibration_scale(entry, sx, sy, sz)
  end
  local sc = BodyScale.scale_vec({ x = sx, y = sy, z = sz }, scale_factor)
  local yaw = entry and FishCustomAssets.calibration_yaw(entry) or 0
  return off, sc, yaw
end

local function sync_placeholder_transform(env, scale_factor)
  local visual = env.placeholder_visual
  if not visual then return end
  local off, sc = resolve_placeholder_transform(env.placeholder_desired, visual, scale_factor)
  local ctx = "SpecialItemPhase.body_scale:" .. tostring(env.placeholder_desired)
  if env.placeholder_mount then
    EngineRead.write_field(env.placeholder_mount, "SocketOffset", Vector3.New(off.x, off.y, off.z), ctx)
  end
  if env.placeholder_model then
    local ok, err = pcall(function() env.placeholder_model.Scale = Vector3.New(sc.x, sc.y, sc.z) end) -- 销毁态安全写入
    if not ok then
      print("[SpecialItemPhase] operation=sync_scale item=" .. tostring(env.placeholder_desired) .. " error=" .. tostring(err))
    end
  end
end

---@param desired string
---@param mount any
---@param visual table<string, any>
---@param scale_vec { x: number, y: number, z: number }
---@return table<string, any>
local function build_placeholder_props(desired, mount, visual, scale_vec)
  return {
    Name = "SpecialPlaceholder_" .. desired,
    Parent = mount,
    RenderMeshId = visual.Mesh,
    Scale = Vector3.New(scale_vec.x, scale_vec.y, scale_vec.z),
    PhysicsActive = false, CanCollide = false, CanTouch = false, CanTrigger = false, CanQuery = false,
  }
end

---@param env SpecialItemEnv
---@param mount any
---@param desired string
---@param visual table<string, any>
---@param scale_vec { x: number, y: number, z: number }
---@return boolean ok
---@return any|nil model
---@return boolean is_animated
local function create_placeholder_model(env, mount, desired, visual, scale_vec)
  if visual.UnitType == "AnimatedUnit" then
    local anim_ok, anim_model = pcall(env.create_unit, "AnimatedUnit", build_placeholder_props(desired, mount, visual, scale_vec))
    if anim_ok and anim_model then
      return true, anim_model, true
    end
    print("[SpecialItemPhase] AnimatedUnit 创建失败，降级为 WorldUnit", tostring(desired), tostring(anim_model))
  end
  local ok, model = engine_call(env, "placeholderModel", mount, function()
    return env.create_unit("WorldUnit", build_placeholder_props(desired, mount, visual, scale_vec))
  end)
  return ok, model, false
end

---@param env SpecialItemEnv
---@param character any
---@param desired string
---@return boolean
local function apply_placeholder(env, character, desired)
  local visual = GameCfg.PlaceholderAssets and GameCfg.PlaceholderAssets.Special and GameCfg.PlaceholderAssets.Special[desired]
  if not visual or type(env.create_unit) ~= "function" then return true end
  local scale_factor = BodyRead.read_memo_or_character(env.memos, character)
  local off, sc, yaw = resolve_placeholder_transform(desired, visual, scale_factor)
  local mount_props = {
    Name = "SpecialPlaceholderMount_" .. tostring(env.player.UserId),
    Parent = character,
    SocketName = visual.Socket,
    SocketOffset = Vector3.New(off.x, off.y, off.z),
  }
  local rot = EngineRead.make_yaw_rotation(yaw)
  if rot ~= nil then mount_props.SocketRotation = rot end
  local m_ok, mount = engine_call(env, "placeholderMount", character, function()
    return env.create_unit("SkeletalSocketMount", mount_props)
  end)
  if not (m_ok and mount) then return false end
  local u_ok, model, is_animated = create_placeholder_model(env, mount, desired, visual, sc)
  if u_ok and model then
    env.placeholder_mount = mount
    env.placeholder_model = model
    env.placeholder_desired = desired
    env.placeholder_visual = visual
    env.placeholder_ready_at = is_animated and (env.clock.now() + SpecialItemShared.ANIM_READY_DELAY_SEC) or nil
    env.pending_breath_anim = false
    return true
  end
  env.placeholder_mount = not destroy_unit(env, "placeholderUnmount", mount) and mount or nil
  return false
end

---@param env SpecialItemEnv
---@return boolean
local function restore(env)
  reset_flight_state(env)
  env.breath = nil
  env.placeholder_ready_at = nil
  env.pending_breath_anim = false
  SpecialItemGodzilla.clear_breath_notice(env, "cancel")
  local character = character_of(env)
  local appearance = env.appearance or (character and character.EggyAppearance)
  if env.placeholder_model and destroy_unit(env, "placeholderDestroy", env.placeholder_model) then
    env.placeholder_model = nil
  end
  if env.placeholder_mount and not env.placeholder_model and destroy_unit(env, "placeholderUnmount", env.placeholder_mount) then
    env.placeholder_mount = nil
  end
  if not env.placeholder_mount and not env.placeholder_model then
    env.placeholder_desired = nil
    env.placeholder_visual = nil
  end
  SpecialItemWings.unbind_appearance(env, appearance)
  SpecialItemGodzilla.reset_skin(env, appearance)
  if env.gravity_off then SpecialItemWings.set_gravity(env, true) end
  if env.wing_bind_id or env.skin_applied or env.gravity_off or env.placeholder_mount or env.placeholder_model then
    env.restoring = true
    env.cleanup_active:set(true)
    return false
  end
  env.restoring = false
  env.cleanup_active:set(false)
  env.effect = nil
  env.appearance = nil
  return true
end

---@param env SpecialItemEnv
---@param desired string
---@return boolean
local function apply_effect(env, desired)
  local scfg = GameCfg.Ability.SpecialItem
  local character = character_of(env)
  local appearance = character and character.EggyAppearance
  local ok
  if desired == "wings" and scfg.Wings.AppearanceAssetId then
    ok = SpecialItemWings.bind_appearance(env, appearance)
  elseif desired == "godzilla" and scfg.Godzilla.AppearanceAssetId then
    ok = SpecialItemGodzilla.apply_skin(env, appearance)
  else
    ok = apply_placeholder(env, character, desired)
  end
  if not ok then return false end
  env.effect = desired
  env.restoring = false
  env.cleanup_active:set(false)
  return true
end

---@param tree table<string, any>
---@param env SpecialItemEnv
---@return string|nil
local function current_selection(tree, env)
  local item_bar = env.states and env.states.item_bar and env.states.item_bar:now() or nil
  local slot = env.states and env.states.selected_slot and env.states.selected_slot:now() or nil
  if item_bar == nil and slot == nil then
    local record = tree.data
    local data_part = type(record) == "table" and record.data or nil
    if type(data_part) == "table" then
      local containers = type(data_part.containers) == "table" and data_part.containers or {}
      item_bar, slot = containers[GameCfg.Items.ContainerId.ItemBar], data_part.selected_slot
    end
  end
  if type(slot) ~= "number" or type(item_bar) ~= "table" then return nil end
  local entry = item_bar[slot]
  return (type(entry) == "table" and (entry.count or 0) > 0) and entry.itemId or nil
end

---@param tree table<string, any>
---@param env SpecialItemEnv
---@return string|nil
local function desired_effect(tree, env)
  if (tree.tree and tree.tree.is_detached == true) or tree.session_alive:now() == false then return nil end
  if env.memos.is_alive:now() ~= true then return nil end
  if type(env.is_on_ferry) == "function" and env.is_on_ferry(env.player) == true then return nil end
  local selected = current_selection(tree, env)
  if env.suspended and selected ~= env.suspended_item then
    env.suspended, env.suspended_item = false, nil
  end
  return not env.suspended and SpecialItem.desired(selected) or nil
end

---@param tree table<string, any>
---@param env SpecialItemEnv
local function reconcile(tree, env)
  local desired = desired_effect(tree, env)
  if desired == env.effect and not env.restoring then return end
  if not restore(env) then publish(env); return end
  if desired and character_of(env) then apply_effect(env, desired) end
  publish(env)
end

---@param tree table<string, any>
---@param env SpecialItemEnv
---@param current number
local function retry_cleanup(tree, env, current)
  if current + 1e-9 >= env.retry_after and env.retries < CLEANUP_RETRIES then
    env.retries = env.retries + 1
    env.retry_after = current + CLEANUP_RETRY_SEC
    for key, failure in pairs(env.failures) do
      if failure.next_at and failure.next_at <= current + 1e-9 then env.failures[key] = nil end
    end
    reconcile(tree, env)
  end
  SpecialItemGodzilla.mirror_cooldown(env)
end

---@param tree table<string, any>
---@param env SpecialItemEnv
---@param frame table<string, any>|nil
---@return number|nil
local function begin_frame(tree, env, frame)
  if tree.session_alive:now() == false then return nil end
  local current = frame and frame.now or env.clock.now()
  if env.restoring then
    retry_cleanup(tree, env, current)
    return nil
  end
  env.retries = 0
  reconcile(tree, env)
  SpecialItemGodzilla.mirror_cooldown(env)
  return current
end

---@param player_tree table<string, any>
---@param opts table<string, any>
---@return SpecialItemEnv
local function make_env(player_tree, opts)
  return {
    player = player_tree.player, states = player_tree.states, memos = player_tree.memos,
    clock = player_tree.clock, remote = opts.remote, create_unit = opts.create_unit,
    fish_units = opts.fish_units, fish_carrier = opts.fish_carrier, online_players = opts.players,
    zone_snapshot = opts.zone_snapshot, is_on_ferry = opts.is_on_ferry,
    effect = nil, holding = false, airborne = false, flight_y = nil, flight_ground_y = nil,
    gravity_off = false, gravity_character = nil, wing_bind_id = nil, skin_applied = false,
    appearance = nil, placeholder_mount = nil, placeholder_model = nil,
    placeholder_desired = nil, placeholder_visual = nil,
    placeholder_ready_at = nil, pending_breath_anim = false, breath = nil,
    breath_notice_id = nil, suspended = false, suspended_item = nil, seen_zone = nil,
    published_breath = nil, failures = {}, restoring = false,
    selected_phase = State.new("SpecialItemPhase.selected", nil),
    cleanup_active = State.new("SpecialItemPhase.cleanup_active", false),
    cleanup_character = nil, breath_ready_at = nil, retries = 0, retry_after = 0, mounted = true,
  }
end

--- 在玩家 Spoke 会话上挂载特殊道具（天使之翼/哥斯拉头套）驱动与相位。
---@param ps any
---@param player_tree table<string, any>
---@param opts? table<string, any>
function SpecialItemPhase.mount(ps, player_tree, opts)
  opts = type(opts) == "table" and opts or {}
  local env = make_env(player_tree, opts)
  player_tree.special_item_env = env

  function player_tree:handle_special_item_action(payload)
    if not env.mounted or (self.tree and self.tree.is_detached == true) or self.session_alive:now() == false or type(payload) ~= "table" then
      return
    end
    if type(env.is_on_ferry) == "function" and env.is_on_ferry(env.player) == true then
      reconcile(self, env)
      return false
    end
    reconcile(self, env)
    if payload.action == "fly" then
      return SpecialItemWings.handle_fly(env, payload)
    elseif payload.action == "breath" then
      if rate_limited(env, Protocol.C2S.SpecialItemAction) then return end
      return SpecialItemGodzilla.cast_breath(env)
    end
  end

  function player_tree:handle_special_item_query()
    if not env.mounted or (self.tree and self.tree.is_detached == true) or self.session_alive:now() == false then return false end
    if rate_limited(env, Protocol.C2S.SpecialItemStateRequest) then return false end
    publish(env)
    return true
  end

  function player_tree:suspend_special_item()
    env.suspended = true
    env.suspended_item = current_selection(self, env)
    reset_flight_state(env)
    reconcile(self, env)
    return not env.restoring
  end

  local clock = env.clock
  ps:on_cleanup(function() env.mounted = false end)
  if env.memos and env.memos.body_scale then
    ps:effect("SpecialItemBodyScale", function(es)
      sync_placeholder_transform(env, BodyScale.sanitize(es:d(env.memos.body_scale)))
    end)
  end
  ps:effect("SpecialItemDrive", function(es)
    es:d(env.states.item_bar); es:d(env.states.selected_slot); es:d(env.states.character)
    local zone_id = es:d(env.states.zone_id)
    es:d(env.memos.is_alive)
    if env.seen_zone == nil then env.seen_zone = zone_id end
    if zone_id ~= env.seen_zone then
      env.seen_zone = zone_id
      if env.effect ~= nil or env.holding or env.airborne or env.gravity_off then
        env.suspended, env.suspended_item = true, current_selection(player_tree, env)
        reset_flight_state(env)
      end
    end
    local desired = desired_effect(player_tree, env)
    if env.selected_phase:now() ~= desired then env.selected_phase:set(desired) else reconcile(player_tree, env) end
  end)

  local function mount_phase(phase_name, memo_name, phase_key, on_frame)
    local selected = ps:memo(memo_name, function(ms) return ms:d(env.selected_phase) == phase_key end)
    ps:phase(phase_name, selected, function(phase)
      reconcile(player_tree, env)
      phase:subscribe(clock.on_frame, function(frame) on_frame(frame) end)
      phase:on_cleanup(function() restore(env); publish(env) end)
    end)
  end

  mount_phase("WingsPhase", "WingsSelected", "wings", function(frame)
    if not begin_frame(player_tree, env, frame) then return end
    SpecialItemWings.step_frame(env, frame and frame.dt or 0)
  end)

  mount_phase("GodzillaPhase", "GodzillaSelected", "godzilla", function(frame)
    local current = begin_frame(player_tree, env, frame)
    if current then SpecialItemGodzilla.update_breath(player_tree, env, current) end
  end)

  local cleanup_selected = ps:memo("SpecialCleanupSelected", function(ms)
    return ms:d(env.selected_phase) == nil and ms:d(env.cleanup_active)
  end)
  ps:phase("CleanupPhase", cleanup_selected, function(cleanup)
    cleanup:subscribe(clock.on_frame, function(frame)
      retry_cleanup(player_tree, env, frame and frame.now or clock.now())
    end)
  end)

  ps:on_cleanup(function()
    env.cleanup_character = character_of(env)
    for _ = 1, CLEANUP_RETRIES do
      if restore(env) then break end
    end
    publish(env)
  end)

  breath_remaining(env)
  local leave_finalizer = function()
    local remaining = breath_remaining(env)
    if type(player_tree.data) == "table" then
      player_tree.data.extra = type(player_tree.data.extra) == "table" and player_tree.data.extra or {}
      player_tree.data.extra.cooldowns = type(player_tree.data.extra.cooldowns) == "table" and player_tree.data.extra.cooldowns or {}
      player_tree.data.extra.cooldowns.godzillaBreath = remaining
    end
  end
  if type(player_tree.register_leave_finalizer) == "function" then
    player_tree:register_leave_finalizer(leave_finalizer)
  else
    player_tree._pending_leave_finalizers = player_tree._pending_leave_finalizers or {}
    player_tree._pending_leave_finalizers[#player_tree._pending_leave_finalizers + 1] = leave_finalizer
  end

  reconcile(player_tree, env)
  publish(env)
end

return SpecialItemPhase
