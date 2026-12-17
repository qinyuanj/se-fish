-- 自动摆渡载具航段运动与故障恢复子模块（L2 server.gameplay）：
-- 封装载具重建、动态残余航段续跑、Sailing / Unloading / ReturningEmpty 步进与故障疏散。
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
local Number = require("common.rules.number")

local FerryVehicleMotion = {}
local Phase = FerryVehicleRules.Phase
local Cfg = FerryVehicleRules.Config

local function log(...) print("[FerryVehicle]", ...) end

---@param self table
local function notify_docked(self)
  if type(self.callbacks.on_docked) == "function" then
    self.callbacks.on_docked(self.route.Id)
  end
end

---@param self table
---@param yaw number?
local function apply_yaw(self, yaw)
  if not Number.is_finite_number(yaw) then return end
  self.current_yaw = yaw
  if self.boat and type(self.boat.set_yaw) == "function" then
    self.boat:set_yaw(yaw)
  end
end

---@param self table
---@param respawn boolean
local function complete_return_to_dock(self, respawn)
  if respawn then
    FerryVehicleMotion.spawn_rig(self)
  elseif self.boat then
    self.boat:stop_motion()
    self.boat:set_position(self.plan.dock_start)
    apply_yaw(self, self.plan.dock_yaw or 0)
  end
  self.watchdog_at = nil
  self.return_ends_at = nil
  self.phase = Phase.Docked
  notify_docked(self)
end

---@param self table
---@param deck_pos { x: number, y: number, z: number }
---@param old_yaw number|nil
---@param new_yaw number|nil
---@param new_velocity { x: number, y: number, z: number }|nil
---@param now number
---@param ops table
local function reanchor_passengers_on_turn(self, deck_pos, old_yaw, new_yaw, new_velocity, now, ops)
  if not FerryVehicleRules.is_valid_vec3(deck_pos) then return end
  local grace_until = now + Cfg.TurnGraceSec
  local sync_vel
  if new_velocity ~= nil and FerryVehicleRules.is_valid_vec3(new_velocity) then
    sync_vel = { x = new_velocity.x, y = 0, z = new_velocity.z }
  end
  for _, entry in pairs(self.boarded) do
    if ops.is_valid_player(entry.player) and ops.is_player_alive(self.env, entry.player) then
      local ch, cpos = ops.read_char_pos(entry.player)
      if ch then
        local target = FerryVehicleRules.reanchor_on_turn(deck_pos, cpos, old_yaw, new_yaw, self.plan.vehicle_spec)
        ops.move_character(ch, target)
        if sync_vel and type(ops.set_character_velocity) == "function" then
          ops.set_character_velocity(ch, sync_vel)
        end
      end
      entry.exit_since = nil
      entry.turn_grace_until = grace_until
    end
  end
end

---@param self table
---@return boolean
function FerryVehicleMotion.spawn_rig(self)
  if self.boat then self.boat:destroy(); self.boat = nil end
  local boat, err = self.vehicle_host:spawn_boat(self.route.Id, self.plan, {
    on_trigger_enter = function(unit) self:on_trigger_enter(unit) end,
    on_trigger_exit = function(unit) self:on_trigger_exit(unit) end,
  })
  if not boat then
    log("创建航线载具失败", self.route.Id, tostring(err))
    return false
  end
  self.boat = boat
  apply_yaw(self, self.plan.dock_yaw or 0)
  return true
end

---@param self table
---@param seg_list table[]
---@param index integer
---@param now number
---@param ops table?
---@return boolean
function FerryVehicleMotion.start_segment_at(self, seg_list, index, now, ops)
  local seg = seg_list[index]
  if not seg or not self.boat then return false end
  local old_yaw = type(self.get_yaw) == "function" and self:get_yaw() or self.current_yaw
  local cur = self.boat:get_position()
  local velocity, duration = seg.velocity, seg.duration
  if FerryVehicleRules.is_valid_vec3(cur) and FerryVehicleRules.is_valid_vec3(seg.to) then
    local dist = FerryVehicleRules.distance_3d(cur, seg.to)
    local speed = math.sqrt(velocity.x * velocity.x + velocity.y * velocity.y + velocity.z * velocity.z)
    if dist >= Cfg.MinSegmentDist and speed > 0.1 then
      velocity = {
        x = (seg.to.x - cur.x) / dist * speed,
        y = (seg.to.y - cur.y) / dist * speed,
        z = (seg.to.z - cur.z) / dist * speed,
      }
      duration = dist / speed
    end
  end
  self.segment_list = seg_list
  self.segment_index = index
  self.segment_start_pos = cur and { x = cur.x, y = cur.y, z = cur.z } or nil
  self.segment_retries = 0
  self.segment_ends_at = now + duration
  local new_yaw = FerryVehicleRules.compute_yaw(velocity.x, velocity.z) or seg.yaw
  apply_yaw(self, new_yaw)
  if index > 1 and ops ~= nil and FerryVehicleRules.is_in_transit(self.phase) then
    reanchor_passengers_on_turn(self, cur or seg.from, old_yaw, new_yaw, velocity, now, ops)
  end
  return self.boat:start_segment(velocity, duration)
end

---@param self table
---@param seg table?
---@param now number
---@return boolean handled_retry
local function maybe_continue_segment(self, seg, now)
  if not seg or not self.boat or not FerryVehicleRules.is_valid_vec3(seg.to) then return false end
  local cur = self.boat:get_position()
  if not FerryVehicleRules.is_valid_vec3(cur) or not FerryVehicleRules.is_valid_vec3(self.segment_start_pos) then
    return false
  end
  local moved = FerryVehicleRules.distance_3d(cur, self.segment_start_pos)
  local remain = FerryVehicleRules.distance_3d(cur, seg.to)
  -- 仅在真实物理运动器已产生位移但因帧卡顿/阻尼未抵达航点时补发残余航段；静态测试桩不触发补跑。
  if moved <= 1.0 or remain <= 2.5 or (self.segment_retries or 0) >= 4 then
    return false
  end
  local v = seg.velocity
  local speed = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
  if speed <= 0.1 then return false end
  local vel = {
    x = (seg.to.x - cur.x) / remain * speed,
    y = (seg.to.y - cur.y) / remain * speed,
    z = (seg.to.z - cur.z) / remain * speed,
  }
  local dur = math.max(0.1, remain / speed)
  self.segment_retries = (self.segment_retries or 0) + 1
  self.segment_start_pos = { x = cur.x, y = cur.y, z = cur.z }
  self.segment_ends_at = now + dur
  apply_yaw(self, FerryVehicleRules.compute_yaw(vel.x, vel.z) or seg.yaw)
  return self.boat:start_segment(vel, dur) == true
end

---@param self table
---@param reason string
---@param ops table
function FerryVehicleMotion.recover_fault(self, reason, ops)
  local failed_op = self.active_op
  self.phase = Phase.FaultRecovering
  if self.boat then self.boat:stop_motion() end
  ops.revoke_all_wall_grants(self)
  for uid, entry in pairs(self.boarded) do
    local ch = ops.read_char_pos(entry.player)
    if ch then ops.move_character(ch, self.plan.from_safe_spot) end
    self.boarded[uid] = nil
  end
  self.active_op = nil
  self.payer = nil
  self.watchdog_at = nil
  self.unload_ends_at = nil
  self.return_ends_at = nil
  FerryVehicleMotion.spawn_rig(self)
  self.phase = Phase.Docked
  if failed_op ~= nil and type(self.callbacks.on_voyage_failed) == "function" then
    self.callbacks.on_voyage_failed(self.route.Id, failed_op, reason)
  end
end

---@param self table
---@param flight_op_id any
---@param reason string
---@param ops table
function FerryVehicleMotion.abort_voyage(self, flight_op_id, reason, ops)
  if self.disposed then return end
  if flight_op_id ~= nil and self.active_op ~= nil and self.active_op ~= flight_op_id then return end
  local was_transit = FerryVehicleRules.is_in_transit(self.phase)
  if self.boat then self.boat:stop_motion() end
  ops.revoke_all_wall_grants(self)
  if was_transit then
    for uid, entry in pairs(self.boarded) do
      local ch = ops.read_char_pos(entry.player)
      if ch then ops.move_character(ch, self.plan.from_safe_spot) end
      self.boarded[uid] = nil
    end
  else
    self.boarded = {}
  end
  self.active_op = nil
  self.payer = nil
  self.watchdog_at = nil
  self.unload_ends_at = nil
  self.return_ends_at = nil
  if self.boat and self.boat:is_alive() then
    self.boat:set_position(self.plan.dock_start)
    apply_yaw(self, self.plan.dock_yaw or 0)
  else
    FerryVehicleMotion.spawn_rig(self)
  end
  self.phase = Phase.Docked
  log("航程中止并复位", self.route.Id, tostring(reason))
end

---@param self table
---@param now number
---@param online_players any[]
---@param ops table
function FerryVehicleMotion.step_sailing(self, now, online_players, ops)
  if not self.boat or not self.boat:is_alive() then
    FerryVehicleMotion.recover_fault(self, "rig_lost", ops)
    return
  end
  self:sync_boarding_snapshot(online_players)
  if self.watchdog_at and now >= self.watchdog_at then
    FerryVehicleMotion.recover_fault(self, "watchdog", ops)
    return
  end
  local cur_seg = self.segment_list and self.segment_list[self.segment_index]
  local cur_pos = self.boat:get_position()
  local reached_early = cur_seg ~= nil
    and FerryVehicleRules.is_valid_vec3(cur_pos)
    and FerryVehicleRules.is_valid_vec3(self.segment_start_pos)
    and FerryVehicleRules.distance_3d(cur_pos, self.segment_start_pos) > 1.0
    and FerryVehicleRules.distance_3d(cur_pos, cur_seg.to) <= 1.5
  if not reached_early and not (self.segment_ends_at and now >= self.segment_ends_at) then
    return
  end
  if not reached_early and maybe_continue_segment(self, cur_seg, now) then
    return
  end
  local next_idx = self.segment_index + 1
  if self.segment_list and next_idx <= #self.segment_list then
    if not FerryVehicleMotion.start_segment_at(self, self.segment_list, next_idx, now, ops) then
      FerryVehicleMotion.recover_fault(self, "motor_next", ops)
    end
    return
  end
  -- 抵达目的区码头
  self.phase = Phase.Docking
  self.boat:stop_motion()
  self.boat:set_position(self.plan.dock_dest)
  ops.revoke_all_wall_grants(self)
  local arrived, op = {}, self.active_op
  local deck_stand = FerryVehicleRules.compute_embark_pos(self.plan.dock_dest, self.plan.vehicle_spec)
  local cur_yaw = type(self.get_yaw) == "function" and self:get_yaw() or self.current_yaw
  for _, entry in pairs(self.boarded) do
    if ops.is_valid_player(entry.player) then
      arrived[#arrived + 1] = entry.player
      local ch, cpos = ops.read_char_pos(entry.player)
      if ch and (not cpos or not FerryVehicleRules.is_on_deck(self.plan.dock_dest, cpos, nil, self.plan.vehicle_spec, cur_yaw)) then
        ops.move_character(ch, deck_stand)
      end
    end
  end
  self.active_op = nil
  self.payer = nil
  self.watchdog_at = nil
  self.phase = Phase.Unloading
  self.unload_ends_at = now + Cfg.UnloadHoldSec
  if type(self.callbacks.on_voyage_arrived) == "function" then
    self.callbacks.on_voyage_arrived(self.route.Id, op, arrived)
  end
end

---@param self table
---@param now number
---@param online_players any[]
---@param ops table
function FerryVehicleMotion.step_unloading(self, now, online_players, ops)
  self:sync_boarding_snapshot(online_players)
  if not (self.unload_ends_at and now >= self.unload_ends_at) then return end
  self.unload_ends_at = nil
  -- 仍有赖船乘客则温和移至目的区安全落点，防被空船带回出发区
  for uid, entry in pairs(self.boarded) do
    local ch = ops.read_char_pos(entry.player)
    if ch then ops.move_character(ch, self.plan.to_safe_spot) end
    self.boarded[uid] = nil
  end
  ops.revoke_all_wall_grants(self)
  if self.boat and self.boat:is_alive() and FerryVehicleMotion.start_segment_at(self, self.plan.return_segments, 1, now) then
    self.phase = Phase.ReturningEmpty
    self.return_ends_at = now + self.plan.return_duration
    self.watchdog_at = now + self.plan.return_duration + Cfg.WatchdogSlackSec
    if type(self.callbacks.on_returning_empty) == "function" then
      self.callbacks.on_returning_empty(self.route.Id, self.plan.return_duration)
    end
  else
    complete_return_to_dock(self, true)
  end
end

---@param self table
---@param now number
function FerryVehicleMotion.step_returning_empty(self, now)
  if not self.boat or not self.boat:is_alive() or (self.watchdog_at and now >= self.watchdog_at) then
    complete_return_to_dock(self, true)
    return
  end
  if not (self.segment_ends_at and now >= self.segment_ends_at) then return end
  local next_idx = self.segment_index + 1
  if self.segment_list and next_idx <= #self.segment_list then
    if not FerryVehicleMotion.start_segment_at(self, self.segment_list, next_idx, now) then
      complete_return_to_dock(self, true)
    end
  else
    complete_return_to_dock(self, false)
  end
end

return FerryVehicleMotion
