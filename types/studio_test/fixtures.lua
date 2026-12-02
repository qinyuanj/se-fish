---@meta common.test.fixtures
-- 官方共享测试底座 common/test/fixtures.lua 的类型声明（ADR-0047，仅类型，不进运行期与打包）。

---@class StudioTestFixtureHandle
---@field ctx table
---@field scope string
---@field OwnForTest fun(self: StudioTestFixtureHandle, label: string, destroy: fun(): any)
---@field TrackForTest fun(self: StudioTestFixtureHandle, label: string, cleanup: fun(): any)
---@field WaitForTest fun(self: StudioTestFixtureHandle, predicate: (fun(): boolean), label?: string, attempts?: number, interval?: number): boolean, any
---@field AssertForTest fun(self: StudioTestFixtureHandle, id: string, label?: string, ok?: boolean, detail?: any): boolean
---@field AssertEqualForTest fun(self: StudioTestFixtureHandle, id: string, label?: string, actual?: any, expected?: any): boolean
---@field CaptureForTest fun(self: StudioTestFixtureHandle, id: string, read: fun(): any, equal?: fun(a: any, b: any): boolean): any

---@class StudioTestFixtures
---@field CopyForTest fun(value: any): any
---@field SameForTest fun(left: any, right: any): boolean
---@field NewForTest fun(ctx: table, options?: table): StudioTestFixtureHandle
---@field AssertErrorsDrainedForTest fun(ctx: table, id: string, label?: string, drain?: fun(): table): boolean
local Fixtures = {}

return Fixtures
