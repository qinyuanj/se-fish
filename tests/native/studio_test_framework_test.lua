-- Studio 运行时测试框架（INTEGRATION + E2E + 日志解析器）离线行为测试（ADR-0047）。
-- 覆盖非 Studio 退化、官方底座 framework_test、双端 INTEGRATION、跨端 E2E 完整协议与连续两轮、异常边界及日志解析。
local StudioTestLog = dofile(".agents/skills/verify-se-fish/scripts/studio_test_log.lua")

local TEST_MODULES = {
    "common.test.framework",
    "common.test.fixtures",
    "common.test.runner",
    "common.test.framework_test",
    "server.test.utility.runtime_adapter",
    "server.test.integration.player_runtime_test",
    "server.test.integration_test",
    "server.test.e2e.shop_purchase_test",
    "server.test.e2e_test",
    "client.test.utility.client_adapter",
    "client.test.integration.client_runtime_test",
    "client.test.integration_test",
    "client.test.e2e.shop_purchase_test",
    "client.test.e2e_client",
}

local function make_signal(initial)
    local val = initial
    local subs = {}
    return {
        now = function() return val end,
        set = function(_, next_val)
            val = next_val
            for _, fn in pairs(subs) do fn(next_val) end
        end,
        subscribe = function(_, fn)
            local token = {}
            subs[token] = fn
            local disposed = false
            return {
                dispose = function()
                    disposed = true
                    subs[token] = nil
                end,
                is_disposed = function() return disposed end,
            }
        end,
        subscriber_count = function()
            local n = 0
            for _ in pairs(subs) do n = n + 1 end
            return n
        end,
    }
end

local function make_remote_bus(local_player)
    local channels = {}
    local function get_channel(name)
        if channels[name] then return channels[name] end
        local server_handlers = {}
        local client_handlers = {}
        local function add_handler(list, fn)
            local entry = { fn = fn, active = true }
            list[#list + 1] = entry
            return {
                Disconnect = function() entry.active = false end,
            }
        end
        local function dispatch(list, ...)
            local snapshot = {}
            for _, entry in ipairs(list) do
                if entry.active then snapshot[#snapshot + 1] = entry.fn end
            end
            for _, fn in ipairs(snapshot) do fn(...) end
        end
        local ch = {
            Name = name,
            OnServerEvent = { Connect = function(_, fn) return add_handler(server_handlers, fn) end },
            OnClientEvent = { Connect = function(_, fn) return add_handler(client_handlers, fn) end },
            FireClient = function(_, _target, payload)
                dispatch(client_handlers, payload)
            end,
            FireServer = function(_, payload)
                dispatch(server_handlers, local_player, payload)
            end,
            FireServerAs = function(_, sender, payload)
                dispatch(server_handlers, sender, payload)
            end,
        }
        channels[name] = ch
        return ch
    end
    return {
        New = function(name) return get_channel(name) end,
        channels = channels,
    }
end

local function create_harness(opts)
    opts = opts or {}
    local is_studio = opts.is_studio ~= false
    local logs = {}
    local saved_globals = {
        game = rawget(_G, "game"),
        RemoteEvent = rawget(_G, "RemoteEvent"),
        Vector3 = rawget(_G, "Vector3"),
        ClientSpoke = rawget(_G, "ClientSpoke"),
        print = _G.print,
    }
    local saved_loaded = {}
    local stubbed_modules = {
        "common.game_cfg",
        "common.zone_markers",
        "server.server_runtime",
        "server.host.player_data_host",
        "server.host.save_host",
        "client.game_ui",
    }
    for _, name in ipairs(TEST_MODULES) do
        saved_loaded[name] = package.loaded[name]
        package.loaded[name] = nil
    end
    for _, name in ipairs(stubbed_modules) do
        saved_loaded[name] = package.loaded[name]
    end

    local spawned = {}
    local function pump_tasks()
        local active = spawned
        spawned = {}
        for _, co in ipairs(active) do
            if coroutine.status(co) == "suspended" then
                local ok, err = coroutine.resume(co)
                if not ok then error(err) end
                if coroutine.status(co) == "suspended" then
                    spawned[#spawned + 1] = co
                end
            end
        end
    end

    local TaskService = {
        Spawn = function(_, fn)
            local co = coroutine.create(fn)
            local ok, err = coroutine.resume(co)
            if not ok then error(err) end
            if coroutine.status(co) == "suspended" then
                spawned[#spawned + 1] = co
            end
        end,
        Wait = function(_, _sec)
            if coroutine.running() ~= nil then
                local _, is_main = coroutine.running()
                if not is_main then
                    coroutine.yield()
                    return
                end
            end
            pump_tasks()
        end,
    }

    local player = {
        UserId = 10001,
        Character = {
            Position = { x = 0, y = 2, z = 0 },
            SetPosition = function(self, vec) self.Position = { x = vec.x, y = vec.y, z = vec.z } end,
        },
    }
    local bus = make_remote_bus(player)
    local players_service = {
        LocalPlayer = player,
        GetPlayers = function() return { player } end,
    }
    local run_service = {
        IsStudio = function() return is_studio end,
        IsClient = function() return false end,
        IsServer = function() return true end,
    }

    _G.game = {
        GetService = function(_, name)
            if name == "RunService" then return run_service end
            if name == "Task" then return TaskService end
            if name == "Players" then return players_service end
            return nil
        end,
    }
    _G.RemoteEvent = { New = bus.New }
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = tostring(select(i, ...))
        end
        logs[#logs + 1] = table.concat(parts, "\t")
    end

    local coin_signal = make_signal(opts.initial_coin or 10)
    local item_bar_signal = make_signal({ bait = { worm = opts.initial_worm or 3 } })
    local shop_signal = make_signal({ purchases = {}, upgrade_levels = {}, upgrade_level = 0 })

    local server_coin = opts.initial_coin or 10
    local server_bait = { worm = opts.initial_worm or 3 }
    local server_tree_coin = make_signal(server_coin)
    local save_meta = { seq = 1 }
    local save_state = {
        loadState = opts.load_state or "ready",
        currentSlot = opts.current_slot ~= nil and opts.current_slot or "qa_test_slot",
        autosavePaused = false,
        save_calls = 0,
    }

    local data_inst = {
        inited = true,
        save_meta = save_meta,
        data = {
            FishCoin = server_coin,
            Bait = server_bait,
            containers = { bar = {} },
        },
    }
    function data_inst:serialize()
        local bait_copy = {}
        for k, v in pairs(self.data.Bait) do bait_copy[k] = v end
        return {
            coin = self.data.FishCoin,
            bait = bait_copy,
            bar = {},
            meta = { seq = self.save_meta.seq },
        }
    end
    function data_inst:update_data(mutator)
        mutator(self.data)
    end
    function data_inst:apply_save(snap)
        self.data.FishCoin = snap.coin
        self.data.Bait = {}
        for k, v in pairs(snap.bait or {}) do self.data.Bait[k] = v end
        if type(snap.meta) == "table" then self.save_meta = snap.meta end
        return true
    end

    local function sync_tree_to_client()
        server_tree_coin:set(data_inst.data.FishCoin)
        coin_signal:set(data_inst.data.FishCoin)
        local bait_copy = {}
        for k, v in pairs(data_inst.data.Bait) do bait_copy[k] = v end
        item_bar_signal:set({ bait = bait_copy })
    end

    local data_host = {
        get_data_inst = function(_, p) return p == player and data_inst or nil end,
        sync_player_tree = function() sync_tree_to_client() end,
    }
    local save_host = {
        status = function()
            return {
                loadState = save_state.loadState,
                currentSlot = save_state.currentSlot,
                autosavePaused = save_state.autosavePaused,
            }
        end,
        set_autosave_paused = function(_, _uid, paused)
            save_state.autosavePaused = paused == true
        end,
        save = function()
            save_state.save_calls = save_state.save_calls + 1
            save_meta.seq = save_meta.seq + 1
            return true
        end,
    }
    local runtime = {
        hosts = { PlayerDataHost = data_host, SaveHost = save_host },
        get_player_tree = function(_, uid)
            if uid ~= player.UserId then return nil end
            return { states = { coin = server_tree_coin } }
        end,
    }

    local seq_counter = 0
    local client_spoke = {
        Store = {
            coin = coin_signal,
            item_bar = item_bar_signal,
            shop = shop_signal,
        },
        services = {
            next_seq = function()
                seq_counter = seq_counter + 1
                return seq_counter
            end,
            send_shop = function(req)
                assert.is_false(save_state.autosavePaused, "正式购买期间自动存档不得处于暂停状态")
                assert.are.equal("Buy", req.action)
                assert.are.equal(13, req.number)
                data_inst.data.FishCoin = data_inst.data.FishCoin - 1
                data_inst.data.Bait.worm = (data_inst.data.Bait.worm or 0) + 1
                save_meta.seq = save_meta.seq + 1
                local prev = shop_signal:now()
                local next_purchases = {}
                for k, v in pairs(prev.purchases or {}) do next_purchases[k] = v end
                next_purchases[req.number] = (next_purchases[req.number] or 0) + 1
                shop_signal:set({
                    purchases = next_purchases,
                    upgrade_levels = prev.upgrade_levels,
                    upgrade_level = prev.upgrade_level,
                })
                sync_tree_to_client()
            end,
        },
    }
    _G.ClientSpoke = client_spoke

    package.loaded["common.game_cfg"] = {
        Save = { QaSlot = opts.cfg_qa_slot ~= nil and opts.cfg_qa_slot or "qa_test_slot" },
        Shop = {
            Stands = {
                { AnchorName = "Z1_Shop", Level = 1 },
            },
        },
    }
    package.loaded["common.zone_markers"] = {
        anchor_position = function(name)
            if name == "Z1_Shop" then return { x = 12, y = 2, z = -8 } end
            return nil
        end,
    }
    package.loaded["server.server_runtime"] = {
        current = function() return runtime end,
    }
    package.loaded["server.host.player_data_host"] = data_host
    package.loaded["server.host.save_host"] = save_host
    package.loaded["client.game_ui"] = {
        get_ui_root = function() return { Name = "ScreenRoot" } end,
    }

    local function teardown()
        for _, name in ipairs(TEST_MODULES) do
            package.loaded[name] = saved_loaded[name]
        end
        for _, name in ipairs(stubbed_modules) do
            package.loaded[name] = saved_loaded[name]
        end
        _G.game = saved_globals.game
        _G.RemoteEvent = saved_globals.RemoteEvent
        _G.Vector3 = saved_globals.Vector3
        _G.ClientSpoke = saved_globals.ClientSpoke
        _G.print = saved_globals.print
    end

    return {
        player = player,
        data_inst = data_inst,
        save_state = save_state,
        coin_signal = coin_signal,
        logs = logs,
        pump_tasks = pump_tasks,
        teardown = teardown,
    }
end

describe("Studio 运行时测试框架与协议契约", function()
    it("非 Studio 环境下三端测试模块全部安全退化为空表且零副作用", function()
        local h = create_harness({ is_studio = false })
        local ok, err = pcall(function()
            for _, mod_name in ipairs(TEST_MODULES) do
                local mod = require(mod_name)
                assert.is_table(mod, mod_name .. " 应返回表")
                assert.is_nil(next(mod), mod_name .. " 非 Studio 下应为空表")
            end
            assert.are.equal(0, #h.logs)
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("官方共享底座 framework_test 在 Studio 下自测全绿且日志可解析", function()
        local h = create_harness({ is_studio = true })
        local ok, err = pcall(function()
            local FT = require("common.test.framework_test")
            local report = FT.RunForTest()
            assert.are.equal("PASS", report.status)
            assert.are.equal(0, report.casesFailed)
            assert.are.equal(0, report.assertionsFailed)

            local parsed = StudioTestLog.parse_logs(table.concat(h.logs, "\n"))
            local eval = StudioTestLog.evaluate_run(parsed, report.runId)
            assert.is_true(eval.ok, "官方底座日志应被判为 PASS: " .. tostring(eval.reason))
            assert.are.equal("UNIT", eval.kind)
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("服务端 INTEGRATION：QaSlot 为空或存档未就绪时拒绝执行", function()
        local h1 = create_harness({ current_slot = "", cfg_qa_slot = "" })
        local ok1, err1 = pcall(function()
            local ServerInt = require("server.test.integration_test")
            local report = ServerInt.RunForTest(h1.player, {}, "player_runtime")
            assert.are.equal("REJECTED", report.status)
            assert.are.equal("QA_SLOT_REQUIRED", report.reason)
        end)
        h1.teardown()
        assert.is_true(ok1, tostring(err1))

        local h2 = create_harness({ load_state = "loading" })
        local ok2, err2 = pcall(function()
            local ServerInt = require("server.test.integration_test")
            local report = ServerInt.RunForTest(h2.player, {}, "player_runtime")
            assert.are.equal("REJECTED", report.status)
            assert.are.equal("SAVE_STATE_NOT_READY", report.reason)
        end)
        h2.teardown()
        assert.is_true(ok2, tostring(err2))
    end)

    it("服务端 INTEGRATION：player_runtime 全通过并完整还原基线与自动存档状态", function()
        local h = create_harness({ initial_coin = 25, initial_worm = 4 })
        local ok, err = pcall(function()
            local ServerInt = require("server.test.integration_test")
            local suites = ServerInt.ListSuitesForTest()
            assert.are.equal(1, #suites)
            assert.are.equal("player_runtime", suites[1].id)

            local report = ServerInt.RunForTest(h.player, {}, "player_runtime")
            assert.are.equal("PASS", report.status)
            assert.are.equal("PASS", report.cleanup)
            assert.are.equal("PASS", report.restore)
            assert.are.equal(3, report.casesPassed)
            assert.are.equal(25, h.data_inst.data.FishCoin)
            assert.are.equal(4, h.data_inst.data.Bait.worm)
            assert.is_false(h.save_state.autosavePaused)
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("客户端 INTEGRATION：client_runtime 全通过且 Spoke 订阅清理无泄漏", function()
        local h = create_harness({ initial_coin = 18 })
        local ok, err = pcall(function()
            local ClientInt = require("client.test.integration_test")
            local suites = ClientInt.ListSuitesForTest()
            assert.are.equal(1, #suites)
            assert.are.equal("client_runtime", suites[1].id)

            local report = ClientInt.RunForTest({}, "client_runtime")
            assert.are.equal("PASS", report.status)
            assert.are.equal("PASS", report.cleanup)
            assert.are.equal("PASS", report.restore)
            assert.are.equal(3, report.casesPassed)
            assert.are.equal(0, h.coin_signal.subscriber_count())
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("跨端 E2E：纯 require 不装监听、重复 Start 复用、连续两轮 PASS 且子 RESULT 早于根 RESULT", function()
        local h = create_harness({ initial_coin = 10, initial_worm = 2 })
        local ok, err = pcall(function()
            local E2ETest = require("server.test.e2e_test")
            -- 真实 SE 中客户端与服务端运行在独立 Lua VM，各自持有独立的 Runner 互斥锁。
            package.loaded["common.test.runner"] = nil
            local E2EClient = require("client.test.e2e_client")

            local diag0 = E2EClient.GetDiagnosticsForTest()
            assert.is_false(diag0.started)
            assert.are.equal(0, diag0.listener_count)

            local s1 = E2EClient.StartForTest({ max_idle_ticks = 200 })
            local s2 = E2EClient.StartForTest({ max_idle_ticks = 200 })
            assert.is_true(s1.started)
            assert.is_false(s1.reused)
            assert.is_true(s2.reused)
            assert.are.equal(1, E2EClient.GetDiagnosticsForTest().listener_count)

            for round = 1, 2 do
                local rep = E2ETest.RunForTest(h.player, { poll_attempts = 40, poll_interval = 0.01 }, "shop_purchase")
                assert.are.equal("PASS", rep.status, "第 " .. round .. " 轮 E2E 应 PASS: " .. tostring(rep.reason))
                assert.are.equal("PASS", rep.cleanup)
                assert.are.equal("PASS", rep.restore)
                assert.are.equal(10, h.data_inst.data.FishCoin)
                assert.are.equal(2, h.data_inst.data.Bait.worm)
                assert.are.equal(0, h.player.Character.Position.x)

                local parsed = StudioTestLog.parse_logs(table.concat(h.logs, "\n"))
                local eval = StudioTestLog.evaluate_run(parsed, rep.runId)
                assert.is_true(eval.ok, "第 " .. round .. " 轮日志判定应 PASS: " .. tostring(eval.reason))
                assert.are.equal(1, #eval.children)
                assert.is_true(
                    eval.children[1].result_index < eval.record.result_index,
                    "客户端子 RESULT 应早于服务端根 RESULT"
                )
            end

            local diag_after = E2EClient.GetDiagnosticsForTest()
            assert.are.equal(1, diag_after.listener_count)
            assert.are.equal(0, diag_after.error_count)

            local stop_res = E2EClient.StopForTest()
            assert.is_true(stop_res.stopped)
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("跨端 E2E 异常边界：客户端未监听时 PROBE 超时判 BLOCKED 而非 FAIL", function()
        local h = create_harness({ initial_coin = 10, initial_worm = 2 })
        local ok, err = pcall(function()
            local E2ETest = require("server.test.e2e_test")
            local rep = E2ETest.RunForTest(h.player, { poll_attempts = 2, poll_interval = 0.01 }, "shop_purchase")
            assert.are.equal("BLOCKED", rep.status)
            assert.are.equal("CLIENT_PROBE_TIMEOUT", rep.reason)
            assert.are.equal("PASS", rep.restore)
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("跨端 E2E 异常边界：未知动作与动态代码载荷被拒绝，相同 request 幂等回放", function()
        local h = create_harness({ initial_coin = 10, initial_worm = 2 })
        local ok, err = pcall(function()
            local Framework = require("common.test.framework")
            local E2EClient = require("client.test.e2e_client")
            local events = Framework.GetEventsForTest()
            local reports = {}
            local conn = events.Report.OnServerEvent:Connect(function(_sender, payload)
                reports[#reports + 1] = payload
            end)

            E2EClient.StartForTest({ max_idle_ticks = 50 })
            events.Command:FireClient(h.player, {
                v = 1, op = "BEGIN_RUN", run = "srv_sec", epoch = 1, suite = "shop_purchase", request = "req_begin",
            })
            h.pump_tasks()

            events.Command:FireClient(h.player, {
                v = 1, op = "EXECUTE", run = "srv_sec", epoch = 1, suite = "shop_purchase",
                case = "c1", step = "s1", request = "req_unknown",
                data = { action = "shop.hack_coins", params = {} },
            })
            events.Command:FireClient(h.player, {
                v = 1, op = "EXECUTE", run = "srv_sec", epoch = 1, suite = "shop_purchase",
                case = "c1", step = "s2", request = "req_dyn",
                data = { action = "shop.snapshot", code = "return 1", params = {} },
            })
            events.Command:FireClient(h.player, {
                v = 1, op = "EXECUTE", run = "srv_sec", epoch = 1, suite = "shop_purchase",
                case = "c1", step = "s1", request = "req_unknown",
                data = { action = "shop.hack_coins", params = {} },
            })
            events.Command:FireClient(h.player, {
                v = 1, op = "FINISH", run = "srv_sec", epoch = 1, suite = "shop_purchase", request = "req_fin",
            })
            for _ = 1, 10 do h.pump_tasks() end
            conn:Disconnect()
            E2EClient.StopForTest()

            local by_req = {}
            local unknown_replies = 0
            for _, r in ipairs(reports) do
                if r.request == "req_unknown" then unknown_replies = unknown_replies + 1 end
                if r.request then by_req[r.request] = r end
            end
            assert.are.equal("ERROR", by_req["req_unknown"].op)
            assert.are.equal("UNKNOWN_ACTION", by_req["req_unknown"].data.code)
            assert.are.equal(2, unknown_replies)
            assert.are.equal("ERROR", by_req["req_dyn"].op)
            assert.are.equal("DYNAMIC_CODE_FORBIDDEN", by_req["req_dyn"].data.code)
            assert.are.equal("FINISHED", by_req["req_fin"].op)
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("跨端 E2E 异常边界：客户端正忙回复 BUSY，且错误发送者/旧 run 报告被服务端拒收", function()
        local h = create_harness({ initial_coin = 10, initial_worm = 2 })
        local ok, err = pcall(function()
            local ServerFramework = require("common.test.framework")
            local E2ETest = require("server.test.e2e_test")
            package.loaded["common.test.runner"] = nil
            local ClientRunner = require("common.test.runner")
            local E2EClient = require("client.test.e2e_client")

            -- 1) 构造客户端 Runner 已持锁状态（模拟本端正在执行其它测试），验证服务端收到 BUSY -> BLOCKED(CLIENT_BUSY)
            E2EClient.StartForTest({ max_idle_ticks = 50 })
            local events = ServerFramework.GetEventsForTest()
            local probe_reports = {}
            local spy_conn = events.Report.OnServerEvent:Connect(function(_s, payload)
                probe_reports[#probe_reports + 1] = payload
            end)
            ClientRunner.WithLockForTest(
                { kind = "INTEGRATION", realm = "CLIENT", selection = "busy_holder" },
                function()
                    events.Command:FireClient(h.player, {
                        v = 1, op = "PROBE", run = "srv_busy_1", epoch = 1, suite = "shop_purchase", request = "req_busy",
                    })
                    return true
                end
            )
            spy_conn:Disconnect()
            assert.are.equal("BUSY", probe_reports[1] and probe_reports[1].op)
            E2EClient.StopForTest()

            -- 2) 验证错误 sender / 旧 run 报告被服务端 E2E 编排器忽略，仍按 PROBE 超时判 BLOCKED
            local intruder = { UserId = 99999 }
            local spoof_conn = events.Command.OnClientEvent:Connect(function(payload)
                if payload.op == "PROBE" then
                    -- 错误发送者伪造合法 run/epoch 的 READY（必须被拒收）
                    events.Report:FireServerAs(intruder, { v = 1, op = "READY", run = payload.run, epoch = payload.epoch, request = payload.request })
                    -- 发送旧 run 报告与非法版本报告（应全部被忽略）
                    events.Report:FireServer({ v = 1, op = "READY", run = "stale_run", epoch = payload.epoch, request = payload.request })
                    events.Report:FireServer({ v = 99, op = "READY", run = payload.run, epoch = payload.epoch, request = payload.request })
                end
            end)
            local rep = E2ETest.RunForTest(h.player, { poll_attempts = 2, poll_interval = 0.01 }, "shop_purchase")
            spoof_conn:Disconnect()
            assert.are.equal("BLOCKED", rep.status)
            assert.are.equal("CLIENT_PROBE_TIMEOUT", rep.reason)
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("跨端 E2E 异常边界：客户端子清理失败触发 CHILD_EVIDENCE_LEFTOVER 锁死并阻断后续运行", function()
        local h = create_harness({ initial_coin = 10, initial_worm = 2 })
        local ok, err = pcall(function()
            local E2ETest = require("server.test.e2e_test")
            package.loaded["common.test.runner"] = nil
            local E2EClient = require("client.test.e2e_client")

            E2EClient.StartForTest({
                max_idle_ticks = 200,
                on_child_cleanup = function() return false end,
            })
            local rep1 = E2ETest.RunForTest(h.player, { poll_attempts = 40, poll_interval = 0.01 }, "shop_purchase")
            assert.are.equal("FAIL", rep1.status)
            assert.are.equal("FAIL", rep1.cleanup)

            local rep2 = E2ETest.RunForTest(h.player, { poll_attempts = 40, poll_interval = 0.01 }, "shop_purchase")
            assert.are.equal("BLOCKED", rep2.status)
            assert.are.equal("CHILD_EVIDENCE_LEFTOVER", rep2.reason)
            E2EClient.StopForTest()
        end)
        h.teardown()
        assert.is_true(ok, tostring(err))
    end)

    it("studio_test_log 解析器：支持解码、JSON 包装、拒绝非法 kind、识别 PASS/FAIL/BLOCKED/REJECTED/INCOMPLETE 与倒序子 RESULT", function()
        assert.is_nil(StudioTestLog.parse_line("[TEST][FOO] BEGIN v=1 run=r0 realm=SERVER"))

        local json_wrapped = '{"message":"[TEST][INTEGRATION] RESULT v=1 run=r1 parent=- realm=SERVER status=PASS cleanup=PASS restore=PASS reason=ok%20done"}\r\n'
        local ev = StudioTestLog.parse_line(json_wrapped, 1)
        assert.is_table(ev)
        assert.are.equal("INTEGRATION", ev.kind)
        assert.are.equal("RESULT", ev.event)
        assert.are.equal("ok done", ev.fields.reason)

        local status_logs = table.concat({
            "[TEST][INTEGRATION] RESULT v=1 run=rf parent=- realm=SERVER status=FAIL cleanup=PASS restore=PASS reason=ASSERT_FAILED",
            "[TEST][INTEGRATION] RESULT v=1 run=rb parent=- realm=SERVER status=BLOCKED cleanup=NOT_REQUIRED restore=NOT_REQUIRED reason=CLIENT_BUSY",
            "[TEST][INTEGRATION] RESULT v=1 run=rr parent=- realm=SERVER status=REJECTED cleanup=NOT_REQUIRED restore=NOT_REQUIRED reason=QA_SLOT_REQUIRED",
        }, "\n")
        local p_st = StudioTestLog.parse_logs(status_logs)
        assert.are.equal("FAIL", StudioTestLog.evaluate_run(p_st, "rf").verdict)
        assert.are.equal("BLOCKED", StudioTestLog.evaluate_run(p_st, "rb").verdict)
        assert.are.equal("REJECTED", StudioTestLog.evaluate_run(p_st, "rr").verdict)

        local incomplete_log = "[TEST][INTEGRATION] BEGIN v=1 run=r2 parent=- realm=SERVER selection=player_runtime\n"
        local p_inc = StudioTestLog.parse_logs(incomplete_log)
        local e_inc = StudioTestLog.evaluate_run(p_inc, "r2")
        assert.is_false(e_inc.ok)
        assert.are.equal("INCOMPLETE", e_inc.verdict)

        local bad_order_log = table.concat({
            "[TEST][E2E] BEGIN v=1 run=srv1 parent=- realm=SERVER",
            "[TEST][E2E] BEGIN v=1 run=cli1 parent=srv1 realm=CLIENT",
            "[TEST][E2E] RESULT v=1 run=srv1 parent=- realm=SERVER status=PASS cleanup=PASS restore=PASS cases_total=1 cases_passed=1",
            "[TEST][E2E] RESULT v=1 run=cli1 parent=srv1 realm=CLIENT status=PASS cleanup=PASS restore=PASS cases_total=1 cases_passed=1",
        }, "\n")
        local p_bad = StudioTestLog.parse_logs(bad_order_log)
        local e_bad = StudioTestLog.evaluate_run(p_bad, "srv1")
        assert.is_false(e_bad.ok)
        assert.are.equal("CLIENT_RESULT_NOT_BEFORE_SERVER", e_bad.reason)
    end)
end)
