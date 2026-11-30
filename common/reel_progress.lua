---@class ReelProgress
---@field Progress number
---@field Time number
---@field zero_at number?
---@field Result string?
---@field config table
local ReelProgress = {}
ReelProgress.__index = ReelProgress

function ReelProgress.new(now, cfg)
    return setmetatable({ Progress = cfg.Initial, Time = now, zero_at = nil,
        Result = nil, config = cfg }, ReelProgress)
end

-- 一个取样点：按流逝时间扣减衰减进度、记录归零时刻，超过抢救窗口即判脱钩。
-- 返回 nil：判定结果仍写回 reel 本身，供调用方在循环里即时读。
local function advance_to(reel, at, cfg)
    if reel.Result then return end
    local elapsed = at - reel.Time
    if elapsed > 0 then
        local before = reel.Progress
        reel.Progress = math.max(0.0, before - cfg.DecayPerSec * elapsed)
        if before > 0 and reel.Progress == 0 then
            reel.zero_at = reel.Time + before / cfg.DecayPerSec
        end
        reel.Time = at
    end
    if reel.zero_at and at > reel.zero_at + cfg.GraceSec then
        reel.Result = 'unhooked'
    end
end

-- 一次点击：加固定增益、清掉归零时刻；进度满 100 立即判定上岸。
local function apply_click(reel, cfg)
    reel.Progress = math.min(100.0, reel.Progress + cfg.ClickGain)
    if reel.Progress > 0 then reel.zero_at = nil end
    if reel.Progress == 100 then reel.Result = 'landed' end
end

function ReelProgress:advance(now, count, span)
    if self.Result then return self.Result end
    now = math.max(now, self.Time)
    local cfg = self.config
    count = count or 0
    local first = math.max(self.Time, now - (span or 0))
    for i = 1, count do
        advance_to(self, first + (now - first) * i / count, cfg)
        if self.Result then return self.Result end
        apply_click(self, cfg)
    end
    advance_to(self, now, cfg)
    return self.Result
end

return ReelProgress
