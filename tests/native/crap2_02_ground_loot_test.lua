-- CRAP 收口（slice-02）：区域解析 zone_of 的退化输入，以及投放/拾取前置校验的分支。
local GroundLoot = require("server.gameplay.ground_loot")

-- 假效果作用域：只实现本模块用到的 effect / on_cleanup / subscribe。
local function new_scope()
  local effects = {}
  local scope = {}
  function scope:effect(name, fn)
    local es = { cleanups = {} }
    function es:on_cleanup(callback) self.cleanups[#self.cleanups + 1] = callback end
    function es:subscribe() end
    effects[name] = es
    fn(es)
    return es
  end
  return scope, effects
end

-- 假区域掉落坞：effect 登记一行，drop 触发行级清理。
local function new_dock()
  local dock = { rows = {}, order = {} }
  function dock:effect(key, fn)
    local es = { cleanups = {} }
    function es:on_cleanup(callback) self.cleanups[#self.cleanups + 1] = callback end
    function es:drop()
      for _, callback in ipairs(self.cleanups) do callback() end
    end
    dock.rows[key] = es
    dock.order[#dock.order + 1] = key
    fn(es)
    return es
  end
  function dock:drop(key)
    local es = dock.rows[key]
    if es == nil then return end
    dock.rows[key] = nil
    for index, name in ipairs(dock.order) do
      if name == key then table.remove(dock.order, index) break end
    end
    es:drop()
  end
  return dock
end

local spec = { kind = "item", itemId = "carp", count = 1, x = 0, y = 0, z = 0 }

local function open(zones)
  local world = {
    clock = { now = function() return 0 end, on_second = {} },
    zones = zones,
    zone_list = {},
  }
  local disposed = false
  function world:is_disposed() return disposed end
  local dock = new_dock()
  GroundLoot.mount(world, { scope = (new_scope()), bait_spots = { Enabled = false, Spots = {} } })
  return world, dock, function() disposed = true end
end

local function zone(dock)
  return { id = "fishPond", name = "01 鱼塘", ground_loot = dock }
end

describe("共享掉落：区域解析", function()
  it("test_zone_lookup_prefers_keyed_section", function()
    local dock = new_dock()
    local world = open({ fishPond = zone(dock) })
    assert.is_true(world:place_ground_item("fishPond", spec))
    assert.are.equal(1, #dock.order)
    assert.are.equal("loot:1", dock.order[1])
  end)

  it("test_zone_lookup_falls_back_to_ordered_list", function()
    local dock = new_dock()
    local world = open({ "not-a-zone", zone(dock) })
    assert.is_true(world:place_ground_item("fishPond", spec))
    assert.are.equal(1, #dock.order)
  end)

  it("test_zone_lookup_returns_nil_for_unknown_id", function()
    local dock = new_dock()
    local world = open({ "not-a-zone", zone(dock) })
    assert.is_false(world:place_ground_item("nettingGround", spec))
    assert.are.equal(0, #dock.order)
  end)

  it("test_zone_lookup_tolerates_non_table_zones", function()
    local world = open("zones-not-ready")
    assert.is_false(world:place_ground_item("fishPond", spec))
  end)
end)

describe("共享掉落：投放与拾取前置校验", function()
  it("test_place_rejects_malformed_specs", function()
    local dock = new_dock()
    local world = open({ fishPond = zone(dock) })
    assert.is_false(world:place_ground_item("fishPond", "carp"))
    assert.is_false(world:place_ground_item("fishPond", { kind = "item", x = 0, y = 0, z = 0 }))
    assert.is_false(world:place_ground_item("fishPond", { itemId = "carp", Position = { x = 0, y = 0, z = 0 } }))
    assert.is_false(world:place_ground_item("fishPond", { itemId = "carp", count = 0, x = 0, y = 0, z = 0 }))
    assert.is_false(world:place_ground_item("fishPond", { itemId = "carp", count = 1.5, x = 0, y = 0, z = 0 }))
    assert.is_false(world:place_ground_item("fishPond", { itemId = "carp", spotId = 7, x = 0, y = 0, z = 0 }))
    assert.is_false(world:place_ground_item("fishPond", { itemId = "carp", count = 1 }))
    assert.are.equal(0, #dock.order)
  end)

  it("test_drop_requires_a_live_tree", function()
    local world = open({ fishPond = zone(new_dock()) })
    local ok, reason = world:try_drop({ UserId = 1 }, "itemBar", 1)
    assert.is_false(ok)
    assert.are.equal("cannot-act", reason)
  end)

  it("test_pickup_rejects_bad_and_missing_ids", function()
    local world = open({ fishPond = zone(new_dock()) })
    local ok, reason = world:try_pickup({ UserId = 1 }, {})
    assert.is_false(ok)
    assert.are.equal("bad", reason)
    ok, reason = world:try_pickup({ UserId = 1 }, "404")
    assert.is_false(ok)
    assert.are.equal("missing", reason)
  end)

  it("test_disposed_host_rejects_all_three_entrypoints", function()
    local world, _, dispose = open({ fishPond = zone(new_dock()) })
    dispose()
    assert.is_false(world:place_ground_item("fishPond", spec))
    local ok, reason = world:try_drop({ UserId = 1 }, "itemBar", 1)
    assert.is_false(ok)
    assert.are.equal("disposed", reason)
    ok, reason = world:try_pickup({ UserId = 1 }, "1")
    assert.is_false(ok)
    assert.are.equal("disposed", reason)
  end)
end)
