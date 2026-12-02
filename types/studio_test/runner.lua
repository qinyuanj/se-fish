---@meta common.test.runner
-- 官方共享测试底座 common/test/runner.lua 的类型声明（ADR-0047，仅类型，不进运行期与打包）。

---@class StudioTestRunner
---@field LockedForTest fun(): boolean, string?
---@field BlockForTest fun(reason?: string)
---@field ClearBlockedForTest fun(reason?: string): boolean?, string?
---@field ResolveSelectionForTest fun(suites: table[], selection?: string): table[]?, string?
---@field DescribeForTest fun(suites: table[], realm: string, kind: string): table[]
---@field RunSelectionForTest fun(ctx: table, suites: table[], selection?: string, ...: any): boolean?, string?
---@field WithLockForTest fun(metadata: table, execute: fun(ctx: table), validate?: fun(ctx: table): boolean, string?): table
local Runner = {}

return Runner
