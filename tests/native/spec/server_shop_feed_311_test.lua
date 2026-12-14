
local GameCfg = require("common.rules.game_cfg")
local InteractionPoints = require("server.host.interaction_points")
local Host = require("tests.support.server_runtime_host")

local vec = Host.vec

describe("服务端商店与钓鱼佬原子事务（#311）", function()
  local ctx

  local function join(id, target, before_ready)
    local center = target == "shop" and vec(0, 0, 0) or vec(100, 0, 0)
    return ctx.env:join_saved(Host.player(id, { x = center.x, y = center.y, z = center.z }), before_ready)
  end

  local function act(player, channel, payload)
    ctx.seq = (ctx.seq or 0) + 1
    payload.seq = payload.seq or ctx.seq
    ctx.env.remote:fire(channel, player, payload)
    ctx.env:drain()
    local results = player.results and player.results[channel == "ShopAction" and "ShopResult" or "InteractResult"]
    return results and results[#results] or nil
  end

  before_each(function()
    local anchors, anchor_positions, plays, snapshots = {}, {}, {}, {}
    for _, stand in ipairs(GameCfg.Shop.Stands) do
      anchor_positions[stand.AnchorName] = vec(0, 0, 0)
      anchors[stand.AnchorName] = { Name = stand.AnchorName, Position = vec(0, 0, 0) }
    end
    for _, npc in ipairs(GameCfg.Interact.Fishermen) do
      if npc.ModelName then
        anchors[npc.ModelName] = { Name = npc.ModelName, PlayAnimation = function(_, a) plays[#plays + 1] = a end }
      end
      for _, name in ipairs(npc.AnchorNames) do
        anchor_positions[name] = vec(100, 0, 0)
        anchors[name] = { Name = name, Position = vec(100, 0, 0), PlayAnimation = function(_, a) plays[#plays + 1] = a end }
      end
    end
    local old_zone_snapshot = InteractionPoints.zone_snapshot
    local zone_snapshot = { AnchorPositions = anchor_positions, Zones = {}, ready = true }
    InteractionPoints.zone_snapshot = zone_snapshot

    local env = Host.engine_env({
      now = 1000, use_runtime_clock = true, install_reutil = true, debug = { Enabled = false },
      find_first_child = function(_, child_name) return anchors[child_name] end,
      remote_opts = {
        on_client = function(name, player, payload)
          if name == "ItemBarState" then snapshots[player.UserId] = payload
          elseif name == "ShopResult" or name == "InteractResult" then
            player.results = player.results or {}
            player.results[name] = player.results[name] or {}
            player.results[name][#player.results[name] + 1] = payload
          end
        end,
      },
    })
    local runtime = env:mount_runtime({
      zone_snapshot = zone_snapshot,
      bind_shop_action = env.remote:bind("ShopAction"),
      bind_interact_action = env.remote:bind("InteractAction"),
    })
    ctx = {
      env = env, runtime = runtime, old_zone_snapshot = old_zone_snapshot,
      snapshots = snapshots, plays = plays,
    }
  end)

  after_each(function()
    if ctx then
      if ctx.env then ctx.env:restore() end
      InteractionPoints.zone_snapshot = ctx.old_zone_snapshot
    end
    ctx = nil
  end)

  it("购买鱼竿在同一批扣金币、发货并刷新库存快照", function()
    local player, data = join(31101, "shop", function(d) d:add_coin(20, nil, "test") end)
    local reply = act(player, "ShopAction", { action = "Buy", itemId = "starterRod" })
    assert.is_not_nil(reply)
    assert.is_true(reply.ok)
    assert.same(15, data.data.coin)
    assert.same(1, data:item_count("starterRod"))
    assert.same(15, ctx.snapshots[player.UserId].coin)
  end)

  it("扩容逐级落账并同步道具栏与背包容量", function()
    local player, data = join(31102, "shop", function(d) d:add_coin(100, nil, "test") end)
    local reply = act(player, "ShopAction", { action = "UpgradeStorage" })
    assert.is_not_nil(reply)
    assert.is_true(reply.ok)
    assert.same("UpgradeStorage", reply.action)
    assert.same(0, data.data.coin)
    assert.same(1, data.data.upgrade_level)
    assert.same(3, ctx.snapshots[player.UserId].slotCount)
    assert.same(10, ctx.snapshots[player.UserId].backpackCount)
  end)

  it("相同持久操作重放返回原结果且不重复扣款发货", function()
    local player, data = join(31103, "shop", function(d) d:add_coin(20, nil, "test") end)
    local request = { action = "Buy", itemId = "starterRod", seq = 9 }
    local first = act(player, "ShopAction", request)
    local replies = #player.results.ShopResult
    local replay = act(player, "ShopAction", request)
    assert.is_true(first.ok)
    assert.is_true(replay.ok)
    assert.same(first.operation.id, replay.operation.id)
    assert.same(15, data.data.coin)
    assert.same(1, data:item_count("starterRod"))
    assert.same(replies + 1, #player.results.ShopResult)
  end)

  it("喂食选中鱼获按个体倍率一次结算并同步库存", function()
    local player, data = join(31104, "fisherman", function(d)
      assert.is_true(d:add_item("bass", 1.99))
      assert.is_true(d:select_slot(1))
    end)
    local reply = act(player, "InteractAction", { target = "fisherman", action = "Feed" })
    assert.is_not_nil(reply)
    assert.is_true(reply.ok)
    assert.same(11, reply.coins)
    assert.same(11, data.data.coin)
    assert.is_nil(data.data.containers.itemBar[1])
    assert.is_nil(data.data.selected_slot)
    assert.same(11, ctx.snapshots[player.UserId].coin)
    assert.same({ GameCfg.Interact.Fisherman.EatAnimation }, ctx.plays)
  end)

  it("信物兑换与产物交付原子完成并使用交付释放的格位", function()
    local player, data = join(31105, "fisherman", function(d)
      assert.is_true(d:add_item("eelHead"))
      while d:add_item("tilapia") do end
      assert.is_true(d:select_slot(1))
    end)
    local reply = act(player, "InteractAction", { target = "fisherman", action = "Feed" })
    assert.is_not_nil(reply)
    assert.is_true(reply.ok)
    assert.same({ from = "eelHead", to = "duck" }, reply.exchange)
    assert.same(0, data:item_count("eelHead"))
    assert.same(1, data:item_count("duck"))
    assert.same("duck", data.data.containers.itemBar[1].itemId)
    assert.same(0, data.data.coin)
    assert.is_nil(data.data.selected_slot)
  end)

  it("旧交互管理器拆除后抢救仍经统一宿主按距离受理", function()
    local downed = join(31106, "fisherman")
    local rescuer = join(31107, "fisherman")
    rescuer.Character.Position.x = 102
    ctx.runtime.life:apply_hit(ctx.runtime.life:new_hit(nil, "fishAttack"), downed,
      GameCfg.Vitals.MaxHealth + 1)
    assert.same("downed", ctx.runtime.life:phase(downed))
    local reply = act(rescuer, "InteractAction", {
      target = GameCfg.Rescue.Target,
      action = GameCfg.Rescue.Action,
      targetUserId = downed.UserId,
    })
    assert.is_not_nil(reply)
    assert.is_true(reply.ok)
    assert.same("rescuing", ctx.runtime.life:phase(downed))
  end)
end)
