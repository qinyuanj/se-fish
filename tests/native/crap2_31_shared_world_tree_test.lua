-- CRAP 第二轮 slice-31：server/gameplay/shared_world_tree.lua 的 SharedWorldTree.spawn
-- 拆分后的行为契约（对外错误消息、挂载顺序与句柄语义不变）。
-- 失败方式先列：
--   1. 参数校验的消息文本或抛错位置变了：调用方拿到的是本模块内部行号，而不是自己的调用行；
--   2. 区骨架字段映射错位（index / id / name / water_id / bait_item_id 或三个子域 Dock），
--      或 zone_list 顺序与配置顺序不一致；
--   3. 两个挂载钩子（on_mount_zone / on_mount_world）不再被调用，或缺省时建树报错；
--   4. 句柄方法退化：树被摘空后 is_disposed / is_faulted / fault / dispose 抛错，
--      或树上的故障不再透传给句柄。

local GameCfg = require("common.game_cfg")
local SpokeClock = require("common.spoke_clock")
local SharedWorldTree = require("server.gameplay.shared_world_tree")

local function silent_logger()
  local entries = {}
  return {
    entries = entries,
    info = function(_, message) entries[#entries + 1] = message end,
    error = function(_, message) entries[#entries + 1] = message end,
  }
end

local function spawn(overrides)
  local opts = { clock = SpokeClock.new(10), logger = silent_logger() }
  for key, value in pairs(overrides or {}) do opts[key] = value end
  return SharedWorldTree.spawn(opts)
end

-- 必须套一层 Lua 函数再 pcall：直接 pcall 是 C 栈帧，error 的 level 落不到调用行上，
-- 位置前缀会整个消失，就看不出「报的是调用方而不是本模块内部」。
-- 这层包装里的 spawn 调用也不能写成 return 尾调用，否则它自己的栈帧被吃掉。
local function try_spawn(opts)
  return pcall(function()
    local world = SharedWorldTree.spawn(opts)
    return world
  end)
end

describe("共享世界 Auto SpokeTree（crap2_31）", function()
  it("参数表 / 时钟 / 钓鱼区配置不合法时按原消息拒绝，且位置指向调用方", function()
    local ok, message = try_spawn(nil)
    assert.is_false(ok)
    assert.is_truthy(string.find(message, "SharedWorldTree.spawn 需要参数表", 1, true))
    -- 位置必须是调用方这一行：校验下沉到 helper 后仍然报在测试文件里。
    assert.is_truthy(string.find(message, "crap2_31_shared_world_tree_test.lua", 1, true))

    ok, message = try_spawn({ clock = "not-a-clock" })
    assert.is_false(ok)
    assert.is_truthy(string.find(message, "需要有效的 SpokeClock 实例", 1, true))

    ok, message = try_spawn({ clock = SpokeClock.new(10), zones = {} })
    assert.is_false(ok)
    assert.is_truthy(string.find(message, "需要非空钓鱼区配置", 1, true))

    ok, message = try_spawn({ clock = SpokeClock.new(10), zones = "zones" })
    assert.is_false(ok)
    assert.is_truthy(string.find(message, "需要非空钓鱼区配置", 1, true))
  end)

  it("按配置顺序建区：字段映射、子域 Dock、导出与两个挂载钩子", function()
    local zone_defs = {
      { Id = "z1", Name = "一号区", WaterId = "w1", BaitItemId = "item31" },
      { Id = "z2", Name = "二号区", WaterId = "w2", BaitItemId = "item32" },
    }
    local seen = {}
    local mounted
    local world = spawn({
      zones = zone_defs,
      on_mount_zone = function(zs, zone)
        seen[#seen + 1] = "zone:" .. tostring(zone.id) .. ":" .. tostring(zs ~= nil)
      end,
      on_mount_world = function(s, handle)
        mounted = handle
        seen[#seen + 1] = "world:" .. tostring(s ~= nil)
      end,
    })

    -- 根 Init 里只有子 Effect 是延迟的：世界钩子先到，两个区再按下标顺序挂上来。
    assert.same({ "world:true", "zone:z1:true", "zone:z2:true" }, seen)
    assert.equals(world, mounted)
    assert.equals(2, #world.zone_list)
    assert.equals(world.zones.z1, world.zone_list[1])
    assert.equals(world.zones.z2, world.zone_list[2])
    assert.equals(world.zones.z1, world:get_zone("z1"))
    assert.is_nil(world:get_zone("没有这个区"))
    assert.equals(1, world.zones.z1.index)
    assert.equals("一号区", world.zones.z1.name)
    assert.equals("w1", world.zones.z1.water_id)
    assert.equals("item31", world.zones.z1.bait_item_id)
    assert.is_not_nil(world.zones.z1.ground_loot)
    assert.is_not_nil(world.zones.z1.bait_spots)
    assert.is_not_nil(world.zones.z1.ferry_routes)
    assert.is_not_nil(world.squads)
    assert.equals(GameCfg.Zones[1].Id, spawn().zones[GameCfg.Zones[1].Id].id)
  end)

  it("缺省挂载钩子也照常建树，句柄方法在树被摘空后安全退化", function()
    local world = SharedWorldTree.spawn({ clock = SpokeClock.new(10) })

    assert.equals(#GameCfg.Zones, #world.zone_list)
    assert.is_false(world:is_disposed())
    assert.is_false(world:is_faulted())
    assert.is_nil(world:fault())

    local tree = world.tree
    world.tree = nil
    assert.is_false(world:is_disposed())
    assert.is_false(world:is_faulted())
    assert.is_nil(world:fault())
    assert.has_no.errors(function() world:dispose() end)

    world.tree = tree
    world:dispose()
    assert.is_true(world:is_disposed())
    assert.has_no.errors(function() world:dispose() end)
  end)

  it("树上的故障透传给句柄，is_faulted 与 fault 取到同一对象", function()
    local world = spawn()
    -- 白盒构造：故障由 SpokeTree 在 handler 抛错时写入 tree.fault，这里直接落一个占位值。
    local fault = { cause = "模拟故障" }
    world.tree.fault = fault
    assert.is_true(world:is_faulted())
    assert.equals(fault, world:fault())

    world.tree.fault = nil
    assert.is_false(world:is_faulted())
    assert.is_nil(world:fault())
    world:dispose()
  end)
end)
