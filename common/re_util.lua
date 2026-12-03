-- L4 纯事件名定位器：按事件名创建并缓存 RemoteEvent 实例（无状态全局，无冷却状态）。
local REUtil = {}

--- 创建独立的 RemoteEvent 定位器实例。
---@param remote_factory? fun(event_name: string): any
---@return { re_map: table<string, any>, get_re: fun(self: table, event_name: string): any }
function REUtil.new(remote_factory)
  local re_map = {}
  local factory = type(remote_factory) == "function" and remote_factory or function(event_name)
    return RemoteEvent.New(event_name)
  end
  local instance = { re_map = re_map }
  function instance.get_re(_, event_name)
    local target_re = re_map[event_name]
    if not target_re then
      target_re = factory(event_name)
      re_map[event_name] = target_re
      print("[REUtil] RemoteEvent.New", event_name)
    end
    return target_re
  end
  return instance
end

local default_instance = REUtil.new()
REUtil.re_map = default_instance.re_map

--- 兼容模块级/实例级事件定位调用。
---@param self any
---@param event_name string
---@return any
function REUtil.get_re(self, event_name)
  if type(self) == "table" and self ~= REUtil and type(self.re_map) == "table" then
    local target_re = self.re_map[event_name]
    if not target_re then
      target_re = RemoteEvent.New(event_name)
      self.re_map[event_name] = target_re
      print("[REUtil] RemoteEvent.New", event_name)
    end
    return target_re
  end
  return default_instance:get_re(event_name)
end

return REUtil
