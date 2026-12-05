-- 条款 11 濒死、死亡与复活（A/B 级补齐）：docs/acceptance/11-downed-death-revive.md
local GameCfg = require("common.rules.game_cfg")
local LifeHost = require("tests.support.life_host")
local FishLift = require("tests.support.fish_lift")
local EconomyWorld = require("tests.support.economy_world")
local SaveStore = require("server.host.save_store")
local PlayerData = require("server.rules.player_data")
local ZoneMarkers = require("common.rules.zone_markers")

local function make_sync_save()
  local seen = {}
  return {
    resolve_request = function(_, player, _inst, action, seq)
      local key = tostring(player.UserId) .. ":" .. tostring(action) .. ":" .. tostring(seq)
      if seen[key] then return nil, "replay" end
      return { key = key, action = action, seq = seq }, "new"
    end,
    execute = function(_, _player, inst, op, mutator, on_done)
      local res, err = mutator(inst)
      if not res then
        if on_done then on_done(false, err) end
        return false, err
      end
      seen[op.key] = true
      if on_done then on_done(true, res) end
      return true
    end,
  }
end

local function last_event(host, name)
  local ev = host.events[name]
  if not ev or #ev.clients == 0 then return nil end
  return ev.clients[#ev.clients].value
end

describe("条款 11 濒死、死亡与免费虚弱复活（核心状态机）", function()
  local host, player, other, data, save, shop_calls

  before_each(function()
    save = make_sync_save()
    shop_calls = {}
    host = LifeHost.start({
      now = 100,
      save = save,
      platform = {
        shop_action = function(actor, payload)
          shop_calls[#shop_calls + 1] = { player = actor, payload = payload }
          return true
        end,
      },
    })
    player = LifeHost.player(1101, 0, 0)
    other = LifeHost.player(1102, 1, 0)
    data = host:add(player)
    host:add(other)
  end)

  after_each(function()
    host:shutdown()
  end)

  local function down_player()
    local tree = host:tree(player)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, GameCfg.Vitals.MaxHealth + 50))
    assert.equals("downed", tree.states.life_phase:now())
    return tree
  end

  it("11-02 濒死与死亡状态下玩家无法行动，移速为 0", function()
    local tree = down_player()
    local ctrl = player.Character.Controller
    assert.equals(0, ctrl.WalkSpeed)
    assert.is_false(tree.memos.can_act:now())
    for _, kind in ipairs({ "attack", "throw", "reel", "use_item" }) do
      assert.is_false(tree:request_action(kind))
    end

    host:advance(GameCfg.Survival.DownedSec)
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, ctrl.WalkSpeed)
    assert.is_false(tree.memos.can_act:now())
    for _, kind in ipairs({ "attack", "throw", "reel", "use_item" }) do
      assert.is_false(tree:request_action(kind))
    end
  end)

  it("11-04 / 11-10 濒死倒计时为 15 秒，15 秒内未解除则进入死亡", function()
    assert.equals(15, GameCfg.Survival.DownedSec)
    local tree = down_player()
    local state = last_event(host, "SurvivalState")
    assert.equals("downed", state.phase)
    assert.equals(100 + 15, state.endsAt)

    host:advance(14)
    assert.equals("downed", tree.states.life_phase:now())
    host:advance(1)
    assert.equals("dead", tree.states.life_phase:now())
    local dead_state = last_event(host, "SurvivalState")
    assert.equals("dead", dead_state.phase)
    assert.equals(115 + GameCfg.Survival.DeadSec, dead_state.endsAt)
  end)

  it("11-05 / 11-15 濒死与死亡期间饥饿消耗均暂停", function()
    local tree = host:tree(player)
    local initial_hunger = tree.states.hunger:now()
    host:advance(5)
    local after_alive = tree.states.hunger:now()
    assert.is_true(after_alive < initial_hunger, "存活期饥饿应随时间下降")

    down_player()
    local downed_hunger = tree.states.hunger:now()
    host:advance(14)
    assert.equals(downed_hunger, tree.states.hunger:now(), "濒死期间饥饿消耗必须暂停")

    host:advance(1)
    assert.equals("dead", tree.states.life_phase:now())
    host:advance(29)
    assert.equals(downed_hunger, tree.states.hunger:now(), "死亡期间饥饿消耗必须暂停")
  end)

  it("11-07 濒死玩家消耗一枚肾上腺素即解除濒死并恢复血量上限 10% 的血量", function()
    local adr_id = GameCfg.Survival.AdrenalineItemId
    assert.is_true(data:add_item(adr_id, 1))
    assert.equals(1, data:item_count(adr_id))
    local tree = down_player()

    assert.is_true(tree:handle_survival_action({ action = "UseAdrenaline", seq = 1 }, true))
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(0, data:item_count(adr_id))
    local expected_hp = math.floor(GameCfg.Vitals.MaxHealth * GameCfg.Survival.ReviveHealthPercent / 100)
    assert.equals(expected_hp, tree.states.health:now())
    assert.equals(expected_hp, player.Character.Controller.Health)
    assert.equals(0, tree:get_modifier_remaining("weak"), "肾上腺素抢救不附带虚弱")
    local reply = last_event(host, "SurvivalResult")
    assert.is_true(reply.ok)
    assert.equals("UseAdrenaline", reply.action)
  end)

  it("11-08 / 11-09 未持有肾上腺素时濒死界面提供地图商店入口，开关商店不打断 15 秒倒计时", function()
    local adr_id = GameCfg.Survival.AdrenalineItemId
    assert.equals(0, data:item_count(adr_id))
    local tree = down_player()
    host:advance(5)
    assert.equals("downed", tree.states.life_phase:now())

    assert.is_true(tree:handle_survival_action({ action = "UseAdrenaline", seq = 1 }, true))
    local reply = last_event(host, "SurvivalResult")
    assert.is_false(reply.ok)
    assert.equals("no-adrenaline", reply.reason)
    assert.equals(1, #shop_calls, "未持有肾上腺素时必须打开地图商店入口")
    assert.equals("OpenAdrenaline", shop_calls[1].payload.action)
    assert.is_nil(last_event(host, "SurvivalState").platformPending, "打开/关闭地图商店不得暂停濒死倒计时")

    -- 剩余 10 秒走完后立刻转死亡，原 15 秒倒计时未被重置或拉长
    host:advance(9)
    assert.equals("downed", tree.states.life_phase:now())
    host:advance(1)
    assert.equals("dead", tree.states.life_phase:now())
  end)

  it("11-11 / 11-12 / 11-13 / 11-14 死亡 30 秒免费复活经 Reborn 恢复 10% 血、保底 10% 饥饿与 60 秒半速虚弱", function()
    assert.equals(30, GameCfg.Survival.DeadSec)
    assert.equals(60, GameCfg.Survival.WeakSec)
    local tree = host:tree(player)
    local ctrl = player.Character.Controller
    local base_speed = ctrl.WalkSpeed
    tree.states.hunger:set(0)
    down_player()
    host:advance(GameCfg.Survival.DownedSec)
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, ctrl.reborns)

    host:advance(29)
    assert.equals("dead", tree.states.life_phase:now())
    host:advance(1)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(1, ctrl.reborns, "免费复活必须经 Reborn 从重生点复活")

    local expected_hp = math.floor(GameCfg.Vitals.MaxHealth * 10 / 100)
    local expected_hunger = math.floor(GameCfg.Vitals.MaxHunger * 10 / 100)
    assert.equals(expected_hp, tree.states.health:now())
    assert.equals(expected_hp, ctrl.Health)
    assert.equals(expected_hunger, tree.states.hunger:now())
    assert.equals(60, math.ceil(tree:get_modifier_remaining("weak")))
    assert.equals(base_speed * GameCfg.Survival.WeakSpeedScale, ctrl.WalkSpeed)

    -- 补饱饥饿后推进 60 秒，验证虚弱到期且移速恢复（避免保底 10% 饥饿在 60 秒内饿死）
    tree.states.hunger:set(GameCfg.Vitals.MaxHunger)
    host:advance(60)
    assert.equals(0, tree:get_modifier_remaining("weak"))
    assert.equals(base_speed, ctrl.WalkSpeed)

    -- 饥饿高于 10% 时免费复活保留原饥饿，不被拉低
    tree.states.hunger:set(70)
    down_player()
    host:advance(GameCfg.Survival.DownedSec + GameCfg.Survival.DeadSec)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(70, tree.states.hunger:now())
  end)

  it("11-16 死亡不清空库存，也不清除武器升级与药水成长", function()
    local adr_id = GameCfg.Survival.AdrenalineItemId
    local p = LifeHost.player(1116, 0, 0)
    local d = PlayerData.new(p)
    d:init()
    assert.is_true(d:add_item(adr_id))
    assert.is_true(d:add_item(adr_id))
    assert.is_true(d:add_coin(500, nil, "test"))
    d.data.upgrades = d.data.upgrades or {}
    d.data.upgrades["51"] = true
    host:add(p, d)
    local tree = host:tree(p)
    tree.states.potion_big_count:set(2)
    local PlayerLife = require("server.gameplay.player_tree.life")
    local grown_cap = PlayerLife.max_health(tree)
    assert.is_true(grown_cap > GameCfg.Vitals.MaxHealth)

    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), p, grown_cap + 50))
    assert.equals("downed", tree.states.life_phase:now())
    host:advance(GameCfg.Survival.DownedSec + GameCfg.Survival.DeadSec)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(2, d:item_count(adr_id))
    assert.equals(500, d.data.coin)
    assert.is_true(d.data.upgrades["51"])
    assert.equals(2, tree.states.potion_big_count:now())
    assert.equals(math.floor(grown_cap * 10 / 100), tree.states.health:now())
  end)

  it("11-17 死亡时正在进行的钓鱼流程终止", function()
    local tree = host:tree(player)
    local fishing = tree.fishing
    assert.is_not_nil(fishing)
    fishing.session = {
      phase = "cast",
      rodId = "item100",
      baitId = "item200",
      startedAt = host.clock.now(),
    }
    fishing:set_fishing_state(true)
    assert.is_true(tree.states.is_fishing:now())

    down_player()
    assert.is_false(tree.states.is_fishing:now())
    assert.is_true(fishing.session == nil or fishing.session.phase == "unhooked")
    host:advance(GameCfg.Survival.DownedSec)
    assert.equals("dead", tree.states.life_phase:now())
    assert.is_nil(fishing.session)
    assert.is_false(tree.states.is_fishing:now())
  end)
end)

describe("条款 11 死亡放鱼、离线恢复、安全落点与平台结算", function()
  it("11-18 死亡时已举起的鱼通过既有放下入口处理，不凭空消失", function()
    local env = FishLift.new()
    env:set_up()
    local ok, err = pcall(function()
      local fish = env:land(env.player, "bass", 1.2)
      assert.is_not_nil(fish)
      fish.carrier.body.OnLiftedBegin:Fire(env.player.Character)
      assert.equals(env.mgr.State.held, fish.State)
      assert.equals(fish, env.mgr:get_held(env.player))

      env.player.Character.Controller.Died:Fire()
      assert.is_nil(env.mgr:get_held(env.player), "死亡后玩家不得继续举鱼")
      assert.equals(fish, env.mgr.Fish[fish.Id], "鱼必须按放下入口落场保留，不得凭空消失")
      assert.equals(env.mgr.State.escaping, fish.State)
    end)
    env:tear_down()
    if not ok then error(err, 0) end
  end)

  it("11-23 / 11-24 肾上腺素仅在地图商店以 1 金豆 1 个、4 金豆 5 个出售，金币商店不售卖", function()
    local adr_id = GameCfg.Survival.AdrenalineItemId
    for _, row in ipairs(GameCfg.Shop.Goods) do
      assert.is_not_equal(adr_id, row.ItemId, "金币商店不得出售肾上腺素：" .. tostring(row.Number))
    end

    local world = EconomyWorld.new()
    local ok, err = pcall(function()
      GameCfg.Debug = { Enabled = true }
      GameCfg.Platform.Placeholder.Enabled = true
      assert.is_true(world:platform_action({ action = "OpenAdrenaline" }))
      local reply = world:last_result("PlatformResult")
      assert.is_true(reply.ok)
      assert.equals("AdrenalineShop", reply.action)
      assert.equals(2, #reply.offers)
      assert.same({ key = "adrenaline1", beans = 1, count = 1, name = GameCfg.Platform.Goods.adrenaline1.name }, reply.offers[1])
      assert.same({ key = "adrenaline5", beans = 4, count = 5, name = GameCfg.Platform.Goods.adrenaline5.name }, reply.offers[2])
    end)
    world:tear_down()
    if not ok then error(err, 0) end
  end)

  it("11-25 / 11-27 濒死或死亡退出重登按 10% 血原地虚弱复活；虚弱退出重登延续剩余时长", function()
    local save = make_sync_save()
    local host = LifeHost.start({ now = 200, save = save })
    local ok, err = pcall(function()
      -- 1. 濒死退出 -> 下次上线原地 10% 血 + 60 秒虚弱，不经 Reborn
      local p1 = LifeHost.player(1125, 12, 34)
      local d1 = host:add(p1)
      local t1 = host:tree(p1)
      assert.is_true(t1:apply_hit(t1:new_hit(nil, "fishAttack"), p1, GameCfg.Vitals.MaxHealth + 20))
      assert.equals("downed", t1.states.life_phase:now())
      host:remove(p1)
      assert.is_true(d1.extra.survival.downed)

      local p1_re = LifeHost.player(1125, 12, 34)
      host:add(p1_re, d1)
      local t1_re = host:tree(p1_re)
      assert.equals("alive", t1_re.states.life_phase:now())
      assert.equals(0, p1_re.Character.Controller.reborns, "重登恢复应原地复活，不经 Reborn")
      assert.equals(math.floor(GameCfg.Vitals.MaxHealth * 10 / 100), t1_re.states.health:now())
      assert.equals(60, math.ceil(t1_re:get_modifier_remaining("weak")))

      -- 2. 虚弱状态推进 25 秒后退出 -> 存档记录剩余 35 秒，下次上线继续 35 秒而不是重置 60 秒
      host:advance(25)
      host:remove(p1_re)
      assert.equals(35, d1.extra.survival.weakRemaining)

      local p1_weak = LifeHost.player(1125, 12, 34)
      host:add(p1_weak, d1)
      local t1_weak = host:tree(p1_weak)
      assert.equals("alive", t1_weak.states.life_phase:now())
      assert.equals(35, math.ceil(t1_weak:get_modifier_remaining("weak")))
      host:advance(35)
      assert.equals(0, t1_weak:get_modifier_remaining("weak"))

      -- 3. 死亡状态退出 -> 下次上线同样原地 10% 血 + 虚弱
      local p2 = LifeHost.player(1126, 20, 40)
      local d2 = host:add(p2)
      local t2 = host:tree(p2)
      assert.is_true(t2:apply_hit(t2:new_hit(nil, "fishAttack"), p2, GameCfg.Vitals.MaxHealth + 20))
      host:advance(GameCfg.Survival.DownedSec)
      assert.equals("dead", t2.states.life_phase:now())
      host:remove(p2)
      assert.is_true(d2.extra.survival.dead)

      local p2_re = LifeHost.player(1126, 20, 40)
      host:add(p2_re, d2)
      local t2_re = host:tree(p2_re)
      assert.equals("alive", t2_re.states.life_phase:now())
      assert.equals(0, p2_re.Character.Controller.reborns)
      assert.equals(math.floor(GameCfg.Vitals.MaxHealth * 10 / 100), t2_re.states.health:now())
      assert.is_true(t2_re:get_modifier_remaining("weak") > 0)
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("11-26 下次上线复活前执行安全落点校验，落点非法时先移到安全位置", function()
    local saved_v3 = rawget(_G, "Vector3")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    local ok, err = pcall(function()
      local snapshot = ZoneMarkers.resolve_baked()
      local scene = GameCfg.zone_scene("forestIsland", snapshot)
      assert.is_table(scene)
      assert.is_table(scene.SafeSpot)

      local p = LifeHost.player(1127, 99999, 99999)
      local d = PlayerData.new(p, nil, { zone_snapshot = snapshot })
      d:init()
      d.data.Zone = "forestIsland"
      d.extra.travel.safeSpot = { x = 99999, y = 0, z = 99999 }

      local moved_to = nil
      p.Character.SetPosition = function(ch, pos)
        ch.Position = pos
        moved_to = pos
      end
      local session = { token = 1 }
      local fake_host = {
        zone_snapshot = snapshot,
        sessions = { [p.UserId] = session },
        is_current = function() return true end,
      }
      SaveStore.restore_landing(fake_host, p.UserId, p, d, session)
      assert.is_not_nil(moved_to, "落点非法时必须先将角色传送回安全落点")
      assert.equals(scene.SafeSpot.x, moved_to.x)
      assert.equals(scene.SafeSpot.y, moved_to.y)
      assert.equals(scene.SafeSpot.z, moved_to.z)

      -- 落点合法时不强行传送
      moved_to = nil
      local _, corrected = d:resolve_safe_spot(snapshot)
      assert.is_false(corrected)
      SaveStore.restore_landing(fake_host, p.UserId, p, d, session)
      assert.is_nil(moved_to, "落点合法时应保持原地")
    end)
    _G.Vector3 = saved_v3
    if not ok then error(err, 0) end
  end)

  it("11-33 支付成功但回调迟到时不卡死亡界面，超时后按已支付结果补一次满血复活且不重复扣费", function()
    local captured_cb, purchase_calls = nil, 0
    local host = LifeHost.start({
      now = 300,
      platform = {
        purchase = function(_, _player, goods_key, _purpose, on_result)
          purchase_calls = purchase_calls + 1
          assert.equals("reviveFull", goods_key)
          captured_cb = on_result
          return true
        end,
      },
    })
    local ok, err = pcall(function()
      local p = LifeHost.player(1133, 0, 0)
      host:add(p)
      local tree = host:tree(p)
      assert.is_true(tree:apply_hit(tree:new_hit(nil, "fishAttack"), p, GameCfg.Vitals.MaxHealth + 20))
      host:advance(GameCfg.Survival.DownedSec)
      assert.equals("dead", tree.states.life_phase:now())

      assert.is_true(tree:handle_survival_action({ action = "FullRevive", mode = "goods", seq = 1 }, true))
      assert.equals(1, purchase_calls)
      assert.is_function(captured_cb)
      assert.is_true(tree.states.platform_pending:now())

      -- 先超时：解除界面阻塞、恢复倒计时，玩家不卡死
      host:advance(GameCfg.Platform.FlowTimeoutSec)
      captured_cb("timeout")
      assert.is_false(tree.states.platform_pending:now())
      assert.equals("dead", tree.states.life_phase:now())
      local timeout_reply = last_event(host, "SurvivalResult")
      assert.is_false(timeout_reply.ok)
      assert.equals("timeout", timeout_reply.reason)

      -- 随后平台迟到回调已支付成功：补一次满血复活，且不重复扣费
      captured_cb("success")
      assert.equals("alive", tree.states.life_phase:now())
      assert.equals(GameCfg.Vitals.MaxHealth, tree.states.health:now())
      assert.equals(GameCfg.Vitals.MaxHealth, p.Character.Controller.Health)
      assert.equals(0, tree:get_modifier_remaining("weak"))
      assert.equals(1, purchase_calls, "迟到回调补发不得重复发起扣费")
      local late_reply = last_event(host, "SurvivalResult")
      assert.is_true(late_reply.ok)
      assert.equals("FullRevive", late_reply.action)

      -- 再次重复迟到回调不得二次结算
      local count_before = #host.events.SurvivalResult.clients
      captured_cb("success")
      assert.equals(count_before, #host.events.SurvivalResult.clients)
    end)
    host:shutdown()
    if not ok then error(err, 0) end
  end)

  it("11-39 5 金豆满血复活与肾上腺素购买在占位支付通道下走通对称结算，失败时两边不动且不发真实权益", function()
    local world = EconomyWorld.new()
    local ok, err = pcall(function()
      GameCfg.Debug = { Enabled = true }
      GameCfg.Platform.Placeholder.Enabled = true
      local adr_id = GameCfg.Survival.AdrenalineItemId

      -- 1. 肾上腺素购买（失败/取消路径）：两边都不动
      local before_adr = world.data:item_count(adr_id)
      local before_coin = world.data.data.coin
      assert.is_true(world:platform_action({ action = "Purchase", goods = "adrenaline1", seq = 1 }))
      local opened_adr = world:last_result("PlatformResult")
      assert.equals("PlaceholderFlow", opened_adr.action)
      assert.equals(1, opened_adr.beans)
      assert.is_truthy((opened_adr.notice or ""):find("不发放真实付费权益", 1, true))
      world:resolve_platform("fail")
      assert.equals(before_adr, world.data:item_count(adr_id), "失败不得发肾上腺素")
      assert.equals(before_coin, world.data.data.coin)

      -- 2. 肾上腺素购买（成功路径）：占位通道扣费声明与发奖对称结算
      assert.is_true(world:platform_action({ action = "Purchase", goods = "adrenaline5", seq = 2 }))
      local opened_5 = world:last_result("PlatformResult")
      assert.equals("PlaceholderFlow", opened_5.action)
      assert.equals(4, opened_5.beans)
      world:resolve_platform("success")
      local granted = world:last_result("PlatformResult")
      assert.is_true(granted.ok)
      assert.equals("Grant", granted.action)
      assert.equals(5, granted.granted)
      assert.equals(before_adr + 5, world.data:item_count(adr_id))
      assert.equals(before_coin, world.data.data.coin, "金豆购买不扣金币")

      -- 3. 5 金豆满血复活占位通道：声明 5 金豆且不发真实付费权益，失败/成功对称
      local revive_outcomes = {}
      assert.is_true(world.platform:purchase(world.player, "reviveFull", "revive", function(outcome)
        revive_outcomes[#revive_outcomes + 1] = outcome
      end))
      local opened_revive = world:last_result("PlatformResult")
      assert.equals("PlaceholderFlow", opened_revive.action)
      assert.equals(5, opened_revive.beans)
      assert.is_truthy((opened_revive.notice or ""):find("不发放真实付费权益", 1, true))
      world:resolve_platform("fail")
      assert.equals("fail", revive_outcomes[1])
      assert.equals(before_adr + 5, world.data:item_count(adr_id))

      assert.is_true(world.platform:purchase(world.player, "reviveFull", "revive", function(outcome)
        revive_outcomes[#revive_outcomes + 1] = outcome
      end))
      world:resolve_platform("success")
      assert.equals("success", revive_outcomes[2])
      assert.equals(before_adr + 5, world.data:item_count(adr_id), "满血复活占位成功不发放额外平台物品")
    end)
    world:tear_down()
    if not ok then error(err, 0) end
  end)
end)
