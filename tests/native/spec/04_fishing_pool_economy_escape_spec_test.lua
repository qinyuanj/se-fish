-- 第 4 节 钓鱼系统（鱼池筛选、首领饵、个体倍率/数值取整、放下分流与逃跑）黑盒行为断言。
-- 覆盖条款：4-13, 4-14, 4-15, 4-16, 4-17, 4-18, 4-19, 4-20, 4-21, 4-22, 4-23, 4-24, 4-25, 4-26, 4-28。

local GameCfg = require("common.rules.game_cfg")
local FishCatch = require("common.rules.fish_catch")
local Host = require("tests.support.fishing_host")
local FishEscape = require("tests.support.fish_escape")
local EconomyWorld = require("tests.support.economy_world")
local FishSnapshot = require("server.runtime.fish_snapshot")
local ServerRuntime = require("server.runtime.server_runtime")
local PlayerData = require("server.rules.player_data")
local SpokeClock = require("common.rules.spoke_clock")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function() end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

local function step_escape(env, dt)
  env.now = env.now + dt
  env.mgr:update(dt)
end

describe("第 4 节 钓鱼系统：鱼池筛选、数值结算与活鱼逃跑黑盒断言", function()
  local escape_env, cast_env, eco_env

  after_each(function()
    if escape_env then escape_env:tear_down(); escape_env = nil end
    if cast_env then cast_env:dispose(); cast_env = nil end
    if eco_env then eco_env:tear_down(); eco_env = nil end
  end)

  it("4-13 主动放下后鱼按品级行动：普通与极品逃跑，精英与首领进入战斗", function()
    escape_env = FishEscape.new()
    escape_env:set_up()

    local normal_fish = escape_env:held_fish(nil, "tilapia", 1.2)
    escape_env.mgr:drop(escape_env.player)
    assert.are.equal(escape_env.mgr.State.escaping, normal_fish.State)

    local rare_fish = escape_env:held_fish(nil, "item7", 1.5)
    escape_env.mgr:drop(escape_env.player)
    assert.are.equal(escape_env.mgr.State.escaping, rare_fish.State)

    local elite_fish = escape_env:held_fish(nil, "eel", 1.3)
    escape_env.mgr:drop(escape_env.player)
    assert.are.equal(escape_env.mgr.State.Combat, elite_fish.State)

    local boss_fish = escape_env:held_fish(nil, "alligatorGar", 1.4)
    escape_env.mgr:drop(escape_env.player)
    assert.are.equal(escape_env.mgr.State.Combat, boss_fish.State)
  end)

  it("4-14 普通抽取候选集同时受所在钓鱼区、鱼竿等级与鱼饵三项筛选", function()
    local shrimp_pool = GameCfg.Casting.Zones["shrimpPond.water"]
    -- 1 级竿 + 虾池鱼饵(sausage)：仅能抽到 RodLevel <= 1 且 Bait 为 0 或 sausage 的行
    local low_ids = {}
    for roll = 1, 200 do
      local id = FishCatch.select(shrimp_pool, 1, "sausage", function(total) return ((roll - 1) % total) + 1 end)
      assert.is_not_nil(id)
      low_ids[id] = true
    end
    for id in pairs(low_ids) do
      local species = GameCfg.Fish[id]
      assert.is_true(species.RodLevel <= 1, "1 级竿不该抽出高竿鱼: " .. tostring(id))
      assert.is_true(species.Bait == 0 or species.Bait == "sausage")
    end
    assert.is_nil(low_ids.fish15Elite, "1 级竿不应抽出 2 级竿精英虾")

    -- 2 级竿 + 虾池鱼饵(sausage)：可抽出 RodLevel == 2 的虾池鱼
    local high_ids = {}
    for roll = 1, 200 do
      local id = FishCatch.select(shrimp_pool, 2, "sausage", function(total) return ((roll - 1) % total) + 1 end)
      high_ids[id] = true
    end
    assert.is_true(high_ids.fish15Elite == true)

    -- 换成鱼塘(fishPond.water)：不会抽出虾池鱼种
    local pond_pool = GameCfg.Casting.Zones["fishPond.water"]
    local pond_id = FishCatch.select(pond_pool, 7, "worm", function() return 1 end)
    assert.are.equal("fishPond", GameCfg.Fish[pond_id].ZoneId)
  end)

  it("4-15 鱼饵字段为 0（任意/无饵）的行对任意鱼饵及空饵都可用", function()
    local pool = GameCfg.Casting.Zones["fishPond.water"]
    -- 无饵（nil）时只能匹配 Bait == 0 的行（如 tilapia、item7）
    local no_bait_id = FishCatch.select(pool, 1, nil, function() return 1 end)
    assert.is_not_nil(no_bait_id)
    assert.are.equal(0, GameCfg.Fish[no_bait_id].Bait)

    -- 任意其他区鱼饵（如 sausage）在鱼塘同样可以命中 Bait == 0 的行
    local other_bait_id = FishCatch.select(pool, 1, "sausage", function() return 1 end)
    assert.is_not_nil(other_bait_id)
    assert.are.equal(0, GameCfg.Fish[other_bait_id].Bait)
  end)

  it("4-16 每个钓鱼区都包含无饵 1 级竿保底候选，任意陌生饵与 1 级竿都不会空候选", function()
    local zones = {
      "fishPond.water", "shrimpPond.water", "crabLake.water",
      "forestIsland.water", "beachIsland.water", "reefIsland.water", "volcanoIsland.water",
    }
    for _, zone_key in ipairs(zones) do
      local pool = GameCfg.Casting.Zones[zone_key]
      assert.is_table(pool, "缺少钓鱼区配置: " .. zone_key)
      local picked = FishCatch.select(pool, 1, "nonexistent_bait", function() return 1 end)
      assert.is_not_nil(picked, "区 " .. zone_key .. " 出现空候选")
      assert.are.equal(0, GameCfg.Fish[picked].Bait)
      assert.are.equal(1, GameCfg.Fish[picked].RodLevel)
    end
  end)

  it("4-17 挂上首领饵时优先走首领判定：鱼竿等级满足要求在任意钓鱼区都出对应首领", function()
    -- 在 Z1 鱼塘（fishPond.water）挂火山岛首领饵 item126（核废料桶），1 级新手竿即可钓出哥斯拉
    cast_env = Host.new({ bait = "item126", bait_count = 1 })
    cast_env:cast()
    cast_env:hook()
    local state = cast_env:last_state()
    assert.are.equal("hooked", state.phase)
    assert.are.equal("fish56Boss", state.fishId)
    cast_env:dispose()

    -- 在 Z1 鱼塘挂虾池首领饵 item121（夜明珠），同样优先出小白龙
    cast_env = Host.new({ bait = "item121", bait_count = 1 })
    cast_env:cast()
    cast_env:hook()
    assert.are.equal("fish16Boss", cast_env:last_state().fishId)
  end)

  it("4-18 首领饵抛竿落水即消耗，脱钩或鱼逃跑均不返还", function()
    cast_env = Host.new({ bait = "duck", bait_count = 1 })
    assert.are.equal(1, cast_env.data:item_bar_item_count("duck"))

    cast_env:cast()
    assert.are.equal(0, cast_env.data:item_bar_item_count("duck"))
    cast_env:hook()
    assert.are.equal("alligatorGar", cast_env:last_state().fishId)

    -- 主动放弃/脱钩：首领饵不返还
    cast_env:advance(10.2)
    assert.are.equal("idle", cast_env:last_state().phase)
    assert.are.equal(0, cast_env.data:item_bar_item_count("duck"))
  end)

  it("4-19 个体倍率公式为 1 + random(0,100)/100，取值覆盖 1.00 到 2.00", function()
    assert.are.equal(1.00, FishCatch.multiplier(function(a, b)
      assert.are.equal(100, a); assert.are.equal(200, b); return a
    end))
    assert.are.equal(1.50, FishCatch.multiplier(function() return 150 end))
    assert.are.equal(2.00, FishCatch.multiplier(function(_, b) return b end))
  end)

  it("4-20 重量等于基础重量乘个体倍率，按两位小数舍入", function()
    local species = { BaseWeight = 1.25 }
    assert.are.equal(1.25, FishCatch.weight(species, 1.00))
    assert.are.equal(1.88, FishCatch.weight(species, 1.50))
    assert.are.equal(2.50, FishCatch.weight(species, 2.00))
    -- 边界浮点：0.1 * 1.15 = 0.115 应舍入为 0.12 而非 0.11
    assert.are.equal(0.12, FishCatch.weight({ BaseWeight = 0.1 }, 1.15))
  end)

  it("4-21 鱼获价格等于物品基础价乘个体倍率", function()
    local species = { BasePrice = 10 }
    assert.are.equal(10, FishCatch.price(species, 1.00))
    assert.are.equal(15, FishCatch.price(species, 1.50))
    assert.are.equal(20, FishCatch.price(species, 2.00))
  end)

  it("4-22 金币收益向下取整，重量两位小数舍入，烤制先乘完烤制倍率再取整", function()
    -- BasePrice = 3, mult = 1.33 -> 3 * 1.33 = 3.99 -> 向下取整为 3
    local species = { BasePrice = 3, BaseWeight = 0.33 }
    assert.are.equal(3, FishCatch.price(species, 1.33))
    -- 重量 0.33 * 1.33 = 0.4389 -> 两位小数舍入为 0.44
    assert.are.equal(0.44, FishCatch.weight(species, 1.33))
    -- 烤制倍率 1.5：先乘 3 * 1.33 * 1.5 = 5.985 -> 向下取整为 5（若先取整 3 * 1.5 = 4.5 -> 4 会损失 1 金币）
    assert.are.equal(5, FishCatch.cooked_price(species, 1.33, 1.5))
  end)

  it("4-23 两同奖金按投入物已确定的整数售价乘奖金倍数结算", function()
    eco_env = EconomyWorld.new()
    -- 极品罗非鱼 item7，BasePrice = 3，mult = 1.5 -> 确定整数售价 floor(3 * 1.5) = 4
    eco_env:give_premium("item7", 1.5)
    eco_env:persist_ready()
    eco_env.rolls = { 22, 22, 43 } -- 两同图案 1（鳄雀鳝，2 倍）
    assert.is_true(eco_env:lottery_draw(1, 1))
    local reply = eco_env:last_result("LotteryResult")
    assert.are.equal("pair", reply.outcome)
    assert.are.equal(4, reply.betValue)
    assert.are.equal(2, reply.multiplier)
    assert.are.equal(8, reply.coins)
    assert.are.equal(reply.coinBefore + 8, reply.coinAfter)
  end)

  it("4-24 普通与极品鱼放下后朝最近水区逃跑、每 3 秒重对准方向，碰水消失且无收益", function()
    escape_env = FishEscape.new()
    escape_env:set_up()
    local fish = escape_env:held_fish(nil, "tilapia", 1.2)
    -- 放到北岸（距鱼塘水面有一定距离）
    fish.carrier.body.Position = _G.Vector3.New(-11.75, 2, -25)
    escape_env.mgr:drop(escape_env.player)
    assert.are.equal(escape_env.mgr.State.escaping, fish.State)

    -- 完成落地弧线后立即对准最近水区并开始逃跑
    step_escape(escape_env, 0.4)
    assert.is_table(fish.heading)
    local first_turn = fish.turn_at
    assert.are.equal(GameCfg.FishUnit.TurnSec, 3)

    -- 推进 3 秒触发重新对准方向
    step_escape(escape_env, 3.0)
    assert.is_true(fish.turn_at > first_turn)

    -- 移入水域后下一帧即消失，不产生掉落或金币
    fish.carrier.body.Position = _G.Vector3.New(-11.75, 2, -10)
    step_escape(escape_env, 0.1)
    assert.is_nil(escape_env.mgr.Fish[fish.Id])
  end)

  it("4-25 精英与首领放下后进战斗、分别计时 180 秒与 300 秒，并在快照中输出逃跑倒计时数据", function()
    escape_env = FishEscape.new()
    escape_env:set_up()

    local elite = escape_env:held_fish(nil, "eel", 1.1)
    local t_elite = escape_env.now
    escape_env.mgr:drop(escape_env.player)
    assert.are.equal(escape_env.mgr.State.Combat, elite.State)
    assert.are.equal(180, GameCfg.Fish.eel.EscapeSec)
    assert.near(t_elite + 180, elite.flee_at, 1e-6)
    local elite_row = FishSnapshot.fish_row(elite)
    assert.are.equal(elite.flee_at, elite_row.flee_at)

    local boss = escape_env:held_fish(nil, "alligatorGar", 1.2)
    local t_boss = escape_env.now
    escape_env.mgr:drop(escape_env.player)
    assert.are.equal(escape_env.mgr.State.Combat, boss.State)
    assert.are.equal(300, GameCfg.Fish.alligatorGar.EscapeSec)
    assert.near(t_boss + 300, boss.flee_at, 1e-6)
    local boss_row = FishSnapshot.fish_row(boss)
    assert.are.equal(boss.flee_at, boss_row.flee_at)
  end)

  it("4-26 精英/首领战斗计时到期后进入直线逃跑：停止施法、遇墙转向，入水后消失", function()
    escape_env = FishEscape.new()
    escape_env:set_up()
    escape_env:prepare()
    escape_env.mgr.physics = escape_env.physics
    local elite = escape_env:held_fish(nil, "eel", 1.1)
    elite.carrier.body.Position = _G.Vector3.New(-11.75, 2, -25)
    escape_env.mgr:drop(escape_env.player)
    assert.are.equal(escape_env.mgr.State.Combat, elite.State)
    -- 模拟正在施法
    elite.Move = { Name = "discharge", strike_at = escape_env.now + 5 }

    -- 先完成落地弧线，再推进超过 180 秒到期
    step_escape(escape_env, 0.4)
    step_escape(escape_env, 181)
    assert.are.equal(escape_env.mgr.State.escaping, elite.State)
    assert.is_true(elite.straight_escape == true)
    assert.is_nil(elite.Move)
    assert.is_table(elite.heading)
    local heading_before_wall = { x = elite.heading.x, z = elite.heading.z }

    -- 前方放一堵实体墙：射线命中后转向（90 度旋转 (-hz, hx)）
    escape_env.hits = { { Instance = { Name = "Wall", CanCollide = true }, Distance = 0.5 } }
    step_escape(escape_env, 1 / GameCfg.FishUnit.RayHz + 0.05)
    assert.is_true(
      math.abs(elite.heading.x - heading_before_wall.x) > 1e-3
      or math.abs(elite.heading.z - heading_before_wall.z) > 1e-3
    )

    -- 清除墙体并入水后消失
    escape_env.hits = {}
    elite.carrier.body.Position = _G.Vector3.New(-11.75, 2, -10)
    step_escape(escape_env, 0.1)
    assert.is_nil(escape_env.mgr.Fish[elite.Id])
  end)

  it("4-28 一条鱼的个体倍率在钓起、丢弃、拾取全程不变，重量与售价不因换手而变化", function()
    local clock = SpokeClock.new(1000)
    local events, data_of, players = {}, {}, {}
    local function get_ev(name)
      events[name] = events[name] or {
        clients = {},
        OnServerEvent = signal(),
        FireClient = function(self, target, payload)
          self.clients[#self.clients + 1] = { player = target, value = payload }
        end,
        FireAllClients = function(self, payload)
          self.clients[#self.clients + 1] = { player = "all", value = payload }
        end,
      }
      return events[name]
    end
    local runtime = ServerRuntime.new({
      clock = clock,
      initial_now = 1000,
      remote = {
        get_re = function(_, name) return get_ev(name) end,
        check_recd = function() return false end,
      },
      player_data = { get_data_inst = function(_, p) return data_of[p.UserId] end },
      players = function() return players end,
      create_unit = function(_, props)
        local u = { Destroyed = false }
        for k, v in pairs(props or {}) do u[k] = v end
        function u:Destroy() self.Destroyed = true end
        return u
      end,
    })
    runtime:start()
    runtime:mark_started()

    local function join_player(uid)
      local p = {
        UserId = uid, Name = "p" .. uid, attrs = {},
        Character = { Position = { x = 0, y = 0, z = 0 }, Size = { y = 2 } },
        SetAttribute = function(self, k, v) self.attrs[k] = v end,
        GetAttribute = function(self, k) return self.attrs[k] end,
      }
      local d = PlayerData.new(p)
      d:init()
      d.load_state = "ready"
      d.Player = p
      players[#players + 1] = p
      data_of[uid] = d
      runtime:on_player_added(p)
      runtime:on_save_ready(p, d)
      return p, d
    end

    local p1, d1 = join_player(401)
    local p2, d2 = join_player(402)
    local mult = 1.67
    local expected_w = FishCatch.weight(GameCfg.Fish.tilapia, mult)
    local expected_p = FishCatch.price(GameCfg.Fish.tilapia, mult)

    -- 玩家 1 持有倍率 1.67 的罗非鱼，经 ItemBarAction 丢弃到地面
    local t1 = runtime:get_player_tree(p1.UserId)
    t1:set_item_bar({ [1] = { itemId = "tilapia", count = 1, containerId = ITEM_BAR, mult = mult } })
    events.ItemBarAction.OnServerEvent:Fire(p1, { action = "Drop", container = ITEM_BAR, index = 1 })

    -- 从 LootState 广播找到落地的这条罗非鱼并由玩家 2 拾取
    local loot_clients = events.LootState and events.LootState.clients or {}
    local last_loot = loot_clients[#loot_clients] and loot_clients[#loot_clients].value or {}
    local ground_id
    for _, row in pairs(last_loot.list or last_loot) do
      if type(row) == "table" and row.itemId == "tilapia" then ground_id = row.id or row.Id; break end
    end
    assert.is_not_nil(ground_id)
    events.ItemBarAction.OnServerEvent:Fire(p2, { action = "Pickup", value = ground_id })

    local t2 = runtime:get_player_tree(p2.UserId)
    local snap2 = t2:get_item_bar_snapshot()
    local picked
    for _, e in pairs(snap2.slots or {}) do
      if type(e) == "table" and e.itemId == "tilapia" then picked = e; break end
    end
    assert.is_not_nil(picked)
    assert.are.equal(mult, picked.mult)
    assert.are.equal(expected_w, FishCatch.weight(GameCfg.Fish.tilapia, picked.mult))
    assert.are.equal(expected_p, FishCatch.price(GameCfg.Fish.tilapia, picked.mult))

    runtime:shutdown()
  end)
end)
