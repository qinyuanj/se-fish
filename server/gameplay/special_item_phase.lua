local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local FlightPath = require("common.flight_path")
local Number = require("common.number")
local SpecialItem = require("common.special_item")
local State = require("common.packages.spoke.api").State

local SpecialItemPhase = {}

local CLEANUP_RETRY_SEC = 1
local CLEANUP_RETRIES = 5
local finite = Number.is_finite_number

local function reset_flight_state(env)
  env.holding = false
  env.airborne = false
  env.flight_y = nil
  env.flight_ground_y = nil
end

local function set_breath_cooldown(env, remaining)
  local mark = env.states.cooldowns:now()
  local next_mark = {}
  if type(mark) == "table" then
    for k, v in pairs(mark) do next_mark[k] = v end
  end
  next_mark.godzillaBreath = remaining
  env.states.cooldowns:set(next_mark)
end

local function rate_limited(env, channel)
  return env.remote and type(env.remote.check_recd) == "function"
    and env.remote:check_recd(env.player, channel, GameCfg.Ability.SpecialItem.ReLimitSec)
end

local function publish_breath_notice(env, payload)
  if not env.remote then return end
  local ok_ev, ev, reason_ev = EngineRead.call_method(env.remote, "get_re", "SpecialItemPhase.publish_breath_notice", "GarBiteNotice")
  if not ok_ev or not ev then
    print("[SpecialItemPhase] GarBiteNotice 获取通道失败", tostring(env.player and env.player.UserId), tostring(reason_ev or "missing"))
    return
  end
  local ok_send, _, reason_send = EngineRead.call_method(ev, "FireAllClients", "SpecialItemPhase.publish_breath_notice", payload)
  if not ok_send then
    print("[SpecialItemPhase] GarBiteNotice 广播失败", tostring(env.player and env.player.UserId), tostring(reason_send))
  end
end

local function clear_breath_notice(env, reason)
  if env.breath_notice_id == nil then return end
  local id = env.breath_notice_id
  env.breath_notice_id = nil
  publish_breath_notice(env, { kind = "clear", fishId = id, reason = reason or "end" })
end

local function read_position(unit)
  local ok, pos = EngineRead.read_position(unit, "SpecialItemPhase.read_position")
  return ok and pos or nil
end

local function character_of(env)
  local ch = env.cleanup_character or env.states.character:now()
  if ch then return ch end
  local ok, current = EngineRead.read_character(env.player, "SpecialItemPhase.character_of")
  return ok and current or nil
end

local function engine_call(env, key, object, fn)
  local now = env.clock.now()
  local failure = env.failures[key]
  if failure and now < failure.next_at then return false end
  local ok, result = pcall(fn)
  if ok and result ~= false then
    env.failures[key] = nil
    return true, result
  end
  if not failure then print("[SpecialItemPhase] 引擎操作失败", key, tostring(object), tostring(result)) end
  env.failures[key] = { next_at = now + CLEANUP_RETRY_SEC }
  return false
end

local function fire_client(env, name, payload)
  EngineRead.fire_client(env.remote, name, env.player, payload, "SpecialItemPhase.fire_client")
end

local function fail(env, action, reason)
  print("[SpecialItemPhase] 请求拒绝", env.player.UserId, action, tostring(reason))
  fire_client(env, "SpecialItemResult", { ok = false, action = action, reason = reason })
  return false
end

local function breath_remaining(env)
  local ready = env.breath_ready_at
  if type(ready) ~= "number" then
    local mark = env.states.cooldowns:now()
    local stored = type(mark) == "table" and mark.godzillaBreath or nil
    if type(stored) == "number" and stored > 0 then
      ready = env.clock.now() + stored
      env.breath_ready_at = ready
    end
  end
  if type(ready) ~= "number" then return 0 end
  local cd = GameCfg.Ability.SpecialItem.Godzilla.Breath.CooldownSec
  return SpecialItem.cooldown_remaining(ready - cd, env.clock.now(), cd)
end

local function publish(env)
  local remaining = breath_remaining(env)
  env.published_breath = math.ceil(remaining - 1e-9)
  fire_client(env, "SpecialItemState", {
    effect = env.restoring and nil or env.effect,
    airborne = env.airborne,
    breathRemaining = remaining,
  })
end

local function mirror_cooldown(env)
  if type(env.breath_ready_at) ~= "number" then return end
  local remaining = breath_remaining(env)
  local mark = env.states.cooldowns:now()
  local stored = type(mark) == "table" and mark.godzillaBreath or 0
  if math.abs((stored or 0) - remaining) >= 0.05 then set_breath_cooldown(env, remaining) end
  if math.ceil(remaining - 1e-9) ~= env.published_breath then publish(env) end
end

local function set_gravity(env, enabled)
  local character = env.gravity_character or character_of(env)
  local ok = engine_call(env, "gravity", character, function()
    local controller = character and character.Controller
    if not controller then error("no-controller") end
    controller.GravityEnabled = enabled
    return true
  end)
  if ok then
    env.gravity_off = not enabled
    env.gravity_character = not enabled and character or nil
  end
  return ok
end

local function destroy_unit(env, key, unit)
  if not unit then return true end
  return engine_call(env, key, unit, function()
    unit:Destroy()
    return true
  end)
end

local function restore(env)
  reset_flight_state(env)
  env.breath = nil
  clear_breath_notice(env, "cancel")
  local character = character_of(env)
  local appearance = env.appearance or (character and character.EggyAppearance)
  if env.placeholder_model and destroy_unit(env, "placeholderDestroy", env.placeholder_model) then
    env.placeholder_model = nil
  end
  if env.placeholder_mount and not env.placeholder_model and destroy_unit(env, "placeholderUnmount", env.placeholder_mount) then
    env.placeholder_mount = nil
  end
  if env.wing_bind_id and appearance then
    local bind_id = env.wing_bind_id
    if engine_call(env, "unbind", appearance, function() return appearance:UnbindAppearance(bind_id) end) then
      env.wing_bind_id = nil
    end
  end
  if env.skin_applied and appearance and engine_call(env, "reset", appearance, function() appearance:ResetAppearance(); return true end) then
    env.skin_applied = false
  end
  if env.gravity_off then set_gravity(env, true) end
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

local function apply_effect(env, desired)
  local scfg = GameCfg.Ability.SpecialItem
  local character = character_of(env)
  local appearance = character and character.EggyAppearance
  local ok
  if desired == "wings" and scfg.Wings.AppearanceAssetId then
    local wings = scfg.Wings
    local call_ok, bind_id = engine_call(env, "bind", appearance, function()
      return appearance:BindAppearance(wings.AppearanceAssetId, Enums.SkeletalSocketType[wings.Socket],
        Vector3.New(wings.Offset.x, wings.Offset.y, wings.Offset.z), Quaternion.Identity(), Vector3.New(1, 1, 1))
    end)
    ok = call_ok and type(bind_id) == "number"
    if ok then env.wing_bind_id, env.appearance = bind_id, appearance end
  elseif desired == "godzilla" and scfg.Godzilla.AppearanceAssetId then
    ok = engine_call(env, "skin", appearance, function()
      appearance:SetAppearanceByAssetId(scfg.Godzilla.AppearanceAssetId)
      return true
    end)
    if ok then env.skin_applied, env.appearance = true, appearance end
  else
    local visual = GameCfg.PlaceholderAssets and GameCfg.PlaceholderAssets.Special and GameCfg.PlaceholderAssets.Special[desired]
    if not visual or type(env.create_unit) ~= "function" then
      ok = true
    else
      local m_ok, mount = engine_call(env, "placeholderMount", character, function()
        return env.create_unit("SkeletalSocketMount", {
          Name = "SpecialPlaceholderMount_" .. tostring(env.player.UserId),
          Parent = character,
          SocketName = visual.Socket,
          SocketOffset = Vector3.New(visual.Offset.x, visual.Offset.y, visual.Offset.z),
        })
      end)
      if m_ok and mount then
        local u_ok, model = engine_call(env, "placeholderModel", mount, function()
          return env.create_unit("WorldUnit", {
            Name = "SpecialPlaceholder_" .. desired,
            Parent = mount,
            RenderMeshId = visual.Mesh,
            Scale = Vector3.New(visual.Scale.x, visual.Scale.y, visual.Scale.z),
            PhysicsActive = false, CanCollide = false, CanTouch = false, CanTrigger = false, CanQuery = false,
          })
        end)
        if u_ok and model then
          env.placeholder_mount, env.placeholder_model, ok = mount, model, true
        else
          env.placeholder_mount = not destroy_unit(env, "placeholderUnmount", mount) and mount or nil
          ok = false
        end
      else
        ok = false
      end
    end
  end
  if not ok then return false end
  env.effect = desired
  env.restoring = false
  env.cleanup_active:set(false)
  return true
end

local function current_selection(self, env)
  local record = self.data
  local data_part = type(record) == "table" and record.data or nil
  local item_bar, slot
  if type(data_part) == "table" then
    local containers = type(data_part.containers) == "table" and data_part.containers or {}
    item_bar, slot = containers[GameCfg.Items.ContainerId.ItemBar], data_part.selected_slot
  else
    item_bar, slot = env.states.item_bar:now(), env.states.selected_slot:now()
  end
  if type(slot) ~= "number" or type(item_bar) ~= "table" then return nil end
  local entry = item_bar[slot]
  return (type(entry) == "table" and (entry.count or 0) > 0) and entry.itemId or nil
end

local function desired_effect(self, env)
  if (self.tree and self.tree.is_detached == true) or self.session_alive:now() == false then return nil end
  if env.memos.is_alive:now() ~= true then return nil end
  local selected = current_selection(self, env)
  if env.suspended and selected ~= env.suspended_item then
    env.suspended, env.suspended_item = false, nil
  end
  return not env.suspended and SpecialItem.desired(selected) or nil
end

local function reconcile(self, env)
  local desired = desired_effect(self, env)
  if desired == env.effect and not env.restoring then return end
  if not restore(env) then publish(env); return end
  if desired and character_of(env) then apply_effect(env, desired) end
  publish(env)
end

local function update_flight(env, dt)
  if env.effect ~= "wings" or env.restoring then return end
  local character = character_of(env)
  local pos = read_position(character)
  if not pos then return end
  local wings = GameCfg.Ability.SpecialItem.Wings
  if env.airborne and not env.holding and env.flight_y and pos.y > env.flight_y + wings.LandEpsilon then
    env.airborne = false
  end
  if not env.holding and not env.airborne then
    if env.gravity_off then set_gravity(env, true) end
    env.flight_y, env.flight_ground_y = nil, nil
    publish(env)
    return
  end
  local scene = GameCfg.zone_scene(env.states.zone_id:now())
  local bounds = scene and FlightPath.bounds_of(scene, GameCfg.Ability.Flight)
  if not bounds then return end
  if not env.flight_ground_y then env.flight_ground_y = pos.y end
  bounds.ground_y = env.flight_ground_y
  bounds.ceiling_y = math.min(bounds.ceiling_y, env.flight_ground_y + bounds.MaxHeight)
  if not set_gravity(env, false) then return end
  local y, next_airborne = SpecialItem.step_flight_y(wings, { Y = env.flight_y or pos.y, airborne = env.airborne }, env.holding, dt, bounds)
  local x, z = SpecialItem.clamp_xz(bounds, pos.x, pos.z)
  local ok_vec, pos_vec = EngineRead.new_vector3(x, y, z, "SpecialItemPhase.write_position")
  if not (ok_vec and EngineRead.write_field(character, "Position", pos_vec, "SpecialItemPhase.write_position")) then return end
  env.flight_y, env.airborne = y, next_airborne
  if not next_airborne then
    set_gravity(env, true)
    env.flight_y, env.flight_ground_y = nil, nil
  end
  publish(env)
end

local function collect_breath_targets(self, env)
  local targets, player = {}, env.player
  if type(env.online_players) == "function" then
    local ok, list = pcall(env.online_players)
    if ok and type(list) == "table" then
      for _, other in ipairs(list) do
        if other ~= player then
          local ok_pos, pos = EngineRead.read_player_position(other, "SpecialItemPhase.breath_targets")
          local ok_uid, other_uid = EngineRead.read_user_id(other, "SpecialItemPhase.breath_targets")
          if ok_pos and pos then
            targets[#targets + 1] = {
              key = "player:" .. tostring(ok_uid and other_uid or nil),
              pos = pos,
              apply = function(amount)
                if type(self.apply_hit) == "function" then
                  self:apply_hit(self:new_hit(player, "specialBreath"), other, amount)
                end
              end,
            }
          end
        end
      end
    end
  end
  local fish = env.fish_units
  if type(fish) == "function" then
    local ok, list = pcall(fish)
    fish = ok and list or nil
  end
  if type(fish) ~= "table" then fish = self.fish_units end
  if type(fish) == "table" then
    for _, entry in pairs(fish) do
      local carrier = entry and (entry.carrier or entry)
      local body = carrier and carrier.body
      local pos = body and read_position(body) or read_position(carrier)
      if carrier and not carrier.dead and pos then
        targets[#targets + 1] = {
          key = "fish:" .. tostring(entry.Id or carrier.Id or "unknown"),
          pos = pos,
          apply = function(amount)
            local hit = self:new_hit(player, "specialBreath")
            if type(self.apply_hit) == "function" and self:apply_hit(hit, carrier, amount) then return end
            if env.fish_carrier and type(env.fish_carrier.Damage) == "function" then
              env.fish_carrier:Damage(carrier, amount, hit)
            end
          end,
        }
      end
    end
  end
  return targets
end

local function in_corridor(origin, forward, pos, breath)
  if not EngineRead.is_object(pos) or not finite(pos.x) or not finite(pos.y) or not finite(pos.z) then return false end
  local dx, dz = pos.x - origin.x, pos.z - origin.z
  local along = dx * forward.x + dz * forward.z
  return along >= 0 and along <= breath.Range
    and math.abs(dx * forward.z - dz * forward.x) <= breath.Width
    and math.abs(pos.y - origin.y) <= breath.Width
end

local function update_breath(self, env, current)
  if not env.breath then return end
  local bc = GameCfg.Ability.SpecialItem.Godzilla.Breath
  local plan = env.breath.ledger.plan
  while env.breath.tick <= #plan and current + 1e-9 >= env.breath.cast_at + (env.breath.tick - 1) * bc.TickSec do
    local tick = env.breath.tick
    for _, target in ipairs(collect_breath_targets(self, env)) do
      if in_corridor(env.breath.origin, env.breath.forward, target.pos, bc) then
        local amount = SpecialItem.breath_hit(env.breath.ledger, target.key, tick)
        if amount then target.apply(amount) end
      end
    end
    env.breath.tick = tick + 1
  end
  if current + 1e-9 >= env.breath.cast_at + bc.DurationSec then
    env.breath = nil
    clear_breath_notice(env, "end")
    publish(env)
  end
end

local function resolve_forward(user_id, character)
  local rot_ok, rotation, rot_reason = EngineRead.read_field(character, "Rotation", "SpecialItemPhase.cast_breath")
  if not rot_ok then
    print("[SpecialItemPhase] 角色旋转读取失败", tostring(user_id), tostring(rot_reason))
    return nil
  end
  if not EngineRead.is_object(rotation) then
    print("[SpecialItemPhase] 角色旋转读取失败", tostring(user_id), "no-rotation")
    return nil
  end
  local ok_fwd, forward, fwd_reason = EngineRead.call_method(rotation, "GetForward", "SpecialItemPhase.flat_forward")
  if not ok_fwd then
    print("[SpecialItemPhase] 角色朝向读取失败", tostring(user_id), tostring(fwd_reason))
    return nil
  end
  local ok_v, vec, vec_reason = EngineRead.read_vec3(forward, "SpecialItemPhase.flat_forward")
  if not ok_v or not vec then
    print("[SpecialItemPhase] 角色朝向读取失败", tostring(user_id), tostring(vec_reason))
    return nil
  end
  local len = math.sqrt(vec.x * vec.x + vec.z * vec.z)
  if not finite(len) or len < 1e-6 then
    print("[SpecialItemPhase] 角色水平朝向无效", tostring(user_id), "zero-flat-forward")
    return nil
  end
  return { x = vec.x / len, z = vec.z / len }
end

local function cast_breath(env)
  local player = env.player
  if env.restoring or env.effect ~= "godzilla" then return fail(env, "breath", "not-godzilla") end
  if env.memos.can_act:now() ~= true then return fail(env, "breath", "not-alive") end
  local pos = read_position(character_of(env))
  if not pos then return fail(env, "breath", "no-character") end
  local bc = GameCfg.Ability.SpecialItem.Godzilla.Breath
  if breath_remaining(env) > 0 then return fail(env, "breath", "cooldown") end
  local forward = resolve_forward(player and player.UserId, character_of(env))
  if not forward then return fail(env, "breath", "no-forward") end
  local current = env.clock.now()
  env.breath_ready_at = current + bc.CooldownSec
  set_breath_cooldown(env, bc.CooldownSec)
  local origin = { x = pos.x, y = pos.y, z = pos.z }
  env.breath = { cast_at = current, tick = 1, ledger = SpecialItem.new_breath_ledger(bc), origin = origin, forward = forward }
  local uid = player and player.UserId
  local nid = (finite(uid) and uid ~= 0) and -math.floor(math.abs(uid)) or -1
  env.breath_notice_id = nid
  publish_breath_notice(env, {
    kind = "lock", fishId = nid, position = origin, yaw = math.atan(forward.x, forward.z),
    range = bc.Range, halfAngleDeg = 0, duration = math.max(bc.WindupSec or 0, bc.DurationSec or 0, 1.2),
    shape = "line", width = bc.Width, move = "playerBreath", notice = "playerBreath",
  })
  fire_client(env, "SpecialItemResult", { ok = true, action = "breath", endsAt = current + bc.DurationSec })
  publish(env)
  return true
end

local function retry_cleanup(self, env, current)
  if current + 1e-9 >= env.retry_after and env.retries < CLEANUP_RETRIES then
    env.retries = env.retries + 1
    env.retry_after = current + CLEANUP_RETRY_SEC
    for key, failure in pairs(env.failures) do
      if failure.next_at and failure.next_at <= current + 1e-9 then env.failures[key] = nil end
    end
    reconcile(self, env)
  end
  mirror_cooldown(env)
end

local function begin_frame(self, env, frame)
  if self.session_alive:now() == false then return nil end
  local current = frame and frame.now or env.clock.now()
  if env.restoring then
    retry_cleanup(self, env, current)
    return nil
  end
  env.retries = 0
  reconcile(self, env)
  mirror_cooldown(env)
  return current
end

local function make_env(player_tree, opts)
  return {
    player = player_tree.player, states = player_tree.states, memos = player_tree.memos,
    clock = player_tree.clock, remote = opts.remote, create_unit = opts.create_unit,
    fish_units = opts.fish_units, fish_carrier = opts.fish_carrier, online_players = opts.players,
    effect = nil, holding = false, airborne = false, flight_y = nil, flight_ground_y = nil,
    gravity_off = false, gravity_character = nil, wing_bind_id = nil, skin_applied = false,
    appearance = nil, placeholder_mount = nil, placeholder_model = nil, breath = nil,
    breath_notice_id = nil, suspended = false, suspended_item = nil, seen_zone = nil,
    published_breath = nil, failures = {}, restoring = false,
    selected_phase = State.new("SpecialItemPhase.selected", nil),
    cleanup_active = State.new("SpecialItemPhase.cleanup_active", false),
    cleanup_character = nil, breath_ready_at = nil, retries = 0, retry_after = 0, mounted = true,
  }
end

function SpecialItemPhase.mount(ps, player_tree, opts)
  opts = type(opts) == "table" and opts or {}
  local env = make_env(player_tree, opts)
  player_tree.special_item_env = env

  function player_tree:handle_special_item_action(payload)
    if not env.mounted or (self.tree and self.tree.is_detached == true) or self.session_alive:now() == false or type(payload) ~= "table" then
      return
    end
    reconcile(self, env)
    if payload.action == "fly" then
      local release = payload.holding ~= true
      if not release and rate_limited(env, "SpecialItemAction") then return end
      if env.restoring or env.effect ~= "wings" or env.memos.can_act:now() ~= true then
        env.holding = false
        return fail(env, "fly", "not-wings")
      end
      env.holding = payload.holding == true
      return true
    elseif payload.action == "breath" then
      if rate_limited(env, "SpecialItemAction") then return end
      return cast_breath(env)
    end
  end

  function player_tree:handle_special_item_query()
    if not env.mounted or (self.tree and self.tree.is_detached == true) or self.session_alive:now() == false then return false end
    if rate_limited(env, "SpecialItemStateRequest") then return false end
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

  function player_tree:special_item_effect()
    if env.restoring or self.session_alive:now() == false then return nil end
    return env.effect
  end

  local clock = env.clock
  ps:on_cleanup(function() env.mounted = false end)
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
    local step = frame and frame.dt or 0
    local max_step = GameCfg.Ability.SpecialItem.Wings.MaxStepSec
    while step > 1e-9 do
      local slice = math.min(step, max_step)
      update_flight(env, slice)
      step = step - slice
    end
  end)

  mount_phase("GodzillaPhase", "GodzillaSelected", "godzilla", function(frame)
    local current = begin_frame(player_tree, env, frame)
    if current then update_breath(player_tree, env, current) end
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