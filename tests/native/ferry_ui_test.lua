
local Eui = require('tests.support.eui_double')

local function vec(x, y, z) return { x = x, y = y, z = z } end

describe('客户端摆渡统一视图树（RootView × ClientStore）', function()
  local env
  local restore

  local function child(name)
    return env.root:FindFirstChild(name, true)
  end

  local function state(payload)
    assert.is_true(env.writer:ingest_event('FerryState', payload))
  end

  local function result(payload)
    assert.is_true(env.writer:ingest_event('FerryResult', payload))
  end

  local function stand(point, dx, dz)
    local position = env.anchor_positions[point.AnchorName]
    assert.is_not_nil(position)
    env.writer:update_spatial(vec(position.x + (dx or 0), position.y, position.z + (dz or 0)))
  end

  before_each(function()
    restore = { Vector2 = rawget(_G, 'Vector2'), Vector3 = rawget(_G, 'Vector3'),
      Color = rawget(_G, 'Color'), modules = {} }
    for _, name in ipairs({ 'common.rules.game_cfg', 'client.store.client_store', 'client.views.ferry' }) do
      restore.modules[name] = package.loaded[name]
      package.loaded[name] = nil
    end
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector3 = { New = vec }
    _G.Color = { New = function(...) return { ... } end }
    env = { sent = {}, notices = {}, created = {}, loaded = {} }
    env.cfg, env.zone_snapshot = require('tests.support.zone_fixtures').load()
    env.routes = env.cfg.Ferry.Routes
    env.route = env.routes[1]
    env.anchor_positions = {}
    for _, scene in pairs(env.zone_snapshot.Zones) do
      for _, entity in ipairs(scene.Entities) do
        if entity.role == 'Ferry' then env.anchor_positions[entity.Name] = entity.Position end
      end
    end
    local InteractPromptArbiter = require('client.views.interact_prompt_arbiter')
    env.arbiter = InteractPromptArbiter.new(nil, { snapshot = env.zone_snapshot })
    local ClientStore = require('client.store.client_store')
    local RootView = require('client.views.root')
    local FerryView = require('client.views.ferry')
    env.store, env.writer = ClientStore.new({ initial_now = 100 })
    env.root = Eui.node({ Name = 'UIRoot' })
    env.view = RootView.mount(env.root, env.store, {
      ui_coord = { interact_arbiter = env.arbiter },
      hud = { FerryView.spec() },
      docks = { ferry = FerryView.legs_spec({ zone_snapshot = env.zone_snapshot }) },
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        send_ferry = function(payload) env.sent[#env.sent + 1] = payload end,
        zone_loaded = function(zone_id) return env.loaded[zone_id] == true end,
        notify = function(text) env.notices[#env.notices + 1] = text end,
        create_scene_node = function(position, name)
          local node = Eui.node({ Name = name, Kind = 'EUISceneNode', Parent = env.root,
            Position = position, Visible = true })
          env.created[#env.created + 1] = node
          return node
        end,
      },
      create_node = function(kind, props)
        local node = Eui.node({ Kind = kind, Name = props and props.Name,
          Parent = props and props.Parent, Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or '',
          ButtonText = props and props.ButtonText,
          Position = props and props.Position, Size = props and props.Size,
          TouchEnabled = kind == 'EUIButton' })
        env.created[#env.created + 1] = node
        return node
      end,
    })
  end)

  after_each(function()
    if env and env.view and not env.root.Destroyed then env.view:dispose() end
    for name, value in pairs(restore.modules) do package.loaded[name] = value end
    _G.Vector2, _G.Vector3, _G.Color = restore.Vector2, restore.Vector3, restore.Color
    env = nil
    restore = nil
  end)

  it('test_each_leg_sends_its_own_route_id', function()
    local seq = 0
    for _, route in ipairs(env.routes) do
      for _, leg in ipairs({ { point = route.Outbound, action = 'Board', text = '渡船 · 乘船' },
          { point = route.Return, action = 'Return', text = '渡船 · 返程' } }) do
        stand(leg.point)
        local button = child('BtnFerry' .. leg.point.AnchorName)
        assert.is_not_nil(button)
        assert.same(leg.text, button:FindFirstChild('LabelButtonText', false).Text)
        assert.is_true(Eui.click(button))
        seq = seq + 1
        assert.same({ action = leg.action, route_id = route.Id, seq = seq }, env.sent[#env.sent])
      end
    end
    assert.same(12, #env.sent)
  end)

  it('test_leg_bubble_shows_only_within_its_radius', function()
    local point = env.route.Outbound
    stand(point, point.Radius + 0.25, 0)
    assert.is_nil(child('BtnFerry' .. point.AnchorName))
    stand(point)
    assert.is_not_nil(child('BtnFerry' .. point.AnchorName))
    stand(point, point.Radius + 0.25, 0)
    assert.is_nil(child('BtnFerry' .. point.AnchorName))
  end)

  it('test_countdown_is_per_route_and_label_follows_the_soonest', function()
    local routeA, routeB = env.routes[1], env.routes[2]
    state({ phase = 'countdown', route_id = routeA.Id, seconds = 5 })
    state({ phase = 'countdown', route_id = routeB.Id, seconds = 8 })
    env.writer:advance_clock(4)
    assert.same('前往虾池 1 秒', child('FerryCountdown').Text)
    env.writer:advance_clock(1)
    assert.same('前往蟹湖 3 秒', child('FerryCountdown').Text)
    env.writer:advance_clock(3)
    assert.is_nil(child('FerryCountdown'))
    state({ phase = 'countdown', seconds = 5 })
    assert.is_nil(child('FerryCountdown'))
  end)

  it('test_stale_terminal_does_not_clear_or_announce_a_new_operation', function()
    state({ phase = 'countdown', route_id = env.route.Id, operation = '1:1', seconds = 5 })
    state({ phase = 'countdown', route_id = env.route.Id, operation = '2:4', seconds = 8 })
    state({ phase = 'cancelled', route_id = env.route.Id, operation = '1:1', reason = 'payer_left' })
    env.writer:advance_clock(1)
    assert.same('前往虾池 7 秒', child('FerryCountdown').Text)
    assert.same({}, env.notices)
  end)

  it('test_shared_terminal_only_clears_matching_countdown_without_notice', function()
    state({ phase = 'countdown', route_id = env.route.Id, operation = '1:1', seconds = 5 })
    state({ phase = 'countdown', route_id = env.route.Id, operation = '2:4', seconds = 8 })
    state({ phase = 'departed', route_id = env.route.Id, operation = '1:1' })
    state({ phase = 'cancelled', route_id = env.route.Id, operation = '1:1', reason = 'empty' })
    env.writer:advance_clock(1)
    assert.same('前往虾池 7 秒', child('FerryCountdown').Text)
    state({ phase = 'departed', route_id = env.route.Id, operation = '2:4' })
    assert.is_nil(child('FerryCountdown'))
    state({ phase = 'countdown', route_id = env.route.Id, operation = '3:1', seconds = 4 })
    state({ phase = 'cancelled', route_id = env.route.Id, operation = '3:1', reason = 'anchor' })
    assert.is_nil(child('FerryCountdown'))
    assert.same({}, env.notices)
  end)

  it('test_personal_results_name_arrival_and_refund_without_claiming_shared_refund', function()
    result({ ok = true, action = 'Board', route_id = env.route.Id, operation = { id = '1:1' } })
    result({ ok = false, action = 'Board', route_id = env.route.Id, reason = 'not_aboard' })
    result({ ok = false, action = 'Board', route_id = env.route.Id, reason = 'anchor' })
    result({ ok = false, action = 'Board', route_id = env.route.Id, reason = 'interrupted' })
    result({ ok = false, action = 'Board', route_id = env.route.Id, reason = 'teleport' })
    result({ ok = false, action = 'Return', route_id = env.route.Id, reason = 'teleport' })
    assert.same({ '已经到虾池了', '没赶上船，船票已退', '航班取消，船票已退',
      '上次航班已取消，船票已退', '传送失败，船票已退', '传送失败，金币已退' }, env.notices)
  end)

  it('test_notices_name_the_route_and_its_destination', function()
    state({ phase = 'countdown', route_id = env.route.Id, seconds = 5 })
    state({ phase = 'departed', route_id = env.route.Id })
    state({ phase = 'cancelled', route_id = env.routes[2].Id })
    assert.same({}, env.notices)
    result({ ok = true, action = 'Board', route_id = env.route.Id, seconds = 5 })
    result({ ok = true, action = 'Return', route_id = env.route.Id, price = 10 })
    result({ ok = false, action = 'Board', route_id = 'fishPond>volcanoIsland', reason = 'route' })
    result({ ok = false, action = 'Return', route_id = env.route.Id, reason = 'coin' })
    assert.same({ '船票已交，5 秒后开船', '已经回到鱼塘，金币 -10',
      '当前航线暂不可用，请稍后再试', '金币不够，船家不开船' }, env.notices)
  end)

  it('test_countdown_label_is_created_on_demand_and_destroyed_when_it_ends', function()
    assert.is_nil(child('FerryCountdown'))
    state({ phase = 'countdown', route_id = env.route.Id, seconds = 5 })
    local bg = child('FerryCountdownBg')
    local label = child('FerryCountdown')
    assert.is_not_nil(bg)
    assert.is_not_nil(label)
    assert.is_true(label.Visible)
    local MainHudLayout = require('client.rules.main_hud_layout')
    local layout = MainHudLayout.compute({ width = 1920, height = 1080 })
    assert.same(layout.rects.hint_secondary.y, bg.Position.y)
    assert.is_true(bg.Position.y < layout.rects.hint_primary.y)
    env.writer:advance_clock(5)
    assert.is_true(label.Destroyed)
    assert.is_nil(child('FerryCountdown'))
  end)

  it('test_leg_bubble_yields_and_recovers_while_player_stands_still', function()
    local point = env.route.Outbound
    local pos = env.anchor_positions[point.AnchorName]
    stand(point)
    assert.is_not_nil(child('BtnFerry' .. point.AnchorName))

    -- 玩家静止时更高优先级动态交互出现，渡船气泡立即让位隐藏
    env.arbiter:set_source('rescue', {
      { id = 'downed-1', kind = 'rescue', position = pos, radius = 3 },
    })
    assert.is_nil(child('BtnFerry' .. point.AnchorName))

    -- 动态交互结束后渡船气泡自动恢复
    env.arbiter:clear_source('rescue')
    assert.is_not_nil(child('BtnFerry' .. point.AnchorName))
  end)

  local function preload_reports()
    local rows = {}
    for _, payload in ipairs(env.sent) do
      if payload.action == 'Preloaded' then rows[#rows + 1] = payload end
    end
    return rows
  end

  it('test_aboard_passenger_reports_preloaded_each_second_once_destination_is_loaded', function()
    local route = env.route
    stand(route.Outbound, route.Outbound.BoatRange - 0.5, 0)
    state({ phase = 'countdown', route_id = route.Id, operation = '1:1', seconds = 5 })
    assert.same({}, preload_reports())
    env.loaded[route.ToZoneId] = true
    env.writer:advance_clock(1)
    assert.same({ { action = 'Preloaded', route_id = route.Id, operation = '1:1' } }, preload_reports())
    env.writer:advance_clock(1)
    assert.same(2, #preload_reports())
    state({ phase = 'departed', route_id = route.Id, operation = '1:1' })
    env.writer:advance_clock(2)
    assert.same(2, #preload_reports())
  end)

  it('test_passenger_off_the_boat_or_without_operation_never_reports', function()
    local route = env.route
    env.loaded[route.ToZoneId] = true
    stand(route.Outbound, route.Outbound.BoatRange + 0.5, 0)
    state({ phase = 'countdown', route_id = route.Id, operation = '1:1', seconds = 5 })
    env.writer:advance_clock(2)
    assert.same({}, preload_reports())
    stand(route.Outbound)
    state({ phase = 'countdown', route_id = env.routes[2].Id, seconds = 5 })
    env.writer:advance_clock(1)
    local reports = preload_reports()
    assert.same(2, #reports)
    for _, row in ipairs(reports) do
      assert.same({ action = 'Preloaded', route_id = route.Id, operation = '1:1' }, row)
    end
  end)

  it('test_waiting_phase_shows_remaining_cap_and_keeps_reporting', function()
    local route = env.route
    stand(route.Outbound)
    state({ phase = 'countdown', route_id = route.Id, operation = '1:1', seconds = 5 })
    env.writer:advance_clock(5)
    state({ phase = 'waiting', route_id = route.Id, operation = '1:1', seconds = 5 })
    env.writer:advance_clock(1)
    assert.same('等同船乘客载入虾池 4 秒', child('FerryCountdown').Text)
    assert.same({}, preload_reports())
    env.loaded[route.ToZoneId] = true
    env.writer:advance_clock(1)
    assert.same(1, #preload_reports())
    state({ phase = 'departed', route_id = route.Id, operation = '1:1' })
    assert.is_nil(child('FerryCountdown'))
  end)

  it('test_sailing_phase_shows_dismount_and_embark_buttons', function()
    local route = env.route
    stand(route.Outbound)
    local embark = child('BtnFerryEmbark' .. route.Outbound.AnchorName)
    assert.is_not_nil(embark)
    assert.is_true(Eui.click(embark))
    assert.same({ action = 'Embark', route_id = route.Id, seq = 1 }, env.sent[#env.sent])

    state({ phase = 'sailing', route_id = route.Id, operation = '1:1', seconds = 10 })
    assert.same('前往虾池航行中 10 秒', child('FerryCountdown').Text)
    assert.same('中途下车（船），概不负责！', child('FerryCountdownWarning').Text)
    local dismount = child('BtnFerryDismount')
    assert.is_not_nil(dismount)
    assert.is_true(Eui.click(dismount))
    assert.same({ action = 'Dismount', route_id = route.Id, seq = 2 }, env.sent[#env.sent])

    result({ ok = false, action = 'Dismount', route_id = route.Id, reason = 'mid_voyage' })
    assert.same('中途下车（船），概不负责！已送回出发区', env.notices[#env.notices])
    state({ phase = 'departed', route_id = route.Id, operation = '1:1' })
    assert.is_nil(child('BtnFerryDismount'))
  end)

  it('test_root_destroy_reclaims_legs_countdown_and_event_listeners', function()
    stand(env.route.Outbound)
    state({ phase = 'countdown', route_id = env.route.Id, seconds = 5 })
    local button = child('BtnFerry' .. env.route.Outbound.AnchorName)
    local label = child('FerryCountdown')
    env.root:Destroy()
    assert.is_true(button.Destroyed)
    assert.is_true(label.Destroyed)
    local sent, notices = #env.sent, #env.notices
    env.writer:ingest_event('FerryResult', { ok = true, action = 'Board', route_id = env.route.Id })
    assert.same(sent, #env.sent)
    assert.same(notices, #env.notices)
  end)
end)
