-- @runtime common
-- Copy to common/test/framework.lua. Runtime helpers are Studio-only.
local Framework = {}
local RunService = game:GetService("RunService")
if not RunService:IsStudio() then return Framework end
local Task = game:GetService("Task")

local LOG_PREFIX = "[TEST]"
Framework.KIND = { UNIT = "UNIT", INTEGRATION = "INTEGRATION", E2E = "E2E" }
Framework.REALM = { SERVER = "SERVER", CLIENT = "CLIENT" }
Framework.STATUS = { PASS = "PASS", FAIL = "FAIL", BLOCKED = "BLOCKED", REJECTED = "REJECTED" }
Framework.COVERAGE = { COMPLETE = "COMPLETE", PARTIAL = "PARTIAL", NOT_REQUESTED = "NOT_REQUESTED", BLOCKED = "BLOCKED" }
Framework.CLEANUP = { PASS = "PASS", FAIL = "FAIL", NOT_REQUIRED = "NOT_REQUIRED", NOT_RUN = "NOT_RUN" }
Framework.RESTORE = Framework.CLEANUP
Framework.PHASE = { RUNNING = "RUNNING", FINALIZING = "FINALIZING", FINISHED = "FINISHED" }
Framework.EVENTS = {
    BEGIN = "BEGIN", CASE = "CASE", ASSERT = "ASSERT", CLEANUP = "CLEANUP",
    RESTORE = "RESTORE", COVERAGE = "COVERAGE", DETAIL = "DETAIL", RESULT = "RESULT",
}

local function Studio()
    if not RunService:IsStudio() then error("NOT_STUDIO") end
end
local function Writable(ctx, runningOnly)
    Studio()
    if ctx.finished then error("RUN_FINISHED") end
    if runningOnly and ctx.phase ~= Framework.PHASE.RUNNING then error("RUN_FINALIZING") end
end
local function Summary(value)
    local text = tostring(value):match("[^\r\n]*") or ""
    if #text > 200 then text = text:sub(1, 200) .. "..." end
    return text
end
function Framework.EncodeForTest(value)
    return (tostring(value):gsub("[^A-Za-z0-9._:%-]", function(char)
        return string.format("%%%02X", string.byte(char))
    end))
end
local function Format(value)
    if value == nil then return "-" end
    return Framework.EncodeForTest(value)
end
function Framework.EmitForTest(kind, event, fields)
    Studio()
    local parts, seen = { LOG_PREFIX .. "[" .. kind .. "] " .. event }, {}
    for _, field in ipairs(fields or {}) do
        local key = field[1]
        if type(key) ~= "string" or not key:match("^[a-z][a-z0-9_]*$") or seen[key] then
            error("INVALID_OR_DUPLICATE_LOG_KEY")
        end
        seen[key] = true
        parts[#parts + 1] = key .. "=" .. Format(field[2])
    end
    print(table.concat(parts, " "))
end
function Framework.LogForTest(ctx, event, extra)
    Writable(ctx)
    if event == "BEGIN" or event == "RESULT" then error("FRAMEWORK_OWNED_EVENT") end
    local fields = { { "v", 1 }, { "run", ctx.runId }, { "parent", ctx.parent or "-" }, { "realm", ctx.realm } }
    for _, field in ipairs(extra or {}) do fields[#fields + 1] = field end
    Framework.EmitForTest(ctx.kind, event, fields)
end

-- Explicit, realm-local, reusable channels; require does not create them.
local events
function Framework.GetEventsForTest()
    Studio()
    if not events then
        events = {
            Command = RemoteEvent.New("QATestCommand"),
            Report = RemoteEvent.New("QATestReport"),
        }
    end
    return events
end
function Framework.WaitForForTest(predicate, label, attempts, interval)
    Studio()
    attempts, interval = attempts or 100, interval or 0.1
    if type(predicate) ~= "function" or type(attempts) ~= "number"
        or attempts < 1 or attempts % 1 ~= 0 or attempts == math.huge
        or type(interval) ~= "number" or interval <= 0 or interval ~= interval or interval == math.huge then
        error("INVALID_WAIT_OPTIONS")
    end
    for index = 1, attempts do
        Studio()
        if predicate() then return true end
        if index < attempts then Task:Wait(interval) end
    end
    error("TIMEOUT: " .. tostring(label))
end

function Framework.AssertForTest(ctx, assertionId, label, ok, detail)
    Writable(ctx)
    if type(assertionId) ~= "string" or assertionId == "" then error("ASSERTION_ID_REQUIRED") end
    ok = ok == true
    local key = ok and "assertionsPassed" or "assertionsFailed"
    ctx[key] = ctx[key] + 1
    local row = ctx.currentCase
    if row then
        row[key] = row[key] + 1
        row.assertionResults[#row.assertionResults + 1] = {
            assertionId = assertionId, label = label, passed = ok, detail = detail,
        }
    end
    if not ok then
        Framework.LogForTest(ctx, "ASSERT", {
            { "suite", row and row.suiteId or "-" }, { "case", row and row.caseId or "-" },
            { "assertion", assertionId }, { "label", label or assertionId }, { "detail", detail },
        })
    end
    return ok
end
function Framework.AssertEqualForTest(ctx, assertionId, label, actual, expected, detail)
    return Framework.AssertForTest(ctx, assertionId, label, actual == expected,
        detail or ("expected=" .. tostring(expected) .. " actual=" .. tostring(actual)))
end
function Framework.OnCleanupForTest(ctx, scope, label, fn)
    Writable(ctx, true)
    scope = scope or "run"
    if (scope ~= "run" and scope ~= "case") or type(fn) ~= "function" then error("INVALID_CLEANUP") end
    if scope == "case" and not ctx.currentCase then error("ACTIVE_CASE_REQUIRED") end
    if ctx.cleaning then error("CLEANUP_REGISTRATION_DURING_CLEANUP") end
    ctx.cleanups[#ctx.cleanups + 1] = { scope = scope, label = label or "cleanup", fn = fn }
end

-- A run-level requirement is independent from every case-level requirement.
local function RestoreTarget(ctx)
    return ctx.currentCase or ctx
end
function Framework.RequireRestoreForTest(ctx, required)
    Writable(ctx)
    local target = RestoreTarget(ctx)
    if required ~= false then target.restoreRequired = true end
end
function Framework.MarkRestoreForTest(ctx, passed, detail)
    Writable(ctx)
    local target = RestoreTarget(ctx)
    target.restoreRequired, target.restoreAttempted = true, true
    if target.restorePassed ~= false then
        target.restorePassed = passed == true
        if passed ~= true then target.restoreDetail = detail or "RESTORE_NOT_PROVEN" end
    end
    return target.restorePassed
end
local function RestoreStatus(target)
    if not target.restoreRequired then return "NOT_REQUIRED" end
    if target.restorePassed == false then return "FAIL" end
    if not target.restoreAttempted then return "NOT_RUN" end
    return target.restorePassed == true and "PASS" or "FAIL"
end
function Framework.RestoreSummaryForTest(ctx)
    local status, detail = RestoreStatus(ctx), ctx.restoreDetail
    for _, row in ipairs(ctx.cases) do
        local nextStatus = RestoreStatus(row)
        if nextStatus == "FAIL" or (nextStatus == "NOT_RUN" and status ~= "FAIL")
            or (nextStatus == "PASS" and status == "NOT_REQUIRED") then
            status, detail = nextStatus, row.restoreDetail or (row.caseId .. ":" .. nextStatus)
        end
    end
    return status, detail
end
function Framework.RestoreVerdictForTest(ctx)
    local status, detail = Framework.RestoreSummaryForTest(ctx)
    if status == "PASS" or status == "NOT_REQUIRED" then return true end
    return nil, detail or ("RESTORE_" .. status)
end
function Framework.CleanupVerdictForTest(ctx)
    if #ctx.cleanupErrors > 0 then return nil, "CLEANUP_LEFTOVER" end
    for _, record in ipairs(ctx.cleanups) do
        if not record.done then return nil, "CLEANUP_PENDING" end
    end
    return true
end
function Framework.ReclaimVerdictForTest(ctx)
    if ctx.caseCleanupFailures > 0 then return nil, "REQUIRED_RECLAIM_FAILED" end
    return true
end
function Framework.RejectForTest(ctx, code, message)
    Writable(ctx)
    ctx.rejection = { code = code or "REJECTED", message = message }
    return nil, code
end
function Framework.BlockForTest(ctx, code, message)
    Writable(ctx)
    ctx.blocked = { code = code or "BLOCKED", message = message }
    return nil, code
end
function Framework.CoverForTest(ctx, status, counts, detail)
    Writable(ctx, true)
    if not Framework.COVERAGE[status] then error("INVALID_COVERAGE_STATUS") end
    ctx.coverageStatus = status
    ctx.coverageCounts = counts or ctx.coverageCounts
    ctx.coverageDetail = detail or ctx.coverageDetail
    Framework.LogForTest(ctx, "COVERAGE", { { "coverage", status } })
end

local function RunCleanups(ctx, scope)
    local passed = true
    ctx.cleaning = true
    for index = #ctx.cleanups, 1, -1 do
        local record = ctx.cleanups[index]
        if record.scope == scope and not record.done then
            record.done = true
            ctx.cleanupAttempted = true
            local failedBefore = ctx.assertionsFailed
            local ok, result = pcall(record.fn)
            local clean = ok and result ~= false and ctx.assertionsFailed == failedBefore
            local reason
            if not ok then reason = tostring(result)
            elseif result == false then reason = "NOT_RECLAIMED"
            elseif not clean then reason = "CLEANUP_ASSERTION_FAILED" end
            if not clean then
                passed = false
                ctx.cleanupErrors[#ctx.cleanupErrors + 1] = record.label .. ":" .. tostring(reason)
                if scope == "case" then ctx.caseCleanupFailures = ctx.caseCleanupFailures + 1 end
            end
            Framework.LogForTest(ctx, "CLEANUP", {
                { "case", ctx.currentCase and ctx.currentCase.caseId or "-" },
                { "cleanup", record.label }, { "status", clean and "PASS" or "FAIL" }, { "error", reason },
            })
        end
    end
    ctx.cleaning = false
    return passed
end
function Framework.CaseForTest(ctx, suiteId, caseId, name, body, options)
    Writable(ctx, true)
    if ctx.currentCase or ctx.cleaning then error("NESTED_CASE_NOT_SUPPORTED") end
    if type(suiteId) ~= "string" or suiteId == "" or type(caseId) ~= "string" or caseId == ""
        or type(body) ~= "function" then error("INVALID_CASE") end
    if ctx.caseIds[caseId] then error("DUPLICATE_CASE_ID") end
    ctx.caseIds[caseId] = true
    local row = {
        suiteId = suiteId, caseId = caseId, name = name or caseId, runId = ctx.runId, realm = ctx.realm,
        status = "NOT_RUN", passed = false, assertionsPassed = 0, assertionsFailed = 0,
        assertionResults = {}, scope = options and options.scope,
        fixtureOverrides = options and options.fixtureOverrides,
    }
    ctx.cases[#ctx.cases + 1] = row
    if ctx.aborted or ctx.blocked or ctx.rejection then
        Framework.LogForTest(ctx, "CASE", { { "suite", suiteId }, { "case", caseId }, { "status", "NOT_RUN" } })
        return false
    end
    ctx.currentCase, ctx.caseCleanupFailures = row, 0
    local ok, err = pcall(body, ctx)
    local clean = RunCleanups(ctx, "case")
    if not ok then
        row.error = Summary(err)
        Framework.LogForTest(ctx, "DETAIL", { { "case", caseId }, { "reason", "CASE_ERROR" }, { "detail", err } })
    end
    row.restore = RestoreStatus(row)
    if not clean then row.cleanupError = "CASE_CLEANUP_FAILED" end
    local restored = row.restore == "PASS" or row.restore == "NOT_REQUIRED"
    row.passed = ok and clean and restored and row.assertionsFailed == 0
    row.status = row.passed and "PASS" or "FAIL"
    if not ok or not clean or not restored then ctx.aborted = row.error or row.cleanupError or ("RESTORE_" .. row.restore) end
    ctx.currentCase = nil
    Framework.LogForTest(ctx, "CASE", {
        { "suite", suiteId }, { "case", caseId }, { "status", row.status },
        { "assertions_passed", row.assertionsPassed }, { "assertions_failed", row.assertionsFailed },
        { "cleanup", clean and "PASS" or "FAIL" },
    })
    return row.passed
end
function Framework.AbortedForTest(ctx)
    return ctx.aborted ~= nil or ctx.blocked ~= nil or ctx.rejection ~= nil
end

local counters = { SERVER = 0, CLIENT = 0 }
function Framework.WithRunForTest(metadata, execute)
    Studio()
    if type(metadata) ~= "table" or not Framework.KIND[metadata.kind]
        or not Framework.REALM[metadata.realm] or type(execute) ~= "function" then error("INVALID_RUN_METADATA") end
    local kind, realm = metadata.kind, metadata.realm
    counters[realm] = counters[realm] + 1
    local selection = metadata.selection
    if selection == nil then selection = "ALL"
    elseif type(selection) ~= "string" or selection == "" then selection = "-" end
    local ctx = {
        runId = string.lower(realm) .. ":" .. string.lower(kind) .. ":" .. counters[realm],
        parent = metadata.parent, realm = realm, kind = kind, selection = selection,
        scope = metadata.scope or "UNSPECIFIED", phase = "RUNNING", finished = false,
        cases = {}, caseIds = {}, plannedCases = 0, assertionsPassed = 0, assertionsFailed = 0,
        cleanups = {}, cleanupErrors = {}, caseCleanupFailures = 0,
        coverageStatus = metadata.coverageStatus or "NOT_REQUESTED",
        coverageCounts = {
            requirementsTotal = 0, requirementsPassed = 0, requirementsFailed = 0,
            requirementsNotRun = 0, requirementsNotApplicable = 0,
        }, coverageDetail = {},
    }
    Framework.EmitForTest(kind, "BEGIN", {
        { "v", 1 }, { "run", ctx.runId }, { "parent", ctx.parent or "-" }, { "realm", realm },
        { "selection", selection }, { "scope", ctx.scope },
    })
    local ok, err = pcall(execute, ctx)
    if not ok then
        ctx.error = Summary(err)
        Framework.LogForTest(ctx, "DETAIL", { { "reason", "UNCAUGHT_ERROR" }, { "detail", err } })
    end
    ctx.phase = "FINALIZING"
    RunCleanups(ctx, "run")
    local cleanupOK = Framework.CleanupVerdictForTest(ctx)
    local cleanup = "NOT_REQUIRED"
    if #ctx.cleanups > 0 then cleanup = cleanupOK and "PASS" or "FAIL" end
    local restore, restoreDetail = Framework.RestoreSummaryForTest(ctx)
    local passed, failed = 0, 0
    for _, row in ipairs(ctx.cases) do
        if row.passed then passed = passed + 1 elseif row.status == "FAIL" then failed = failed + 1 end
    end
    local total = math.max(#ctx.cases, ctx.plannedCases)
    local notRun = total - passed - failed
    local status, reason, message = "PASS", "-", nil
    if ctx.error or ctx.aborted or failed > 0 or ctx.assertionsFailed > 0 then
        status, reason, message = "FAIL", "EXECUTION_FAILED", ctx.error or ctx.aborted
    elseif not cleanupOK then status, reason = "FAIL", "CLEANUP_FAILED"
    elseif restore == "FAIL" or restore == "NOT_RUN" then status, reason, message = "FAIL", "RESTORE_" .. restore, restoreDetail
    elseif ctx.rejection then status, reason, message = "REJECTED", ctx.rejection.code, ctx.rejection.message
    elseif ctx.blocked then status, reason, message = "BLOCKED", ctx.blocked.code, ctx.blocked.message
    elseif passed == 0 or notRun > 0 then status, reason = "FAIL", "MISSING_CASE_EXECUTION"
    elseif metadata.requireCompleteCoverage and ctx.coverageStatus ~= "COMPLETE" then status, reason = "FAIL", "COVERAGE_INCOMPLETE" end
    local coverage = ctx.coverageStatus
    if status == "REJECTED" or status == "BLOCKED" then coverage = "BLOCKED" end
    local report = {
        runId = ctx.runId, parent = ctx.parent, realm = realm, kind = kind, selection = selection, scope = ctx.scope,
        status = status, passed = status == "PASS", reason = reason, message = message,
        casesTotal = total, casesPassed = passed, casesFailed = failed, casesNotRun = notRun,
        assertionsPassed = ctx.assertionsPassed, assertionsFailed = ctx.assertionsFailed,
        cleanup = cleanup, restore = restore, coverage = coverage, cases = ctx.cases,
        cleanupErrors = ctx.cleanupErrors, coverageCounts = ctx.coverageCounts, coverageDetail = ctx.coverageDetail,
    }
    local counts = ctx.coverageCounts
    ctx.phase, ctx.finished = "FINISHED", true
    Framework.EmitForTest(kind, "RESULT", {
        { "v", 1 }, { "run", ctx.runId }, { "parent", ctx.parent or "-" }, { "realm", realm },
        { "selection", selection }, { "scope", ctx.scope }, { "status", status },
        { "cases_total", total }, { "cases_passed", passed }, { "cases_failed", failed }, { "cases_not_run", notRun },
        { "assertions_passed", ctx.assertionsPassed }, { "assertions_failed", ctx.assertionsFailed },
        { "cleanup", cleanup }, { "restore", restore }, { "coverage", coverage },
        { "requirements_total", counts.requirementsTotal or 0 },
        { "requirements_passed", counts.requirementsPassed or 0 },
        { "requirements_failed", counts.requirementsFailed or 0 },
        { "requirements_not_run", counts.requirementsNotRun or 0 },
        { "requirements_not_applicable", counts.requirementsNotApplicable or 0 },
        { "reason", reason }, { "message", message and Summary(message) or "-" },
    })
    return report
end
return Framework
