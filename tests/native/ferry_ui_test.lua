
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
    for _, name in ipairs({ 'common.rules.game_cfg', 'client.store.client_store', 'client.views.ferry_copy', 'client.views.ferry' }) do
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
    env.ui_coord = { interact_arbiter = env.arbiter }
    env.view = RootView.mount(env.root, env.store, {
      ui_coord = env.ui_coord,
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
    for index, route in ipairs(env.routes) do
      local is_land = index <= 2
      for _, leg in ipairs({
        { point = route.Outbound, action = 'Board', text = is_land and '摆渡车 · 乘车' or '摆渡船 · 乘船', outbound = true },
        { point = route.Return, action = 'Return', text = is_land and '摆渡车 · 返程' or '摆渡船 · 返程', outbound = false },
      }) do
        stand(leg.point)
        local button = child('BtnFerry' .. leg.point.AnchorName)
        assert.is_not_nil(button)
        assert.are.equal(260, button.Size.x)
        assert.same(leg.text, button:FindFirstChild('LabelButtonText', false).Text)
        if leg.outbound then
          assert.is_nil(child('BtnFerryEmbark' .. leg.point.AnchorName))
        end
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
    local land_route, water_route = env.routes[1], env.routes[3]
    result({ ok = true, action = 'Board', route_id = land_route.Id, operation = { id = '1:1' } })
    result({ ok = false, action = 'Board', route_id = land_route.Id, reason = 'not_aboard' })
    result({ ok = false, action = 'Board', route_id = land_route.Id, reason = 'anchor' })
    result({ ok = false, action = 'Board', route_id = land_route.Id, reason = 'interrupted' })
    result({ ok = false, action = 'Board', route_id = land_route.Id, reason = 'teleport' })
    result({ ok = false, action = 'Return', route_id = land_route.Id, reason = 'teleport' })
    result({ ok = false, action = 'Board', route_id = water_route.Id, reason = 'not_aboard' })
    result({ ok = false, action = 'Board', route_id = water_route.Id, reason = 'teleport' })
    assert.same({
      '已经到虾池了', '没赶上车，船票已退', '航班取消，船票已退',
      '上次航班已取消，船票已退', '传送失败，船票已退', '传送失败，金币已退',
      '没赶上船，船票已退', '传送失败，船票已退',
    }, env.notices)
  end)

  it('test_notices_name_the_route_and_its_destination', function()
    local land_route, water_route = env.routes[1], env.routes[3]
    state({ phase = 'countdown', route_id = land_route.Id, seconds = 5 })
    state({ phase = 'departed', route_id = land_route.Id })
    state({ phase = 'cancelled', route_id = env.routes[2].Id })
    assert.same({}, env.notices)
    result({ ok = true, action = 'Board', route_id = land_route.Id, seconds = 5 })
    result({ ok = true, action = 'Return', route_id = land_route.Id, price = 10 })
    result({ ok = true, action = 'Embark', route_id = land_route.Id })
    result({ ok = true, action = 'Dismount', route_id = land_route.Id })
    result({ ok = false, action = 'Board', route_id = 'fishPond>volcanoIsland', reason = 'route' })
    result({ ok = false, action = 'Return', route_id = land_route.Id, reason = 'coin' })
    result({ ok = false, action = 'Board', route_id = land_route.Id, reason = 'ticket' })
    result({ ok = false, action = 'Board', route_id = land_route.Id, reason = 'range' })
    result({ ok = false, action = 'Board', route_id = land_route.Id, reason = 'sailing' })
    result({ ok = false, action = 'Board', route_id = land_route.Id, reason = 'downed' })
    result({ ok = false, action = 'Dismount', route_id = land_route.Id, reason = 'not_aboard' })
    result({ ok = false, action = 'Dismount', route_id = land_route.Id, reason = 'downed_evac' })
    result({ ok = true, action = 'Board', route_id = water_route.Id, seconds = 5 })
    result({ ok = true, action = 'Embark', route_id = water_route.Id })
    result({ ok = true, action = 'Dismount', route_id = water_route.Id })
    result({ ok = false, action = 'Return', route_id = water_route.Id, reason = 'coin' })
    result({ ok = false, action = 'Board', route_id = water_route.Id, reason = 'ticket' })
    result({ ok = false, action = 'Board', route_id = water_route.Id, reason = 'range' })
    result({ ok = false, action = 'Board', route_id = water_route.Id, reason = 'sailing' })
    result({ ok = false, action = 'Board', route_id = water_route.Id, reason = 'downed' })
    result({ ok = false, action = 'Dismount', route_id = water_route.Id, reason = 'not_aboard' })
    result({ ok = false, action = 'Dismount', route_id = water_route.Id, reason = 'downed_evac' })
    assert.same({
      '船票已交，5 秒后发车', '已经回到鱼塘，金币 -10', '已登上摆渡车', '已下车',
      '当前航线暂不可用，请稍后再试', '金币不够，司机不发车',
      '需要本区船票（本区首领信物喂钓鱼佬可换）', '离车太远了',
      '这条航线已经在行驶或倒计时了，等下一班', '当前状态无法上车',
      '你当前不在车上', '乘车途中倒地，已送回出发区',
      '船票已交，5 秒后开船', '已登上摆渡船', '已下船', '金币不够，船家不开船',
      '需要本区船票（本区首领信物喂钓鱼佬可换）', '离船太远了',
      '这条航线已经在航行或倒计时了，等下一班', '当前状态无法登船',
      '你当前不在船上', '乘船途中倒地，已送回出发区',
    }, env.notices)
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
    -- EUI Y 轴向上：常驻警告位于倒计时胶囊上方，下车/下船按钮位于胶囊下方且避开顶部 hint_primary Toast
    local warning = child('FerryCountdownWarning')
    local dismount = child('BtnFerryDismount')
    assert.is_not_nil(warning)
    assert.is_not_nil(dismount)
    assert.is_true(warning.Position.y > bg.Size.y)
    assert.is_true(dismount.Position.y < 0)
    assert.same('下车', dismount:FindFirstChild('LabelButtonText', false).Text)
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
    assert.same('等同车乘客载入虾池 4 秒', child('FerryCountdown').Text)
    assert.same({}, preload_reports())
    env.loaded[route.ToZoneId] = true
    env.writer:advance_clock(1)
    assert.same(1, #preload_reports())
    state({ phase = 'departed', route_id = route.Id, operation = '1:1' })
    assert.is_nil(child('FerryCountdown'))

    local water_route = env.routes[3]
    state({ phase = 'waiting', route_id = water_route.Id, operation = '2:1', seconds = 6 })
    assert.same('等同船乘客载入树林岛 6 秒', child('FerryCountdown').Text)
    state({ phase = 'departed', route_id = water_route.Id, operation = '2:1' })
    assert.is_nil(child('FerryCountdown'))
  end)

  it('test_sailing_phase_shows_adaptive_dismount_and_preserves_warning', function()
    local land_route, water_route = env.routes[1], env.routes[3]
    stand(land_route.Outbound)
    assert.is_nil(child('BtnFerryEmbark' .. land_route.Outbound.AnchorName))

    -- 陆路行驶中：顶栏显示行驶中文案、保留常驻警告原句、按钮显示「下车」
    state({ phase = 'sailing', route_id = land_route.Id, operation = '1:1', seconds = 5 })
    assert.same('前往虾池行驶中 5 秒', child('FerryCountdown').Text)
    assert.same('中途下车（船），概不负责！', child('FerryCountdownWarning').Text)
    local dismount = child('BtnFerryDismount')
    assert.is_not_nil(dismount)
    assert.same('下车', dismount:FindFirstChild('LabelButtonText', false).Text)
    assert.is_true(Eui.click(dismount))
    assert.same({ action = 'Dismount', route_id = land_route.Id, seq = 1 }, env.sent[#env.sent])

    -- 同时存在水路航行（剩余更久）：陆路结束后顶栏无缝切到水路「航行中」+「下船」
    state({ phase = 'sailing', route_id = water_route.Id, operation = '2:1', seconds = 10 })
    state({ phase = 'departed', route_id = land_route.Id, operation = '1:1' })
    assert.same('前往树林岛航行中 10 秒', child('FerryCountdown').Text)
    assert.same('中途下车（船），概不负责！', child('FerryCountdownWarning').Text)
    assert.same('下船', child('BtnFerryDismount'):FindFirstChild('LabelButtonText', false).Text)
    assert.is_true(Eui.click(child('BtnFerryDismount')))
    assert.same({ action = 'Dismount', route_id = water_route.Id, seq = 2 }, env.sent[#env.sent])

    result({ ok = false, action = 'Dismount', route_id = land_route.Id, reason = 'mid_voyage' })
    assert.same('中途下车（船），概不负责！已送回出发区', env.notices[#env.notices])
    state({ phase = 'departed', route_id = water_route.Id, operation = '2:1' })
    assert.is_nil(child('BtnFerryDismount'))
  end)

  it('test_root_destroy_reclaims_legs_countdown_and_event_listeners', function()
    local water_route = env.routes[3]
    stand(water_route.Outbound)
    state({ phase = 'countdown', route_id = water_route.Id, seconds = 5 })
    local button = child('BtnFerry' .. water_route.Outbound.AnchorName)
    local label = child('FerryCountdown')
    assert.is_not_nil(button)
    assert.is_not_nil(label)
    env.root:Destroy()
    assert.is_true(button.Destroyed)
    assert.is_true(label.Destroyed)
    local sent, notices = #env.sent, #env.notices
    env.writer:ingest_event('FerryResult', { ok = true, action = 'Board', route_id = water_route.Id })
    assert.same(sent, #env.sent)
    assert.same(notices, #env.notices)
  end)

  it('test_outbound_deck_trigger_and_countdown_hides_bubble_on_deck_while_shore_shows_hitchhike', function()
    local FerryVehicleRules = require('common.rules.ferry_vehicle_rules')
    local land_route, water_route = env.routes[1], env.routes[3]
    local land_plan = assert(FerryVehicleRules.build_route_plan(land_route, env.zone_snapshot))
    local water_plan = assert(FerryVehicleRules.build_route_plan(water_route, env.zone_snapshot))

    -- 水路 R3：玩家直接站在外推入海停泊甲板（远离岸边锚点 13m > Radius 5m），未开班应展示「摆渡船 · 乘船」并发 Board
    local water_deck = FerryVehicleRules.compute_embark_pos(water_plan.dock_start, water_plan.vehicle_spec)
    env.writer:update_spatial(water_deck)
    local water_btn = child('BtnFerry' .. water_route.Outbound.AnchorName)
    assert.is_not_nil(water_btn)
    assert.is_nil(child('BtnFerryEmbark' .. water_route.Outbound.AnchorName))
    assert.same('摆渡船 · 乘船', water_btn:FindFirstChild('LabelButtonText', false).Text)
    assert.is_true(Eui.click(water_btn))
    assert.same({ action = 'Board', route_id = water_route.Id, seq = 1 }, env.sent[#env.sent])

    -- 进入 countdown：甲板上的玩家 3D 气泡立即隐藏，仅保留顶栏倒计时、常驻警告与「下船」按钮
    state({ phase = 'countdown', route_id = water_route.Id, operation = 'w:1', seconds = 5 })
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    assert.is_not_nil(child('FerryCountdownBg'))
    assert.same('中途下车（船），概不负责！', child('FerryCountdownWarning').Text)
    assert.same('下船', child('BtnFerryDismount'):FindFirstChild('LabelButtonText', false).Text)

    -- 岸边未登乘玩家靠近水路锚点：展示「摆渡船 · 搭船」并点击发送 Embark
    stand(water_route.Outbound)
    local hitch_boat_btn = child('BtnFerry' .. water_route.Outbound.AnchorName)
    assert.is_not_nil(hitch_boat_btn)
    assert.same('摆渡船 · 搭船', hitch_boat_btn:FindFirstChild('LabelButtonText', false).Text)
    assert.is_true(Eui.click(hitch_boat_btn))
    assert.same({ action = 'Embark', route_id = water_route.Id, seq = 2 }, env.sent[#env.sent])

    -- 进入 waiting 期：岸边仍可搭船，走回外推甲板立即隐藏
    state({ phase = 'waiting', route_id = water_route.Id, operation = 'w:1', seconds = 6 })
    assert.is_not_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    assert.same('摆渡船 · 搭船', child('BtnFerry' .. water_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)
    env.writer:update_spatial(water_deck)
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    state({ phase = 'cancelled', route_id = water_route.Id, operation = 'w:1', reason = 'empty' })

    -- 陆路 R1：车甲板上进入 countdown 立即隐藏气泡；退回同交互圈内路面（Y=1.08）稳定显示「摆渡车 · 搭车」并发 Embark
    local land_deck = FerryVehicleRules.compute_embark_pos(land_plan.dock_start, land_plan.vehicle_spec)
    env.writer:update_spatial(land_deck)
    assert.same('摆渡车 · 乘车', child('BtnFerry' .. land_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)
    state({ phase = 'countdown', route_id = land_route.Id, operation = 'l:1', seconds = 5 })
    assert.is_nil(child('BtnFerry' .. land_route.Outbound.AnchorName))
    assert.same('下车', child('BtnFerryDismount'):FindFirstChild('LabelButtonText', false).Text)

    local land_anchor = env.anchor_positions[land_route.Outbound.AnchorName]
    env.writer:update_spatial(vec(land_anchor.x + 1.5, 1.08, land_anchor.z + 1.0))
    local hitch_cart_btn = child('BtnFerry' .. land_route.Outbound.AnchorName)
    assert.is_not_nil(hitch_cart_btn)
    assert.same('摆渡车 · 搭车', hitch_cart_btn:FindFirstChild('LabelButtonText', false).Text)
    assert.is_true(Eui.click(hitch_cart_btn))
    assert.same({ action = 'Embark', route_id = land_route.Id, seq = 3 }, env.sent[#env.sent])
  end)

  it('test_sailing_unloading_and_returning_empty_hide_outbound_bubble_without_countdown_pill', function()
    local FerryView = require('client.views.ferry')
    local FerryVehicleRules = require('common.rules.ferry_vehicle_rules')
    local water_route = env.routes[3]
    local water_plan = assert(FerryVehicleRules.build_route_plan(water_route, env.zone_snapshot))
    local water_deck = FerryVehicleRules.compute_embark_pos(water_plan.dock_start, water_plan.vehicle_spec)

    -- 岸边触发 sailing：隐藏去程气泡，激活顶栏倒计时
    stand(water_route.Outbound)
    state({ phase = 'sailing', route_id = water_route.Id, operation = 'op:1', seconds = 12 })
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    assert.is_not_nil(child('FerryCountdownBg'))
    assert.is_true(FerryView.is_countdown_active(nil, env.ui_coord))

    -- 到岸（带 unloading_seconds）：清顶栏倒计时，但去程气泡在卸客期继续隐藏
    state({ phase = 'departed', route_id = water_route.Id, operation = 'op:1', unloading_seconds = 3 })
    assert.is_nil(child('FerryCountdownBg'))
    assert.is_false(FerryView.is_countdown_active(nil, env.ui_coord))
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))

    -- 空载返航期间：不激活顶栏倒计时，岸边与外推甲板均隐藏去程气泡，但返程锚点不受影响
    state({ phase = 'returning_empty', route_id = water_route.Id, seconds = 6 })
    assert.is_nil(child('FerryCountdownBg'))
    assert.is_false(FerryView.is_countdown_active(nil, env.ui_coord))
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    env.writer:update_spatial(water_deck)
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    stand(water_route.Return)
    assert.is_not_nil(child('BtnFerry' .. water_route.Return.AnchorName))

    -- 归位 docked：恢复岸边与外推甲板去程主按钮
    state({ phase = 'docked', route_id = water_route.Id })
    stand(water_route.Outbound)
    assert.same('摆渡船 · 乘船', child('BtnFerry' .. water_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)
    env.writer:update_spatial(water_deck)
    assert.same('摆渡船 · 乘船', child('BtnFerry' .. water_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)

    -- 中途入场直接收到 unloading / returning_empty 单播：不显顶栏胶囊、隐藏去程气泡，docked 恢复
    stand(water_route.Outbound)
    state({ phase = 'unloading', route_id = water_route.Id, seconds = 2 })
    assert.is_nil(child('FerryCountdownBg'))
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    state({ phase = 'returning_empty', route_id = water_route.Id, seconds = 5 })
    assert.is_nil(child('FerryCountdownBg'))
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    state({ phase = 'docked', route_id = water_route.Id })
    assert.is_not_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
  end)

  it('test_cancelled_restores_outbound_board_bubble_and_stale_cancel_is_ignored', function()
    local land_route = env.routes[1]

    stand(land_route.Outbound, 0, -4.5)
    state({ phase = 'countdown', route_id = land_route.Id, operation = 'op:2', seconds = 5 })
    assert.same('摆渡车 · 搭车', child('BtnFerry' .. land_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)

    -- 陈旧取消消息不重置新班次的气泡与倒计时
    state({ phase = 'cancelled', route_id = land_route.Id, operation = 'op:1', reason = 'empty' })
    assert.same('摆渡车 · 搭车', child('BtnFerry' .. land_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)
    assert.is_not_nil(child('FerryCountdownBg'))

    -- 匹配取消消息立即恢复未开班「摆渡车 · 乘车」
    state({ phase = 'cancelled', route_id = land_route.Id, operation = 'op:2', reason = 'empty' })
    assert.is_nil(child('FerryCountdownBg'))
    assert.same('摆渡车 · 乘车', child('BtnFerry' .. land_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)
    assert.is_true(Eui.click(child('BtnFerry' .. land_route.Outbound.AnchorName)))
    assert.same({ action = 'Board', route_id = land_route.Id, seq = 1 }, env.sent[#env.sent])
  end)

  it('test_water_route_extrapolated_berth_reports_preloaded_in_countdown_and_waiting', function()
    local FerryVehicleRules = require('common.rules.ferry_vehicle_rules')
    local water_route = env.routes[3]
    local water_plan = assert(FerryVehicleRules.build_route_plan(water_route, env.zone_snapshot))
    local water_deck = FerryVehicleRules.compute_embark_pos(water_plan.dock_start, water_plan.vehicle_spec)

    env.loaded[water_route.ToZoneId] = true
    env.writer:update_spatial(water_deck)

    -- countdown 期间：玩家站在水路外推入海停泊甲板（距岸边锚点 13m > BoatRange 6m），仍正常触发 Preloaded 上报
    state({ phase = 'countdown', route_id = water_route.Id, operation = 'w:1', seconds = 5 })
    assert.same({ { action = 'Preloaded', route_id = water_route.Id, operation = 'w:1' } }, preload_reports())
    env.writer:advance_clock(1)
    assert.same(2, #preload_reports())

    -- waiting 期间继续上报
    state({ phase = 'waiting', route_id = water_route.Id, operation = 'w:1', seconds = 6 })
    assert.same(3, #preload_reports())
    env.writer:advance_clock(1)
    assert.same(4, #preload_reports())

    -- sailing / unloading / returning_empty 期间不再上报
    state({ phase = 'sailing', route_id = water_route.Id, operation = 'w:1', seconds = 10 })
    env.writer:advance_clock(2)
    assert.same(4, #preload_reports())
    state({ phase = 'departed', route_id = water_route.Id, operation = 'w:1', unloading_seconds = 3 })
    env.writer:advance_clock(2)
    state({ phase = 'returning_empty', route_id = water_route.Id, seconds = 6 })
    env.writer:advance_clock(2)
    assert.same(4, #preload_reports())
  end)

  it('test_sailing_overtime_keeps_outbound_hidden_until_server_terminal_and_expired_dismount_cleans_phase', function()
    local land_route = env.routes[1]
    local water_route = env.routes[3]

    -- 1) sailing 估算倒计时归零时不把 route_phases 清回 docked，继续隐藏去程气泡直至服务端下发 departed / docked
    stand(water_route.Outbound)
    state({ phase = 'sailing', route_id = water_route.Id, operation = 'ov:1', seconds = 3 })
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    env.writer:advance_clock(5)
    assert.is_nil(child('FerryCountdownBg'))
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    -- 收到中途入场 0 秒 sailing 同步同样保持隐藏且不弹 0 秒胶囊
    state({ phase = 'sailing', route_id = water_route.Id, operation = 'ov:1', seconds = 0 })
    assert.is_nil(child('FerryCountdownBg'))
    assert.is_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
    -- 服务端终结事件到达后恢复
    state({ phase = 'departed', route_id = water_route.Id, operation = 'ov:1' })
    assert.is_not_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))

    -- 2) countdown 过期瞬间（时钟已超 ends_at 但秒脉冲尚未触发）点击下车按钮：不发过期 Dismount 且清理倒计时与阶段恢复乘车气泡
    local land_anchor = env.anchor_positions[land_route.Outbound.AnchorName]
    env.writer:update_spatial(vec(land_anchor.x, 1.08, land_anchor.z))
    state({ phase = 'countdown', route_id = land_route.Id, operation = 'cd:1', seconds = 0.5 })
    local dismount = child('BtnFerryDismount')
    assert.is_not_nil(dismount)
    assert.same('摆渡车 · 搭车', child('BtnFerry' .. land_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)
    env.writer:advance_clock(0.6) -- 小于 1s 不会触发 on_second，但已越过 ends_at
    local sent_before = #env.sent
    assert.is_true(Eui.click(dismount))
    assert.are.equal(sent_before, #env.sent)
    assert.is_nil(child('FerryCountdownBg'))
    assert.same('摆渡车 · 乘车', child('BtnFerry' .. land_route.Outbound.AnchorName):FindFirstChild('LabelButtonText', false).Text)

    -- 3) 重新挂载 FerryView 入口显式重置残留 ferry_route_phases
    local RootView = require('client.views.root')
    local FerryView = require('client.views.ferry')
    env.view:dispose()
    env.ui_coord.ferry_route_phases.phases[water_route.Id] = { phase = 'sailing', operation = 'stale:9' }
    env.arbiter:set_ferry_phase(water_route.Id, 'sailing')
    env.view = RootView.mount(env.root, env.store, {
      ui_coord = env.ui_coord,
      hud = { FerryView.spec() },
      docks = { ferry = FerryView.legs_spec({ zone_snapshot = env.zone_snapshot }) },
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        send_ferry = function(payload) env.sent[#env.sent + 1] = payload end,
        zone_loaded = function(zone_id) return env.loaded[zone_id] == true end,
        notify = function(text) env.notices[#env.notices + 1] = text end,
      },
      create_node = function(kind, props)
        return Eui.node({ Kind = kind, Name = props and props.Name,
          Parent = props and props.Parent, Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or '',
          Position = props and props.Position, Size = props and props.Size,
          TouchEnabled = kind == 'EUIButton' })
      end,
    })
    stand(water_route.Outbound)
    assert.is_not_nil(child('BtnFerry' .. water_route.Outbound.AnchorName))
  end)
end)
