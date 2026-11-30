local GameCfg = require("common.game_cfg")
local ServerRuntime = require("server.server_runtime")

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function()
        for i, h in ipairs(handlers) do
          if h == fn then table.remove(handlers, i) return end
        end
      end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

local function make_player(id, x, z)
  local controller = {
    Health = GameCfg.Vitals.MaxHealth, MaxHealth = GameCfg.Vitals.MaxHealth, WalkSpeed = 16,
    HealthChanged = signal(), Died = signal(), OnReborn = signal(),
  }
  function controller:TakeDamage(amount)
    self.Health = math.max(0, self.Health - amount)
    self.HealthChanged:Fire(self.Health)
    if self.Health <= 0 then self.Died:Fire() end
  end
  function controller:Reborn() self.Health = self.MaxHealth self.OnReborn:Fire() end
  local player = {
    UserId = id, Name = "玩家" .. tostring(id), attrs = {}, CharacterAdded = signal(),
    Character = { Controller = controller, Position = { x = x or 100, y = 0, z = z or 0 }, Size = { y = 2 } },
  }
  function player:SetAttribute(key, value) self.attrs[key] = value end
  function player:GetAttribute(key) return self.attrs[key] end
  return player
end

local function make_data(player, saved_party)
  return {
    Player = player, inited = true, load_state = "ready",
    data = { FishCoin = 0, Zone = "shrimpPond", containers = {} },
    extra = {
      growth = { potions = {}, upgrades = {} },
      survival = { health = GameCfg.Vitals.MaxHealth, hunger = GameCfg.Vitals.MaxHunger },
      party = saved_party,
    },
  }
end

local function make_save()
  local seq = 0
  return {
    resolve_request = function(_, player, _, kind, request_id)
      if type(request_id) ~= "number" then return nil end
      seq = seq + 1
      return { id = tostring(player.UserId) .. ":" .. seq, sequence = seq, kind = kind,
        request_key = kind .. ":" .. tostring(request_id) }, "new"
    end,
    execute = function(_, _, _, _, transform, done)
      local ok, result, reason = pcall(transform)
      if not ok or type(result) ~= "table" then done(false, ok and reason or tostring(result))
      else done(true, result) end
      return true
    end,
  }
end

local function boot(ids, options)
  options = options or {}
  local ctx = { players = {}, data = {}, events = {}, printed = {} }
  local function event(name)
    ctx.events[name] = ctx.events[name] or {
      clients = {}, OnServerEvent = signal(),
      FireClient = function(self, player, payload)
        self.clients[#self.clients + 1] = { player = player, value = payload }
      end,
      FireAllClients = function(self, payload)
        self.clients[#self.clients + 1] = { player = "all", value = payload }
      end,
    }
    return ctx.events[name]
  end
  local re = { get_re = function(_, name) return event(name) end, check_recd = function() return false end }
  ctx.re = re
  for _, id in ipairs(ids or { 1, 2 }) do
    local player = make_player(id, 100 + id, 0)
    ctx.players[id] = player
    ctx.data[id] = make_data(player, options.saved and options.saved[id] or nil)
  end
  ctx.runtime = ServerRuntime.new({
    initial_now = 100, remote = re,
    player_data = { get_data_inst = function(_, player)
      if ctx.fail_read == player.UserId then error(ctx.fail_reason or "party-save-unavailable") end
      return ctx.data[player.UserId]
    end },
    save = make_save(), bait_spots = { Enabled = false },
    session_epoch = options.session_epoch or "session-crap203",
    logger = { error = function(_, message) ctx.printed[#ctx.printed + 1] = message end },
    bind_party_action = function(dispatch)
      event("PartyAction").OnServerEvent:Connect(function(player, payload) dispatch(player, payload) end)
    end,
    bind_party_state_request = function(dispatch)
      event("PartyStateRequest").OnServerEvent:Connect(function(player) dispatch(player) end)
    end,
    bind_interact_action = function(dispatch)
      event("InteractAction").OnServerEvent:Connect(function(player, payload) dispatch(player, payload) end)
    end,
  })
  ctx.runtime:start()
  ctx.runtime:mark_started()
  function ctx:join(id)
    local player = self.players[id]
    self.runtime:on_player_added(player)
    return self.runtime:on_save_ready(player, self.data[id])
  end
  function ctx:join_all() for _, id in ipairs(ids or { 1, 2 }) do self:join(id) end end
  function ctx:action(id, action, fields)
    local payload = { action = action }
    for key, value in pairs(fields or {}) do payload[key] = value end
    self.events.PartyAction.OnServerEvent:Fire(self.players[id], payload)
  end
  function ctx:make_party(a, b)
    self:action(a, "Invite", { targetUserId = b })
    self:action(b, "Accept", { fromUserId = a })
  end
  function ctx:squad() return self.runtime.world and self.runtime.world.squad end
  function ctx:state(id)
    local found
    for _, row in ipairs(self.events.PartyState and self.events.PartyState.clients or {}) do
      if row.player == self.players[id] then found = row.value end
    end
    return found
  end
  function ctx:result(id)
    local found
    for _, row in ipairs(self.events.PartyResult and self.events.PartyResult.clients or {}) do
      if row.player == self.players[id] then found = row.value end
    end
    return found
  end
  function ctx:party_id(id)
    local state = self:state(id)
    return state and state.state == "party" and state.partyId or nil
  end
  function ctx:close() if self.runtime then self.runtime:shutdown() end self.runtime = nil end
  ctx:join_all()
  return ctx
end

describe("小队句柄：成员列表、离场清理与入队失败回滚（CRAP 2-03）", function()
  local ctx
  after_each(function() if ctx then ctx:close() ctx = nil end end)

  it("成员列表只返回在线成员，无队时返回空表", function()
    ctx = boot({ 1, 2 })
    local squad = ctx:squad()
    assert.equals(0, #squad:members(ctx.players[1]))
    ctx:make_party(1, 2)
    local list = squad:members(ctx.players[1])
    assert.equals(2, #list)
    assert.equals(1, list[1].UserId)
    assert.equals(2, list[2].UserId)
    squad.online[2] = nil
    local offline = squad:members(ctx.players[1])
    assert.equals(1, #offline)
    assert.equals(1, offline[1].UserId)
  end)

  it("离场清理清掉入向与出向邀请，无效玩家直接忽略", function()
    ctx = boot({ 1, 2, 3 })
    local squad = ctx:squad()
    squad:on_player_removing(nil)
    ctx:action(1, "Invite", { targetUserId = 2 })
    ctx:action(1, "Invite", { targetUserId = 3 })
    assert.is_not_nil(squad.invites[2])
    assert.is_not_nil(squad.invites[3])
    ctx.runtime:on_player_removing(ctx.players[1])
    assert.is_nil(squad.invites[2])
    assert.is_nil(squad.invites[3])
    assert.is_nil(squad.online[1])
    assert.is_nil(ctx:state(2).invite)
    assert.is_nil(ctx:state(3).invite)
  end)

  it("离队时清掉自己身上的入向邀请", function()
    ctx = boot({ 1, 2 })
    local squad = ctx:squad()
    ctx:action(1, "Invite", { targetUserId = 2 })
    assert.is_not_nil(squad.invites[2])
    ctx.runtime:on_player_removing(ctx.players[2])
    assert.is_nil(squad.invites[2])
    assert.is_nil(squad.online[2])
  end)

  it("无邀请与已在队时接受都不建立小队", function()
    ctx = boot({ 1, 2, 3 })
    ctx:action(2, "Accept", { fromUserId = 1 })
    assert.is_false(ctx:result(2).ok)
    assert.equals("no-invite", ctx:result(2).reason)
    ctx:make_party(1, 2)
    assert.is_not_nil(ctx:party_id(2))
    ctx:squad().invites[2] = { from_user_id = 3, expires_at = 1000 }
    ctx:action(2, "Accept", { fromUserId = 3 })
    assert.is_false(ctx:result(2).ok)
    assert.equals("already-in-party", ctx:result(2).reason)
    assert.equals(ctx:party_id(1), ctx:party_id(2))
  end)

  it("满员与邀请人离线都拒绝接受并清掉邀请", function()
    ctx = boot({ 1, 2, 3, 4 })
    ctx:make_party(1, 2)
    ctx:make_party(1, 3)
    assert.equals(3, #ctx:state(1).members)
    local squad = ctx:squad()
    squad.invites[4] = { from_user_id = 1, expires_at = 1000 }
    ctx:action(4, "Accept", { fromUserId = 1 })
    assert.is_false(ctx:result(4).ok)
    assert.equals("full", ctx:result(4).reason)
    assert.equals("none", ctx:state(4).state)
    squad.invites[4] = { from_user_id = 3, expires_at = 1000 }
    squad.online[3] = nil
    ctx:action(4, "Accept", { fromUserId = 3 })
    assert.is_false(ctx:result(4).ok)
    assert.equals("offline", ctx:result(4).reason)
    assert.is_nil(squad.invites[4])
  end)

  it("存档不可用时入队与退队都整体回滚", function()
    ctx = boot({ 1, 2, 3 })
    ctx:make_party(1, 2)
    local id = ctx:party_id(1)
    ctx.fail_read = 3
    ctx:action(1, "Invite", { targetUserId = 3 })
    ctx:action(3, "Accept", { fromUserId = 1 })
    assert.is_false(ctx:result(3).ok)
    assert.equals("none", ctx:state(3).state)
    assert.equals(id, ctx:party_id(1))
    assert.equals(2, #ctx:state(1).members)
    ctx.fail_read = 2
    ctx:action(2, "Leave")
    assert.is_false(ctx:result(2).ok)
    assert.equals(id, ctx:party_id(2))
    assert.equals(2, #ctx:state(1).members)
  end)

  it("最后一人退队触发解散，解散写档失败则留在队内", function()
    ctx = boot({ 1, 2 })
    ctx:make_party(1, 2)
    local id = ctx:party_id(1)
    ctx.fail_read = 1
    ctx:action(2, "Leave")
    assert.equals(id, ctx:party_id(2))
    assert.is_false(ctx:result(2).ok)
    ctx.fail_read = nil
    ctx:action(2, "Leave")
    assert.is_true(ctx:result(2).ok)
    assert.is_nil(ctx:party_id(1))
    assert.is_nil(ctx:party_id(2))
    assert.equals("none", ctx:state(1).state)
  end)
end)
