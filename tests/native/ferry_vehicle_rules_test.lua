local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")

describe("FerryVehicleRules（L5 纯规则与 6 条航线几何守卫）", function()
  local snap

  before_each(function()
    snap = ZoneMarkers.resolve_baked(GameCfg)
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

  it("状态语义查询：仅在离港/航行/靠岸阶段开放空气墙穿行与禁用特殊道具", function()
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
  end)
end)
