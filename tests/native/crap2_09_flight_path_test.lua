-- 切片 09 补测：common/flight_path.lua 的边界兜底、帧间隔归一与 leap（跃起）相位。
-- 失败方式（先列后写）：
--   1. 边界兜底缺失：场景缺 bottom_y / top_y / SafeSpot / max_flight_height 时给出 nil 或 0，
--      飞行单位立刻被钳到地面（number_or / ground_of / height_of 拆出后必须逐条守住）；
--   2. 四至不校验：MinX..MaxZ 缺一个或为坏数仍返回边界，等于允许飞出钓鱼区；
--   3. 帧间隔不归一：dt 传 NaN / ±inf / 负数时位置变坏点，单位从此不可见；
--   4. 垂直速度不夹：巡航高度在地面以下时无限下沉、在天花板以上时一帧冲顶；
--   5. leap 相位不闭环：跃起后不回巡航，或跳中仍按速度前进（高度曲线被 dt 抹平）。

describe("crap2_09_flight_path", function()
  local Cfg, Fly, FlightCfg

  local function flightBounds()
    return { MinX = -10, MaxX = 10, MinZ = -10, MaxZ = 10, bottom_y = -5, top_y = 40,
      ground_y = 2, ceiling_y = 22 }
  end

  local function fence(extra)
    local b = { MinX = -10, MaxX = 10, MinZ = -10, MaxZ = 10 }
    for k, v in pairs(extra or {}) do b[k] = v end
    return b
  end

  before_each(function()
    Cfg = require('common.rules.game_cfg')
    Fly = require('common.rules.flight_path')
    FlightCfg = Cfg.Ability.Flight
  end)

  it("bounds_refuses_broken_fence_and_falls_back_on_missing_numbers", function()
    -- 没有场景、没有围栏、围栏不是表：一律不给边界
    assert.is_nil(Fly.bounds_of(nil, FlightCfg))
    assert.is_truthy(Fly.bounds_of({ Boundary = fence() }, FlightCfg))
    assert.is_nil(Fly.bounds_of({ SafeSpot = { y = 2 } }, FlightCfg))
    assert.is_nil(Fly.bounds_of({ Boundary = 'x' }, FlightCfg))
    -- 四至缺一个或为坏数：不给边界（否则等于允许飞出钓鱼区）
    for _, key in ipairs({ 'MinX', 'MaxX', 'MinZ', 'MaxZ' }) do
      for _, bad in ipairs({ 0 / 0, math.huge, -math.huge, 'x', true }) do
        local b = fence()
        b[key] = bad
        assert.is_nil(Fly.bounds_of({ Boundary = b }, FlightCfg), key .. ' 为 ' .. tostring(bad) .. ' 时不得给边界')
      end
      local b = fence()
      b[key] = nil
      assert.is_nil(Fly.bounds_of({ Boundary = b }, FlightCfg), key .. ' 缺失时不得给边界')
    end
    -- 四至齐全：原样带出，天花板取「地面 + 上限」与 top_y 的较小值
    assert.same({ MinX = -10, MaxX = 10, MinZ = -10, MaxZ = 10, bottom_y = -5, top_y = 40,
      ground_y = 2, ceiling_y = 20, MaxHeight = 18 },
      Fly.bounds_of({ Boundary = fence({ bottom_y = -5, top_y = 40, max_flight_height = 18 }),
        SafeSpot = { y = 2 } }, FlightCfg))
  end)

  it("bounds_ground_and_ceiling_fall_back_when_scene_numbers_are_missing", function()
    -- 缺 SafeSpot：地面 0；缺 bottom_y / top_y：地面 -30 / 地面 +60；缺高度上限：用配置
    local bare = Fly.bounds_of({ Boundary = fence() }, FlightCfg)
    assert.are.equal(0, bare.ground_y)
    assert.are.equal(-30, bare.bottom_y)
    assert.are.equal(60, bare.top_y)
    assert.are.equal(FlightCfg.MaxHeight, bare.MaxHeight)
    assert.are.equal(FlightCfg.MaxHeight, bare.ceiling_y)
    -- SafeSpot.y 是坏数：同样退回 0
    local bad_safe = Fly.bounds_of({ Boundary = fence(), SafeSpot = { y = 0 / 0 } }, FlightCfg)
    assert.are.equal(0, bad_safe.ground_y)
    -- max_flight_height 非正或坏数：退回配置上限，天花板不得高过 top_y
    for _, bad in ipairs({ 0, -3, 0 / 0, 'x' }) do
      local flat = Fly.bounds_of({ Boundary = fence({ max_flight_height = bad, top_y = 5 }) }, FlightCfg)
      assert.are.equal(FlightCfg.MaxHeight, flat.MaxHeight, tostring(bad))
      assert.are.equal(5, flat.ceiling_y, tostring(bad))
    end
    -- 配置自带的上限生效：天花板 = 地面 + max_flight_height
    local capped = Fly.bounds_of({ Boundary = fence({ max_flight_height = 5 }), SafeSpot = { y = 3 } }, FlightCfg)
    assert.are.equal(5, capped.MaxHeight)
    assert.are.equal(3, capped.ground_y)
    assert.are.equal(-27, capped.bottom_y)
    assert.are.equal(8, capped.ceiling_y)
    -- 省掉 flightCfg 时取 GameCfg.Ability.Flight
    assert.are.equal(FlightCfg.MaxHeight, Fly.bounds_of({ Boundary = fence() }).MaxHeight)
  end)

  it("step_normalizes_bad_dt_instead_of_poisoning_the_position", function()
    local state = Fly.new(flightBounds(), FlightCfg, { CruiseHeight = 12 }, { x = 0, y = 12, z = 0 }, 100)
    local before = { x = state.pos.x, y = state.pos.y, z = state.pos.z }
    -- NaN / ±inf / 负数帧间隔按 0 处理：不位移、不崩、不产生坏点
    for _, dt in ipairs({ 0 / 0, -0.5, math.huge, -math.huge }) do
      local events = Fly.step(state, 100.05, dt)
      assert.is_false(events.nan, tostring(dt))
      assert.are.equal(before.x, state.pos.x, tostring(dt))
      assert.are.equal(before.y, state.pos.y, tostring(dt))
      assert.are.equal(before.z, state.pos.z, tostring(dt))
    end
    -- 坏时刻退回上一帧时刻，不再往后跳
    assert.is_false(Fly.step(state, 0 / 0, 0.05).nan)
    assert.are.equal(100.05, state.last_at)
  end)

  it("cruise_vertical_speed_is_clamped_in_both_directions", function()
    -- 巡航高度在地面以下（CruiseHeight = 0、起点 12 米）：下沉速度夹在 ClimbSpeed
    local down = Fly.new(flightBounds(), FlightCfg, { CruiseHeight = 0 }, { x = 0, y = 12, z = 0 }, 100)
    Fly.step(down, 100.05, 0.05)
    assert.are.equal(-FlightCfg.ClimbSpeed, down.vel.y)
    -- 巡航高度远高于天花板：爬升速度同样夹在 ClimbSpeed
    local up = Fly.new(flightBounds(), FlightCfg, { CruiseHeight = 999 }, { x = 0, y = 2, z = 0 }, 100)
    Fly.step(up, 100.05, 0.05)
    assert.are.equal(FlightCfg.ClimbSpeed, up.vel.y)
  end)

  it("leap_mode_jumps_up_then_returns_to_cruise", function()
    local state = Fly.new(flightBounds(), FlightCfg,
      { Mode = 'leap', CruiseHeight = 0, DiveIntervalSec = 15, DiveDamage = 100, LeapHeight = 8 },
      { x = 0, y = 2, z = 0 }, 100)
    -- 起跳前：只巡航，不记俯冲
    local quiet = Fly.step(state, 100.05, 0.05)
    assert.is_false(quiet.dive)
    assert.are.equal('cruise', state.Phase)
    -- 到点起跳：进入 leap、排好落地与下次起跳时刻、按档案结算一次跃起伤害
    local jumped = Fly.step(state, 115.05, 0.05)
    assert.is_true(jumped.dive)
    assert.are.equal(100, jumped.diveDamage)
    assert.are.equal('leap', state.Phase)
    assert.are.equal(1, state.stats.dives)
    assert.near(116.55, state.phase_ends_at, 1e-9)
    assert.near(130.05, state.next_dive_at, 1e-9)
    -- 跳中：高度按 sin 曲线抬到地面 + LeapHeight，本帧不再水平位移
    local x_mid, z_mid = state.pos.x, state.pos.z
    local mid = Fly.step(state, 115.8, 0.05)
    assert.are.equal('leap', mid.phase)
    assert.are.equal(10, state.pos.y) -- 地面 2 + LeapHeight 8 * sin(pi/2)
    assert.are.equal(0, state.vel.y)
    assert.are.equal(x_mid, state.pos.x)
    assert.are.equal(z_mid, state.pos.z)
    -- 跳完：回巡航并重排下次起跳，不再累加俯冲次数
    local landed = Fly.step(state, 116.6, 0.05)
    assert.are.equal('cruise', landed.phase)
    assert.are.equal(1, state.stats.dives)
    assert.near(131.6, state.next_dive_at, 1e-9)
    assert.are.equal(10, state.pos.y)
  end)

  it("target_cruise_orbits_target_smoothly_without_overhead_overshoot_jitter", function()
    local wide = {
      MinX = -60, MaxX = 60, MinZ = -60, MaxZ = 60,
      bottom_y = -10, top_y = 60, ground_y = 0, ceiling_y = 20,
    }
    local target = { x = 0, y = 0, z = 0 }
    local state = Fly.new(wide, FlightCfg, { CruiseHeight = 12, DiveIntervalSec = math.huge, Speed = 20 },
      { x = 0, y = 12, z = 0 }, 100)
    Fly.set_target(state, target)

    local dt = 1 / 30
    local now = 100
    local prev_vx, prev_vz = nil, nil
    local min_dist, max_dist = math.huge, 0
    for frame = 1, 600 do
      now = now + dt
      Fly.step(state, now, dt)
      if frame >= 60 then
        local dx, dz = state.pos.x - target.x, state.pos.z - target.z
        local dist = math.sqrt(dx * dx + dz * dz)
        min_dist = math.min(min_dist, dist)
        max_dist = math.max(max_dist, dist)
        assert.is_true(dist >= 5 and dist <= 12, '第 ' .. frame .. ' 帧水平距离越界：' .. tostring(dist))
        local spd = math.sqrt(state.vel.x * state.vel.x + state.vel.z * state.vel.z)
        assert.is_true(spd > 1, '第 ' .. frame .. ' 帧盘旋水平速率异常：' .. tostring(spd))
        if prev_vx ~= nil then
          local prev_spd = math.sqrt(prev_vx * prev_vx + prev_vz * prev_vz)
          local cos_sim = (prev_vx * state.vel.x + prev_vz * state.vel.z) / (prev_spd * spd)
          assert.is_true(cos_sim > 0.9, '第 ' .. frame .. ' 帧出现方向抖动，cos=' .. tostring(cos_sim))
        end
        prev_vx, prev_vz = state.vel.x, state.vel.z
      end
    end
    assert.is_true(min_dist >= 9.5 and max_dist <= 10.5,
      string.format('默认盘旋半径应稳定在 10m 附近，实际 [%.3f, %.3f]', min_dist, max_dist))

    -- 支持 TargetOrbitRadius 覆盖，并在贴边目标时把盘旋点钳位在围栏内不触发撞墙钳制
    local custom = Fly.new(wide, FlightCfg,
      { CruiseHeight = 12, DiveIntervalSec = math.huge, Speed = 20, TargetOrbitRadius = 7 },
      { x = 58, y = 12, z = 0 }, 100)
    Fly.set_target(custom, { x = 58, y = 0, z = 0 })
    local custom_now = 100
    for _ = 1, 180 do
      custom_now = custom_now + dt
      Fly.step(custom, custom_now, dt)
      assert.is_true(custom.pos.x >= wide.MinX and custom.pos.x <= wide.MaxX)
      assert.is_true(custom.pos.z >= wide.MinZ and custom.pos.z <= wide.MaxZ)
    end
    assert.are.equal(0, custom.stats.clamps)
  end)
end)
