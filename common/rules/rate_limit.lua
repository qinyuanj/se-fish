
local Number = require('common.rules.number')

local RateLimit = {}

RateLimit.Result = { Ok = "ok", dropped = "dropped" }
RateLimit.Reason = {
    bad_payload = "bad-payload",
    session = "session",
    order = "order",
}

RateLimit.PAYLOAD_FIELDS = { "s", "n", "q" }

-- NaN 会毒化 UsedCount/remaining 并让比较恒为 false，必须显式拒绝。
local isFiniteNumber = Number.is_finite_number

local function checkSessionId(sessionId, where)
    if type(sessionId) ~= "string" or sessionId == "" then
        error(where .. ": 会话 id 必须是非空字符串")
    end
end


local Window = {}
Window.__index = Window

function RateLimit.new_window(windowSec, maxCount)
    if not isFiniteNumber(windowSec) or windowSec <= 0 then
        error("RateLimit.NewWindow: WindowSec 必须是正数")
    end
    if not isFiniteNumber(maxCount) or maxCount < 1 then
        error("RateLimit.NewWindow: MaxCount 必须是 ≥1 的数")
    end

    return setmetatable({
        WindowSec = windowSec,
        MaxCount = math.floor(maxCount),
        bursts = {},
        first = 1,
        last = 0,
        used_count = 0,
    }, Window)
end

function Window:trim(now)
    local deadline = now - self.WindowSec
    while self.first <= self.last and self.bursts[self.first].Time <= deadline do
        self.used_count = self.used_count - self.bursts[self.first].Count
        self.bursts[self.first] = nil
        self.first = self.first + 1
    end
end

function Window:used(now)
    self:trim(now)
    return self.used_count
end

function Window:remaining(now)
    return self.MaxCount - self:used(now)
end

function Window:admit(now, count)
    if not isFiniteNumber(count) or count < 1 then
        return 0
    end

    self:trim(now)
    local accepted = math.min(math.floor(count), self.MaxCount - self.used_count)
    if accepted <= 0 then
        return 0
    end

    self.last = self.last + 1
    self.bursts[self.last] = { Time = now, Count = accepted }
    self.used_count = self.used_count + accepted
    return accepted
end

function Window:reset()
    self.bursts = {}
    self.first = 1
    self.last = 0
    self.used_count = 0
end


local Aggregator = {}
Aggregator.__index = Aggregator

function RateLimit.new_aggregator(opts)
    opts = opts or {}
    checkSessionId(opts.session_id, "RateLimit.NewAggregator")
    if not isFiniteNumber(opts.AggregateSec) or opts.AggregateSec <= 0 then
        error("RateLimit.NewAggregator: AggregateSec 必须是正数")
    end

    return setmetatable({
        session_id = opts.session_id,
        AggregateSec = opts.AggregateSec,
        pending = 0,
        window_start = nil,
        seq = 0,
    }, Aggregator)
end

function Aggregator:set_session(sessionId)
    checkSessionId(sessionId, "RateLimit.Aggregator:SetSession")
    self.session_id = sessionId
    self.pending = 0
    self.window_start = nil
    self.seq = 0
end

function Aggregator:click(now)
    if self.pending == 0 then
        self.window_start = now
    end
    self.pending = self.pending + 1
end

function Aggregator:collect(now)
    if self.pending == 0 or now - self.window_start < self.AggregateSec then
        return nil
    end

    return self:flush()
end

function Aggregator:flush()
    if self.pending == 0 then
        return nil
    end

    self.seq = self.seq + 1
    local payload = { s = self.session_id, n = self.pending, q = self.seq }
    self.pending = 0
    self.window_start = nil
    return payload
end

function Aggregator:pending_count()
    return self.pending
end


local Receiver = {}
Receiver.__index = Receiver

function RateLimit.new_receiver(opts)
    opts = opts or {}
    return setmetatable({
        session_id = opts.session_id,
        window = RateLimit.new_window(opts.WindowSec, opts.MaxCount),
        last_seq = nil,
    }, Receiver)
end

function Receiver:set_session(sessionId)
    checkSessionId(sessionId, "RateLimit.Receiver:SetSession")
    self.session_id = sessionId
    self.last_seq = nil
    self.window:reset()
end

function Receiver:end_session()
    self.session_id = nil
    self.last_seq = nil
    self.window:reset()
end

local function drop(reason, seq)
    return { Status = RateLimit.Result.dropped, Reason = reason, seq = seq }
end

-- 单个计数字段：必须是 ≥1 的整数（NaN / ±inf 已在 isFiniteNumber 挡下）。
local function is_count(value)
    return isFiniteNumber(value) and value >= 1 and value == math.floor(value)
end

-- 载荷形状：会话 id 是非空字符串，n / q 都是正整数计数。
local function has_valid_shape(msg)
    return type(msg.s) == "string" and msg.s ~= "" and is_count(msg.n) and is_count(msg.q)
end

-- 会话与序号校验：返回丢弃原因，两项都通过时返回 nil。
local function stale_reason(session_id, last_seq, session, seq)
    if session_id == nil or session ~= session_id then
        return RateLimit.Reason.session
    end
    if last_seq ~= nil and seq <= last_seq then
        return RateLimit.Reason.order
    end
    return nil
end

function Receiver:accept(now, msg)
    if type(msg) ~= "table" or not has_valid_shape(msg) then
        return drop(RateLimit.Reason.bad_payload, nil)
    end

    local n = msg.n
    local q = msg.q
    local reason = stale_reason(self.session_id, self.last_seq, msg.s, q)
    if reason then
        return drop(reason, q)
    end

    self.last_seq = q
    local accepted = self.window:admit(now, n)
    return {
        Status = RateLimit.Result.Ok,
        requested = math.floor(n),
        accepted = accepted,
        seq = q,
        clamped = accepted < math.floor(n),
    }
end

return RateLimit
