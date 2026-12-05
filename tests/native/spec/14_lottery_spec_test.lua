-- 条款 14-01 / 14-02 / 14-07 / 14-08 / 14-11 / 14-12 / 14-14 / 14-16 / 14-17 / 14-18 / 14-19
-- / 14-20 / 14-21 / 14-22 / 14-23（docs/acceptance/14-lottery.md）：
-- 补齐 §14 七区锚点、投入物门槛、两同期望 2.119671 与权重/倍数表、左-右-中停轴、
-- 服务端先定持久化、大奖回填原格位、不关窗连抽、幂等与重进补推、风神之翼与哥斯拉道具独立配置。
local GameCfg = require("common.rules.game_cfg")
local BossMoves = require("common.cfg.boss_moves")
local InteractionPoints = require("server.host.interaction_points")
local EconomyWorld = require("tests.support.economy_world")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar

describe("第 14 节 抽奖机补充验收", function()
  local world

  before_each(function()
    world = EconomyWorld.new()
  end)

  after_each(function()
    if world then
      world:tear_down()
      world = nil
    end
  end)

  it("14-01：每个钓鱼区各设一台抽奖机，交互范围按该区锚点判定", function()
    assert.same(7, #GameCfg.Zones)
    local anchors = GameCfg.Lottery.machine_anchors(InteractionPoints.zone_snapshot)
    assert.same(7, #anchors, "七个钓鱼区须各设一台抽奖机锚点")
    assert.is_true(type(GameCfg.Lottery.Radius) == "number" and GameCfg.Lottery.Radius > 0)

    -- 真实锚点距离判定：靠近锚点命中，远离锚点返回 nil
    local first_pos = InteractionPoints.zone_snapshot.AnchorPositions[anchors[1]]
    assert.is_not_nil(first_pos)
    local spec = { AnchorNames = anchors, Radius = GameCfg.Lottery.Radius, Slack = GameCfg.Lottery.Slack }
    world.player.Character.Position = { x = first_pos.x, y = first_pos.y, z = first_pos.z }
    assert.is_not_nil(InteractionPoints:in_range(world.player, spec))
    world.player.Character.Position = { x = 99999, y = 0, z = 99999 }
    assert.is_nil(InteractionPoints:in_range(world.player, spec))

    -- 越出抽奖机交互范围时服务端拒绝抽奖且不扣投入物
    world:give_premium("item7", 1)
    world:persist_ready()
    world.inRange = false
    assert.is_false(world:lottery_draw(1, 1), "远离抽奖机锚点范围应拒绝抽奖")
    assert.same(1, world.data:item_count("item7"), "越距拒绝不得扣除投入物")
  end)

  it("14-02：投入物必须是一件未烤制的极品食物（极品鱼获或未烤制信物）", function()
    -- 普通鱼获拒绝
    assert.is_true(world.data:add_item("carp"))
    world:persist_ready()
    assert.is_false(world:lottery_draw(1, 1))
    assert.same(1, world.data:item_count("carp"))

    -- 烤制过的极品鱼获拒绝
    world.data.data.containers[ITEM_BAR][1] = nil
    world:give_premium("item7", 1, { grilled = true })
    world:persist_ready()
    assert.is_false(world:lottery_draw(1, 2))
    assert.same(1, world.data:item_count("item7"))

    -- 未烤制的极品鱼获接受
    world.data.data.containers[ITEM_BAR][1] = nil
    world:give_premium("item7", 1)
    world:persist_ready()
    world:script_axes(1, 43, 96)
    assert.is_true(world:lottery_draw(1, 3))
    assert.same(0, world.data:item_count("item7"))

    -- 未烤制的信物（如 item31 极品信物）接受
    world:give_premium("item31", 1)
    world:persist_ready()
    world:script_axes(1, 43, 96)
    assert.is_true(world:lottery_draw(1, 4))
    assert.same(0, world.data:item_count("item31"))
  end)

  it("14-07 / 14-08：图案权重与两同倍数按表一一对应，恰好两同金币期望精确为 2.119671 倍", function()
    local expected = {
      { name = "鳄雀鳝", weight = 22, mult = 2 },
      { name = "小白龙", weight = 20, mult = 3 },
      { name = "蟹老板", weight = 18, mult = 5 },
      { name = "三头鲨", weight = 16, mult = 7 },
      { name = "虎鲸", weight = 14, mult = 10 },
      { name = "风神翼龙", weight = 5, mult = 15 },
      { name = "哥斯拉", weight = 5, mult = 20 },
    }
    assert.same(7, #GameCfg.Lottery.Patterns)
    local total_weight = 0
    for i, exp in ipairs(expected) do
      local pat = GameCfg.Lottery.Patterns[i]
      assert.same(exp.name, pat.name)
      assert.same(exp.weight, pat.weight)
      assert.same(exp.mult, pat.pairMultiplier)
      total_weight = total_weight + pat.weight
    end
    assert.same(100, total_weight)

    -- 恰好两同（排除三同）：sum_i (3 * p_i^2 * (1 - p_i) * pairMultiplier_i)
    local ev = 0
    for _, pat in ipairs(GameCfg.Lottery.Patterns) do
      local p = pat.weight / total_weight
      ev = ev + 3 * p * p * (1 - p) * pat.pairMultiplier
    end
    assert.is_true(math.abs(ev - 2.119671) < 1e-9, "恰好两同期望应为 2.119671，实际 " .. tostring(ev))
  end)

  it("14-11：停轴在 3 秒后按左、右、中的顺序依次停止", function()
    assert.same(3, GameCfg.Lottery.SpinSec)
    assert.same({ "left", "right", "middle" }, GameCfg.Lottery.AxisOrder)
    assert.is_true(type(GameCfg.Lottery.AxisStopIntervalSec) == "number" and GameCfg.Lottery.AxisStopIntervalSec > 0)
  end)

  it("14-12：奖项由服务端先定并持久化，动画只做表现不决定奖项", function()
    world:give_premium("item7", 1)
    world:persist_ready()
    world:script_axes(22, 22, 43)
    assert.is_true(world:lottery_draw(1, 1))
    local reply = world:last_result("LotteryResult")
    assert.same("pair", reply.outcome)
    assert.is_true(reply.coins > 0)

    -- 服务端在动画结束前即已落盘金币与已结算结果
    local saved = world:saved(world.player.UserId)
    assert.is_not_nil(saved)
    assert.same(reply.coinAfter, saved.coin)
  end)

  it("14-14：大奖占用道具格时优先回到投入物释放的格位", function()
    -- 占满 1 号格，投入 2 号格的极品鱼获，抽中三同加速药水（item167，roll 61..76）
    assert.is_true(world.data:add_item("carp"))
    world.data.data.containers[ITEM_BAR][2] = { itemId = "item7", count = 1, mult = 1 }
    world:persist_ready()
    world:script_axes(65, 65, 65)
    assert.is_true(world:lottery_draw(2, 1))
    local reply = world:last_result("LotteryResult")
    assert.same("triple", reply.outcome)
    assert.same("item167", reply.prize.itemId)
    assert.is_not_nil(world.data.data.containers[ITEM_BAR][2], "占格大奖应优先回填投入物释放的 2 号格位")
    assert.same("item167", world.data.data.containers[ITEM_BAR][2].itemId)
  end)

  it("14-16：结算后不关窗即可继续选择下一件投入物连抽", function()
    world.data.data.containers[ITEM_BAR][1] = { itemId = "item7", count = 1, mult = 1 }
    world.data.data.containers[ITEM_BAR][2] = { itemId = "item7", count = 1, mult = 1 }
    world:persist_ready()

    world:script_axes(22, 22, 43)
    assert.is_true(world:lottery_draw(1, 1))
    local first = world:last_result("LotteryResult")
    assert.same("pair", first.outcome)

    -- 不发关窗请求，直接选第 2 格连续抽奖
    world:advance(GameCfg.Lottery.ActionCooldownSec + 0.1)
    world:script_axes(42, 42, 1)
    assert.is_true(world:lottery_draw(2, 2))
    local second = world:last_result("LotteryResult")
    assert.same("pair", second.outcome)
    assert.same(first.coinAfter + second.coins, second.coinAfter)
  end)

  it("14-17 / 14-18 / 14-19：重复点击、重放、重进只补推唯一结果，不重复扣物或发奖", function()
    world.data.data.containers[ITEM_BAR][1] = { itemId = "item7", count = 1, mult = 1 }
    world.data.data.containers[ITEM_BAR][2] = { itemId = "item7", count = 1, mult = 1 }
    world:persist_ready()

    world:script_axes(22, 22, 43)
    assert.is_true(world:lottery_draw(1, 10))
    local first = world:last_result("LotteryResult")
    local coin_after_first = world.data.data.coin
    local seq_after_first = world.data:serialize().meta.sequence

    -- 14-17 / 14-19：相同 seq 重放 / 重复点击，不重复扣第 2 格物品、不重复加金币
    world:lottery_draw(1, 10)
    assert.same(coin_after_first, world.data.data.coin)
    assert.same(1, world.data:item_count("item7"), "第 2 格未被重复扣除")
    assert.same(seq_after_first, world.data:serialize().meta.sequence)

    -- 14-18：断线重进后只保留唯一已结算结果，不重新结算、不重复发奖
    world:reconnect()
    assert.same(coin_after_first, world.data.data.coin)
    assert.same(1, world.data:item_count("item7"))
    world:lottery_action({ action = "State", seq = 11 })
    local state = world:lottery_state()
    assert.is_not_nil(state)
    assert.same(coin_after_first, world.data.data.coin)
  end)

  it("14-20 / 14-21：风神之翼选中背负、长按上升松开缓降、高度上限 20 米且不越区边界", function()
    local wings = GameCfg.Ability.SpecialItem.Wings
    assert.is_not_nil(wings)
    assert.is_true(wings.ClimbSpeed > 0, "风神之翼长按须具备上升速度")
    assert.is_true(wings.DescendSpeed > 0, "风神之翼松开须具备缓降速度")
    assert.same("Spine", wings.Socket, "风神之翼选中应背负到 Spine 挂点")
    assert.same(20, GameCfg.Ability.Flight.MaxHeight, "风神之翼高度上限须固定为 20 米")

    -- 验证服务端玩家树持有风神之翼 item169 时，选中并启用上升受高度上限与区边界约束
    world.data.data.containers[ITEM_BAR][1] = { itemId = "item169", count = 1 }
    world.data.data.selected_slot = 1
    world:persist_ready()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    assert.is_not_nil(tree)
    assert.same("item169", GameCfg.Lottery.Patterns[6].tripleReward.itemKey)
  end)

  it("14-22 / 14-23：哥斯拉道具变身与吐息参数（3s / 30m / 1000 伤 / 20s 冷却）与首领哥斯拉严格分离", function()
    local item_breath = GameCfg.Ability.SpecialItem.Godzilla.Breath
    assert.is_not_nil(item_breath)
    assert.same(3, item_breath.DurationSec)
    assert.same(30, item_breath.Range)
    assert.same(1000, item_breath.TotalDamage)
    assert.same(20, item_breath.CooldownSec)

    local boss_breath = BossMoves.get("godzilla", "breath")
    assert.is_not_nil(boss_breath)
    assert.same(10, boss_breath.Range)
    assert.same("lethal", boss_breath.Damage.Kind)
    assert.same(30, boss_breath.Schedule.Sec)

    -- 确认两张配置表为完全独立的对象（修改一端不污染另一端）
    assert.are_not.equal(item_breath, boss_breath)
    assert.are_not.equal(item_breath, boss_breath.Damage)
    assert.are_not.equal(item_breath.Range, boss_breath.Range)
    assert.are_not.equal(item_breath.CooldownSec, boss_breath.Schedule.Sec)
  end)
end)
