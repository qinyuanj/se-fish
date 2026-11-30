-- crap2 切片 22：player_fisherman 拆分支后的守卫与降级覆盖。
-- 只压拆分后新露出的边：载荷/序号守卫、吃动作取不到 World 或锚点没挂动作、
-- 暂停存档期间兑换不落地、选中格被清空后回落成 'nothing'。
-- 结算口径（价格、扣格、兑换链、重放序号）由 fish_feed_test / exchange_zones_127_test 锁定，这里不重复。

local GameCfg = require('common.game_cfg')
local Host = require('tests.support.shop_feed_host')
local function vec(x, y, z) return { x = x, y = y, z = z } end

describe('钓鱼佬拆分支后的守卫与降级', function()
  local env

  before_each(function()
    env = { seq = 0 }
    env.cfg = GameCfg
    env.host = Host.start()
    env.player, env.data = env.host:join(1, GameCfg.Interact.Fishermen[1].AnchorNames[1])
    env.anchor = env.host.anchors[GameCfg.Interact.Fishermen[1].AnchorNames[1]]
    env.replies = env.host.results[1].InteractResult
  end)

  after_each(function()
    env.host:shutdown()
    env = nil
  end)

  local function send(payload, player)
    return env.host:send(player or env.player, 'InteractAction', payload)
  end

  local function feed(extra)
    env.seq = env.seq + 1
    local payload = { target = 'fisherman', action = 'Feed', seq = env.seq }
    for key, value in pairs(extra or {}) do payload[key] = value end
    local reply = send(payload)
    return reply and reply.ok or false
  end

  local function give(item_id, mult)
    assert.is_true(env.data:AddItem(item_id, mult))
    local bar = env.data.data.containers[env.cfg.Items.ContainerId.ItemBar]
    for index = 1, env.data:ItemBarCapacity() do
      if bar[index] and bar[index].itemId == item_id and bar[index].mult == mult then return index end
    end
  end

  local function count_item(item_id)
    local total = 0
    for _, container in pairs(env.data.data.containers) do
      for _, entry in pairs(container) do
        if entry.itemId == item_id then total = total + entry.count end
      end
    end
    return total
  end

  --- 本区兑换链上的第一枚信物：未烤时走兑换而不是卖金币。
  local function zone_token()
    for token, product in pairs(env.cfg.Interact.Fishermen[1].Exchange or {}) do
      if type(product) == 'string' then return token, product end
    end
  end

  it('test_handle_rejects_bad_payloads_and_sequence_shapes', function()
    local stranger = { UserId = 2, Character = { Position = vec(100, 1, 0) }, SetAttribute = function() end }
    assert.is_nil(send({ target = 'fisherman', action = 'Feed', seq = 1 }, stranger), '别人的交互请求不理')
    assert.is_nil(send('Feed'), '非表载荷直接丢')
    assert.is_nil(send({ target = 'shopkeeper', action = 'Feed', seq = 2 }), '不是渔夫交互点')
    assert.is_nil(send({ target = false, action = 'Feed', seq = 3 }), 'target 假值也不动手')
    assert.is_nil(send({ target = 'fisherman', action = 'Steal', seq = 4 }), '动作不是 Feed')
    for _, seq in ipairs({ 0, -1, 1.5, 2147483648, '7', true }) do
      assert.is_nil(send({ target = 'fisherman', action = 'Feed', seq = seq }), '非法序号应直接丢弃')
    end
    assert.is_nil(send({ target = 'fisherman', action = 'Feed' }), '缺序号')
    assert.is_nil(send({ target = 'fisherman', action = 'Feed', operation = 'op-1' }), 'operation 必须是表')
    assert.same(0, #env.replies, '被守卫挡下的请求一条回包都不发')
    assert.same(0, env.data.data.FishCoin)
    -- 守卫没弄坏夹具：换成鱼饵正常成交一次
    env.data.data.Bait.worm = 1
    assert.is_true(env.data:SelectBait('worm'))
    assert.is_true(feed())
    assert.same(1, env.data.data.FishCoin)
  end)

  it('test_eat_action_degrades_when_world_or_animation_is_missing', function()
    env.data.data.Bait.worm = 3
    assert.is_true(env.data:SelectBait('worm'))
    -- 锚点在但动作不是函数（编辑器锚点没挂动作）
    env.anchor.PlayAnimation = true
    assert.is_true(feed())
    -- 取不到 World 服务
    local game = _G.game
    local raw_get_service = game.GetService
    game.GetService = function(this, name)
      if name == 'World' then error('World 服务不可用') end
      return raw_get_service(this, name)
    end
    local ok = feed()
    game.GetService = raw_get_service
    assert.is_true(ok)
    assert.same(2, env.data.data.FishCoin)
  end)

  it('test_paused_save_refuses_exchange_and_keeps_token', function()
    local token, product = zone_token()
    assert.is_true(token ~= nil, '本区应有兑换链')
    local slot = give(token)
    assert.is_true(env.data:SelectSlot(slot))
    env.host.save:session(1).paused = true
    assert.is_false(feed(), '暂停存档期间请求发不出操作，结算不落地')
    assert.same(1, count_item(token), '信物没被扣')
    assert.same(0, count_item(product))
    assert.same(0, env.host.sync_counts[1] or 0, '暂停期间不推库存')
    env.host.save:session(1).paused = false
    assert.same(slot, env.data.data.selected_slot, '暂停期间选中格没被清掉')
    assert.is_true(feed(), '恢复存档后照常兑换')
    assert.same(0, count_item(token))
    assert.same(1, count_item(product))
  end)

  it('test_cleared_selection_falls_back_to_nothing', function()
    local token = zone_token()
    local slot = give(token)
    assert.is_true(env.data:SelectSlot(slot))
    env.data.data.containers[env.cfg.Items.ContainerId.ItemBar][slot].count = 0
    assert.is_false(feed(), '选中格被清空后不再兑换')
    assert.same('nothing', env.replies[#env.replies].reason)
    assert.same(0, env.data.data.FishCoin)
    assert.same(0, env.host.sync_counts[1] or 0, '没成交不推库存')
  end)
end)
