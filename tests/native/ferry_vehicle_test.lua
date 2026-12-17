local GameCfg = require("common.rules.game_cfg")
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
local BodyRead = require("server.host.body_read")
local ServerRuntime = require("server.runtime.server_runtime")
local PlayerData = require("server.rules.player_data")
local ZoneFixtures = require("tests.support.zone_fixtures")
local SpecFixture = require("tests.support.spec_player_fixture")
local ModuleCache = require("tests.support.module_cache")

local function vec(x, y, z) return { x = x, y = y, z = z } end

--- 构造可观测物理载体双端：追踪运动段、空气墙双向免碰撞计数、触发器连接与销毁计数。
local function make_vehicle_host_double()
  local host = {
    boats = {},
    wall_pairs = {}, -- [user_id] = count
    destroyed_count = 0,
    spawn_count = 0,
  }
  function host:spawn_boat(route_id, plan, callbacks)
    host.spawn_count = host.spawn_count + 1
    local boat = {
      route_id = route_id,
      plan = plan,
      callbacks = callbacks,
      pos = vec(plan.dock_start.x, plan.dock_start.y, plan.dock_start.z),
      yaw = plan.dock_yaw or 0,
      yaw_history = {},
      alive = true,
      moving = false,
      segments_started = {},
      grants = {}, -- [character] = true
    }
    function boat:is_alive() return self.alive end
    function boat:get_position() return self.alive and vec(self.pos.x, self.pos.y, self.pos.z) or nil end
    function boat:set_position(p)
      if not self.alive then return false end
      self.pos = vec(p.x, p.y, p.z)
      return true
    end
    function boat:get_yaw() return self.yaw end
    function boat:set_yaw(y)
      if not self.alive then return false end
      self.yaw = y
      self.yaw_history[#self.yaw_history + 1] = y
      return true
    end
    function boat:start_segment(velocity, duration)
      if not self.alive then return false end
      self.moving = true
      self.segments_started[#self.segments_started + 1] = { velocity = velocity, duration = duration }
      return true
    end
    function boat:stop_motion() self.moving = false; return true end
    function boat:is_floor_deck(ch)
      return self.alive and ch ~= nil and ch._floor_boat == self
    end
    function boat:grant_wall_pass(ch)
      self.grants[ch] = true
      host.wall_pairs[ch] = (host.wall_pairs[ch] or 0) + 1
      return plan.wall_names
    end
    function boat:revoke_wall_pass(ch)
      if self.grants[ch] then
        self.grants[ch] = nil
        host.wall_pairs[ch] = math.max(0, (host.wall_pairs[ch] or 1) - 1)
      end
    end
    function boat:destroy()
      if not self.alive then return end
      self.alive = false
      self.moving = false
      host.destroyed_count = host.destroyed_count + 1
    end
    host.boats[route_id] = boat
    return boat, nil
  end
  return host
end

describe("自动摆渡载具完整联动（FerryVehicle × FerryRoute × SpecialItem）", function()
  local env
  local restore

  before_each(function()
    restore = { game = rawget(_G, "game"), Vector3 = rawget(_G, "Vector3"), debug = GameCfg.Debug }
    local cfg, snap = ZoneFixtures.load()
    cfg.Debug = { Enabled = false }
    _G.Vector3 = { New = vec }

    local now, values = 100, {}
    local bus = SpecFixture.make_remote_bus()
    local anchors = {}
    for _, sc in pairs(snap.Zones) do
      for _, en in ipairs(sc.Entities) do
        if en.role == "Ferry" then anchors[en.Name] = { Position = en.Position } end
      end
    end
    local route = cfg.Ferry.Routes[1]
    local start_pos = anchors[route.Outbound.AnchorName].Position
    local safe_z1 = snap.Zones[cfg.Zones[1].Id].SafeSpot

    local players, datas = {}, {}
    local svcs = {
      Task = { Spawn = function(_, f) f() end, Wait = function() end },
      World = { GetServerTime = function() return now end },
      Players = { GetPlayers = function() return players end },
      DataStoreService = {
        GetDataStore = function()
          return {
            GetAsync = function(_, k) return values[k] end,
            UpdateAsync = function(_, k, f)
              local v = f(values[k])
              if v then values[k] = v end
              return v
            end,
          }
        end,
      },
    }
    _G.game = { GetService = function(_, n) return svcs[n] end }
    local save = assert(ModuleCache.loadfile("server/host/save_host.lua"))()
    save.zone_snapshot = snap

    for i, coord in ipairs({
      { start_pos.x, start_pos.y + 1.4, start_pos.z },
      { start_pos.x + 1.0, start_pos.y + 1.4, start_pos.z + 1.0 },
      { safe_z1.x, safe_z1.y, safe_z1.z },
    }) do
      local p = SpecFixture.make_player(i, coord[1], coord[3])
      p.Character.Position = vec(coord[1], coord[2], coord[3])
      p.Character.LinearVelocity = vec(0, 0, 0)
      p.Character.SetPosition = function(self, q) self.Position = vec(q.x, q.y, q.z) end
      players[i] = p
      datas[i] = PlayerData.new(p, function() end, { zone_snapshot = snap })
      datas[i]:init()
      save:load_into(p, datas[i])
    end

    local vehicle_host = make_vehicle_host_double()
    local ferry_dispatch
    local rt = ServerRuntime.new({
      initial_now = now,
      zones = cfg.Zones,
      zone_snapshot = snap,
      remote = bus.re_util,
      save = save,
      player_data = { get_data_inst = function(_, p) return datas[p.UserId] end },
      interact = {
        find_anchor = function(_, n) return anchors[n] end,
        in_range = function(_, p, t)
          local a, q = anchors[t.AnchorName], p.Character.Position
          local reach = BodyRead.interaction_radius(p.Character, t.Radius) + (t.Slack or 0)
          return a and ((q.x - a.Position.x) ^ 2 + (q.z - a.Position.z) ^ 2 <= reach ^ 2) and a or nil
        end,
      },
      players_service = svcs.Players,
      world_service = svcs.World,
      ferry_vehicle_host = vehicle_host,
      bind_ferry_action = function(fn) ferry_dispatch = fn end,
    })
    rt:start()
    rt:mark_started()
    for i = 1, 3 do
      rt:on_player_added(players[i])
      rt:on_save_ready(players[i], datas[i])
    end

    env = {
      cfg = cfg, snap = snap, route = route, bus = bus, players = players, datas = datas,
      save = save, vehicle_host = vehicle_host, rt = rt, ferry_dispatch = ferry_dispatch,
      get_now = function() return now end,
      step = function(dt)
        now = now + dt
        rt:step(dt, now)
      end,
      send = function(uid, payload)
        return ferry_dispatch(players[uid], payload)
      end,
    }
  end)

  after_each(function()
    if env and env.rt then env.rt:shutdown() end
    GameCfg.Debug = restore.debug
    _G.game, _G.Vector3 = restore.game, restore.Vector3
    env = nil
  end)

  it("全流程：交票倒计时 -> 启航授予空气墙与禁飞 -> 多段航行 -> 到岸结算交票人与搭便船者 -> 撤销空气墙与空船返航", function()
    local route = env.route
    local boat = env.vehicle_host.boats[route.Id]
    assert.is_not_nil(boat)
    assert.are.equal(6, env.vehicle_host.spawn_count)

    -- 玩家 1、2 站上甲板，玩家 1 交船票
    env.step(0.1)
    assert.is_true(env.datas[1]:add_item(route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = route.Id, seq = 1 }))
    local op = env.bus:last_broadcast("FerryState").operation

    -- 停靠倒计时期间未授予空气墙权限
    assert.are.equal(0, env.vehicle_host.wall_pairs[env.players[1].Character] or 0)
    assert.is_false(env.rt.world.ferry:is_player_on_active_ferry(env.players[1]))

    -- 预加载上报并渡过 5 秒倒计时 -> 启航
    assert.is_true(env.send(1, { action = "Preloaded", route_id = route.Id, operation = op }))
    assert.is_true(env.send(2, { action = "Preloaded", route_id = route.Id, operation = op }))
    env.step(5.05)

    -- 启航后：广播 sailing、授予两乘客空气墙免碰撞、锁定特殊道具（禁飞/变身）
    local state = env.bus:last_broadcast("FerryState")
    assert.are.equal("sailing", state.phase)
    assert.are.equal(1, env.vehicle_host.wall_pairs[env.players[1].Character])
    assert.are.equal(1, env.vehicle_host.wall_pairs[env.players[2].Character])
    assert.is_true(env.rt.world.ferry:is_player_on_active_ferry(env.players[1]))
    assert.is_true(env.rt.world.ferry:is_player_on_active_ferry(env.players[2]))
    assert.is_false(env.rt.world.ferry:is_player_on_active_ferry(env.players[3]))
    -- 航行期间拒绝重复交票
    assert.is_true(env.datas[2]:add_item(route.Outbound.Ticket))
    assert.is_false(env.send(2, { action = "Board", route_id = route.Id, seq = 1 }))
    assert.are.equal("sailing", env.bus:last_client("FerryResult", env.players[2]).reason)

    -- 模拟物理引擎带动玩家跟随各航段到达目的码头
    for _, seg in ipairs(boat.plan.outbound_segments) do
      boat:set_position(seg.to)
      env.players[1].Character.Position = FerryVehicleRules.compute_embark_pos(seg.to)
      env.players[2].Character.Position = FerryVehicleRules.compute_embark_pos(seg.to)
      env.step(seg.duration + 0.05)
    end

    -- 到岸：写入目的区与到达记录、撤销全部空气墙免碰撞、解锁特殊道具
    assert.are.equal(route.ToZoneId, env.datas[1].data.Zone)
    assert.are.equal(route.ToZoneId, env.datas[2].data.Zone)
    assert.are.equal(1, env.datas[1].extra.travel.arrived[route.ToZoneId])
    assert.are.equal(1, env.datas[2].extra.travel.arrived[route.ToZoneId])
    assert.are.equal(0, env.vehicle_host.wall_pairs[env.players[1].Character])
    assert.are.equal(0, env.vehicle_host.wall_pairs[env.players[2].Character])
    assert.is_false(env.rt.world.ferry:is_player_on_active_ferry(env.players[1]))
    assert.are.equal("departed", env.bus:last_broadcast("FerryState").phase)

    -- 卸客停留超时 -> 赖船乘客送目的区安全点 -> 空船高速返航归位 Docked
    env.step(FerryVehicleRules.Config.UnloadHoldSec + 0.1)
    assert.same(boat.plan.to_safe_spot, env.players[1].Character.Position)
    for _, seg in ipairs(boat.plan.return_segments) do
      boat:set_position(seg.to)
      env.step(seg.duration + 0.05)
    end
    local vehicle = env.rt.world.ferry.ferry_env.vehicles[route.Id]
    assert.are.equal(FerryVehicleRules.Phase.Docked, vehicle.phase)
    assert.same(boat.plan.dock_start, boat:get_position())
  end)

  it("D1 + D2 + D3：快捷上船、航行中途主动下车送回出发区并立即撤销穿墙，交票人不退票且搭便船者继续到岸", function()
    local route = env.route
    local boat = env.vehicle_host.boats[route.Id]
    -- 玩家 3 原本在安全点（距离 > EmbarkRange），快捷上船应拒绝
    assert.is_false(env.send(3, { action = "Embark", route_id = route.Id, seq = 1 }))
    assert.are.equal("range", env.bus:last_client("FerryResult", env.players[3]).reason)

    -- 玩家 3 走到码头边 5 米内快捷上船（超过冷却时间）
    env.step(0.4)
    env.players[3].Character.Position = vec(boat.plan.dock_start.x - 5, boat.plan.dock_start.y, boat.plan.dock_start.z)
    assert.is_true(env.send(3, { action = "Embark", route_id = route.Id, seq = 2 }))
    assert.same(FerryVehicleRules.compute_embark_pos(boat.plan.dock_start), env.players[3].Character.Position)

    -- 玩家 1 交票启航（1、2、3 都在船）
    assert.is_true(env.datas[1]:add_item(route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = route.Id, seq = 1 }))
    local op = env.bus:last_broadcast("FerryState").operation
    for i = 1, 3 do env.send(i, { action = "Preloaded", route_id = route.Id, operation = op }) end
    env.step(5.05)
    assert.are.equal("sailing", env.bus:last_broadcast("FerryState").phase)

    -- 航行中途：交票人 1 主动下船（Dismount）
    assert.is_true(env.send(1, { action = "Dismount", route_id = route.Id, seq = 2 }))
    -- 立刻撤销穿墙、送回出发区安全落点、提示“中途下车”、且不退票（D3）
    assert.are.equal(0, env.vehicle_host.wall_pairs[env.players[1].Character])
    assert.same(boat.plan.from_safe_spot, env.players[1].Character.Position)
    assert.are.equal("mid_voyage", env.bus:last_client("FerryResult", env.players[1]).reason)
    assert.are.equal(0, env.datas[1]:item_count(route.Outbound.Ticket))
    assert.is_nil(env.datas[1].extra.recovery.ferry)

    -- 搭便船者 2、3 继续随船到达目的区
    for _, seg in ipairs(boat.plan.outbound_segments) do
      boat:set_position(seg.to)
      env.players[2].Character.Position = FerryVehicleRules.compute_embark_pos(seg.to)
      env.players[3].Character.Position = FerryVehicleRules.compute_embark_pos(seg.to)
      env.step(seg.duration + 0.05)
    end
    assert.are.equal(route.FromZoneId, env.datas[1].data.Zone)
    assert.are.equal(route.ToZoneId, env.datas[2].data.Zone)
    assert.are.equal(route.ToZoneId, env.datas[3].data.Zone)
    assert.are.equal(0, env.datas[1]:item_count(route.Outbound.Ticket))
  end)

  it("边缘兜底：航行中途濒死疏散、交票人航行中断线不中止航班且重连不退票、以及看门狗故障退票与 NaN 防护", function()
    local route = env.route
    local boat = env.vehicle_host.boats[route.Id]

    -- 非法 NaN / inf seq 被静默拦截
    assert.is_false(env.send(1, { action = "Embark", route_id = route.Id, seq = 0 / 0 }))
    assert.is_false(env.send(1, { action = "Dismount", route_id = route.Id, seq = math.huge }))

    -- 交票启航（1、2 在船）
    env.step(0.1)
    assert.is_true(env.datas[1]:add_item(route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = route.Id, seq = 1 }))
    local op = env.bus:last_broadcast("FerryState").operation
    env.send(1, { action = "Preloaded", route_id = route.Id, operation = op })
    env.send(2, { action = "Preloaded", route_id = route.Id, operation = op })
    env.step(5.05)

    -- 乘客 2 在航行中倒地（模拟 life_phase = "downed" -> is_alive = false），应自动疏散回出发区安全点并撤销穿墙
    local tree2 = env.rt:get_player_tree(2)
    tree2.states.life_phase:set("downed")
    env.step(0.1)
    assert.are.equal(0, env.vehicle_host.wall_pairs[env.players[2].Character])
    assert.same(boat.plan.from_safe_spot, env.players[2].Character.Position)
    assert.are.equal("downed_evac", env.bus:last_client("FerryResult", env.players[2]).reason)

    -- 交票人 1 在航行中断线重连：按 D3 航行中断线不退票
    env.rt:on_player_removing(env.players[1])
    assert.are.equal(0, env.vehicle_host.wall_pairs[env.players[1].Character])
    env.rt:on_player_added(env.players[1])
    env.rt:on_save_ready(env.players[1], env.datas[1])
    assert.are.equal(0, env.datas[1]:item_count(route.Outbound.Ticket))
    assert.is_nil(env.datas[1].extra.recovery.ferry)

    -- 跑完航程并复位回 Docked，测试第二班载体意外销毁（FaultRecovering -> 退票并重建）
    for _, seg in ipairs(boat.plan.outbound_segments) do env.step(seg.duration + 0.05) end
    env.step(FerryVehicleRules.Config.UnloadHoldSec + 0.1)
    for _, seg in ipairs(boat.plan.return_segments) do env.step(seg.duration + 0.05) end

    env.players[1].Character.Position = FerryVehicleRules.compute_embark_pos(boat.plan.dock_start)
    env.step(0.1)
    assert.is_true(env.datas[1]:add_item(route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = route.Id, seq = 10 }))
    local op2 = env.bus:last_broadcast("FerryState").operation
    env.send(1, { action = "Preloaded", route_id = route.Id, operation = op2 })
    env.step(5.05)

    -- 模拟载体意外被销毁
    env.vehicle_host.boats[route.Id].alive = false
    env.step(0.1)
    -- 故障应安全疏散并幂等退还船票，且自动重建新载体
    assert.are.equal(1, env.datas[1]:item_count(route.Outbound.Ticket))
    assert.are.equal(0, env.vehicle_host.wall_pairs[env.players[1].Character])
    assert.is_true(env.vehicle_host.boats[route.Id]:is_alive())
  end)

  it("shutdown 成对清理全部 6 条航线载体与免碰撞对", function()
    env.rt:shutdown()
    assert.are.equal(6, env.vehicle_host.destroyed_count)
    env.rt = nil
  end)

  it("FerryVehicleRig 在场景空气墙延迟就绪后能于授墙/开船前惰性补全并成对清理", function()
    local FerryVehicleRig = require("server.host.ferry_vehicle_rig")
    local walls_ready = false
    local function make_pair_unit(name)
      local u = { Name = name, pairs = {}, destroyed = false }
      function u:AddNoCollisionPairWithUnit(other) self.pairs[other] = (self.pairs[other] or 0) + 1 end
      function u:RemoveNoCollisionPairWithUnit(other) self.pairs[other] = math.max(0, (self.pairs[other] or 0) - 1) end
      function u:Destroy() self.destroyed = true end
      return u
    end
    local wall_a, wall_b = make_pair_unit("Z1_BoundaryEast"), make_pair_unit("Z2_BoundaryWest")
    local world_stub = {
      FindFirstChild = function(_, name)
        if not walls_ready then return nil end
        if name == "Z1_BoundaryEast" then return wall_a end
        if name == "Z2_BoundaryWest" then return wall_b end
        return nil
      end,
    }
    local created = {}
    local rig = FerryVehicleRig.new({
      world_service = world_stub,
      create_unit = function(unit_type, props)
        local u = make_pair_unit(props.Name or unit_type)
        u.Position = props.Position
        function u:SetPosition(p) self.Position = p end
        function u:Start() self.started = true end
        function u:Stop() self.started = false end
        created[unit_type] = u
        return u
      end,
    })
    local boat = rig:spawn_boat("fishPond>shrimpPond", {
      dock_start = { x = -560, y = 1.17, z = -10 },
      wall_names = { "Z1_BoundaryEast", "Z2_BoundaryWest" },
    })
    assert.is_not_nil(boat)
    -- 启动期场景尚未加载完：此时墙列表为空
    assert.are.equal(0, #boat.walls)

    -- 场景加载完成：发船授墙时自动惰性补全并同时对甲板与角色双向放行
    walls_ready = true
    local ch = make_pair_unit("PlayerChar")
    local granted = boat:grant_wall_pass(ch)
    assert.are.equal(2, #granted)
    assert.are.equal(1, wall_a.pairs[boat.deck])
    assert.are.equal(1, wall_b.pairs[boat.deck])
    assert.are.equal(1, wall_a.pairs[ch])
    assert.are.equal(1, ch.pairs[wall_a])

    -- 撤销与销毁均成对归零
    boat:revoke_wall_pass(ch, granted)
    assert.are.equal(0, wall_a.pairs[ch])
    assert.are.equal(0, ch.pairs[wall_a])
    boat:destroy()
    assert.are.equal(0, wall_a.pairs[boat.deck])
    assert.are.equal(0, wall_b.pairs[boat.deck])
    assert.is_true(boat.deck.destroyed)
  end)

  it("FerryVehicleRig 按水陆分型建体、显式绑定云端皮肤、保持零碰撞并同步纯 Y 轴偏航四元数", function()
    local FerryVehicleRig = require("server.host.ferry_vehicle_rig")
    local ZoneMarkers = require("common.rules.zone_markers")
    local baked_snap = ZoneMarkers.resolve_baked(GameCfg)
    local orig_quat = rawget(_G, "Quaternion")
    _G.Quaternion = {
      New = function(x, y, z, w) return { x = x, y = y, z = z, w = w } end,
    }
    local function near(a, b, eps)
      return type(a) == "number" and type(b) == "number" and math.abs(a - b) <= (eps or 1e-4)
    end
    local ok_run, err_run = pcall(function()
      local created_props = {}
      local rig = FerryVehicleRig.new({
        create_unit = function(unit_type, props)
          created_props[props.Name] = { unit_type = unit_type, props = props }
          local u = {
            Name = props.Name,
            Position = props.Position,
            Rotation = props.Rotation,
            SkinId = props.SkinId,
          }
          function u:SetPosition(p) self.Position = p end
          function u:Start() end
          function u:Stop() end
          function u:Destroy() self.destroyed = true end
          return u
        end,
      })

      -- 1) 陆路摆渡车（R1 朝东 +X, dock_yaw = +pi/2）
      local cart_plan = assert(FerryVehicleRules.build_route_plan(GameCfg.Ferry.Routes[1], baked_snap))
      local cart_boat, cart_err = rig:spawn_boat(cart_plan.route_id, cart_plan)
      assert.is_nil(cart_err)
      assert.is_not_nil(cart_boat)

      local cart_deck_p = created_props["AutoFerryDeck_" .. cart_plan.route_id].props
      local cart_hull_p = created_props["AutoFerryHull_" .. cart_plan.route_id].props
      local cart_trig_p = created_props["AutoFerryTrigger_" .. cart_plan.route_id].props
      -- 创建期先以默认零旋转挂接子壳，建体完成后再统一写入 deck.Rotation
      assert.is_nil(cart_deck_p.Rotation)
      assert.is_nil(cart_hull_p.Rotation)
      assert.same(cart_plan.vehicle_spec.deck_scale, cart_deck_p.Scale)
      assert.same(cart_plan.vehicle_spec.trigger_scale, cart_trig_p.Scale)
      assert.are.equal("custom://0h573rCD5r3yi1Qqp", cart_hull_p.RenderMeshId)
      assert.are.equal("custom://0h573rePgPFo2rgq4", cart_hull_p.SkinId)
      assert.same({ x = 0.75, y = 0.75, z = 0.75 }, cart_hull_p.Scale)
      assert.is_false(cart_hull_p.PhysicsActive)
      assert.is_false(cart_hull_p.CanCollide)
      assert.is_false(cart_hull_p.CanQuery)
      assert.is_true(cart_hull_p.ModelBindParent)

      -- 建体完成后 deck.Rotation 对齐 +pi/2（q = (0, +0.7071, 0, +0.7071)）
      assert.is_table(cart_boat.deck.Rotation)
      assert.is_true(near(0, cart_boat.deck.Rotation.x))
      assert.is_true(near(math.sin(math.pi * 0.25), cart_boat.deck.Rotation.y))
      assert.is_true(near(0, cart_boat.deck.Rotation.z))
      assert.is_true(near(math.cos(math.pi * 0.25), cart_boat.deck.Rotation.w))
      assert.is_true(near(math.pi * 0.5, cart_boat:get_yaw()))

      -- 2) 水路摆渡船（R4 朝西 -X, dock_yaw = -pi/2）
      local water_plan = assert(FerryVehicleRules.build_route_plan(GameCfg.Ferry.Routes[4], baked_snap))
      local water_boat, water_err = rig:spawn_boat(water_plan.route_id, water_plan)
      assert.is_nil(water_err)
      assert.is_not_nil(water_boat)

      local water_hull_p = created_props["AutoFerryHull_" .. water_plan.route_id].props
      local water_deck_p = created_props["AutoFerryDeck_" .. water_plan.route_id].props
      assert.same(water_plan.vehicle_spec.deck_scale, water_deck_p.Scale)
      assert.are.equal("custom://0h573nzXec7leJ4jq", water_hull_p.RenderMeshId)
      assert.are.equal("custom://0h573oIByazd0OB0V", water_hull_p.SkinId)
      assert.same({ x = 3.5, y = 3.5, z = 3.5 }, water_hull_p.Scale)
      assert.is_false(water_hull_p.PhysicsActive)
      assert.is_false(water_hull_p.CanCollide)
      assert.is_false(water_hull_p.CanQuery)
      assert.is_true(water_hull_p.ModelBindParent)
      -- 摆渡船视觉壳在绑父前预旋转 pi（使 -Z 尖船头对齐父甲板 +Z 前向），同时视觉船壳中心位于 Y=0.35m
      assert.is_nil(water_deck_p.Rotation)
      assert.is_table(water_hull_p.Rotation)
      assert.is_true(near(0, water_hull_p.Rotation.x))
      assert.is_true(near(1, math.abs(water_hull_p.Rotation.y)))
      assert.is_true(near(0, water_hull_p.Rotation.z))
      assert.is_true(near(0, water_hull_p.Rotation.w))
      assert.is_true(near(0.35, water_hull_p.Position.y))
      assert.is_true(near(-math.sin(math.pi * 0.25), water_boat.deck.Rotation.y))
      assert.is_true(near(math.cos(math.pi * 0.25), water_boat.deck.Rotation.w))

      -- 3) 动态转向与非法角拦截
      local turn_yaw = math.atan(44, 75)
      assert.is_true(water_boat:set_yaw(turn_yaw))
      assert.is_true(near(turn_yaw, water_boat:get_yaw()))
      assert.is_true(near(math.sin(turn_yaw * 0.5), water_boat.deck.Rotation.y))
      assert.is_true(near(math.cos(turn_yaw * 0.5), water_boat.deck.Rotation.w))
      assert.is_false(water_boat:set_yaw(0 / 0))
      assert.is_false(water_boat:set_yaw(math.huge))
      assert.is_true(near(turn_yaw, water_boat:get_yaw()))

      cart_boat:destroy()
      water_boat:destroy()
    end)
    _G.Quaternion = orig_quat
    if not ok_run then error(err_run) end
  end)

  it("全航程航向同步：停泊待命 -> 去程折线转弯 -> 空载返航各段 -> 归位与中止复位均对齐行进方向，OBB 判定匹配载具分型", function()
    local FerryVehicle = require("server.gameplay.shared.ferry_vehicle")
    local ZoneMarkers = require("common.rules.zone_markers")
    local baked_snap = ZoneMarkers.resolve_baked(GameCfg)
    local route2 = GameCfg.Ferry.Routes[2] -- shrimpPond>crabLake，去程 2 段（东向 + 蟹湖斜向岔道），返航 2 段
    local host = make_vehicle_host_double()
    local clock_now = 200
    local vehicle, err = FerryVehicle.mount_route(nil, {
      vehicle_host = host,
      zone_snapshot = baked_snap,
      world = { clock = { now = function() return clock_now end } },
    }, route2, {})
    assert.is_nil(err)
    assert.is_not_nil(vehicle)

    local function near(a, b, eps)
      return type(a) == "number" and type(b) == "number" and math.abs(a - b) <= (eps or 1e-4)
    end

    local boat = host.boats[route2.Id]
    assert.is_not_nil(boat)
    -- 1) 停泊待命朝向对齐去程首段（+pi/2 朝东）
    assert.is_true(near(math.pi * 0.5, boat:get_yaw()))

    -- 2) 验证 OBB 在船判定按陆路车规格与当前偏航角生效：
    --    车朝东（local +Z 沿世界 +X，半长 4.0+0.45=4.45；local +X 沿世界 -Z，半宽 2.2+0.45=2.65；最低 Y=1.35）
    local p = SpecFixture.make_player(99, boat.plan.dock_start.x, boat.plan.dock_start.z)
    p.Character.SetPosition = function(self, q) self.Position = vec(q.x, q.y, q.z) end
    -- 路面高度（Y=1.08m）即使位于车旁/车底 5m 交互圈内也判为不在车上，避免误吸附
    p.Character.Position = vec(boat.plan.dock_start.x, 1.08, boat.plan.dock_start.z)
    assert.is_false(vehicle:is_player_on_deck(p))
    -- 沿车长方向（世界 +X 4.2m，车斗站立高度）应在甲板内；+4.6m 超出收紧余量在甲板外
    p.Character.Position = vec(boat.plan.dock_start.x + 4.2, boat.plan.dock_start.y + 1.0, boat.plan.dock_start.z)
    assert.is_true(vehicle:is_player_on_deck(p))
    p.Character.Position = vec(boat.plan.dock_start.x + 4.6, boat.plan.dock_start.y + 1.0, boat.plan.dock_start.z)
    assert.is_false(vehicle:is_player_on_deck(p))
    -- 沿车侧方向（岸边下车点世界 +Z 4.5m）必须在甲板外
    p.Character.Position = vec(boat.plan.outbound_shore_spot.x, boat.plan.outbound_shore_spot.y, boat.plan.outbound_shore_spot.z)
    assert.is_false(vehicle:is_player_on_deck(p))

    -- 3) 启航与去程两段折线转弯
    p.Character.Position = FerryVehicleRules.compute_embark_pos(boat.plan.dock_start, boat.plan.vehicle_spec)
    boat.yaw_history = {}
    local started = vehicle:start_voyage("op_r2", { p }, p)
    assert.is_true(started)
    -- 去程第 1 段：朝东 +pi/2
    assert.is_true(near(math.pi * 0.5, boat:get_yaw()))
    assert.are.equal(1, #boat.yaw_history)

    local seg1 = boat.plan.outbound_segments[1]
    boat:set_position(seg1.to)
    p.Character.Position = FerryVehicleRules.compute_embark_pos(seg1.to, boat.plan.vehicle_spec)
    clock_now = clock_now + seg1.duration + 0.05
    vehicle:step(clock_now, { p })
    -- 去程第 2 段：转入蟹湖斜向岔道 atan(44, 75)
    assert.is_true(near(math.atan(44, 75), boat:get_yaw()))
    assert.are.equal(2, #boat.yaw_history)

    local seg2 = boat.plan.outbound_segments[2]
    boat:set_position(seg2.to)
    p.Character.Position = FerryVehicleRules.compute_embark_pos(seg2.to, boat.plan.vehicle_spec)
    clock_now = clock_now + seg2.duration + 0.05
    vehicle:step(clock_now, { p })
    assert.are.equal(FerryVehicleRules.Phase.Unloading, vehicle.phase)

    -- 4) 卸客期满进入空载返航两段，每段反转对齐返航速度
    clock_now = clock_now + FerryVehicleRules.Config.UnloadHoldSec + 0.05
    vehicle:step(clock_now, { p })
    assert.are.equal(FerryVehicleRules.Phase.ReturningEmpty, vehicle.phase)
    assert.is_true(near(math.atan(-44, -75), boat:get_yaw()))

    local rseg1 = boat.plan.return_segments[1]
    boat:set_position(rseg1.to)
    clock_now = clock_now + rseg1.duration + 0.05
    vehicle:step(clock_now, { p })
    assert.is_true(near(-math.pi * 0.5, boat:get_yaw()))

    local rseg2 = boat.plan.return_segments[2]
    boat:set_position(rseg2.to)
    clock_now = clock_now + rseg2.duration + 0.05
    vehicle:step(clock_now, { p })
    -- 5) 返航归位 Docked 后恢复停泊待命朝向 dock_yaw (+pi/2)
    assert.are.equal(FerryVehicleRules.Phase.Docked, vehicle.phase)
    assert.is_true(near(math.pi * 0.5, boat:get_yaw()))

    -- 6) 中途 abort_voyage 复位同样恢复停泊待命朝向 dock_yaw
    p.Character.Position = FerryVehicleRules.compute_embark_pos(boat.plan.dock_start, boat.plan.vehicle_spec)
    assert.is_true(vehicle:start_voyage("op_r2_abort", { p }, p))
    boat:set_position(seg1.to)
    p.Character.Position = FerryVehicleRules.compute_embark_pos(seg1.to, boat.plan.vehicle_spec)
    clock_now = clock_now + seg1.duration + 0.05
    vehicle:step(clock_now, { p })
    assert.is_true(near(math.atan(44, 75), boat:get_yaw()))
    vehicle:abort_voyage("op_r2_abort", "test_abort")
    assert.are.equal(FerryVehicleRules.Phase.Docked, vehicle.phase)
    assert.is_true(near(math.pi * 0.5, boat:get_yaw()))

    vehicle:dispose()
  end)

  it("未开班 Board：岸边交互圈与外推停泊甲板均可交票自动登乘且不触发操作冷却，缺票/繁忙/濒死拒绝且坐标不变", function()
    local water_route = env.cfg.Ferry.Routes[3] -- crabLake>forestIsland，水路外推 +13m
    local water_boat = env.vehicle_host.boats[water_route.Id]
    assert.is_not_nil(water_boat)
    local out_anchor = water_boat.plan.outbound_anchor
    local dock_start = water_boat.plan.dock_start
    local expected_embark = FerryVehicleRules.compute_embark_pos(dock_start, water_boat.plan.vehicle_spec)

    -- 1) 缺票拒绝且坐标不变
    local shore_pos = vec(out_anchor.x + 2.0, out_anchor.y, out_anchor.z)
    env.players[1].Character.Position = vec(shore_pos.x, shore_pos.y, shore_pos.z)
    assert.is_false(env.send(1, { action = "Board", route_id = water_route.Id, seq = 1 }))
    assert.are.equal("ticket", env.bus:last_client("FerryResult", env.players[1]).reason)
    assert.same(shore_pos, env.players[1].Character.Position)

    -- 2) 濒死拒绝且不扣票、坐标不变
    assert.is_true(env.datas[1]:add_item(water_route.Outbound.Ticket))
    local tree1 = env.rt:get_player_tree(1)
    tree1.states.life_phase:set("downed")
    assert.is_false(env.send(1, { action = "Board", route_id = water_route.Id, seq = 2 }))
    assert.are.equal("downed", env.bus:last_client("FerryResult", env.players[1]).reason)
    assert.are.equal(1, env.datas[1]:item_count(water_route.Outbound.Ticket))
    assert.same(shore_pos, env.players[1].Character.Position)
    tree1.states.life_phase:set("alive")

    -- 3) 岸边交互圈存活交票 -> 扣票、启动 5 秒倒计时、立即自动移至甲板登乘坐标并记入已登乘
    assert.is_true(env.send(1, { action = "Board", route_id = water_route.Id, seq = 3 }))
    assert.are.equal(0, env.datas[1]:item_count(water_route.Outbound.Ticket))
    local state = env.bus:last_broadcast("FerryState")
    assert.are.equal("countdown", state.phase)
    assert.are.equal(water_route.Id, state.route_id)
    assert.are.equal(5, state.seconds)
    assert.same(expected_embark, env.players[1].Character.Position)
    local vehicle = env.rt.world.ferry.ferry_env.vehicles[water_route.Id]
    assert.is_true(vehicle:is_player_aboard(env.players[1]))

    -- 4) 自动登乘不触发 action_cd，同帧立刻点 Dismount 不被 cooldown 误挡；且航线繁忙时玩家 2 交票被拒且坐标不变
    local p2_shore = vec(out_anchor.x - 1.5, out_anchor.y, out_anchor.z)
    env.players[2].Character.Position = vec(p2_shore.x, p2_shore.y, p2_shore.z)
    assert.is_true(env.datas[2]:add_item(water_route.Outbound.Ticket))
    assert.is_false(env.send(2, { action = "Board", route_id = water_route.Id, seq = 1 }))
    assert.are.equal("sailing", env.bus:last_client("FerryResult", env.players[2]).reason)
    assert.are.equal(1, env.datas[2]:item_count(water_route.Outbound.Ticket))
    assert.same(p2_shore, env.players[2].Character.Position)

    -- 立刻 Dismount（dt=0，验证自动登乘未写入 action_cd）
    assert.is_true(env.send(1, { action = "Dismount", route_id = water_route.Id, seq = 4 }))
    -- 倒计时结束后无人登乘 -> 取消回到 Docked
    env.step(5.05)
    assert.are.equal(FerryVehicleRules.Phase.Docked, vehicle.phase)

    -- 5) 已物理站在外推入海 13m 停泊甲板上的玩家发起 Board -> 成功扣票并保持在当前甲板站位不动
    local deck_stand_offset = vec(dock_start.x + 1.0, dock_start.y + 1.4, dock_start.z + 2.0)
    env.players[2].Character.Position = vec(deck_stand_offset.x, deck_stand_offset.y, deck_stand_offset.z)
    assert.is_true(env.send(2, { action = "Board", route_id = water_route.Id, seq = 2 }))
    assert.are.equal(0, env.datas[2]:item_count(water_route.Outbound.Ticket))
    assert.are.equal("countdown", env.bus:last_broadcast("FerryState").phase)
    assert.same(deck_stand_offset, env.players[2].Character.Position)
    assert.is_true(vehicle:is_player_aboard(env.players[2]))
  end)

  it("倒计时与等待期 Embark 与 Preloaded：岸边完整交互圈免票搭便船、路过未交互不吸附、外推泊位上报预加载并共同抵达", function()
    local water_route = env.cfg.Ferry.Routes[3] -- crabLake>forestIsland，dock_start 外推 +13m
    local water_boat = env.vehicle_host.boats[water_route.Id]
    local vehicle = env.rt.world.ferry.ferry_env.vehicles[water_route.Id]
    local out_anchor = water_boat.plan.outbound_anchor
    local dock_start = water_boat.plan.dock_start
    local expected_embark = FerryVehicleRules.compute_embark_pos(dock_start, water_boat.plan.vehicle_spec)

    -- 玩家 1 在岸边交票开班并自动登乘上外推船甲板
    env.players[1].Character.Position = vec(out_anchor.x, out_anchor.y, out_anchor.z)
    assert.is_true(env.datas[1]:add_item(water_route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = water_route.Id, seq = 1 }))
    local op = env.bus:last_broadcast("FerryState").operation

    -- 玩家 2 处于 3x 体型，站在岸边交互圈远端（距锚点 14m <= 15.5m，距外推泊位 27m >> EmbarkRange 10m），无票无金币
    local base_range = env.cfg.Ability.BodyScale.InteractRange
    env.players[2].Character.GetAttribute = function(_, k)
      return k == "InteractRange" and (base_range * 3) or nil
    end
    env.players[2].Character.Position = vec(out_anchor.x, out_anchor.y, out_anchor.z - 14.0)
    env.datas[2].data.coin = 50

    -- 玩家 3 路过岸边交互圈内（距锚点 2m）但不发起任何交互，推进多帧绝不被吸附
    local passerby_pos = vec(out_anchor.x + 2.0, out_anchor.y, out_anchor.z)
    env.players[3].Character.Position = vec(passerby_pos.x, passerby_pos.y, passerby_pos.z)
    env.step(1.0)
    assert.same(passerby_pos, env.players[3].Character.Position)
    assert.is_false(vehicle:is_player_aboard(env.players[3]))
    -- 岸边未登乘路人上报 Preloaded 必须被拒绝
    assert.is_false(env.send(3, { action = "Preloaded", route_id = water_route.Id, operation = op }))

    -- 玩家 2 濒死时 Embark 被拒且坐标不变；恢复存活后在倒计时期间免票且免金币 Embark 成功登乘
    local tree2 = env.rt:get_player_tree(2)
    tree2.states.life_phase:set("downed")
    assert.is_false(env.send(2, { action = "Embark", route_id = water_route.Id, seq = 1 }))
    assert.are.equal("downed", env.bus:last_client("FerryResult", env.players[2]).reason)
    tree2.states.life_phase:set("alive")
    env.step(0.4) -- 越过冷却

    assert.is_true(env.send(2, { action = "Embark", route_id = water_route.Id, seq = 2 }))
    assert.same(expected_embark, env.players[2].Character.Position)
    assert.are.equal(0, env.datas[2]:item_count(water_route.Outbound.Ticket))
    assert.are.equal(50, env.datas[2].data.coin)
    assert.is_true(vehicle:is_player_aboard(env.players[2]))

    -- 推进进入 waiting 阶段（5 秒倒计时结束但乘客尚未上报 Preloaded）
    env.step(4.0)
    assert.are.equal("waiting", env.bus:last_broadcast("FerryState").phase)
    assert.are.equal(FerryVehicleRules.Phase.Waiting, vehicle.phase)

    -- 玩家 3 直接物理走上外推停泊甲板 -> sync_boarding_snapshot 自动记入已登乘并可上报 Preloaded
    env.players[3].Character.Position = vec(dock_start.x + 1.0, dock_start.y + 1.4, dock_start.z + 1.0)
    env.step(0.1)
    assert.is_true(vehicle:is_player_aboard(env.players[3]))
    assert.is_true(env.send(1, { action = "Preloaded", route_id = water_route.Id, operation = op }))
    assert.is_true(env.send(2, { action = "Preloaded", route_id = water_route.Id, operation = op }))
    assert.is_true(env.send(3, { action = "Preloaded", route_id = water_route.Id, operation = op }))

    -- 全部就绪 -> 启航并共同抵达目的钓鱼区，持久化更新 Zone 与 arrived
    env.step(0.1)
    assert.are.equal("sailing", env.bus:last_broadcast("FerryState").phase)
    for _, seg in ipairs(water_boat.plan.outbound_segments) do
      water_boat:set_position(seg.to)
      local stand = FerryVehicleRules.compute_embark_pos(seg.to, water_boat.plan.vehicle_spec)
      for i = 1, 3 do env.players[i].Character.Position = vec(stand.x, stand.y, stand.z) end
      env.step(seg.duration + 0.05)
    end
    for i = 1, 3 do
      assert.are.equal(water_route.ToZoneId, env.datas[i].data.Zone)
      assert.are.equal(1, env.datas[i].extra.travel.arrived[water_route.ToZoneId])
    end
  end)

  it("Dismount 分流：陆路与水路启航前下车/下船放回岸边安全站位且绝不被下一帧重吸、不打断倒计时、未回甲板幂等退票一次", function()
    -- 1) 陆路 R1：模拟物理触发器已命中 + 倒计时中交票人下车，玩家 2 仍在车上
    local land_route = env.cfg.Ferry.Routes[1]
    local land_boat = env.vehicle_host.boats[land_route.Id]
    local land_vehicle = env.rt.world.ferry.ferry_env.vehicles[land_route.Id]
    local land_anchor = land_boat.plan.outbound_anchor
    -- 玩家 1 站岸边交票自动上车，玩家 2 已在车上
    env.players[1].Character.Position = vec(land_anchor.x - 1.5, land_anchor.y, land_anchor.z)
    assert.is_true(env.datas[1]:add_item(land_route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = land_route.Id, seq = 1 }))
    local op1 = env.bus:last_broadcast("FerryState").operation
    -- 模拟物理触发器曾命中玩家 1 角色
    land_boat.callbacks.on_trigger_enter(env.players[1].Character)
    env.step(0.1)
    assert.is_true(land_vehicle:is_player_aboard(env.players[1]))
    assert.is_true(land_vehicle:is_player_aboard(env.players[2]))

    -- 倒计时阶段玩家 1 下车：放回岸边安全站位 outbound_shore_spot（非百米外 from_safe_spot），不打断倒计时
    assert.is_true(env.send(1, { action = "Dismount", route_id = land_route.Id, seq = 2 }))
    assert.same(land_boat.plan.outbound_shore_spot, env.players[1].Character.Position)
    assert.are_not.same(land_boat.plan.from_safe_spot, env.players[1].Character.Position)
    assert.are.equal(FerryVehicleRules.Phase.Countdown, land_vehicle.phase)
    assert.is_false(land_vehicle:is_player_aboard(env.players[1]))
    -- 推进多帧（即使触发器未收到 exit 事件）：绝不被下一帧 sync_boarding_snapshot 重新吸附回甲板
    env.step(0.5)
    env.step(0.5)
    assert.is_false(land_vehicle:is_player_aboard(env.players[1]))
    assert.same(land_boat.plan.outbound_shore_spot, env.players[1].Character.Position)

    -- 启航前下车不挂低空拉回 from_safe_spot 的 5 秒追踪
    env.players[1].Character.Position = vec(land_boat.plan.outbound_shore_spot.x, -5.0, land_boat.plan.outbound_shore_spot.z)
    env.step(0.1)
    assert.are_not.same(land_boat.plan.from_safe_spot, env.players[1].Character.Position)
    env.players[1].Character.Position = vec(land_boat.plan.outbound_shore_spot.x, land_boat.plan.outbound_shore_spot.y, land_boat.plan.outbound_shore_spot.z)

    -- 仅玩家 2 上报预加载并过倒计时 -> 交票人 1 不在车上幂等退票一次，搭便船者 2 照常发车到岸
    assert.is_true(env.send(2, { action = "Preloaded", route_id = land_route.Id, operation = op1 }))
    env.step(4.0)
    assert.are.equal("sailing", env.bus:last_broadcast("FerryState").phase)
    assert.are.equal(1, env.datas[1]:item_count(land_route.Outbound.Ticket))
    assert.are.equal("not_aboard", env.bus:last_client("FerryResult", env.players[1]).reason)
    assert.is_nil(env.datas[1].extra.recovery.ferry)
    -- 交票人 1 随后断线重连也不重复退票
    env.rt:on_player_removing(env.players[1])
    env.rt:on_player_added(env.players[1])
    env.rt:on_save_ready(env.players[1], env.datas[1])
    assert.are.equal(1, env.datas[1]:item_count(land_route.Outbound.Ticket))

    -- 搭便船者 2 随车抵达目的区
    for _, seg in ipairs(land_boat.plan.outbound_segments) do
      land_boat:set_position(seg.to)
      env.players[2].Character.Position = FerryVehicleRules.compute_embark_pos(seg.to, land_boat.plan.vehicle_spec)
      env.step(seg.duration + 0.05)
    end
    assert.are.equal(land_route.ToZoneId, env.datas[2].data.Zone)
    assert.are.equal(1, env.datas[1]:item_count(land_route.Outbound.Ticket))

    -- 2) 水路 R3：Waiting 阶段下船放回岸边锚点安全站位旁，且无人时取消航班并退票一次
    local water_route = env.cfg.Ferry.Routes[3]
    local water_boat = env.vehicle_host.boats[water_route.Id]
    local water_vehicle = env.rt.world.ferry.ferry_env.vehicles[water_route.Id]
    env.players[3].Character.Position = vec(water_boat.plan.outbound_anchor.x, water_boat.plan.outbound_anchor.y, water_boat.plan.outbound_anchor.z)
    assert.is_true(env.datas[3]:add_item(water_route.Outbound.Ticket))
    assert.is_true(env.send(3, { action = "Board", route_id = water_route.Id, seq = 1 }))
    env.step(5.05) -- 未上报 Preloaded -> 进入 Waiting
    assert.are.equal(FerryVehicleRules.Phase.Waiting, water_vehicle.phase)
    assert.is_true(env.send(3, { action = "Dismount", route_id = water_route.Id, seq = 2 }))
    assert.same(water_boat.plan.outbound_shore_spot, env.players[3].Character.Position)
    assert.is_false(water_vehicle:is_player_aboard(env.players[3]))
    -- 玩家 3 离开后已无在船乘客，下帧立即结算：退票一次、取消航班回到 Docked
    env.step(0.1)
    assert.are.equal(1, env.datas[3]:item_count(water_route.Outbound.Ticket))
    assert.are.equal("cancelled", env.bus:last_broadcast("FerryState").phase)
    assert.are.equal(FerryVehicleRules.Phase.Docked, water_vehicle.phase)
  end)

  it("状态同步：到岸广播附带卸载时长、卸客期满广播 returning_empty、归位广播 docked，且中途入场精确补发忙态", function()
    local route = env.cfg.Ferry.Routes[3] -- crabLake>forestIsland
    local boat = env.vehicle_host.boats[route.Id]
    local vehicle = env.rt.world.ferry.ferry_env.vehicles[route.Id]
    local out_anchor = boat.plan.outbound_anchor

    -- 玩家 1 交票自动登乘并启航抵达目的区
    env.players[1].Character.Position = vec(out_anchor.x, out_anchor.y, out_anchor.z)
    assert.is_true(env.datas[1]:add_item(route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = route.Id, seq = 1 }))
    local op = env.bus:last_broadcast("FerryState").operation
    assert.is_true(env.send(1, { action = "Preloaded", route_id = route.Id, operation = op }))
    env.step(5.05)
    assert.are.equal("sailing", env.bus:last_broadcast("FerryState").phase)

    for _, seg in ipairs(boat.plan.outbound_segments) do
      boat:set_position(seg.to)
      env.players[1].Character.Position = FerryVehicleRules.compute_embark_pos(seg.to, boat.plan.vehicle_spec)
      env.step(seg.duration + 0.05)
    end

    -- 1) 到岸当帧：保持 departed 广播契约并附带 unloading_seconds
    local arrived_msg = env.bus:last_broadcast("FerryState")
    assert.are.equal("departed", arrived_msg.phase)
    assert.are.equal(route.Id, arrived_msg.route_id)
    assert.are.equal(op, arrived_msg.operation)
    assert.are.equal(FerryVehicleRules.Config.UnloadHoldSec, arrived_msg.unloading_seconds)

    -- 2) 卸客期中途入场：向新入场玩家单播 unloading 及剩余秒数
    env.step(1.0)
    env.rt:on_player_removing(env.players[3])
    env.rt:on_player_added(env.players[3])
    local join_unloading = env.bus:last_client("FerryState", env.players[3])
    assert.is_not_nil(join_unloading)
    assert.are.equal("unloading", join_unloading.phase)
    assert.are.equal(route.Id, join_unloading.route_id)
    assert.is_true(join_unloading.seconds > 1.5 and join_unloading.seconds <= 2.1)

    -- 3) 3 秒卸客期满：滞留乘客移至 to_safe_spot，并广播 returning_empty
    env.step(FerryVehicleRules.Config.UnloadHoldSec - 0.9)
    assert.same(boat.plan.to_safe_spot, env.players[1].Character.Position)
    assert.are.equal(FerryVehicleRules.Phase.ReturningEmpty, vehicle.phase)
    local ret_msg = env.bus:last_broadcast("FerryState")
    assert.are.equal("returning_empty", ret_msg.phase)
    assert.are.equal(route.Id, ret_msg.route_id)
    assert.is_true(math.abs(ret_msg.seconds - boat.plan.return_duration) < 1e-4)

    -- 空载返航途中仍拒绝开新班
    env.players[2].Character.Position = vec(out_anchor.x, out_anchor.y, out_anchor.z)
    assert.is_true(env.datas[2]:add_item(route.Outbound.Ticket))
    assert.is_false(env.send(2, { action = "Board", route_id = route.Id, seq = 1 }))
    assert.are.equal("sailing", env.bus:last_client("FerryResult", env.players[2]).reason)

    -- 4) 空载返航期中途入场：向新入场玩家单播 returning_empty 及剩余秒数
    env.step(1.0)
    env.rt:on_player_removing(env.players[3])
    env.rt:on_player_added(env.players[3])
    local join_returning = env.bus:last_client("FerryState", env.players[3])
    assert.is_not_nil(join_returning)
    assert.are.equal("returning_empty", join_returning.phase)
    assert.are.equal(route.Id, join_returning.route_id)
    assert.is_true(join_returning.seconds > 0 and join_returning.seconds < boat.plan.return_duration)

    -- 5) 空载返航归位 Docked：广播 docked，之后新入场不再收到忙态单播，且可立即重开下一班
    for _, seg in ipairs(boat.plan.return_segments) do
      boat:set_position(seg.to)
      env.step(seg.duration + 0.05)
    end
    assert.are.equal(FerryVehicleRules.Phase.Docked, vehicle.phase)
    local docked_msg = env.bus:last_broadcast("FerryState")
    assert.are.equal("docked", docked_msg.phase)
    assert.are.equal(route.Id, docked_msg.route_id)

    local prev_seq = join_returning.seq
    env.rt:on_player_removing(env.players[3])
    env.rt:on_player_added(env.players[3])
    local after_docked = env.bus:last_client("FerryState", env.players[3])
    assert.are.equal(prev_seq, after_docked.seq)

    assert.is_true(env.send(2, { action = "Board", route_id = route.Id, seq = 2 }))
    assert.are.equal("countdown", env.bus:last_broadcast("FerryState").phase)
  end)

  it("大转角航段切换（Z5->Z6 78.7° 与 Z6->Z7 75.4°）：在船乘客旋转贴合重锚、清零防抖且安全抵达不误触 forfeit", function()
    for route_idx, seq_base in pairs({ [5] = 10, [6] = 30 }) do
      local route = env.cfg.Ferry.Routes[route_idx]
      local boat = env.vehicle_host.boats[route.Id]
      local vehicle = env.rt.world.ferry.ferry_env.vehicles[route.Id]
      assert.is_true(#boat.plan.outbound_segments >= 2)

      -- 玩家 1 站甲板中心交票，玩家 2 站甲板前端偏心位置搭便船
      local center_stand = FerryVehicleRules.compute_embark_pos(boat.plan.dock_start, boat.plan.vehicle_spec)
      env.players[1].Character.Position = vec(center_stand.x, center_stand.y, center_stand.z)
      env.players[2].Character.Position = vec(center_stand.x - 4.0, center_stand.y, center_stand.z + 1.5)
      env.step(0.1)
      assert.is_true(env.datas[1]:add_item(route.Outbound.Ticket))
      assert.is_true(env.send(1, { action = "Board", route_id = route.Id, seq = seq_base + 1 }))
      local op = env.bus:last_broadcast("FerryState").operation
      assert.is_true(env.send(1, { action = "Preloaded", route_id = route.Id, operation = op }))
      assert.is_true(env.send(2, { action = "Preloaded", route_id = route.Id, operation = op }))
      env.step(5.05)
      assert.are.equal("sailing", env.bus:last_broadcast("FerryState").phase)

      -- 航行第 1 段抵达折点，两名乘客处于实测贴地站立高度（deck.y + 0.59）并带旧段水平速度；
      -- 刻意给玩家 2 挂上刚触发的离船防抖计时，模拟切段前边缘抖动
      local seg1 = boat.plan.outbound_segments[1]
      local seg2 = boat.plan.outbound_segments[2]
      boat:set_position(seg1.to)
      local grounded_y = seg1.to.y + 0.59
      env.players[1].Character.Position = vec(seg1.to.x, grounded_y, seg1.to.z)
      env.players[2].Character.Position = vec(seg1.to.x - 4.5, grounded_y, seg1.to.z + 1.8)
      env.players[1].Character.LinearVelocity = vec(seg1.velocity.x, 0, seg1.velocity.z)
      env.players[2].Character.LinearVelocity = vec(seg1.velocity.x, 0, seg1.velocity.z)
      vehicle.boarded[2].exit_since = env.get_now() + seg1.duration - 0.1
      env.step(seg1.duration + 0.05)

      -- 切段后：航向切入 seg2，两名乘客贴合重锚保持贴地高度（绝不抛飞至 embark.y），
      -- 水平速度同步为新航段速度 (seg2.vx, 0, seg2.vz)，且 exit_since 被清零、不触发 forfeit
      local embark_y = FerryVehicleRules.compute_embark_pos(seg1.to, boat.plan.vehicle_spec).y
      assert.is_true(math.abs(boat:get_yaw() - seg2.yaw) < 1e-3)
      for _, uid in ipairs({ 1, 2 }) do
        local pos_after = env.players[uid].Character.Position
        local vel_after = env.players[uid].Character.LinearVelocity
        assert.is_true(FerryVehicleRules.is_on_deck(seg1.to, pos_after, 0, boat.plan.vehicle_spec, seg2.yaw))
        assert.is_true(math.abs(pos_after.y - grounded_y) < 1e-4)
        assert.is_true(pos_after.y < embark_y - 0.5)
        assert.is_true(math.abs(vel_after.x - seg2.velocity.x) < 1e-3)
        assert.is_true(math.abs(vel_after.y) < 1e-4)
        assert.is_true(math.abs(vel_after.z - seg2.velocity.z) < 1e-3)
        assert.is_nil(vehicle.boarded[uid].exit_since)
      end

      -- 切段短窗口（0.6s）内模拟物理轻微滑移（仍处于扩展保护余量内），持续 0.45s > AlightDebounceSec 仍不误判 forfeit
      local slipped = FerryVehicleRules.compute_embark_pos(seg1.to, boat.plan.vehicle_spec)
      env.players[1].Character.Position = vec(slipped.x + 2.8, slipped.y, slipped.z + 2.8)
      env.step(0.25)
      env.step(0.20)
      assert.is_not_nil(vehicle.boarded[1])
      assert.is_nil(vehicle.boarded[1].exit_since)

      -- 随后回到甲板完成第 2 段并安全抵达目的区，持久化写入 Zone 与 arrived
      boat:set_position(seg2.to)
      local dest_stand = FerryVehicleRules.compute_embark_pos(seg2.to, boat.plan.vehicle_spec)
      env.players[1].Character.Position = vec(dest_stand.x, dest_stand.y, dest_stand.z)
      env.players[2].Character.Position = vec(dest_stand.x, dest_stand.y, dest_stand.z)
      env.step(seg2.duration + 0.05)
      assert.are.equal(route.ToZoneId, env.datas[1].data.Zone)
      assert.are.equal(route.ToZoneId, env.datas[2].data.Zone)
      assert.are.equal(1, env.datas[1].extra.travel.arrived[route.ToZoneId])
      assert.are.equal(1, env.datas[2].extra.travel.arrived[route.ToZoneId])
      assert.is_nil(env.datas[1].extra.recovery.ferry)
    end
  end)

  it("服务端 fail 携带 route_id：陆路全部拒绝响应经 FerryCopy.result_notice 输出陆路车文案且统一称船票", function()
    local FerryCopy = require("client.views.ferry_copy")
    local land_route = env.cfg.Ferry.Routes[1]
    local land_boat = env.vehicle_host.boats[land_route.Id]
    local land_anchor = land_boat.plan.outbound_anchor
    local ret_anchor = env.snap.AnchorPositions[land_route.Return.AnchorName]

    -- 1) Board(range)
    env.players[3].Character.Position = vec(land_anchor.x - 50, land_anchor.y, land_anchor.z)
    assert.is_false(env.send(3, { action = "Board", route_id = land_route.Id, seq = 1 }))
    local r_board_range = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_board_range.route_id)
    assert.are.equal("离车太远了", FerryCopy.result_notice(r_board_range))

    -- 2) Board(ticket)
    env.players[3].Character.Position = vec(land_anchor.x, land_anchor.y, land_anchor.z)
    assert.is_false(env.send(3, { action = "Board", route_id = land_route.Id, seq = 2 }))
    local r_board_ticket = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_board_ticket.route_id)
    assert.are.equal("需要本区船票（本区首领信物喂钓鱼佬可换）", FerryCopy.result_notice(r_board_ticket))

    -- 3) Board(downed)
    local tree3 = env.rt:get_player_tree(3)
    tree3.states.life_phase:set("downed")
    assert.is_false(env.send(3, { action = "Board", route_id = land_route.Id, seq = 3 }))
    local r_board_downed = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_board_downed.route_id)
    assert.are.equal("当前状态无法上车", FerryCopy.result_notice(r_board_downed))

    -- 4) Embark(downed)
    assert.is_false(env.send(3, { action = "Embark", route_id = land_route.Id, seq = 4 }))
    local r_embark_downed = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_embark_downed.route_id)
    assert.are.equal("当前状态无法上车", FerryCopy.result_notice(r_embark_downed))
    tree3.states.life_phase:set("alive")
    env.step(0.4)

    -- 5) Embark(range) & Dismount(not_aboard)
    env.players[3].Character.Position = vec(land_anchor.x - 50, land_anchor.y, land_anchor.z)
    assert.is_false(env.send(3, { action = "Embark", route_id = land_route.Id, seq = 5 }))
    local r_embark_range = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_embark_range.route_id)
    assert.are.equal("离车太远了", FerryCopy.result_notice(r_embark_range))
    env.step(0.4)
    assert.is_false(env.send(3, { action = "Dismount", route_id = land_route.Id, seq = 6 }))
    local r_dismount = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_dismount.route_id)
    assert.are.equal("你当前不在车上", FerryCopy.result_notice(r_dismount))

    -- 6) Return(range) & Return(coin)
    assert.is_false(env.send(3, { action = "Return", route_id = land_route.Id, seq = 7 }))
    local r_ret_range = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_ret_range.route_id)
    assert.are.equal("离车太远了", FerryCopy.result_notice(r_ret_range))
    env.players[3].Character.Position = vec(ret_anchor.x, ret_anchor.y, ret_anchor.z)
    env.datas[3].data.coin = 0
    assert.is_false(env.send(3, { action = "Return", route_id = land_route.Id, seq = 8 }))
    local r_ret_coin = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_ret_coin.route_id)
    assert.are.equal("金币不够，司机不发车", FerryCopy.result_notice(r_ret_coin))

    -- 7) Board(sailing) & Embark(sailing)
    assert.is_true(env.datas[1]:add_item(land_route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = land_route.Id, seq = 1 }))
    local op = env.bus:last_broadcast("FerryState").operation
    assert.is_true(env.send(1, { action = "Preloaded", route_id = land_route.Id, operation = op }))
    assert.is_true(env.send(2, { action = "Preloaded", route_id = land_route.Id, operation = op }))
    env.step(5.05)
    assert.is_false(env.send(3, { action = "Board", route_id = land_route.Id, seq = 9 }))
    local r_board_sailing = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_board_sailing.route_id)
    assert.are.equal("这条航线已经在行驶或倒计时了，等下一班", FerryCopy.result_notice(r_board_sailing))
    env.step(0.4)
    assert.is_false(env.send(3, { action = "Embark", route_id = land_route.Id, seq = 10 }))
    local r_embark_sailing = env.bus:last_client("FerryResult", env.players[3])
    assert.are.equal(land_route.Id, r_embark_sailing.route_id)
    assert.are.equal("这条航线已经在行驶或倒计时了，等下一班", FerryCopy.result_notice(r_embark_sailing))
  end)

  it("sailing 超时忙态兜底与 on_passenger_boarded 幂等回调", function()
    local FerryVehicle = require("server.gameplay.shared.ferry_vehicle")
    local route = env.cfg.Ferry.Routes[1]
    local host = make_vehicle_host_double()
    local clock_now, boarded_calls = 300, 0
    local v, err = FerryVehicle.mount_route(nil, {
      vehicle_host = host,
      zone_snapshot = env.snap,
      world = { clock = { now = function() return clock_now end } },
    }, route, {
      on_passenger_boarded = function() boarded_calls = boarded_calls + 1 end,
    })
    assert.is_nil(err)
    local p = SpecFixture.make_player(77, v.plan.dock_start.x, v.plan.dock_start.z)
    p.Character.Position = vec(v.plan.dock_start.x, v.plan.dock_start.y + 1.4, v.plan.dock_start.z)
    p.Character.SetPosition = function(self, q) self.Position = vec(q.x, q.y, q.z) end

    -- 重复调用 embark_payer / handle_embark 仅触发一次 on_passenger_boarded
    assert.is_true(v:embark_payer(p))
    assert.is_true(v:embark_payer(p))
    assert.is_true(v:handle_embark(p))
    assert.are.equal(1, boarded_calls)

    -- 启航并模拟超时（超过 segment_ends_at），get_busy_sync_state 仍返回 sailing 忙态
    assert.is_true(v:start_voyage("op_overtime", { p }, p))
    local phase_now, remain_now = v:get_busy_sync_state(clock_now + 999)
    assert.are.equal(FerryVehicleRules.Phase.Sailing, phase_now)
    assert.are.equal(0, remain_now)
    v:dispose()

    -- 完整运行时：当航行超过 voyage.ends_at 但载具仍处于 Sailing 时，新入场玩家仍收到 sailing 忙态单播
    local boat = env.vehicle_host.boats[route.Id]
    assert.is_true(env.datas[1]:add_item(route.Outbound.Ticket))
    assert.is_true(env.send(1, { action = "Board", route_id = route.Id, seq = 1 }))
    local op = env.bus:last_broadcast("FerryState").operation
    assert.is_true(env.send(1, { action = "Preloaded", route_id = route.Id, operation = op }))
    assert.is_true(env.send(2, { action = "Preloaded", route_id = route.Id, operation = op }))
    env.step(5.05)
    local voyage = env.rt.world.ferry.voyages[route.Id]
    assert.is_not_nil(voyage)
    voyage.ends_at = env.get_now() - 1.0 -- 模拟实际航行超期但仍未到岸
    env.rt:on_player_removing(env.players[3])
    env.rt:on_player_added(env.players[3])
    local sync_msg = env.bus:last_client("FerryState", env.players[3])
    assert.is_not_nil(sync_msg)
    assert.are.equal("sailing", sync_msg.phase)
    assert.are.equal(route.Id, sync_msg.route_id)
    assert.are.equal(op, sync_msg.operation)
    assert.is_true(sync_msg.seconds >= 0)
    -- 避免残留未完成航段影响其他用例
    assert.is_not_nil(boat)
  end)
end)
