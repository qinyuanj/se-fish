-- Studio 运行时测试单行结构化日志解析器（开发区工具，不进三端出货集，ADR-0047）。
-- 严格匹配官方单行协议：[TEST][UNIT|INTEGRATION|E2E] <EVENT> key=value ...
-- 负责百分号解码、按 run/parent/realm 聚合事件、识别 PASS/FAIL/BLOCKED/REJECTED 与缺 RESULT 的未完成态。
local M = {}

---@param text any
---@return string
function M.decode_percent(text)
    local raw = tostring(text or "")
    return (raw:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

local function trim_line_noise(payload)
    local out = tostring(payload or "")
    -- 兼容 JSON 序列化日志行（如 "...\"message\":\"[TEST][E2E] RESULT ...\"}"）
    out = out:gsub("\\r\\n.*$", ""):gsub("\\n.*$", "")
    out = out:gsub('["}\r\n]+$', "")
    return out
end

local VALID_KINDS = {
    UNIT = true,
    INTEGRATION = true,
    E2E = true,
}

---@param line string
---@param line_index integer?
---@return table?
function M.parse_line(line, line_index)
    if type(line) ~= "string" then return nil end
    local kind, event, rest = line:match("%[TEST%]%[([A-Z0-9]+)%] ([A-Z]+) (.*)$")
    if not kind or not VALID_KINDS[kind] or not event then return nil end
    local cleaned = trim_line_noise(rest)
    local fields = {}
    for token in cleaned:gmatch("%S+") do
        local key, value = token:match("^([%w_%-]+)=(.*)$")
        if key then
            fields[key] = M.decode_percent(value)
        end
    end
    return {
        kind = kind,
        event = event,
        fields = fields,
        raw = line,
        line_index = line_index or 0,
    }
end

---@param text string
---@return table
function M.parse_logs(text)
    local events = {}
    local runs = {}
    local run_order = {}
    local line_index = 0
    for line in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
        line_index = line_index + 1
        local ev = M.parse_line(line, line_index)
        if ev then
            events[#events + 1] = ev
            local run_id = ev.fields.run
            if run_id and run_id ~= "" then
                local rec = runs[run_id]
                if not rec then
                    rec = {
                        run = run_id,
                        kind = ev.kind,
                        realm = ev.fields.realm,
                        parent = ev.fields.parent ~= "-" and ev.fields.parent or nil,
                        selection = ev.fields.selection,
                        scope = ev.fields.scope,
                        begin_index = nil,
                        result_index = nil,
                        begin_event = nil,
                        result_event = nil,
                        cases = {},
                        cleanups = {},
                        asserts = {},
                        details = {},
                        complete = false,
                        status = "INCOMPLETE",
                    }
                    runs[run_id] = rec
                    run_order[#run_order + 1] = run_id
                end
                if ev.fields.realm and not rec.realm then rec.realm = ev.fields.realm end
                if ev.fields.parent and ev.fields.parent ~= "-" and not rec.parent then
                    rec.parent = ev.fields.parent
                end
                if ev.event == "BEGIN" then
                    rec.begin_index = line_index
                    rec.begin_event = ev
                    rec.selection = ev.fields.selection or rec.selection
                    rec.scope = ev.fields.scope or rec.scope
                elseif ev.event == "RESULT" then
                    rec.result_index = line_index
                    rec.result_event = ev
                    rec.complete = true
                    rec.status = ev.fields.status or "UNKNOWN"
                    rec.reason = ev.fields.reason
                    rec.message = ev.fields.message
                    rec.cleanup = ev.fields.cleanup
                    rec.restore = ev.fields.restore
                    rec.coverage = ev.fields.coverage
                    rec.cases_total = tonumber(ev.fields.cases_total) or 0
                    rec.cases_passed = tonumber(ev.fields.cases_passed) or 0
                    rec.cases_failed = tonumber(ev.fields.cases_failed) or 0
                    rec.cases_not_run = tonumber(ev.fields.cases_not_run) or 0
                    rec.assertions_passed = tonumber(ev.fields.assertions_passed) or 0
                    rec.assertions_failed = tonumber(ev.fields.assertions_failed) or 0
                elseif ev.event == "CASE" then
                    rec.cases[#rec.cases + 1] = ev
                elseif ev.event == "CLEANUP" then
                    rec.cleanups[#rec.cleanups + 1] = ev
                elseif ev.event == "ASSERT" then
                    rec.asserts[#rec.asserts + 1] = ev
                elseif ev.event == "DETAIL" then
                    rec.details[#rec.details + 1] = ev
                end
            end
        end
    end
    return {
        events = events,
        runs = runs,
        run_order = run_order,
    }
end

local function is_clean_verdict(status)
    return status == "PASS" or status == "NOT_REQUIRED"
end

---@param parsed table
---@param run_id string
---@return table
function M.evaluate_run(parsed, run_id)
    local rec = parsed and parsed.runs and parsed.runs[run_id]
    if not rec then
        return {
            ok = false,
            complete = false,
            verdict = "NOT_FOUND",
            reason = "RUN_NOT_FOUND",
            run = run_id,
            children = {},
        }
    end

    local children = {}
    for _, id in ipairs(parsed.run_order or {}) do
        local candidate = parsed.runs[id]
        if candidate and candidate.parent == run_id then
            children[#children + 1] = candidate
        end
    end

    if not rec.complete or not rec.result_event then
        return {
            ok = false,
            complete = false,
            verdict = "INCOMPLETE",
            reason = "MISSING_RESULT",
            run = rec.run,
            kind = rec.kind,
            realm = rec.realm,
            record = rec,
            children = children,
        }
    end

    local issues = {}
    if rec.status ~= "PASS" then
        issues[#issues + 1] = "STATUS_" .. tostring(rec.status) .. ":" .. tostring(rec.reason or "-")
    end
    if not is_clean_verdict(rec.cleanup) then
        issues[#issues + 1] = "CLEANUP_" .. tostring(rec.cleanup)
    end
    if not is_clean_verdict(rec.restore) then
        issues[#issues + 1] = "RESTORE_" .. tostring(rec.restore)
    end

    -- 服务端跨端 E2E 根 run（且为 PASS 判据）必须成对核验客户端子 run 与先后顺序。
    if rec.kind == "E2E" and rec.realm == "SERVER" and rec.status == "PASS" then
        local client_child = nil
        for _, child in ipairs(children) do
            if child.realm == "CLIENT" then
                client_child = child
                break
            end
        end
        if not client_child then
            issues[#issues + 1] = "MISSING_CLIENT_CHILD_RUN"
        elseif not client_child.complete or not client_child.result_event then
            issues[#issues + 1] = "MISSING_CLIENT_CHILD_RESULT"
        else
            if client_child.status ~= "PASS" then
                issues[#issues + 1] = "CLIENT_CHILD_STATUS_" .. tostring(client_child.status)
            end
            if not is_clean_verdict(client_child.cleanup) then
                issues[#issues + 1] = "CLIENT_CHILD_CLEANUP_" .. tostring(client_child.cleanup)
            end
            if not is_clean_verdict(client_child.restore) then
                issues[#issues + 1] = "CLIENT_CHILD_RESTORE_" .. tostring(client_child.restore)
            end
            if (client_child.result_index or 0) >= (rec.result_index or 0) then
                issues[#issues + 1] = "CLIENT_RESULT_NOT_BEFORE_SERVER"
            end
        end
    end

    local ok = #issues == 0
    return {
        ok = ok,
        complete = true,
        verdict = ok and "PASS" or (rec.status == "PASS" and "FAIL" or rec.status),
        reason = ok and "-" or table.concat(issues, ","),
        run = rec.run,
        kind = rec.kind,
        realm = rec.realm,
        cleanup = rec.cleanup,
        restore = rec.restore,
        cases_passed = rec.cases_passed,
        cases_total = rec.cases_total,
        assertions_passed = rec.assertions_passed,
        assertions_failed = rec.assertions_failed,
        record = rec,
        children = children,
    }
end

---@param parsed table
---@param filter table?
---@param known_runs table<string, boolean>?
---@return table?
function M.latest_run(parsed, filter, known_runs)
    local order = parsed and parsed.run_order or {}
    for index = #order, 1, -1 do
        local id = order[index]
        if not (known_runs and known_runs[id]) then
            local rec = parsed.runs[id]
            local match = rec ~= nil
            if match and type(filter) == "table" then
                if filter.kind and rec.kind ~= filter.kind then match = false end
                if filter.realm and rec.realm ~= filter.realm then match = false end
                if filter.root_only and rec.parent ~= nil then match = false end
            end
            if match then return rec end
        end
    end
    return nil
end

return M
