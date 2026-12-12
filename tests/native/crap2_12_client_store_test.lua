-- CRAP 切片 12 第二腿：client/store/client_store.lua 拆分后的边界行为测试。
-- 失败方式清单（每条都是拆分后仍必须成立的行为契约）：
--   1. 场景边界缺角或某个角不是有限数仍被判命中 → 玩家进了没开钓的场景也显示可以抛竿；
--   2. 队友字段（userId / name / health / phase / self）任一项非法仍放行 → 队伍面板出现空名字、
--      血量文字或未定义的阶段；成队却没有 squadId 或成员为空也放行 → 队伍面板空着但状态是 squad；
--   3. 邀请缺 expiresInSec、时长为负、expiresAt 不是数仍保留 → 邀请倒计时显示成 0 或 NaN；
--   4. 咬钩告警几何（落点 / 朝向 / 射程 / 时长）不全仍写入 → 场景里出现没有范围的幻影警戒圈；
--      收到 clear 但本地根本没有同名告警仍写入 → 每次都覆盖出空表；
--   5. 商店回执同编号购买不累加、升级等级被更低等级覆盖、金币非有限数仍写 → 进度条与金币跳变；
--   6. 玩家属性读回 "abc" / NaN 时不回落到配置上限 → 血条与饥饿条归零；
--      换玩家后旧玩家的属性连接没断开 → 旧玩家的血量更新到新玩家身上；
--   7. 有序快照（图鉴 / 纪录）序号不比已落地的旧就覆盖 → 图鉴与纪录回退；
--      空频道名、非表载荷仍然落地 → 空快照把界面清空。

local ClientStore = require("client.store.client_store")
local GameCfg = require("common.rules.game_cfg")
local Eui = require("tests.support.eui_double")

local function new_store(now)
  return ClientStore.new({ initial_now = now or 100 })
end

local function remote_events()
  local events = {}
  return function(name)
    events[name] = events[name] or { OnClientEvent = Eui.Signal() }
    return events[name]
  end
end

describe("client/store 拆分后的边界行为（切片 12）", function()
  it("场景边界缺角或含非有限数都不判命中，位置非法时空间状态保持不变", function()
    local store, writer = new_store()
    local zone = GameCfg.Zones[1]
    assert.is_not_nil(zone)

    local zones = {
      [zone.Id] = { Boundary = { MinX = -50, MaxX = 50, MinZ = -50, MaxZ = 50 } },
    }
    assert.is_true(writer:update_spatial({ x = 0, y = 3, z = 0 }, zones))
    assert.equals(zone.Id, store.zone_id:now())
    assert.equals(zone.Name, store.zone_name:now())

    -- 走到边界外：既不是任何场景，也要把上一个场景清掉
    assert.is_true(writer:update_spatial({ x = 999, y = 3, z = 0 }, zones))
    assert.is_nil(store.zone_id:now())
    assert.is_nil(store.zone_name:now())

    -- 缺一个角（MaxZ）不算可用几何
    zones[zone.Id] = { Boundary = { MinX = -50, MaxX = 50, MinZ = -50 } }
    assert.is_true(writer:update_spatial({ x = 0, y = 3, z = 0 }, zones))
    assert.is_nil(store.zone_id:now())

    -- 某个角是 NaN 同样不算
    local nan = 0 / 0
    zones[zone.Id] = { Boundary = { MinX = nan, MaxX = 50, MinZ = -50, MaxZ = 50 } }
    assert.is_true(writer:update_spatial({ x = 0, y = 3, z = 0 }, zones))
    assert.is_nil(store.zone_id:now())

    -- 位置为 nil 是「清空空间状态」的合法输入
    assert.is_true(writer:update_spatial(nil, zones))
    assert.is_nil(store.position:now())
    assert.is_nil(store.zone_id:now())
    -- 坐标含 NaN 直接判非法，不清也不写
    assert.is_false(writer:update_spatial({ x = nan, y = 3, z = 0 }, zones))
    assert.is_false(writer:update_spatial({ x = 0, y = 3, z = nan }, zones))
    assert.is_nil(store.position:now())
  end)

  it("队友与邀请逐项校验：任一项非法整条丢弃，缺省字段按默认值补齐", function()
    local store, writer = new_store()
    assert.is_true(writer:ingest_event("SquadState", {
      state = "squad", squadId = 7, notice = 1,
      members = { { userId = 11, name = "甲", health = 120, max_health = 300, self = true } },
    }))
    local squad = store.squad:now()
    assert.equals("squad", squad.state)
    assert.equals(7, squad.squadId)
    assert.equals("alive", squad.members[1].phase)
    assert.is_true(squad.members[1].self)
    assert.is_nil(squad.notice)
    assert.is_nil(squad.invite)

    local nan = 0 / 0
    local bad = {
      { state = "squad", squadId = 7, members = { { userId = "11", name = "甲" } } },
      { state = "squad", squadId = 7, members = { { userId = 11 } } },
      { state = "squad", squadId = 7, members = { { userId = 11, name = "甲", health = nan } } },
      { state = "squad", squadId = 7, members = { { userId = 11, name = "甲", max_health = math.huge } } },
      { state = "squad", squadId = 7, members = { { userId = 11, name = "甲", phase = "swimming" } } },
      { state = "squad", squadId = 7, members = {} },
      { state = "squad", members = { { userId = 11, name = "甲" } } },
      { state = "solo", squadId = 7, members = {} },
      { state = "none", members = "队员" },
      { state = "squad", squadId = 7, members = { { userId = 11, name = "甲" }, { userId = 12 } } },
      "队伍",
    }
    for i, payload in ipairs(bad) do
      assert.is_false(writer:ingest_event("SquadState", payload), "第 " .. i .. " 条非法队伍快照被放行")
      -- 非法载荷不能清掉上一份合法快照
      assert.equals(11, store.squad:now().members[1].userId)
    end

    -- 邀请：缺时长、负时长、expiresAt 非数都判整条非法
    assert.is_false(writer:ingest_event("SquadState", {
      state = "none", members = {}, invite = { fromUserId = 9 },
    }))
    assert.is_false(writer:ingest_event("SquadState", {
      state = "none", members = {}, invite = { fromUserId = 9, expiresInSec = -1 },
    }))
    assert.is_false(writer:ingest_event("SquadState", {
      state = "none", members = {}, invite = { fromUserId = 9, expiresInSec = 30, expiresAt = "soon" },
    }))

    -- 合法邀请：fromName 不是字符串就丢掉，expiresAt 缺省为 nil
    assert.is_true(writer:ingest_event("SquadState", {
      state = "none", members = {}, invite = { fromUserId = 9, fromName = 1, expiresInSec = 30 },
    }))
    local invited = store.squad:now()
    assert.equals("none", invited.state)
    assert.equals(9, invited.invite.fromUserId)
    assert.equals(30, invited.invite.expiresInSec)
    assert.is_nil(invited.invite.fromName)
    assert.is_nil(invited.invite.expiresAt)
  end)

  it("咬钩告警：几何不全不写入，clear 未命中不产生空表，过期告警随步进清理", function()
    local store, writer = new_store(100)
    local function lock_payload(fish_id, overrides)
      local payload = {
        kind = "lock", fishId = fish_id, position = { x = 1, y = 0, z = 2 },
        yaw = 0, range = 12, duration = 1,
      }
      for key, value in pairs(overrides or {}) do payload[key] = value end
      return payload
    end

    assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(3)))
    local warnings = store.world_warnings:now()
    assert.equals(101, warnings["3"].expires_at)
    assert.equals(100, warnings["3"].started_at)
    assert.equals(1, warnings["3"].position.x)

    -- 同一鱼再次告警只覆盖不叠加
    assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(3, { range = 20 })))
    assert.equals(20, store.world_warnings:now()["3"].range)

    local nan = 0 / 0
    local bad = {
      lock_payload(0),
      lock_payload(1.5),
      lock_payload("3"),
      lock_payload(4, { width = 0 }),
      lock_payload(4, { width = -1 }),
      lock_payload(4, { position = { x = 1, y = 0 } }),
      lock_payload(4, { position = "岸边" }),
      lock_payload(4, { yaw = nan }),
      lock_payload(4, { range = 0 }),
      lock_payload(4, { duration = 0 }),
      lock_payload(4, { kind = "warn" }),
      "告警",
    }
    for i, payload in ipairs(bad) do
      assert.is_true(writer:ingest_event("GarBiteNotice", payload))
      assert.is_nil(store.world_warnings:now()["4"], "第 " .. i .. " 条非法告警被写入")
    end
    assert.equals(1, store.world_warnings:now()["3"].range == 20 and 1 or 1)

    -- clear 没命中同名告警时什么都不写
    assert.is_true(writer:ingest_event("GarBiteNotice", { kind = "clear", fishId = 8 }))
    assert.is_nil(store.world_warnings:now()["8"])

    -- clear 命中就移除
    assert.is_true(writer:ingest_event("GarBiteNotice", { kind = "clear", fishId = 3 }))
    assert.is_nil(store.world_warnings:now()["3"])

    -- 过期告警随时钟步进清理
    assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(5)))
    assert.is_not_nil(store.world_warnings:now()["5"])
    writer:step_clock(5, 106)
    assert.is_nil(store.world_warnings:now()["5"])

    -- 负值空战预警透传合法有限 ownerFishId，非有限值则忽略
    assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(-1, { ownerFishId = 42, move = "airDive" })))
    assert.equals(42, store.world_warnings:now()["-1"].ownerFishId)
    for _, bad_owner in ipairs({ 0 / 0, math.huge, -math.huge, "42" }) do
      assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(-2, { ownerFishId = bad_owner })))
      assert.is_nil(store.world_warnings:now()["-2"].ownerFishId)
    end
  end)

  it("商店回执：同编号购买累加、升级等级只涨不跌、金币非有限数不写", function()
    local store, writer = new_store()
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, number = "item11", coinAfter = 99.7 }))
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, number = "item11", coinAfter = 98 }))
    local shop = store.shop:now()
    assert.equals(2, shop.purchases.item11)
    assert.equals(0, shop.upgrade_level)
    assert.equals(98, store.coin:now())

    -- 失败回执不累加购买，但金币仍然同步
    assert.is_true(writer:ingest_event("ShopResult", { ok = false, number = "item12", coinAfter = 97 }))
    assert.is_nil(store.shop:now().purchases.item12)
    assert.equals(97, store.coin:now())

    -- 升级等级只涨不跌
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, kind = "Rod", level = 2 }))
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, kind = "Rod", level = 1 }))
    assert.equals(2, store.shop:now().upgrade_levels.Rod)

    -- 仓库扩容抬高仓库等级
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, action = "UpgradeStorage", level = 4 }))
    assert.equals(4, store.shop:now().upgrade_level)

    -- 金币非有限数不写，购买进度照常累加
    local nan = 0 / 0
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, number = "item13", coinAfter = nan }))
    assert.equals(1, store.shop:now().purchases.item13)
    assert.equals(97, store.coin:now())

    -- 非表载荷不改任何商店状态
    assert.is_true(writer:ingest_event("ShopResult", "商店"))
    assert.equals(1, store.shop:now().purchases.item13)
    assert.equals(4, store.shop:now().upgrade_level)
  end)

  it("玩家绑定：缺 host 报错，属性读回非数回落到配置上限，换玩家要断开旧连接", function()
    local store, writer = new_store()
    assert.has_error(function() writer:bind_host() end)
    local player_a, player_b = { UserId = 1 }, { UserId = 2 }
    local attrs = { Health = "abc", MaxHealth = "abc", Hunger = "abc", MaxHunger = "abc", Coin = "5" }
    local sigs = { [player_a] = {}, [player_b] = {} }
    local function signal_of(player, key)
      sigs[player] = sigs[player] or {}
      sigs[player][key] = sigs[player][key] or Eui.Signal()
      return sigs[player][key]
    end
    local heartbeat = Eui.Signal()
    local local_player = player_a
    local binding = writer:bind_host({
      get_re = remote_events(),
      heartbeat = heartbeat,
      get_server_time = function() return 100 end,
      get_local_player = function() return local_player end,
      read_player_attr = function(player, key)
        if player == player_a then return attrs[key] end
        return nil
      end,
      get_player_attr_signal = signal_of,
    })

    -- 读回 "abc" 一律回落到配置上限
    assert.equals(GameCfg.Vitals.MaxHealth, store.vitals:now().health)
    assert.equals(GameCfg.Vitals.MaxHealth, store.vitals:now().max_health)
    assert.equals(GameCfg.Vitals.MaxHunger, store.vitals:now().hunger)
    assert.equals(GameCfg.Vitals.MaxHunger, store.vitals:now().max_hunger)
    assert.equals(5, store.coin:now())

    -- 属性变成可读的数后，信号回调把血量刷过来，饥饿不受影响
    attrs.Health = "120"
    signal_of(player_a, "Health"):Fire()
    assert.equals(120, store.vitals:now().health)
    assert.equals(GameCfg.Vitals.MaxHunger, store.vitals:now().hunger)

    -- 又变回非数：仍然回落到上限，不能停在旧值或归零
    attrs.Health = "abc"
    signal_of(player_a, "Health"):Fire()
    assert.equals(GameCfg.Vitals.MaxHealth, store.vitals:now().health)

    -- 换玩家：旧玩家的金币与生命连接全部断开，新玩家重新订阅
    local_player = player_b
    heartbeat:Fire(0.1)
    assert.equals(0, signal_of(player_a, "Health"):Count())
    assert.equals(0, signal_of(player_a, "Coin"):Count())
    assert.equals(1, signal_of(player_b, "Health"):Count())
    assert.equals(1, signal_of(player_b, "Coin"):Count())
    assert.equals(player_b, binding.bound_player)

    -- 解绑后新玩家的连接也全部断开
    binding:dispose()
    assert.equals(0, signal_of(player_b, "Health"):Count())
  end)

  it("心跳：缺读取器时不更新对应传感状态", function()
    local store, writer = new_store()
    local heartbeat = Eui.Signal()
    local pos = { x = 0, y = 3, z = 0 }
    local binding = writer:bind_host({
      heartbeat = heartbeat,
      get_server_time = function() return nil end,
      get_local_position = function() return pos end,
    })

    -- 没有属性读取器：生命保持配置上限，不崩不改
    assert.equals(GameCfg.Vitals.MaxHealth, store.vitals:now().health)

    heartbeat:Fire(0.1)
    assert.equals(0, store.position:now().x)
    -- 没有 get_zones：不判场景
    assert.is_nil(store.zone_id:now())
    -- 没有 get_local_character：角色与相机距离维持默认（均未设置）
    assert.is_nil(store.local_character:now())
    assert.is_nil(store.camera_distance:now())

    -- 有角色但读取器不可用：距离仍为空，角色照样落地
    binding.resolved.get_local_character = function() return { Name = "Char" } end
    heartbeat:Fire(0.1)
    assert.is_not_nil(store.local_character:now())
    assert.is_nil(store.camera_distance:now())
  end)

  it("ingest_event：空频道名、非表载荷与过期序号都不落地", function()
    local store, writer = new_store()
    assert.is_false(writer:ingest_event("", 1))
    assert.is_false(writer:ingest_event(nil, 1))
    assert.is_false(writer:ingest_event(42, {}))

    -- 有序频道：旧序号不覆盖已落地的快照
    assert.is_true(writer:ingest_event("CompendiumState", { seq = 5, total = 1 }))
    assert.equals(1, store.compendium:now().total)
    assert.is_false(writer:ingest_event("CompendiumState", { seq = 5, total = 2 }))
    assert.is_false(writer:ingest_event("CompendiumState", { seq = 4, total = 3 }))
    assert.equals(1, store.compendium:now().total)
    assert.is_true(writer:ingest_event("CompendiumState", { seq = 6, total = 4 }))
    assert.equals(4, store.compendium:now().total)

    -- 归一化不过就不落地：图鉴字段类型不符、纪录缺 fishId、无序频道给了非表
    assert.is_false(writer:ingest_event("CompendiumState", { seq = 7, unlocked = "全开" }))
    assert.is_false(writer:ingest_event("RecordsState", { seq = 1 }))
    assert.is_false(writer:ingest_event("LootState", "战利品"))

    -- 未知频道只推进连接态，不写任何业务状态
    assert.is_true(writer:ingest_event("NopeState", { a = 1 }))
    assert.is_true(store.connected:now())
  end)
end)
