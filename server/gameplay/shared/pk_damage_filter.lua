local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")

local PkDamageFilter = {}

local function user_id_of(player)
  local ok, uid = EngineRead.read_user_id(player, "PkDamageFilter.user_id_of")
  if not ok then return nil end
  return uid
end

local function position_of(player)
  local ok, pos, reason = EngineRead.read_player_position(player, "PkDamageFilter.position_of")
  if not ok or pos == nil then
    return nil, reason or "missing"
  end
  return { x = pos.x, z = pos.z }, nil
end

local function inside(position, zone)
  local boundary = zone and zone.Boundary
  if not boundary or not position then return false end
  return position.x > boundary.MinX and position.x < boundary.MaxX
    and position.z > boundary.MinZ and position.z < boundary.MaxZ
end

-- 自身、无攻击者、目标缺失的伤害一律照常结算。
local function missing_pair(source, target)
  return not source or not target or source == target
end

-- 同队玩家之间不结算伤害；same_party 读失败按不同队处理。
local function same_party_blocked(party, source, target)
  if not party or type(party.same_party) ~= "function" then return false end
  local ok, same = pcall(party.same_party, party, source, target)
  if not ok then
    print("[PkDamageFilter] same_party 调用失败", tostring(same))
    return false
  end
  return same == true
end

-- 鱼塘区域：优先只读快照里的几何，其次配置里的场景区域（兼容旧测试夹具）。
local function pond_zone(config, snapshot)
  if type(snapshot) ~= "table" then return config.Scene end
  local zones = snapshot.Zones or snapshot
  return zones[config.Id] or config.Scene
end

-- 区域表里找鱼塘配置；没有就返回 nil。
local function pond_config(zones)
  for _, config in ipairs(zones) do
    if config.Id == "fishPond" then return config end
  end
  return nil
end

-- 读双方位置；任一读不到就返回 nil 并打日志。
local function pond_positions(source, target, source_uid, target_uid)
  local source_pos, source_err = position_of(source)
  if not source_pos then
    print("[PkDamageFilter] 攻击者位置读取失败，保守拦截玩家间伤害",
      tostring(source_uid), tostring(target_uid), tostring(source_err))
    return nil
  end
  local target_pos, target_err = position_of(target)
  if not target_pos then
    print("[PkDamageFilter] 目标位置读取失败，保守拦截玩家间伤害",
      tostring(source_uid), tostring(target_uid), tostring(target_err))
    return nil
  end
  return { source = source_pos, target = target_pos }
end

-- 鱼塘内的玩家间伤害拦下：区域未解析时按鱼塘外处理。
local function pond_blocked(source, target, source_uid, target_uid, zone)
  if not (zone and zone.Boundary) then
    print("[PkDamageFilter] 鱼塘区域未解析，非同队玩家伤害按鱼塘外处理",
      tostring(source_uid), tostring(target_uid))
    return false
  end
  local pos = pond_positions(source, target, source_uid, target_uid)
  if not pos then return true end
  return inside(pos.source, zone) and inside(pos.target, zone)
end

-- 判决用的队伍来源：context.Party 优先，其次构造期 opts.party。
local function context_party(context, opts)
  return (context and context.Party) or opts.party
end

-- 判决用的鱼塘几何快照表：context.zone_snapshot / context.ZoneMarkers 优先，其次构造期 opts；
-- 两者都没有时返回 nil（pond_zone 会回落到 config.Scene）。
local function context_zones(context, opts)
  local source = (context and (context.zone_snapshot or context.ZoneMarkers)) or opts.zone_snapshot or opts.zone_markers
  if type(source) ~= "table" then return nil end
  return source.Zones or source
end

-- 鱼塘配置：构造期 opts.zones 优先，其次全局配置，最后空表；没有鱼塘配置时返回 nil。
local function pond_config_of(opts)
  return pond_config(opts.zones or GameCfg.Zones or {})
end

-- 双方 UserId；目标读不到时返回 nil，表示这一击不做鱼塘判定。
local function pair_ids(source, target)
  local target_uid = user_id_of(target)
  if target_uid == nil then return nil end
  return user_id_of(source), target_uid
end

-- 同队互伤判决：true 表示这一击必须拦下。
local function same_party_verdict(source, target, context, opts)
  return same_party_blocked(context_party(context, opts), source, target)
end

-- 鱼塘判决：true 表示这一击照常结算（无鱼塘配置、塘外或区域未解析）。
local function pond_verdict(source, target, source_uid, target_uid, context, opts)
  local config = pond_config_of(opts)
  if not config then return true end
  local zone = pond_zone(config, context_zones(context, opts))
  return not pond_blocked(source, target, source_uid, target_uid, zone)
end

-- 一次伤害是否结算：false 表示拦下。
local function verdict(hit, target, context, opts)
  local source = hit and hit.sourcePlayer
  if missing_pair(source, target) then return true end
  if same_party_verdict(source, target, context, opts) then return false end
  local source_uid, target_uid = pair_ids(source, target)
  if target_uid == nil then return true end
  return pond_verdict(source, target, source_uid, target_uid, context, opts)
end

function PkDamageFilter.make(opts)
  opts = type(opts) == "table" and opts or {}
  return function(hit, target, context) return verdict(hit, target, context, opts) end
end

return PkDamageFilter
