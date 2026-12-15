-- 特殊道具共用辅助（L2 server.gameplay）：环境状态结构、限流、安全引擎调用与状态镜像。
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local SpecialItem = require("common.rules.special_item")
local RemoteSend = require("server.host.remote_send")

local SpecialItemShared = {}

SpecialItemShared.CLEANUP_RETRY_SEC = 1
SpecialItemShared.CLEANUP_RETRIES = 5
SpecialItemShared.ANIM_READY_DELAY_SEC = 0.5

---@class SpecialItemFailure
---@field next_at number

---@class SpecialItemBreathState
---@field cast_at number
---@field tick integer
---@field ledger table<string, any>
---@field origin { x: number, y: number, z: number }
---@field forward { x: number, z: number }

---@class SpecialItemEnv
---@field player any
---@field zone_snapshot? table
---@field is_on_ferry? fun(player: any): boolean
---@field states table<string, any>
---@field memos table<string, any>
---@field clock table<string, any>
---@field remote any
---@field create_unit any
---@field fish_units any
---@field fish_carrier any
---@field online_players any
---@field effect string|nil
---@field holding boolean
---@field airborne boolean
---@field flight_y number|nil
---@field flight_ground_y number|nil
---@field gravity_off boolean
---@field state_seq? integer
---@field gravity_character any
---@field wing_bind_id number|nil
---@field skin_applied boolean
---@field appearance any
---@field placeholder_mount any
---@field placeholder_model any
---@field placeholder_desired string|nil
---@field placeholder_visual table<string, any>|nil
---@field placeholder_ready_at number|nil
---@field pending_breath_anim boolean
---@field breath SpecialItemBreathState|nil
---@field breath_notice_id integer|nil
---@field suspended boolean
---@field suspended_item string|nil
---@field seen_zone any
---@field published_breath number|nil
---@field failures table<string, SpecialItemFailure>
---@field restoring boolean
---@field selected_phase any
---@field cleanup_active any
---@field cleanup_character any
---@field breath_ready_at number|nil
---@field retries integer
---@field retry_after number
---@field mounted boolean

--- 重置天使之翼飞行临时状态。
---@param env SpecialItemEnv
function SpecialItemShared.reset_flight_state(env)
  env.holding = false
  env.airborne = false
  env.flight_y = nil
  env.flight_ground_y = nil
end

--- 检查玩家在指定客户端通道是否触发操作限流。
---@param env SpecialItemEnv
---@param channel string
---@return boolean
function SpecialItemShared.rate_limited(env, channel)
  return not not (env.remote and type(env.remote.check_recd) == "function"
    and env.remote:check_recd(env.player, channel, GameCfg.Ability.SpecialItem.ReLimitSec))
end

--- 安全读取单位当前位置向量。
---@param unit any
---@return any|nil
function SpecialItemShared.read_position(unit)
  local ok, pos = EngineRead.read_position(unit, "SpecialItemPhase.read_position")
  return ok and pos or nil
end

--- 读取玩家当前或清理缓存的角色对象。
---@param env SpecialItemEnv
---@return any
function SpecialItemShared.character_of(env)
  local ch = env.cleanup_character or env.states.character:now()
  if ch then return ch end
  local ok, current = EngineRead.read_character(env.player, "SpecialItemPhase.character_of")
  return ok and current or nil
end

--- 带失败退避节流的引擎调用包装。
---@param env SpecialItemEnv
---@param key string
---@param object any
---@param fn fun(): any
---@return boolean ok
---@return any|nil result
function SpecialItemShared.engine_call(env, key, object, fn)
  local now = env.clock.now()
  local failure = env.failures[key]
  if failure and now < failure.next_at then return false end
  local ok, result = pcall(fn)
  if ok and result ~= false then
    env.failures[key] = nil
    return true, result
  end
  if not failure then print("[SpecialItemPhase] 引擎操作失败", key, tostring(object), tostring(result)) end
  env.failures[key] = { next_at = now + SpecialItemShared.CLEANUP_RETRY_SEC }
  return false
end

--- 向对应玩家客户端发送特殊道具事件。
---@param env SpecialItemEnv
---@param name string
---@param payload table<string, any>
function SpecialItemShared.fire_client(env, name, payload)
  RemoteSend.fire_client(env.remote, name, env.player, payload, "SpecialItemPhase.fire_client")
end

--- 记录拒绝日志并向客户端发送失败回执。
---@param env SpecialItemEnv
---@param action string
---@param reason string
---@return boolean
function SpecialItemShared.fail(env, action, reason)
  print("[SpecialItemPhase] 请求拒绝", env.player.UserId, action, tostring(reason))
  SpecialItemShared.fire_client(env, Protocol.S2C.SpecialItemResult, { ok = false, action = action, reason = reason })
  return false
end

--- 安全销毁占位挂载单位。
---@param env SpecialItemEnv
---@param key string
---@param unit any
---@return boolean
function SpecialItemShared.destroy_unit(env, key, unit)
  if not unit then return true end
  local ok = SpecialItemShared.engine_call(env, key, unit, function()
    unit:Destroy()
    return true
  end)
  return ok
end

--- 计算哥斯拉吐息当前剩余冷却时间（秒）。
---@param env SpecialItemEnv
---@return number
function SpecialItemShared.breath_remaining(env)
  local ready = env.breath_ready_at
  if type(ready) ~= "number" then
    local mark = env.states.cooldowns:now()
    local stored = type(mark) == "table" and mark.godzillaBreath or nil
    if type(stored) == "number" and stored > 0 then
      ready = env.clock.now() + stored
      env.breath_ready_at = ready
    end
  end
  if type(ready) ~= "number" then return 0 end
  local cd = GameCfg.Ability.SpecialItem.Godzilla.Breath.CooldownSec
  return SpecialItem.cooldown_remaining(ready - cd, env.clock.now(), cd)
end

--- 向客户端同步当前特殊道具状态与吐息冷却。
---@param env SpecialItemEnv
function SpecialItemShared.publish(env)
  local remaining = SpecialItemShared.breath_remaining(env)
  env.published_breath = math.ceil(remaining - 1e-9)
  env.state_seq = (env.state_seq or 0) + 1
  SpecialItemShared.fire_client(env, Protocol.S2C.SpecialItemState, {
    seq = env.state_seq,
    effect = env.restoring and nil or env.effect,
    airborne = env.airborne,
    breathRemaining = remaining,
  })
end

return SpecialItemShared
