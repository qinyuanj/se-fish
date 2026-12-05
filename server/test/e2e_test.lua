-- 服务端 Studio 运行时跨端 E2E 编排入口（ADR-0047）。
-- 严格实现官方跨端 E2E 协议：
--   - 对外提供 ListSuitesForTest()、RunForTest(player, context, suiteName)；
--   - 通过 QATestCommand 定向 FireClient(player, payload)，通过 QATestReport.OnServerEvent 接收并强校验 sender == player；
--   - 协议状态机：PROBE -> READY/BUSY -> BEGIN_RUN -> STARTED -> EXECUTE -> STEP_DONE -> FINISH/CANCEL -> FINISHED；
--   - 预登记逆序收尾（远端 FINISH/CANCEL -> 断监听 -> 服务端基线恢复与校验），保证服务端根 RESULT 晚于客户端子 RESULT；
--   - 若客户端子清理或恢复失败，调用 Runner.BlockForTest("CHILD_EVIDENCE_LEFTOVER") 阻断后续 run。
local RunService = game:GetService("RunService") ---@type any
local E2ETest = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return E2ETest
end

local Framework = require("common.test.framework")
local Runner = require("common.test.runner")
local RuntimeAdapter = require("server.test.utility.runtime_adapter")

local PROTOCOL_VERSION = 1
local epoch_counter = 0

local SUITES = {
    {
        id = "shop_purchase",
        name = "跨端钓场商店购买与状态同步 E2E 套件",
        fixtures = { "online_player", "qa_slot", "client_e2e_listener" },
        evidence = { "server_authority_state", "client_store_observation", "dual_realm_restore" },
        status = "IMPLEMENTED",
        load = function() return require("server.test.e2e.shop_purchase_test") end,
    },
    {
        id = "reconnect_shop_seq",
        name = "跨端重连商店权威一致性与乱序 seq E2E 套件",
        fixtures = { "online_player", "qa_slot", "client_e2e_listener" },
        evidence = { "relay_authoritative_shop", "ordered_seq_drop", "dual_realm_restore" },
        status = "IMPLEMENTED",
        load = function() return require("server.test.e2e.reconnect_shop_seq_test") end,
    },
}

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

local function is_expected_sender(sender, player)
    if sender == nil or player == nil then return false end
    if sender == player then return true end
    local ok_s, s_uid = pcall(function() return sender.UserId end)
    local ok_p, p_uid = pcall(function() return player.UserId end)
    return ok_s and ok_p and s_uid ~= nil and s_uid == p_uid
end

---@return table[]
function E2ETest.ListSuitesForTest()
    ensure_studio()
    return Runner.DescribeForTest(SUITES, Framework.REALM.SERVER, Framework.KIND.E2E)
end

---@param player any
---@param context table?
---@param suite_name string?
---@return table
function E2ETest.RunForTest(player, context, suite_name)
    ensure_studio()
    local runtime_ctx = {}
    local metadata = {
        kind = Framework.KIND.E2E,
        realm = Framework.REALM.SERVER,
        selection = suite_name,
        scope = "cross_realm_e2e",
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
        local events = Framework.GetEventsForTest()
        local cmd_event = type(events) == "table" and events.Command or nil
        local report_event = type(events) == "table" and events.Report or nil
        if not cmd_event or not report_event then return false, "QA_EVENTS_UNAVAILABLE" end
        runtime_ctx.context = valid_ctx
        runtime_ctx.session = session
        runtime_ctx.selected = selected
        runtime_ctx.cmd_event = cmd_event
        runtime_ctx.report_event = report_event
        return true
    end

    local function execute(ctx)
        local session = runtime_ctx.session
        local opts = runtime_ctx.context
        local cmd_event = runtime_ctx.cmd_event
        local report_event = runtime_ctx.report_event
        local poll_attempts = tonumber(opts.poll_attempts) or 200
        local poll_interval = tonumber(opts.poll_interval) or 0.05

        local baseline, cap_err = RuntimeAdapter.capture_baseline(session)
        if not baseline then
            return Framework.BlockForTest(ctx, cap_err or "BASELINE_CAPTURE_FAILED")
        end

        epoch_counter = epoch_counter + 1
        local active_epoch = epoch_counter
        local req_seq = 0
        local replies_by_req = {}
        local finished_report = nil
        local client_started = false
        local client_run_id = nil
        local report_conn = nil
        local protocol_errors = {}

        local function next_request(tag)
            req_seq = req_seq + 1
            return tostring(ctx.runId) .. ":" .. tostring(tag) .. ":" .. tostring(req_seq)
        end

        local selected_suite_ids = {}
        for index, suite in ipairs(runtime_ctx.selected or {}) do
            selected_suite_ids[index] = suite.id
        end
        local is_single_suite = type(suite_name) == "string" and suite_name ~= ""
        local default_suite_id = is_single_suite and suite_name or "ALL"

        local function send_command(op, fields)
            local payload = {
                v = PROTOCOL_VERSION,
                op = op,
                run = ctx.runId,
                epoch = active_epoch,
                suite = fields and fields.suite or default_suite_id,
                case = fields and fields.case or nil,
                step = fields and fields.step or nil,
                request = fields and fields.request or next_request(string.lower(op)),
                data = fields and fields.data or nil,
            }
            cmd_event:FireClient(session.player, payload)
            return payload.request
        end

        local function wait_reply(request_id, label)
            local ok_wait, matched = pcall(Framework.WaitForForTest, function()
                return replies_by_req[request_id] ~= nil
            end, label or "wait_client_reply", poll_attempts, poll_interval)
            if not ok_wait or not matched then return nil, "TIMEOUT" end
            return replies_by_req[request_id]
        end

        -- 1) 先装服务端报告监听（只信 OnServerEvent 的真实 sender 身份，并校验 v/run/epoch）。
        report_conn = report_event.OnServerEvent:Connect(function(sender, payload)
            if not is_expected_sender(sender, session.player) then
                protocol_errors[#protocol_errors + 1] = "UNEXPECTED_SENDER"
                return
            end
            if type(payload) ~= "table" or payload.v ~= PROTOCOL_VERSION then
                protocol_errors[#protocol_errors + 1] = "INVALID_REPORT_ENVELOPE"
                return
            end
            if payload.run ~= ctx.runId or payload.epoch ~= active_epoch then
                return
            end
            if payload.op == "FINISHED" then
                finished_report = payload
            end
            if type(payload.request) == "string" and payload.request ~= "" then
                if replies_by_req[payload.request] == nil then
                    replies_by_req[payload.request] = payload
                end
            end
        end)

        -- 2) 按逆序预登记 run-level 收尾：
        --    登记顺序：服务端基线恢复 -> 断开 report_conn -> 远端 FINISH/CANCEL 与子端证据核验。
        --    执行顺序（逆序）：先收口客户端子 run 并核验子清理/恢复 -> 断监听 -> 最后恢复并核验服务端基线。
        Framework.RequireRestoreForTest(ctx, true)

        Framework.OnCleanupForTest(ctx, "run", "restore_server_e2e_baseline", function()
            local ok_res, res_err = RuntimeAdapter.restore_baseline(session, baseline, { persist = true })
            if not ok_res then
                Framework.MarkRestoreForTest(ctx, false, res_err)
                return false
            end
            local ok_ver, ver_err = RuntimeAdapter.verify_baseline(session, baseline)
            Framework.MarkRestoreForTest(ctx, ok_ver, ver_err)
            return ok_ver
        end)

        Framework.OnCleanupForTest(ctx, "run", "disconnect_e2e_report_listener", function()
            if report_conn ~= nil then
                local conn = report_conn
                report_conn = nil
                if type(conn.Disconnect) == "function" then
                    conn:Disconnect()
                elseif type(conn) == "function" then
                    conn()
                end
            end
            return true
        end)

        local function inspect_finished_report(report_msg)
            if type(report_msg) ~= "table" or report_msg.op ~= "FINISHED" then
                Runner.BlockForTest("CHILD_EVIDENCE_LEFTOVER")
                return false, "MISSING_CHILD_FINISHED"
            end
            if client_run_id ~= nil and report_msg.client_run ~= client_run_id then
                Runner.BlockForTest("CHILD_EVIDENCE_LEFTOVER")
                return false, "CLIENT_RUN_MISMATCH"
            end
            local info = type(report_msg.data) == "table" and report_msg.data or {}
            local child_clean = info.cleanup == "PASS" or info.cleanup == "NOT_REQUIRED"
            local child_restore = info.restore == "PASS" or info.restore == "NOT_REQUIRED"
            if not child_clean or not child_restore or (tonumber(info.error_count) or 0) > 0 then
                Runner.BlockForTest("CHILD_EVIDENCE_LEFTOVER")
                return false, "CHILD_CLEANUP_OR_RESTORE_FAILED"
            end
            if info.status ~= "PASS" then
                return false, "CHILD_STATUS_" .. tostring(info.status)
            end
            return true
        end

        Framework.OnCleanupForTest(ctx, "run", "finalize_remote_client_e2e", function()
            if not client_started then return true end
            if finished_report == nil then
                local cancel_op = Framework.AbortedForTest(ctx) and "CANCEL" or "FINISH"
                local req_id = send_command(cancel_op, {})
                local reply = wait_reply(req_id, "wait_client_finalize")
                if reply and reply.op == "FINISHED" then
                    finished_report = reply
                end
            end
            if #protocol_errors > 0 then
                Framework.LogForTest(ctx, "DETAIL", {
                    { "reason", "PROTOCOL_ERRORS" },
                    { "detail", table.concat(protocol_errors, ",") },
                })
            end
            local ok_child, child_err = inspect_finished_report(finished_report)
            if not ok_child then
                Framework.LogForTest(ctx, "DETAIL", {
                    { "reason", "CHILD_FINALIZE_FAILED" },
                    { "detail", child_err },
                })
                return false
            end
            return true
        end)

        -- 3) 握手阶段：PROBE -> READY
        local probe_req = send_command("PROBE", {})
        local probe_reply, probe_err = wait_reply(probe_req, "wait_client_probe")
        if not probe_reply then
            return Framework.BlockForTest(ctx, "CLIENT_PROBE_" .. tostring(probe_err), "客户端 E2E 监听未启动或响应超时")
        end
        if probe_reply.op == "BUSY" then
            return Framework.BlockForTest(ctx, "CLIENT_BUSY")
        end
        if probe_reply.op ~= "READY" then
            return Framework.BlockForTest(ctx, "CLIENT_PROBE_FAILED", tostring(probe_reply.op))
        end

        -- 4) 启动客户端子 run：BEGIN_RUN -> STARTED
        local target_suite = default_suite_id
        local begin_req = send_command("BEGIN_RUN", {
            suite = target_suite,
            data = { suites = selected_suite_ids },
        })
        local begin_reply, begin_err = wait_reply(begin_req, "wait_client_started")
        if not begin_reply then
            return Framework.BlockForTest(ctx, "CLIENT_BEGIN_" .. tostring(begin_err))
        end
        if begin_reply.op == "BUSY" then
            return Framework.BlockForTest(ctx, "CLIENT_BUSY")
        end
        if begin_reply.op ~= "STARTED" or type(begin_reply.client_run) ~= "string" then
            return Framework.BlockForTest(ctx, "CLIENT_BEGIN_FAILED", tostring(begin_reply.op))
        end
        client_started = true
        client_run_id = begin_reply.client_run

        -- 5) 调度 E2E 业务场景
        local e2e_ctx = {
            session = session,
            baseline = baseline,
            context = opts,
            client_run_id = client_run_id,
            execute_step = function(suite_id, case_id, step_id, action_name, params)
                local req_id = send_command("EXECUTE", {
                    suite = suite_id,
                    case = case_id,
                    step = step_id,
                    data = { action = action_name, params = params or {} },
                })
                local reply, err = wait_reply(req_id, "wait_step_" .. tostring(step_id))
                if not reply then return false, "STEP_TIMEOUT:" .. tostring(err) end
                if reply.suite ~= suite_id or reply.case ~= case_id or reply.step ~= step_id then
                    protocol_errors[#protocol_errors + 1] = "STEP_ENVELOPE_MISMATCH"
                    return false, "STEP_ENVELOPE_MISMATCH"
                end
                if reply.op ~= "STEP_DONE" then
                    local code = type(reply.data) == "table" and reply.data.code or reply.op
                    return false, "STEP_ERROR:" .. tostring(code)
                end
                return true, reply
            end,
        }

        Runner.RunSelectionForTest(ctx, SUITES, suite_name, e2e_ctx)

        -- 6) 正常路径下主动发 FINISH 等待客户端子 RESULT 完成并核验，再进入服务端收尾。
        local finish_op = Framework.AbortedForTest(ctx) and "CANCEL" or "FINISH"
        local finish_req = send_command(finish_op, { suite = target_suite })
        local finish_reply = wait_reply(finish_req, "wait_client_finished")
        if finish_reply and finish_reply.op == "FINISHED" then
            finished_report = finish_reply
        end
        return true
    end

    return Runner.WithLockForTest(metadata, execute, validate)
end

return E2ETest
