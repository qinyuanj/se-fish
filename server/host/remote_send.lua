-- 服务端下行 RemoteEvent 发送适配层（L4 server.host，从 common.engine_read / common.*_notice 拆出）：
-- 统一封装 FireClient / FireAllClients 安全发送、带日志下发、sender/reply 构造器与全服伤害/起咬通知广播。

local EngineRead = require("common.engine_read")
local Protocol = require("common.protocol")
local REUtil = require("common.re_util")

local RemoteSend = {}

--- 安全经 remote 发送指定玩家下行事件。
---@param remote any
---@param channel string
---@param player any
---@param payload any
---@param context? string|table
---@return boolean ok
---@return boolean|nil sent
---@return string|nil reason
function RemoteSend.fire_client(remote, channel, player, payload, context)
  if type(channel) ~= "string" or channel == "" then
    return false, nil, "missing"
  end
  local ok_ev, event, reason_ev = EngineRead.call_method(remote, "get_re", context, channel)
  if not ok_ev then
    return false, nil, reason_ev
  end
  if not EngineRead.is_object(event) then
    return false, nil, "missing"
  end
  local ok_send, _, reason_send = EngineRead.call_method(event, "FireClient", context, player, payload)
  if not ok_send then
    return false, nil, reason_send
  end
  return true, true, nil
end

--- 经 RE 下发一条客户端消息：失败时按模块标签打印一行溯源日志（模块 + 用户 + 业务字段 + 原因）。
---@param remote any
---@param player any
---@param payload table|nil
---@param spec { tag: string, channel: string, context?: string, field?: string, verb?: string }
---@return boolean ok
---@return string|nil reason
function RemoteSend.notify_client(remote, player, payload, spec)
  local ok, _, reason = RemoteSend.fire_client(remote, spec.channel, player, payload, spec.context or spec.tag)
  if ok then
    return true
  end
  local detail = type(payload) == "table" and payload[spec.field or "action"] or nil
  print("[" .. tostring(spec.tag) .. "] " .. tostring(spec.channel) .. " " .. (spec.verb or "下发失败"),
    player and player.UserId, detail, tostring(reason))
  return false, reason
end

--- 造「下发后原样返回载荷」的函数。
---@param spec table 见 RemoteSend.notify_client
---@return fun(remote: any, player: any, payload: table|nil): table|nil
function RemoteSend.client_sender(spec)
  return function(remote, player, payload)
    RemoteSend.notify_client(remote, player, payload, spec)
    return payload
  end
end

--- 造玩家行为表的 reply 方法 (self, payload)：先判销毁态再下发，失败打印见 RemoteSend.notify_client。
---@param env_field string 句柄上的环境字段名（如 "blindbox_env"）
---@param spec { tag: string, channel: string, context?: string, field?: string, returns?: "status", disposed_on?: "env" }
---@return fun(self: table, payload: table|nil): any
function RemoteSend.client_reply(env_field, spec)
  return function(self, payload)
    local env = self[env_field]
    local disposed = spec.disposed_on == "env" and env.disposed or (env.lifecycle and env.lifecycle.disposed)
    if disposed then
      return false, "disposed"
    end
    local ok, reason = RemoteSend.notify_client(env.remote, env.player, payload, spec)
    if spec.returns == "status" then
      return ok, reason
    end
    return payload
  end
end

--- 全服广播伤害飘字通知（从 common.damage_notice 迁入服务端 L4）。
---@param payload table
---@param remote? any
function RemoteSend.publish_damage(payload, remote)
  local target = remote or REUtil
  target:get_re(Protocol.S2C.DamageNotice):FireAllClients(payload)
end

--- 全服广播强咬起咬预警通知（从 common.gar_bite_notice 迁入服务端 L4）。
---@param payload table
---@param remote? any
function RemoteSend.publish_gar_bite(payload, remote)
  local target = remote or REUtil
  target:get_re(Protocol.S2C.GarBiteNotice):FireAllClients(payload)
end

return RemoteSend
