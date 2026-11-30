-- 玩家成长同步（slice-28 拆分）的单元测试：直接驱动 PlayerGrowth.apply_growth，
-- 用桩替换 L4 AttrLeaf 的三段投影，覆盖无树 / 无角色 / 成功钳制 / 三段失败合并 / 钳制跳过分支。

local PlayerGrowth = require("server.gameplay.player_growth")
local AttrLeaf = require("server.host.attr_leaf")

local function signal(value)
  return { now = function() return value end }
end

local function make_tree(opts)
  opts = opts or {}
  return {
    memos = {
      body_scale = signal(opts.scale),
      body_scale_capped = signal(opts.capped == true),
      body_derived = signal(opts.body_derived),
      max_health = signal(opts.max_health),
      walk_speed = signal(opts.walk_speed),
    },
    states = {
      character = signal(opts.character),
      health = signal(opts.health),
    },
  }
end

describe("玩家成长同步 CRAP 拆分（slice-28）", function()
  local saved, stub

  before_each(function()
    saved = {
      body = AttrLeaf.apply_body_presentation,
      health = AttrLeaf.apply_max_health,
      speed = AttrLeaf.apply_walk_speed,
    }
    stub = {
      body = { true, { Scale = 1.5 } },
      health = { true },
      speed = { true },
      order = {},
    }
    AttrLeaf.apply_body_presentation = function(character, scale, capped)
      stub.order[#stub.order + 1] = "body"
      return stub.body[1], stub.body[2]
    end
    AttrLeaf.apply_max_health = function(character, cap)
      stub.order[#stub.order + 1] = "health"
      return stub.health[1], stub.health[2]
    end
    AttrLeaf.apply_walk_speed = function(character, speed)
      stub.order[#stub.order + 1] = "speed"
      return stub.speed[1], stub.speed[2]
    end
  end)

  after_each(function()
    AttrLeaf.apply_body_presentation = saved.body
    AttrLeaf.apply_max_health = saved.health
    AttrLeaf.apply_walk_speed = saved.speed
  end)

  it("缺 PlayerTree 时直接判失败并跳过全部投影", function()
    local result = PlayerGrowth.apply_growth(nil, nil, nil)
    assert.same({ Ok = false, Error = "no-player-tree" }, result)
    assert.equals(0, #stub.order)
  end)

  it("角色缺失时体型段不投影，血量与移速失败原因仍回传", function()
    stub.health = { false, "no-character" }
    stub.speed = { false, "no-character" }
    local result = PlayerGrowth.apply_growth(
      make_tree({ character = nil, max_health = 10, walk_speed = 6 }), nil, { id = 1 })
    assert.equals(false, result.Ok)
    assert.equals("no-character; MaxHealth:no-character; no-character", result.Error)
    assert.same({ "health", "speed" }, stub.order)
  end)

  it("成功路径回传快照，血量超上限时经 life 钳制到取整后的上限", function()
    local clamped = {}
    local life = { set_health = function(_, player, hp) clamped[#clamped + 1] = { player, hp } end }
    local player = { id = 7 }
    local tree = make_tree({
      character = "chr", scale = 1.5, capped = true,
      max_health = 20.7, walk_speed = 7, health = 99,
    })
    local result = PlayerGrowth.apply_growth(tree, life, player)
    assert.equals(true, result.Ok)
    assert.is_nil(result.Error)
    assert.equals(1.5, result.Scale)
    assert.equals(true, result.capped)
    assert.equals(20.7, result.Health)
    assert.same({ Scale = 1.5 }, result.derived)
    assert.equals(1, #clamped)
    assert.equals(player, clamped[1][1])
    assert.equals(20, clamped[1][2])
  end)

  it("体型、上限与移速同时失败时原因合并，且派生体型回退记忆值", function()
    stub.body = { false, "no-controller" }
    stub.health = { false, "bad-character" }
    stub.speed = { false, "no-controller" }
    local tree = make_tree({
      character = "chr", scale = 1.2, body_derived = { Scale = 1.2 },
      max_health = 10, walk_speed = 6, health = 5,
    })
    local result = PlayerGrowth.apply_growth(tree, nil, { id = 1 })
    assert.equals(false, result.Ok)
    assert.equals("no-controller; MaxHealth:bad-character; no-controller", result.Error)
    assert.same({ Scale = 1.2 }, result.derived)
    assert.equals(false, result.capped)
  end)

  it("上限非法、血量非有限、无 life 或未超上限时都不写血量", function()
    local writes = 0
    local life = { set_health = function() writes = writes + 1 end }
    local function grow(opts)
      return PlayerGrowth.apply_growth(make_tree(opts), opts.life, { id = 1 })
    end

    -- 上限为 0 / 非数字 → bad-max
    local result = grow({ character = "chr", scale = 1, max_health = 0, walk_speed = 1, health = 99, life = life })
    assert.equals(false, result.Ok)
    assert.equals("MaxHealth:bad-max", result.Error)
    result = grow({ character = "chr", scale = 1, max_health = "x", walk_speed = 1, health = 99, life = life })
    assert.equals("MaxHealth:bad-max", result.Error)

    -- 当前血量为无穷 → 不钳制
    result = grow({ character = "chr", scale = 1, max_health = 10, walk_speed = 1, health = math.huge, life = life })
    assert.equals(true, result.Ok)
    -- 无 life → 不钳制
    result = grow({ character = "chr", scale = 1, max_health = 10, walk_speed = 1, health = 99 })
    assert.equals(true, result.Ok)
    -- 未超上限 → 不钳制
    result = grow({ character = "chr", scale = 1, max_health = 10, walk_speed = 1, health = 3, life = life })
    assert.equals(true, result.Ok)
    assert.equals(0, writes)
  end)
end)
