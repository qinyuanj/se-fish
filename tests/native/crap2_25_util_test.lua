-- 随机方向（common/util.lua 的 Util:random_direction）：抖动、散布与随机朝向都从这里取单位向量。
-- 失败方式：默认半径不是 10；默认参数下 y 没归零；显式半径不生效；
-- 返回值没做单位化（把 ±r 的整数向量直接当方向）；ignoreY=false 时 y 仍然恒为 0。
-- common/util.lua 加载期就取 Task/RunService/World 并给服务端事件建 RemoteEvent，所以先挂替身再 require。
local saved = {
  game = rawget(_G, "game"),
  re = rawget(_G, "REUtil"),
  remote = rawget(_G, "RemoteEvent"),
  vector3 = rawget(_G, "Vector3"),
  random = math.random,
}

_G.game = {
  GetService = function(_, name)
    if name == "Task" then return { Wait = function() end } end
    if name == "RunService" then
      return { IsServer = function() return true end, IsClient = function() return false end }
    end
    if name == "World" then return { GetServerTime = function() return 0 end } end
    if name == "Players" then
      return { PlayerRemoving = { Connect = function() return { Disconnect = function() end } end } }
    end
    return nil
  end,
}
_G.REUtil = {
  get_re = function(_, name)
    return {
      OnServerEvent = { Connect = function() return { Disconnect = function() end } end },
      OnClientEvent = { Connect = function() return { Disconnect = function() end } end },
      FireClient = function() end,
      FireAllClients = function() end,
    }
  end,
}
_G.RemoteEvent = { New = function()
  return {
    OnServerEvent = { Connect = function() return { Disconnect = function() end } end },
    OnClientEvent = { Connect = function() return { Disconnect = function() end } end },
    FireClient = function() end,
    FireAllClients = function() end,
  }
end }
-- 向量替身：保留原始分量，并给出归一化后的 Unit（生产代码按字段取 .Unit，不调用）。
_G.Vector3 = function(x, y, z)
  local len = math.sqrt(x * x + y * y + z * z)
  local unit
  if len == 0 then
    unit = { x = 0, y = 0, z = 0 }
  else
    unit = { x = x / len, y = y / len, z = z / len }
  end
  return { x = x, y = y, z = z, Unit = unit }
end

local Util = require("common.util")

-- 采样替身：按队列吐回随机数，并记录每次采样的上下界；队列用尽时退回上界。
local calls
local queue
local function sampling(values)
  calls = {}
  queue = values
  math.random = function(low, high)
    calls[#calls + 1] = { min = low, max = high }
    local value = table.remove(queue, 1)
    if value == nil then return high end
    return value
  end
end

describe("Util:random_direction 随机方向单位向量", function()
  after_each(function()
    math.random = saved.random
  end)

  it("默认半径 ±10 且不采 y：y 恒为 0，返回的是单位向量", function()
    sampling({ -10, 10 })
    local dir = Util:random_direction()
    assert.same({
      { min = -10, max = 10 },
      { min = -10, max = 10 },
    }, calls, "默认参数只采 x 与 z，半径必须是 10")
    assert.same(0, dir.y)
    assert.near(-math.sqrt(0.5), dir.x, 1e-9)
    assert.near(math.sqrt(0.5), dir.z, 1e-9)
    assert.near(1, dir.x * dir.x + dir.y * dir.y + dir.z * dir.z, 1e-9, "必须是单位向量")
  end)

  it("显式半径作用到 x 与 z 的采样上下界", function()
    sampling({ 3, -3 })
    local dir = Util:random_direction(3)
    assert.same({
      { min = -3, max = 3 },
      { min = -3, max = 3 },
    }, calls)
    assert.same(0, dir.y)
    assert.near(math.sqrt(0.5), dir.x, 1e-9)
    assert.near(-math.sqrt(0.5), dir.z, 1e-9)
  end)

  it("ignoreY=false 时 y 也参与采样与单位化", function()
    sampling({ 6, 8, -6 })
    local dir = Util:random_direction(6, false)
    assert.same(3, #calls, "三个分量都要采")
    assert.same({ min = -6, max = 6 }, calls[1])
    assert.same({ min = -6, max = 6 }, calls[2])
    assert.same({ min = -6, max = 6 }, calls[3])
    assert.is_true(dir.y > 0)
    assert.near(8 / math.sqrt(36 + 64 + 36), dir.y, 1e-9)
    assert.near(1, dir.x * dir.x + dir.y * dir.y + dir.z * dir.z, 1e-9)
  end)
end)
