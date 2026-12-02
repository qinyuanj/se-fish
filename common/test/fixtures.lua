-- @runtime common
-- Copy to common/test/fixtures.lua. No client/server module dependencies.
local RunService = game:GetService("RunService")
if not RunService:IsStudio() then return {} end
local Framework = require("common.test.framework")
local Fixtures = {}

-- Plain acyclic Lua tables only; this does not clone engine objects/metatables.
function Fixtures.CopyForTest(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for key, item in pairs(value) do copy[key] = Fixtures.CopyForTest(item) end
    return copy
end
function Fixtures.SameForTest(left, right)
    if type(left) ~= type(right) then return false end
    if type(left) ~= "table" then return left == right end
    for key, item in pairs(left) do
        if not Fixtures.SameForTest(item, right[key]) then return false end
    end
    for key in pairs(right) do if left[key] == nil then return false end end
    return true
end
function Fixtures.NewForTest(ctx, options)
    if not RunService:IsStudio() then error("NOT_STUDIO") end
    local scope = options and options.scope or "case"
    local fx = { ctx = ctx, scope = scope }
    function fx:OwnForTest(label, destroy)
        Framework.OnCleanupForTest(self.ctx, self.scope, label, destroy)
    end
    function fx:TrackForTest(label, cleanup)
        Framework.OnCleanupForTest(self.ctx, self.scope, label, cleanup)
    end
    function fx:WaitForTest(predicate, label, attempts, interval)
        return Framework.WaitForForTest(predicate, label, attempts, interval)
    end
    function fx:AssertForTest(id, label, ok, detail)
        return Framework.AssertForTest(self.ctx, id, label, ok, detail)
    end
    function fx:AssertEqualForTest(id, label, actual, expected)
        return Framework.AssertEqualForTest(self.ctx, id, label, actual, expected)
    end
    -- Register before owned resources so reverse cleanup checks the baseline last.
    -- read() must return an isolated value or a plain-table snapshot.
    function fx:CaptureForTest(id, read, equal)
        if type(read) ~= "function" then error("BASELINE_READER_REQUIRED") end
        equal = equal or Fixtures.SameForTest
        local baseline = Fixtures.CopyForTest(read())
        self:TrackForTest(id, function()
            return self:AssertForTest(id, "baseline restored", equal(baseline, read()))
        end)
        return baseline
    end
    return fx
end
function Fixtures.AssertErrorsDrainedForTest(ctx, id, label, drain)
    local errors = drain()
    return Framework.AssertForTest(ctx, id, label,
        type(errors) == "table" and #errors == 0, "error buffer must be an empty table")
end
return Fixtures
