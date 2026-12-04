-- 钓竿阶段的只读辅助（L2 server.gameplay）：从 fishing_phase.lua 原样搬出的环境读取与落点几何，
-- 行为不变，只依赖 common.game_cfg、common.number、common.math_water_judge；不持有阶段状态、不改任何登记表。
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local MathWaterJudge = require("common.rules.math_water_judge")
local Number = require("common.rules.number")

local FishingPhaseRead = {}

-- 有限数判断：NaN / inf 直接视为无效坐标。
local function finite(value)
  return Number.is_finite_number(value)
end

-- 当前时钟：阶段的延迟、淡出与结算都以它为准。
function FishingPhaseRead.now_of(tree)
  return tree.clock.now()
end

-- 角色宿主对象：状态未就绪时读取会抛错，按「取不到」处理。
function FishingPhaseRead.character_of(tree)
  local char_state = type(tree) == "table" and type(tree.states) == "table" and tree.states.character or nil
  local character = (char_state and type(char_state.now) == "function") and char_state:now() or nil
  if character ~= nil then return character end
  local ok_ch, ch = EngineRead.read_character(type(tree) == "table" and tree.player or nil, "FishingPhaseRead.character_of")
  return ok_ch and ch or nil
end

-- 槽位条目：槽位不是数字就没有选中任何东西。
local function slot_entry(slot, items)
  if type(slot) ~= "number" then return nil end
  return items[slot]
end

-- 条目对应的可用竿定义：数量 ≥1、配置里有这条、等级是数字。
local function rod_definition(entry)
  if not entry or (entry.count or 0) < 1 then return nil end
  local definition = GameCfg.Items.Definitions[entry.itemId]
  if not definition or type(definition.Level) ~= "number" then return nil end
  return definition
end

-- 请求载荷必须指向当前选中槽位与同一条目。
local function payload_matches(payload, slot, itemId)
  if type(payload) ~= "table" then return false end
  return payload.slot == slot and payload.itemId == itemId
end

-- 选中钓竿：槽位、道具数量与请求载荷三者一致才有效，返回槽位、条目与配置定义。
function FishingPhaseRead.selected_rod(tree, payload)
  local slot = tree.states.selected_slot:now()
  local items = tree.states.item_bar:now() or {}
  local entry = slot_entry(slot, items)
  local definition = rod_definition(entry)
  if not definition then return nil end
  if not payload_matches(payload, slot, entry.itemId) then return nil end
  return slot, entry, definition
end

-- 落点所在水域：取第一个命中的水域配置。
local function water_zone(x, z, zone_snapshot)
  local zones = (type(zone_snapshot) == "table" and zone_snapshot.Waters)
    or (GameCfg.Water and GameCfg.Water.Zones) or {}
  for _, candidate in ipairs(zones) do
    if MathWaterJudge.in_zone(candidate, { x = x, y = candidate.SurfaceY, z = z }) then
      return candidate
    end
  end
  return nil
end

-- 角色朝向向量：没有角色、没有旋转或引擎没给朝向函数时，视为没有朝向。
-- 坐标必须是有限数，否则外推会得到 NaN 落点。
local function forward_vector(character)
  local rotation = character and character.Rotation
  if not rotation or type(rotation.GetForward) ~= "function" then return nil end
  local forward = rotation:GetForward()
  if not forward or not finite(forward.x) or not finite(forward.z) then return nil end
  return forward
end

-- 抛竿落点：角色朝向水平单位向量外推施法距离，返回落点与所在水域。
function FishingPhaseRead.cast_landing(character, zone_snapshot)
  local origin = character and character.Position
  if not origin then return nil end
  local forward = forward_vector(character)
  if not forward then return nil end
  local length = math.sqrt(forward.x * forward.x + forward.z * forward.z)
  if length < 0.01 then return nil end
  local x = origin.x + GameCfg.Casting.Distance * forward.x / length
  local z = origin.z + GameCfg.Casting.Distance * forward.z / length
  local zone = water_zone(x, z, zone_snapshot)
  return { x = x, y = zone and zone.SurfaceY or origin.y, z = z }, zone
end

-- 鱼钩位置：空中来源的鱼在落点上方抬高 AirSourceHeight。
function FishingPhaseRead.hook_position(session)
  local landing = session and session.landing
  if not landing then return nil end
  local species = session.fishId and GameCfg.Fish[session.fishId]
  local source = species and species.CatchSource or "water"
  local lift = source == "air" and GameCfg.Casting.AirSourceHeight or 0
  return { x = landing.x, y = landing.y + lift, z = landing.z }
end

-- 持鱼信息快照：非 table 一律视为没有。
function FishingPhaseRead.copy_holding(info)
  if type(info) ~= "table" then return nil end
  return info
end

-- 竿尖偏移配置：缺省回退 (0, 1.0, 0)。
function FishingPhaseRead.line_tip_offset()
  local tip = GameCfg.Casting and GameCfg.Casting.LineTipOffset
  if type(tip) == "table" and finite(tip.x) and finite(tip.y) and finite(tip.z) then
    return tip
  end
  return { x = 0, y = 1.0, z = 0 }
end

-- 钓线起点绑定目标：优先挂在手持鱼竿模型，缺位时回退角色左手武器骨骼。
function FishingPhaseRead.line_attach_target(tree)
  local rod = tree and tree.held_rod_model
  if rod ~= nil then return rod, "" end
  local character = FishingPhaseRead.character_of(tree)
  if character ~= nil then return character, "socket_weapon_l" end
  return nil, nil
end

-- 钓线创建初始起点估算坐标（竿尖兜底）：优先读手持竿位置，其次角色位置，均不可读时回退落点避免拉向世界原点。
function FishingPhaseRead.line_start_pos(tree, landing)
  local tip = FishingPhaseRead.line_tip_offset()
  local target = tree and tree.held_rod_model or FishingPhaseRead.character_of(tree)
  if target ~= nil then
    local ok, pos = pcall(function() return target.Position end) -- 兼容引擎 userdata 与测试桩
    if ok and pos and finite(pos.x) and finite(pos.y) and finite(pos.z) then
      return Vector3.New(pos.x + tip.x, pos.y + tip.y, pos.z + tip.z)
    end
  end
  return Vector3.New(landing.x, landing.y, landing.z)
end

-- 绑定钓线起点到目标单位/骨骼；引擎或测试桩无 StartposAttach 时静默跳过。
function FishingPhaseRead.attach_line_start(player, unit, tree)
  local target, socket = FishingPhaseRead.line_attach_target(tree)
  if not (unit and target) then return false end
  local ok_fn, attach_fn = pcall(function() return unit.StartposAttach end) -- 兼容未实现 StartposAttach 的测试桩
  if not (ok_fn and type(attach_fn) == "function") then return false end
  local tip = FishingPhaseRead.line_tip_offset()
  local ok, err = pcall(attach_fn, unit, target, socket, Vector3.New(tip.x, tip.y, tip.z))
  if not ok then
    print("[FishingPhase] 绑定钓线起点失败", player and player.UserId, tostring(err))
    return false
  end
  return true
end

-- 循环播放角色钓鱼动画，返回动画轨句柄供退出时停止；角色或动画器不可用时静默降级。
function FishingPhaseRead.play_fishing_animation(player, character)
  local anim = GameCfg.Casting.FishingAnimation
  if not (player and character and type(anim) == "string" and anim ~= "") then return nil end
  local ok_read, animator = pcall(function() return character.Animator end) -- 兼容引擎 userdata 角色
  if not (ok_read and animator) then return nil end
  local ok, track = pcall(function()
    local t = animator:LoadAnimation(anim)
    if not t then return nil end
    pcall(function() t.Looped = true end) -- 兼容精简/只读动画轨测试桩
    local ok_p, prio = pcall(function()
      return Enums and Enums.AnimationPriority and Enums.AnimationPriority.Action
    end) -- 兼容无 Enums 的单测桩与 SE userdata 枚举
    if ok_p and prio ~= nil then
      pcall(function() t.Priority = prio end) -- 兼容不支持 Priority 的动画轨桩
    end
    t:Play()
    return t
  end)
  if not ok then
    print("[FishingPhase] 钓鱼动作播放失败", player.UserId, tostring(track))
    return nil
  end
  return track
end

-- 幂等停止动画轨：优先带淡出时长 0.1s，不支持时回退无参 Stop()。
function FishingPhaseRead.stop_animation(player, track)
  if not track then return end
  local ok_fn, stop_fn = pcall(function() return track.Stop end) -- 兼容无 Stop 方法的轻量测试桩
  if not (ok_fn and type(stop_fn) == "function") then return end
  local ok, err = pcall(stop_fn, track, 0.1)
  if not ok then
    local ok2, err2 = pcall(stop_fn, track)
    if not ok2 then
      print("[FishingPhase] 停止钓鱼动作失败", player and player.UserId, tostring(err2 or err))
    end
  end
end

-- 播一次上岸动作；角色或动画器不可用时静默降级，不阻塞上岸结算。
function FishingPhaseRead.play_landed_animation(player, character)
  local anim = GameCfg.Casting.LandedAnimation
  if not (player and character and type(anim) == "string" and anim ~= "") then return false end
  local ok_read, animator = pcall(function() return character.Animator end) -- 兼容引擎 userdata 角色
  if not (ok_read and animator) then return false end
  local ok, err = pcall(function()
    animator:LoadAnimation(anim):Play()
  end)
  if not ok then print("[FishingPhase] 上岸动作播放失败", player.UserId, tostring(err)) end
  return ok
end

return FishingPhaseRead
