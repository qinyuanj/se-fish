-- 试玩服务端只读探针：枚举当前在线真实 Player、坐标、存活/饥饿、存档排空态、手持与库存摘要及小队归属。
-- 用法（试玩就绪后执行）：
--   '$CLI' exec --platform server --file D:/dev/github/se-fish/.agents/skills/verify-se-fish/scripts/probe_online_players.lua --json
-- 取证（等待出现配对的 SUMMARY ... END 行）：
--   '$CLI' log grep 'VERIFY_PLAYERS' --play-session <session> --max-matches 100
-- 严格只读：不修改任何玩家、鱼、库存或世界状态；不使用 SE 沙箱禁用的 io/os/package/loadfile/dofile；全文不含双引号字符。

local function safe(fn, ...)
  local ok, val = pcall(fn, ...)
  if ok then return val end
  return nil
end

local function encode(value)
  local text = tostring(value)
  return (text:gsub('[%s=%%\034%c]', function(ch)
    return string.format('%%%02X', string.byte(ch))
  end))
end

local function render(tag, kind, fields)
  local parts = { tag, kind }
  for _, pair in ipairs(fields) do
    local v = pair[2]
    if v == nil then v = 'nil' end
    parts[#parts + 1] = pair[1] .. '=' .. encode(v)
  end
  print(table.concat(parts, ' '))
end

local function count_used_slots(items, cap)
  if type(items) ~= 'table' or type(cap) ~= 'number' then return nil end
  local used = 0
  for i = 1, cap do
    local entry = items[i]
    if type(entry) == 'table' and (tonumber(entry.count) or 0) > 0 then
      used = used + 1
    end
  end
  return used
end

local Players = safe(function() return game:GetService('Players') end)
local WorldService = safe(function() return game:GetService('World') end)

local ServerRuntime = safe(require, 'server.runtime.server_runtime')
local PlayerDataHost = safe(require, 'server.host.player_data_host')
local SaveHost = (type(PlayerDataHost) == 'table' and rawget(PlayerDataHost, 'Save'))
  or safe(require, 'server.host.save_host')
local GameCfg = safe(require, 'common.rules.game_cfg')

local nonce = safe(function() return VERIFY_PLAYERS_NONCE end)
if nonce == nil then
  local now = WorldService and safe(function() return WorldService:GetServerTime() end)
  nonce = string.format('%.3f', tonumber(now) or 0)
end
local tag = 'VERIFY_PLAYERS_' .. tostring(nonce)

local list = (Players and safe(function() return Players:GetPlayers() end)) or {}
local count = #list
local mode = count == 0 and 'empty' or (count == 1 and 'solo' or 'multiplayer')

local rt = type(ServerRuntime) == 'table' and type(ServerRuntime.current) == 'function'
  and safe(ServerRuntime.current) or nil
local world = rt and type(rt.get_world) == 'function' and safe(rt.get_world, rt) or nil
local squad = world and safe(function() return world.squad end) or nil

local qa_slot = (type(SaveHost) == 'table' and rawget(SaveHost, 'QaSlot'))
  or (type(GameCfg) == 'table' and type(GameCfg.Save) == 'table' and GameCfg.Save.QaSlot)
  or ''
local slot_pinned = type(SaveHost) == 'table' and rawget(SaveHost, 'slot_pinned') == true or false

render(tag, 'SUMMARY', {
  { 'count', count },
  { 'mode', mode },
  { 'runtime', rt ~= nil },
  { 'qa_slot', qa_slot == '' and 'prod' or qa_slot },
  { 'slot_pinned', slot_pinned },
})

local container_ids = type(GameCfg) == 'table' and type(GameCfg.Items) == 'table' and GameCfg.Items.ContainerId or nil
local defs = type(GameCfg) == 'table' and type(GameCfg.Items) == 'table' and GameCfg.Items.Definitions or nil

for idx, player in ipairs(list) do
  local uid_raw = safe(function() return player.UserId end)
  local uid = tostring(uid_raw)
  local name = safe(function() return player.Name end) or ''
  local ch = safe(function() return player.Character end)
  local pos = ch and (safe(function() return ch.Position end) or safe(function() return ch:GetPosition() end)) or nil
  local pos_str = pos and string.format('%.2f,%.2f,%.2f', pos.x or 0, pos.y or 0, pos.z or 0) or 'nil'

  local attr_save = safe(function() return player:GetAttribute('SaveState') end)
  local sessions = type(SaveHost) == 'table' and rawget(SaveHost, 'sessions') or nil
  local session = type(sessions) == 'table' and sessions[uid_raw] or nil
  local save_paused = nil
  if type(SaveHost) == 'table' and type(SaveHost.is_paused) == 'function' then
    save_paused = safe(SaveHost.is_paused, SaveHost, uid_raw)
  end
  local save_idle = nil
  if type(SaveHost) == 'table' and type(SaveHost.flying) == 'table' and type(SaveHost.pending) == 'table' then
    save_idle = (SaveHost.flying[uid_raw] == nil and SaveHost.pending[uid_raw] == nil)
  end
  local save_rev = type(session) == 'table' and (session.revision or session.Revision or session.Sequence) or nil

  local data = type(PlayerDataHost) == 'table' and type(PlayerDataHost.get_data_inst) == 'function'
    and safe(PlayerDataHost.get_data_inst, PlayerDataHost, player) or nil
  local inner = type(data) == 'table' and type(data.data) == 'table' and data.data or nil

  local save_state = attr_save
    or (type(data) == 'table' and (data.load_state or 'ready'))
    or (type(session) == 'table' and session.State)
    or 'not_ready'

  local coins = inner and (inner.FishCoin or inner.coin) or '-'
  local zone = inner and (inner.Zone or inner.zone) or '-'
  local worm = inner and type(inner.Bait) == 'table' and (inner.Bait.worm or 0) or '-'
  local weapon = inner and inner.selected_weapon or 'none'

  local has_rod, ibar_used, bag_used = nil, nil, nil
  if type(data) == 'table' and inner and type(inner.containers) == 'table' and container_ids then
    local bar = inner.containers[container_ids.ItemBar]
    local bp = inner.containers[container_ids.Backpack]
    local bar_cap = type(data.ItemBarCapacity) == 'function' and safe(data.ItemBarCapacity, data) or 5
    local bp_cap = type(data.BackpackCapacity) == 'function' and safe(data.BackpackCapacity, data) or 20
    ibar_used = count_used_slots(bar, bar_cap)
    bag_used = count_used_slots(bp, bp_cap)
    has_rod = false
    for _, box in ipairs({ { bar, bar_cap }, { bp, bp_cap } }) do
      local tbl, cap = box[1], box[2]
      if type(tbl) == 'table' then
        for i = 1, cap do
          local e = tbl[i]
          local def = type(e) == 'table' and (tonumber(e.count) or 0) > 0 and defs and defs[e.itemId] or nil
          if type(def) == 'table' and type(def.Level) == 'number' then
            has_rod = true
            break
          end
        end
      end
      if has_rod then break end
    end
  end

  local party_id = 'none'
  local party_of = squad and safe(function() return squad.party_of end)
  if type(party_of) == 'table' and party_of[uid_raw] ~= nil then
    party_id = tostring(party_of[uid_raw])
  end

  local phase = safe(function() return player:GetAttribute('SurvivalPhase') end) or '-'
  local hp = (ch and safe(function() return ch.Health end))
    or safe(function() return player:GetAttribute('Health') end)
    or '-'
  local hunger = safe(function() return player:GetAttribute('Hunger') end) or '-'

  render(tag, 'PLAYER', {
    { 'idx', idx },
    { 'uid', uid },
    { 'name', name },
    { 'pos', pos_str },
    { 'save', save_state },
    { 'save_paused', save_paused },
    { 'save_idle', save_idle },
    { 'save_rev', save_rev },
    { 'coins', coins },
    { 'zone', zone },
    { 'worm', worm },
    { 'rod', has_rod },
    { 'weapon', weapon },
    { 'ibar', ibar_used },
    { 'bag', bag_used },
    { 'hp', hp },
    { 'hunger', hunger },
    { 'phase', phase },
    { 'party', party_id },
  })
end

render(tag, 'END', { { 'count', count } })
