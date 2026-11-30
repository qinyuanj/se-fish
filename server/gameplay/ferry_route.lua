local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local Spoke = require("common.packages.spoke.api")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")

local LambdaEpoch = Spoke.LambdaEpoch
local Effect = Spoke.Effect
local State = Spoke.State

local FerryRoute = {}

local function is_valid_player(player)
  return EngineRead.is_object(player) and player.UserId ~= nil
end

local function mark_arrival(draft, zone)
  local arrived = draft.extra.travel.arrived
  arrived[zone] = (arrived[zone] or 0) + 1
end

-- 摆渡句柄：状态字段留在句柄上，外部依赖装进 ferry_env；方法名沿用拆分前的 handle 方法名。
---@class FerryHandle: table<string, any>

---@type FerryHandle
local FerryBehavior = {}
local Actions = { Board = "board", Return = "return_back" }

local function log(...)
  print("[FerryRoute]", ...)
end

local function event(env, name)
  local remote = env.remote
  if not EngineRead.is_object(remote) or type(remote.get_re) ~= "function" then log("远程通道服务不可用", tostring(name), "missing-remote"); return nil, "missing-remote" end
  local ok, value, reason = EngineRead.call_method(remote, "get_re", "FerryRoute.event:" .. tostring(name), name)
  if not ok then log("获取远程通道失败", tostring(name), tostring(reason)); return nil, reason or "read_error" end; if not EngineRead.is_object(value) then log("远程通道缺失", tostring(name), "missing-channel"); return nil, "missing-channel" end; return value, nil
end

local function data_of(env, player)
  local player_data = env.player_data
  local uid = is_valid_player(player) and player.UserId or nil
  if not player_data or type(player_data.get_data_inst) ~= "function" then log("玩家数据服务不可用", uid, "missing-player-data"); return nil, "missing-player-data" end
  local ok, data = pcall(player_data.get_data_inst, player_data, player); if not ok then log("读取玩家数据失败", uid, tostring(data)); return nil, tostring(data) end; if data ~= nil and type(data) ~= "table" then log("玩家数据格式异常", uid, type(data)); return nil, "invalid-player-data" end; return data, nil
end

local function is_paused(env, user_id)
  local save = env.save
  return save ~= nil and type(save.is_paused) == "function" and save:is_paused(user_id) or false
end

local function sync_tree(env, player, data)
  local lookup_tree = env.lookup_tree
  if type(lookup_tree) ~= "function" then return end
  local tree = lookup_tree(player)
  if tree and type(tree.sync_from_data) == "function" then
    local ok, err = pcall(tree.sync_from_data, tree, data)
    if not ok then log("同步玩家树失败", player and player.UserId, tostring(err)) end
  end
end

local function sync_recovery_watch(env)
  local active = next(env.recovery_watch_users) ~= nil
  if env.recovery_watch_active:now() ~= active then
    env.recovery_watch_active:set(active)
  end
end

function FerryBehavior.reply(self, player, payload)
  local channel, err = event(self.ferry_env, "FerryResult"); if not channel then return false, err end
  local ok, _, reason = EngineRead.call_method(channel, "FireClient", "FerryRoute.reply", player, payload); if not ok then log("FerryResult 下发失败", player and player.UserId, tostring(reason)); return false, reason end; return true
end

function FerryBehavior.broadcast(self, payload)
  local channel, err = event(self.ferry_env, "FerryState"); if not channel then return false, err end
  local ok, _, reason = EngineRead.call_method(channel, "FireAllClients", "FerryRoute.broadcast", payload); if not ok then log("FerryState 广播失败", tostring(reason)); return false, reason end; return true
end

function FerryBehavior.fail(self, player, action, reason)
  log("请求拒绝", player and player.UserId, action, tostring(reason))
  self:reply(player, { ok = false, action = action, reason = reason })
  return false
end

--- opts.online_players 回调：成功返回列表，失败归一成错误码。
local function opts_players(read)
  local ok, list = pcall(read)
  if ok and type(list) == "table" then return list, nil end
  local err = ok and ("invalid-list:" .. type(list)) or tostring(list)
  log("读取在线玩家失败", "opts.online_players", err)
  return nil, err
end

--- Players 服务取在线玩家：缺服务、读失败、列表格式错误都归一成错误码。
local function service_players(players_service)
  if not EngineRead.is_object(players_service) or type(players_service.GetPlayers) ~= "function" then
    log("读取在线玩家失败", "Players", "missing-service")
    return nil, "missing-service"
  end
  local ok, list, reason = EngineRead.call_method(players_service, "GetPlayers", "FerryRoute.online_players")
  if not ok then
    log("读取在线玩家失败", "Players.GetPlayers", tostring(reason))
    return nil, reason or "read_error"
  end
  if type(list) ~= "table" then
    log("读取在线玩家失败", "Players.GetPlayers", "invalid-list:" .. type(list))
    return nil, "invalid-list"
  end
  return list, nil
end

function FerryBehavior.online_players(self)
  local env = self.ferry_env
  local read = env.opts.online_players
  if type(read) == "function" then return opts_players(read) end
  return service_players(env.players_service)
end

--- 查询玩家树：未提供查询函数时返回 nil 与 true，查询失败返回 nil 与 false。
local function player_tree(lookup_tree, player)
  if type(lookup_tree) ~= "function" then return nil, true end
  local ok, tree = pcall(lookup_tree, player)
  if not ok then
    log("传送中止：查询玩家树失败", player.UserId, tostring(tree))
    return nil, false
  end
  return tree, true
end

--- 传送前挂起特殊道具：返回 false 表示本次传送应当中止。
local function suspend_items(tree, player)
  if type(tree) ~= "table" then return true end
  if type(tree.suspend_special_item) ~= "function" then return true end
  local ok, result = pcall(tree.suspend_special_item, tree)
  if ok and result ~= false then return true end
  log("传送中止：特殊道具挂起失败", player.UserId, ok and "returned-false" or tostring(result))
  return false
end

--- 把角色摆到目标点：优先 SetPosition，退回 Position 赋值，异常只打日志。
local function place_character(character, dest, player)
  local ok, err = pcall(function()
    local pos = Vector3.New(dest.x, dest.y, dest.z)
    if character.SetPosition then
      character:SetPosition(pos)
    else
      character.Position = pos
    end
  end)
  if not ok then log("传送失败", player.UserId, tostring(err)) end
  return ok
end

function FerryBehavior.teleport(self, player, dest)
  local character = player and player.Character
  if not character then
    log("传送失败", player and player.UserId, "角色缺失")
    return false
  end
  local tree, lookup_ok = player_tree(self.ferry_env.lookup_tree, player)
  if not lookup_ok then return false end
  if not suspend_items(tree, player) then return false end
  return place_character(character, dest, player)
end

function FerryBehavior.settle(self, player, data, kind, transform, done, operation)
  local save = self.ferry_env.save
  if not save or type(save.next_operation) ~= "function" or type(save.execute) ~= "function" then
    return false, "save"
  end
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

--- 交付/退款分支：送达则写区，未送达按动作退票或退金币。
local function refund_draft(draft, record, delivered)
  if delivered then
    if record.zone then
      draft:SetZone(record.zone)
      mark_arrival(draft, record.zone)
    end
    return nil
  end
  if record.action == "Board" then
    if not draft:AddItem(record.ticket) then return "full" end
    return nil
  end
  if not draft:AddCoin(record.price, nil, "ferry:return:refund") then return "coin" end
  return nil
end

--- 汇总已落盘的最终记录，写入本次结果并交给草稿。
local function write_finals(draft, record, result)
  local finals = {}
  local previous = draft.extra.recovery.ferryFinal
  for _, prior in ipairs(draft.save_meta.operations) do
    local kept = previous and previous[prior.id]
    if kept then finals[prior.id] = kept end
  end
  finals[record.operation] = result
  draft.extra.recovery.ferryFinal = finals
  return result
end

--- 结算变换：校验挂起记录后回退或交付，并写回最终记录。
local function travel_draft(draft, record, delivered, reason)
  local pending = draft.extra.recovery.ferry
  if not pending or pending.operation ~= record.operation then return nil, "recovery" end
  local err = refund_draft(draft, record, delivered)
  if err then return nil, err end
  draft.extra.recovery.ferry = nil
  return write_finals(draft, record, { ok = delivered, action = record.action, route_id = record.route_id,
    price = record.price, operation = record.identity, reason = not delivered and reason or nil })
end

function FerryBehavior.finish_travel(self, player, data, record, delivered, reason, done)
  local env = self.ferry_env
  return self:settle(player, data, delivered and "ferry:confirm" or "ferry:refund", function(draft)
    return travel_draft(draft, record, delivered, reason)
  end, function(ok, result)
    if ok then sync_tree(env, player, data) end
    done(ok, result)
  end)
end

--- 登船存档变换：扣票并写入挂起记录。
local function board_draft(draft, point, operation, route)
  if not draft:ConsumeItem(point.Ticket) then return nil, "ticket" end
  draft.extra.recovery.ferry = { operation = operation.id, identity = operation, action = "Board",
    route_id = route.Id, ticket = point.Ticket, zone = point.Zone, state = "pending" }
  return { ok = true, action = "Board", route_id = route.Id, seconds = point.CountdownSec,
    operation = operation }
end

--- 登船结算回调：航班被顶替或会话失效后不再收尾，成功则排航班并广播倒计时。
local function on_board_settled(self, state, ok, result)
  local env, save, player, data = state.env, state.save, state.player, state.data
  local route, point, operation = state.route, state.point, state.operation
  if self.board_pending[route.Id] ~= state.flight then return end
  if not save:is_current(player.UserId, state.session, data) then return end
  self.board_pending[route.Id] = nil
  if not ok then self:fail(player, "Board", result) return end
  SpokeRuntime.batch(function()
    sync_tree(env, player, data)
    self.flights[route.Id] = { player = player, operation = operation.id, route_id = route.Id,
      depart_at = env.world.clock.now() + point.CountdownSec }
    env.route_states[route.Id]:set({ phase = "countdown", route_id = route.Id,
      operation = operation.id, seconds = point.CountdownSec })
    if env.route_sailing[route.Id] then env.route_sailing[route.Id]:set(true) end
  end)
  self:broadcast({ phase = "countdown", route_id = route.Id, operation = operation.id,
    seconds = point.CountdownSec })
  self:reply(player, result)
end

function FerryBehavior.board(self, player, data, route, operation)
  local env = self.ferry_env
  local save, interact = env.save, env.interact
  local point = route.Outbound
  if self:pending_flight(route.Id) then return self:fail(player, "Board", "sailing") end
  if not interact or not interact:in_range(player, point) then return self:fail(player, "Board", "range") end
  local flight = { player = player, operation = operation.id, route_id = route.Id }
  self.board_pending[route.Id] = flight
  local state = { env = env, save = save, player = player, data = data, route = route, point = point,
    operation = operation, flight = flight, session = save.sessions[player.UserId] }
  local accepted, reason = self:settle(player, data, "ferry:board", function(draft)
    return board_draft(draft, point, operation, route)
  end, function(ok, result)
    on_board_settled(self, state, ok, result)
  end, operation)
  if not accepted and self.board_pending[route.Id] == flight then
    self.board_pending[route.Id] = nil
    return self:fail(player, "Board", reason or "save")
  end
  return accepted
end

--- 返航存档变换：扣费并写入挂起记录。
local function return_draft(draft, point, record, operation, route)
  if not draft:SpendCoin(point.Price, nil, "ferry:return") then return nil, "coin" end
  draft.extra.recovery.ferry = record
  return { ok = true, action = "Return", route_id = route.Id, price = point.Price, operation = operation }
end

--- 返航落盘回执：玩家仍持有同一挂起记录时清空，并按落盘结果回包或拒绝。
local function finish_return(self, player, record, written, final)
  if self.return_pending[player.UserId] ~= record then return end
  self.return_pending[player.UserId] = nil
  if written then self:reply(player, final) else self:fail(player, "Return", final) end
end

--- 返航结算回调：挂起记录被顶替后不再处理，成功则传送并按落盘结果回执。
local function on_return_settled(self, state, ok, result)
  local player, data, point = state.player, state.data, state.point
  if self.return_pending[player.UserId] ~= state.record then return end
  if not ok then
    self.return_pending[player.UserId] = nil
    state.outcome = false
    self:fail(player, "Return", result)
    return
  end
  sync_tree(state.env, player, data)
  local delivered = self:teleport(player, point.destination)
  state.outcome = delivered
  self:finish_travel(player, data, state.record, delivered, "teleport", function(written, final)
    finish_return(self, player, state.record, written, final)
  end)
end

function FerryBehavior.return_back(self, player, data, route, operation)
  local env = self.ferry_env
  local interact = env.interact
  local point = route.Return
  if not interact or not interact:in_range(player, point) then return self:fail(player, "Return", "range") end
  local record = { operation = operation.id, identity = operation, action = "Return", route_id = route.Id,
    price = point.Price, state = "pending", zone = point.Zone }
  self.return_pending[player.UserId] = record
  local state = { env = env, player = player, data = data, point = point, record = record, outcome = nil }
  local accepted, reason = self:settle(player, data, "ferry:return", function(draft)
    return return_draft(draft, point, record, operation, route)
  end, function(ok, result)
    on_return_settled(self, state, ok, result)
  end, operation)
  if not accepted and state.outcome == nil then
    self.return_pending[player.UserId] = nil
    return self:fail(player, "Return", reason or "save")
  end
  return accepted and state.outcome ~= false
end

--- 存档里的摆渡恢复记录；没有则返回 nil。
local function ferry_record(data)
  local extra = data and data.extra
  return extra and extra.recovery and extra.recovery.ferry
end

--- 玩家是否仍在本次航班上：航班归属与操作都和恢复记录一致。
local function still_flying(self, player, record)
  local flight = record.route_id and self:pending_flight(record.route_id)
  return flight ~= nil and flight.player == player and flight.operation == record.operation
end

--- 中断恢复的回执：释放占位后按结算结果回包。
local function finish_interrupted(self, player, ok, result)
  if self.recoveries[player.UserId] == player then self.recoveries[player.UserId] = nil end
  if ok then self:reply(player, result) end
end

function FerryBehavior.recover(self, player, data)
  local record = ferry_record(data)
  if not record then return false end
  if still_flying(self, player, record) then return true end
  if self.recoveries[player.UserId] then return true end
  self.recoveries[player.UserId] = player
  local accepted = self:finish_travel(player, data, record, false, "interrupted", function(ok, result)
    finish_interrupted(self, player, ok, result)
  end)
  if not accepted then self.recoveries[player.UserId] = nil end
  return true
end

--- 取消航班：读取存档后按失败原因退票，并广播取消。
local function refund_flight(self, env, route, flight, reason, log_label)
  local data, data_err = data_of(env, flight.player)
  if data_err then
    log(log_label, route.Id, flight.player and flight.player.UserId, tostring(data_err))
  end
  local record = ferry_record(data)
  if record then
    self:finish_travel(flight.player, data, record, false, reason, function(ok, result)
      if ok then self:reply(flight.player, result) end
    end)
  end
end

local function cancel_flight(self, env, route, flight, reason, log_label)
  refund_flight(self, env, route, flight, reason, log_label)
  self:broadcast({ phase = "cancelled", route_id = route.Id, operation = flight.operation, reason = reason })
end

--- 逐个在线玩家结算登船：传送、付款人退票与乘船操作。
local function settle_ready(env, data, data_err, user_id)
  if data_err then return false end
  if not data then return false end
  if not data.inited then return false end
  return not is_paused(env, user_id)
end

--- 玩家是否在船上：有角色位置且到锚点中心的水平距离不超过登船范围。
local function is_aboard(player, center, boat_range)
  local pos = player.Character and player.Character.Position
  return pos and Number.flat_distance(pos, center) <= boat_range
end

--- 付款人结算：送达则记区，未送达按原因退票。
local function settle_payer(self, point, player, data, delivered, aboard)
  local record = data.extra.recovery.ferry
  if delivered then record.zone = point.Zone end
  local reason = not delivered and (aboard and "teleport" or "not_aboard") or nil
  self:finish_travel(player, data, record, delivered, reason, function(ok, result)
    if ok then self:reply(player, result) end
  end)
end

--- 乘船玩家结算：写区后按结果回包。
local function settle_rider(self, env, route, point, player, data)
  self:settle(player, data, "ferry:ride", function(draft)
    draft:SetZone(point.Zone); mark_arrival(draft, point.Zone)
    return { ok = true, action = "Board", route_id = route.Id }
  end, function(ok, result) if ok then sync_tree(env, player, data); self:reply(player, result) end end)
end

--- 结算一名玩家的登船：返回是否送达，不可结算的玩家返回 false。
local function board_one(self, env, route, point, center, player, payer)
  local data, data_err = data_of(env, player)
  if not settle_ready(env, data, data_err, player.UserId) then return false end
  local aboard = is_aboard(player, center, point.BoatRange)
  local delivered = aboard and self:teleport(player, point.destination)
  if player == payer and data.extra.recovery.ferry then
    settle_payer(self, point, player, data, delivered, aboard)
  elseif delivered then
    settle_rider(self, env, route, point, player, data)
  end
  return delivered
end

local function board_players(self, env, route, point, center, flight, players)
  local payer, delivered_count = flight.player, 0
  for _, player in ipairs(players) do
    if env.left_players[player.UserId] ~= player then
      if board_one(self, env, route, point, center, player, payer) then
        delivered_count = delivered_count + 1
      end
    end
  end
  return delivered_count
end

function FerryBehavior.depart(self, route, flight)
  local env = self.ferry_env
  local interact = env.interact
  local point = route.Outbound
  local anchor = interact and interact:find_anchor(point.AnchorName)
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
  if board_players(self, env, route, point, center, flight, players) == 0 then
    self:broadcast({ phase = "cancelled", route_id = route.Id, operation = flight.operation, reason = "empty" })
  else
    self:broadcast({ phase = "departed", route_id = route.Id, operation = flight.operation })
  end
end

--- 可恢复：数据存在、已初始化且未暂停。
local function resume_ready(env, data, user_id)
  if not data then return false end
  if not data.inited then return false end
  return not is_paused(env, user_id)
end

--- 恢复记录已消失时摘掉恢复监听。
local function drop_stale_watch(self, env, player, data)
  if not env.recovery_watch_users[player.UserId] then return end
  if ferry_record(data) or self.recoveries[player.UserId] then return end
  env.recovery_watch_users[player.UserId] = nil
  sync_recovery_watch(env)
end

--- 恢复单个玩家：返回读档错误码，其余情况返回 nil。
local function recover_one(self, env, player)
  if not is_valid_player(player) then return nil end
  if env.left_players[player.UserId] == player then return nil end
  local data, data_err = data_of(env, player)
  if data_err then return data_err end
  if not resume_ready(env, data, player.UserId) then return nil end
  self:recover(player, data)
  drop_stale_watch(self, env, player, data)
  return nil
end

function FerryBehavior.update_recoveries(self)
  local env = self.ferry_env
  if self.disposed then return false, "disposed" end
  local players, players_err = self:online_players()
  if not players then return false, players_err end
  ---@type string?
  local first_err
  for _, player in ipairs(players) do
    first_err = first_err or recover_one(self, env, player)
  end
  sync_recovery_watch(env)
  if first_err then return false, first_err end
  return true
end

--- 无航班时复位航线：返航标志为真则落回 false。
local function idle_route(sailing)
  if sailing and sailing:now() then sailing:set(false) end
end

--- 到点发船：清空航班、复位状态后交给 depart。
local function launch_route(self, _env, route, flight, state, sailing)
  self.flights[route.Id] = nil
  SpokeRuntime.batch(function()
    if state then state:set({ phase = "idle", route_id = route.Id }) end
    if sailing then sailing:set(false) end
  end)
  self:depart(route, flight)
end

--- 倒计时状态：秒数取整变化时才写状态。
local function count_down(state, route, flight, now)
  ---@type number
  local seconds = math.max(0, flight.depart_at - now)
  local current = state:now()
  if math.ceil(seconds) ~= math.ceil(current.seconds or 0) then
    state:set({ phase = "countdown", route_id = route.Id, operation = flight.operation, seconds = seconds })
  end
end

function FerryBehavior.step_route(self, route)
  local env = self.ferry_env
  if self.disposed then return end
  local flight = self.flights[route.Id]
  local state = env.route_states[route.Id]
  local sailing = env.route_sailing[route.Id]
  if not flight then return idle_route(sailing) end
  local now = env.world.clock.now()
  if now >= flight.depart_at then
    launch_route(self, env, route, flight, state, sailing)
  elseif state then
    count_down(state, route, flight, now)
  end
end

function FerryBehavior.update(self)
  if self.disposed then return end
  self:update_recoveries()
  for _, route in ipairs(GameCfg.Ferry.Routes) do
    self:step_route(route)
  end
end

--- 向单个玩家补发某条航线的倒计时；通道缺失时静默跳过。
local function send_countdown(channel, player, route, flight, now)
  if not channel then return end
  local ok_send, _, reason_send = EngineRead.call_method(channel, "FireClient", "FerryRoute.on_player_added",
    player, { phase = "countdown", route_id = route.Id, operation = flight.operation, seconds = flight.depart_at - now })
  if not ok_send then log("入场同步航班倒计时失败", player.UserId, route.Id, tostring(reason_send)) end
end

--- 入场补发每条航线的倒计时：通道只取一次，取失败后不再重试。
local function push_countdowns(self, env, player)
  local now, channel, ch_err = env.world.clock.now(), nil, nil
  for _, route in ipairs(GameCfg.Ferry.Routes) do
    local flight = self.flights[route.Id]
    if flight and flight.depart_at and now < flight.depart_at then
      if channel == nil and ch_err == nil then channel, ch_err = event(env, "FerryState") end
      send_countdown(channel, player, route, flight, now)
    end
  end
end

function FerryBehavior.on_player_added(self, player)
  local env = self.ferry_env
  if not is_valid_player(player) then return false, "invalid-player" end
  env.left_players[player.UserId] = nil
  push_countdowns(self, env, player)
  local data, data_err = data_of(env, player)
  if data_err then return false, data_err end
  if resume_ready(env, data, player.UserId) then
    self:recover(player, data)
    drop_stale_watch(self, env, player, data)
  end
  return true
end

-- 玩家离场取消航班时把该航线复位成 idle：两个 State 都可能没建点，逐个判空。
local function reset_route_states(env, route_id)
  SpokeRuntime.batch(function()
    if env.route_states[route_id] then env.route_states[route_id]:set({ phase = "idle", route_id = route_id }) end
    if env.route_sailing[route_id] then env.route_sailing[route_id]:set(false) end
  end)
end

function FerryBehavior:on_player_removing(player)
  local env = self.ferry_env
  if not is_valid_player(player) then return end
  local interrupted = false
  env.left_players[player.UserId] = player
  self.last_seq[player.UserId] = nil
  self.recoveries[player.UserId] = nil
  if self.return_pending[player.UserId] then
    interrupted = true
    self.return_pending[player.UserId] = nil
  end
  for route_id, flight in pairs(self.board_pending) do
    if flight.player == player then
      interrupted = true
      self.board_pending[route_id] = nil
    end
  end
  for route_id, flight in pairs(self.flights) do
    if flight.player == player then
      interrupted = true
      self.flights[route_id] = nil
      reset_route_states(env, route_id)
      self:broadcast({ phase = "cancelled", route_id = route_id, operation = flight.operation,
        reason = "payer_left" })
    end
  end
  if interrupted then
    env.recovery_watch_users[player.UserId] = true
    sync_recovery_watch(env)
  end
end

--- 存档不可用时的拒绝：保留 fail 的返回值给调用方。
local function replay_save_unavailable(self, player, payload)
  return self:fail(player, payload.action, "save")
end

--- 已落盘的最终记录；没有则返回 nil。
local function ferry_final(data, operation_id)
  local finals = data.extra.recovery.ferryFinal
  return finals and finals[operation_id]
end

--- 重放回执：成功回最终记录，失败按原因拒绝。
local function replay_reply(self, player, data, operation, payload, ok, result)
  if not ok then self:fail(player, payload.action, result) return end
  self:reply(player, ferry_final(data, operation.id) or result)
end

--- 恢复仍未落盘的挂起记录：先恢复再按最终记录回包，否则按挂起拒绝。
local function replay_pending(self, player, data, operation, payload)
  self:recover(player, data)
  local final = ferry_final(data, operation.id)
  if final then self:reply(player, final) return true end
  return self:fail(player, payload.action, "pending")
end

--- 重放请求：按已落盘的操作回包，仍在航班上则退回挂起态。
local function handle_replay(self, player, data, kind, operation, payload, route)
  if payload.requestId == nil then return false end
  local flight = self:pending_flight(route.Id)
  local active = flight ~= nil and flight.player == player and flight.operation == operation.id
  if data.extra.recovery.ferry and not active then
    return replay_pending(self, player, data, operation, payload)
  end
  return self:settle(player, data, kind, function() return nil, "replay" end, function(ok, result)
    replay_reply(self, player, data, operation, payload, ok, result)
  end, operation)
end

--- 仍持有恢复记录时先恢复再拒绝，避免重复提交。
local function recover_pending(self, player, data, action)
  if not data.extra.recovery.ferry then return false end
  self:recover(player, data)
  return true, self:fail(player, action, "pending")
end

--- 请求前置：句柄可用、玩家合法、载荷是表。
local function request_allowed(self, player, payload)
  if self.disposed then return false end
  if not is_valid_player(player) then return false end
  return type(payload) == "table"
end

--- 动作与序号：返回分发方法名与序号，识别不出时返回 nil。
local function action_method(payload)
  local method = Actions[payload.action]
  if not method then return nil end
  local seq = payload.seq
  if type(seq) ~= "number" or seq ~= math.floor(seq) then return nil end
  return method, seq
end

--- 请求类型：登船与返航各自的落盘操作名。
local function request_kind(payload)
  return payload.action == "Board" and "ferry:board" or "ferry:return"
end

--- 存档是否可用：请求解析可用、数据已初始化且未暂停。
local function save_usable(env, save, data, player)
  if not save or type(save.resolve_request) ~= "function" then return false end
  if not data.inited then return false end
  return not is_paused(env, player.UserId)
end

--- 校验请求并取出方法、序号、航线与玩家数据；无法继续时已按原语义回包，返回 nil。
local function request_context(self, player, payload)
  if not request_allowed(self, player, payload) then return nil end
  local method, seq = action_method(payload)
  if not method then return nil end
  local route = GameCfg.Ferry.route(payload.route_id)
  if not route then
    self:fail(player, payload.action, "route")
    return nil
  end
  local data, data_err = data_of(self.ferry_env, player)
  if data_err then
    self:fail(player, payload.action, "data_error")
    return nil, data_err
  end
  if not data then return nil end
  return { method = method, seq = seq, route = route, data = data, kind = request_kind(payload) }
end

--- 重放、重复序号与未决恢复的收口：返回 true 表示已处理，第二个值是回给调用方的结果。
local function intercept_request(self, player, req, operation, status, payload)
  if status == "replay" then
    return true, handle_replay(self, player, req.data, req.kind, operation, payload, req.route)
  end
  local last = self.last_seq[player.UserId]
  if last and req.seq <= last then return true, false end
  self.last_seq[player.UserId] = req.seq
  local pending, fail_result = recover_pending(self, player, req.data, payload.action)
  if pending then return true, fail_result end
  return false
end

function FerryBehavior.handle(self, player, payload)
  local env = self.ferry_env
  local req, data_err = request_context(self, player, payload)
  if not req then return false, data_err end
  if not save_usable(env, env.save, req.data, player) then
    return replay_save_unavailable(self, player, payload)
  end
  local operation, status = env.save:resolve_request(player, req.data, req.kind, payload.requestId or req.seq)
  if not operation then return self:fail(player, payload.action, status) end
  local handled, result = intercept_request(self, player, req, operation, status, payload)
  if handled then return result end
  return self[req.method](self, player, req.data, req.route, operation)
end

--- 按区挂载每条航线的状态与 Effect；清理时归还航线状态并标记句柄停用。
local function mount_route_effects(handle, world)
  local env = handle.ferry_env
  for index, route in ipairs(GameCfg.Ferry.Routes) do
    local zone = world.zones[route.FromZoneId]
    if zone and zone.ferry_routes then
      zone.ferry_routes:call(route.Id, LambdaEpoch.new("FerryRoute:" .. route.Id, function(scope)
        local state = State.new("FerryRoute." .. route.Id, { phase = "idle", route_id = route.Id })
        local sailing = State.new("FerryRoute.sailing." .. route.Id, false)
        env.route_states[route.Id] = state
        env.route_sailing[route.Id] = sailing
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
          env.route_states[route.Id] = nil
          env.route_sailing[route.Id] = nil
          if index == 1 then
            handle.disposed = true
            handle.last_seq = {}
            env.recovery_watch_users = {}
          end
          local flight = handle.flights[route.Id]
          if flight then handle.flights[route.Id] = nil end
          handle.board_pending[route.Id] = nil
        end)
      end))
    end
  end
end

--- 组装摆渡句柄：状态字段留在句柄上，依赖装进 handle.ferry_env，方法由 FerryBehavior 提供。
--- 对外方法名、参数顺序与返回值沿用拆分前的 handle 方法，调用方照旧用 :method(...)。
function FerryRoute.mount(world, opts)
  opts = type(opts) == "table" and opts or {}
  local handle = {
    last_seq = {},
    recoveries = {},
    return_pending = {},
    flights = {},
    board_pending = {},
    disposed = false,
  }
  handle.ferry_env = {
    world = world,
    opts = opts,
    remote = opts.remote,
    player_data = opts.player_data,
    save = opts.save,
    interact = opts.interact,
    players_service = opts.players_service,
    lookup_tree = opts.lookup_tree,
    route_states = {},
    route_sailing = {},
    left_players = setmetatable({}, { __mode = "v" }),
    recovery_watch_users = {},
    recovery_watch_active = State.new("FerryRoute.recovery_watch", false),
  }
  for name, method in pairs(FerryBehavior) do
    handle[name] = method
  end
  mount_route_effects(handle, world)
  world.ferry = handle
  return handle
end

return FerryRoute
