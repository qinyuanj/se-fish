-- 服务端活鱼快照投影与战斗状态同步：负责活鱼列表排序、行投影、双签名节流下发与伤害/故障处理（L1 server.runtime.fish_snapshot）。

local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local FishTree = require("server.gameplay.fish.fish_tree")
local RemoteSend = require("server.host.remote_send")
local HostWiring = require("server.runtime.host_wiring")

local FishSnapshot = {}

local WEAK_POSE_INTERVAL_SEC = 0.5
local PHASE_BY_STATE = { [FishTree.State.escaping] = "escape", [FishTree.State.wild] = "wild" }
local FLEE_GRADES = { elite = true, boss = true }
local LABEL_BY_PHASE = { combat = "战斗", escape = "逃脱" }

--- 按 id 排序的活鱼列表，保证下发顺序稳定。
---@param env table
---@return table
function FishSnapshot.sorted_fish_list(env)
  local ids = {}
  for id, fish in pairs(env.fish_host.Fish) do
    if type(fish) == "table" then ids[#ids + 1] = id end
  end
  table.sort(ids, function(a, b)
    if type(a) == "number" and type(b) == "number" then return a < b end
    return tostring(a) < tostring(b)
  end)
  local out = {}
  for _, id in ipairs(ids) do
    local fish = env.fish_host.Fish[id]
    if fish ~= nil then out[#out + 1] = fish end
  end
  return out
end

--- 移除已置 fault 的鱼，避免它们留在快照里。
---@param env table
function FishSnapshot.prune_faulted_fish(env)
  local faulted = {}
  for _, fish in pairs(env.fish_host.Fish) do
    if type(fish) == "table" and fish.tree and fish.tree.fault ~= nil then
      faulted[#faulted + 1] = fish
    end
  end
  for _, fish in ipairs(faulted) do
    env.fish_host:remove(fish)
  end
end

local function fish_pos_of(fish, logger)
  local ctx = { context = "ServerRuntime.fish_pos_of", logger = logger }
  local body = fish.carrier and fish.carrier.body
  local pos = nil
  if body ~= nil then
    local ok_pos, body_pos = EngineRead.read_field(body, "Position", ctx)
    if ok_pos then pos = body_pos end
  end
  local source = pos or fish.combat_position or fish.Anchor
  if source == nil then return nil end
  local ok_vec, vec = EngineRead.read_vec3(source, ctx)
  return ok_vec and vec or nil
end

local function fish_yaw_of(fish)
  local facing = fish.facing
  if type(facing) == "table" and Number.is_finite_number(facing.x) and Number.is_finite_number(facing.z)
      and (facing.x ~= 0 or facing.z ~= 0) then
    return math.atan(facing.x, facing.z)
  end
  return Number.is_finite_number(fish.Yaw) and fish.Yaw or 0
end

local function fish_weak_zone(species)
  local combat_cfg = species.Combat and GameCfg.FishCombat and GameCfg.FishCombat[species.Combat]
  if type(combat_cfg) == "table" and type(combat_cfg.Warning) == "table"
      and Number.is_finite_number(combat_cfg.BiteRange) and combat_cfg.BiteRange > 0
      and Number.is_finite_number(combat_cfg.HeadHalfAngleDeg) then
    return {
      range = combat_cfg.BiteRange,
      half_angle_deg = combat_cfg.HeadHalfAngleDeg,
      ground_offset = combat_cfg.Warning.GroundOffset,
    }
  end
  return nil
end

local function quantize_coord(value, scale)
  return Number.is_finite_number(value) and tostring(math.floor(value * scale + 0.5)) or ""
end

local function resolve_boss_phase(fish_id, ratio)
  local boss_cfg = GameCfg.Ability and GameCfg.Ability.BossPhase
  if not (boss_cfg and boss_cfg.Species and boss_cfg.Species[fish_id]) then
    return nil
  end
  local phase = "land"
  local percent = ratio * 100
  for _, entry in ipairs(boss_cfg.Thresholds or {}) do
    if percent <= (entry.Percent or 0) and entry.Phase then
      phase = entry.Phase
    end
  end
  return phase
end

---@param fish table
---@param logger any
---@return table
function FishSnapshot.fish_row(fish, logger)
  local species = GameCfg.Fish[fish.fish_id] or {}
  local state = fish.State
  local lifted = state == FishTree.State.await_lift or state == FishTree.State.held
  local phase = PHASE_BY_STATE[state] or (lifted and "lifted" or "combat")
  local health = fish.carrier and fish.carrier.Health
  if health == nil then health = species.Health end
  local max_health = species.Health or 0
  local ratio = (max_health > 0) and ((health or 0) / max_health) or 0
  local boss_phase = resolve_boss_phase(fish.fish_id, ratio)
  local flee_at = (not lifted and phase ~= "escape" and FLEE_GRADES[species.Grade]
    and Number.is_finite_number(fish.flee_at)) and fish.flee_at or nil
  local flee_sec = (flee_at ~= nil and Number.is_finite_number(species.EscapeSec)
    and species.EscapeSec > 0) and species.EscapeSec or nil
  local sleeping = state == FishTree.State.sleeping
  local stunned = state == "stunned"
  local wake_at = ((sleeping or stunned) and Number.is_finite_number(fish.wake_at))
    and fish.wake_at or nil
  local label = fish.MoveName or (sleeping and "睡眠") or (stunned and "眩晕")
    or LABEL_BY_PHASE[phase] or "举鱼"
  return {
    id = fish.Id,
    fishId = fish.fish_id,
    name = species.Name,
    grade = species.Grade,
    mult = fish.mult,
    zoneId = species.ZoneId,
    phase = phase,
    state = state,
    bossPhase = boss_phase,
    grounded = not lifted,
    health = health,
    max_health = max_health,
    flee_at = flee_at,
    flee_sec = flee_sec,
    wake_at = wake_at,
    position = fish_pos_of(fish, logger),
    yaw = fish_yaw_of(fish),
    weak_zone = fish_weak_zone(species),
    label = label,
    warning = fish.Warning,
    holderId = fish.holder and fish.holder.UserId or nil,
    ownerId = fish.Owner and fish.Owner.UserId or nil,
  }
end

---@param rows table
---@return string, string
function FishSnapshot.fish_signature(rows)
  if #rows == 0 then return "", "" end
  local core_parts, weak_parts = {}, {}
  for i, row in ipairs(rows) do
    core_parts[i] = table.concat({
      tostring(row.id), tostring(row.phase), tostring(row.state), tostring(row.bossPhase),
      tostring(row.grounded), tostring(row.health), tostring(row.max_health),
      tostring(row.flee_at), tostring(row.flee_sec), tostring(row.wake_at),
      tostring(row.label), tostring(row.holderId), tostring(row.ownerId), tostring(row.warning),
    }, "|")
    if row.grounded and type(row.weak_zone) == "table" and type(row.position) == "table" then
      weak_parts[#weak_parts + 1] = table.concat({
        tostring(row.id),
        quantize_coord(row.position.x, 4),
        quantize_coord(row.position.y, 4),
        quantize_coord(row.position.z, 4),
        quantize_coord(row.yaw, 10),
      }, ",")
    end
  end
  return table.concat(core_parts, ";"), table.concat(weak_parts, ";")
end

--- 上报发布失败：有 logger 走 logger.error，否则退回 print（文本与拆分前一致）。
---@param env table
---@param label string
---@param text string
function FishSnapshot.report_error(env, label, text)
  local logger = env.opts.logger
  if logger and type(logger.error) == "function" then
    pcall(logger.error, logger, label .. ": " .. text) -- logger 异常不得中断快照错误上报
  else
    print(label, text)
  end
end

--- 把鱼战斗状态推给客户端；签名未变化时跳过发送。
---@param self table
---@return boolean
function FishSnapshot.publish_fish(self)
  local env = self.runtime_env
  FishSnapshot.prune_faulted_fish(env)
  local list, warnings = {}, {}
  for _, fish in ipairs(FishSnapshot.sorted_fish_list(env)) do
    local row = FishSnapshot.fish_row(fish, env.opts.logger)
    list[#list + 1] = row
    if type(row.warning) == "table" then warnings[#warnings + 1] = row.warning end
  end
  local core_sig, weak_pose_sig = FishSnapshot.fish_signature(list)
  local now = env.clock.now()
  local pose_changed = weak_pose_sig ~= env.last_weak_pose_signature
  local pose_due = pose_changed and (env.last_weak_pose_at == nil or (now - env.last_weak_pose_at) >= WEAK_POSE_INTERVAL_SEC - 1e-9)
  if core_sig == env.last_fish_signature and not pose_due then
    env.fish_dirty = false
    return true
  end
  local ctx = { context = "ServerRuntime._publish_fish", logger = env.opts.logger }
  local remote = env.ports and env.ports.net.remote or env.opts.remote
  env.fish_state_seq = (env.fish_state_seq or 0) + 1
  local ok_send, _, reason_send = RemoteSend.broadcast(remote, Protocol.S2C.FishCombatState, {
    seq = env.fish_state_seq,
    list = list,
    warnings = warnings,
  }, ctx)
  if not ok_send then
    env.fish_dirty = true
    FishSnapshot.report_error(env, "[ServerRuntime] _publish_fish 发送失败", tostring(reason_send or "missing"))
    return false
  end
  env.fish_dirty = false
  env.last_fish_signature = core_sig
  env.last_weak_pose_signature = weak_pose_sig
  env.last_weak_pose_at = (pose_changed or weak_pose_sig ~= "") and now or nil
  return true
end

--- 客户端上报上鱼：落成落水鱼并入鱼宿主。
---@param self table
---@param player any
---@param catch any
---@return boolean, any
function FishSnapshot.receive_landed(self, player, catch)
  local env = self.runtime_env
  if not HostWiring.is_valid_player(player) or type(catch) ~= "table" then return false, "bad" end
  if self:is_leaving(player.UserId) then return false, "leaving" end
  local holder = env.player_trees[player.UserId]
  if holder == nil or holder:is_disposed() then return false, "no-holder" end
  local position = catch.position or catch.Position
    or { x = catch.x, y = catch.y, z = catch.z }
  local fish, err = env.fish_host:spawn_landed(player, {
    fishId = catch.fishId,
    mult = catch.mult,
  }, position)
  if fish == nil then return false, err end
  self:_publish_fish()
  return true, fish.Id
end

---@param self table
---@param player any
---@return boolean
function FishSnapshot.drop_fish(self, player)
  local env = self.runtime_env
  if not HostWiring.is_valid_player(player) then return false end
  local dropped = env.fish_host:drop(player) == true
  self:_publish_fish()
  return dropped
end

---@param self table
---@param user_id any
---@return table
function FishSnapshot.fish_snapshot(self, user_id)
  local env = self.runtime_env
  FishSnapshot.prune_faulted_fish(env)
  local list = {}
  for _, fish in ipairs(FishSnapshot.sorted_fish_list(env)) do
    local row = FishSnapshot.fish_row(fish)
    if user_id == nil or row.holderId == user_id or row.ownerId == user_id then
      list[#list + 1] = row
    end
  end
  return list
end

---@param self table
---@param id any
---@param amount number
---@return boolean, any
function FishSnapshot.damage_fish(self, id, amount)
  local env = self.runtime_env
  local fish = env.fish_host.Fish[id]
  if fish == nil then return false, "not-found" end
  local ok, err = env.fish_host:damage_fish(fish, amount)
  if ok then self:_publish_fish() end
  return ok, err
end

---@param self table
---@param id any
---@param reason any
---@return boolean
function FishSnapshot.fault_fish(self, id, reason)
  local env = self.runtime_env
  local fish = env.fish_host.Fish[id]
  if fish == nil then return false end
  local faulted = env.fish_host:fault(fish, reason)
  if faulted then
    env.fish_host:remove(fish)
  end
  self:_publish_fish()
  return faulted
end

return FishSnapshot
