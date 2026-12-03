-- 客户端 Studio 运行时 INTEGRATION 入口（ADR-0047）。
-- 对外提供官方契约：ListSuitesForTest()、RunForTest(restoreContext, suiteName)。
local RunService = game:GetService("RunService") ---@type any
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return {}
end

local Framework = require("common.test.framework")
local Runner = require("common.test.runner")
local ClientAdapter = require("client.test.utility.client_adapter")

local IntegrationTest = {}

local SUITES = {
    {
        id = "client_runtime",
        name = "客户端 Store/UI/Spoke 运行时集成套件",
        fixtures = { "client_spoke_store", "client_spoke_services", "game_ui_root" },
        evidence = { "client_store_read", "spoke_cleanup" },
        status = "IMPLEMENTED",
        load = function() return require("client.test.integration.client_runtime_test") end,
    },
    {
        id = "connection_sync",
        name = "客户端连接态、同步横幅与乱序 seq 集成套件",
        fixtures = { "client_spoke_store", "client_spoke_services", "game_ui_root" },
        evidence = { "connected_gating", "relay_reset", "ordered_seq" },
        status = "IMPLEMENTED",
        load = function() return require("client.test.integration.connection_sync_test") end,
    },
}

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

---@return table[]
function IntegrationTest.ListSuitesForTest()
    ensure_studio()
    return Runner.DescribeForTest(SUITES, Framework.REALM.CLIENT, Framework.KIND.INTEGRATION)
end

---@param restore_context table?
---@param suite_name string?
---@return table
function IntegrationTest.RunForTest(restore_context, suite_name)
    ensure_studio()
    local runtime_ctx = {}
    local metadata = {
        kind = Framework.KIND.INTEGRATION,
        realm = Framework.REALM.CLIENT,
        selection = suite_name,
        scope = "client_integration",
    }

    local function validate(_ctx)
        local valid_ctx, ctx_err = ClientAdapter.validate_context(restore_context)
        if not valid_ctx then return false, ctx_err end
        local selected, sel_err = Runner.ResolveSelectionForTest(SUITES, suite_name)
        if not selected then return false, sel_err end
        if ClientAdapter.get_store(valid_ctx) == nil then return false, "CLIENT_STORE_NOT_READY" end
        if ClientAdapter.get_services(valid_ctx) == nil then return false, "CLIENT_SERVICES_NOT_READY" end
        runtime_ctx.context = valid_ctx
        return true
    end

    local function execute(ctx)
        local baseline = ClientAdapter.snapshot_state(runtime_ctx.context)
        Framework.RequireRestoreForTest(ctx, true)
        Framework.OnCleanupForTest(ctx, "run", "verify_client_integration_baseline", function()
            local restore_fn = runtime_ctx.context.restore
            if type(restore_fn) == "function" then
                local ok, res = pcall(restore_fn)
                if not ok or res == false then
                    Framework.MarkRestoreForTest(ctx, false, ok and "CUSTOM_RESTORE_FALSE" or tostring(res))
                    return false
                end
            end
            local current = ClientAdapter.snapshot_state(runtime_ctx.context)
            local matched = current.has_store == baseline.has_store
                and current.has_services == baseline.has_services
                and current.coin == baseline.coin
                and current.worm == baseline.worm
            Framework.MarkRestoreForTest(ctx, matched, matched and nil or "CLIENT_BASELINE_DRIFT")
            return matched
        end)

        return Runner.RunSelectionForTest(ctx, SUITES, suite_name, runtime_ctx)
    end

    return Runner.WithLockForTest(metadata, execute, validate)
end

return IntegrationTest
