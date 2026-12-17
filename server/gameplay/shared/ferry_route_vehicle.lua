-- 摆渡票务层与自动载具层的桥接行为（L2 server.gameplay，由 FerryRoute.mount 装配）。
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
local FerryVehicle = require("server.gameplay.shared.ferry_vehicle")

local FerryRouteVehicle = {}

local function log(...) print("[FerryRoute]", ...) end

---@param self table
---@param player any
---@param data table
---@param record table
---@param reason string
---@param done fun(ok: boolean, result: any)
function FerryRouteVehicle.forfeit_travel(self, player, data, record, reason, done)
  local env = self.ferry_env
  return self:settle(player, data, "ferry:forfeit", function(draft)
    local pending = draft.extra.recovery.ferry
    if not pending or pending.operation ~= record.operation then return nil, "recovery" end
    draft.extra.recovery.ferry = nil
    local finals, previous = {}, draft.extra.recovery.ferryFinal
    for _, prior in ipairs(draft.save_meta.operations) do
      local kept = previous and previous[prior.id]
      if kept then finals[prior.id] = kept end
    end
    local result = {
      ok = false, action = record.action, route_id = record.route_id,
      operation = record.identity, reason = reason,
    }
    finals[record.operation] = result
    draft.extra.recovery.ferryFinal = finals
    return result
  end, function(ok, result)
    if ok and type(env.lookup_tree) == "function" then
      local tree = env.lookup_tree(player)
      if tree and type(tree.apply_save_snapshot) == "function" then
        local ok_sync, err_sync = pcall(tree.apply_save_snapshot, tree, data)
        if not ok_sync then log("同步玩家树失败", player and player.UserId, tostring(err_sync)) end
      end
    end
    done(ok, result)
  end)
end

---@param self table
---@param route table
---@param flight table
---@param players table[]
---@param travel_data_fn fun(env: table, player: any): table?
---@param cancel_fn fun(self: table, env: table, route: table, flight: table, reason: string, label: string)
---@return boolean
function FerryRouteVehicle.depart_with_vehicle(self, route, flight, players, travel_data_fn, cancel_fn)
  local env = self.ferry_env
  local vehicle = env.vehicles[route.Id]
  local boarded = vehicle:get_boarded_players(players)
  local eligible, payer_aboard = {}, false
  local payer = flight.player
  for _, player in ipairs(boarded) do
    if travel_data_fn(env, player) then
      eligible[#eligible + 1] = player
      if player == payer then payer_aboard = true end
    end
  end

  -- 启航时刻交票人不在载具范围内：按 GameSpec L336 立即幂等退票
  if not payer_aboard and payer then
    local pdata = travel_data_fn(env, payer)
    local record = pdata and pdata.extra and pdata.extra.recovery and pdata.extra.recovery.ferry
    if pdata and record and record.operation == flight.operation then
      self:finish_travel(payer, pdata, record, false, "not_aboard", function(ok, result)
        if ok then self:reply(payer, result) end
      end)
    end
  end

  if #eligible == 0 then
    vehicle:set_countdown_phase("idle", nil)
    self:broadcast({ phase = "cancelled", route_id = route.Id, operation = flight.operation, reason = "empty" })
    return false
  end

  local ok_start, departed = vehicle:start_voyage(flight.operation, eligible, payer)
  if not ok_start then
    if payer_aboard then
      cancel_fn(self, env, route, flight, tostring(departed or "vehicle"), "载具启航失败退票读取数据失败")
    else
      self:broadcast({ phase = "cancelled", route_id = route.Id, operation = flight.operation, reason = tostring(departed or "vehicle") })
    end
    return false
  end

  -- 若交票人在船，标记其 recovery 记录已正式发船（D3：航行中途离船或断线不退票）
  local payer_departed = false
  for _, p in ipairs(departed) do
    if p == payer then payer_departed = true; break end
  end
  if payer_departed then
    local pdata = travel_data_fn(env, payer)
    local rec = pdata and pdata.extra and pdata.extra.recovery and pdata.extra.recovery.ferry
    if rec and rec.operation == flight.operation then rec.state = "sailing" end
  elseif payer_aboard and payer then
    -- 交票人虽在船但因特殊道具挂起失败未能登航：按未送达退票
    local pdata = travel_data_fn(env, payer)
    local rec = pdata and pdata.extra and pdata.extra.recovery and pdata.extra.recovery.ferry
    if pdata and rec and rec.operation == flight.operation then
      self:finish_travel(payer, pdata, rec, false, "teleport", function(ok, result)
        if ok then self:reply(payer, result) end
      end)
    end
  end

  local now = env.world.clock.now()
  local duration = vehicle.plan.outbound_duration
  self.voyages[route.Id] = {
    flight = flight,
    route = route,
    operation = flight.operation,
    player = payer,
    payer = payer,
    payer_left = false,
    payer_departed = payer_departed,
    payer_settled = not payer_departed,
    started_at = now,
    ends_at = now + duration,
  }
  self:broadcast({
    phase = "sailing", route_id = route.Id, operation = flight.operation, seconds = duration,
  })
  return true
end

---@param self table
---@param player any
---@param action string
---@param route table
---@return boolean
function FerryRouteVehicle.handle_vehicle_action(self, player, action, route)
  local vehicle = self.ferry_env.vehicles[route.Id]
  if not vehicle then return self:fail(player, action, "route", route.Id) end

  local ok, detail
  if action == "Embark" then
    ok, detail = vehicle:handle_embark(player)
  else
    ok, detail = vehicle:handle_dismount(player)
  end
  if not ok then
    return self:fail(player, action, detail or "route", route.Id)
  end
  if action == "Embark" or detail ~= "mid_voyage" then
    self:reply(player, { ok = true, action = action, route_id = route.Id, reason = detail })
  end
  return true
end

---@param self table
---@param scope any
---@param route table
---@param data_of_fn fun(env: table, player: any): table?, string?
---@param travel_data_fn fun(env: table, player: any): table?
---@param mark_arrival_fn fun(draft: table, zone: string)
---@param apply_tree_fn fun(env: table, player: any, data: table)
function FerryRouteVehicle.mount_route(self, scope, route, data_of_fn, travel_data_fn, mark_arrival_fn, apply_tree_fn)
  local env = self.ferry_env
  if not env.vehicle_host then return nil end

  local callbacks = {
    on_passenger_alighted = function(route_id, player, reason, op_id)
      local voyage = self.voyages[route_id]
      if not voyage or voyage.operation ~= op_id then return end
      local notice_reason = reason == "downed" and "downed_evac" or "mid_voyage"
      self:reply(player, { ok = false, action = "Dismount", route_id = route_id, reason = notice_reason })
      -- D3：交票人开船后中途下车不退票，立即结清 recovery 防止重连误退
      if voyage.payer == player and not voyage.payer_settled then
        voyage.payer_settled = true
        local data = travel_data_fn(env, player)
        local rec = data and data.extra and data.extra.recovery and data.extra.recovery.ferry
        if data and rec and rec.operation == op_id then
          FerryRouteVehicle.forfeit_travel(self, player, data, rec, notice_reason, function() end)
        end
      end
    end,

    on_voyage_arrived = function(route_id, op_id, arrived_players)
      local voyage = self.voyages[route_id]
      if not voyage or voyage.operation ~= op_id then return end
      self.voyages[route_id] = nil
      local point = route.Outbound
      local payer = voyage.payer
      local payer_arrived = false

      for _, player in ipairs(arrived_players or {}) do
        local data = travel_data_fn(env, player)
        if data then
          local rec = data.extra and data.extra.recovery and data.extra.recovery.ferry
          if player == payer and rec and rec.operation == op_id and not voyage.payer_settled then
            payer_arrived = true
            voyage.payer_settled = true
            rec.zone = point.Zone
            self:finish_travel(player, data, rec, true, nil, function(ok, result)
              if ok then self:reply(player, result) end
            end)
          else
            self:settle(player, data, "ferry:ride", function(draft)
              draft:set_zone(point.Zone); mark_arrival_fn(draft, point.Zone)
              return { ok = true, action = "Board", route_id = route.Id }
            end, function(ok, result)
              if ok then apply_tree_fn(env, player, data); self:reply(player, result) end
            end)
          end
        end
      end

      -- 交票人发船时在船但未随船抵达（如航行中途断线重连后仍在场）：按 D3 不退票结清
      if voyage.payer_departed and not payer_arrived and not voyage.payer_settled and payer then
        voyage.payer_settled = true
        local pdata = travel_data_fn(env, payer)
        local rec = pdata and pdata.extra and pdata.extra.recovery and pdata.extra.recovery.ferry
        if pdata and rec and rec.operation == op_id then
          FerryRouteVehicle.forfeit_travel(self, payer, pdata, rec, "mid_voyage", function() end)
        end
      end

      self:broadcast({
        phase = "departed",
        route_id = route_id,
        operation = op_id,
        unloading_seconds = FerryVehicleRules.Config.UnloadHoldSec,
      })
    end,

    on_returning_empty = function(route_id, duration)
      self:broadcast({ phase = "returning_empty", route_id = route_id, seconds = duration })
    end,

    on_docked = function(route_id)
      self:broadcast({ phase = "docked", route_id = route_id })
    end,

    on_voyage_failed = function(route_id, op_id, reason)
      local voyage = self.voyages[route_id]
      if not voyage or voyage.operation ~= op_id then return end
      self.voyages[route_id] = nil
      local payer = voyage.payer
      if voyage.payer_departed and not voyage.payer_settled and payer then
        voyage.payer_settled = true
        local data, data_err = data_of_fn(env, payer)
        if data_err then log("载具故障退票读取数据失败", route_id, payer and payer.UserId, tostring(data_err)) end
        local rec = data and data.extra and data.extra.recovery and data.extra.recovery.ferry
        if data and rec and rec.operation == op_id then
          self:finish_travel(payer, data, rec, false, reason or "vehicle", function(ok, result)
            if ok then self:reply(payer, result) end
          end)
        end
      end
      self:broadcast({ phase = "cancelled", route_id = route_id, operation = op_id, reason = reason or "vehicle" })
    end,
  }

  local vehicle, err = FerryVehicle.mount_route(scope, env, route, callbacks)
  if not vehicle then
    log("挂载航线实体载具失败，回退旧路径", route.Id, tostring(err))
    return nil
  end
  env.vehicles[route.Id] = vehicle
  return vehicle
end

return FerryRouteVehicle
