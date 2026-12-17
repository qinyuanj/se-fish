local GameCfg = require("common.rules.game_cfg")
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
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
          return a and ((q.x - a.Position.x) ^ 2 + (q.z - a.Position.z) ^ 2 <= (t.Radius + t.Slack) ^ 2) and a or nil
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
    --    车朝东（local +Z 沿世界 +X，半长 4.0+1.1=5.1；local +X 沿世界 -Z，半宽 2.2+1.1=3.3）
    local p = SpecFixture.make_player(99, boat.plan.dock_start.x, boat.plan.dock_start.z)
    p.Character.SetPosition = function(self, q) self.Position = vec(q.x, q.y, q.z) end
    -- 沿车长方向（世界 +X 4.5m）应在甲板内
    p.Character.Position = vec(boat.plan.dock_start.x + 4.5, boat.plan.dock_start.y + 1.0, boat.plan.dock_start.z)
    assert.is_true(vehicle:is_player_on_deck(p))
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
end)
