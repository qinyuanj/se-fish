local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local Spoke = require("common.packages.spoke.api")
local RemoteSend = require("server.host.remote_send")
local FerryRouteTravel = require("server.gameplay.shared.ferry_route_travel")
local FerryRouteVehicle = require("server.gameplay.shared.ferry_route_vehicle")

local LambdaEpoch = Spoke.LambdaEpoch
local Effect = Spoke.Effect
local State = Spoke.State

local FerryRoute = {}
local Actions = { Board = "board", Return = "return_back" }
local VehicleActions = { Embark = true, Dismount = true }
local PRELOADED = "Preloaded"

---@class FerryHandle: table<string, any>

---@type FerryHandle
local FerryBehavior = {}

local log = FerryRouteTravel.log
local is_valid_player = FerryRouteTravel.is_valid_player
local is_paused = FerryRouteTravel.is_paused
local data_of = FerryRouteTravel.data_of
local sync_recovery_watch = FerryRouteTravel.sync_recovery_watch
local reset_route_states = FerryRouteTravel.reset_route_states
local drop_stale_watch = FerryRouteTravel.drop_stale_watch

function FerryBehavior.reply(self, player, payload)
  local ok, _, reason = RemoteSend.fire_client(self.ferry_env.remote, Protocol.S2C.FerryResult, player, payload, "FerryRoute.reply")
  if not ok then
    if reason == "read_error" or reason == "missing" then
      log("获取远程通道失败", Protocol.S2C.FerryResult, tostring(reason))
    else
      log("FerryResult 下发失败", player and player.UserId, tostring(reason))
    end
    return false, reason
  end
  return true
end

function FerryBehavior.broadcast(self, payload)
  local body = {}
  if type(payload) == "table" then
    for k, v in pairs(payload) do body[k] = v end
  end
  self.state_seq = (self.state_seq or 0) + 1
  body.seq = self.state_seq
  local ok, _, reason = RemoteSend.broadcast(self.ferry_env.remote, Protocol.S2C.FerryState, body, "FerryRoute.broadcast")
  if not ok then
    log("FerryState 广播失败", tostring(reason))
    return false, reason
  end
  return true
end

function FerryBehavior.fail(self, player, action, reason, route_id)
  log("请求拒绝", player and player.UserId, action, tostring(reason), route_id)
  self:reply(player, { ok = false, action = action, reason = reason, route_id = route_id })
  return false
end

function FerryBehavior.online_players(self)
  local env = self.ferry_env
  local read = env.opts.online_players
  if type(read) == "function" then
    local ok, list = pcall(read)
    if ok and type(list) == "table" then return list, nil end
    local err = ok and ("invalid-list:" .. type(list)) or tostring(list)
    log("读取在线玩家失败", "opts.online_players", err)
    return nil, err
  end
  local svc = env.players_service
  if not EngineRead.is_object(svc) or type(svc.GetPlayers) ~= "function" then
    log("读取在线玩家失败", "Players", "missing-service"); return nil, "missing-service"
  end
  local ok, list, reason = EngineRead.call_method(svc, "GetPlayers", "FerryRoute.online_players")
  if not ok then log("读取在线玩家失败", "Players.GetPlayers", tostring(reason)); return nil, reason or "read_error" end
  if type(list) ~= "table" then log("读取在线玩家失败", "Players.GetPlayers", "invalid-list:" .. type(list)); return nil, "invalid-list" end
  return list, nil
end

function FerryBehavior.teleport(self, player, dest)
  local character = player and player.Character
  if not character then log("传送失败", player and player.UserId, "角色缺失"); return false end
  local lookup = self.ferry_env.lookup_tree
  if type(lookup) == "function" then
    local ok_t, tree = pcall(lookup, player)
    if not ok_t then log("传送中止：查询玩家树失败", player.UserId, tostring(tree)); return false end
    if type(tree) == "table" and type(tree.suspend_special_item) == "function" then
      local ok_s, res = pcall(tree.suspend_special_item, tree)
      if not ok_s or res == false then
        log("传送中止：特殊道具挂起失败", player.UserId, ok_s and "returned-false" or tostring(res))
        return false
      end
    end
  end
  local ok, err = pcall(function()
    local pos = Vector3.New(dest.x, dest.y, dest.z)
    if character.SetPosition then character:SetPosition(pos) else character.Position = pos end
  end)
  if not ok then log("传送失败", player.UserId, tostring(err)) end
  return ok
end

function FerryBehavior.settle(self, player, data, kind, transform, done, operation)
  local save = self.ferry_env.save
  if not save or type(save.next_operation) ~= "function" or type(save.execute) ~= "function" then return false, "save" end
  operation = operation or save:next_operation(player, kind)
  if not operation then return false, "save" end
  local outcome
  local accepted, reason = save:execute(player, data, operation, transform, function(ok, result)
    outcome = ok
    if not ok then log("结算失败", player.UserId, operation.id, kind, tostring(result)) end
    done(ok, result)
  end)
  if not accepted then log("结算未接纳", player.UserId, operation.id, kind, tostring(reason)) end
  return accepted and outcome ~= false, reason
end

function FerryBehavior.pending_flight(self, route_id)
  return self.board_pending[route_id] or self.flights[route_id] or self.voyages[route_id]
end

function FerryBehavior.is_player_on_active_ferry(self, player)
  if self.disposed or not is_valid_player(player) then return false end
  for _, vehicle in pairs(self.ferry_env.vehicles) do
    if vehicle:is_special_item_locked(player) then return true end
  end
  return false
end

function FerryBehavior.step_vehicle(self, route)
  local env = self.ferry_env
  if self.disposed then return end
  local vehicle = env.vehicles[route.Id]
  if not vehicle then return end
  local players = self:online_players()
  vehicle:step(env.world.clock.now(), players or {})
end

FerryRouteTravel.install(FerryBehavior)

function FerryBehavior.on_player_added(self, player)
  local env = self.ferry_env
  if not is_valid_player(player) then return false, "invalid-player" end
  env.left_players[player.UserId] = nil
  local now = env.world.clock.now()
  for _, route in ipairs(GameCfg.Ferry.Routes) do
    local flight = self.flights[route.Id]
    local waiting = flight and now >= flight.depart_at
    local ends_at = flight and (waiting and flight.deadline or flight.depart_at)
    local phase = waiting and "waiting" or "countdown"
    local operation = flight and flight.operation or nil
    if not (ends_at and now < ends_at) then
      local voyage = self.voyages[route.Id]
      if voyage and now < voyage.ends_at then
        ends_at, phase, operation = voyage.ends_at, "sailing", voyage.operation
      end
    end
    if ends_at and now < ends_at then
      self.state_seq = (self.state_seq or 0) + 1
      local ok_send, _, reason_send = RemoteSend.fire_client(env.remote, Protocol.S2C.FerryState, player, {
        seq = self.state_seq, phase = phase, route_id = route.Id,
        operation = operation, seconds = ends_at - now,
      }, "FerryRoute.on_player_added")
      if not ok_send then log("入场同步航班倒计时失败", player.UserId, route.Id, tostring(reason_send)) end
    else
      local vehicle = env.vehicles[route.Id]
      local busy_phase, busy_seconds
      if vehicle and type(vehicle.get_busy_sync_state) == "function" then
        busy_phase, busy_seconds = vehicle:get_busy_sync_state(now)
      end
      if busy_phase ~= nil then
        local voyage = self.voyages[route.Id]
        local busy_op = (busy_phase == "sailing" and voyage) and voyage.operation or nil
        self.state_seq = (self.state_seq or 0) + 1
        local ok_send, _, reason_send = RemoteSend.fire_client(env.remote, Protocol.S2C.FerryState, player, {
          seq = self.state_seq, phase = busy_phase, route_id = route.Id,
          operation = busy_op, seconds = busy_seconds,
        }, "FerryRoute.on_player_added")
        if not ok_send then log("入场同步载具忙态失败", player.UserId, route.Id, tostring(reason_send)) end
      end
    end
  end
  local data, data_err = data_of(env, player)
  if data_err then return false, data_err end
  if data and data.inited and not is_paused(env, player.UserId) then
    self:recover(player, data)
    drop_stale_watch(self, env, player, data)
  end
  return true
end

function FerryBehavior:on_player_removing(player)
  local env = self.ferry_env
  if not is_valid_player(player) then return end
  local interrupted = false
  env.left_players[player.UserId] = player
  self.last_seq[player.UserId], self.recoveries[player.UserId] = nil, nil
  if self.return_pending[player.UserId] then
    interrupted = true
    self.return_pending[player.UserId] = nil
  end
  for route_id, flight in pairs(self.board_pending) do
    if flight.player == player then interrupted = true; self.board_pending[route_id] = nil end
  end
  for _, vehicle in pairs(env.vehicles) do
    vehicle:on_player_removing(player)
  end
  for route_id, flight in pairs(self.flights) do
    if flight.player == player then
      interrupted = true
      self.flights[route_id] = nil
      reset_route_states(env, route_id)
      local vehicle = env.vehicles[route_id]
      if vehicle then vehicle:abort_voyage(flight.operation, "payer_left") end
      self:broadcast({ phase = "cancelled", route_id = route_id, operation = flight.operation, reason = "payer_left" })
    end
  end
  for _, voyage in pairs(self.voyages) do
    if voyage.payer == player and voyage.payer_departed then
      voyage.payer_left = true
      interrupted = true
    end
  end
  if interrupted then
    env.recovery_watch_users[player.UserId] = true
    sync_recovery_watch(env)
  end
end

local function ferry_final(data, operation_id)
  local finals = data.extra.recovery.ferryFinal
  return finals and finals[operation_id]
end

function FerryBehavior.handle(self, player, payload)
  local env = self.ferry_env
  if self.disposed or not is_valid_player(player) or type(payload) ~= "table" then return false end
  if payload.action == PRELOADED then return self:mark_preloaded(player, payload) end
  local raw_route_id = type(payload.route_id) == "string" and payload.route_id or nil
  if VehicleActions[payload.action] then
    local route = GameCfg.Ferry.route(payload.route_id)
    if not route then self:fail(player, payload.action, "route", raw_route_id); return false end
    local seq = payload.seq
    if not Number.is_finite_number(seq) or seq ~= math.floor(seq) then return false end
    local last = self.last_seq[player.UserId]
    if last and seq <= last then return false end
    self.last_seq[player.UserId] = seq
    return FerryRouteVehicle.handle_vehicle_action(self, player, payload.action, route)
  end
  local method, seq = Actions[payload.action], payload.seq
  if not method or not Number.is_finite_number(seq) or seq ~= math.floor(seq) then return false end
  local route = GameCfg.Ferry.route(payload.route_id)
  if not route then self:fail(player, payload.action, "route", raw_route_id); return false end
  local data, data_err = data_of(env, player)
  if data_err then self:fail(player, payload.action, "data_error", route.Id); return false, data_err end
  if not data then return false end

  local kind = payload.action == "Board" and "ferry:board" or "ferry:return"
  if not env.save or type(env.save.resolve_request) ~= "function" or not data.inited or is_paused(env, player.UserId) then
    return self:fail(player, payload.action, "save", route.Id)
  end
  local operation, status = env.save:resolve_request(player, data, kind, payload.requestId or seq)
  if not operation then return self:fail(player, payload.action, status, route.Id) end
  if status == "replay" then
    if payload.requestId == nil then return false end
    local flight = self:pending_flight(route.Id)
    if data.extra.recovery.ferry and not (flight ~= nil and flight.player == player and flight.operation == operation.id) then
      self:recover(player, data)
      local final = ferry_final(data, operation.id)
      if final then self:reply(player, final); return true end
      return self:fail(player, payload.action, "pending", route.Id)
    end
    return self:settle(player, data, kind, function() return nil, "replay" end, function(ok, result)
      if not ok then self:fail(player, payload.action, result, route.Id); return end
      self:reply(player, ferry_final(data, operation.id) or result)
    end, operation)
  end
  local last = self.last_seq[player.UserId]
  if last and seq <= last then return false end
  self.last_seq[player.UserId] = seq
  if data.extra.recovery.ferry then
    self:recover(player, data)
    return self:fail(player, payload.action, "pending", route.Id)
  end
  return self[method](self, player, data, route, operation)
end

function FerryRoute.mount(world, opts)
  opts = type(opts) == "table" and opts or {}
  local handle = {
    last_seq = {}, state_seq = 0, recoveries = {}, return_pending = {}, flights = {}, board_pending = {},
    voyages = {}, disposed = false,
  }
  handle.ferry_env = {
    world = world, opts = opts, game_cfg = GameCfg, remote = opts.remote, player_data = opts.player_data, save = opts.save,
    interact = opts.interact, players_service = opts.players_service, lookup_tree = opts.lookup_tree,
    zone_snapshot = opts.zone_snapshot, vehicle_host = opts.vehicle_host, vehicles = {},
    route_states = {}, route_sailing = {}, left_players = setmetatable({}, { __mode = "v" }),
    recovery_watch_users = {}, recovery_watch_active = State.new("FerryRoute.recovery_watch", false),
  }
  for name, method in pairs(FerryBehavior) do handle[name] = method end

  local env = handle.ferry_env
  for index, route in ipairs(GameCfg.Ferry.Routes) do
    local zone = world.zones[route.FromZoneId]
    if zone and zone.ferry_routes then
      zone.ferry_routes:call(route.Id, LambdaEpoch.new("FerryRoute:" .. route.Id, function(scope)
        local state = State.new("FerryRoute." .. route.Id, { phase = "idle", route_id = route.Id })
        local sailing = State.new("FerryRoute.sailing." .. route.Id, false)
        env.route_states[route.Id], env.route_sailing[route.Id] = state, sailing
        local vehicle = FerryRouteTravel.mount_vehicle(handle, scope, route)
        scope:call(Effect.new("FerryClock:" .. route.Id, function(es)
          if index == 1 then
            es:subscribe(world.clock.on_second, function() handle:update_recoveries() end)
            es:phase("FerryRecoveryWatch", env.recovery_watch_active, function(ps)
              ps:subscribe(world.clock.on_frame, function() handle:update_recoveries() end)
            end)
          end
          if vehicle ~= nil then
            es:subscribe(world.clock.on_frame, function() handle:step_vehicle(route) end)
          end
          es:phase("FerrySailing:" .. route.Id, sailing, function(ps)
            ps:subscribe(world.clock.on_frame, function() handle:step_route(route) end)
          end)
        end))
        scope:on_cleanup(function()
          env.route_states[route.Id], env.route_sailing[route.Id], env.vehicles[route.Id] = nil, nil, nil
          if index == 1 then
            handle.disposed, handle.last_seq, env.recovery_watch_users = true, {}, {}
          end
          handle.flights[route.Id] = nil
          handle.board_pending[route.Id] = nil
          handle.voyages[route.Id] = nil
        end)
      end))
    end
  end
  world.ferry = handle
  return handle
end

return FerryRoute
