-- crap2_19 ferry_view mount 拆分后行为契约测试：
-- 失败方式先列：
--   1. 拆分后同秒多班不再按 route_id 字典序选最近一班，标签在两班之间抖动；
--   2. countdown 缺省秒数与字符串秒数不再兜底，标签秒数错或抛错；
--   3. departed/cancelled 的 operation 不匹配时误清别人的倒计时，或匹配时清不掉；
--   4. FerryResult 各 action/reason 的提示文案漂移，未知 reason 不再回落到「摆渡暂时不可用」；
--   5. 无分辨率时仍去建点，或清理后倒计时表漏清导致重进本图残留。

local Eui = require('tests.support.eui_double')

local function vec(x, y, z) return { x = x, y = y, z = z } end

describe('crap2_19 摆渡视图 mount 拆分后行为契约', function()
  local env
  local restore

  local function child(name)
    return env.root:FindFirstChild(name, true)
  end

  local function zone_name(zone_id)
    for _, zone in ipairs(env.cfg.Zones) do
      if zone.Id == zone_id then return zone.Name end
    end
    return zone_id
  end

  local function setup(opts)
    opts = opts or {}
    restore = { Vector2 = rawget(_G, 'Vector2'), Vector3 = rawget(_G, 'Vector3'),
      Color = rawget(_G, 'Color'), modules = {} }
    for _, name in ipairs({ 'common.game_cfg', 'client.store.client_store', 'client.views.ferry_view' }) do
      restore.modules[name] = package.loaded[name]
      package.loaded[name] = nil
    end
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector3 = { New = vec }
    _G.Color = { New = function(...) return { ... } end }
    env = { sent = {}, notices = {} }
    env.cfg = require('tests.support.zone_fixtures').load()
    env.routes = env.cfg.Ferry.Routes
    local ClientStore = require('client.store.client_store')
    local RootView = require('client.views.root_view')
    local FerryView = require('client.views.ferry_view')
    env.store, env.writer = ClientStore.new({ initial_now = 100 })
    env.root = Eui.node({ Name = 'UIRoot' })
    local resolution = opts.resolution
    env.view = RootView.mount(env.root, env.store, {
      hud = { FerryView.spec() },
      docks = { ferry = FerryView.legs_spec() },
      services = {
        get_device_resolution = function() return resolution end,
        send_ferry = function(payload) env.sent[#env.sent + 1] = payload end,
        notify = function(text) env.notices[#env.notices + 1] = text end,
      },
      create_node = function(kind, props)
        return Eui.node({ Kind = kind, Name = props and props.Name,
          Parent = props and props.Parent, Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or '',
          ButtonText = props and props.ButtonText,
          Position = props and props.Position, Size = props and props.Size,
          TouchEnabled = kind == 'EUIButton' })
      end,
    })
    return env
  end

  local function state(payload)
    assert.is_true(env.writer:ingest_event('FerryState', payload))
  end

  local function result(payload)
    assert.is_true(env.writer:ingest_event('FerryResult', payload))
  end

  before_each(function()
    setup({ resolution = { x = 1920, y = 1080 } })
  end)

  after_each(function()
    if env and env.view and not env.root.Destroyed then env.view:dispose() end
    for name, value in pairs(restore.modules) do package.loaded[name] = value end
    _G.Vector2, _G.Vector3, _G.Color = restore.Vector2, restore.Vector3, restore.Color
    env = nil
    restore = nil
  end)

  it('同秒多班按 route_id 字典序取小，标签稳定不抖动', function()
    local first, second = env.routes[1], env.routes[2]
    local smaller = first.Id < second.Id and first or second
    state({ phase = 'countdown', route_id = first.Id, seconds = 5 })
    state({ phase = 'countdown', route_id = second.Id, seconds = 5 })
    assert.same(string.format('前往%s 5 秒', zone_name(smaller.ToZoneId)), child('FerryCountdown').Text)
    env.writer:advance_clock(2)
    assert.same(string.format('前往%s 3 秒', zone_name(smaller.ToZoneId)), child('FerryCountdown').Text)
  end)

  it('countdown 缺省 5 秒、字符串秒数也能吃，过期后标签与相位一起消失', function()
    local route = env.routes[1]
    state({ phase = 'countdown', route_id = route.Id })
    assert.same(string.format('前往%s 5 秒', zone_name(route.ToZoneId)), child('FerryCountdown').Text)
    state({ phase = 'countdown', route_id = route.Id, seconds = '3' })
    assert.same(string.format('前往%s 3 秒', zone_name(route.ToZoneId)), child('FerryCountdown').Text)
    env.writer:advance_clock(3)
    assert.is_nil(child('FerryCountdown'))
  end)

  it('cancelled 只在 operation 对得上时出列，operation 缺失不动别人的倒计时', function()
    local route = env.routes[1]
    local text = string.format('前往%s 7 秒', zone_name(route.ToZoneId))
    state({ phase = 'countdown', route_id = route.Id, operation = '1:1', seconds = 7 })
    assert.same(text, child('FerryCountdown').Text)
    state({ phase = 'departed', route_id = route.Id })
    assert.same(text, child('FerryCountdown').Text)
    state({ phase = 'cancelled', route_id = route.Id, operation = '2:2' })
    assert.same(text, child('FerryCountdown').Text)
    state({ phase = 'cancelled', route_id = route.Id, operation = '1:1' })
    assert.is_nil(child('FerryCountdown'))
  end)

  it('非 countdown/departed/cancelled 的 phase 与缺 route_id 的事件被忽略', function()
    local route = env.routes[1]
    state({ phase = 'countdown', route_id = route.Id, operation = '1:1', seconds = 6 })
    local text = string.format('前往%s 6 秒', zone_name(route.ToZoneId))
    state({ phase = 'unknown-phase', route_id = route.Id })
    state({ phase = 'countdown', seconds = 1 })
    state({ phase = 'departed', route_id = route.Id, operation = nil })
    assert.same(text, child('FerryCountdown').Text)
  end)

  it('FerryResult：Board 有秒数/无秒数、Return 与各 reason 的提示文案不变', function()
    local route = env.routes[1]
    result({ ok = true, action = 'Board', route_id = route.Id, seconds = 3 })
    result({ ok = true, action = 'Board', route_id = route.Id })
    result({ ok = true, action = 'Return', route_id = route.Id, price = 20 })
    assert.same('船票已交，3 秒后开船', env.notices[1])
    assert.same('已经到' .. zone_name(route.ToZoneId) .. '了', env.notices[2])
    assert.same('已经回到' .. zone_name(route.FromZoneId) .. '，金币 -20', env.notices[3])
  end)

  it('FerryResult：失败 reason 映射与未知 reason 的回落文案不变', function()
    result({ ok = false, action = 'Board', reason = 'coin' })
    result({ ok = false, action = 'Board', reason = 'teleport' })
    result({ ok = false, action = 'Return', reason = 'teleport' })
    result({ ok = false, action = 'Board', reason = 'nope' })
    assert.same('金币不够，船家不开船', env.notices[1])
    assert.same('传送失败，船票已退', env.notices[2])
    assert.same('传送失败，金币已退', env.notices[3])
    assert.same('摆渡暂时不可用', env.notices[4])
  end)

  it('无分辨率时不建倒计时点，但状态事件照常消费', function()
    if env and env.view and not env.root.Destroyed then env.view:dispose() end
    setup({ resolution = nil })
    state({ phase = 'countdown', route_id = env.routes[1].Id, seconds = 4 })
    assert.is_nil(child('FerryCountdown'))
    assert.is_nil(child('FerryCountdownBg'))
  end)

  it('dispose 后清理倒计时表，重进本图不残留过期航班', function()
    local route = env.routes[1]
    state({ phase = 'countdown', route_id = route.Id, seconds = 9 })
    assert.is_not_nil(child('FerryCountdown'))
    assert.has_no.errors(function() env.view:dispose() end)
    assert.is_nil(child('FerryCountdown'))
  end)
end)
