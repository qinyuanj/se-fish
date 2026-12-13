--- 测试用事件信号替身：Connect / Fire / Count，Disconnect 真实摘除回调。
--- Fire 遍历快照（回调内增删订阅安全），并返回最后一个回调的返回值。
local function new_signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function()
          for i, h in ipairs(handlers) do
            if h == fn then
              table.remove(handlers, i)
              return
            end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      local result
      for _, fn in ipairs({ table.unpack(handlers) }) do result = fn(...) end
      return result
    end,
    Count = function() return #handlers end,
  }
end

return new_signal
