-- CRAP 收口（slice-44）：ground_loot 的三条低覆盖支路——
-- 落点区域解析（spot_zone_id / first_zone_id）、无掉落表整鱼落地（place_single_drop）、
-- 落袋后的存档目标解析（persist_target）。全部走公开面（mount / on_carrier_killed / try_drop），
-- 不为覆盖率在生产代码里加接缝。

local GameCfg = require("common.game_cfg")
local GroundLoot = require("server.gameplay.ground_loot")

-- 合成鱼种 id：真源（载入时的 GameCfg.Fish）没有这个键，快照即 nil。
-- 用例内临时挂上、用例内立刻还原，describe 的 after_each 再以载入快照兜底，
-- 保证同进程后续经济类测试读到的 GameCfg.Fish 与真源一致。
local SYNTH_FISH = "crap2_44_no_drops"
local SPECIES_AT_LOAD = GameCfg.Fish[SYNTH_FISH]

local function restore_synth_species()
  GameCfg.Fish[SYNTH_FISH] = SPECIES_AT_LOAD
end

-- 临时登记一只「没有掉落表」的鱼种；断言失败也不把共享配置留在坏状态。
local function with_synth_species(body)
  GameCfg.Fish[SYNTH_FISH] = { Id = SYNTH_FISH, Name = "无掉落表测试鱼" }
  local ok, err = pcall(body)
  restore_synth_species()
  if not ok then error(err, 0) end
end

-- 假效果作用域：本模块在 mount 与挂行时只用到 effect / subscribe / on_cleanup。
local function new_scope()
  local scope = {}
  function scope:effect(_, fn)
    local es = { cleanups = {} }
    function es:on_cleanup(callback) self.cleanups[#self.cleanups + 1] = callback end
    function es:subscribe() end
    fn(es)
    return es
  end
  return scope
end

-- 假区域掉落坞：effect 按行键登记，drop 触发行级清理；本文件只记录登记顺序。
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

-- 可写状态格：now() 读当前值，测试树的 set_xxx 方法改写同一格。
local function state(initial)
  local cell = { value = initial }
  function cell:now() return self.value end
  return cell
end

-- 玩家树替身：只实现落袋与存档路径读到的字段。
local function new_tree(overrides)
  overrides = overrides or {}
  local tree = {
    data = overrides.data,
    memos = { can_act = state(overrides.can_act ~= false) },
    states = {
      item_bar = state({ [1] = { itemId = "carp", count = 1, containerId = "itemBar", mult = 2 } }),
      backpack = state({}),
      upgrade_level = state(0),
      selected_slot = state(1),
      held = state(nil),
      zone_id = state("fishPond"),
      bait = state({}),
      weapons = state({}),
    },
  }
  function tree:set_item_bar(items) self.states.item_bar.value = items end
  function tree:set_backpack(items) self.states.backpack.value = items end
  function tree:set_selected_slot(value) self.states.selected_slot.value = value end
  function tree:set_held(value) self.states.held.value = value end
  function tree:set_bait(value) self.states.bait.value = value end
  function tree:set_weapons(value) self.states.weapons.value = value end
  return tree
end

-- 真实形态的 player 表：EngineRead 直接从字段读到角色坐标。
local function new_player()
  return { UserId = 1, Character = { Position = { x = 0, y = 0, z = 0 } } }
end

local function zone_entry(dock)
  return { id = "fishPond", name = "01 鱼塘", ground_loot = dock }
end

local function spots_cfg(spots)
  return { Enabled = true, Spots = spots, Mesh = "mesh://bait", Scale = 0.3, RespawnSec = 15 }
end

local function open(opts)
  opts = opts or {}
  local world = {
    clock = { now = function() return 0 end, on_second = {} },
    zones = opts.zones or {},
    zone_list = opts.zone_list or {},
  }
  local disposed = false
  function world:is_disposed() return disposed end
  GroundLoot.mount(world, {
    scope = new_scope(),
    -- 默认不布点：真源 GameCfg.BaitSpots.Spots 由 zone_markers 载入时灌入真实点位，
    -- 用它会让 mount 阶段的 seed_spots 先落好若干行，干扰本文件对落点的断言。
    bait_spots = opts.bait_spots or spots_cfg({}),
    save = opts.save,
    player_data = opts.player_data,
    lookup_tree = opts.lookup_tree,
  })
  return world
end

describe("共享掉落：落点区域解析（spot_zone_id / first_zone_id）", function()
  it("test_spot_zone_id_uses_explicit_zone_id", function()
    local dock = new_dock()
    local world = open({
      zones = { fishPond = zone_entry(dock) },
      zone_list = {},
      bait_spots = spots_cfg({ { Id = "s1", ItemId = "worm", Count = 2, ZoneId = "fishPond", Position = { x = 1, y = 0, z = 1 } } }),
    })
    assert.are.equal(1, #dock.order)
    local row = world.ground_loot_env.records["1"]
    assert.are.equal("bait", row.kind)
    assert.are.equal("s1", row.spotId)
    assert.are.equal(2, row.count)
  end)

  it("test_spot_zone_id_requires_position_x_without_zone", function()
    local dock = new_dock()
    open({
      zones = { fishPond = zone_entry(dock) },
      zone_list = { { id = "fishPond" } },
      bait_spots = spots_cfg({
        { Id = "s2", ItemId = "worm", Count = 1 },
        { Id = "s3", ItemId = "worm", Count = 1, Position = { y = 2, z = 2 } },
      }),
    })
    assert.are.equal(0, #dock.order)
  end)

  it("test_spot_zone_id_falls_back_to_first_world_zone", function()
    local dock = new_dock()
    local world = open({
      zones = { fishPond = zone_entry(dock) },
      zone_list = { { id = "fishPond" }, { id = "nettingGround" } },
      bait_spots = spots_cfg({ { Id = "s4", ItemId = "worm", Count = 1, Position = { x = 3, y = 0, z = 4 } } }),
    })
    assert.are.equal(1, #dock.order)
    local row = world.ground_loot_env.records["1"]
    assert.are.equal("fishPond", row.zoneId)
    assert.are.equal(3, row.x)
    assert.are.equal(0, row.y)
    assert.are.equal(4, row.z)
  end)

  it("test_spot_zone_id_without_zone_and_empty_zone_list_places_nothing", function()
    local dock = new_dock()
    open({
      zones = { fishPond = zone_entry(dock) },
      zone_list = {},
      bait_spots = spots_cfg({ { Id = "s5", ItemId = "worm", Count = 1, Position = { x = 1, y = 0, z = 1 } } }),
    })
    assert.are.equal(0, #dock.order)
  end)
end)

describe("共享掉落：无掉落表的整鱼落地（place_single_drop）", function()
  after_each(restore_synth_species)

  it("test_single_drop_places_one_row_at_carrier_position", function()
    with_synth_species(function()
      local dock = new_dock()
      local world = open({ zones = { fishPond = zone_entry(dock) }, zone_list = { { id = "fishPond" } } })
      local ok, placed = world:on_carrier_killed({
        fishId = SYNTH_FISH, mult = 3, zoneId = "fishPond", position = { x = 2, y = 1, z = 5 },
      })
      assert.is_true(ok)
      assert.are.equal(1, #placed)
      assert.are.equal(1, #dock.order)
      local row = world.ground_loot_env.records[placed[1]]
      assert.are.equal(SYNTH_FISH, row.itemId)
      assert.are.equal(1, row.count)
      assert.are.equal(3, row.mult)
      assert.are.equal(2, row.x)
      assert.are.equal(1, row.y)
      assert.are.equal(5, row.z)
    end)
  end)

  it("test_single_drop_without_zone_dock_places_nothing", function()
    with_synth_species(function()
      local world = open({ zones = { fishPond = { id = "fishPond" } }, zone_list = { { id = "fishPond" } } })
      local ok, placed = world:on_carrier_killed({
        fishId = SYNTH_FISH, mult = 1, zoneId = "fishPond", position = { x = 0, y = 0, z = 0 },
      })
      assert.is_false(ok)
      assert.are.equal(0, #placed)
      assert.are.equal(0, #world.ground_loot_env.order)
    end)
  end)

  it("test_synth_species_does_not_leak_to_shared_config", function()
    assert.is_nil(GameCfg.Fish[SYNTH_FISH])
  end)
end)

describe("共享掉落：落袋后的存档目标（persist_target）", function()
  local function new_save()
    local saved = {}
    local save = {}
    function save:Save(uid, payload, reason)
      saved[#saved + 1] = { uid = uid, payload = payload, reason = reason }
    end
    return saved, save
  end

  it("test_persist_prefers_installed_player_data", function()
    local saved, save = new_save()
    local tree = new_tree({ data = nil })
    local data = { inited = true, Serialize = function() return "pd-payload" end }
    local world = open({
      zones = { fishPond = zone_entry(new_dock()) },
      save = save,
      player_data = { get_data_inst = function() return data end },
      lookup_tree = function() return tree end,
    })
    assert.is_true(world:try_drop(new_player(), "itemBar", 1))
    assert.are.equal(1, #saved)
    assert.are.equal(1, saved[1].uid)
    assert.are.equal("pd-payload", saved[1].payload)
    assert.are.equal("loot:drop", saved[1].reason)
  end)

  it("test_persist_falls_back_to_tree_data", function()
    local saved, save = new_save()
    local tree = new_tree({ data = { inited = true, Serialize = function() return "tree-payload" end } })
    local world = open({
      zones = { fishPond = zone_entry(new_dock()) },
      save = save,
      player_data = {},
      lookup_tree = function() return tree end,
    })
    assert.is_true(world:try_drop(new_player(), "itemBar", 1))
    assert.are.equal(1, #saved)
    assert.are.equal("tree-payload", saved[1].payload)
    assert.are.equal("loot:drop", saved[1].reason)
  end)

  it("test_persist_skips_when_no_data_on_either_side", function()
    local saved, save = new_save()
    local tree = new_tree({ data = nil })
    local world = open({
      zones = { fishPond = zone_entry(new_dock()) },
      save = save,
      lookup_tree = function() return tree end,
    })
    assert.is_true(world:try_drop(new_player(), "itemBar", 1))
    assert.are.equal(0, #saved)
    assert.is_nil(tree.states.item_bar:now()[1])
  end)

  -- 玩家树在落袋瞬间被摘掉（离场/切图）：落袋照旧成功，存档目标解析安全返回 nil 而不抛错。
  it("test_persist_skips_when_tree_vanishes_after_drop", function()
    local saved, save = new_save()
    local tree = new_tree({ data = { inited = true, Serialize = function() return "late-payload" end } })
    local lookups = 0
    local world = open({
      zones = { fishPond = zone_entry(new_dock()) },
      save = save,
      lookup_tree = function()
        lookups = lookups + 1
        if lookups == 1 then return tree end
        return nil
      end,
    })
    assert.is_true(world:try_drop(new_player(), "itemBar", 1))
    assert.is_true(lookups >= 2)
    assert.are.equal(0, #saved)
    assert.is_nil(tree.states.item_bar:now()[1])
  end)
end)
