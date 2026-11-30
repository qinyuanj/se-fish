-- 切片 26：common.engine_read 的 read_vec2 / read_vec3 / is_destroyed / new_vector3 行为补测（CRAP 第二轮清零）。
-- 先列失败方式：
--   1. read_vec2 的 missing / destroyed / read_error / 成功四条路径混同或缺失；
--   2. read_vec3 在 pcall 内抛销毁异常时被报成 read_error，或抛非销毁异常时不落日志；
--   3. is_destroyed 在非对象、Destroyed=false、缺成员报错、宿主异常四类输入上给错 ok / is_destroyed / reason；
--   4. new_vector3 在非有限坐标、Vector3 缺失、Vector3.New 非函数 / 抛错 / 返回 nil 时退回普通 table 或静默吞错。
--
-- 驱动关系（提取出的 helper 各自由哪个用例驱动）：
--   read_failure → 「pcall 内抛销毁异常」「pcall 内抛非销毁异常」两个用例分别驱动 destroyed 与 read_error 两行；
--   vec3_reason → 「read_vec3 四路径」用例分别驱动 missing / 非有限 / 正常三行。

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

-- 读分量时才炸的宿主替身：Destroyed 能正常读到 false，其它成员一取就抛 message。
local function read_throws(message)
  return setmetatable({}, {
    __index = function(_, key)
      if key == "Destroyed" then
        return false
      end
      error(message)
    end,
  })
end

-- 连 Destroyed 都读不了的替身：销毁判定本身就会抛错。
local function index_throws(message)
  return setmetatable({}, {
    __index = function()
      error(message)
    end,
  })
end

describe("common.engine_read 向量读写与销毁判定（slice-26）", function()
  local raw_vector3

  before_each(function()
    raw_vector3 = rawget(_G, "Vector3")
  end)

  after_each(function()
    _G.Vector3 = raw_vector3
  end)

  it("read_vec2 四路径：非对象 / 已销毁 / 分量缺失 / 非有限 / 成功不混同", function()
    local ok, vec, reason = EngineRead.read_vec2(nil)
    assert.is_false(ok); assert.is_nil(vec); assert.equals("missing", reason)

    ok, vec, reason = EngineRead.read_vec2({ Destroyed = true, x = 1, y = 2 })
    assert.is_false(ok); assert.is_nil(vec); assert.equals("destroyed", reason)

    ok, vec, reason = EngineRead.read_vec2({ x = 1 })
    assert.is_false(ok); assert.is_nil(vec); assert.equals("missing", reason)

    local logs = capture_prints(function()
      local ok_nan, vec_nan, reason_nan = EngineRead.read_vec2({ x = 0 / 0, y = 1 }, "NanVec2Ctx")
      assert.is_false(ok_nan); assert.is_nil(vec_nan); assert.equals("read_error", reason_nan)
    end)
    assert.is_true(has_log(logs, "operation=read_vec2"))
    assert.is_true(has_log(logs, "context=NanVec2Ctx"))
    assert.is_true(has_log(logs, "non-finite vec2 component"))

    ok, vec, reason = EngineRead.read_vec2({ x = 3, y = 4 })
    assert.is_true(ok); assert.equals(3, vec.x); assert.equals(4, vec.y); assert.is_nil(reason)
  end)

  it("read_vec2 与 read_vec3 在 pcall 内抛错时区分 destroyed / read_error", function()
    local ok, vec, reason = EngineRead.read_vec2(read_throws("attempt to index a destroyed userdata"))
    assert.is_false(ok); assert.is_nil(vec); assert.equals("destroyed", reason)

    ok, vec, reason = EngineRead.read_vec3(read_throws("attempt to index a destroyed userdata"))
    assert.is_false(ok); assert.is_nil(vec); assert.equals("destroyed", reason)

    local logs = capture_prints(function()
      local ok_err, vec_err, reason_err = EngineRead.read_vec2(read_throws("host index boom"), "ProxyVec2Ctx")
      assert.is_false(ok_err); assert.is_nil(vec_err); assert.equals("read_error", reason_err)
    end)
    assert.is_true(has_log(logs, "context=ProxyVec2Ctx"))
    assert.is_true(has_log(logs, "host index boom"))

    logs = capture_prints(function()
      local ok_err, vec_err, reason_err = EngineRead.read_vec3(read_throws("host index boom"), "ProxyVec3Ctx")
      assert.is_false(ok_err); assert.is_nil(vec_err); assert.equals("read_error", reason_err)
    end)
    assert.is_true(has_log(logs, "operation=read_vec3"))
    assert.is_true(has_log(logs, "context=ProxyVec3Ctx"))
  end)

  it("read_vec3 四路径：非对象 / 已销毁 / 缺分量 / 非有限 / 成功", function()
    local ok, vec, reason = EngineRead.read_vec3(false)
    assert.is_false(ok); assert.is_nil(vec); assert.equals("missing", reason)

    ok, vec, reason = EngineRead.read_vec3({ Destroyed = true, x = 1, y = 2, z = 3 })
    assert.is_false(ok); assert.is_nil(vec); assert.equals("destroyed", reason)

    ok, vec, reason = EngineRead.read_vec3({ x = 1, y = 2 })
    assert.is_false(ok); assert.is_nil(vec); assert.equals("missing", reason)

    local logs = capture_prints(function()
      local ok_nan, vec_nan, reason_nan = EngineRead.read_vec3({ x = 1, y = 0 / 0, z = 3 }, "NanVec3Ctx")
      assert.is_false(ok_nan); assert.is_nil(vec_nan); assert.equals("read_error", reason_nan)
    end)
    assert.is_true(has_log(logs, "context=NanVec3Ctx"))
    assert.is_true(has_log(logs, "non-finite vec3 component"))

    ok, vec, reason = EngineRead.read_vec3({ x = 1, y = 2, z = 3 })
    assert.is_true(ok); assert.equals(1, vec.x); assert.equals(2, vec.y); assert.equals(3, vec.z)
    assert.is_nil(reason)
  end)

  it("is_destroyed 在非对象 / 未销毁 / 已销毁 / 缺成员 / 宿主异常上的判定", function()
    local ok, dead, reason = EngineRead.is_destroyed(nil)
    assert.is_false(ok); assert.is_nil(dead); assert.equals("missing", reason)

    ok, dead, reason = EngineRead.is_destroyed({ Destroyed = false })
    assert.is_true(ok); assert.is_false(dead); assert.is_nil(reason)

    ok, dead, reason = EngineRead.is_destroyed({ Destroyed = true })
    assert.is_true(ok); assert.is_true(dead); assert.is_nil(reason)

    ok, dead, reason = EngineRead.is_destroyed(index_throws("attempt to index a destroyed userdata"))
    assert.is_true(ok); assert.is_true(dead); assert.is_nil(reason)

    ok, dead, reason = EngineRead.is_destroyed(index_throws("Attempt to get a nil value: 没有成员 Destroyed"))
    assert.is_true(ok); assert.is_false(dead); assert.is_nil(reason)

    local logs = capture_prints(function()
      local ok_err, dead_err, reason_err = EngineRead.is_destroyed(index_throws("host index boom"), "IsDestroyedCtx")
      assert.is_false(ok_err); assert.is_nil(dead_err); assert.equals("read_error", reason_err)
    end)
    assert.is_true(has_log(logs, "operation=is_destroyed"))
    assert.is_true(has_log(logs, "context=IsDestroyedCtx"))
  end)

  it("new_vector3 非有限 / 构造器缺失 / 非函数 / 抛错 / 返回 nil 都不退回普通 table", function()
    local logs = capture_prints(function()
      local ok, vec, reason = EngineRead.new_vector3(0 / 0, 1, 2, "NanCoordCtx")
      assert.is_false(ok); assert.is_nil(vec); assert.equals("write_error", reason)
    end)
    assert.is_true(has_log(logs, "context=NanCoordCtx"))
    assert.is_true(has_log(logs, "non-finite coordinates"))

    _G.Vector3 = nil
    logs = capture_prints(function()
      local ok, vec, reason = EngineRead.new_vector3(1, 2, 3, "NoVector3Ctx")
      assert.is_false(ok); assert.is_nil(vec); assert.equals("missing", reason)
    end)
    assert.is_true(has_log(logs, "Vector3.New unavailable"))

    _G.Vector3 = { New = "not a function" }
    logs = capture_prints(function()
      local ok, vec, reason = EngineRead.new_vector3(1, 2, 3, "BadNewCtx")
      assert.is_false(ok); assert.is_nil(vec); assert.equals("missing", reason)
    end)
    assert.is_true(has_log(logs, "Vector3.New unavailable"))

    _G.Vector3 = { New = function() error("vector3 boom") end }
    logs = capture_prints(function()
      local ok, vec, reason = EngineRead.new_vector3(1, 2, 3, "ThrowNewCtx")
      assert.is_false(ok); assert.is_nil(vec); assert.equals("write_error", reason)
    end)
    assert.is_true(has_log(logs, "vector3 boom"))

    _G.Vector3 = { New = function() return nil end }
    logs = capture_prints(function()
      local ok, vec, reason = EngineRead.new_vector3(1, 2, 3, "NilNewCtx")
      assert.is_false(ok); assert.is_nil(vec); assert.equals("write_error", reason)
    end)
    assert.is_true(has_log(logs, "NilNewCtx"))

    _G.Vector3 = {
      New = function(x, y, z)
        return { x = x, y = y, z = z }
      end,
    }
    local ok, vec, reason = EngineRead.new_vector3(1, 2, 3, "GoodNewCtx")
    assert.is_true(ok); assert.equals(1, vec.x); assert.equals(2, vec.y); assert.equals(3, vec.z)
    assert.is_nil(reason)
  end)
end)
