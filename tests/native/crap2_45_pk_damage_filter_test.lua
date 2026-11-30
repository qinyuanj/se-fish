-- 切片 45：server.gameplay.pk_damage_filter 的 verdict 拆成小函数后的判决矩阵（CRAP 清零，纯重构回归）。
-- 隔离说明：本文件不改 GameCfg、不改任何全局状态；全部输入经 make(opts) 与调用参数注入，
-- 因此无需快照与回滚，也不依赖用例执行顺序。
local PkDamageFilter = require("server.gameplay.pk_damage_filter")

local POND_SCENE = { Boundary = { MinX = -10, MaxX = 10, MinZ = -10, MaxZ = 10 } }
local SNAPSHOT = { Boundary = { MinX = -1, MaxX = 1, MinZ = -1, MaxZ = 1 } }

-- 场景区域版鱼塘配置（走 config.Scene）。
local POND = { Id = "fishPond", Scene = POND_SCENE }

local function player(uid, x, z)
  return { UserId = uid, Character = { Position = { x = x, y = 0, z = z } } }
end

-- 没有 UserId 字段的玩家：user_id_of 读失败。
local function no_user_id(x, z)
  return { Character = { Position = { x = x or 0, y = 0, z = z or 0 } } }
end

-- 有 UserId 但没有 Character.Position 的玩家：position_of 读失败。
local function no_position(uid)
  return { UserId = uid, Character = {} }
end

local function team_party(field)
  return { same_party = function(_, a, b) return a[field] == b[field] end }
end

local FAR = 999

local function far(uid, team)
  return { UserId = uid, team = team, Character = { Position = { x = FAR, y = 0, z = FAR } } }
end

-- 场景区域内（鱼塘里）与区域外的位置样本。
local INSIDE_A = player(1, 0, 0)
local INSIDE_B = player(2, 5, 5)
local OUTSIDE_B = player(2, 50, 50)

describe("切片 45 PK 伤害过滤：verdict 拆分后的判决矩阵", function()
  local function run(row)
    local filter = PkDamageFilter.make(row.opts)
    return filter(row.hit, row.target, row.ctx)
  end

  it("公开形状不变：make 收表或空值，返回判决函数", function()
    assert.are.equal("function", type(PkDamageFilter.make))
    assert.are.equal("function", type(PkDamageFilter.make({})))
    assert.are.equal("function", type(PkDamageFilter.make(nil)))
    assert.are.equal("function", type(PkDamageFilter.make("不是表")))
  end)

  -- 判决矩阵：每行对应拆分后某个分支（缺对 / 同队 / UserId / 配置 / 区域 / 位置读取）。
  local cases = {
    -- 缺对与自伤：一律照常结算。
    { name = "命中为 nil 时照常结算", opts = { zones = { POND } }, target = player(2, 0, 0), expected = true },
    { name = "命中没有 sourcePlayer 时照常结算", opts = { zones = { POND } }, hit = {},
      target = player(2, 0, 0), expected = true },
    { name = "目标为 nil 时照常结算", opts = { zones = { POND } },
      hit = { sourcePlayer = INSIDE_A }, expected = true },
    { name = "自己打自己照常结算", opts = { zones = { POND } },
      hit = { sourcePlayer = INSIDE_A }, target = INSIDE_A, expected = true },

    -- 同队互伤：opts.party 兜底、context.Party 覆盖、非函数、抛错。
    { name = "同队互伤拦下", opts = { zones = { POND }, party = team_party("team") },
      hit = { sourcePlayer = far(1, "red") }, target = far(2, "red"), expected = false },
    { name = "不同队照常结算", opts = { zones = { POND }, party = team_party("team") },
      hit = { sourcePlayer = far(1, "red") }, target = far(2, "blue"), expected = true },
    { name = "上下文 Party 覆盖构造期 party（判为不同队）", opts = { zones = { POND }, party = team_party("team") },
      hit = { sourcePlayer = far(1, "red") }, target = far(2, "red"),
      ctx = { Party = { same_party = function() return false end } }, expected = true },
    { name = "上下文存在但缺 Party 时回落到构造期 party", opts = { zones = { POND }, party = team_party("team") },
      hit = { sourcePlayer = far(1, "red") }, target = far(2, "red"), ctx = {}, expected = false },
    { name = "same_party 不是函数时按不同队处理", opts = { zones = { POND }, party = { same_party = "nope" } },
      hit = { sourcePlayer = far(1) }, target = far(2), expected = true },
    { name = "完全没有队伍来源时按不同队处理", opts = { zones = { POND } },
      hit = { sourcePlayer = far(1) }, target = far(2), expected = true },
    { name = "same_party 抛错时按不同队处理", opts = { zones = { POND }, party = { same_party = function() error("boom") end } },
      hit = { sourcePlayer = far(1) }, target = far(2), expected = true },

    -- UserId：目标读不到直接放行；攻击者读不到仍继续鱼塘判定。
    { name = "目标读不到 UserId 时照常结算", opts = { zones = { POND } },
      hit = { sourcePlayer = INSIDE_A }, target = no_user_id(), expected = true },
    { name = "攻击者读不到 UserId 时仍按位置拦下", opts = { zones = { POND } },
      hit = { sourcePlayer = no_user_id(0, 0) }, target = player(2, 0, 0), expected = false },

    -- 鱼塘配置来源。
    { name = "区域表里没有鱼塘配置时照常结算", opts = { zones = { { Id = "safe" } } },
      hit = { sourcePlayer = INSIDE_A }, target = INSIDE_B, expected = true },
    { name = "区域表为空时照常结算", opts = { zones = {} },
      hit = { sourcePlayer = INSIDE_A }, target = INSIDE_B, expected = true },
    { name = "opts 为 nil 时走全局配置回落且不外溢", opts = nil,
      hit = { sourcePlayer = far(1) }, target = far(2), expected = true },

    -- 区域几何：缺 Boundary、场景区域、严格不等边界、快照覆盖。
    { name = "鱼塘区域未解析时按鱼塘外处理", opts = { zones = { { Id = "fishPond" } } },
      hit = { sourcePlayer = INSIDE_A }, target = INSIDE_B, expected = true },
    { name = "双方都在塘内时拦下", opts = { zones = { POND } },
      hit = { sourcePlayer = INSIDE_A }, target = INSIDE_B, expected = false },
    { name = "守方在塘外时照常结算", opts = { zones = { POND } },
      hit = { sourcePlayer = INSIDE_A }, target = OUTSIDE_B, expected = true },
    { name = "攻方在塘外时照常结算", opts = { zones = { POND } },
      hit = { sourcePlayer = OUTSIDE_B }, target = INSIDE_A, expected = true },
    { name = "恰好压在边界上不算塘内（严格不等）", opts = { zones = { POND } },
      hit = { sourcePlayer = player(1, 10, 0) }, target = player(2, 10, 0), expected = true },
    { name = "上下文快照的小区域覆盖场景区域（快照外放行）", opts = { zones = { POND } },
      hit = { sourcePlayer = INSIDE_B }, target = player(3, 5, 5),
      ctx = { ZoneMarkers = { Zones = { fishPond = SNAPSHOT } } }, expected = true },
    { name = "快照区域内则拦下", opts = { zones = { POND } },
      hit = { sourcePlayer = player(1, 0, 0) }, target = player(2, 0, 0),
      ctx = { ZoneMarkers = { Zones = { fishPond = SNAPSHOT } } }, expected = false },
    { name = "没有上下文时回落到构造期 zone_markers", opts = { zones = { POND }, zone_markers = { Zones = { fishPond = SNAPSHOT } } },
      hit = { sourcePlayer = player(1, 0, 0) }, target = player(2, 0, 0), expected = false },
    { name = "上下文缺 ZoneMarkers 时回落到构造期 zone_markers", opts = { zones = { POND }, zone_markers = { Zones = { fishPond = SNAPSHOT } } },
      hit = { sourcePlayer = INSIDE_B }, target = player(3, 5, 5), ctx = {}, expected = true },

    -- 位置读取失败：保守拦截。
    { name = "攻击者位置读不到时保守拦截", opts = { zones = { POND } },
      hit = { sourcePlayer = no_position(1) }, target = player(2, 0, 0), expected = false },
    { name = "目标位置读不到时保守拦截", opts = { zones = { POND } },
      hit = { sourcePlayer = INSIDE_A }, target = no_position(2), expected = false },
  }

  it("矩阵：每一行判决与拆分前逐条一致", function()
    for _, row in ipairs(cases) do
      assert.are.equal(row.expected, run(row), row.name)
    end
  end)

  it("同一个过滤器重复调用互不影响（无跨次状态）", function()
    local filter = PkDamageFilter.make({ zones = { POND } })
    assert.is_false(filter({ sourcePlayer = INSIDE_A }, INSIDE_B, nil))
    assert.is_true(filter({ sourcePlayer = far(3) }, far(4), nil))
    assert.is_false(filter({ sourcePlayer = INSIDE_A }, INSIDE_B, nil))
  end)
end)
