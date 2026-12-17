local EngineRead = require("common.host.engine_read")
local Number = require("common.rules.number")
local Spoke = require("common.packages.spoke.api")
local FerryRouteVehicle = require("server.gameplay.shared.ferry_route_vehicle")

local FerryRouteTravel = {}

---@type FerryHandle
local TravelBehavior = {}

function FerryRouteTravel.log(...) print("[FerryRoute]", ...) end
function FerryRouteTravel.is_valid_player(player) return EngineRead.is_object(player) and player.UserId ~= nil end
function FerryRouteTravel.is_paused(env, user_id) return env.save ~= nil and type(env.save.is_paused) == "function" and env.save:is_paused(user_id) or false end
function FerryRouteTravel.ferry_record(data) return data and data.extra and data.extra.recovery and data.extra.recovery.ferry end

local log = FerryRouteTravel.log
local is_valid_player = FerryRouteTravel.is_valid_player
local is_paused = FerryRouteTravel.is_paused
local ferry_record = FerryRouteTravel.ferry_record

local function mark_arrival(draft, zone) local arrived = draft.extra.travel.arrived; arrived[zone] = (arrived[zone] or 0) + 1 end

local function boat_center(env, point)
  local anchor = env.interact and env.interact:find_anchor(point.AnchorName)
  return anchor and anchor.Position
end

local function is_aboard(player, center, point)
  local pos = player.Character and player.Character.Position
  return pos ~= nil and Number.flat_distance(pos, center) <= point.BoatRange
end

local function is_aboard_route(env, route, player, center, point)
  local vehicle = env.vehicles and env.vehicles[route.Id]
  if vehicle then return vehicle:is_player_aboard(player) end
  return center ~= nil and is_aboard(player, center, point)
end

-- 可出行乘客：未离场、存档已就绪且未暂停；返回其玩家数据。
local function travel_data(env, player)
  if env.left_players[player.UserId] == player then return nil end
  local data, data_err = FerryRouteTravel.data_of(env, player)
  if data_err or not data or not data.inited or is_paused(env, player.UserId) then return nil end
  return data
end

local function destination_of(env, route, leg_key, point)
  local dests = env.zone_snapshot and env.zone_snapshot.FerryDestinations
  local route_dest = dests and dests[route.Id]
  if route_dest and route_dest[leg_key] then return route_dest[leg_key] end
  return point and point.destination or nil
end

function FerryRouteTravel.event(env, name)
  local remote = env.remote
  if not EngineRead.is_object(remote) or type(remote.get_re) ~= "function" then
    log("远程通道服务不可用", tostring(name), "missing-remote"); return nil, "missing-remote"
  end
  local ok, value, reason = EngineRead.call_method(remote, "get_re", "FerryRoute.event:" .. tostring(name), name)
  if not ok then log("获取远程通道失败", tostring(name), tostring(reason)); return nil, reason or "read_error" end
  if not EngineRead.is_object(value) then log("远程通道缺失", tostring(name), "missing-channel"); return nil, "missing-channel" end
  return value, nil
end

function FerryRouteTravel.data_of(env, player)
  local player_data, uid = env.player_data, is_valid_player(player) and player.UserId or nil
  if not player_data or type(player_data.get_data_inst) ~= "function" then
    log("玩家数据服务不可用", uid, "missing-player-data"); return nil, "missing-player-data"
  end
  local ok, data = pcall(player_data.get_data_inst, player_data, player)
  if not ok then log("读取玩家数据失败", uid, tostring(data)); return nil, tostring(data) end
  if data ~= nil and type(data) ~= "table" then log("玩家数据格式异常", uid, type(data)); return nil, "invalid-player-data" end
  return data, nil
end

local data_of = FerryRouteTravel.data_of

local function apply_tree_snapshot(env, player, data)
  if type(env.lookup_tree) ~= "function" then return end
  local tree = env.lookup_tree(player)
  if tree and type(tree.apply_save_snapshot) == "function" then
    local ok, err = pcall(tree.apply_save_snapshot, tree, data)
    if not ok then log("同步玩家树失败", player and player.UserId, tostring(err)) end
  end
end

local function is_player_alive(env, player)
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

function FerryRouteTravel.sync_recovery_watch(env)
  local active = next(env.recovery_watch_users) ~= nil
  if env.recovery_watch_active:now() ~= active then env.recovery_watch_active:set(active) end
end

local sync_recovery_watch = FerryRouteTravel.sync_recovery_watch

function FerryRouteTravel.reset_route_states(env, route_id)
  Spoke.batch(function()
    if env.route_states[route_id] then env.route_states[route_id]:set({ phase = "idle", route_id = route_id }) end
    if env.route_sailing[route_id] then env.route_sailing[route_id]:set(false) end
  end)
end

local reset_route_states = FerryRouteTravel.reset_route_states

function FerryRouteTravel.drop_stale_watch(self, env, player, data)
  if env.recovery_watch_users[player.UserId] and not ferry_record(data) and not self.recoveries[player.UserId] then
    env.recovery_watch_users[player.UserId] = nil
    sync_recovery_watch(env)
  end
end

local drop_stale_watch = FerryRouteTravel.drop_stale_watch

function TravelBehavior.finish_travel(self, player, data, record, delivered, reason, done)
  local env = self.ferry_env
  return self:settle(player, data, delivered and "ferry:confirm" or "ferry:refund", function(draft)
    local pending = draft.extra.recovery.ferry
    if not pending or pending.operation ~= record.operation then return nil, "recovery" end
    if delivered then
      if record.zone then draft:set_zone(record.zone); mark_arrival(draft, record.zone) end
    elseif record.action == "Board" then
      if not draft:add_item(record.ticket) then return nil, "full" end
    elseif not draft:add_coin(record.price, nil, "ferry:return:refund") then
      return nil, "coin"
    end
    draft.extra.recovery.ferry = nil
    local finals, previous = {}, draft.extra.recovery.ferryFinal
    for _, prior in ipairs(draft.save_meta.operations) do
      local kept = previous and previous[prior.id]
      if kept then finals[prior.id] = kept end
    end
    local result = {
      ok = delivered, action = record.action, route_id = record.route_id,
      price = record.price, operation = record.identity, reason = not delivered and reason or nil,
    }
    finals[record.operation] = result
    draft.extra.recovery.ferryFinal = finals
    return result
  end, function(ok, result)
    if ok then apply_tree_snapshot(env, player, data) end
    done(ok, result)
  end)
end

function TravelBehavior.board(self, player, data, route, operation)
  local env = self.ferry_env
  local save, interact, point = env.save, env.interact, route.Outbound
  local vehicle = env.vehicles and env.vehicles[route.Id]
  if self:pending_flight(route.Id) or (vehicle and vehicle:is_busy_for_new_flight()) then
    return self:fail(player, "Board", "sailing")
  end
  if not is_player_alive(env, player) then
    return self:fail(player, "Board", "downed")
  end
  local in_anchor = interact ~= nil and interact:in_range(player, point) ~= nil
  local on_deck = vehicle ~= nil and vehicle:is_player_on_deck(player)
  if not in_anchor and not on_deck then return self:fail(player, "Board", "range") end
  local flight = { player = player, operation = operation.id, route_id = route.Id }
  local session = save.sessions[player.UserId]
  self.board_pending[route.Id] = flight
  local accepted, reason = self:settle(player, data, "ferry:board", function(draft)
    if not draft:consume_item(point.Ticket) then return nil, "ticket" end
    draft.extra.recovery.ferry = {
      operation = operation.id, identity = operation, action = "Board",
      route_id = route.Id, ticket = point.Ticket, zone = point.Zone, state = "pending",
    }
    return { ok = true, action = "Board", route_id = route.Id, seconds = point.CountdownSec, operation = operation }
  end, function(ok, result)
    if self.board_pending[route.Id] ~= flight or not save:is_current(player.UserId, session, data) then return end
    self.board_pending[route.Id] = nil
    if not ok then self:fail(player, "Board", result); return end
    Spoke.batch(function()
      apply_tree_snapshot(env, player, data)
      local now = env.world.clock.now()
      self.flights[route.Id] = {
        player = player, operation = operation.id, route_id = route.Id, boarded_at = now,
        depart_at = now + point.CountdownSec, deadline = now + point.PreloadCapSec, ready = {},
      }
      env.route_states[route.Id]:set({ phase = "countdown", route_id = route.Id, operation = operation.id, seconds = point.CountdownSec })
      if env.route_sailing[route.Id] then env.route_sailing[route.Id]:set(true) end
      if vehicle then
        vehicle:set_countdown_phase("countdown", operation.id)
        vehicle:embark_payer(player)
      end
    end)
    self:broadcast({ phase = "countdown", route_id = route.Id, operation = operation.id, seconds = point.CountdownSec })
    self:reply(player, result)
  end, operation)
  if not accepted and self.board_pending[route.Id] == flight then
    self.board_pending[route.Id] = nil
    return self:fail(player, "Board", reason or "save")
  end
  return accepted
end

function TravelBehavior.return_back(self, player, data, route, operation)
  local env = self.ferry_env
  local point = route.Return
  if not env.interact or not env.interact:in_range(player, point) then return self:fail(player, "Return", "range") end
  local record = {
    operation = operation.id, identity = operation, action = "Return",
    route_id = route.Id, price = point.Price, state = "pending", zone = point.Zone,
  }
  local outcome
  self.return_pending[player.UserId] = record
  local accepted, reason = self:settle(player, data, "ferry:return", function(draft)
    if not draft:spend_coin(point.Price, nil, "ferry:return") then return nil, "coin" end
    draft.extra.recovery.ferry = record
    return { ok = true, action = "Return", route_id = route.Id, price = point.Price, operation = operation }
  end, function(ok, result)
    if self.return_pending[player.UserId] ~= record then return end
    if not ok then
      self.return_pending[player.UserId] = nil
      outcome = false
      self:fail(player, "Return", result)
      return
    end
    apply_tree_snapshot(env, player, data)
    local delivered = self:teleport(player, destination_of(env, route, "Return", point))
    outcome = delivered
    self:finish_travel(player, data, record, delivered, "teleport", function(written, final)
      if self.return_pending[player.UserId] ~= record then return end
      self.return_pending[player.UserId] = nil
      if written then self:reply(player, final) else self:fail(player, "Return", final) end
    end)
  end, operation)
  if not accepted and outcome == nil then
    self.return_pending[player.UserId] = nil
    return self:fail(player, "Return", reason or "save")
  end
  return accepted and outcome ~= false
end

function TravelBehavior.recover(self, player, data)
  local record = ferry_record(data)
  if not record then return false end
  local flight = record.route_id and self:pending_flight(record.route_id)
  if flight ~= nil and flight.player == player and flight.operation == record.operation and flight.payer_left ~= true then return true end
  if self.recoveries[player.UserId] then return true end
  self.recoveries[player.UserId] = player
  local done = function(ok, result)
    if self.recoveries[player.UserId] == player then self.recoveries[player.UserId] = nil end
    if ok then self:reply(player, result) end
  end
  local accepted
  if record.state == "sailing" then
    accepted = FerryRouteVehicle.forfeit_travel(self, player, data, record, "mid_voyage", done)
  else
    accepted = self:finish_travel(player, data, record, false, "interrupted", done)
  end
  if not accepted then self.recoveries[player.UserId] = nil end
  return true
end

local function cancel_flight(self, env, route, flight, reason, log_label)
  local data, data_err = data_of(env, flight.player)
  if data_err then log(log_label, route.Id, flight.player and flight.player.UserId, tostring(data_err)) end
  local record = ferry_record(data)
  if record then
    self:finish_travel(flight.player, data, record, false, reason, function(ok, result)
      if ok then self:reply(flight.player, result) end
    end)
  end
  self:broadcast({ phase = "cancelled", route_id = route.Id, operation = flight.operation, reason = reason })
end

function TravelBehavior.depart(self, route, flight)
  local env = self.ferry_env
  local point = route.Outbound
  local vehicle = env.vehicles and env.vehicles[route.Id]
  local center = not vehicle and boat_center(env, point) or nil
  if not vehicle and not center then
    log("找不到摆渡锚点，本次航班取消并退票", route.Id, point.AnchorName)
    cancel_flight(self, env, route, flight, "anchor", "取消航班退票读取数据失败")
    return
  end
  local players, players_err = self:online_players()
  if not players then
    log("发船中止：在线玩家读取失败，取消航班并尝试退票", route.Id, tostring(players_err))
    if vehicle then vehicle:set_countdown_phase("idle", nil) end
    cancel_flight(self, env, route, flight, "service_error", "发船取消退票读取数据失败")
    return false, players_err
  end
  if vehicle then
    return FerryRouteVehicle.depart_with_vehicle(self, route, flight, players, travel_data, cancel_flight)
  end
  local payer, delivered_count = flight.player, 0
  for _, player in ipairs(players) do
    local data = travel_data(env, player)
    if data then
      local aboard = is_aboard(player, center, point)
      local delivered = aboard and self:teleport(player, destination_of(env, route, "Outbound", point))
      if player == payer and data.extra.recovery.ferry then
        local record = data.extra.recovery.ferry
        if delivered then record.zone = point.Zone end
        local reason = not delivered and (aboard and "teleport" or "not_aboard") or nil
        self:finish_travel(player, data, record, delivered, reason, function(ok, result)
          if ok then self:reply(player, result) end
        end)
      elseif delivered then
        self:settle(player, data, "ferry:ride", function(draft)
          draft:set_zone(point.Zone); mark_arrival(draft, point.Zone)
          return { ok = true, action = "Board", route_id = route.Id }
        end, function(ok, result) if ok then apply_tree_snapshot(env, player, data); self:reply(player, result) end end)
      end
      if delivered then delivered_count = delivered_count + 1 end
    end
  end
  if delivered_count == 0 then
    self:broadcast({ phase = "cancelled", route_id = route.Id, operation = flight.operation, reason = "empty" })
  else
    self:broadcast({ phase = "departed", route_id = route.Id, operation = flight.operation })
  end
end

function TravelBehavior.update_recoveries(self)
  local env = self.ferry_env
  if self.disposed then return false, "disposed" end
  local players, players_err = self:online_players()
  if not players then return false, players_err end
  ---@type string?
  local first_err
  for _, player in ipairs(players) do
    if is_valid_player(player) and env.left_players[player.UserId] ~= player then
      local data, data_err = data_of(env, player)
      if data_err then
        first_err = first_err or data_err
      elseif data and data.inited and not is_paused(env, player.UserId) then
        self:recover(player, data)
        drop_stale_watch(self, env, player, data)
      end
    end
  end
  sync_recovery_watch(env)
  if first_err then return false, first_err end
  return true
end

-- 就绪上报只能让航班提前开船：在船且有资格出行的乘客都已上报，或到达等待上限。
-- 锚点或在线名单读不到时视为可开船，交给 depart 走既有的取消退票路径。
local function passengers_ready(self, route, flight, now)
  if now >= flight.deadline then return true end
  local env, point = self.ferry_env, route.Outbound
  local vehicle = env.vehicles and env.vehicles[route.Id]
  local center = not vehicle and boat_center(env, point) or nil
  local players = (vehicle or center) and self:online_players()
  if not players then return true end
  for _, player in ipairs(players) do
    if is_valid_player(player) and not flight.ready[player.UserId]
        and travel_data(env, player) and is_aboard_route(env, route, player, center, point) then
      return false
    end
  end
  return true
end

--- 记录乘客“目的区已加载”的上报。上报不可信：只接受当前航班 operation、只接受此刻在船的乘客，
--- 且只影响开船时刻，从不触发扣票、退票、搬运或到达记录。
function TravelBehavior.mark_preloaded(self, player, payload)
  local env = self.ferry_env
  local route = env.game_cfg.Ferry.route(payload.route_id)
  local flight = route and self.flights[route.Id]
  if not flight or payload.operation ~= flight.operation then return false end
  local vehicle = env.vehicles and env.vehicles[route.Id]
  local center = not vehicle and boat_center(env, route.Outbound) or nil
  if (not vehicle and not center) or not travel_data(env, player)
      or not is_aboard_route(env, route, player, center, route.Outbound) then
    return false
  end
  flight.ready[player.UserId] = true
  return true
end

function TravelBehavior.step_route(self, route)
  local env = self.ferry_env
  if self.disposed then return end
  local flight, state, sailing = self.flights[route.Id], env.route_states[route.Id], env.route_sailing[route.Id]
  if not flight then
    if sailing and sailing:now() then sailing:set(false) end
    return
  end
  local now = env.world.clock.now()
  if now >= flight.depart_at and passengers_ready(self, route, flight, now) then
    self.flights[route.Id] = nil
    reset_route_states(env, route.Id)
    log("开船", route.Id, string.format("等待=%.2f秒", now - flight.boarded_at),
      now >= flight.deadline and "到等待上限" or "在船乘客已就绪")
    self:depart(route, flight)
  elseif state then
    local phase = now >= flight.depart_at and "waiting" or "countdown"
    ---@type number
    local seconds = math.max(0, (phase == "waiting" and flight.deadline or flight.depart_at) - now)
    local current = state:now()
    if phase ~= current.phase or math.ceil(seconds) ~= math.ceil(current.seconds or 0) then
      state:set({ phase = phase, route_id = route.Id, operation = flight.operation, seconds = seconds })
      if phase ~= current.phase then
        local vehicle = env.vehicles and env.vehicles[route.Id]
        if vehicle then vehicle:set_countdown_phase(phase, flight.operation) end
        self:broadcast({ phase = phase, route_id = route.Id, operation = flight.operation, seconds = seconds })
      end
    end
  end
end

function TravelBehavior.update(self)
  if self.disposed then return end
  self:update_recoveries()
  for _, route in ipairs(self.ferry_env.game_cfg.Ferry.Routes) do self:step_route(route) end
end

function FerryRouteTravel.mount_vehicle(handle, scope, route)
  return FerryRouteVehicle.mount_route(handle, scope, route, data_of, travel_data, mark_arrival, apply_tree_snapshot)
end

function FerryRouteTravel.install(behavior)
  for name, method in pairs(TravelBehavior) do behavior[name] = method end
end

return FerryRouteTravel
