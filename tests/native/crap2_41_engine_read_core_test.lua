-- CRAP 切片 41：common.engine_read_core 里 `invoke_method_impl` 的错误分类与入参校验（拆分后 helper 必须被真正执行）。
-- 失败方式先列：
--   1. 宿主方法抛普通异常时静默返回 missing，或 reason 不是调用点给定的 read_error；
--   2. 抛错不产生带 operation / context / reason 的日志，日志前缀丢掉 `call_method:<name>`；
--   3. 方法抛「已销毁」形态的异常时仍当普通错误打日志并返回 read_error；
--   4. 目标 / 成员名非法（nil、非字符串、空串）时抛未捕获异常，而不是按 missing 返回；
--   5. 目标已销毁时仍去取成员并调用（应在校验阶段就返回 destroyed）；
--   6. 成员不是函数时按调用处理，或读取成员本身抛错时把 read_error 吞成 missing；
--   7. 方法的额外实参没有原样透传给宿主方法（self 在前、业务实参在后）。

local EngineRead = require("common.engine_read")

local function capture_prints(fn)
  local logs = {}
  local raw_print = _G.print
  _G.print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do
      parts[i] = tostring((select(i, ...)))
    end
    logs[#logs + 1] = table.concat(parts, " ")
  end
  local ok, err = pcall(fn)
  _G.print = raw_print
  if not ok then
    error(err, 0)
  end
  return logs
end

local function has_log(logs, needle)
  for _, line in ipairs(logs) do
    if line:find(needle, 1, true) then
      return true
    end
  end
  return false
end

local function make_logger()
  local msgs = {}
  local logger = {
    error = function(_, msg) msgs[#msgs + 1] = msg end,
  }
  return logger, msgs
end

describe("EngineRead.call_method 错误分类与入参校验（crap2_41）", function()
  it("正常调用：self 在前、业务实参原样透传并返回真值", function()
    local calls = {}
    local target = {
      Add = function(self, a, b)
        calls[#calls + 1] = { self = self, a = a, b = b }
        return a + b
      end,
    }

    local ok, value, reason = EngineRead.call_method(target, "Add", nil, 2, 3)
    assert.is_true(ok)
    assert.equals(5, value)
    assert.is_nil(reason)
    assert.equals(1, #calls)
    assert.is_true(calls[1].self == target, "宿主方法收到 self")
    assert.equals(2, calls[1].a)
    assert.equals(3, calls[1].b)
  end)

  it("方法抛普通异常：返回调用点的 read_error，并产出带 operation / context 的日志", function()
    local logger, msgs = make_logger()
    local target = { Boom = function() error("boom-msg") end }

    local logs = capture_prints(function()
      local ok, value, reason = EngineRead.call_method(
        target, "Boom", { context = "spec41", logger = logger }
      )
      assert.is_false(ok)
      assert.is_nil(value)
      assert.equals("read_error", reason)
    end)

    assert.equals(0, #logs)
    assert.equals(1, #msgs)
    assert.is_truthy(msgs[1]:find("operation=call_method:Boom reason=read_error", 1, true))
    assert.is_truthy(msgs[1]:find("context=spec41", 1, true))
    assert.is_truthy(msgs[1]:find("boom-msg", 1, true))
  end)

  it("方法抛「已销毁」形态异常：归为 destroyed，且不打错误日志", function()
    local logger, msgs = make_logger()
    local target = { Boom = function() error("attempt to call a destroyed object") end }

    local logs = capture_prints(function()
      local ok, value, reason = EngineRead.call_method(
        target, "Boom", { context = "spec41", logger = logger }
      )
      assert.is_false(ok)
      assert.is_nil(value)
      assert.equals("destroyed", reason)
    end)

    assert.equals(0, #logs)
    assert.equals(0, #msgs)
  end)

  it("入参非法：nil 目标、非字符串成员名、空成员名都按 missing 返回而不抛错", function()
    local logs = capture_prints(function()
      local ok1, v1, r1 = EngineRead.call_method(nil, "GetValue")
      assert.is_false(ok1); assert.is_nil(v1); assert.equals("missing", r1)

      local ok2, v2, r2 = EngineRead.call_method({ GetValue = function() return 1 end }, 42)
      assert.is_false(ok2); assert.is_nil(v2); assert.equals("missing", r2)

      local ok3, v3, r3 = EngineRead.call_method({ GetValue = function() return 1 end }, "")
      assert.is_false(ok3); assert.is_nil(v3); assert.equals("missing", r3)
    end)
    assert.equals(0, #logs)
  end)

  it("目标已销毁：在校验阶段返回 destroyed，宿主方法一次都不执行", function()
    local invoked = 0
    local target = {
      Destroyed = true,
      Boom = function() invoked = invoked + 1 end,
    }

    local logs = capture_prints(function()
      local ok, value, reason = EngineRead.call_method(target, "Boom", "spec41")
      assert.is_false(ok); assert.is_nil(value); assert.equals("destroyed", reason)
    end)
    assert.equals(0, invoked)
    assert.equals(0, #logs)
  end)

  it("销毁标记本身抛「已销毁」异常时，方法调用同样归 destroyed", function()
    local invoked = 0
    local target = setmetatable({
      Boom = function() invoked = invoked + 1 end,
    }, {
      __index = function(_, key)
        if key == "Destroyed" then error("instance is destroyed") end
        return nil
      end,
    })

    local ok, value, reason = EngineRead.call_method(target, "Boom", "spec41")
    assert.is_false(ok); assert.is_nil(value); assert.equals("destroyed", reason)
    assert.equals(0, invoked)
  end)

  it("成员不是函数：按 missing 返回，不当可调用处理", function()
    local ok, value, reason = EngineRead.call_method({ Boom = "not a function" }, "Boom", "spec41")
    assert.is_false(ok); assert.is_nil(value); assert.equals("missing", reason)
  end)

  it("读取成员本身抛错：透传 read_error 并按 call_method:<name> 记录上下文", function()
    local logger, msgs = make_logger()
    local target = setmetatable({}, {
      __index = function() error("host index boom") end,
    })

    local logs = capture_prints(function()
      local ok, value, reason = EngineRead.call_method(
        target, "Boom", { tag = "spec41", logger = logger }
      )
      assert.is_false(ok); assert.is_nil(value); assert.equals("read_error", reason)
    end)

    assert.equals(0, #logs)
    assert.equals(1, #msgs)
    assert.is_truthy(msgs[1]:find("operation=call_method:Boom reason=read_error", 1, true))
    assert.is_truthy(msgs[1]:find("context=spec41", 1, true))
  end)
end)
