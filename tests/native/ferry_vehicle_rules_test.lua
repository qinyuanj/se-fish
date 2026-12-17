local GameCfg = require("common.rules.game_cfg")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local WaterGeo = require("common.cfg.scene_water_geometry")
local ZoneMarkers = require("common.rules.zone_markers")
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")

local function find_anchor_pos(scene, name)
  for _, e in ipairs(scene.Entities) do
    if e.Name == name then return e.Position end
  end
  return nil
end

local function is_in_zone_water(zone_idx, x, z)
  for _, w in ipairs(WaterGeo.zones[zone_idx] or {}) do
    local wx, wz, sx, sz = w[2], w[4], w[5], w[7]
    if x >= wx - sx * 0.5 and x <= wx + sx * 0.5 and z >= wz - sz * 0.5 and z <= wz + sz * 0.5 then
      return true
    end
  end
  return false
end

local function flat_dist(a, b)
  local dx, dz = a.x - b.x, a.z - b.z
  return math.sqrt(dx * dx + dz * dz)
end

describe("FerryVehicleRules（L5 纯规则与 6 条航线几何守卫）", function()
  local snap

  before_each(function()
    snap = ZoneMarkers.resolve_baked(GameCfg)
  end)

  it("前 2 条连陆航线规划为摆渡车（0.75 缩放 + 车皮肤且低于木栅牌匾），后 4 条水路航线规划为摆渡船（3.5 缩放 + 船皮肤）", function()
    assert.are.equal("custom://0h573rCD5r3yi1Qqp", FishCustomAssets.Ferry.cart)
    assert.are.equal("custom://0h573rePgPFo2rgq4", FishCustomAssets.Ferry.cart_skin)
    assert.are.equal("custom://0h573nzXec7leJ4jq", FishCustomAssets.Ferry.boat)
    assert.are.equal("custom://0h573oIByazd0OB0V", FishCustomAssets.Ferry.boat_skin)

    local cart_height_scaled = 6.398 * 0.75 -- 实测原高 6.398m，0.75 缩放约 4.80m
    local gate_sign_bottom_y = 6.20 -- 连陆 4 座木栅关卡牌匾底面高度

    for i, route in ipairs(GameCfg.Ferry.Routes) do
      local plan, err = FerryVehicleRules.build_route_plan(route, snap)
      assert.is_nil(err)
      assert.is_not_nil(plan)
      local spec = plan.vehicle_spec
      assert.is_table(spec)

      if i <= 2 then
        assert.are.equal("cart", route.VehicleKind)
        assert.are.equal("cart", plan.vehicle_kind)
        assert.are.equal("custom://0h573rCD5r3yi1Qqp", spec.hull_mesh_id)
        assert.are.equal("custom://0h573rePgPFo2rgq4", spec.hull_skin_id)
        assert.same({ x = 0.75, y = 0.75, z = 0.75 }, spec.hull_scale)
        assert.are.equal(0, spec.visual_yaw_offset)
        -- 视觉壳底面贴齐沥青路面（>= 1.08m），车顶严格低于木栅牌匾底面 6.20m
        local hull_bottom_y = plan.dock_start.y + spec.hull_y_offset
        assert.is_true(hull_bottom_y >= 1.08 and hull_bottom_y <= 1.20)
        assert.is_true(hull_bottom_y + cart_height_scaled < gate_sign_bottom_y)
      else
        assert.are.equal("boat", route.VehicleKind)
        assert.are.equal("boat", plan.vehicle_kind)
        assert.are.equal("custom://0h573nzXec7leJ4jq", spec.hull_mesh_id)
        assert.are.equal("custom://0h573oIByazd0OB0V", spec.hull_skin_id)
        assert.same({ x = 3.5, y = 3.5, z = 3.5 }, spec.hull_scale)
        -- 摆渡船模型实测尖船头朝 -Z、船尾朝 +Z，视觉壳须补偿 pi 偏航，保持甲板 +Z 对齐行进方向
        assert.is_true(math.abs(spec.visual_yaw_offset - math.pi) <= 1e-6)
        -- 摆渡船实测黄金吃水高度：水面 Y=-0.25m 下视觉船壳中心位于 Y=0.35m
        assert.is_true(math.abs((plan.dock_start.y + spec.hull_y_offset) - 0.35) <= 1e-4)
      end
    end
  end)

  it("水路 8 泊位外推入海 7~13m、脱离木栈桥代理并校准吃水，陆路 2 条保持公路中心线且 6 条岸边下车点均在甲板外", function()
    local boat_half_h = 4.626 * 0.5 -- 3.5 缩放后半高 2.313m
    local water_y = -0.25
    local dock_proxies = {
      -- 沙滩岛西栈桥、礁石岛东栈桥、礁石岛西栈桥（冻结物理代理边界）
      { min_x = -185.0, max_x = -177.5, min_z = 505.5, max_z = 514.5 },
      { min_x = -425.5, max_x = -412.0, min_z = 434.5, max_z = 445.0 },
      { min_x = -534.0, max_x = -522.0, min_z = 370.25, max_z = 380.75 },
    }
    local function deck_overlaps_proxy(pos, spec, proxy)
      -- 船体东西停靠时本地 +Z 沿 X 轴（deck 半长 = deck_scale.z * 1.5），本地 +X 沿 Z 轴（deck 半宽 = deck_scale.x * 1.5）
      local hx = spec.deck_scale.z * 1.5
      local hz = spec.deck_scale.x * 1.5
      return (pos.x + hx) > proxy.min_x and (pos.x - hx) < proxy.max_x
        and (pos.z + hz) > proxy.min_z and (pos.z - hz) < proxy.max_z
    end

    for i, route in ipairs(GameCfg.Ferry.Routes) do
      local plan, err = FerryVehicleRules.build_route_plan(route, snap)
      assert.is_nil(err)
      assert.is_not_nil(plan)
      local from_scene = snap.Zones[route.FromZoneId]
      local to_scene = snap.Zones[route.ToZoneId]
      local out_anchor = assert(find_anchor_pos(from_scene, route.Outbound.AnchorName))
      local ret_anchor = assert(find_anchor_pos(to_scene, route.Return.AnchorName))

      assert.same(out_anchor, plan.outbound_anchor)
      assert.is_table(plan.outbound_shore_spot)
      -- 岸边下车/下船站位须在去程锚点 5m 交互圈内，且不在停泊甲板内（避免陆路下车立刻被吸回甲板）
      assert.is_true(flat_dist(plan.outbound_shore_spot, out_anchor) <= 5.0)
      assert.is_false(FerryVehicleRules.is_on_deck(
        plan.dock_start, plan.outbound_shore_spot, nil, plan.vehicle_spec, plan.dock_yaw
      ))

      if i <= 2 then
        -- 陆路起点对齐沥青公路冻结锚点，不外推
        assert.are.equal(0, flat_dist(plan.dock_start, out_anchor))
        if i == 1 then
          assert.are.equal(-560, plan.dock_start.x)
          assert.are.equal(-10, plan.dock_start.z)
          assert.are.equal(-380, plan.dock_dest.x)
          assert.are.equal(-10, plan.dock_dest.z)
        else
          assert.are.equal(-207, plan.dock_start.x)
          assert.are.equal(-10, plan.dock_start.z)
          assert.are.equal(3, plan.outbound_waypoints[2].x)
          assert.are.equal(-10, plan.outbound_waypoints[2].z)
          assert.are.equal(47, plan.dock_dest.x)
          assert.are.equal(65, plan.dock_dest.z)
        end
      else
        -- 水路起点与终点均外推入海 7~13m
        local start_shift = flat_dist(plan.dock_start, out_anchor)
        local dest_shift = flat_dist(plan.dock_dest, ret_anchor)
        assert.is_true(start_shift >= 7.0 and start_shift <= 13.0, route.Id .. " 起点外推=" .. tostring(start_shift))
        assert.is_true(dest_shift >= 7.0 and dest_shift <= 13.0, route.Id .. " 终点外推=" .. tostring(dest_shift))
        -- 8 个水路泊位中心均落于对应钓鱼区逻辑水域矩形内
        assert.is_true(is_in_zone_water(i, plan.dock_start.x, plan.dock_start.z), route.Id .. " 起点未入海")
        assert.is_true(is_in_zone_water(i + 1, plan.dock_dest.x, plan.dock_dest.z), route.Id .. " 终点未入海")
        -- 全部满足边界安全内缩（>= 10m）
        assert.is_true(FerryVehicleRules.is_inside_bounds(plan.from_bounds, plan.dock_start, 10))
        assert.is_true(FerryVehicleRules.is_inside_bounds(plan.to_bounds, plan.dock_dest, 10))
        -- 船底自然浸入水面 Y=-0.25m 以下，甲板高度贴合低水位木栈桥（< 1.15m 旧悬空高度）
        local hull_center_y = plan.dock_start.y + plan.vehicle_spec.hull_y_offset
        assert.is_true(hull_center_y - boat_half_h < water_y)
        assert.is_true(hull_center_y + boat_half_h > water_y)
        assert.is_true(plan.dock_start.y < 1.0 and plan.dock_dest.y < 1.0)
        -- 东西向栈桥泊位隐藏物理甲板完全脱离 3 座木栈桥物理代理
        if i >= 5 then
          for _, proxy in ipairs(dock_proxies) do
            assert.is_false(deck_overlaps_proxy(plan.dock_start, plan.vehicle_spec, proxy))
            assert.is_false(deck_overlaps_proxy(plan.dock_dest, plan.vehicle_spec, proxy))
          end
        end
      end
    end
  end)

  it("全 6 条去程航线均能推导出合法穿墙计划、折线段与目的区停泊点", function()
    local expected_walls = {
      { "Z1_BoundaryEast", "Z2_BoundaryWest" },
      { "Z2_BoundaryEast", "Z3_BoundaryWest" },
      { "Z3_BoundaryNorth", "Z4_BoundarySouth" },
      { "Z4_BoundaryWest", "Z5_BoundaryEast" },
      { "Z5_BoundaryWest", "Z6_BoundaryEast" },
      { "Z6_BoundaryWest", "Z7_BoundaryEast" },
    }
    assert.are.equal(6, #GameCfg.Ferry.Routes)
    for i, route in ipairs(GameCfg.Ferry.Routes) do
      local plan, err = FerryVehicleRules.build_route_plan(route, snap)
      assert.is_nil(err)
      assert.is_not_nil(plan)
      assert.same(expected_walls[i], plan.wall_names)
      -- 起点在出发区边界内，终点在目的区边界内
      assert.is_true(FerryVehicleRules.is_inside_bounds(plan.from_bounds, plan.dock_start, 2))
      assert.is_true(FerryVehicleRules.is_inside_bounds(plan.to_bounds, plan.dock_dest, 10))
      -- 去程与返程段非空且时长合理（5s ~ 25s）
      assert.is_true(#plan.outbound_segments >= 1)
      assert.is_true(#plan.return_segments >= 1)
      assert.is_true(plan.outbound_duration >= 5 and plan.outbound_duration <= 25)
      assert.is_true(plan.return_duration >= 2 and plan.return_duration <= 15)
    end
  end)

  it("OBB 甲板判定对 NaN / inf 与越界坐标严格返回 false", function()
    local deck = { x = -560, y = 1.5, z = -10 }
    assert.is_true(FerryVehicleRules.is_on_deck(deck, { x = -560, y = 2.2, z = -10 }))
    assert.is_true(FerryVehicleRules.is_on_deck(deck, { x = -555.0, y = 2.2, z = -6.0 }))
    assert.is_false(FerryVehicleRules.is_on_deck(deck, { x = -554.0, y = 2.2, z = -10 }))
    assert.is_false(FerryVehicleRules.is_on_deck(deck, { x = -560, y = -3.0, z = -10 }))
    assert.is_false(FerryVehicleRules.is_on_deck(deck, { x = 0 / 0, y = 2.2, z = -10 }))
    assert.is_false(FerryVehicleRules.is_on_deck(deck, { x = math.huge, y = 2.2, z = -10 }))
  end)

  it("偏航角按本地 +Z 前向计算，覆盖四主轴、R2 斜向折线转弯与返航反向，且 OBB 在船判定随朝向旋转", function()
    local function near(a, b, eps)
      return type(a) == "number" and type(b) == "number" and math.abs(a - b) <= (eps or 1e-4)
    end

    assert.is_true(near(0, FerryVehicleRules.compute_yaw(0, 1)))
    assert.is_true(near(math.pi * 0.5, FerryVehicleRules.compute_yaw(1, 0)))
    assert.is_true(near(-math.pi * 0.5, FerryVehicleRules.compute_yaw(-1, 0)))
    assert.is_true(near(math.pi, math.abs(FerryVehicleRules.compute_yaw(0, -1))))
    assert.is_true(near(math.atan(44, 75), FerryVehicleRules.compute_yaw(44, 75)))
    assert.is_nil(FerryVehicleRules.compute_yaw(0, 0))
    assert.is_nil(FerryVehicleRules.compute_yaw(0 / 0, 1))
    assert.is_nil(FerryVehicleRules.compute_yaw(math.huge, 0))

    -- 校验 R1 / R2（折线转弯）/ R3（北向）/ R4（西向）的停泊、去程与返航偏航角
    local plan1 = assert(FerryVehicleRules.build_route_plan(GameCfg.Ferry.Routes[1], snap))
    assert.is_true(near(math.pi * 0.5, plan1.dock_yaw))
    assert.is_true(near(math.pi * 0.5, plan1.outbound_segments[1].yaw))
    assert.is_true(near(-math.pi * 0.5, plan1.return_segments[1].yaw))

    local plan2 = assert(FerryVehicleRules.build_route_plan(GameCfg.Ferry.Routes[2], snap))
    assert.is_true(near(math.pi * 0.5, plan2.dock_yaw))
    assert.is_true(near(math.pi * 0.5, plan2.outbound_segments[1].yaw))
    assert.is_true(near(math.atan(44, 75), plan2.outbound_segments[2].yaw))
    assert.is_true(near(math.atan(-44, -75), plan2.return_segments[1].yaw))
    assert.is_true(near(-math.pi * 0.5, plan2.return_segments[2].yaw))

    local plan3 = assert(FerryVehicleRules.build_route_plan(GameCfg.Ferry.Routes[3], snap))
    assert.is_true(near(0, plan3.dock_yaw))
    local plan4 = assert(FerryVehicleRules.build_route_plan(GameCfg.Ferry.Routes[4], snap))
    assert.is_true(near(-math.pi * 0.5, plan4.dock_yaw))

    -- 摆渡船 OBB 随 yaw 旋转：长轴（local Z, 半长 5.8 + 余量 1.1 = 6.9）与宽轴（local X, 半宽 2.4 + 余量 1.1 = 3.5）互换
    local boat_spec = FerryVehicleRules.VehicleSpecs.boat
    local origin = { x = 0, y = 0.35, z = 0 }
    -- yaw = 0（朝北 +Z）：Z 轴为长轴，X 轴为宽轴
    assert.is_true(FerryVehicleRules.is_on_deck(origin, { x = 0, y = 1.5, z = 6.0 }, nil, boat_spec, 0))
    assert.is_false(FerryVehicleRules.is_on_deck(origin, { x = 5.0, y = 1.5, z = 0 }, nil, boat_spec, 0))
    -- yaw = +pi/2（朝东 +X）：X 轴为长轴，Z 轴为宽轴
    assert.is_true(FerryVehicleRules.is_on_deck(origin, { x = 6.0, y = 1.5, z = 0 }, nil, boat_spec, math.pi * 0.5))
    assert.is_false(FerryVehicleRules.is_on_deck(origin, { x = 0, y = 1.5, z = 5.0 }, nil, boat_spec, math.pi * 0.5))

    -- 登乘站立坐标按载具规格偏移计算，并兼容单参调用
    local stand_boat = FerryVehicleRules.compute_embark_pos(origin, boat_spec)
    assert.is_true(near(origin.y + boat_spec.embark_stand_y_offset, stand_boat.y))
    local stand_default = FerryVehicleRules.compute_embark_pos(origin)
    assert.is_true(near(origin.y + FerryVehicleRules.Config.EmbarkStandYOffset, stand_default.y))

    -- 陆路摆渡车 is_on_deck 收紧：路面高度（Y=1.0~1.15m）全交互圈均判 false，车斗站立高度与登乘点判 true，水平余量收紧为 0.45m
    local cart_spec = FerryVehicleRules.VehicleSpecs.cart
    local cart_dock = plan1.dock_start -- (-560, 1.40, -10), yaw = +pi/2（车长沿 X，车宽沿 Z）
    assert.is_false(FerryVehicleRules.is_on_deck(cart_dock, { x = cart_dock.x, y = 1.08, z = cart_dock.z }, nil, cart_spec, plan1.dock_yaw))
    assert.is_false(FerryVehicleRules.is_on_deck(cart_dock, { x = cart_dock.x + 2.0, y = 1.15, z = cart_dock.z + 1.5 }, nil, cart_spec, plan1.dock_yaw))
    local cart_embark = FerryVehicleRules.compute_embark_pos(cart_dock, cart_spec)
    assert.is_true(FerryVehicleRules.is_on_deck(cart_dock, cart_embark, nil, cart_spec, plan1.dock_yaw))
    assert.is_true(FerryVehicleRules.is_on_deck(cart_dock, { x = cart_dock.x + 4.3, y = 1.70, z = cart_dock.z + 2.5 }, nil, cart_spec, plan1.dock_yaw))
    assert.is_false(FerryVehicleRules.is_on_deck(cart_dock, { x = cart_dock.x + 4.6, y = 1.70, z = cart_dock.z }, nil, cart_spec, plan1.dock_yaw))
    assert.is_false(FerryVehicleRules.is_on_deck(cart_dock, { x = cart_dock.x, y = 1.70, z = cart_dock.z + 2.8 }, nil, cart_spec, plan1.dock_yaw))

    -- 航段折点转向重锚：将偏心乘客按旧偏航转入局部并夹紧至安全内缩区，再按新偏航映射回世界坐标；
    -- 已站稳贴地乘客（deck_pos.y + 0.59）绝不被抛高到 embark.y（+1.40），仅低于贴地下限（+0.58）时钳位至贴地下限
    local old_yaw, new_yaw = -math.pi * 0.5, math.rad(-168.7)
    local grounded_y = origin.y + 0.59
    local grounded_edge = { x = origin.x - 5.5, y = grounded_y, z = origin.z + 2.3 }
    local reanchored_grounded = FerryVehicleRules.reanchor_on_turn(origin, grounded_edge, old_yaw, new_yaw, boat_spec)
    assert.is_true(FerryVehicleRules.is_on_deck(origin, reanchored_grounded, 0, boat_spec, new_yaw))
    assert.is_true(near(grounded_y, reanchored_grounded.y))
    assert.is_true(reanchored_grounded.y < stand_boat.y - 0.5)

    local cart_grounded_y = cart_dock.y + 0.59
    local cart_old_yaw, cart_new_yaw = math.pi * 0.5, math.atan(44, 75)
    -- 陆路车上一段行驶尾部滞后 1.6m（world -X 1.6m，即 old local_z = -1.6m），切段重锚后保持贴地高度并纵向归中至 new local_z >= 0
    local reanchored_cart = FerryVehicleRules.reanchor_on_turn(
      cart_dock, { x = cart_dock.x - 1.6, y = cart_grounded_y, z = cart_dock.z }, cart_old_yaw, cart_new_yaw, cart_spec
    )
    assert.is_true(near(cart_grounded_y, reanchored_cart.y))
    local cdx, cdz = reanchored_cart.x - cart_dock.x, reanchored_cart.z - cart_dock.z
    local cart_new_local_z = cdx * math.sin(cart_new_yaw) + cdz * math.cos(cart_new_yaw)
    assert.is_true(cart_new_local_z >= -1e-4)
    assert.is_true(FerryVehicleRules.is_on_deck(cart_dock, reanchored_cart, 0, cart_spec, cart_new_yaw))

    local sunk_pos = { x = origin.x - 5.5, y = origin.y + 0.20, z = origin.z + 2.3 }
    local reanchored_sunk = FerryVehicleRules.reanchor_on_turn(origin, sunk_pos, old_yaw, new_yaw, boat_spec)
    assert.is_true(FerryVehicleRules.is_on_deck(origin, reanchored_sunk, 0, boat_spec, new_yaw))
    assert.is_true(near(origin.y + FerryVehicleRules.Config.TurnMinStandYOffset, reanchored_sunk.y))

    local high_pos = { x = origin.x, y = stand_boat.y + 0.5, z = origin.z }
    local kept_high = FerryVehicleRules.reanchor_on_turn(origin, high_pos, old_yaw, new_yaw, boat_spec)
    assert.is_true(near(high_pos.y, kept_high.y))
  end)

  it("状态语义查询：仅在离港/航行/靠岸阶段开放空气墙穿行与禁用特殊道具，并共享去程气泡阶段谓词", function()
    local P = FerryVehicleRules.Phase
    assert.is_false(FerryVehicleRules.state_grants_wall_pass(P.Docked))
    assert.is_false(FerryVehicleRules.state_grants_wall_pass(P.Countdown))
    assert.is_false(FerryVehicleRules.state_grants_wall_pass(P.Waiting))
    assert.is_true(FerryVehicleRules.state_grants_wall_pass(P.Departing))
    assert.is_true(FerryVehicleRules.state_grants_wall_pass(P.Sailing))
    assert.is_true(FerryVehicleRules.state_grants_wall_pass(P.Docking))
    assert.is_false(FerryVehicleRules.state_grants_wall_pass(P.Unloading))
    assert.is_false(FerryVehicleRules.state_grants_wall_pass(P.ReturningEmpty))

    assert.is_true(FerryVehicleRules.state_accepts_boarding(P.Docked))
    assert.is_true(FerryVehicleRules.state_accepts_boarding(P.Countdown))
    assert.is_true(FerryVehicleRules.state_accepts_boarding(P.Waiting))
    assert.is_false(FerryVehicleRules.state_accepts_boarding(P.Sailing))
    assert.is_false(FerryVehicleRules.state_accepts_boarding(P.ReturningEmpty))

    assert.is_false(FerryVehicleRules.is_outbound_prompt_hidden(P.Docked))
    assert.is_false(FerryVehicleRules.is_outbound_prompt_hidden(P.Countdown))
    assert.is_false(FerryVehicleRules.is_outbound_prompt_hidden(P.Waiting))
    assert.is_true(FerryVehicleRules.is_outbound_prompt_hidden(P.Departing))
    assert.is_true(FerryVehicleRules.is_outbound_prompt_hidden(P.Sailing))
    assert.is_true(FerryVehicleRules.is_outbound_prompt_hidden(P.Docking))
    assert.is_true(FerryVehicleRules.is_outbound_prompt_hidden(P.Unloading))
    assert.is_true(FerryVehicleRules.is_outbound_prompt_hidden(P.ReturningEmpty))

    assert.is_false(FerryVehicleRules.is_hitchhike_phase(P.Docked))
    assert.is_true(FerryVehicleRules.is_hitchhike_phase(P.Countdown))
    assert.is_true(FerryVehicleRules.is_hitchhike_phase(P.Waiting))
    assert.is_false(FerryVehicleRules.is_hitchhike_phase(P.Sailing))
  end)
end)
