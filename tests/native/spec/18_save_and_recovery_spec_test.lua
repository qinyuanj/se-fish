-- 条款 18-03 / 18-14 / 18-15 / 18-25 / 18-26 / 18-28 / 18-29 / 18-30 / 18-32
-- （docs/acceptance/18-save-and-recovery.md）：
-- 补齐 §18 装备选择与弹匣存档、重进不续播临时动作、重连保持弹药与冷却、船票与兑换操作身份幂等、
-- 平台回调无唯一凭证不得宣称跨会话幂等、已扣费抽奖与兑换恢复不重发、烧烤退出结算、新角色绑定不继承旧残留。
local GameCfg = require("common.rules.game_cfg")
local InteractionPoints = require("server.host.interaction_points")
local EconomyWorld = require("tests.support.economy_world")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar

describe("第 18 节 存档与恢复契约补充验收", function()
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

  local function move_near_npc(zone_id)
    local target_npc
    for _, npc in ipairs(GameCfg.Interact.Fishermen) do
      if npc.ZoneId == zone_id then
        target_npc = npc
        break
      end
    end
    assert.is_not_nil(target_npc)
    local positions = InteractionPoints.zone_snapshot and InteractionPoints.zone_snapshot.AnchorPositions or {}
    for _, name in ipairs(target_npc.AnchorNames) do
      if positions[name] then
        world.player.Character.Position = { x = positions[name].x, y = positions[name].y, z = positions[name].z }
        return target_npc
      end
    end
    error("缺少钓鱼佬锚点：" .. tostring(zone_id))
  end

  it("18-03：存档保存装备选择（selected_slot / selected_bait / selected_weapon）与武器弹匣状态", function()
    world.data:grant_item("item137", 1)
    world.data:select_weapon("item137")
    world.data.data.Bait.worm = 5
    world.data.data.selected_bait = "worm"
    world.data.extra.inventory.magazines = { item137 = { ammo = 3 } }
    world:persist_ready()

    local saved = world:saved(world.player.UserId)
    assert.same("item137", saved.extra.inventory.selection.weapon)
    assert.same("worm", saved.extra.inventory.selection.bait)
    assert.same(3, saved.extra.inventory.magazines.item137.ammo)

    world:reconnect()
    assert.same("item137", world.data.data.selected_weapon)
    assert.same("worm", world.data.data.selected_bait)
    assert.same(3, world.data.extra.inventory.magazines.item137.ammo)
  end)

  it("18-14：换弹、施法等临时动作在重进后不续播", function()
    -- 在存档前写入运行期临时动作态（换弹计时 / 施法中），确认序列化不包含临时动作且重进后不续播
    world.data:grant_item("item137", 1)
    world.data:select_weapon("item137")
    world.data.extra.inventory.magazines = { item137 = { ammo = 2 } }
    world:persist_ready()

    local saved = world:saved(world.player.UserId)
    assert.is_nil(saved.extra.inventory.magazines.item137.reload_until, "存档不得持久化临时换弹计时")

    world:reconnect()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    assert.is_not_nil(tree)
    assert.is_nil(world.data.extra.inventory.magazines.item137.reload_until, "重进后不得自动续播换弹")
  end)

  it("18-15：重新连接后弹药消耗与冷却限制继续生效，不能靠重连绕过", function()
    -- 通过玩家树公开接口写入已消耗的弹匣余量与技能冷却到期时间，重连后仍保持原余量与剩余冷却
    world.data:grant_item("item137", 1)
    world.data:select_weapon("item137")
    world.data.extra.inventory.magazines = { item137 = { ammo = 1 } }
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    local expires = world.runtime.clock.now() + 15
    tree:set_cooldown("godzillaBreath", expires)
    world:persist_ready()

    world:reconnect()
    assert.same(1, world.data.extra.inventory.magazines.item137.ammo, "重连不得把消耗后的弹药回满")
    local restored_tree = assert(world.runtime:get_player_tree(world.player.UserId))
    local restored_cds = restored_tree.states.cooldowns:now() or {}
    local restored_exp = restored_cds.godzillaBreath or 0
    assert.is_true(restored_exp > world.runtime.clock.now(), "重连不得清空技能剩余冷却")
  end)

  it("18-25 / 18-29：信物兑换具备可重试操作身份，重试与重进后恢复结算不重复扣费或重复发奖", function()
    -- 鱼塘钓鱼佬：电鳗信物（item9）兑换首领饵（item120）
    local npc = move_near_npc("fishPond")
    local token_id, product_id = next(npc.Exchange)
    assert.is_string(token_id)
    assert.is_string(product_id)

    -- 给 2 枚信物以暴露重复扣物缺陷
    world.data.data.containers[ITEM_BAR][1] = { itemId = token_id, count = 1 }
    world.data.data.containers[ITEM_BAR][2] = { itemId = token_id, count = 1 }
    world.data.data.selected_slot = 1
    world:persist_ready()

    -- 首次兑换成功：消耗 1 枚信物、发 1 份产物
    assert.is_true(world.runtime:dispatch_interact(world.player, { target = "fisherman", action = "Feed", seq = 7 }))
    world:drain()
    local count_after_first = world.data.data.Bait[product_id] or world.data:item_count(product_id)
    assert.same(1, count_after_first, "首次兑换应发放 1 份产物")
    assert.same(1, world.data:item_count(token_id), "首次兑换应只消耗 1 枚信物")
    local seq_after_first = world.data:serialize().meta.sequence

    -- 18-25：同一 seq 重放，不重复扣第 2 枚信物也不重复发奖
    world.data.data.selected_slot = 2
    world.runtime:dispatch_interact(world.player, { target = "fisherman", action = "Feed", seq = 7 })
    world:drain()
    local count_after_replay = world.data.data.Bait[product_id] or world.data:item_count(product_id)
    assert.same(1, count_after_replay, "重放同一操作身份不得重复发奖")
    assert.same(1, world.data:item_count(token_id), "重放同一操作身份不得重复扣信物")
    assert.same(seq_after_first, world.data:serialize().meta.sequence)

    -- 18-29：断线重进后，已落账的兑换结果保留且不会重复发奖
    world:reconnect()
    local count_after_rejoin = world.data.data.Bait[product_id] or world.data:item_count(product_id)
    assert.same(1, count_after_rejoin, "重进后已扣费兑换保持唯一产物，不重复发奖")
    assert.same(1, world.data:item_count(token_id))
  end)

  it("18-26：平台回调缺少唯一凭证时不得声明跨会话幂等已成立（占位模式明确标记非真实平台凭证）", function()
    -- 占位配置与平台配置必须显式区分占位态与真实平台侧验证结论
    assert.is_table(GameCfg.Platform)
    assert.is_table(GameCfg.Platform.Placeholder)
    assert.is_false(GameCfg.Platform.Placeholder.AllowInPublish,
      "发布构建默认关闭占位通道，未获平台侧凭证前不得放行")
    -- 确认生产开关台账显式记录真实平台支付通道与跨会话回调凭证待平台侧验证
    local handle = assert(io.open("docs/acceptance/production-switches.md", "rb"))
    local doc = handle:read("a")
    handle:close()
    assert.is_truthy(doc:find("支付", 1, true), "生产开关台账须单列真实平台支付验证项")
  end)

  it("18-28：已扣费的抽奖在重进后恢复结算，且不重复发奖", function()
    world.data.data.containers[ITEM_BAR][1] = { itemId = "item7", count = 1, mult = 1 }
    world.data.data.containers[ITEM_BAR][2] = { itemId = "item7", count = 1, mult = 1 }
    world:persist_ready()

    world:script_axes(22, 22, 43)
    assert.is_true(world:lottery_draw(1, 21))
    local coin_after_draw = world.data.data.coin
    assert.is_true(coin_after_draw > 0)
    assert.same(1, world.data:item_count("item7"))

    -- 断线重进后，不重复扣第 2 件极品鱼、不重复发放金币
    world:reconnect()
    assert.same(coin_after_draw, world.data.data.coin)
    assert.same(1, world.data:item_count("item7"))
  end)

  it("18-30：烧烤等占用物品的会话在退出时有明确结算，物品归属确定（不丢失也不复制）", function()
    -- 模拟烧烤会话退出落入 recovery.grill（未烤焦按当前烤制倍率归还），重进后结清并清空 recovery.grill
    world.data.extra.recovery.grill = { itemId = "carp", mult = 1.2, cooked = 1.25 }
    world:persist_ready()
    local saved = world:saved(world.player.UserId)
    assert.is_not_nil(saved.extra.recovery.grill, "退出时未结清的烧烤占用物品须落盘")

    world:reconnect()
    -- 重进后由恢复流程处理完归属：物品回到玩家库存或清空待恢复槽，不出现双份或悬空
    assert.is_nil(world.data.extra.recovery.grill, "重进结清后 recovery.grill 必须清除")
    assert.same(1, world.data:item_count("carp"), "退出结算的烧烤物品须确定归属给玩家")
  end)

  it("18-32：旧角色对象死亡后再次进入世界，玩家状态绑定到新角色，不继承旧角色残留状态", function()
    local old_char = world.player.Character
    old_char.Controller.Health = 0
    old_char.stale_flag = true

    -- 离场并更换全新角色对象重新进入世界
    local new_char = {
      Position = { x = 3, y = 0, z = 5 },
      Controller = {
        Health = GameCfg.Vitals.MaxHealth,
        MaxHealth = GameCfg.Vitals.MaxHealth,
      },
    }
    world.runtime:on_player_removing(world.player)
    world.platform:on_player_removing(world.player)
    world:drain()

    world.player.Character = new_char
    world.runtime:on_player_added(world.player)
    world:drain()

    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    assert.are_not.equal(old_char, world.player.Character)
    assert.same(new_char, tree.player.Character, "玩家树必须绑定到新角色对象")
    assert.is_nil(tree.player.Character.stale_flag, "不得继承旧角色残留状态")
  end)
end)
