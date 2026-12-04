local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local RemoteSend = require("server.host.remote_send")
local State = require("common.packages.spoke.api").State

local SquadDock = {}
local SquadDockBehavior = {}

local function is_valid_player(player) return EngineRead.is_object(player) and player.UserId ~= nil end
local function party_effect_key(id) return "Squad:" .. tostring(id) end
local function member_effect_key(id) return "Member:" .. tostring(id) end

local function now(self)
  local value = self.world.clock.now()
  return Number.is_finite_number(value) and value or 0
end

local function log_failure(self, operation, player, err)
  local msg = "[SquadDock] " .. tostring(operation) .. " 失败 (uid=" .. tostring(player and player.UserId) .. "): " .. tostring(err)
  local logger = self.squad_env.logger
  if logger and type(logger.error) == "function" then pcall(logger.error, logger, msg) else print(msg) end -- logger 异常不得中断小队业务
end

local function fire(self, player, channel, payload)
  if not player then return end
  local ok, _, reason = RemoteSend.fire_client(self.squad_env.remote, channel, player, payload, "SquadDock." .. tostring(channel))
  if not ok then log_failure(self, "下发 " .. channel, player, reason) end
end

local function bump_revision(party)
  if not party.disbanded then party.revision:set(party.revision:now() + 1) end
end

local function reply_leave(self, player, reason, ok, why)
  if reason ~= "offline" then self:reply(player, "Leave", ok == true, why) end
end

function SquadDockBehavior.party_id_of(self, player)
  local id = player and self.party_of[player.UserId]
  return (id and self.parties[id]) and id or nil
end

function SquadDockBehavior.members(self, player)
  local party, out = self.parties[self:party_id_of(player) or 0], {}
  if not party then return out end
  for _, user_id in ipairs(party.Members) do
    local member = self.online[user_id]
    if member then out[#out + 1] = member end
  end
  return out
end

function SquadDockBehavior.count(self, player)
  local party = self.parties[self:party_id_of(player) or 0]
  return party and #party.Members or 0
end

function SquadDockBehavior.same_party(self, a, b)
  local id = a and self:party_id_of(a)
  return id ~= nil and b ~= nil and self:party_id_of(b) == id
end

function SquadDockBehavior.data_of(self, player)
  local player_data = self.squad_env.player_data
  if not player_data or not player or type(player_data.get_data_inst) ~= "function" then return nil end
  local ok, data = pcall(player_data.get_data_inst, player_data, player)
  if not ok then log_failure(self, "读取玩家存档 GetDataInst", player, data); return nil end
  return data
end

function SquadDockBehavior.session_epoch(self)
  if not self.epoch then
    local session_epoch = self.squad_env.session_epoch
    if type(session_epoch) == "function" then
      local ok, value = pcall(session_epoch)
      if ok and value ~= nil then
        self.epoch = tostring(value)
      elseif not ok then
        log_failure(self, "读取 session_epoch", nil, value)
      end
    elseif session_epoch ~= nil then
      self.epoch = tostring(session_epoch)
    end
    self.epoch = self.epoch or (tostring(now(self)) .. ":" .. tostring({}))
  end
  return self.epoch
end

function SquadDockBehavior.save_party_id(self, player, id)
  local data = self:data_of(player)
  if not data or type(data.extra) ~= "table" then
    log_failure(self, "写入小队归属 SavePartyId", player, "玩家存档或 Extra 不可用")
    return false, "save-failed"
  end
  if type(data.extra.party) ~= "table" then data.extra.party = { id = 0 } end
  local party_id = id or 0
  data.extra.party.id = party_id
  data.extra.party.epoch = party_id > 0 and self:session_epoch() or nil
  return true
end

function SquadDockBehavior.saved_party(self, player)
  local data = self:data_of(player)
  local party = data and data.extra and data.extra.party
  local id = party and party.id
  if type(id) ~= "number" or id ~= math.floor(id) or id <= 0 then return nil end
  return id, type(party.epoch) == "string" and party.epoch or nil
end

function SquadDockBehavior.push(self, player, notice)
  if not player or player.UserId == nil then return end
  local uid = player.UserId
  self.state_seq[uid] = (self.state_seq[uid] or 0) + 1
  local snap = self:snapshot_of(player, notice)
  snap.seq = self.state_seq[uid]
  fire(self, player, Protocol.S2C.PartyState, snap)
end

function SquadDockBehavior.push_party(self, party, notice)
  if not party or party.disbanded then return end
  local members = {}
  for i, user_id in ipairs(party.Members or {}) do members[i] = user_id end
  for _, user_id in ipairs(members) do
    local player = self.online[user_id]
    if player then self:push(player, notice) end
  end
end

function SquadDockBehavior.reply(self, player, action, ok, reason)
  fire(self, player, Protocol.S2C.PartyResult, { action = action, ok = ok == true, reason = reason })
end

function SquadDockBehavior.mount_member(self, party, user_id)
  if not party.member_dock or party.disbanded then return end
  local key = member_effect_key(user_id)
  party.member_dock:drop(key)
  party.member_dock:effect(key, function(s)
    s:effect("ObservePlayerTree", function(es)
      local row = { phase = "alive" }
      local ok, err = pcall(function()
        local player, lookup = self.online[user_id], self.squad_env.lookup_tree
        local tree = (player and type(lookup) == "function") and lookup(player) or nil
        if not tree or tree:is_disposed() then return end
        row.health = es:d(tree.states.health)
        row.max_health = tree.memos.max_health and es:d(tree.memos.max_health) or GameCfg.Vitals.MaxHealth
        row.phase = es:d(tree.states.life_phase)
      end)
      if not ok then
        log_failure(self, "跨树读取小队成员生命", self.online[user_id], err)
        row = { phase = "alive" }
      end
      party.rows[user_id] = row
      bump_revision(party)
    end)
    s:on_cleanup(function()
      party.rows[user_id] = nil
      bump_revision(party)
    end)
  end)
end

function SquadDockBehavior.mount_party(self, party)
  self.world.squads:effect(party_effect_key(party.Id), function(s)
    party.member_dock = s:dock("SquadMembers")
    s:reaction("MergedPartyState", function() self:push_party(party) end, { party.revision })
    for _, user_id in ipairs(party.Members) do self:mount_member(party, user_id) end
    s:on_cleanup(function() party.member_dock = nil; party.rows = {} end)
  end)
end

function SquadDockBehavior.new_party(self)
  self.next_id = self.next_id + 1
  local party = { Id = self.next_id, Members = {}, rows = {}, revision = State.new("SquadDock.revision", 0) }
  self.parties[party.Id] = party
  self:mount_party(party)
  return party
end

function SquadDockBehavior.add_member(self, party, player)
  if self.party_of[player.UserId] then return false, "already-in-party" end
  local ok, reason = self:save_party_id(player, party.Id)
  if not ok then return false, reason or "save-failed" end
  party.Members[#party.Members + 1] = player.UserId
  self.party_of[player.UserId] = party.Id
  self:mount_member(party, player.UserId)
  return true
end

function SquadDockBehavior.remove_member(self, party, player)
  local removed_index
  for index, user_id in ipairs(party.Members) do
    if user_id == player.UserId then table.remove(party.Members, index); removed_index = index; break end
  end
  self.party_of[player.UserId] = nil
  if party.member_dock then party.member_dock:drop(member_effect_key(player.UserId)) end
  party.rows[player.UserId] = nil
  return removed_index
end

function SquadDockBehavior.restore_member(self, party, player, index)
  table.insert(party.Members, math.min(index or (#party.Members + 1), #party.Members + 1), player.UserId)
  self.party_of[player.UserId] = party.Id
  self:mount_member(party, player.UserId)
end

function SquadDockBehavior.snapshot_of(self, player, notice)
  local snapshot = { state = "none", members = {} }
  local party_id = self:party_id_of(player)
  local party = party_id and self.parties[party_id]
  local invite = self.invites[player.UserId]
  if invite then
    local from = self.online[invite.from_user_id]
    snapshot.invite = {
      fromUserId = invite.from_user_id, fromName = from and from.Name or nil,
      expiresInSec = math.max(0, math.ceil(invite.expires_at - now(self))), expiresAt = invite.expires_at,
    }
  end
  if party then
    local viewer_id, rows = player.UserId, {}
    local function add_row(uid)
      local member = self.online[uid]
      if not member then return end
      local h = party.rows[uid] or {}
      rows[#rows + 1] = {
        userId = uid, name = member.Name or tostring(uid),
        health = h.health, max_health = h.max_health, phase = h.phase or "alive", self = uid == viewer_id,
      }
    end
    add_row(viewer_id)
    for _, uid in ipairs(party.Members) do
      if uid ~= viewer_id then add_row(uid) end
    end
    snapshot.state, snapshot.partyId, snapshot.members = "party", party.Id, rows
  end
  if notice then snapshot.notice = notice end
  return snapshot
end

function SquadDockBehavior.invite(self, player, target_user_id)
  if type(target_user_id) ~= "number" then self:reply(player, "Invite", false, "invalid"); return end
  if self:party_id_of(player) and self:count(player) >= GameCfg.Party.MaxMembers then
    self:reply(player, "Invite", false, "full"); return
  end
  local target = self.online[target_user_id]
  if not target then self:reply(player, "Invite", false, "offline"); return end
  if self:party_id_of(target) then self:reply(player, "Invite", false, "target-in-party"); return end
  local ap, bp = player.Character and player.Character.Position, target.Character and target.Character.Position
  local distance
  if EngineRead.is_object(ap) and EngineRead.is_object(bp) then
    local dx, dz = (ap.x or 0) - (bp.x or 0), (ap.z or 0) - (bp.z or 0)
    distance = math.sqrt(dx * dx + dz * dz)
  end
  if not distance or distance > GameCfg.Party.InviteRange then self:reply(player, "Invite", false, "too-far"); return end
  self.invites[target_user_id] = { from_user_id = player.UserId, expires_at = now(self) + GameCfg.Party.InviteTimeoutSec }
  self:reply(player, "Invite", true)
  self:push(target)
end

function SquadDockBehavior.accept(self, player, from_user_id)
  local invite = self.invites[player.UserId]
  if not invite then self:reply(player, "Accept", false, "no-invite"); return end
  if invite.expires_at <= now(self) then
    self.invites[player.UserId] = nil
    self:reply(player, "Accept", false, "expired"); self:push(player); return
  end
  if type(from_user_id) == "number" and invite.from_user_id ~= from_user_id then
    self:reply(player, "Accept", false, "no-invite"); return
  end
  local from = self.online[invite.from_user_id]
  if not from then
    self.invites[player.UserId] = nil
    self:reply(player, "Accept", false, "offline"); self:push(player); return
  end
  if self:party_id_of(player) then self:reply(player, "Accept", false, "already-in-party"); return end
  local party = self.parties[self:party_id_of(from) or 0]
  if party and #party.Members >= GameCfg.Party.MaxMembers then self:reply(player, "Accept", false, "full"); return end
  local created = false
  if not party then party, created = self:new_party(), true end
  local ok, reason = true, nil
  if created then ok, reason = self:add_member(party, from) end
  if ok then ok, reason = self:add_member(party, player) end
  if not ok then
    if created and self:party_id_of(from) then self:remove_member(party, from); self:save_party_id(from, 0) end
    self:reply(player, "Accept", false, reason or "save-failed")
    if not self:party_id_of(from) and #party.Members == 0 then
      party.disbanded = true; self.parties[party.Id] = nil; self.world.squads:drop(party_effect_key(party.Id))
    end
    self:push(player); self:push(from)
    return
  end
  self.invites[player.UserId] = nil
  self:reply(player, "Accept", true)
  self:push_party(party, "joined")
end

function SquadDockBehavior.decline(self, player)
  if not self.invites[player.UserId] then self:reply(player, "Decline", false, "no-invite"); return end
  self.invites[player.UserId] = nil
  self:reply(player, "Decline", true)
  self:push(player)
end

function SquadDockBehavior.disband(self, party, notice, skip_user_id)
  local previous = {}
  for _, user_id in ipairs(party.Members) do
    local member = self.online[user_id]
    if member then
      local ok, reason = self:save_party_id(member, 0)
      if not ok then
        for uid, saved in pairs(previous) do
          local rollback = self.online[uid]
          if rollback then self:save_party_id(rollback, saved) end
        end
        return false, reason or "save-failed"
      end
      previous[user_id] = party.Id
    end
  end
  party.disbanded = true
  self.parties[party.Id] = nil
  for _, user_id in ipairs(party.Members) do
    if user_id ~= skip_user_id then self.party_of[user_id] = nil end
    local member = self.online[user_id]
    if member then self.invites[member.UserId] = nil; self:push(member, notice or "disbanded") end
  end
  self.world.squads:drop(party_effect_key(party.Id))
  return true
end

function SquadDockBehavior.retry_restore(self, skip_user_id)
  local waiting = self.waiting_restore
  self.waiting_restore = {}
  for _, user_id in ipairs(waiting) do
    if user_id ~= skip_user_id then
      local member = self.online[user_id]
      if member and not self:party_id_of(member) then self:restore(member) end
    end
  end
end

function SquadDockBehavior.leave(self, player, reason)
  local party_id = self:party_id_of(player)
  if not party_id then reply_leave(self, player, reason, true); self:push(player); return true end
  local party = self.parties[party_id]
  local index = self:remove_member(party, player)
  if reason ~= "offline" then
    local ok, why = self:save_party_id(player, 0)
    if not ok then
      self:restore_member(party, player, index)
      self:reply(player, "Leave", false, why); self:push_party(party); return false
    end
  end
  if #party.Members < GameCfg.Party.MinMembers then
    local offline = reason == "offline"
    local ok, why = self:disband(party, offline and "disbanded" or "left", offline and player.UserId or nil)
    if not ok then
      if not offline then self:restore_member(party, player, index); self:save_party_id(player, party.Id) end
      self:push_party(party)
      reply_leave(self, player, reason, false, why)
      return false
    end
  else
    self:push_party(party)
    self:retry_restore()
  end
  reply_leave(self, player, reason, true)
  self:push(player, "left")
  self:retry_restore(player.UserId)
  return true
end

function SquadDockBehavior.handle(self, player, payload)
  if not is_valid_player(player) or type(payload) ~= "table" then return false end
  local action = payload.action
  if action == "Invite" then self:invite(player, payload.targetUserId)
  elseif action == "Accept" then self:accept(player, payload.fromUserId)
  elseif action == "Decline" then self:decline(player)
  elseif action == "Leave" then self:leave(player)
  else return false end
  return true
end

function SquadDockBehavior.update(self)
  local expired = {}
  for user_id, invite in pairs(self.invites) do
    if invite.expires_at <= now(self) then
      expired[#expired + 1] = user_id
      self.invites[user_id] = nil
      self:reply(self.online[user_id], "Invite", false, "expired")
    end
  end
  for _, user_id in ipairs(expired) do self:push(self.online[user_id]) end
end

function SquadDockBehavior.restore(self, player)
  local saved_id, saved_epoch = self:saved_party(player)
  if not saved_id then self:push(player); return end
  local party = self.parties[saved_id]
  if saved_epoch ~= self:session_epoch() or not party then
    if self:save_party_id(player, 0) then self:push(player, "disbanded") end
    return
  end
  if #party.Members >= GameCfg.Party.MaxMembers then
    self.waiting_restore[#self.waiting_restore + 1] = player.UserId
    self:push(player, "full")
    return
  end
  if self:add_member(party, player) then
    self:push_party(party); self:push(player, "restored")
  else
    self:push(player, "save-failed")
  end
end

function SquadDockBehavior.on_player_added(self, player)
  if not is_valid_player(player) then return end
  self.online[player.UserId] = player
  self:restore(player)
end

function SquadDockBehavior.on_player_removing(self, player)
  if not is_valid_player(player) then return end
  local user_id = player.UserId
  if self:party_id_of(player) then self:leave(player, "offline") end
  local invite = self.invites[user_id]
  if invite then
    self.invites[user_id] = nil
    local from = self.online[invite.from_user_id]
    if from then self:push(from) end
  end
  for target_id, pending in pairs(self.invites) do
    if pending.from_user_id == user_id then
      self.invites[target_id] = nil
      local target = self.online[target_id]
      if target then self:push(target) end
    end
  end
  self.online[user_id] = nil
  self.state_seq[user_id] = nil
end

function SquadDock.mount(world, opts)
  local self = {
    world = world, parties = {}, party_of = {}, invites = {}, online = {}, state_seq = {},
    next_id = 0, epoch = nil, waiting_restore = {},
    squad_env = type(opts) == "table" and opts or {},
  }
  for name, method in pairs(SquadDockBehavior) do self[name] = method end
  world.squad = self
  world.squads:effect("SquadRuntime", function(s)
    s:subscribe(world.clock.on_second, function() self:update() end)
  end)
  return self
end

return SquadDock