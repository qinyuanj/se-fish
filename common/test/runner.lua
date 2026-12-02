-- @runtime common
-- Copy to common/test/runner.lua. Each realm has its own module instance/lock.
local RunService = game:GetService("RunService")
if not RunService:IsStudio() then return {} end
local Framework = require("common.test.framework")
local Runner = {}
local locked, blockedReason = false, nil
local function Studio()
    if not RunService:IsStudio() then error("NOT_STUDIO") end
end
function Runner.LockedForTest()
    Studio()
    return locked, blockedReason
end
function Runner.BlockForTest(reason)
    Studio()
    blockedReason = blockedReason or reason or "CLEANUP_LEFTOVER"
end
-- Call only after an independent inspection proves the actual residue is gone.
function Runner.ClearBlockedForTest(reason)
    Studio()
    if locked then return nil, "TEST_IN_PROGRESS" end
    if blockedReason and reason ~= blockedReason then return nil, "BLOCK_REASON_MISMATCH" end
    blockedReason = nil
    return true
end
function Runner.ResolveSelectionForTest(suites, selection)
    Studio()
    if selection == nil then
        local all = {}
        for index, suite in ipairs(suites) do all[index] = suite end
        return all
    end
    if type(selection) ~= "string" or selection == "" then return nil, "INVALID_SUITE_NAME" end
    for _, suite in ipairs(suites) do
        if suite.id == selection then return { suite } end
    end
    return nil, "UNKNOWN_SUITE"
end
function Runner.DescribeForTest(suites, realm, kind)
    Studio()
    local descriptions = {}
    for _, suite in ipairs(suites) do
        descriptions[#descriptions + 1] = {
            id = suite.id, name = suite.name or suite.id, realm = realm, kind = kind,
            fixtures = suite.fixtures, evidence = suite.evidence,
            status = suite.status or "NOT_IMPLEMENTED", lock = true,
        }
    end
    return descriptions
end
function Runner.RunSelectionForTest(ctx, suites, selection, ...)
    Studio()
    local selected, reason = Runner.ResolveSelectionForTest(suites, selection)
    if not selected then return Framework.RejectForTest(ctx, reason) end
    local modules, planned = {}, 0
    for _, suite in ipairs(selected) do
        if suite.status ~= "IMPLEMENTED" then return Framework.BlockForTest(ctx, "NOT_IMPLEMENTED", suite.id) end
        local module = suite.load()
        if type(module) ~= "table" or type(module.RunForTest) ~= "function"
            or type(module.CaseCountForTest) ~= "function" then
            return Framework.BlockForTest(ctx, "SUITE_IMPLEMENTATION_MISSING", suite.id)
        end
        local count = module.CaseCountForTest()
        if type(count) ~= "number" or count < 1 or count % 1 ~= 0 or count == math.huge then
            error("INVALID_CASE_COUNT")
        end
        planned = planned + count
        modules[#modules + 1] = module
    end
    ctx.plannedCases = planned
    for _, module in ipairs(modules) do
        module.RunForTest(ctx, ...)
        if Framework.AbortedForTest(ctx) then return nil, "ABORTED" end
    end
    return true
end
-- execute/validate must be functions. validate(ctx) must not mutate the world.
-- Return false, reason from validate when explicit project context is not ready.
function Runner.WithLockForTest(metadata, execute, validate)
    Studio()
    if type(execute) ~= "function" or (validate ~= nil and type(validate) ~= "function") then
        error("INVALID_RUN_CALLBACK")
    end
    local acquired = false
    local ok, report = pcall(Framework.WithRunForTest, metadata, function(ctx)
        if blockedReason then return Framework.BlockForTest(ctx, blockedReason) end
        if locked then return Framework.BlockForTest(ctx, "TEST_IN_PROGRESS") end
        locked, acquired = true, true
        if validate then
            local valid, reason = validate(ctx)
            if valid ~= true then return Framework.RejectForTest(ctx, reason or "CONTEXT_NOT_READY") end
        end
        return execute(ctx)
    end)
    if acquired then
        -- Settle after finalization, never in an earlier cleanup callback.
        if not ok or type(report) ~= "table" then
            blockedReason = blockedReason or "FINALIZATION_FAILED"
        elseif report.cleanup == "FAIL" or report.cleanup == "NOT_RUN" then
            blockedReason = blockedReason or "CLEANUP_LEFTOVER"
        elseif report.restore == "FAIL" or report.restore == "NOT_RUN" then
            blockedReason = blockedReason or "RESTORE_LEFTOVER"
        end
        locked = false
    end
    if not ok then error(report) end
    return report
end
return Runner
