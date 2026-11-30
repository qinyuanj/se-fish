-- crap2_19 player_tree 拆分后行为契约测试（第一因果段初始状态与归档同步）：
-- 失败方式先列：
--   1. Stage 1 三段装配拆分后漏建/错建状态（金币、库存四表、槽位、区域、药水、升级、冷却、角色、重试计数）；
--   2. 存档镜像与初始状态读取口径分叉（data.X 与 extra.inventory.Y 的优先级、缺省值、深拷贝隔离）；
--   3. sync_from_data 的标量候选表漏项或写错信号名，改动不再落到对应 State；
--   4. 复制型候选表漏项，或内容未变时仍写 State 破坏下游单批合并；
--   5. 持竿失败后 held_rod_retry 不再递增，或失败标志已清仍继续累加。

local GameCfg = require("common.game_cfg")
local SpokeClock = require("common.spoke_clock")
local PlayerTree = require("server.gameplay.player_tree")

local CONTAINER = GameCfg.Items.ContainerId

local function make_character(walk_speed)
  return {
    Name = "EggyCharacter",
    Controller = { WalkSpeed = walk_speed or 7 },
  }
end

local function make_player(user_id, character)
  local attrs = {}
  local player = {
    UserId = user_id,
    Character = character,
    attrs = attrs,
    SetAttribute = function(self, key, value) attrs[key] = value end,
  }
  return player
end

local function make_ready_data(player, overrides)
  overrides = overrides or {}
  return {
    Player = player,
    inited = true,
    load_state = "ready",
    data = {
      FishCoin = overrides.coin or 100,
      Zone = overrides.zone or "fishPond",
      upgrade_level = overrides.upgrade_level or 0,
      containers = {
        [CONTAINER.ItemBar] = overrides.item_bar or {
          [1] = { itemId = GameCfg.Items.Id.StarterRod, count = 1, containerId = CONTAINER.ItemBar },
        },
        [CONTAINER.Backpack] = overrides.backpack or {},
      },
      Bait = overrides.bait or { item31 = 5 },
      weapons = overrides.weapons or {},
      selected_slot = overrides.selected_slot,
      selected_bait = overrides.selected_bait,
      selected_weapon = overrides.selected_weapon,
    },
    extra = {
      inventory = {
        weapons = overrides.inv_weapons or overrides.weapons or {},
        selection = {
          slot = overrides.selection_slot or overrides.selected_slot,
          bait = overrides.selection_bait or overrides.selected_bait,
          weapon = overrides.selection_weapon or overrides.selected_weapon,
          held = overrides.held or { kind = nil, id = nil, slot = nil },
        },
      },
      growth = {
        potions = {
          item168 = overrides.body_potions or 0,
          item167 = overrides.speed_potions or 0,
        },
        upgrades = overrides.shop_upgrades or {},
      },
      survival = {
        health = overrides.health or GameCfg.Vitals.MaxHealth,
        hunger = overrides.hunger or GameCfg.Vitals.MaxHunger,
        dying = false,
        dead = false,
        weakRemaining = overrides.weak_remaining or 0,
      },
      cooldowns = overrides.cooldowns or {},
    },
  }
end

describe("crap2_19 PlayerTree 拆分后行为契约", function()
  local saved_vec3, saved_color

  before_each(function()
    saved_vec3 = rawget(_G, "Vector3")
    saved_color = rawget(_G, "Color")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector3 = saved_vec3
    _G.Color = saved_color
    saved_vec3, saved_color = nil, nil
  end)

  it("Stage 1 三段装配：金币/库存/槽位/成长/角色/重试计数一次性到位", function()
    local char = make_character(8)
    local player = make_player(9201, char)
    local data = make_ready_data(player, {
      coin = 321,
      upgrade_level = 2,
      selected_slot = 2,
      selected_bait = "item31",
      selected_weapon = "item64",
      weapons = { item64 = 1 },
      bait = { item31 = 7 },
      body_potions = 3,
      speed_potions = 4,
      shop_upgrades = { melee = 2 },
      cooldowns = { breath = 125 },
      held = { kind = "slot", id = "item31", slot = 2 },
    })
    local pt = PlayerTree.spawn({ player = player, data = data, clock = SpokeClock.new(100) })
    local states = pt.states

    assert.equals(321, states.coin:now())
    assert.equals(GameCfg.Items.Id.StarterRod, states.item_bar:now()[1].itemId)
    assert.is_nil(next(states.backpack:now()))
    assert.equals(1, states.weapons:now().item64)
    assert.equals(7, states.bait:now().item31)
    assert.equals(2, states.selected_slot:now())
    assert.equals("item31", states.selected_bait:now())
    assert.equals("item64", states.selected_weapon:now())
    assert.equals("slot", states.held:now().kind)
    assert.equals("fishPond", states.zone_id:now())
    assert.equals(3, states.potion_big_count:now())
    assert.equals(4, states.potion_speed_count:now())
    assert.equals(2, states.upgrade_level:now())
    assert.equals(2, states.shop_upgrades:now().melee)
    assert.equals(125, states.cooldowns:now().breath)
    assert.equals(0, states.save_version:now())
    assert.equals(0, states.held_rod_retry:now())
    assert.equals(char, states.character:now())

    -- 深拷贝隔离：外部存档后续改动不回流到 Stage 1
    data.extra.growth.upgrades.melee = 9
    data.extra.cooldowns.breath = 1
    data.data.containers[CONTAINER.ItemBar][1].count = 5
    assert.equals(2, states.shop_upgrades:now().melee)
    assert.equals(125, states.cooldowns:now().breath)
    assert.equals(1, states.item_bar:now()[1].count)

    pt:dispose()
  end)

  it("Stage 1 读取口径：槽位优先取 data，缺省回落 extra.inventory.selection", function()
    local char = make_character(7)
    local player = make_player(9202, char)
    local data = make_ready_data(player, {
      selected_slot = 1,
      selection_slot = 3,
      weapons = nil,
      inv_weapons = { item64 = 2 },
      zone = "crabLake",
    })
    data.data.selected_bait = nil
    data.data.weapons = nil
    local pt = PlayerTree.spawn({ player = player, data = data, clock = SpokeClock.new(100) })
    local states = pt.states

    -- data.selected_slot 优先于 extra.inventory.selection.slot
    assert.equals(1, states.selected_slot:now())
    assert.equals(2, states.weapons:now().item64)
    assert.equals("crabLake", states.zone_id:now())
    assert.is_nil(states.selected_bait:now())

    pt:dispose()
  end)

  it("sync_from_data：标量候选九项逐一对齐，缺省值不倒退当前 State", function()
    local char = make_character(7)
    local player = make_player(9203, char)
    local data = make_ready_data(player, { coin = 10, zone = "fishPond" })
    local pt = PlayerTree.spawn({ player = player, data = data, clock = SpokeClock.new(100) })
    local states = pt.states

    local next_char = make_character(9)
    data.data.FishCoin = 640
    data.data.Zone = "crabLake"
    data.data.upgrade_level = 3
    data.data.selected_slot = 4
    data.data.selected_bait = "item31"
    data.data.selected_weapon = "item64"
    data.extra.growth.potions.item168 = 6
    data.extra.growth.potions.item167 = 8
    player.Character = next_char

    assert.is_true(pt:sync_from_data(data))
    assert.equals(640, states.coin:now())
    assert.equals("crabLake", states.zone_id:now())
    assert.equals(3, states.upgrade_level:now())
    assert.equals(4, states.selected_slot:now())
    assert.equals("item31", states.selected_bait:now())
    assert.equals("item64", states.selected_weapon:now())
    assert.equals(6, states.potion_big_count:now())
    assert.equals(8, states.potion_speed_count:now())
    assert.equals(next_char, states.character:now())

    -- 存档把 Zone/升级清空时的回落口径：区域保住当前值，升级回到 0
    data.data.Zone = nil
    data.data.upgrade_level = nil
    assert.is_true(pt:sync_from_data(data))
    assert.equals("crabLake", states.zone_id:now())
    assert.equals(0, states.upgrade_level:now())

    pt:dispose()
  end)

  it("sync_from_data：复制型候选七项在变更时写回，未变更时保持原表引用", function()
    local char = make_character(7)
    local player = make_player(9204, char)
    local data = make_ready_data(player, { coin = 50 })
    local pt = PlayerTree.spawn({ player = player, data = data, clock = SpokeClock.new(100) })
    local states = pt.states
    local before_bar = states.item_bar:now()

    data.data.containers[CONTAINER.ItemBar][2] = { itemId = "item168", count = 1, containerId = CONTAINER.ItemBar }
    data.data.containers[CONTAINER.Backpack][1] = { itemId = "item167", count = 2, containerId = CONTAINER.Backpack }
    data.data.weapons = { item64 = 3 }
    data.data.Bait = { item31 = 11 }
    data.extra.inventory.selection.held = { kind = "slot", id = "item64", slot = 3 }
    data.extra.growth.upgrades.melee = 4
    data.extra.cooldowns.breath = 30

    assert.is_true(pt:sync_from_data(data))
    assert.equals("item168", states.item_bar:now()[2].itemId)
    assert.equals("item167", states.backpack:now()[1].itemId)
    assert.equals(3, states.weapons:now().item64)
    assert.equals(11, states.bait:now().item31)
    assert.equals("item64", states.held:now().id)
    assert.equals(4, states.shop_upgrades:now().melee)
    assert.equals(30, states.cooldowns:now().breath)
    assert.are_not.equals(before_bar, states.item_bar:now())

    -- 原样再同步一次：内容未变，不写 State（保持同一张表）
    local stable_bar = states.item_bar:now()
    local stable_held = states.held:now()
    assert.is_true(pt:sync_from_data(data))
    assert.equals(stable_bar, states.item_bar:now())
    assert.equals(stable_held, states.held:now())

    pt:dispose()
  end)

  it("sync_from_data：持竿失败标志置位时 held_rod_retry 递增，清除后不再累加", function()
    local char = make_character(7)
    local player = make_player(9205, char)
    local data = make_ready_data(player)
    local pt = PlayerTree.spawn({ player = player, data = data, clock = SpokeClock.new(100) })

    pt._held_rod_failed = true
    assert.is_true(pt:sync_from_data(data))
    assert.equals(1, pt.states.held_rod_retry:now())

    -- 叶子重投影成功会清标志，后续同步不再累加
    assert.is_true(pt:sync_from_data(data))
    assert.equals(1, pt.states.held_rod_retry:now())
    pt._held_rod_failed = false
    assert.is_true(pt:sync_from_data(data))
    assert.equals(1, pt.states.held_rod_retry:now())

    pt:dispose()
  end)

  it("sync_from_data：无入参时按自身存档回落，非表挂载表也不影响建树", function()
    local char = make_character(7)
    local player = make_player(9206, char)
    local data = make_ready_data(player, { coin = 77 })
    local pt = PlayerTree.spawn({
      player = player,
      data = data,
      clock = SpokeClock.new(100),
      mounts = "not-a-table",
    })

    assert.equals(77, pt.states.coin:now())
    assert.is_true(pt:sync_from_data(nil))
    assert.equals(77, pt.states.coin:now())

    pt:dispose()
  end)

  it("初始角色读取：Player.Character 缺省时角色 State 为 nil，不阻断建树", function()
    local player = make_player(9207, nil)
    local data = make_ready_data(player)
    local pt = PlayerTree.spawn({ player = player, data = data, clock = SpokeClock.new(100) })

    assert.is_nil(pt.states.character:now())
    assert.equals(100, pt.states.coin:now())

    pt:dispose()
  end)
end)
