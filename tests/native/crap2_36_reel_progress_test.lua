-- 定向行为测试：common.reel_progress 收线推进拆分出的取样推进（advance_to）与点击增益（apply_click）。
-- crap2 切片 36：advance 的 cx 14 → 6；两条局部函数都由本文件驱动。
local Core = require("common.reel_progress")
local cfg = require("common.game_cfg").ReelIn

describe("收线推进的取样与点击（切片 36）", function()
  -- 衰减跨过 0 时按「归零前剩余量 / 每秒衰减」回算精确归零时刻。
  it("test_decay_records_zero_at_when_crossing_zero", function()
    local reel = Core.new(0, cfg)
    assert.is_nil(reel:advance(1))
    assert.near(45, reel.Progress, 1e-9)
    assert.is_nil(reel.zero_at)

    assert.is_nil(reel:advance(10))
    assert.same(0, reel.Progress)
    assert.near(10, reel.zero_at, 1e-9)
  end)

  -- 时间没有前进：不衰减、不记归零、也不动时钟。
  it("test_elapsed_zero_only_keeps_the_clock", function()
    local reel = Core.new(0, cfg)
    assert.is_nil(reel:advance(0))
    assert.same(cfg.Initial, reel.Progress)
    assert.is_nil(reel.zero_at)
    assert.same(0, reel.Time)
  end)

  -- 归零后超过抢救窗口即判脱钩；窗口内不判。
  it("test_grace_window_decides_unhook", function()
    local reel = Core.new(0, cfg)
    reel:advance(10)
    assert.is_nil(reel:advance(10.1))
    assert.same("unhooked", reel:advance(10.2))
  end)

  -- 窗口内的点击把归零标记清掉，进度按增益回升一格再扣掉当帧衰减。
  it("test_click_clears_zero_marker_and_rescues", function()
    local reel = Core.new(0, cfg)
    reel:advance(10)

    assert.is_nil(reel:advance(10.1, 1, 0.1))
    assert.is_nil(reel.zero_at)
    assert.near(cfg.ClickGain, reel.Progress, 1e-9)
  end)

  -- 上岸后一切调用都返回同一个结果，不再推进进度与时钟。
  it("test_landing_short_circuits_later_advances", function()
    local reel = Core.new(0, cfg)
    assert.same("landed", reel:advance(0, 10, 0.1))
    assert.same(100, reel.Progress)

    assert.same("landed", reel:advance(100, 5, 0.1))
    assert.same(100, reel.Progress)
    assert.same(0, reel.Time)
  end)

  -- 一批点击里提前满 100：立即返回，剩下的点击不再计入。
  it("test_landing_inside_a_batch_returns_early", function()
    local reel = Core.new(0, cfg)
    assert.same("landed", reel:advance(0, 20, 0.1))
    assert.same(100, reel.Progress)
  end)

  -- 一批点击按各自取样点结算衰减，结果落在首尾之间（不整批算在末尾）。
  it("test_batch_clicks_are_spread_over_the_span", function()
    local reel = Core.new(0, cfg)
    assert.is_nil(reel:advance(1, 3, 0.1))
    assert.near(60, reel.Progress, 1e-9)
  end)
end)
