-- @runtime common
-- Copy to common/test/framework_test.lua. Framework probes, not gameplay coverage.
local RunService = game:GetService("RunService")
if not RunService:IsStudio() then return {} end
local F = require("common.test.framework")
local Fixtures = require("common.test.fixtures")
local Runner = require("common.test.runner")
local M = {}
local function metadata(parent)
    return { kind = "UNIT", realm = RunService:IsClient() and "CLIENT" or "SERVER",
        scope = "FRAMEWORK_PROBE", selection = "framework_probe", parent = parent }
end
function M.RunForTest()
    return F.WithRunForTest(metadata(nil), function(ctx)
        local locked, blocked = Runner.LockedForTest()
        if locked or blocked then return F.BlockForTest(ctx, blocked or "TEST_IN_PROGRESS") end
        F.CaseForTest(ctx, "framework", "fixtures.reverse-order", "reverse cleanup and baseline", function(c)
            local order, value = {}, 0
            local fx = Fixtures.NewForTest(c)
            fx:CaptureForTest("fixture.baseline", function() return { value = value } end)
            fx:TrackForTest("verify-order", function()
                F.AssertEqualForTest(c, "fixture.order", "reverse order", table.concat(order), "BA")
                value = 0
            end)
            fx:OwnForTest("first", function() order[#order + 1] = "A" end)
            fx:OwnForTest("second", function() order[#order + 1] = "B" end)
            value = 1
        end)
        for _, mode in ipairs({ "throw", "false", "assert" }) do
            F.CaseForTest(ctx, "framework", "cleanup." .. mode, "cleanup failure blocks next case", function(c)
                local executed = false
                local report = F.WithRunForTest(metadata(ctx.runId), function(child)
                    F.CaseForTest(child, "probe", "probe.cleanup", mode, function(cc)
                        F.OnCleanupForTest(cc, "case", "controlled-failure", function()
                            if mode == "throw" then error("CONTROLLED_FAILURE") end
                            if mode == "false" then return false end
                            F.AssertForTest(cc, "probe.cleanup", "controlled failure", false)
                        end)
                    end)
                    F.CaseForTest(child, "probe", "probe.next", "must not execute", function() executed = true end)
                end)
                F.AssertForTest(c, "cleanup." .. mode, "failure is not swallowed",
                    report.status == "FAIL" and report.cleanup == "FAIL"
                        and report.cases[2].status == "NOT_RUN" and not executed)
            end)
        end
        F.CaseForTest(ctx, "framework", "restore.independent", "case success cannot satisfy run requirement", function(c)
            local report = F.WithRunForTest(metadata(ctx.runId), function(child)
                F.CaseForTest(child, "probe", "probe.restored", "case restore", function(cc)
                    F.RequireRestoreForTest(cc)
                    F.MarkRestoreForTest(cc, true)
                end)
                F.RequireRestoreForTest(child)
            end)
            F.AssertForTest(c, "restore.independent", "run requirement remains unattempted",
                report.status == "FAIL" and report.restore == "NOT_RUN" and report.cases[1].passed)
        end)
        F.CaseForTest(ctx, "framework", "restore.sticky", "recorded failure remains failed", function(c)
            local report = F.WithRunForTest(metadata(ctx.runId), function(child)
                F.CaseForTest(child, "probe", "probe.restore", "sticky restore", function(cc)
                    F.MarkRestoreForTest(cc, false, "CONTROLLED_RESTORE_FAILURE")
                    F.MarkRestoreForTest(cc, true)
                end)
            end)
            F.AssertForTest(c, "restore.sticky", "success does not erase failure",
                report.status == "FAIL" and report.restore == "FAIL")
        end)
        F.CaseForTest(ctx, "framework", "finalizing.registration", "no registration during cleanup", function(c)
            local report = F.WithRunForTest(metadata(ctx.runId), function(child)
                F.CaseForTest(child, "probe", "probe.body", "body", function(cc)
                    F.AssertForTest(cc, "probe.body", "body", true)
                end)
                F.OnCleanupForTest(child, "run", "late-registration", function()
                    F.OnCleanupForTest(child, "run", "late", function() end)
                end)
            end)
            F.AssertForTest(c, "finalizing.registration", "late registration cannot pass", report.cleanup == "FAIL")
        end)
        F.CaseForTest(ctx, "framework", "runner.leftover", "failed cleanup blocks later run", function(c)
            local first = Runner.WithLockForTest(metadata(ctx.runId), function(child)
                F.CaseForTest(child, "probe", "probe.lock", "lock", function(cc)
                    F.OnCleanupForTest(cc, "case", "controlled-empty-cleanup", function() return false end)
                end)
            end)
            local second = Runner.WithLockForTest(metadata(ctx.runId), function() error("MUST_NOT_EXECUTE") end)
            local isLocked, reason = Runner.LockedForTest()
            -- No real resources were acquired; verify the exact owned blocker before clearing it.
            local clear = not isLocked and reason == "CLEANUP_LEFTOVER"
                and Runner.ClearBlockedForTest("CLEANUP_LEFTOVER")
            F.AssertForTest(c, "runner.leftover", "block persists until inspected",
                first.cleanup == "FAIL" and second.status == "BLOCKED" and clear == true)
        end)
        F.CaseForTest(ctx, "framework", "coverage.requirements", "generic requirement counts and detail", function(c)
            local defaults = F.WithRunForTest(metadata(ctx.runId), function(child)
                F.CaseForTest(child, "probe", "probe.default", "default counts", function(cc)
                    F.AssertForTest(cc, "probe.default", "body", true)
                end)
            end)
            local zero = defaults.coverageCounts
            F.AssertForTest(c, "coverage.defaults", "unrequested coverage is zero",
                defaults.coverage == "NOT_REQUESTED" and zero.requirementsTotal == 0
                    and zero.requirementsPassed == 0 and zero.requirementsFailed == 0
                    and zero.requirementsNotRun == 0 and zero.requirementsNotApplicable == 0)
            local fullMetadata = metadata(ctx.runId)
            fullMetadata.requireCompleteCoverage = true
            local complete = F.WithRunForTest(fullMetadata, function(child)
                F.CaseForTest(child, "probe", "probe.covered", "required evidence", function(cc)
                    F.AssertForTest(cc, "probe.covered", "body", true)
                end)
                F.CoverForTest(child, "COMPLETE", {
                    requirementsTotal = 2, requirementsPassed = 1, requirementsFailed = 0,
                    requirementsNotRun = 0, requirementsNotApplicable = 1,
                }, { notes = { "one requirement explicitly out of scope" } })
            end)
            F.AssertForTest(c, "coverage.complete", "counts and extension detail preserved",
                complete.passed and complete.coverageCounts.requirementsTotal == 2
                    and complete.coverageCounts.requirementsPassed == 1
                    and complete.coverageCounts.requirementsNotApplicable == 1
                    and complete.coverageDetail.notes[1] == "one requirement explicitly out of scope")
            local partial = F.WithRunForTest(fullMetadata, function(child)
                F.CaseForTest(child, "probe", "probe.partial", "partial evidence", function(cc)
                    F.AssertForTest(cc, "probe.partial", "body", true)
                end)
                F.CoverForTest(child, "PARTIAL", {
                    requirementsTotal = 3, requirementsPassed = 1, requirementsFailed = 1,
                    requirementsNotRun = 1, requirementsNotApplicable = 0,
                })
            end)
            F.AssertForTest(c, "coverage.incomplete", "complete mode rejects missing coverage",
                partial.status == "FAIL" and partial.reason == "COVERAGE_INCOMPLETE"
                    and partial.coverageCounts.requirementsFailed == 1
                    and partial.coverageCounts.requirementsNotRun == 1)
        end)
        F.CaseForTest(ctx, "framework", "selection.empty", "invalid selection and empty run", function(c)
            local _, invalid = Runner.ResolveSelectionForTest({}, {})
            local _, unknown = Runner.ResolveSelectionForTest({}, "missing")
            local report = F.WithRunForTest(metadata(ctx.runId), function() end)
            F.AssertForTest(c, "selection.empty", "no evidence is not pass",
                invalid == "INVALID_SUITE_NAME" and unknown == "UNKNOWN_SUITE" and report.status == "FAIL")
        end)
    end)
end
return M
