-- CRAP 切片 13：PlatformHost 的动作分派面与测试 flow 闸门（refactor 后行为不变的行为契约）。
-- 失败方式先列：
--   1. 商店面板动作（OpenAdrenaline / OpenCoinShop / Purchase / BuyCoin / Query）没转交 shop_action，
--      或没注入 shop_action 时错误地落到 Share / PlaceholderOutcome 分支；
--   2. 非表 payload 被当动作处理（或反过来把合法动作拒了）；
--   3. Share / PlaceholderOutcome 的返回值没原样透传，或未知动作被悄悄接受；
--   4. handle_test_action 的闸门顺序错：生产构建下先看 payload，或把别人的 flow、占位 flow 当自己的结算。
-- 替身只在实例上（shop_action / Share / resolve_placeholder / reply），不触达引擎全局；
-- 引擎边界替身口径与 tests/native/platform_seam_test.lua 一致，用 loadfile 拿全新实例避免 flows 跨例残留。
local GameCfg = require('common.game_cfg')

describe('PlatformHost 动作分派（crap2_13）', function()
  local instance
  local calls
  local savedDebug
  local savedGame

  before_each(function()
    savedDebug = GameCfg.Debug
    savedGame = rawget(_G, 'game')
    -- resolve 里用 `game and game:GetService('Task')` 决定是否延迟回调；逐例钉死成「没有引擎」。
    rawset(_G, 'game', nil)
    GameCfg.Debug = { Enabled = true }
    calls = { shop = {}, replies = {}, placeholder = {} }
    instance = assert(loadfile('server/host/platform_host.lua'))()
    instance.reply = function(_, _player, payload) calls.replies[#calls.replies + 1] = payload end
  end)

  after_each(function()
    GameCfg.Debug = savedDebug
    rawset(_G, 'game', savedGame)
    instance = nil
    calls = nil
  end)

  it('商店面板接管的动作名全部转交 shop_action', function()
    instance.shop_action = function(player, payload)
      calls.shop[#calls.shop + 1] = payload.action
      return 'handled-by-shop'
    end
    local player = { UserId = 8001 }
    for _, action in ipairs({ 'OpenAdrenaline', 'OpenCoinShop', 'Purchase', 'BuyCoin', 'Query' }) do
      assert.same('handled-by-shop', instance:handle_action(player, { action = action }))
    end
    assert.same({ 'OpenAdrenaline', 'OpenCoinShop', 'Purchase', 'BuyCoin', 'Query' }, calls.shop)
  end)

  it('没有 shop_action 时商店动作直接拒绝，不落到别的分支', function()
    instance.Share = function() error('Share 不该被调用') end
    instance.resolve_placeholder = function() error('PlaceholderOutcome 不该被调用') end
    local player = { UserId = 8002 }
    for _, action in ipairs({ 'OpenAdrenaline', 'OpenCoinShop', 'Purchase', 'BuyCoin', 'Query' }) do
      assert.is_false(instance:handle_action(player, { action = action }))
    end
    assert.same(0, #calls.replies)
  end)

  it('非表 payload 直接拒绝，且不碰 shop_action', function()
    instance.shop_action = function() error('shop_action 不该被调用') end
    for _, payload in ipairs({ false, 0, '', 'Purchase', function() end }) do
      assert.is_false(instance:handle_action({ UserId = 8003 }, payload))
    end
    assert.is_false(instance:handle_action({ UserId = 8003 }, nil))
  end)

  it('Share 交给 Share 处理并一律回 true', function()
    local seen
    instance.Share = function(self, player, purpose)
      seen = { self = self, player = player, purpose = purpose }
      return false, 'unavailable'
    end
    local player = { UserId = 8004 }
    assert.is_true(instance:handle_action(player, { action = 'Share', purpose = 'revive' }))
    assert.is_true(instance == seen.self)
    assert.is_true(player == seen.player)
    assert.same('revive', seen.purpose)
  end)

  it('PlaceholderOutcome 原样透传 resolve_placeholder 的返回值', function()
    local answer = true
    instance.resolve_placeholder = function(_, player, outcome)
      calls.placeholder[#calls.placeholder + 1] = { player = player, outcome = outcome }
      return answer
    end
    local player = { UserId = 8005 }
    assert.is_true(instance:handle_action(player, { action = 'PlaceholderOutcome', outcome = 'success' }))
    answer = false
    assert.is_false(instance:handle_action(player, { action = 'PlaceholderOutcome', outcome = 'bogus' }))
    assert.same(2, #calls.placeholder)
    assert.is_true(player == calls.placeholder[1].player)
    assert.same('success', calls.placeholder[1].outcome)
    assert.same('bogus', calls.placeholder[2].outcome)
  end)

  it('未知动作既不转交也不回报', function()
    instance.shop_action = function() error('shop_action 不该被调用') end
    instance.Share = function() error('Share 不该被调用') end
    instance.resolve_placeholder = function() error('PlaceholderOutcome 不该被调用') end
    assert.is_false(instance:handle_action({ UserId = 8006 }, { action = 'Nope' }))
    assert.is_false(instance:handle_action({ UserId = 8006 }, {}))
    assert.is_false(instance:handle_action({ UserId = 8006 }, { action = 'share' }))
    assert.same(0, #calls.replies)
  end)

  it('handle_test_action 先看构建闸门，再校验 payload', function()
    GameCfg.Debug = { Enabled = false }
    local player = { UserId = 8007 }
    -- 生产构建：连合法 payload 也不放行
    assert.is_false(instance:handle_test_action(player, { action = 'ResolveFlow', outcome = 'success' }))
    GameCfg.Debug = { Enabled = true }
    for _, payload in ipairs({ false, 0, 'ResolveFlow', { action = 'ResolveFlow' },
      { action = 'ResolveFlow', outcome = 'bogus' }, { action = 'resolveFlow', outcome = 'success' },
      { action = 'ResolveFlow', outcome = 'success ' } }) do
      assert.is_false(instance:handle_test_action(player, payload))
    end
    assert.is_false(instance:handle_test_action(player, nil))
  end)

  it('handle_test_action 只结算本人且非占位的 flow', function()
    local outcomes = {}
    local player = { UserId = 8008 }
    local function record(tag)
      return function(outcome) outcomes[#outcomes + 1] = tag .. ':' .. tostring(outcome) end
    end
    -- 没有 flow
    assert.is_false(instance:handle_test_action(player, { action = 'ResolveFlow', outcome = 'success' }))
    -- 别人的 flow（同 UserId 换实例）
    instance.flows[player.UserId] = { player = { UserId = 9999 }, kind = 'purchase', goods = 'adrenaline1',
      onResult = record('stale') }
    assert.is_false(instance:handle_test_action(player, { action = 'ResolveFlow', outcome = 'success' }))
    assert.same({}, outcomes)
    -- 占位 flow 走 PlaceholderOutcome 通道，测试驱动器不结算
    instance.flows[player.UserId] = { player = player, placeholder = true, kind = 'purchase',
      goods = 'adrenaline1', onResult = record('placeholder') }
    assert.is_false(instance:handle_test_action(player, { action = 'ResolveFlow', outcome = 'success' }))
    assert.same({}, outcomes)
    -- 本人真实 flow：结算、摘表，回调收到 outcome
    instance.flows[player.UserId] = { player = player, kind = 'purchase', goods = 'adrenaline1',
      onResult = record('real') }
    assert.is_true(instance:handle_test_action(player, { action = 'ResolveFlow', outcome = 'cancel' }))
    assert.is_nil(instance.flows[player.UserId])
    assert.same({ 'real:cancel' }, outcomes)
    -- 结算走测试 flow 通知面（非占位）
    assert.same('TestFlow', calls.replies[#calls.replies].action)
    assert.is_false(calls.replies[#calls.replies].open)
  end)
end)
