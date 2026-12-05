-- §08 钓鱼佬 NPC、喂食与信物兑换验收条款黑盒行为测试（8-01 ~ 8-10, 8-26, 8-27）
local GameCfg = require("common.rules.game_cfg")
local Host = require("tests.support.shop_feed_host")
local PlayerData = require("server.rules.player_data")
local ZoneFixtures = require("tests.support.zone_fixtures")

local function vec(x, y, z)
  return { x = x, y = y, z = z }
end

describe("§08 NPC 钓鱼佬喂食与信物兑换", function()
  local env

  local function reset_inventory()
    local fresh = PlayerData.new(env.player, nil, { zone_snapshot = env.snap })
    fresh:init()
    local save_meta = env.data.save_meta
    env.data.data, env.data.extra = fresh.data, fresh.extra
    env.data.save_meta = save_meta
    env.data.data.save_meta = save_meta
    env.replies = {}
    env.host.results[1].InteractResult = env.replies
    env.host.sync_counts[1] = 0
  end

  local function stand_at(zone_index, dx, dz)
    local name = GameCfg.Interact.Fishermen[zone_index].AnchorNames[1]
    local center = env.anchors[name].Position
    env.player.Character.Position = vec(center.x + (dx or 1), center.y, center.z + (dz or 0))
  end

  local function send_feed(extra)
    local payload = { target = "fisherman", action = "Feed" }
    if type(extra) == "table" then
      for k, v in pairs(extra) do payload[k] = v end
    end
    if payload.seq == nil and payload.requestId == nil and payload.operation == nil then
      env.seq = env.seq + 1
      payload.seq = env.seq
    end
    return env.host:send(env.player, "InteractAction", payload)
  end

  local function give_to_bar(item_id, mult)
    assert.is_true(env.data:add_item(item_id, mult))
    local bar = env.data.data.containers[GameCfg.Items.ContainerId.ItemBar]
    for index = 1, env.data:item_bar_capacity() do
      local entry = bar[index]
      if entry and entry.itemId == item_id and entry.mult == mult then
        return index
      end
    end
    return nil
  end

  local function count_item(item_id)
    local total = 0
    for _, container in pairs(env.data.data.containers) do
      for _, entry in pairs(container) do
        if entry.itemId == item_id then
          total = total + (entry.count or 1)
        end
      end
    end
    return total
  end

  before_each(function()
    local snap = ZoneFixtures.snapshot(GameCfg)
    local host = Host.start({ zone_snapshot = snap })
    local player, data = host:join(1, GameCfg.Interact.Fishermen[1].AnchorNames[1])
    env = {
      snap = snap,
      host = host,
      player = player,
      data = data,
      anchors = host.anchors,
      replies = {},
      seq = 0,
    }
    reset_inventory()
    stand_at(1)
  end)

  after_each(function()
    if env and env.host then env.host:shutdown() end
    env = nil
  end)

  it("条款 8-01：每个钓鱼区各有一名钓鱼佬，5 米内可发起喂食，超出范围拒绝且不扣物品", function()
    assert.equals(#GameCfg.Zones, #GameCfg.Interact.Fishermen)
    assert.equals(7, #GameCfg.Interact.Fishermen)
    assert.equals(5, GameCfg.Interact.Fisherman.Radius)

    local slot = give_to_bar("carp")
    assert.is_true(env.data:select_slot(slot))

    -- 超出 5 米 + 容差（站到 7 米外）应拒绝
    stand_at(1, GameCfg.Interact.Fisherman.Radius + GameCfg.Interact.Fisherman.Slack + 1.5, 0)
    local far_reply = send_feed()
    assert.is_nil(far_reply)
    assert.equals(1, count_item("carp"))
    assert.equals(0, env.data.data.coin)

    -- 走回 5 米内（4.5 米处）可正常喂食
    stand_at(1, 4.5, 0)
    local near_reply = send_feed()
    assert.is_not_nil(near_reply)
    assert.is_true(near_reply.ok)
    assert.equals(0, count_item("carp"))
    assert.equals(GameCfg.Fish.carp.BasePrice, env.data.data.coin)

    -- 验证其余 6 个区各自的钓鱼佬在 5 米内均可响应喂食
    for zone_index = 2, 7 do
      reset_inventory()
      stand_at(zone_index, 4.0, 0)
      local s = give_to_bar("tilapia")
      assert.is_true(env.data:select_slot(s))
      local reply = send_feed()
      assert.is_not_nil(reply)
      assert.is_true(reply.ok)
      assert.equals(GameCfg.Fish.tilapia.BasePrice, env.data.data.coin)
    end
  end)

  it("条款 8-02：钓鱼佬按物品表价格回收道具栏中选中的普通鱼饵、多余鱼竿、道具与物品表可售武器", function()
    -- 1. 普通鱼饵（选中鱼饵栏）
    env.data.data.Bait.worm = 3
    assert.is_true(env.data:select_bait("worm"))
    local r_bait = send_feed()
    assert.is_true(r_bait and r_bait.ok)
    assert.equals("bait", r_bait.category)
    assert.equals(1, env.data.data.coin)
    assert.equals(2, env.data.data.Bait.worm)
    env.data:select_bait(nil)

    -- 2. 多余鱼竿（道具栏选中）
    local rod_slot = give_to_bar("normalRod")
    assert.is_true(env.data:select_slot(rod_slot))
    local rod_price = GameCfg.Items.sale_price("normalRod")
    local r_rod = send_feed()
    assert.is_true(r_rod and r_rod.ok)
    assert.equals(1 + rod_price, env.data.data.coin)
    assert.equals(0, count_item("normalRod"))

    -- 3. 道具（船票与鱼获）
    local ticket_slot = give_to_bar("item147")
    assert.is_true(env.data:select_slot(ticket_slot))
    local ticket_price = GameCfg.Items.sale_price("item147")
    local r_ticket = send_feed()
    assert.is_true(r_ticket and r_ticket.ok)
    assert.equals(1 + rod_price + ticket_price, env.data.data.coin)
    assert.equals(0, count_item("item147"))

    -- 4. 武器（手枪 item137 放入道具栏选中并按物品表价格回收）
    local bar = env.data.data.containers[GameCfg.Items.ContainerId.ItemBar]
    bar[1] = { itemId = "item137", count = 1 }
    assert.is_true(env.data:select_slot(1))
    local weapon_price = GameCfg.Items.sale_price("item137")
    assert.equals(75, weapon_price)
    local coin_before = env.data.data.coin
    local r_weapon = send_feed()
    assert.is_true(r_weapon and r_weapon.ok)
    assert.equals(coin_before + weapon_price, env.data.data.coin)
    assert.equals(0, count_item("item137"))
  end)

  it("条款 8-03：仍留在背包、未转入道具栏的物品不能被喂给钓鱼佬", function()
    -- 填满道具栏，再放入背包
    assert.is_true(env.data:add_item("tilapia"))
    assert.is_true(env.data:add_item("tilapia"))
    assert.is_true(env.data:add_item("garHead")) -- 落入背包
    local bag = env.data.data.containers[GameCfg.Items.ContainerId.Backpack]
    assert.equals("garHead", bag[1] and bag[1].itemId)

    -- 未选中道具栏槽位时喂食应失败，不能把背包里的信物或物品直接喂掉
    env.data.data.selected_slot = nil
    env.data.data.selected_bait = nil
    local reply = send_feed()
    assert.is_not_nil(reply)
    assert.is_false(reply.ok)
    assert.equals("nothing", reply.reason)
    assert.equals(1, count_item("garHead"))
    assert.equals(0, count_item("shrimpTicket"))
    assert.equals(0, env.data.data.coin)

    -- 即使道具栏选中了空格，也不会绕过规则去消耗背包里的物品
    local bar = env.data.data.containers[GameCfg.Items.ContainerId.ItemBar]
    bar[1] = nil
    env.data.data.selected_slot = 1
    local reply2 = send_feed()
    assert.is_false(reply2 and reply2.ok)
    assert.equals("garHead", bag[1] and bag[1].itemId)
  end)

  it("条款 8-04 与 8-05：未烤制信物优先走兑换且不给金币，已烤制信物按烤后价值售卖且不参与兑换", function()
    -- 8-04：未烤制信物优先兑换（即使同时选中了普通鱼饵）
    env.data.data.Bait.worm = 4
    local raw_slot = give_to_bar("eelHead")
    assert.is_true(env.data:select_slot(raw_slot))
    assert.is_true(env.data:select_bait("worm"))
    local r_raw = send_feed()
    assert.is_true(r_raw and r_raw.ok)
    assert.same({ from = "eelHead", to = "duck" }, r_raw.exchange)
    assert.is_nil(r_raw.coins)
    assert.equals(0, env.data.data.coin)
    assert.equals(1, count_item("duck"))
    assert.equals(4, env.data.data.Bait.worm)

    -- 8-05：已烤制信物只按烤后价卖金币，不走兑换
    reset_inventory()
    local cooked_slot = give_to_bar("garHead")
    env.data.data.containers.itemBar[cooked_slot].saved = { [GameCfg.Items.CookedFlag] = true }
    assert.is_true(env.data:select_slot(cooked_slot))
    local r_cooked = send_feed()
    assert.is_true(r_cooked and r_cooked.ok)
    assert.is_nil(r_cooked.exchange)
    assert.equals(0, count_item("shrimpTicket"))
    assert.equals(GameCfg.Items.sale_price("garHead", nil, true), env.data.data.coin)
  end)

  it("条款 8-06、8-07 与 8-10：七区各含精英换首领饵与首领换车票或成就，均为 1:1，火山岛哥斯拉头换通关成就", function()
    assert.equals(7, #GameCfg.Content.Exchanges)

    for zone_index, chain in ipairs(GameCfg.Content.Exchanges) do
      reset_inventory()
      stand_at(zone_index)

      -- 放入 2 件精英信物，验证 1:1 仅消耗 1 件、产出 1 件首领饵
      local first_elite = give_to_bar(chain.EliteToken)
      give_to_bar(chain.EliteToken)
      assert.equals(2, count_item(chain.EliteToken))
      assert.is_true(env.data:select_slot(first_elite))
      local r_elite = send_feed()
      assert.is_true(r_elite and r_elite.ok)
      assert.same({ from = chain.EliteToken, to = chain.BossBait }, r_elite.exchange)
      assert.equals(1, count_item(chain.EliteToken))
      assert.equals(1, count_item(chain.BossBait))
      assert.equals(0, env.data.data.coin)

      -- 换首领信物：前 6 区换船票（1:1），第 7 区火山岛哥斯拉头换通关成就
      reset_inventory()
      local first_boss = give_to_bar(chain.BossToken)
      give_to_bar(chain.BossToken)
      assert.is_true(env.data:select_slot(first_boss))
      local r_boss = send_feed()
      assert.is_true(r_boss and r_boss.ok)
      assert.equals(1, count_item(chain.BossToken))
      if zone_index == 7 then
        assert.equals("item112", chain.BossToken)
        assert.equals("achievement.final", chain.Result)
        assert.is_true(env.data.extra.achievements.final)
        assert.equals("final", r_boss.achievement)
        -- 再次交付哥斯拉头被拒绝且不扣物品
        local second_boss = env.data.data.containers.itemBar[2] and 2 or give_to_bar("item112")
        assert.is_true(env.data:select_slot(second_boss))
        local r_dup = send_feed()
        assert.is_false(r_dup and r_dup.ok)
        assert.equals("already-completed", r_dup.reason)
        assert.equals(1, count_item("item112"))
      else
        assert.equals(1, count_item(chain.Result))
        assert.same({ from = chain.BossToken, to = chain.Result }, r_boss.exchange)
      end
    end
  end)

  it("条款 8-08 与 8-09：兑换允许复用本次释放格位，最终容量不足时拒绝兑换且不扣除原信物", function()
    -- 8-09：道具栏与背包全部填满，选中信物 1:1 兑换应成功并落入释放格
    local slot = give_to_bar("garHead")
    assert.is_true(env.data:select_slot(slot))
    while env.data:add_item("tilapia") do end
    assert.is_false(env.data:add_item("tilapia"))

    local r_full_ok = send_feed()
    assert.is_true(r_full_ok and r_full_ok.ok)
    assert.equals(0, count_item("garHead"))
    assert.equals(1, count_item("shrimpTicket"))
    assert.equals("shrimpTicket", env.data.data.containers.itemBar[slot].itemId)

    -- 8-08：若交付释放格后容量仍不足（验证 can_grant 拒绝路径），拒绝且保留原信物
    reset_inventory()
    local token_slot = give_to_bar("eelHead")
    assert.is_true(env.data:select_slot(token_slot))
    local pd_class = getmetatable(env.data).__index
    local orig_can_grant = pd_class.can_grant
    pd_class.can_grant = function() return false, "full" end
    local ok, err = pcall(function()
      local r_reject = send_feed()
      assert.is_false(r_reject and r_reject.ok)
      assert.equals("full", r_reject.reason)
      assert.equals(1, count_item("eelHead"))
      assert.equals(0, count_item("duck"))
      assert.equals("eelHead", env.data.data.containers.itemBar[token_slot].itemId)
    end)
    pd_class.can_grant = orig_can_grant
    assert.is_true(ok, err)
  end)

  it("条款 8-26：兑换的扣除与发放在同一次服务端结算中完成，持久化失败时整体回滚无中间态", function()
    local slot = give_to_bar("garHead")
    assert.is_true(env.data:select_slot(slot))

    local store = env.host.save.Store
    local orig_update = store.UpdateAsync
    local update_calls = 0
    local fail_write = false
    store.UpdateAsync = function(self, key, transform)
      update_calls = update_calls + 1
      if fail_write then error("datastore-write-failed") end
      return orig_update(self, key, transform)
    end

    local ok, err = pcall(function()
      -- 1. 正常结算：扣信物与发产物在同一次 UpdateAsync 中原子完成
      local r_ok = send_feed()
      assert.is_true(r_ok and r_ok.ok)
      assert.equals(1, update_calls)
      assert.equals(0, count_item("garHead"))
      assert.equals(1, count_item("shrimpTicket"))

      -- 2. 写档失败时整体回滚，不出现扣信物未给产物或给产物未扣信物的中间态
      local slot2 = give_to_bar("eelHead")
      assert.is_true(env.data:select_slot(slot2))
      fail_write = true
      local r_fail = send_feed()
      assert.is_falsy(r_fail and r_fail.ok)
      assert.equals(1, count_item("eelHead"))
      assert.equals(0, count_item("duck"))
    end)
    store.UpdateAsync = orig_update
    assert.is_true(ok, err)
  end)

  it("条款 8-27：兑换请求重复提交（重复 seq 或断线重连后相同 requestId 重放）只结算一次", function()
    -- 放入 2 个精英信物，确保若未去重则第二次会扣掉第二个
    local s1 = give_to_bar("eelHead")
    give_to_bar("eelHead")
    assert.equals(2, count_item("eelHead"))
    assert.is_true(env.data:select_slot(s1))

    -- 1. 相同 seq 重复点击：只结算一次（即使命中幂等回放也不扣第二枚信物）
    local first = send_feed({ seq = 42 })
    assert.is_true(first and first.ok)
    assert.equals(1, count_item("eelHead"))
    assert.equals(1, count_item("duck"))

    assert.is_true(env.data:select_slot(2))
    send_feed({ seq = 42 })
    assert.equals(1, count_item("eelHead"))
    assert.equals(1, count_item("duck"))

    -- 2. 断线重连后携带同一 operation 重放：只结算一次
    reset_inventory()
    local s2 = give_to_bar("garHead")
    give_to_bar("garHead")
    assert.is_true(env.data:select_slot(s2))
    local r1 = send_feed({ seq = 100 })
    assert.is_true(r1 and r1.ok)
    assert.is_table(r1.operation)
    assert.equals(1, count_item("garHead"))
    assert.equals(1, count_item("shrimpTicket"))

    -- 模拟断线重连
    env.host:leave(env.player)
    env.data = env.host:rejoin(env.player)
    assert.equals(1, count_item("garHead"))
    assert.equals(1, count_item("shrimpTicket"))

    -- 选中剩余的 garHead，携带断线前的 operation 重放
    local bar = env.data.data.containers[GameCfg.Items.ContainerId.ItemBar]
    local rem_slot
    for i = 1, env.data:item_bar_capacity() do
      if bar[i] and bar[i].itemId == "garHead" then rem_slot = i break end
    end
    assert.is_not_nil(rem_slot)
    assert.is_true(env.data:select_slot(rem_slot))
    local r2 = send_feed({ operation = r1.operation })
    assert.is_true(r2 and r2.ok)
    assert.equals(1, count_item("garHead"))
    assert.equals(1, count_item("shrimpTicket"))
  end)
end)
