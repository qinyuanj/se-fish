-- 定向行为测试：common.rate_limit 接收侧（Receiver:accept）拆分出的载荷形状、会话与序号校验（crap2 切片 36）。
-- accept 的 cx 14 → 4；拆出的 is_count / has_valid_shape / stale_reason 全部由本文件驱动。
local RateLimit = require("common.rate_limit")

local function new_receiver(session_id)
  return RateLimit.new_receiver({ session_id = session_id, WindowSec = 1.0, MaxCount = 10 })
end

describe("限频接收侧载荷形状（切片 36）", function()
  -- 非 table 载荷：连字段都读不到，直接 bad-payload，且不回报序号。
  it("test_non_table_payload_is_bad_payload", function()
    local rx = new_receiver("s-1")

    local missing = rx:accept(0, nil)
    assert.same("bad-payload", missing.Reason)
    assert.is_nil(missing.seq)
    assert.same("bad-payload", rx:accept(0, "s-1").Reason)
    assert.same("bad-payload", rx:accept(0, 3).Reason)
  end)

  -- 形状校验的每一道：会话 id 空或非字符串、n / q 非正整数、NaN 与 ±inf。
  it("test_shape_rejects_bad_session_and_counts", function()
    local rx = new_receiver("s-1")
    local function reason(msg)
      return rx:accept(0, msg).Reason
    end

    assert.same("bad-payload", reason({ s = "", n = 1, q = 1 }))
    assert.same("bad-payload", reason({ s = 1, n = 1, q = 1 }))
    assert.same("bad-payload", reason({ n = 1, q = 1 }))
    assert.same("bad-payload", reason({ s = "s-1", q = 1 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 1 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 0, q = 1 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 1, q = 0 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 1, q = -1 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 1.5, q = 1 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 1, q = 2.5 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 0 / 0, q = 1 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 1, q = 0 / 0 }))
    assert.same("bad-payload", reason({ s = "s-1", n = 1 / 0, q = 1 }))
    assert.same("ok", rx:accept(0, { s = "s-1", n = 1, q = 1 }).Status) -- 同一实例上的合法包仍能过
  end)

  -- 会话不符（含「当前没有会话」）：原因 session，序号随包回显，便于查丢包。
  it("test_session_mismatch_reports_sequence", function()
    local rx = new_receiver("s-1")
    local other = rx:accept(0, { s = "s-2", n = 1, q = 7 })
    assert.same("session", other.Reason)
    assert.same(7, other.seq)

    local idle = new_receiver(nil)
    local none = idle:accept(0, { s = "s-1", n = 1, q = 3 })
    assert.same("session", none.Reason)
    assert.same(3, none.seq)
  end)

  -- 序号必须严格递增；被丢弃的包不推进 last_seq。
  it("test_order_check_blocks_non_increasing_sequences", function()
    local rx = new_receiver("s-1")
    assert.same("ok", rx:accept(0, { s = "s-1", n = 1, q = 5 }).Status)

    local replay = rx:accept(0.01, { s = "s-1", n = 1, q = 5 })
    assert.same("order", replay.Reason)
    assert.same(5, replay.seq)
    assert.same("order", rx:accept(0.01, { s = "s-1", n = 1, q = 4 }).Reason)
    assert.same("ok", rx:accept(0.02, { s = "s-1", n = 1, q = 6 }).Status)
  end)

  -- 合法包的回报：requested 是包里的整数请求量，accepted 受滑动窗 clamp。
  it("test_valid_payload_reports_window_outcome", function()
    local rx = new_receiver("s-1")

    local first = rx:accept(0, { s = "s-1", n = 1, q = 1 })
    assert.same("ok", first.Status)
    assert.same(1, first.requested)
    assert.same(1, first.accepted)
    assert.same(1, first.seq)
    assert.is_false(first.clamped)

    local big = rx:accept(0.01, { s = "s-1", n = 12, q = 2 })
    assert.same(12, big.requested)
    assert.same(9, big.accepted)
    assert.is_true(big.clamped)
  end)
end)
