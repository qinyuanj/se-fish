-- 客户端 Studio 运行时 E2E 执行器（ADR-0047）。
-- 严格遵守官方跨端 E2E 契约：
--   - require 不自动装监听，由 StartForTest(options) 显式启动，重复 Start 不叠加连接；
--   - StopForTest() 幂等，清理/断连失败保留句柄供重试；
--   - 仅执行白名单预注册具名动作，拒绝未知动作与动态 Lua 代码；
--   - 按 (run, epoch, request) 幂等去重；异步回调独立 pcall + captured epoch 防护 + 错误缓冲；
--   - 子 run 通过 Runner.WithLockForTest 独立产出 [TEST][E2E] BEGIN/RESULT（带 parent），
--     并在客户端 RESULT 落盘后再上报 FINISHED，保证服务端根 RESULT 严格晚于客户端子 RESULT。
local RunService = game:GetService("RunService") ---@type any
local E2EClient = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return E2EClient
end

local Task = game:GetService("Task") ---@type any
local Framework = require("common.test.framework")
local Runner = require("common.test.runner")

local PROTOCOL_VERSION = 1

local SUITES = {
    {
        id = "shop_purchase",
        name = "客户端商店购买 E2E 具名动作套件",
        fixtures = { "client_spoke_store", "client_spoke_services" },
        evidence = { "formal_shop_send", "client_store_observation" },
        status = "IMPLEMENTED",
        load = function() return require("client.test.e2e.shop_purchase_test") end,
    },
    {
        id = "reconnect_shop_seq",
        name = "客户端重连商店权威与乱序 seq E2E 动作套件",
        fixtures = { "client_spoke_store", "client_spoke_services" },
        evidence = { "relay_authoritative_shop", "ordered_seq_drop" },
        status = "IMPLEMENTED",
        load = function() return require("client.test.e2e.reconnect_shop_seq_test") end,
    },
}

---@class E2EClientState
---@field started boolean
---@field epoch integer
---@field conn any
---@field cmd_event any
---@field report_event any
---@field options table
---@field active_run table?
---@field errors table[]
---@field listener_count integer
---@field disconnect_failures integer

---@type E2EClientState
local state = {
    started = false,
    epoch = 0,
    conn = nil,
    cmd_event = nil,
    report_event = nil,
    options = {},
    active_run = nil,
    errors = {},
    listener_count = 0,
    disconnect_failures = 0,
}

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

local function push_error(code, detail)
    state.errors[#state.errors + 1] = {
        code = tostring(code or "ERROR"),
        detail = tostring(detail or ""),
        epoch = state.epoch,
    }
end

local function find_suite(suite_id)
    for _, suite in ipairs(SUITES) do
        if suite.id == suite_id then return suite end
    end
    return nil
end

local function has_dynamic_code_field(data)
    if type(data) ~= "table" then return false end
    return data.code ~= nil or data.lua ~= nil or data.script ~= nil or data.chunk ~= nil
end

local function safe_fire_report(payload)
    local report_event = state.report_event
    if not report_event or type(report_event.FireServer) ~= "function" then
        push_error("REPORT_EVENT_UNAVAILABLE", tostring(payload and payload.op))
        return false
    end
    local ok, err = pcall(function()
        report_event:FireServer(payload)
    end)
    if not ok then
        push_error("REPORT_SEND_FAILED", err)
        return false
    end
    return true
end

local function make_reply(msg, op, extra)
    local out = {
        v = PROTOCOL_VERSION,
        op = op,
        run = msg and msg.run or nil,
        epoch = msg and msg.epoch or state.epoch,
        suite = msg and msg.suite or nil,
        case = msg and msg.case or nil,
        step = msg and msg.step or nil,
        request = msg and msg.request or nil,
    }
    if type(extra) == "table" then
        for key, value in pairs(extra) do
            out[key] = value
        end
    end
    return out
end

local function load_suite_actions(suite_id)
    local suite = find_suite(suite_id)
    if not suite then return nil, "UNKNOWN_SUITE" end
    if suite.status ~= "IMPLEMENTED" then return nil, "NOT_IMPLEMENTED" end
    local ok_mod, mod = pcall(suite.load)
    if not ok_mod then
        push_error("SUITE_LOAD_ERROR", tostring(suite_id) .. ":" .. tostring(mod))
        print("[client.test.e2e_client] 加载套件模块失败:", tostring(suite_id), tostring(mod))
        return nil, "SUITE_ACTIONS_MISSING"
    end
    if type(mod) ~= "table" or type(mod.ActionsForTest) ~= "function" then
        return nil, "SUITE_ACTIONS_MISSING"
    end
    local ok_actions, actions = pcall(mod.ActionsForTest)
    if not ok_actions then
        push_error("SUITE_ACTIONS_ERROR", tostring(suite_id) .. ":" .. tostring(actions))
        print("[client.test.e2e_client] 获取套件动作表失败:", tostring(suite_id), tostring(actions))
        return nil, "SUITE_ACTIONS_INVALID"
    end
    if type(actions) ~= "table" then
        return nil, "SUITE_ACTIONS_INVALID"
    end
    return actions
end

local function preload_run_suites(msg)
    local actions_by_suite = {}
    local msg_suite = msg.suite
    local data_suites = type(msg.data) == "table" and type(msg.data.suites) == "table" and msg.data.suites or nil

    if data_suites ~= nil and #data_suites > 0 then
        for _, suite_id in ipairs(data_suites) do
            if type(suite_id) ~= "string" or suite_id == "" then
                return nil, "UNKNOWN_SUITE"
            end
            if actions_by_suite[suite_id] == nil then
                local actions, err_code = load_suite_actions(suite_id)
                if not actions then return nil, err_code end
                actions_by_suite[suite_id] = actions
            end
        end
        if type(msg_suite) == "string" and msg_suite ~= "" and msg_suite ~= "ALL" and actions_by_suite[msg_suite] == nil then
            local actions, err_code = load_suite_actions(msg_suite)
            if not actions then return nil, err_code end
            actions_by_suite[msg_suite] = actions
        end
        return actions_by_suite
    end

    if msg_suite == nil or msg_suite == "" or msg_suite == "ALL" then
        local count = 0
        for _, suite in ipairs(SUITES) do
            if suite.status == "IMPLEMENTED" then
                local actions, err_code = load_suite_actions(suite.id)
                if not actions then return nil, err_code end
                actions_by_suite[suite.id] = actions
                count = count + 1
            end
        end
        if count == 0 then return nil, "SUITE_ACTIONS_MISSING" end
        return actions_by_suite
    end

    if type(msg_suite) ~= "string" then
        return nil, "UNKNOWN_SUITE"
    end
    local actions, err_code = load_suite_actions(msg_suite)
    if not actions then return nil, err_code end
    actions_by_suite[msg_suite] = actions
    return actions_by_suite
end

local function resolve_step_actions(session, cmd, action_name)
    local cmd_suite = type(cmd.suite) == "string" and cmd.suite ~= "" and cmd.suite or nil
    local target_suite = cmd_suite or session.suite

    if target_suite == "ALL" then
        for _, suite in ipairs(SUITES) do
            local cached = session.actions_by_suite[suite.id]
            if type(cached) == "table" and type(action_name) == "string" and type(cached[action_name]) == "function" then
                return suite.id, cached, nil
            end
        end
        return "ALL", nil, nil
    end

    local actions = session.actions_by_suite[target_suite]
    if actions == nil then
        local loaded, err_code = load_suite_actions(target_suite)
        if not loaded then
            return target_suite, nil, err_code
        end
        session.actions_by_suite[target_suite] = loaded
        actions = loaded
    end
    return target_suite, actions, nil
end

local function run_child_loop(session, captured_epoch)
    local metadata = {
        kind = Framework.KIND.E2E,
        realm = Framework.REALM.CLIENT,
        parent = session.server_run,
        selection = session.suite,
        scope = "client_e2e:" .. tostring(session.suite),
    }

    local wait_interval = tonumber(state.options.poll_interval) or 0.02
    local max_idle_ticks = tonumber(state.options.max_idle_ticks) or 1500
    local runtime_ctx = state.options.runtime_ctx or {}

    local ok_run, report = pcall(Runner.WithLockForTest, metadata, function(ctx)
        session.client_run = ctx.runId
        session.ctx = ctx
        Framework.RequireRestoreForTest(ctx, true)
        Framework.OnCleanupForTest(ctx, "run", "client_e2e_child_cleanup", function()
            local custom_cleanup = state.options.on_child_cleanup
            if type(custom_cleanup) == "function" then
                local ok_c, res_c = pcall(custom_cleanup, session)
                if not ok_c or res_c == false then
                    Framework.MarkRestoreForTest(ctx, false, ok_c and "CHILD_CLEANUP_FALSE" or tostring(res_c))
                    return false
                end
            end
            local err_clean = #session.run_errors == 0
            Framework.MarkRestoreForTest(ctx, err_clean, err_clean and nil or "CLIENT_CALLBACK_ERRORS")
            return err_clean
        end)

        safe_fire_report(make_reply(session.begin_msg, "STARTED", {
            client_run = ctx.runId,
            data = { client_epoch = captured_epoch },
        }))

        local idle_ticks = 0
        while not session.finished and state.epoch == captured_epoch do
            local cmd = table.remove(session.queue, 1)
            if cmd ~= nil then
                idle_ticks = 0
                if cmd.op == "FINISH" or cmd.op == "CANCEL" then
                    session.finish_msg = cmd
                    session.cancelled = cmd.op == "CANCEL"
                    session.finished = true
                    if session.cancelled and #ctx.cases == 0 then
                        Framework.BlockForTest(ctx, "CANCELLED_BY_SERVER")
                    end
                    break
                elseif cmd.op == "EXECUTE" then
                    local req_key = tostring(cmd.request or "")
                    local cached = req_key ~= "" and session.responses[req_key] or nil
                    if cached then
                        safe_fire_report(cached)
                    else
                        local data = type(cmd.data) == "table" and cmd.data or {}
                        local action_name = data.action
                        local reply
                        if has_dynamic_code_field(data) then
                            reply = make_reply(cmd, "ERROR", {
                                client_run = ctx.runId,
                                data = { code = "DYNAMIC_CODE_FORBIDDEN", detail = "动态 Lua 代码被拒绝" },
                            })
                        else
                            local step_suite, step_actions, suite_err = resolve_step_actions(session, cmd, action_name)
                            if suite_err ~= nil then
                                reply = make_reply(cmd, "ERROR", {
                                    client_run = ctx.runId,
                                    data = {
                                        code = suite_err,
                                        suite = tostring(step_suite),
                                        action = tostring(action_name),
                                    },
                                })
                            elseif type(action_name) ~= "string"
                                or type(step_actions) ~= "table"
                                or type(step_actions[action_name]) ~= "function" then
                                reply = make_reply(cmd, "ERROR", {
                                    client_run = ctx.runId,
                                    data = {
                                        code = "UNKNOWN_ACTION",
                                        action = tostring(action_name),
                                        suite = tostring(step_suite),
                                    },
                                })
                            else
                                local case_id = tostring(step_suite) .. ":" .. tostring(cmd.case or action_name) .. "#" .. tostring(cmd.step or req_key)
                                local action_obs = nil
                                local action_err = nil
                                local case_ok = Framework.CaseForTest(ctx, step_suite, case_id, action_name, function(case_ctx)
                                    local ok_call, res = pcall(step_actions[action_name], case_ctx, data.params or {}, runtime_ctx)
                                    if not ok_call then
                                        action_err = tostring(res)
                                        Framework.AssertForTest(case_ctx, "action_exec", action_name, false, action_err)
                                        return
                                    end
                                    action_obs = res
                                    Framework.AssertForTest(case_ctx, "action_exec", action_name, true)
                                end, { scope = "client_action:" .. action_name })

                                if case_ok and action_err == nil then
                                    reply = make_reply(cmd, "STEP_DONE", {
                                        client_run = ctx.runId,
                                        data = { action = action_name, observation = action_obs },
                                    })
                                else
                                    reply = make_reply(cmd, "ERROR", {
                                        client_run = ctx.runId,
                                        data = {
                                            code = "ACTION_FAILED",
                                            action = action_name,
                                            detail = action_err or "CASE_FAILED",
                                        },
                                    })
                                end
                            end
                        end
                        if req_key ~= "" then session.responses[req_key] = reply end
                        safe_fire_report(reply)
                    end
                end
            else
                idle_ticks = idle_ticks + 1
                if idle_ticks > max_idle_ticks then
                    session.finished = true
                    Framework.BlockForTest(ctx, "CLIENT_IDLE_TIMEOUT")
                    break
                end
                if Task and type(Task.Wait) == "function" then
                    Task:Wait(wait_interval)
                else
                    break
                end
            end
        end
    end)

    local finish_msg = session.finish_msg or session.begin_msg
    if state.active_run == session then
        state.active_run = nil
    end

    -- 仅在 Runner.WithLockForTest 完成并打印客户端 [TEST][E2E] RESULT 之后再发送 FINISHED。
    if ok_run and type(report) == "table" then
        safe_fire_report(make_reply(finish_msg, "FINISHED", {
            client_run = report.runId,
            data = {
                status = report.status,
                reason = report.reason,
                cleanup = report.cleanup,
                restore = report.restore,
                cases_total = report.casesTotal,
                cases_passed = report.casesPassed,
                cases_failed = report.casesFailed,
                assertions_passed = report.assertionsPassed,
                assertions_failed = report.assertionsFailed,
                error_count = #session.run_errors,
                errors = session.run_errors,
            },
        }))
    else
        push_error("CHILD_RUN_CRASH", report)
        safe_fire_report(make_reply(finish_msg, "ERROR", {
            client_run = session.client_run,
            data = { code = "CHILD_RUN_CRASH", detail = tostring(report) },
        }))
    end
end

local function handle_command(captured_epoch, msg)
    if state.epoch ~= captured_epoch then return end
    if type(msg) ~= "table" or msg.v ~= PROTOCOL_VERSION or type(msg.op) ~= "string" then
        push_error("INVALID_ENVELOPE", type(msg))
        return
    end
    local op = msg.op

    if op == "PROBE" then
        local runner_locked, blocked_reason = Runner.LockedForTest()
        if blocked_reason ~= nil then
            safe_fire_report(make_reply(msg, "ERROR", {
                data = { code = "CLIENT_BLOCKED", reason = blocked_reason },
            }))
            return
        end
        if (state.active_run ~= nil and state.active_run.server_run ~= msg.run) or runner_locked then
            safe_fire_report(make_reply(msg, "BUSY", {
                data = {
                    active_run = state.active_run and state.active_run.server_run or "RUNNER_LOCKED",
                },
            }))
            return
        end
        local suite_ids = {}
        for _, suite in ipairs(SUITES) do
            suite_ids[#suite_ids + 1] = suite.id
        end
        safe_fire_report(make_reply(msg, "READY", {
            data = { suites = suite_ids, client_epoch = captured_epoch },
        }))
        return
    end

    if op == "BEGIN_RUN" then
        local runner_locked, blocked_reason = Runner.LockedForTest()
        if blocked_reason ~= nil then
            safe_fire_report(make_reply(msg, "ERROR", {
                data = { code = "CLIENT_BLOCKED", reason = blocked_reason },
            }))
            return
        end
        if state.active_run ~= nil then
            if state.active_run.server_run == msg.run and state.active_run.server_epoch == msg.epoch then
                if state.active_run.client_run then
                    safe_fire_report(make_reply(msg, "STARTED", {
                        client_run = state.active_run.client_run,
                        data = { replayed = true },
                    }))
                end
                return
            end
            safe_fire_report(make_reply(msg, "BUSY", {
                data = { active_run = state.active_run.server_run },
            }))
            return
        end
        if runner_locked then
            safe_fire_report(make_reply(msg, "BUSY", {
                data = { active_run = "RUNNER_LOCKED" },
            }))
            return
        end
        if type(msg.run) ~= "string" or msg.run == "" then
            safe_fire_report(make_reply(msg, "ERROR", { data = { code = "INVALID_RUN_ID" } }))
            return
        end
        local actions_by_suite, err_code = preload_run_suites(msg)
        if not actions_by_suite then
            safe_fire_report(make_reply(msg, "ERROR", { data = { code = err_code } }))
            return
        end
        local session_suite = (type(msg.suite) == "string" and msg.suite ~= "") and msg.suite or "ALL"
        local session = {
            server_run = msg.run,
            server_epoch = msg.epoch,
            suite = session_suite,
            actions_by_suite = actions_by_suite,
            begin_msg = msg,
            queue = {},
            responses = {},
            run_errors = {},
            finished = false,
            cancelled = false,
            client_run = nil,
        }
        state.active_run = session
        if Task and type(Task.Spawn) == "function" then
            Task:Spawn(function()
                local ok_spawn, spawn_err = pcall(run_child_loop, session, captured_epoch)
                if not ok_spawn then
                    push_error("CHILD_SPAWN_ERROR", spawn_err)
                    if state.active_run == session then state.active_run = nil end
                end
            end)
        else
            run_child_loop(session, captured_epoch)
        end
        return
    end

    if op == "EXECUTE" or op == "FINISH" or op == "CANCEL" then
        local active = state.active_run
        if not active or active.server_run ~= msg.run or active.server_epoch ~= msg.epoch then
            safe_fire_report(make_reply(msg, "ERROR", { data = { code = "STALE_OR_UNKNOWN_RUN" } }))
            return
        end
        -- 校验白名单内是否包含强制错误测试钩子前，先将命令入队交由子 run 协程串行执行。
        active.queue[#active.queue + 1] = msg
        return
    end

    safe_fire_report(make_reply(msg, "ERROR", { data = { code = "UNKNOWN_OP", op = op } }))
end

---@return table[]
function E2EClient.ListSuitesForTest()
    ensure_studio()
    return Runner.DescribeForTest(SUITES, Framework.REALM.CLIENT, Framework.KIND.E2E)
end

---@param options table?
---@return table
function E2EClient.StartForTest(options)
    ensure_studio()
    if options ~= nil and type(options) ~= "table" then error("INVALID_OPTIONS") end
    state.options = options or {}

    -- 重复 Start 不叠加连接：复用现有监听句柄，仅更新 options。
    if state.started and state.conn ~= nil then
        return {
            started = true,
            reused = true,
            epoch = state.epoch,
            listener_count = state.listener_count,
        }
    end

    local events = Framework.GetEventsForTest()
    local cmd_event = type(events) == "table" and events.Command or nil
    local report_event = type(events) == "table" and events.Report or nil
    if not cmd_event or not report_event then error("QA_EVENTS_UNAVAILABLE") end
    state.cmd_event = cmd_event
    state.report_event = report_event
    state.epoch = state.epoch + 1
    local captured_epoch = state.epoch

    local on_client_event = cmd_event.OnClientEvent
    if not on_client_event or type(on_client_event.Connect) ~= "function" then
        error("CMD_EVENT_CONNECT_UNAVAILABLE")
    end

    local conn = on_client_event:Connect(function(payload)
        local ok_cb, cb_err = pcall(handle_command, captured_epoch, payload)
        if not ok_cb then
            push_error("CALLBACK_ERROR", cb_err)
            if state.active_run then
                state.active_run.run_errors[#state.active_run.run_errors + 1] = tostring(cb_err)
            end
        end
    end)

    state.conn = conn
    state.started = true
    state.listener_count = state.listener_count + 1
    return {
        started = true,
        reused = false,
        epoch = captured_epoch,
        listener_count = state.listener_count,
    }
end

---@return table
function E2EClient.StopForTest()
    ensure_studio()
    state.epoch = state.epoch + 1
    if state.active_run ~= nil then
        state.active_run.finished = true
        state.active_run.cancelled = true
    end

    local conn = state.conn
    if conn ~= nil then
        local ok_disc, disc_err = pcall(function()
            if type(conn.Disconnect) == "function" then
                conn:Disconnect()
            elseif type(conn) == "function" then
                conn()
            end
        end)
        if not ok_disc then
            state.disconnect_failures = state.disconnect_failures + 1
            push_error("DISCONNECT_FAILED", disc_err)
            -- 断开失败必须保留句柄与错误记录，供调用方重试。
            return {
                stopped = false,
                error = tostring(disc_err),
                has_connection = true,
                epoch = state.epoch,
            }
        end
        state.conn = nil
    end

    state.started = false
    state.active_run = nil
    return {
        stopped = true,
        has_connection = false,
        epoch = state.epoch,
    }
end

---@return table
function E2EClient.GetDiagnosticsForTest()
    ensure_studio()
    local errs = {}
    for index, item in ipairs(state.errors) do
        errs[index] = { code = item.code, detail = item.detail, epoch = item.epoch }
    end
    return {
        started = state.started,
        has_connection = state.conn ~= nil,
        epoch = state.epoch,
        listener_count = state.listener_count,
        disconnect_failures = state.disconnect_failures,
        active_run = state.active_run and state.active_run.server_run or nil,
        active_client_run = state.active_run and state.active_run.client_run or nil,
        error_count = #errs,
        errors = errs,
    }
end

return E2EClient
