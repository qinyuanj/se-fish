-- 切片 04：server.gameplay.pk_damage_filter 拆分后的行为回归（CRAP 清零）。
-- 只构造真实的 player 表让 EngineRead 读取，不走 engine 桩，保证 split 后取值路径不变。
local PkDamageFilter = require("server.gameplay.pk_damage_filter")

local ZONE = { Id = "fishPond", Scene = { Boundary = { MinX = -10, MaxX = 10, MinZ = -10, MaxZ = 10 } } }

local function player(uid, x, z)
  return { UserId = uid, Character = { Position = { x = x, y = 0, z = z } } }
end

local function no_position(uid)
  return { UserId = uid, Character = {} }
end

local function party_of(key)
  return { same_party = function(_, a, b) return a[key] == b[key] end }
end

describe("切片 04 PK 伤害过滤拆分", function()
  local function filter(opts)
    return PkDamageFilter.make(opts)
  end

  it("攻击者缺失、目标缺失或自己打自己时照常结算", function()
    local f = filter({ zones = { ZONE } })
    local a = player(1, 0, 0)
    assert.is_true(f(nil, a, nil))
    assert.is_true(f({}, a, nil))
    assert.is_true(f({ sourcePlayer = a }, nil, nil))
    assert.is_true(f({ sourcePlayer = a }, a, nil))
  end)

  it("同队玩家之间拦下伤害", function()
    local f = filter({ zones = { ZONE }, party = party_of("team") })
    local a = { UserId = 1, team = "red", Character = { Position = { x = 0, y = 0, z = 0 } } }
    local b = { UserId = 2, team = "red", Character = { Position = { x = 0, y = 0, z = 0 } } }
    assert.is_false(f({ sourcePlayer = a }, b, nil))
  end)

  it("鱼塘内的玩家间伤害一律拦下，与队伍无关", function()
    local f = filter({ zones = { ZONE }, party = party_of("team") })
    local a = { UserId = 1, team = "red", Character = { Position = { x = 0, y = 0, z = 0 } } }
    local b = { UserId = 2, team = "blue", Character = { Position = { x = 0, y = 0, z = 0 } } }
    assert.is_false(f({ sourcePlayer = a }, b, nil))
  end)

  it("same_party 抛错时按不同队处理", function()
    local f = filter({ zones = { ZONE }, party = { same_party = function() error("boom") end } })
    local a = { UserId = 1, Character = { Position = { x = 999, y = 0, z = 999 } } }
    local b = { UserId = 2, Character = { Position = { x = 999, y = 0, z = 999 } } }
    assert.is_true(f({ sourcePlayer = a }, b, nil))
  end)

  it("队伍上下文缺失或不是函数时按不同队处理", function()
    local f = filter({ zones = { ZONE }, party = { same_party = "nope" } })
    local a = { UserId = 1, Character = { Position = { x = 999, y = 0, z = 999 } } }
    local b = { UserId = 2, Character = { Position = { x = 999, y = 0, z = 999 } } }
    assert.is_true(f({ sourcePlayer = a }, b, nil))
    assert.is_true(filter({ zones = { ZONE } })({ sourcePlayer = a }, b, nil))
  end)

  it("context.Party 覆盖 opts.party", function()
    local f = filter({ zones = { ZONE }, party = party_of("team") })
    local a = { UserId = 1, team = "red", Character = { Position = { x = 999, y = 0, z = 999 } } }
    local b = { UserId = 2, team = "red", Character = { Position = { x = 999, y = 0, z = 999 } } }
    assert.is_true(f({ sourcePlayer = a }, b, { Party = { same_party = function() return false end } }))
    assert.is_false(f({ sourcePlayer = a }, b, { Party = party_of("team") }))
  end)

  it("目标读不到 UserId 时照常结算", function()
    local f = filter({ zones = { ZONE } })
    local a = player(1, 0, 0)
    assert.is_true(f({ sourcePlayer = a }, { Character = { Position = { x = 0, y = 0, z = 0 } } }, nil))
  end)

  it("区域表里没有鱼塘配置时照常结算", function()
    local f = filter({ zones = { { Id = "safe" } } })
    assert.is_true(f({ sourcePlayer = player(1, 0, 0) }, player(2, 0, 0), nil))
    assert.is_true(filter({})({ sourcePlayer = player(1, 99, 99) }, player(2, 99, 99), nil))
  end)

  it("鱼塘区域未解析时按鱼塘外处理", function()
    local f = filter({ zones = { { Id = "fishPond" } } })
    assert.is_true(f({ sourcePlayer = player(1, 0, 0) }, player(2, 0, 0), nil))
  end)

  it("攻击者位置读不到时保守拦截", function()
    local f = filter({ zones = { ZONE } })
    assert.is_false(f({ sourcePlayer = no_position(1) }, player(2, 0, 0), nil))
  end)

  it("目标位置读不到时保守拦截", function()
    local f = filter({ zones = { ZONE } })
    assert.is_false(f({ sourcePlayer = player(1, 0, 0) }, no_position(2), nil))
  end)

  it("双方都在鱼塘内才拦下，一方在外照常结算", function()
    local f = filter({ zones = { ZONE } })
    assert.is_false(f({ sourcePlayer = player(1, 0, 0) }, player(2, 5, 5), nil))
    assert.is_true(f({ sourcePlayer = player(1, 0, 0) }, player(2, 50, 50), nil))
    assert.is_true(f({ sourcePlayer = player(1, 50, 50) }, player(2, 0, 0), nil))
  end)

  it("优先使用上下文快照里的鱼塘几何", function()
    local snapshot = { fishPond = { Boundary = { MinX = -1, MaxX = 1, MinZ = -1, MaxZ = 1 } } }
    local f = filter({ zones = { ZONE } })
    local ctx = { ZoneMarkers = { Zones = snapshot } }
    assert.is_true(f({ sourcePlayer = player(1, 5, 5) }, player(2, 5, 5), ctx))
    assert.is_false(f({ sourcePlayer = player(1, 0, 0) }, player(2, 0, 0), ctx))
  end)

  it("opts 为空时也能构造过滤器", function()
    local f = PkDamageFilter.make(nil)
    assert.are.equal("function", type(f))
    assert.is_true(f({ sourcePlayer = player(1, 999, 999) }, player(2, 999, 999), nil))
  end)
end)
