local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local Spoke = require("common.packages.spoke.api")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")

local LambdaEpoch = Spoke.LambdaEpoch
local Effect = Spoke.Effect
local State = Spoke.State

local FerryRoute = {}
local Actions = { Board = "board", Return = "return_back" }

---@class FerryHandle: table<string, any>

---@type FerryHandle
local FerryBehavior = {}

local function log(...) print("[FerryRoute]", ...) end
local function is_valid_player(player) return EngineRead.is_object(player) and player.UserId ~= nil end
local function is_paused(env, user_id) return env.save ~= nil and type(env.save.is_paused) == "function" and env.save:is_paused(user_id) or false end
local function ferry_record(data) return data and data.extra and data.extra.recovery and data.extra.recovery.ferry end
local function mark_arrival(draft, zone) local arrived = draft.extra.travel.arrived; arrived[zone] = (arrived[zone] or 0) + 1 end

local function event(env, name)
  local remote = env.remote
  if not EngineRead.is_object(remote) or type(remote.get_re) ~= "function" then
    log("远程通道服务不可用", tostring(name), "missing-remote"); return nil, "missing-remote"
  end
  local ok, value, reason = EngineRead.call_method(remote, "get_re", "FerryRoute.event:" .. tostring(name), name)
  if not ok then log("获取远程通道失败", tostring(name), tostring(reason)); return nil, reason or "read_error" end
  if not EngineRead.is_object(value) then log("远程通道缺失", tostring(name), "missing-channel"); return nil, "missing-channel" end
  return value, nil
end

local function data_of(env, player)
  local player_data, uid = env.player_data, is_valid_player(player) and player.UserId or nil
  if not player_data or type(player_data.get_data_inst) ~= "function" then
    log("玩家数据服务不可用", uid, "missing-player-data"); return nil, "missing-player-data"
  end
  local ok, data = pcall(player_data.get_data_inst, player_data, player)
  if not ok then log("读取玩家数据失败", uid, tostring(data)); return nil, tostring(data) end
  if data ~= nil and type(data) ~= "table" then log("玩家数据格式异常", uid, type(data)); return nil, "invalid-player-data" end
  return data, nil
end

local function sync_tree(env, player, data)
  if type(env.lookup_tree) ~= "function" then return end
  local tree = env.lookup_tree(player)
  if tree and type(tree.sync_from_data) == "function" then
    local ok, err = pcall(tree.sync_from_data, tree, data)
    if not ok then log("同步玩家树失败", player and player.UserId, tostring(err)) end
  end
end

local function sync_recovery_watch(env)
  local active = next(env.recovery_watch_users) ~= nil
  if env.recovery_watch_active:now() ~= active then env.recovery_watch_active:set(active) end
end

local function reset_route_states(env, route_id)
  SpokeRuntime.batch(function()
    if env.route_states[route_id] then env.route_states[route_id]:set({ phase = "idle", route_id = route_id }) end
    if env.route_sailing[route_id] then env.route_sailing[route_id]:set(false) end
  end)
end

local function drop_stale_watch(self, env, player, data)
  if env.recovery_watch_users[player.UserId] and not ferry_record(data) and not self.recoveries[player.UserId] then
    env.recovery_watch_users[player.UserId] = nil
    sync_recovery_watch(env)
  end
end

function FerryBehavior.reply(self, player, payload)
  local channel, err = event(self.ferry_env, "FerryResult")
  if not channel then return false, err end
  local ok, _, reason = EngineRead.call_method(channel, "FireClient", "FerryRoute.reply", player, payload)
  if not ok then log("FerryResult 下发失败", player and player.UserId, tostring(reason)); return false, reason end
  return true
end

function FerryBehavior.broadcast(self, payload)
  local channel, err = event(self.ferry_env, "FerryState")
  if not channel then return false, err end
  local ok, _, reason = EngineRead.call_method(channel, "FireAllClients", "FerryRoute.broadcast", payload)
  if not ok then log("FerryState 广播失败", tostring(reason)); return false, reason end
  return true
end

function FerryBehavior.fail(self, player, action, reason)
  log("请求拒绝", player and player.UserId, action, tostring(reason))
  self:reply(player, { ok = false, action = action, reason = reason })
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
  return self.board_pending[route_id] or self.flights[route_id]
end

function FerryBehavior.finish_travel(self, player, data, record, delivered, reason, done)
  local env = self.ferry_env
  return self:settle(player, data, delivered and "ferry:confirm" or "ferry:refund", function(draft)
    local pending = draft.extra.recovery.ferry
    if not pending or pending.operation ~= record.operation then return nil, "recovery" end
    if delivered then
      if record.zone then draft:SetZone(record.zone); mark_arrival(draft, record.zone) end
    elseif record.action == "Board" then
      if not draft:AddItem(record.ticket) then return nil, "full" end
    elseif not draft:AddCoin(record.price, nil, "ferry:return:refund") then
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
    if ok then sync_tree(env, player, data) end
    done(ok, result)
  end)
end

function FerryBehavior.board(self, player, data, route, operation)
  local env = self.ferry_env
  local save, interact, point = env.save, env.interact, route.Outbound
  if self:pending_flight(route.Id) then return self:fail(player, "Board", "sailing") end
  if not interact or not interact:in_range(player, point) then return self:fail(player, "Board", "range") end
  local flight = { player = player, operation = operation.id, route_id = route.Id }
  local session = save.sessions[player.UserId]
  self.board_pending[route.Id] = flight
  local accepted, reason = self:settle(player, data, "ferry:board", function(draft)
    if not draft:ConsumeItem(point.Ticket) then return nil, "ticket" end
    draft.extra.recovery.ferry = {
      operation = operation.id, identity = operation, action = "Board",
      route_id = route.Id, ticket = point.Ticket, zone = point.Zone, state = "pending",
    }
    return { ok = true, action = "Board", route_id = route.Id, seconds = point.CountdownSec, operation = operation }
  end, function(ok, result)
    if self.board_pending[route.Id] ~= flight or not save:is_current(player.UserId, session, data) then return end
    self.board_pending[route.Id] = nil
    if not ok then self:fail(player, "Board", result); return end
    SpokeRuntime.batch(function()
      sync_tree(env, player, data)
      self.flights[route.Id] = { player = player, operation = operation.id, route_id = route.Id, depart_at = env.world.clock.now() + point.CountdownSec }
      env.route_states[route.Id]:set({ phase = "countdown", route_id = route.Id, operation = operation.id, seconds = point.CountdownSec })
      if env.route_sailing[route.Id] then env.route_sailing[route.Id]:set(true) end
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

function FerryBehavior.return_back(self, player, data, route, operation)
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
    if not draft:SpendCoin(point.Price, nil, "ferry:return") then return nil, "coin" end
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
    sync_tree(env, player, data)
    local delivered = self:teleport(player, point.destination)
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

function FerryBehavior.recover(self, player, data)
  local record = ferry_record(data)
  if not record then return false end
  local flight = record.route_id and self:pending_flight(record.route_id)
  if flight ~= nil and flight.player == player and flight.operation == record.operation then return true end
  if self.recoveries[player.UserId] then return true end
  self.recoveries[player.UserId] = player
  local accepted = self:finish_travel(player, data, record, false, "interrupted", function(ok, result)
    if self.recoveries[player.UserId] == player then self.recoveries[player.UserId] = nil end
    if ok then self:reply(player, result) end
  end)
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

function FerryBehavior.depart(self, route, flight)
  local env = self.ferry_env
  local point = route.Outbound
  local anchor = env.interact and env.interact:find_anchor(point.AnchorName)
  local center = anchor and anchor.Position
  if not center then
    log("找不到摆渡锚点，本次航班取消并退票", route.Id, point.AnchorName)
    cancel_flight(self, env, route, flight, "anchor", "取消航班退票读取数据失败")
    return
  end
  local players, players_err = self:online_players()
  if not players then
    log("发船中止：在线玩家读取失败，取消航班并尝试退票", route.Id, tostring(players_err))
    cancel_flight(self, env, route, flight, "service_error", "发船取消退票读取数据失败")
    return false, players_err
  end
  local payer, delivered_count = flight.player, 0
  for _, player in ipairs(players) do
    if env.left_players[player.UserId] ~= player then
      local data, data_err = data_of(env, player)
      if not data_err and data and data.inited and not is_paused(env, player.UserId) then
        local pos = player.Character and player.Character.Position
        local aboard = pos and Number.flat_distance(pos, center) <= point.BoatRange
        local delivered = aboard and self:teleport(player, point.destination)
        if player == payer and data.extra.recovery.ferry then
          local record = data.extra.recovery.ferry
          if delivered then record.zone = point.Zone end
          local reason = not delivered and (aboard and "teleport" or "not_aboard") or nil
          self:finish_travel(player, data, record, delivered, reason, function(ok, result)
            if ok then self:reply(player, result) end
          end)
        elseif delivered then
          self:settle(player, data, "ferry:ride", function(draft)
            draft:SetZone(point.Zone); mark_arrival(draft, point.Zone)
            return { ok = true, action = "Board", route_id = route.Id }
          end, function(ok, result) if ok then sync_tree(env, player, data); self:reply(player, result) end end)
        end
        if delivered then delivered_count = delivered_count + 1 end
      end
    end
  end
  if delivered_count == 0 then
    self:broadcast({ phase = "cancelled", route_id = route.Id, operation = flight.operation, reason = "empty" })
  else
    self:broadcast({ phase = "departed", route_id = route.Id, operation = flight.operation })
  end
end

function FerryBehavior.update_recoveries(self)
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

function FerryBehavior.step_route(self, route)
  local env = self.ferry_env
  if self.disposed then return end
  local flight, state, sailing = self.flights[route.Id], env.route_states[route.Id], env.route_sailing[route.Id]
  if not flight then
    if sailing and sailing:now() then sailing:set(false) end
    return
  end
  local now = env.world.clock.now()
  if now >= flight.depart_at then
    self.flights[route.Id] = nil
    reset_route_states(env, route.Id)
    self:depart(route, flight)
  elseif state then
    ---@type number
    local seconds = math.max(0, flight.depart_at - now)
    if math.ceil(seconds) ~= math.ceil(state:now().seconds or 0) then
      state:set({ phase = "countdown", route_id = route.Id, operation = flight.operation, seconds = seconds })
    end
  end
end

function FerryBehavior.update(self)
  if self.disposed then return end
  self:update_recoveries()
  for _, route in ipairs(GameCfg.Ferry.Routes) do self:step_route(route) end
end

function FerryBehavior.on_player_added(self, player)
  local env = self.ferry_env
  if not is_valid_player(player) then return false, "invalid-player" end
  env.left_players[player.UserId] = nil
  local now, channel, ch_err = env.world.clock.now(), nil, nil
  for _, route in ipairs(GameCfg.Ferry.Routes) do
    local flight = self.flights[route.Id]
    if flight and flight.depart_at and now < flight.depart_at then
      if channel == nil and ch_err == nil then channel, ch_err = event(env, "FerryState") end
      if channel then
        local ok_send, _, reason_send = EngineRead.call_method(channel, "FireClient", "FerryRoute.on_player_added",
          player, { phase = "countdown", route_id = route.Id, operation = flight.operation, seconds = flight.depart_at - now })
        if not ok_send then log("入场同步航班倒计时失败", player.UserId, route.Id, tostring(reason_send)) end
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
  for route_id, flight in pairs(self.flights) do
    if flight.player == player then
      interrupted = true
      self.flights[route_id] = nil
      reset_route_states(env, route_id)
      self:broadcast({ phase = "cancelled", route_id = route_id, operation = flight.operation, reason = "payer_left" })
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
  local method, seq = Actions[payload.action], payload.seq
  if not method or type(seq) ~= "number" or seq ~= math.floor(seq) then return false end
  local route = GameCfg.Ferry.route(payload.route_id)
  if not route then self:fail(player, payload.action, "route"); return false end
  local data, data_err = data_of(env, player)
  if data_err then self:fail(player, payload.action, "data_error"); return false, data_err end
  if not data then return false end

  local kind = payload.action == "Board" and "ferry:board" or "ferry:return"
  if not env.save or type(env.save.resolve_request) ~= "function" or not data.inited or is_paused(env, player.UserId) then
    return self:fail(player, payload.action, "save")
  end
  local operation, status = env.save:resolve_request(player, data, kind, payload.requestId or seq)
  if not operation then return self:fail(player, payload.action, status) end
  if status == "replay" then
    if payload.requestId == nil then return false end
    local flight = self:pending_flight(route.Id)
    if data.extra.recovery.ferry and not (flight ~= nil and flight.player == player and flight.operation == operation.id) then
      self:recover(player, data)
      local final = ferry_final(data, operation.id)
      if final then self:reply(player, final); return true end
      return self:fail(player, payload.action, "pending")
    end
    return self:settle(player, data, kind, function() return nil, "replay" end, function(ok, result)
      if not ok then self:fail(player, payload.action, result); return end
      self:reply(player, ferry_final(data, operation.id) or result)
    end, operation)
  end
  local last = self.last_seq[player.UserId]
  if last and seq <= last then return false end
  self.last_seq[player.UserId] = seq
  if data.extra.recovery.ferry then
    self:recover(player, data)
    return self:fail(player, payload.action, "pending")
  end
  return self[method](self, player, data, route, operation)
end

function FerryRoute.mount(world, opts)
  opts = type(opts) == "table" and opts or {}
  local handle = {
    last_seq = {}, recoveries = {}, return_pending = {}, flights = {}, board_pending = {}, disposed = false,
  }
  handle.ferry_env = {
    world = world, opts = opts, remote = opts.remote, player_data = opts.player_data, save = opts.save,
    interact = opts.interact, players_service = opts.players_service, lookup_tree = opts.lookup_tree,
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
        scope:call(Effect.new("FerryClock:" .. route.Id, function(es)
          if index == 1 then
            es:subscribe(world.clock.on_second, function() handle:update_recoveries() end)
            es:phase("FerryRecoveryWatch", env.recovery_watch_active, function(ps)
              ps:subscribe(world.clock.on_frame, function() handle:update_recoveries() end)
            end)
          end
          es:phase("FerrySailing:" .. route.Id, sailing, function(ps)
            ps:subscribe(world.clock.on_frame, function() handle:step_route(route) end)
          end)
        end))
        scope:on_cleanup(function()
          env.route_states[route.Id], env.route_sailing[route.Id] = nil, nil
          if index == 1 then
            handle.disposed, handle.last_seq, env.recovery_watch_users = true, {}, {}
          end
          handle.flights[route.Id] = nil
          handle.board_pending[route.Id] = nil
        end)
      end))
    end
  end
  world.ferry = handle
  return handle
end

return FerryRoute