-- 服务端 Studio 运行时 INTEGRATION 入口（ADR-0047）。
-- 对外提供官方契约：ListSuitesForTest()、RunForTest(player, context, suiteName)。
local RunService = game:GetService("RunService") ---@type any
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return {}
end

local Framework = require("common.test.framework")
local Runner = require("common.test.runner")
local RuntimeAdapter = require("server.test.utility.runtime_adapter")

local IntegrationTest = {}

local SUITES = {
    {
        id = "player_runtime",
        name = "服务端玩家运行时与存档保护集成套件",
        fixtures = { "online_player", "player_data", "save_host" },
        evidence = { "server_authority_state", "baseline_restore" },
        status = "IMPLEMENTED",
        load = function() return require("server.test.integration.player_runtime_test") end,
    },
    {
        id = "lose_client_sync",
        name = "服务端 LoseClient/OnRelay 与商店权威快照集成套件",
        fixtures = { "online_player", "player_data", "save_host" },
        evidence = { "lose_client_autosave_pause", "relay_force_push", "item_bar_seq" },
        status = "IMPLEMENTED",
        load = function() return require("server.test.integration.lose_client_sync_test") end,
    },
    {
        id = "runtime_ports_stop",
        name = "服务端窄端口构造校验、双轮启停零残留与 L4 失败分支套件",
        fixtures = { "server_runtime", "world_query" },
        evidence = { "double_start_shutdown_zero_residue", "ports_fail_fast", "world_query_verify_failed" },
        status = "IMPLEMENTED",
        load = function() return require("server.test.integration.runtime_ports_stop_test") end,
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
    return Runner.DescribeForTest(SUITES, Framework.REALM.SERVER, Framework.KIND.INTEGRATION)
end

---@param player any
---@param context table?
---@param suite_name string?
---@return table
function IntegrationTest.RunForTest(player, context, suite_name)
    ensure_studio()
    local runtime_ctx = {}
    local metadata = {
        kind = Framework.KIND.INTEGRATION,
        realm = Framework.REALM.SERVER,
        selection = suite_name,
        scope = "server_integration",
    }

    local function validate(_ctx)
        local valid_ctx, ctx_err = RuntimeAdapter.validate_context(context)
        if not valid_ctx then return false, ctx_err end
        local selected, sel_err = Runner.ResolveSelectionForTest(SUITES, suite_name)
        if not selected then return false, sel_err end
        local session, sess_err = RuntimeAdapter.resolve_player_session(player, valid_ctx)
        if not session then return false, sess_err end
        local qa_ok, qa_err = RuntimeAdapter.check_qa_slot(session, valid_ctx)
        if not qa_ok then return false, qa_err end
        runtime_ctx.context = valid_ctx
        runtime_ctx.session = session
        return true
    end

    local function execute(ctx)
        local session = runtime_ctx.session
        local baseline, cap_err = RuntimeAdapter.capture_baseline(session)
        if not baseline then
            return Framework.BlockForTest(ctx, cap_err or "BASELINE_CAPTURE_FAILED")
        end

        Framework.RequireRestoreForTest(ctx, true)
        Framework.OnCleanupForTest(ctx, "run", "restore_server_player_baseline", function()
            local ok_restore, restore_err = RuntimeAdapter.restore_baseline(session, baseline, { persist = false })
            if not ok_restore then
                Framework.MarkRestoreForTest(ctx, false, restore_err)
                return false
            end
            local ok_verify, verify_err = RuntimeAdapter.verify_baseline(session, baseline)
            Framework.MarkRestoreForTest(ctx, ok_verify, verify_err)
            return ok_verify
        end)

        -- 集成测试运行窗口内暂停自动存档，避免临时状态误落盘。
        if session.save_host and type(session.save_host.set_autosave_paused) == "function" then
            session.save_host:set_autosave_paused(session.user_id, true)
        end

        return Runner.RunSelectionForTest(ctx, SUITES, suite_name, runtime_ctx)
    end

    return Runner.WithLockForTest(metadata, execute, validate)
end

return IntegrationTest
