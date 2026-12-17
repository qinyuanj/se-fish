-- 自动摆渡载具运动与承载层（L2 server.gameplay）：
-- 驱动单条去程航线的实体载具状态机、权威登离船集合、空气墙通行台账与防卡死兜底。
local EngineRead = require("common.host.engine_read")
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
local Number = require("common.rules.number")
local FerryVehicleMotion = require("server.gameplay.shared.ferry_vehicle_motion")
local WorldQuery = require("server.host.world_query")

local FerryVehicle = {}
local Phase = FerryVehicleRules.Phase
local Cfg = FerryVehicleRules.Config

local function log(...) print("[FerryVehicle]", ...) end

---@param player any
---@return boolean
local function is_valid_player(player)
  return EngineRead.is_object(player) and player.UserId ~= nil
end

---@param player any
---@return any, { x: number, y: number, z: number }?
local function read_char_pos(player)
  if not is_valid_player(player) then return nil, nil end
  local ok_c, ch = EngineRead.read_character(player, "FerryVehicle.char")
  if not ok_c or not EngineRead.is_object(ch) then return nil, nil end
  local ok_p, pos = EngineRead.read_position(ch, "FerryVehicle.pos")
  return ch, ok_p and pos or nil
end

---@param env table
---@param player any
---@return boolean
function FerryVehicle.is_player_alive(env, player)
  if type(env.lookup_tree) == "function" then
    local ok, tree = pcall(env.lookup_tree, player)
    if not ok then
      log("读取玩家树失败", player and player.UserId, tostring(tree))
    elseif type(tree) == "table" and tree.memos and tree.memos.is_alive then
      return tree.memos.is_alive:now() == true
    end
  end
  return true
end

local is_player_alive = FerryVehicle.is_player_alive

---@param env table
---@param player any
---@return boolean
local function suspend_special_item(env, player)
  if type(env.lookup_tree) ~= "function" then return true end
  local ok_t, tree = pcall(env.lookup_tree, player)
  if not ok_t then
    log("挂起特殊道具查询玩家树失败", player and player.UserId, tostring(tree))
    return false
  end
  if type(tree) ~= "table" or type(tree.suspend_special_item) ~= "function" then return true end
  local ok_s, res = pcall(tree.suspend_special_item, tree)
  if not ok_s then
    log("挂起特殊道具执行失败", player and player.UserId, tostring(res))
    return false
  end
  return res ~= false
end

---@param ch any
---@param dest { x: number, y: number, z: number }
---@return boolean
local function move_character(ch, dest)
  if not EngineRead.is_object(ch) or not FerryVehicleRules.is_valid_vec3(dest) then return false end
  local ok_v, pos = EngineRead.new_vector3(dest.x, dest.y, dest.z, "FerryVehicle.move")
  if not ok_v or pos == nil then return false end
  local moved
  if type(ch.SetPosition) == "function" then
    moved = EngineRead.call_method(ch, "SetPosition", "FerryVehicle.move", pos) == true
  else
    moved = EngineRead.write_field(ch, "Position", pos, "FerryVehicle.move") == true
  end
  if moved then
    WorldQuery.set_character_velocity(ch, 0, 0, 0)
    local ok_z, zero = EngineRead.new_vector3(0, 0, 0, "FerryVehicle.stop_vel")
    if ok_z and zero ~= nil then
      local ok_c, ctrl = EngineRead.read_field(ch, "Controller", "FerryVehicle.stop_vel")
      if ok_c and EngineRead.is_object(ctrl) and type(ctrl.SetExtraVelocity) == "function" then
        EngineRead.call_method(ctrl, "SetExtraVelocity", "FerryVehicle.stop_vel", zero)
      end
    end
  end
  return moved
end

---@param ch any
---@param vel { x: number, y: number, z: number }
---@return boolean
local function set_character_velocity(ch, vel)
  if not FerryVehicleRules.is_valid_vec3(vel) then return false end
  return WorldQuery.set_character_velocity(ch, vel.x, vel.y, vel.z) == true
end

---@param self table
---@param user_id any
local function revoke_wall_grant(self, user_id)
  local grant = self.wall_grants[user_id]
  if not grant then return end
  self.wall_grants[user_id] = nil
  if self.boat and grant.character then
    self.boat:revoke_wall_pass(grant.character, grant.walls)
  end
end

---@param self table
local function revoke_all_wall_grants(self)
  local ids = {}
  for uid in pairs(self.wall_grants) do ids[#ids + 1] = uid end
  for _, uid in ipairs(ids) do revoke_wall_grant(self, uid) end
end

---@param self table
---@param player any
---@param ch any
local function ensure_wall_grant(self, player, ch)
  if not self.boat or not EngineRead.is_object(ch) then return end
  local uid = player.UserId
  local existing = self.wall_grants[uid]
  if existing and existing.character == ch then return end
  if existing then revoke_wall_grant(self, uid) end
  local walls = self.boat:grant_wall_pass(ch)
  self.wall_grants[uid] = { character = ch, walls = walls }
end

local MOTION_OPS = {
  is_valid_player = is_valid_player,
  is_player_alive = is_player_alive,
  read_char_pos = read_char_pos,
  move_character = move_character,
  set_character_velocity = set_character_velocity,
  revoke_all_wall_grants = revoke_all_wall_grants,
}

---@param scope any
---@param env table
---@param route table
---@param callbacks table
---@return table? vehicle, string? err
function FerryVehicle.mount_route(scope, env, route, callbacks)
  if not env.vehicle_host or type(env.vehicle_host.spawn_boat) ~= "function" then
    return nil, "missing-vehicle-host"
  end
  local plan, plan_err = FerryVehicleRules.build_route_plan(route, env.zone_snapshot)
  if not plan then
    log("航线几何推导失败", route.Id, tostring(plan_err))
    return nil, plan_err
  end

  local v = {
    env = env,
    route = route,
    plan = plan,
    vehicle_host = env.vehicle_host,
    callbacks = type(callbacks) == "table" and callbacks or {},
    phase = Phase.Docked,
    active_op = nil,
    payer = nil,
    boat = nil,
    current_yaw = plan.dock_yaw or 0,
    boarded = {},
    wall_grants = {},
    recent_alighted = {},
    action_cd = {},
    trigger_hits = {},
    segment_list = nil,
    segment_index = 0,
    segment_ends_at = nil,
    unload_ends_at = nil,
    return_ends_at = nil,
    watchdog_at = nil,
    disposed = false,
  }

  local function now_sec()
    return env.world and env.world.clock and env.world.clock.now() or 0
  end

  function v:get_position()
    if self.boat and self.boat:is_alive() then
      return self.boat:get_position()
    end
    return self.plan.dock_start
  end

  function v:get_yaw()
    if self.boat and type(self.boat.get_yaw) == "function" then
      local yaw = self.boat:get_yaw()
      if Number.is_finite_number(yaw) then return yaw end
    end
    return self.current_yaw or self.plan.dock_yaw or 0
  end

  function v:is_player_on_deck(player, deck_pos)
    local ch, pos = read_char_pos(player)
    if not ch or not pos then return false end
    if self.boat and self.boat:is_floor_deck(ch) then return true end
    return FerryVehicleRules.is_on_deck(deck_pos or self:get_position(), pos, nil, self.plan.vehicle_spec, self:get_yaw())
  end

  function v:on_trigger_enter(unit)
    if self.disposed or not EngineRead.is_object(unit) then return end
    self.trigger_hits[unit] = true
  end

  function v:on_trigger_exit(unit)
    if self.disposed or not EngineRead.is_object(unit) then return end
    self.trigger_hits[unit] = nil
  end

  function v:set_countdown_phase(phase_name, operation_id)
    if self.disposed then return end
    if FerryVehicleRules.is_in_transit(self.phase) or self.phase == Phase.Unloading or self.phase == Phase.ReturningEmpty then
      return
    end
    if phase_name == "countdown" then
      self.phase = Phase.Countdown
      self.active_op = operation_id
    elseif phase_name == "waiting" then
      self.phase = Phase.Waiting
      self.active_op = operation_id
    else
      self.phase = Phase.Docked
      self.active_op = nil
      self.payer = nil
    end
  end

  function v:is_busy_for_new_flight()
    return self.phase ~= Phase.Docked
  end

  function v:get_busy_sync_state(now)
    now = Number.is_finite_number(now) and now or now_sec()
    if FerryVehicleRules.is_in_transit(self.phase) then
      local remain = self.segment_ends_at and math.max(0, self.segment_ends_at - now) or 0
      return Phase.Sailing, remain
    end
    if self.phase == Phase.Unloading then
      return Phase.Unloading, math.max(0, (self.unload_ends_at or now) - now)
    end
    if self.phase == Phase.ReturningEmpty then
      return Phase.ReturningEmpty, math.max(0, (self.return_ends_at or now) - now)
    end
    return nil, nil
  end

  function v:is_special_item_locked(player)
    if self.disposed or not is_valid_player(player) then return false end
    if not self.boarded[player.UserId] then return false end
    return FerryVehicleRules.state_forbids_special_item(self.phase)
  end

  function v:remove_passenger(user_id, reason, evacuate_to_start)
    local entry = self.boarded[user_id]
    self.boarded[user_id] = nil
    revoke_wall_grant(self, user_id)
    if not entry then return false end
    local player = entry.player
    local ch = read_char_pos(player)
    if ch then self.trigger_hits[ch] = nil end
    if evacuate_to_start then
      local now = now_sec()
      self.recent_alighted[user_id] = { player = player, until_at = now + 5.0 }
      if ch then move_character(ch, self.plan.from_safe_spot) end
    end
    if type(self.callbacks.on_passenger_alighted) == "function" then
      self.callbacks.on_passenger_alighted(self.route.Id, player, reason, self.active_op)
    end
    return true
  end

  function v:sync_boarding_snapshot(online_players)
    if self.disposed or type(online_players) ~= "table" then return end
    local deck_pos = self:get_position()
    if not deck_pos then return end
    local now = now_sec()
    local accepts = FerryVehicleRules.state_accepts_boarding(self.phase)
    local in_transit = FerryVehicleRules.is_in_transit(self.phase)

    for _, player in ipairs(online_players) do
      if is_valid_player(player) then
        local uid = player.UserId
        local ch, pos = read_char_pos(player)
        local on_deck = ch ~= nil and pos ~= nil and (
          (self.boat and self.boat:is_floor_deck(ch))
          or self.trigger_hits[ch] == true
          or FerryVehicleRules.is_on_deck(deck_pos, pos, nil, self.plan.vehicle_spec, self:get_yaw())
        )
        local entry = self.boarded[uid]

        if accepts then
          if on_deck and not entry and is_player_alive(self.env, player) then
            self.boarded[uid] = { player = player, boarded_at = now, exit_since = nil }
            if type(self.callbacks.on_passenger_boarded) == "function" then
              self.callbacks.on_passenger_boarded(self.route.Id, player)
            end
          elseif entry and not on_deck then
            self.boarded[uid] = nil
            revoke_wall_grant(self, uid)
          end
        elseif in_transit and entry then
          if not is_player_alive(self.env, player) then
            self:remove_passenger(uid, "downed", true)
          elseif on_deck then
            entry.exit_since = nil
            ensure_wall_grant(self, player, ch)
          else
            local in_turn_grace = entry.turn_grace_until ~= nil and now < entry.turn_grace_until
            local near_after_turn = in_turn_grace and pos ~= nil and pos.y >= Cfg.FallRecoverY
              and FerryVehicleRules.is_on_deck(deck_pos, pos, Cfg.TurnGraceMargin, self.plan.vehicle_spec, self:get_yaw())
            if near_after_turn then
              entry.exit_since = nil
              ensure_wall_grant(self, player, ch)
            elseif entry.exit_since == nil then
              entry.exit_since = now
            elseif (now - entry.exit_since) >= Cfg.AlightDebounceSec
                or (pos and pos.y < Cfg.FallRecoverY) then
              self:remove_passenger(uid, "fell_off", true)
            end
          end
        elseif self.phase == Phase.Unloading and entry then
          if not on_deck then
            self.boarded[uid] = nil
            revoke_wall_grant(self, uid)
          end
        end
      end
    end
  end

  function v:is_player_aboard(player)
    if self.disposed or not is_valid_player(player) then return false end
    local entry = self.boarded[player.UserId]
    if entry then return true end
    if FerryVehicleRules.state_accepts_boarding(self.phase) and is_player_alive(self.env, player) then
      if self:is_player_on_deck(player) then
        self.boarded[player.UserId] = { player = player, boarded_at = now_sec(), exit_since = nil }
        return true
      end
    end
    return false
  end

  function v:get_boarded_players(online_players)
    if type(online_players) == "table" then
      self:sync_boarding_snapshot(online_players)
    end
    local list = {}
    for _, entry in pairs(self.boarded) do
      if is_valid_player(entry.player) then list[#list + 1] = entry.player end
    end
    return list
  end

  function v:embark_payer(player)
    if self.disposed or not is_valid_player(player) then return false, "invalid" end
    if not FerryVehicleRules.state_accepts_boarding(self.phase) then return false, "sailing" end
    if not is_player_alive(self.env, player) then return false, "downed" end
    local ch, pos = read_char_pos(player)
    local deck_pos = self:get_position()
    if not ch or not pos or not deck_pos then return false, "character" end
    local uid, now = player.UserId, now_sec()
    if not self:is_player_on_deck(player, deck_pos) then
      if not move_character(ch, FerryVehicleRules.compute_embark_pos(deck_pos, self.plan.vehicle_spec)) then
        return false, "move"
      end
    end
    local was_boarded = self.boarded[uid] ~= nil
    self.boarded[uid] = { player = player, boarded_at = now, exit_since = nil }
    if not was_boarded and type(self.callbacks.on_passenger_boarded) == "function" then
      self.callbacks.on_passenger_boarded(self.route.Id, player)
    end
    return true, nil
  end

  function v:handle_embark(player)
    if self.disposed or not is_valid_player(player) then return false, "invalid" end
    local uid, now = player.UserId, now_sec()
    if self.action_cd[uid] and now < self.action_cd[uid] then return false, "cooldown" end
    self.action_cd[uid] = now + Cfg.ActionCooldownSec
    if not FerryVehicleRules.state_accepts_boarding(self.phase) then return false, "sailing" end
    if not is_player_alive(self.env, player) then return false, "downed" end
    local ch, pos = read_char_pos(player)
    local deck_pos = self:get_position()
    if not ch or not pos or not deck_pos then return false, "character" end
    local in_anchor = self.env.interact ~= nil
      and self.route.Outbound ~= nil
      and self.env.interact:in_range(player, self.route.Outbound) ~= nil
    local near_deck = self:is_player_on_deck(player, deck_pos)
      or FerryVehicleRules.distance_3d(pos, deck_pos) <= Cfg.EmbarkRange
    if not in_anchor and not near_deck then return false, "range" end
    if not move_character(ch, FerryVehicleRules.compute_embark_pos(deck_pos, self.plan.vehicle_spec)) then return false, "move" end
    local was_boarded = self.boarded[uid] ~= nil
    self.boarded[uid] = { player = player, boarded_at = now, exit_since = nil }
    if not was_boarded and type(self.callbacks.on_passenger_boarded) == "function" then
      self.callbacks.on_passenger_boarded(self.route.Id, player)
    end
    return true, nil
  end

  function v:handle_dismount(player)
    if self.disposed or not is_valid_player(player) then return false, "invalid" end
    local uid, now = player.UserId, now_sec()
    if self.action_cd[uid] and now < self.action_cd[uid] then return false, "cooldown" end
    self.action_cd[uid] = now + Cfg.ActionCooldownSec
    if not self.boarded[uid] then
      if not (FerryVehicleRules.state_accepts_boarding(self.phase) and self:is_player_on_deck(player)) then
        return false, "not_aboard"
      end
      self.boarded[uid] = { player = player, boarded_at = now, exit_since = nil }
    end
    local in_transit = FerryVehicleRules.is_in_transit(self.phase)
    self:remove_passenger(uid, "dismount", in_transit)
    if not in_transit then
      local ch = read_char_pos(player)
      if ch then
        self.trigger_hits[ch] = nil
        local safe = self.phase == Phase.Unloading and self.plan.to_safe_spot
          or (self.plan.outbound_shore_spot or self.plan.from_safe_spot)
        move_character(ch, safe)
      end
    end
    return true, in_transit and "mid_voyage" or "docked"
  end

  function v:start_voyage(flight_op_id, passengers, payer)
    if self.disposed then return false, "disposed" end
    if FerryVehicleRules.is_in_transit(self.phase) or self.phase == Phase.Unloading or self.phase == Phase.ReturningEmpty then
      return false, "busy"
    end
    if not self.boat or not self.boat:is_alive() then
      if not FerryVehicleMotion.spawn_rig(self) then return false, "rig" end
    end
    self.phase = Phase.Departing
    self.active_op = flight_op_id
    self.payer = payer
    self.boarded = {}
    revoke_all_wall_grants(self)

    local now = now_sec()
    local departed = {}
    for _, player in ipairs(passengers or {}) do
      if is_valid_player(player) and is_player_alive(self.env, player) then
        local ch = read_char_pos(player)
        if ch and suspend_special_item(self.env, player) then
          self.boarded[player.UserId] = { player = player, boarded_at = now, exit_since = nil }
          ensure_wall_grant(self, player, ch)
          departed[#departed + 1] = player
        end
      end
    end

    if #departed == 0 then
      revoke_all_wall_grants(self)
      self.phase = Phase.Docked
      self.active_op = nil
      self.payer = nil
      return false, "empty"
    end

    if self.boat then self.boat:set_position(self.plan.dock_start) end
    if not FerryVehicleMotion.start_segment_at(self, self.plan.outbound_segments, 1, now) then
      revoke_all_wall_grants(self)
      self.boarded = {}
      self.phase = Phase.Docked
      self.active_op = nil
      self.payer = nil
      return false, "motor"
    end

    self.phase = Phase.Sailing
    self.watchdog_at = now + self.plan.outbound_duration + Cfg.WatchdogSlackSec
    return true, departed
  end

  function v:abort_voyage(flight_op_id, reason)
    FerryVehicleMotion.abort_voyage(self, flight_op_id, reason, MOTION_OPS)
  end

  function v:step(now, online_players)
    if self.disposed then return end
    now = Number.is_finite_number(now) and now or now_sec()

    -- 低空坠落守护（覆盖刚离船的 5 秒追踪窗口）
    for uid, rec in pairs(self.recent_alighted) do
      if now >= rec.until_at then
        self.recent_alighted[uid] = nil
      else
        local ch, pos = read_char_pos(rec.player)
        if ch and pos and pos.y < Cfg.FallRecoverY then
          move_character(ch, self.plan.from_safe_spot)
          self.recent_alighted[uid] = nil
        end
      end
    end

    if self.phase == Phase.Sailing then
      FerryVehicleMotion.step_sailing(self, now, online_players, MOTION_OPS)
    elseif self.phase == Phase.Unloading then
      FerryVehicleMotion.step_unloading(self, now, online_players, MOTION_OPS)
    elseif self.phase == Phase.ReturningEmpty then
      FerryVehicleMotion.step_returning_empty(self, now)
    elseif FerryVehicleRules.state_accepts_boarding(self.phase) then
      self:sync_boarding_snapshot(online_players)
    end
  end

  function v:on_player_removing(player)
    if self.disposed or not is_valid_player(player) then return end
    local uid = player.UserId
    local ch = read_char_pos(player)
    if ch then self.trigger_hits[ch] = nil end
    self.boarded[uid] = nil
    self.recent_alighted[uid] = nil
    self.action_cd[uid] = nil
    revoke_wall_grant(self, uid)
  end

  function v:dispose()
    if self.disposed then return end
    self.disposed = true
    revoke_all_wall_grants(self)
    self.boarded = {}
    self.recent_alighted = {}
    self.action_cd = {}
    self.trigger_hits = {}
    if self.boat then
      self.boat:destroy()
      self.boat = nil
    end
  end

  if not FerryVehicleMotion.spawn_rig(v) then
    return nil, "spawn-failed"
  end
  if scope and type(scope.on_cleanup) == "function" then
    scope:on_cleanup(function() v:dispose() end)
  end
  return v, nil
end

return FerryVehicle
