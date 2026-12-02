---@meta common.test.framework
-- 官方共享测试底座 common/test/framework.lua 的类型声明（ADR-0047，仅类型，不进运行期与打包）。

---@class StudioTestFramework
---@field KIND { UNIT: string, INTEGRATION: string, E2E: string }
---@field REALM { SERVER: string, CLIENT: string }
---@field COVERAGE { NOT_REQUESTED: string, PARTIAL: string, COMPLETE: string, BLOCKED: string }
---@field GetEventsForTest fun(): { Command: any, Report: any }
---@field EncodeForTest fun(value: any): string
---@field EmitForTest fun(kind: string, event: string, fields: table[])
---@field LogForTest fun(ctx: table, event: string, fields: table[])
---@field WaitForForTest fun(predicate: (fun(): boolean), label?: string, attempts?: number, interval?: number): boolean
---@field AssertForTest fun(ctx: table, assertion_id: string, label?: string, ok?: boolean, detail?: any): boolean
---@field AssertEqualForTest fun(ctx: table, assertion_id: string, label?: string, actual?: any, expected?: any, detail?: any): boolean
---@field OnCleanupForTest fun(ctx: table, scope?: string, label?: string, fn?: fun(): any)
---@field RequireRestoreForTest fun(ctx: table, required?: boolean)
---@field MarkRestoreForTest fun(ctx: table, passed: boolean, detail?: any): boolean
---@field RestoreSummaryForTest fun(ctx: table): string, any
---@field RestoreVerdictForTest fun(ctx: table): boolean?, any
---@field CleanupVerdictForTest fun(ctx: table): boolean?, any
---@field ReclaimVerdictForTest fun(ctx: table): boolean?, any
---@field RejectForTest fun(ctx: table, code?: string, message?: any): nil, string
---@field BlockForTest fun(ctx: table, code?: string, message?: any): nil, string
---@field CoverForTest fun(ctx: table, status: string, counts?: table, detail?: any)
---@field CaseForTest fun(ctx: table, suite_id: string, case_id: string, name?: string, body?: fun(ctx: table), options?: table): boolean
---@field AbortedForTest fun(ctx: table): boolean
---@field WithRunForTest fun(metadata: table, execute: fun(ctx: table)): table
local Framework = {}

return Framework
