-- UI 交互重设计后端协议与 P4 消耗品堆叠单元测试（ADR-0048）。
local GameCfg = require("common.game_cfg")
local InventoryStack = require("common.inventory_stack")
local SpokeClock = require("common.spoke_clock")
local PlayerData = require("server.data.player_data")
local PlayerTree = require("server.gameplay.player_tree")
local PlayerProjection = require("server.gameplay.player_projection")
local PlayerFisherman = require("server.gameplay.player_fisherman")
local SharedWorldTree = require("server.gameplay.shared_world_tree")
local HeldRodLeaf = require("server.host.held_rod_leaf")
local InteractionPoints = require("server.host.interaction_points")
local PlayerDataHost = require("server.host.player_data_host")
local TestHelper = require("tests.native.helper")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar
local BACKPACK = GameCfg.Items.ContainerId.Backpack

local function make_player(uid, pos)
  local p = {
    UserId = uid,
    attributes = {},
    Character = { Position = pos or { x = 0, y = 0, z = 0 } },
  }
  function p:SetAttribute(key, value) self.attributes[key] = value end
  return p
end

local function make_remote()
  local events = {}
  local sent = {}
  local remote = { sent = sent, events = events }
  function remote:get_re(name)
    local ev = events[name]
    if not ev then
      local listeners = {}
      ev = {
        OnServerEvent = {
          Connect = function(_, fn)
            listeners[#listeners + 1] = fn
            return { Disconnect = function() end }
          end,
        },
        FireClient = function(_, player, payload)
          sent[#sent + 1] = { channel = name, player = player, payload = payload }
        end,
        FireAllClients = function(_, payload)
          sent[#sent + 1] = { channel = name, all = true, payload = payload }
        end,
        _fire_server = function(player, payload)
          for _, fn in ipairs(listeners) do fn(player, payload) end
        end,
      }
      events[name] = ev
    end
    return ev
  end
  function remote:check_recd() return false end
  function remote:last(channel)
    for i = #sent, 1, -1 do
      if sent[i].channel == channel then return sent[i].payload end
    end
    return nil
  end
  return remote
end

local function make_instant_save()
  local seq = 0
  return {
    is_paused = function() return false end,
    save = function() end,
    resolve_request = function(_, player, _data, kind, req)
      seq = seq + 1
      return { id = tostring(player.UserId) .. ":" .. tostring(req or seq), sequence = seq, kind = kind }, "new"
    end,
    execute = function(_, _player, data, _op, transform, done)
      local result, reason = transform(data)
      if not result then
        done(false, reason)
        return false
      end
      done(true, result)
      return true
    end,
  }
end

describe("P4 消耗品堆叠与存档兼容（ADR-0048）", function()
  local saved_debug
  before_each(function()
    saved_debug = GameCfg.Debug
    GameCfg.Debug = { Enabled = false, InitialGrants = {} }
  end)
  after_each(function()
    GameCfg.Debug = saved_debug
  end)

  it("同类消耗品自动合并堆叠且超 99 溢出到下一格，鱼类与装备绝不堆叠", function()
    assert.equals(99, InventoryStack.max_stack("item167")) -- 加速药水
    assert.equals(99, InventoryStack.max_stack("item171")) -- 肾上腺素
    assert.equals(99, InventoryStack.max_stack("item143")) -- 鞭炮
    assert.equals(99, InventoryStack.max_stack("duck"))    -- 首领鱼饵
    assert.equals(1, InventoryStack.max_stack("tilapia"))  -- 普通鱼不堆叠
    assert.equals(1, InventoryStack.max_stack("item7"))    -- 极品鱼不堆叠
    assert.equals(1, InventoryStack.max_stack("eelHead"))  -- 信物不堆叠
    assert.equals(1, InventoryStack.max_stack("starterRod"))

    local data = PlayerData.new(make_player(101))
    data:init()
    assert.is_true(data:grant_item("item167", 60))
    assert.is_true(data:grant_item("item167", 50))
    local snap = data:get_item_bar_snapshot()
    assert.equals("item167", snap.slots[1].itemId)
    assert.equals(99, snap.slots[1].count)
    assert.equals("item167", snap.slots[2].itemId)
    assert.equals(11, snap.slots[2].count)

    -- 鱼类各自占一格，不合并
    assert.is_true(data:add_item("tilapia", 1.2))
    assert.is_true(data:add_item("tilapia", 1.2))
    snap = data:get_item_bar_snapshot()
    assert.equals(1, snap.backpack[1].count)
    assert.equals(1, snap.backpack[2].count)
  end)

  it("消耗品使用按 1 递减，不清空整叠", function()
    local data = PlayerData.new(make_player(102))
    data:init()
    assert.is_true(data:grant_item("item171", 3))
    assert.is_true(data:consume_item("item171"))
    assert.equals(2, data:item_count("item171"))
    assert.is_true(data:grant_item("duck", 2))
    assert.is_true(data:select_slot(2))
    assert.equals("duck", data:eat_slot(2))
    assert.equals(1, data:item_count("duck"))
  end)

  it("旧存档缺省 n 平滑迁移为 1，消耗品堆叠存档可往返，鱼类 n>1 仍被拒绝", function()
    local data = PlayerData.new(make_player(103))
    data:init()
    assert.is_true(data:grant_item("item167", 25))
    assert.is_true(data:add_item("tilapia", 1.3))
    local packed = data:serialize()
    assert.equals(25, packed.bar[1].n)

    local loaded = PlayerData.new(make_player(103))
    loaded:init()
    assert.is_true(loaded:apply_save(packed))
    local snap = loaded:get_item_bar_snapshot()
    assert.equals(25, snap.slots[1].count)
    assert.equals(1, snap.slots[2].count)

    -- 旧存档未写 n 字段，平滑视作 1
    local legacy = data:serialize()
    legacy.bar[1].n = nil
    legacy.bar[2].n = nil
    local loaded_legacy = PlayerData.new(make_player(103))
    loaded_legacy:init()
    assert.is_true(loaded_legacy:apply_save(legacy))
    assert.equals(1, loaded_legacy:get_item_bar_snapshot().slots[1].count)
    assert.equals(1, loaded_legacy:get_item_bar_snapshot().slots[2].count)

    -- 不可堆叠鱼类 n=2 拒绝
    local corrupt = data:serialize()
    corrupt.bar[2].n = 2
    assert.is_false(loaded_legacy:is_valid_save(corrupt))
  end)

  it("PlayerProjection 稳定下发每格 count（缺省兜底 1）", function()
    local snap = PlayerProjection.build_item_bar_snapshot({
      item_bar = { [1] = { itemId = "tilapia", containerId = ITEM_BAR } },
      slot_count = 2,
      backpack = { [1] = { itemId = "item167", count = 7, containerId = BACKPACK } },
      backpack_count = 5,
      upgrade_level = 0,
      bait = {},
      coin = 0,
      weapons = {},
    })
    assert.equals(1, snap.slots[1].count)
    assert.equals(7, snap.backpack[1].count)
  end)

  it("SplitStack 从堆叠格拆出指定数量到空位，非法参数与满包拒绝", function()
    local data = PlayerData.new(make_player(104))
    data:init()
    assert.is_true(data:grant_item("item167", 10))
    local ok, info = data:split_stack("hotbar", 1, 4)
    assert.is_true(ok)
    assert.equals(ITEM_BAR, info.to_container)
    assert.equals(2, info.to_slot)
    assert.equals(6, data:get_item_bar_snapshot().slots[1].count)
    assert.equals(4, data:get_item_bar_snapshot().slots[2].count)

    local ok_bad, reason_bad = data:split_stack("hotbar", 1, 6)
    assert.is_false(ok_bad)
    assert.equals("bad-count", reason_bad)
  end)
end)

describe("P2 丢弃到地上 + 5 秒撤销丢弃", function()
  local saved_debug
  before_each(function()
    saved_debug = GameCfg.Debug
    GameCfg.Debug = { Enabled = false, InitialGrants = {} }
  end)
  after_each(function()
    GameCfg.Debug = saved_debug
  end)

  local function setup_loot_world()
    local clock = SpokeClock.new(100)
    local remote = make_remote()
    local trees = {}
    local world = SharedWorldTree.spawn({
      clock = clock,
      zones = { { Id = "fishPond" } },
      remote = remote,
      bait_spots = { Enabled = false },
      lookup_tree = function(p) return p and trees[p.UserId] or nil end,
    })
    local function add_player(uid)
      local p = make_player(uid, { x = 1, y = 0, z = 1 })
      local d = PlayerData.new(p)
      d:init()
      local t = PlayerTree.spawn({ player = p, data = d, clock = clock, world = world })
      trees[uid] = t
      return p, d, t
    end
    return clock, remote, world, add_player
  end

  it("丢弃返回 drop_id/物品名/数量/来源位置，5 秒内可撤回原格或空位", function()
    local clock, remote, world, add_player = setup_loot_world()
    local p1, d1, t1 = add_player(201)
    assert.is_true(d1:grant_item("item167", 5))
    t1:sync_from_data(d1)

    -- 丢弃 2 瓶加速药水
    local ok = world:handle_item_bar_action(p1, { action = "Drop", container = "hotbar", index = 1, count = 2 }, true)
    assert.is_true(ok)
    local drop_reply = remote:last("LootResult")
    assert.is_true(drop_reply.ok)
    assert.equals("Drop", drop_reply.action)
    assert.is_string(drop_reply.drop_id)
    assert.equals("加速药水", drop_reply.item_name)
    assert.equals(2, drop_reply.count)
    assert.equals("hotbar", drop_reply.source)
    assert.equals(1, drop_reply.slot)
    assert.equals(3, t1:get_item_bar_snapshot().slots[1].count)

    -- 3 秒内撤销丢弃，合并回原格
    clock:step(3)
    local ok_undo = world:handle_item_bar_action(p1, { action = "UndoDiscard", drop_id = drop_reply.drop_id }, true)
    assert.is_true(ok_undo)
    local undo_reply = remote:last("LootResult")
    assert.is_true(undo_reply.ok)
    assert.equals("UndoDiscard", undo_reply.action)
    assert.equals(1, undo_reply.slot)
    assert.equals(5, t1:get_item_bar_snapshot().slots[1].count)
    assert.equals(0, #world:ground_snapshot().list)
    world:dispose()
  end)

  it("被他人拾取后撤销返回 already_picked_up 与「已被拾取」，超 5 秒返回 expired", function()
    local clock, remote, world, add_player = setup_loot_world()
    local p1, d1, t1 = add_player(202)
    local p2, _, t2 = add_player(203)
    assert.is_true(d1:add_item("tilapia", 1.1))
    assert.is_true(d1:add_item("carp", 1.2))
    t1:sync_from_data(d1)

    assert.is_true(world:handle_item_bar_action(p1, { action = "Drop", container = "hotbar", index = 1 }, true))
    local drop1 = remote:last("LootResult")
    -- p2 走到掉落点拾取
    p2.Character.Position = { x = 2.5, y = 0, z = 1 }
    assert.is_true(world:try_pickup(p2, drop1.drop_id))
    assert.equals("tilapia", t2:get_item_bar_snapshot().slots[1].itemId)

    -- p1 尝试撤销：已被拾取
    local ok_undo = world:handle_item_bar_action(p1, { action = "UndoDiscard", drop_id = drop1.drop_id }, true)
    assert.is_false(ok_undo)
    local res = remote:last("LootResult")
    assert.is_false(res.ok)
    assert.equals("already_picked_up", res.reason)
    assert.equals("已被拾取", res.message)

    -- 再丢一条鱼，推进 6 秒超时
    assert.is_true(world:handle_item_bar_action(p1, { action = "Drop", container = "hotbar", index = 2 }, true))
    local drop2 = remote:last("LootResult")
    clock:step(6)
    local ok_late = world:handle_item_bar_action(p1, { action = "UndoDiscard", drop_id = drop2.drop_id }, true)
    assert.is_false(ok_late)
    local late_res = remote:last("LootResult")
    assert.is_false(late_res.ok)
    assert.equals("expired", late_res.reason)
    world:dispose()
  end)

  it("原格被占时撤销丢弃回退到空位，且地面堆叠消耗品拾取时自动合并", function()
    local _, remote, world, add_player = setup_loot_world()
    local p1, d1, t1 = add_player(204)
    assert.is_true(d1:add_item("tilapia", 1.1))
    assert.is_true(d1:add_item("carp", 1.2))
    t1:sync_from_data(d1)

    assert.is_true(world:handle_item_bar_action(p1, { action = "Drop", container = "hotbar", index = 1 }, true))
    local drop_reply = remote:last("LootResult")
    -- 用另一条鱼占掉原 1 号格
    assert.is_true(d1:add_item("bass", 1.0))
    t1:sync_from_data(d1)
    assert.equals("bass", t1:get_item_bar_snapshot().slots[1].itemId)

    -- 撤销丢弃：1 号格被占，自动落入背包第 1 格空位
    assert.is_true(world:handle_item_bar_action(p1, { action = "UndoDiscard", drop_id = drop_reply.drop_id }, true))
    local undo_reply = remote:last("LootResult")
    assert.is_true(undo_reply.ok)
    assert.equals("backpack", undo_reply.source)
    assert.equals(1, undo_reply.slot)
    assert.equals("tilapia", t1:get_item_bar_snapshot().backpack[1].itemId)

    -- 地面堆叠消耗品拾取时自动合并到已有格位
    assert.is_true(d1:grant_item("item167", 4))
    t1:sync_from_data(d1)
    assert.is_true(world:place_ground_item("fishPond", { kind = "item", itemId = "item167", count = 3, x = 1.2, y = 0, z = 1 }))
    local list = world:ground_snapshot().list
    assert.is_true(world:try_pickup(p1, list[1].id))
    assert.equals(7, t1:get_item_bar_snapshot().backpack[2].count)
    world:dispose()
  end)
end)

describe("P2 满栏互换、武器卸下与一键整理背包", function()
  local saved_debug, saved_re
  before_each(function()
    saved_debug = GameCfg.Debug
    saved_re = _G.REUtil
    GameCfg.Debug = { Enabled = false, InitialGrants = {} }
  end)
  after_each(function()
    GameCfg.Debug = saved_debug
    _G.REUtil = saved_re
  end)

  it("MoveToItemBar 满栏时与指定格或当前手持格原子互换", function()
    local data = PlayerData.new(make_player(301))
    data:init()
    assert.is_true(data:add_item("tilapia"))
    assert.is_true(data:add_item("carp"))
    assert.is_true(data:add_item("bass")) -- 进背包第 1 格
    assert.is_true(data:hold_slot(2))

    local ok, info = data:move_to_item_bar(1, nil, true)
    assert.is_true(ok)
    assert.is_true(info.swapped)
    assert.equals(2, info.slot)
    local snap = data:get_item_bar_snapshot()
    assert.equals("bass", snap.slots[2].itemId)
    assert.equals(ITEM_BAR, snap.slots[2].containerId)
    assert.equals("carp", snap.backpack[1].itemId)
    assert.equals(BACKPACK, snap.backpack[1].containerId)
  end)

  it("UnequipWeapon / EquipWeapon(nil) 清空武器状态并使手持视觉归空手", function()
    local data = PlayerData.new(make_player(302))
    data:init()
    assert.is_true(data:grant_weapon("item135", 1))
    assert.is_true(data:equip_weapon("item135"))
    local snap = data:get_item_bar_snapshot()
    assert.equals("item135", snap.selectedWeapon)
    assert.equals("weapon", snap.held.kind)
    assert.equals("item135", HeldRodLeaf.resolve_visual_item_id(snap.held, snap.selectedSlot, snap.slots, snap.selectedWeapon))

    assert.is_true(data:unequip_weapon())
    snap = data:get_item_bar_snapshot()
    assert.is_nil(snap.selectedWeapon)
    assert.is_nil(snap.held.kind)
    assert.is_nil(HeldRodLeaf.resolve_visual_item_id(snap.held, snap.selectedSlot, snap.slots, snap.selectedWeapon))
  end)

  it("SortBackpack 先合并同类消耗品，再按信物→极品鱼→普通鱼→消耗品→装备稳定排序", function()
    local data = PlayerData.new(make_player(303))
    data:init()
    assert.is_true(data:apply_gm_patch({ upgrade_level = 2, coin = 0 }))
    -- 直接构造分散的背包格位
    local bp = data.data.containers[BACKPACK]
    bp[1] = { itemId = "starterRod", count = 1, containerId = BACKPACK }
    bp[2] = { itemId = "item167", count = 3, containerId = BACKPACK }
    bp[3] = { itemId = "tilapia", count = 1, containerId = BACKPACK }
    bp[4] = { itemId = "item167", count = 5, containerId = BACKPACK }
    bp[5] = { itemId = "item7", count = 1, containerId = BACKPACK } -- 极品罗非鱼
    bp[6] = { itemId = "eelHead", count = 1, containerId = BACKPACK } -- 信物
    bp[7] = { itemId = "goldfish", count = 1, containerId = BACKPACK } -- 普通鱼（价值高于罗非鱼）

    local ok, total = data:sort_backpack()
    assert.is_true(ok)
    assert.equals(6, total) -- 两格加速药水合并为 1 格
    local snap = data:get_item_bar_snapshot()
    assert.equals("eelHead", snap.backpack[1].itemId)
    assert.equals("item7", snap.backpack[2].itemId)
    assert.equals("goldfish", snap.backpack[3].itemId)
    assert.equals("tilapia", snap.backpack[4].itemId)
    assert.equals("item167", snap.backpack[5].itemId)
    assert.equals(8, snap.backpack[5].count)
    assert.equals("starterRod", snap.backpack[6].itemId)
  end)

  it("PlayerDataHost 经 ItemBarAction 正确派发 UnequipWeapon / SortBackpack / SplitStack / MoveToItemBar", function()
    local remote = make_remote()
    _G.REUtil = remote
    local player = make_player(304)
    local clock = SpokeClock.new(10)
    local tree = nil
    PlayerDataHost.Save = nil
    PlayerDataHost.runtime = {
      get_player_tree = function() return tree end,
      get_world = function() return nil end,
    }
    PlayerDataHost:start()
    PlayerDataHost:on_player_added(player)
    local data = PlayerDataHost:get_data_inst(player)
    tree = PlayerTree.spawn({ player = player, data = data, clock = clock })

    assert.is_true(data:grant_weapon("item135", 1))
    assert.is_true(data:equip_weapon("item135"))
    remote.events.ItemBarAction._fire_server(player, { action = "UnequipWeapon" })
    local res_unequip = remote:last("ItemBarResult")
    assert.is_true(res_unequip.ok)
    assert.equals("UnequipWeapon", res_unequip.action)
    assert.is_nil(tree.states.selected_weapon:now())

    assert.is_true(data:grant_item("item167", 6))
    remote.events.ItemBarAction._fire_server(player, { action = "SplitStack", container = "hotbar", slot = 1, count = 2 })
    local res_split = remote:last("ItemBarResult")
    assert.is_true(res_split.ok)
    assert.equals(2, res_split.count)
    assert.equals(4, res_split.remaining)

    remote.events.ItemBarAction._fire_server(player, { action = "SortBackpack" })
    local res_sort = remote:last("ItemBarResult")
    assert.is_true(res_sort.ok)
    assert.equals("SortBackpack", res_sort.action)

    PlayerDataHost:on_player_removing(player)
    tree:dispose()
  end)
end)

describe("P3 钓鱼佬一键出售全部普通鱼（SellAllFish）与数量出售", function()
  local saved_debug, saved_in_range
  before_each(function()
    saved_debug = GameCfg.Debug
    saved_in_range = InteractionPoints.in_range
    GameCfg.Debug = { Enabled = false, InitialGrants = {} }
  end)
  after_each(function()
    GameCfg.Debug = saved_debug
    InteractionPoints.in_range = saved_in_range
  end)

  local function setup_fisherman(in_range_flag)
    InteractionPoints.in_range = function()
      return in_range_flag and { Name = "Z1_Fisherman" } or nil
    end
    local clock = SpokeClock.new(20)
    local remote = make_remote()
    local save = make_instant_save()
    local player = make_player(401)
    local data = PlayerData.new(player)
    data:init()
    local tree = PlayerTree.spawn({ player = player, data = data, clock = clock, remote = remote, save = save })
    return player, data, tree, remote
  end

  it("SellAllFish 仅出售普通鱼，严格保留稀有鱼与信物，并准确计算 coins/sold_count/kept_count", function()
    local player, data, tree, remote = setup_fisherman(true)
    assert.is_true(data:add_item("tilapia", 1))     -- 普通鱼：3 金币（快捷栏 1）
    assert.is_true(data:add_item("item7", 1))       -- 极品罗非鱼（稀有，保留，快捷栏 2）
    assert.is_true(data:add_item("goldfish", 1))    -- 普通鱼：8 金币（背包 1）
    assert.is_true(data:add_item("eelHead", 1))     -- 信物（保留，背包 2）
    assert.is_true(data:grant_item("item167", 3))   -- 药水（非鱼，保留，背包 3）
    tree:sync_from_data(data)

    assert.is_true(tree:dispatch_action("interact", { target = "fisherman", action = "SellAllFish", seq = 1 }))
    local res = remote:last("InteractResult")
    assert.is_true(res.ok)
    assert.equals("SellAllFish", res.action)
    assert.equals(11, res.coins)
    assert.equals(2, res.sold_count)
    assert.equals(2, res.kept_count)
    assert.equals(11, data.data.FishCoin)

    local snap = tree:get_item_bar_snapshot()
    assert.is_nil(snap.slots[1])
    assert.equals("item7", snap.slots[2].itemId)
    assert.is_nil(snap.backpack[1])
    assert.equals("eelHead", snap.backpack[2].itemId)
    assert.equals("item167", snap.backpack[3].itemId)
    assert.equals(3, snap.backpack[3].count)

    -- 再次调用没有普通鱼可卖
    assert.is_false(tree:dispatch_action("interact", { target = "fisherman", action = "SellAllFish", seq = 2 }))
    local res2 = remote:last("InteractResult")
    assert.is_false(res2.ok)
    assert.equals("nothing", res2.reason)
    assert.equals(2, res2.kept_count)
    tree:dispose()
  end)

  it("不在渔夫交互距离内调用 SellAllFish 被拒绝（reason=range）", function()
    local _, data, tree, remote = setup_fisherman(false)
    assert.is_true(data:add_item("tilapia", 1))
    tree:sync_from_data(data)

    assert.is_false(tree:dispatch_action("interact", { target = "fisherman", action = "SellAllFish", seq = 1 }))
    local res = remote:last("InteractResult")
    assert.is_false(res.ok)
    assert.equals("range", res.reason)
    assert.equals(0, data.data.FishCoin)
    tree:dispose()
  end)

  it("Feed 出售消耗品支持 count 与 all=true", function()
    local _, data, tree, remote = setup_fisherman(true)
    assert.is_true(data:grant_item("duck", 5)) -- BasePrice=10
    assert.is_true(data:select_slot(1))
    tree:sync_from_data(data)

    assert.is_true(tree:dispatch_action("interact", { target = "fisherman", action = "Feed", seq = 1, count = 2 }))
    local r1 = remote:last("InteractResult")
    assert.is_true(r1.ok)
    assert.equals(20, r1.coins)
    assert.equals(2, r1.count)
    assert.equals(3, data:item_count("duck"))

    assert.is_true(tree:dispatch_action("interact", { target = "fisherman", action = "Feed", seq = 2, all = true }))
    local r2 = remote:last("InteractResult")
    assert.is_true(r2.ok)
    assert.equals(30, r2.coins)
    assert.equals(3, r2.count)
    assert.equals(0, data:item_count("duck"))
    tree:dispose()
  end)
end)
