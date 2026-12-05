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
    "server.test.integration.lose_client_sync_test",
    "server.test.integration_test",
    "server.test.e2e.shop_purchase_test",
    "server.test.e2e.reconnect_shop_seq_test",
    "server.test.e2e_test",
    "client.test.utility.client_adapter",
    "client.test.integration.client_runtime_test",
    "client.test.integration.connection_sync_test",
    "client.test.integration_test",
    "client.test.e2e.shop_purchase_test",
    "client.test.e2e.reconnect_shop_seq_test",
    "client.test.e2e_client",
}

local function make_signal(initial)
    local val, subs = initial, {}
    return {
        now = function() return val end,
        set = function(_, next_val)
            val = next_val
            for _, fn in pairs(subs) do fn(next_val) end
        end,
        subscribe = function(_, fn)
            local token, disposed = {}, false
            subs[token] = fn
            return {
                dispose = function() disposed = true; subs[token] = nil end,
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
        local server_handlers, client_handlers = {}, {}
        local function add_handler(list, fn)
            local entry = { fn = fn, active = true }
            list[#list + 1] = entry
            return { Disconnect = function() entry.active = false end }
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
            FireClient = function(_, _target, payload) dispatch(client_handlers, payload) end,
            FireServer = function(_, payload) dispatch(server_handlers, local_player, payload) end,
            FireServerAs = function(_, sender, payload) dispatch(server_handlers, sender, payload) end,
        }
        channels[name] = ch
        return ch
    end
    return { New = function(name) return get_channel(name) end, channels = channels }
end

local function create_harness(opts)
    opts = opts or {}
    local is_studio = opts.is_studio ~= false
    local logs = {}
    local saved_globals = {
        game = rawget(_G, "game"), RemoteEvent = rawget(_G, "RemoteEvent"),
        Vector3 = rawget(_G, "Vector3"), ClientSpoke = rawget(_G, "ClientSpoke"), print = _G.print,
    }
    local saved_loaded = {}
    local stubbed_modules = {
        "common.rules.game_cfg", "common.rules.zone_markers", "server.runtime.server_runtime",
        "server.host.player_data_host", "server.host.save_host", "client.host.game_ui",
        "client.store.client_store", "client.store.client_store.sanitize",
        "client.store.client_store.inbound", "client.store.client_store.binding",
    }
    for _, name in ipairs(TEST_MODULES) do
        saved_loaded[name] = package.loaded[name]; package.loaded[name] = nil
    end
    for _, name in ipairs(stubbed_modules) do
        saved_loaded[name] = package.loaded[name]
        if name:match("^client%.store%.") then package.loaded[name] = nil end
    end

    local spawned = {}
    local function resume_task(co)
        local ok, err = coroutine.resume(co)
        if not ok then error(err) end
        if coroutine.status(co) == "suspended" then spawned[#spawned + 1] = co end
    end
    local function pump_tasks()
        local active = spawned; spawned = {}
        for _, co in ipairs(active) do
            if coroutine.status(co) == "suspended" then resume_task(co) end
        end
    end
    local TaskService = {
        Spawn = function(_, fn) resume_task(coroutine.create(fn)) end,
        Wait = function(_, _sec)
            local co, is_main = coroutine.running()
            if co ~= nil and not is_main then coroutine.yield(); return end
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
    local players_service = { LocalPlayer = player, GetPlayers = function() return { player } end }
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
        for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
        logs[#logs + 1] = table.concat(parts, "\t")
    end

    local function shallow_copy(src, num_keys)
        local out = {}
        for k, v in pairs(src or {}) do out[num_keys and (tonumber(k) or k) or k] = v end
        return out
    end

    local coin_signal = make_signal(opts.initial_coin or 10)
    local item_bar_signal = make_signal({ bait = { worm = opts.initial_worm or 2 } })
    local shop_signal = make_signal({ purchases = {}, upgrade_levels = {}, upgrade_level = 0 })
    local connected_signal = make_signal(true)

    local server_coin = opts.initial_coin or 10
    local server_bait = { worm = opts.initial_worm or 2 }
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
        data = { FishCoin = server_coin, Bait = server_bait, shopPurchases = {}, containers = { bar = {} } },
    }
    function data_inst:purchase_count(goods_number)
        return tonumber(self.data.shopPurchases and self.data.shopPurchases[tostring(goods_number)]) or 0
    end
    function data_inst:serialize()
        return {
            coin = self.data.FishCoin,
            bait = shallow_copy(self.data.Bait),
            shopPurchases = shallow_copy(self.data.shopPurchases),
            bar = {},
            meta = { seq = self.save_meta.seq },
        }
    end
    function data_inst:update_data(mutator) mutator(self.data) end
    function data_inst:apply_save(snap)
        self.data.FishCoin = snap.coin
        self.data.Bait = shallow_copy(snap.bait)
        self.data.shopPurchases = shallow_copy(snap.shopPurchases)
        if type(snap.meta) == "table" then self.save_meta = snap.meta end
        return true
    end

    local function sync_tree_to_client()
        server_tree_coin:set(data_inst.data.FishCoin)
        coin_signal:set(data_inst.data.FishCoin)
        item_bar_signal:set({ bait = shallow_copy(data_inst.data.Bait) })
        local prev_shop = shop_signal:now()
        shop_signal:set({
            purchases = shallow_copy(data_inst.data.shopPurchases, true),
            upgrade_levels = prev_shop.upgrade_levels,
            upgrade_level = prev_shop.upgrade_level,
        })
    end

    local data_host = {
        get_data_inst = function(_, p) return p == player and data_inst or nil end,
        send_item_bar = function() sync_tree_to_client() end,
    }
    local save_host
    save_host = {
        flying = {}, pending = {}, waiters = {},
        status = function()
            return { loadState = save_state.loadState, currentSlot = save_state.currentSlot, autosavePaused = save_state.autosavePaused }
        end,
        set_autosave_paused = function(_, _uid, paused) save_state.autosavePaused = paused == true end,
        after_idle = function(self, uid, fn)
            if not self.flying[uid] and not self.pending[uid] then fn() return end
            self.waiters[uid] = self.waiters[uid] or {}
            self.waiters[uid][#self.waiters[uid] + 1] = fn
        end,
        save = function(self, uid)
            save_state.save_calls = save_state.save_calls + 1; save_meta.seq = save_meta.seq + 1
            if uid then
                self.flying[uid] = true
                TaskService:Spawn(function()
                    TaskService:Wait(0.01)
                    self.flying[uid] = nil
                    local w = self.waiters[uid]; self.waiters[uid] = nil
                    for _, fn in ipairs(w or {}) do fn() end
                end)
            end
            return true
        end,
    }
    local runtime = {
        hosts = { PlayerDataHost = data_host, SaveHost = save_host },
        get_player_tree = function(_, uid)
            return uid == player.UserId and {
                states = { coin = server_tree_coin },
                apply_save_snapshot = function() sync_tree_to_client() end,
            } or nil
        end,
        on_player_lose_client = function(_, p)
            if p ~= player then return false end
            connected_signal:set(false)
            return true
        end,
        on_player_relay = function(_, p)
            if p ~= player then return false end
            connected_signal:set(true)
            sync_tree_to_client()
            return true
        end,
    }

    local seq_counter = 0
    local client_spoke = {
        Store = { coin = coin_signal, item_bar = item_bar_signal, shop = shop_signal, connected = connected_signal },
        services = {
            next_seq = function() seq_counter = seq_counter + 1; return seq_counter end,
            send_shop = function(req)
                assert.is_false(save_state.autosavePaused, "正式购买期间自动存档不得处于暂停状态")
                assert.are.equal("Buy", req.action)
                assert.are.equal(13, req.number)
                data_inst.data.FishCoin = data_inst.data.FishCoin - 1
                data_inst.data.Bait.worm = (data_inst.data.Bait.worm or 0) + 1
                local key = tostring(req.number)
                data_inst.data.shopPurchases[key] = (data_inst.data.shopPurchases[key] or 0) + 1
                save_meta.seq = save_meta.seq + 1
                sync_tree_to_client()
            end,
        },
    }
    _G.ClientSpoke = client_spoke

    package.loaded["common.rules.game_cfg"] = {
        Save = { QaSlot = opts.cfg_qa_slot ~= nil and opts.cfg_qa_slot or "qa_test_slot" },
        Vitals = { MaxHealth = 100, MaxHunger = 100 },
        Ability = { BodyScale = { CameraDistance = 12 } },
        Zones = {},
        Shop = { Stands = { { AnchorName = "Z1_Shop", Level = 1 } } },
    }
    package.loaded["common.rules.zone_markers"] = {
        anchor_position = function(name) return name == "Z1_Shop" and { x = 12, y = 2, z = -8 } or nil end,
    }
    package.loaded["server.runtime.server_runtime"] = { current = function() return runtime end }
    package.loaded["server.host.player_data_host"] = data_host
    package.loaded["server.host.save_host"] = save_host
    package.loaded["client.host.game_ui"] = { get_ui_root = function() return { Name = "ScreenRoot" } end }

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

local function with_harness(fn, opts)
    local h = create_harness(opts)
    local ok, err = pcall(fn, h)
    h.teardown()
    assert.is_true(ok, tostring(err))
end

local function load_e2e_pair()
    local E2ETest = require("server.test.e2e_test")
    package.loaded["common.test.runner"] = nil
    return E2ETest, require("client.test.e2e_client")
end

local function assert_e2e_pass(h, rep, expected_sel, expected_child_cases)
    assert.are.equal("PASS", rep.status, "E2E 应 PASS: " .. tostring(rep.reason))
    assert.are.equal(expected_sel, rep.selection)
    assert.are.equal("PASS", rep.cleanup)
    assert.are.equal("PASS", rep.restore)
    assert.are.equal(10, h.data_inst.data.FishCoin)
    assert.are.equal(2, h.data_inst.data.Bait.worm)
    assert.are.equal(0, h.player.Character.Position.x)
    local parsed = StudioTestLog.parse_logs(table.concat(h.logs, "\n"))
    local eval = StudioTestLog.evaluate_run(parsed, rep.runId)
    assert.is_true(eval.ok, "日志判定应 PASS: " .. tostring(eval.reason))
    assert.are.equal(1, #eval.children)
    local child = eval.children[1]
    assert.is_true(child.result_index < eval.record.result_index, "客户端子 RESULT 应早于服务端根 RESULT")
    if expected_child_cases then
        assert.are.equal(expected_child_cases, child.cases_passed)
    end
    return child
end

local function drive_client_cmds(h, cmds, max_idle)
    local Framework = require("common.test.framework")
    local E2EClient = require("client.test.e2e_client")
    local events = Framework.GetEventsForTest()
    local reports, by_req = {}, {}
    local conn = events.Report.OnServerEvent:Connect(function(_sender, payload)
        reports[#reports + 1] = payload
    end)
    E2EClient.StartForTest({ max_idle_ticks = max_idle or 100 })
    for _, cmd in ipairs(cmds) do
        events.Command:FireClient(h.player, cmd)
        if cmd.op == "BEGIN_RUN" then h.pump_tasks() end
    end
    for _ = 1, 10 do h.pump_tasks() end
    conn:Disconnect()
    E2EClient.StopForTest()
    for _, r in ipairs(reports) do
        if r.request then by_req[r.request] = r end
    end
    return reports, by_req
end

describe("Studio 运行时测试框架与协议契约", function()
    it("runtime_ports_stop", function()
        local g, f = rawget(_G, "game"), package.loaded["common.test.framework"]
        _G.game = { GetService = function() return { IsStudio = function() return true end } end }
        package.loaded["common.test.framework"] = nil
        local ok, r = pcall(function() return dofile("server/test/integration/runtime_ports_stop_test.lua").RunOfflineForTest() end)
        _G.game, package.loaded["common.test.framework"] = g, f
        assert.is_true(ok and r.status == "PASS" and r.casesPassed == 3, tostring(r))
    end)

    it("非 Studio 环境下三端测试模块全部安全退化为空表且零副作用", function()
        with_harness(function(h)
            for _, mod_name in ipairs(TEST_MODULES) do
                local mod = require(mod_name)
                assert.is_table(mod, mod_name .. " 应返回表")
                assert.is_nil(next(mod), mod_name .. " 非 Studio 下应为空表")
            end
            assert.are.equal(0, #h.logs)
        end, { is_studio = false })
    end)

    it("官方共享底座 framework_test 在 Studio 下自测全绿且日志可解析", function()
        with_harness(function(h)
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
    end)

    it("服务端 INTEGRATION：QaSlot 为空或存档未就绪时拒绝执行", function()
        local function expect_rej(opts, reason)
            with_harness(function(h)
                local r = require("server.test.integration_test").RunForTest(h.player, {}, "player_runtime")
                assert.are.equal("REJECTED", r.status); assert.are.equal(reason, r.reason)
            end, opts)
        end
        expect_rej({ current_slot = "", cfg_qa_slot = "" }, "QA_SLOT_REQUIRED")
        expect_rej({ load_state = "loading" }, "SAVE_STATE_NOT_READY")
    end)

    it("服务端 INTEGRATION：player_runtime 全通过并完整还原基线与自动存档状态", function()
        with_harness(function(h)
            local ServerInt = require("server.test.integration_test")
            local suites = ServerInt.ListSuitesForTest()
            assert.are.equal(3, #suites)
            assert.are.equal("player_runtime", suites[1].id)
            local report = ServerInt.RunForTest(h.player, {}, "player_runtime")
            assert.are.equal("PASS", report.status)
            assert.are.equal("PASS", report.cleanup)
            assert.are.equal("PASS", report.restore)
            assert.are.equal(3, report.casesPassed)
            assert.are.equal(25, h.data_inst.data.FishCoin)
            assert.are.equal(4, h.data_inst.data.Bait.worm)
            assert.is_false(h.save_state.autosavePaused)
        end, { initial_coin = 25, initial_worm = 4 })
    end)

    it("客户端 INTEGRATION：client_runtime 全通过且 Spoke 订阅清理无泄漏", function()
        with_harness(function(h)
            local ClientInt = require("client.test.integration_test")
            local suites = ClientInt.ListSuitesForTest()
            assert.are.equal(2, #suites)
            assert.are.equal("client_runtime", suites[1].id)
            local report = ClientInt.RunForTest({}, "client_runtime")
            assert.are.equal("PASS", report.status)
            assert.are.equal("PASS", report.cleanup)
            assert.are.equal("PASS", report.restore)
            assert.are.equal(3, report.casesPassed)
            assert.are.equal(0, h.coin_signal.subscriber_count())
        end, { initial_coin = 18 })
    end)

    it("跨端 E2E：纯 require 不装监听、重复 Start 复用、连续两轮 PASS 且子 RESULT 早于根 RESULT", function()
        with_harness(function(h)
            local E2ETest, E2EClient = load_e2e_pair()
            local diag0 = E2EClient.GetDiagnosticsForTest()
            assert.is_false(diag0.started)
            assert.are.equal(0, diag0.listener_count)

            local s1 = E2EClient.StartForTest({ max_idle_ticks = 200 })
            local s2 = E2EClient.StartForTest({ max_idle_ticks = 200 })
            assert.is_true(s1.started)
            assert.is_false(s1.reused)
            assert.is_true(s2.reused)
            assert.are.equal(1, E2EClient.GetDiagnosticsForTest().listener_count)

            for _ = 1, 2 do
                local rep = E2ETest.RunForTest(h.player, { poll_attempts = 40, poll_interval = 0.01 }, "shop_purchase")
                assert_e2e_pass(h, rep, "shop_purchase")
            end

            local diag_after = E2EClient.GetDiagnosticsForTest()
            assert.are.equal(1, diag_after.listener_count)
            assert.are.equal(0, diag_after.error_count)
            assert.is_true(E2EClient.StopForTest().stopped)
        end)
    end)

    it("跨端 E2E 全量连跑（selection=ALL）：shop_purchase 与 reconnect_shop_seq 均 PASS 且双端 cleanup/restore=PASS", function()
        with_harness(function(h)
            local E2ETest, E2EClient = load_e2e_pair()
            E2EClient.StartForTest({ max_idle_ticks = 400 })
            local rep = E2ETest.RunForTest(h.player, { poll_attempts = 60, poll_interval = 0.01 }, nil)
            assert.are.equal(2, rep.casesTotal)
            assert.are.equal(2, rep.casesPassed)
            assert.are.equal(0, h.data_inst:purchase_count(13))
            local child = assert_e2e_pass(h, rep, "ALL", 7)
            assert.are.equal("ALL", child.selection)
            assert.are.equal("PASS", child.cleanup)
            assert.are.equal("PASS", child.restore)
            assert.are.equal(0, E2EClient.GetDiagnosticsForTest().error_count)
            assert.is_true(E2EClient.StopForTest().stopped)
        end)
    end)

    it("跨端 E2E 客户端按 cmd.suite 按需加载切换动作表，未知套件返回 UNKNOWN_SUITE 且不影响清理", function()
        with_harness(function(h)
            local _, by_req = drive_client_cmds(h, {
                { v = 1, op = "BEGIN_RUN", run = "srv_sw", epoch = 1, suite = "shop_purchase", request = "req_b" },
                { v = 1, op = "EXECUTE", run = "srv_sw", epoch = 1, suite = "shop_purchase", case = "c1", step = "s1", request = "req_s1", data = { action = "shop.snapshot", params = {} } },
                { v = 1, op = "EXECUTE", run = "srv_sw", epoch = 1, suite = "reconnect_shop_seq", case = "c2", step = "s1", request = "req_s2", data = { action = "reconnect.verify_shop_and_seq", params = { goods_number = 13, expected_purchases = 0 } } },
                { v = 1, op = "EXECUTE", run = "srv_sw", epoch = 1, suite = "no_such_suite", case = "c3", step = "s1", request = "req_bad", data = { action = "foo.bar", params = {} } },
                { v = 1, op = "FINISH", run = "srv_sw", epoch = 1, suite = "shop_purchase", request = "req_f" },
            })
            assert.are.equal("STEP_DONE", by_req.req_s1.op)
            assert.are.equal("shop_purchase", by_req.req_s1.suite)
            assert.are.equal("STEP_DONE", by_req.req_s2.op)
            assert.are.equal("reconnect_shop_seq", by_req.req_s2.suite)
            assert.are.equal("ERROR", by_req.req_bad.op)
            assert.are.equal("UNKNOWN_SUITE", by_req.req_bad.data.code)
            assert.are.equal("FINISHED", by_req.req_f.op)
            assert.are.equal("PASS", by_req.req_f.data.status)
            assert.are.equal("PASS", by_req.req_f.data.cleanup)
            assert.are.equal("PASS", by_req.req_f.data.restore)
        end)
    end)

    it("跨端 E2E 异常边界：客户端未监听时 PROBE 超时判 BLOCKED 而非 FAIL", function()
        with_harness(function(h)
            local rep = require("server.test.e2e_test").RunForTest(h.player, { poll_attempts = 2, poll_interval = 0.01 }, "shop_purchase")
            assert.are.equal("BLOCKED", rep.status)
            assert.are.equal("CLIENT_PROBE_TIMEOUT", rep.reason)
            assert.are.equal("PASS", rep.restore)
        end)
    end)

    it("跨端 E2E 异常边界：未知动作与动态代码载荷被拒绝，相同 request 幂等回放", function()
        with_harness(function(h)
            local reports, by_req = drive_client_cmds(h, {
                { v = 1, op = "BEGIN_RUN", run = "srv_sec", epoch = 1, suite = "shop_purchase", request = "req_begin" },
                { v = 1, op = "EXECUTE", run = "srv_sec", epoch = 1, suite = "shop_purchase", case = "c1", step = "s1", request = "req_unknown", data = { action = "shop.hack_coins", params = {} } },
                { v = 1, op = "EXECUTE", run = "srv_sec", epoch = 1, suite = "shop_purchase", case = "c1", step = "s2", request = "req_dyn", data = { action = "shop.snapshot", code = "return 1", params = {} } },
                { v = 1, op = "EXECUTE", run = "srv_sec", epoch = 1, suite = "shop_purchase", case = "c1", step = "s1", request = "req_unknown", data = { action = "shop.hack_coins", params = {} } },
                { v = 1, op = "FINISH", run = "srv_sec", epoch = 1, suite = "shop_purchase", request = "req_fin" },
            }, 50)
            local unknown_replies = 0
            for _, r in ipairs(reports) do
                if r.request == "req_unknown" then unknown_replies = unknown_replies + 1 end
            end
            assert.are.equal("ERROR", by_req.req_unknown.op)
            assert.are.equal("UNKNOWN_ACTION", by_req.req_unknown.data.code)
            assert.are.equal(2, unknown_replies)
            assert.are.equal("ERROR", by_req.req_dyn.op)
            assert.are.equal("DYNAMIC_CODE_FORBIDDEN", by_req.req_dyn.data.code)
            assert.are.equal("FINISHED", by_req.req_fin.op)
        end)
    end)

    it("跨端 E2E 异常边界：客户端正忙回复 BUSY，且错误发送者/旧 run 报告被服务端拒收", function()
        with_harness(function(h)
            local ServerFramework = require("common.test.framework")
            local E2ETest, E2EClient = load_e2e_pair()
            local ClientRunner = require("common.test.runner")

            E2EClient.StartForTest({ max_idle_ticks = 50 })
            local events = ServerFramework.GetEventsForTest()
            local probe_reports = {}
            local spy_conn = events.Report.OnServerEvent:Connect(function(_s, payload)
                probe_reports[#probe_reports + 1] = payload
            end)
            ClientRunner.WithLockForTest({ kind = "INTEGRATION", realm = "CLIENT", selection = "busy_holder" }, function()
                events.Command:FireClient(h.player, { v = 1, op = "PROBE", run = "srv_busy_1", epoch = 1, suite = "shop_purchase", request = "req_busy" })
                return true
            end)
            spy_conn:Disconnect()
            assert.are.equal("BUSY", probe_reports[1] and probe_reports[1].op)
            E2EClient.StopForTest()

            local intruder = { UserId = 99999 }
            local spoof_conn = events.Command.OnClientEvent:Connect(function(payload)
                if payload.op == "PROBE" then
                    events.Report:FireServerAs(intruder, { v = 1, op = "READY", run = payload.run, epoch = payload.epoch, request = payload.request })
                    events.Report:FireServer({ v = 1, op = "READY", run = "stale_run", epoch = payload.epoch, request = payload.request })
                    events.Report:FireServer({ v = 99, op = "READY", run = payload.run, epoch = payload.epoch, request = payload.request })
                end
            end)
            local rep = E2ETest.RunForTest(h.player, { poll_attempts = 2, poll_interval = 0.01 }, "shop_purchase")
            spoof_conn:Disconnect()
            assert.are.equal("BLOCKED", rep.status)
            assert.are.equal("CLIENT_PROBE_TIMEOUT", rep.reason)
        end)
    end)

    it("跨端 E2E 异常边界：客户端子清理失败触发 CHILD_EVIDENCE_LEFTOVER 锁死并阻断后续运行", function()
        with_harness(function(h)
            local E2ETest, E2EClient = load_e2e_pair()
            E2EClient.StartForTest({ max_idle_ticks = 200, on_child_cleanup = function() return false end })
            local rep1 = E2ETest.RunForTest(h.player, { poll_attempts = 40, poll_interval = 0.01 }, "shop_purchase")
            assert.are.equal("FAIL", rep1.status)
            assert.are.equal("FAIL", rep1.cleanup)
            local rep2 = E2ETest.RunForTest(h.player, { poll_attempts = 40, poll_interval = 0.01 }, "shop_purchase")
            assert.are.equal("BLOCKED", rep2.status)
            assert.are.equal("CHILD_EVIDENCE_LEFTOVER", rep2.reason)
            E2EClient.StopForTest()
        end)
    end)

    it("studio_test_log 解析器：支持解码、JSON 包装、拒绝非法 kind、识别 PASS/FAIL/BLOCKED/REJECTED/INCOMPLETE 与倒序子 RESULT", function()
        assert.is_nil(StudioTestLog.parse_line("[TEST][FOO] BEGIN v=1 run=r0 realm=SERVER"))

        local function res(run, st, cl, rsn)
            return "[TEST][INTEGRATION] RESULT v=1 run=" .. run .. " parent=- realm=SERVER status=" .. st .. " cleanup=" .. cl .. " restore=" .. cl .. " reason=" .. rsn
        end
        local ev = StudioTestLog.parse_line('{"message":"' .. res("r1", "PASS", "PASS", "ok%20done") .. '"}\r\n', 1)
        assert.is_table(ev)
        assert.are.equal("INTEGRATION", ev.kind)
        assert.are.equal("RESULT", ev.event)
        assert.are.equal("ok done", ev.fields.reason)

        local p_st = StudioTestLog.parse_logs(table.concat({
            res("rf", "FAIL", "PASS", "ASSERT_FAILED"),
            res("rb", "BLOCKED", "NOT_REQUIRED", "CLIENT_BUSY"),
            res("rr", "REJECTED", "NOT_REQUIRED", "QA_SLOT_REQUIRED"),
        }, "\n"))
        assert.are.equal("FAIL", StudioTestLog.evaluate_run(p_st, "rf").verdict)
        assert.are.equal("BLOCKED", StudioTestLog.evaluate_run(p_st, "rb").verdict)
        assert.are.equal("REJECTED", StudioTestLog.evaluate_run(p_st, "rr").verdict)
        local e_inc = StudioTestLog.evaluate_run(StudioTestLog.parse_logs("[TEST][INTEGRATION] BEGIN v=1 run=r2 parent=- realm=SERVER selection=player_runtime\n"), "r2")
        assert.is_false(e_inc.ok)
        assert.are.equal("INCOMPLETE", e_inc.verdict)
        local ep = "[TEST][E2E] "
        local pass_tail = " status=PASS cleanup=PASS restore=PASS cases_total=1 cases_passed=1"
        local p_bad = StudioTestLog.parse_logs(table.concat({
            ep .. "BEGIN v=1 run=srv1 parent=- realm=SERVER",
            ep .. "BEGIN v=1 run=cli1 parent=srv1 realm=CLIENT",
            ep .. "RESULT v=1 run=srv1 parent=- realm=SERVER" .. pass_tail,
            ep .. "RESULT v=1 run=cli1 parent=srv1 realm=CLIENT" .. pass_tail,
        }, "\n"))
        local e_bad = StudioTestLog.evaluate_run(p_bad, "srv1")
        assert.is_false(e_bad.ok)
        assert.are.equal("CLIENT_RESULT_NOT_BEFORE_SERVER", e_bad.reason)
    end)
end)
