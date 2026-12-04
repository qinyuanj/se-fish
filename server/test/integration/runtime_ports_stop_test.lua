-- M5-D 服务端端口收敛、双轮启停零残留与 L4 WorldQuery 失败分支集成套件。
local RunService = game:GetService("RunService") ---@type any
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return {}
end

local Framework = require("common.test.framework")
local Fixtures = require("common.test.fixtures")
local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")
local WorldQuery = require("server.host.world_query")
local SpokeClock = require("common.rules.spoke_clock")
local WorldSignalRouter = require("server.host.world_signal_router")
local PortsFixture = require("server.test.utility.runtime_ports_fixture")

local RuntimePortsStopTest = {}
local SUITE_ID = "runtime_ports_stop"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

---@return integer
function RuntimePortsStopTest.CaseCountForTest()
    ensure_studio()
    return 3
end

---@param ctx table
---@param _runtime_ctx table?
function RuntimePortsStopTest.RunForTest(ctx, _runtime_ctx)
    ensure_studio()

    Framework.CaseForTest(ctx, SUITE_ID, "double_runtime_start_shutdown_zero_residue", "连续两次 ServerRuntime.new -> start -> shutdown 零残留与信号重订阅", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local live_active = type(_runtime_ctx) == "table" and _runtime_ctx.session ~= nil
        local archive_store, purchase_conns, restore_globals = PortsFixture.setup_offline_env(live_active)
        local hosts, restore_singletons = PortsFixture.prepare_hosts(live_active, archive_store)

        fx:TrackForTest("restore_runtime_singletons", function()
            restore_singletons()
            restore_globals()
            return true
        end)

        local ServerRuntime = hosts.ServerRuntime ---@type any
        local platform = hosts.platform ---@type any
        local player_data = hosts.player_data ---@type any
        local save_host = hosts.save_host ---@type any
        local fish_ability = hosts.fish_ability ---@type any
        local ability_api = hosts.ability_api ---@type any
        local fish_ai = hosts.fish_ai ---@type any
        local fish_carrier = hosts.fish_carrier ---@type any

        local zone_snapshot = ZoneMarkers.resolve_baked(GameCfg)
        local test_player = {
            UserId = 900901,
            attrs = {},
            SetAttribute = function(self, k, v) self.attrs[k] = v end,
            GetAttribute = function(self, k) return self.attrs[k] end,
            Character = {
                Position = { x = 0, y = 2, z = 0 },
                SetPosition = function(self, vec) self.Position = { x = vec.x, y = vec.y, z = vec.z } end,
            },
        }
        local now = 100
        for round = 1, 2 do
            if live_active then
                save_host.store_checked = true
                save_host.Store = archive_store
            end
            local remote = PortsFixture.make_remote_stub()
            local rt = ServerRuntime.new({
                initial_now = now,
                ports = {
                    net = { remote = remote },
                    storage = { save = save_host, player_data = player_data, platform = platform },
                    world_query = { zone_snapshot = zone_snapshot, players_service = function() return {} end },
                    combat = {
                        ability_api = ability_api,
                        fish_ability = fish_ability,
                        fish_ai = fish_ai,
                        fish_carrier = fish_carrier,
                    },
                },
            })
            ServerRuntime.set_current(rt)
            rt:start()
            rt:mark_started()
            rt:on_player_added(test_player)
            if live_active then
                local ready_data = player_data:get_raw_data(test_player)
                if ready_data and type(ready_data.complete_load) == "function" then
                    ready_data:complete_load(nil)
                end
                rt:on_save_ready(test_player, ready_data)
            end
            local tree_running = rt:get_player_tree(test_player.UserId)
            fx:AssertForTest("round_running_tree_present_" .. round, "运行期生成无故障 PlayerTree", tree_running ~= nil and not tree_running:is_faulted())
            fx:AssertForTest("round_running_fish_unit_" .. round, "运行期挂载 FishAi.FishUnit", fish_ai.FishUnit == rt.fish_host)
            for _, ch in ipairs({
                "ItemBarAction", "RequestItemBar", "SurvivalAction", "RequestLoot", "PlatformAction",
                "PlatformTestAction", "RequestQuest", "CompendiumRequest", "RequestStory", "StoryRead", "GMAction", "RecordsRequest",
            }) do
                local ev = remote.events[ch] ---@type any
                fx:AssertForTest("round_re_conn_" .. round .. "_" .. ch, "RE:" .. ch, ev ~= nil and #ev.conns >= 1 and ev.conns[1].connected == true)
            end
            if not live_active then
                fx:AssertForTest("round_purchase_conn_active_" .. round, "GoodsPurchaseCompleted 已连接", purchase_conns[round] and purchase_conns[round].connected == true)
            end
            now = now + 10
            rt:shutdown()

            for ch, ev in pairs(remote.events) do
                for idx, conn in ipairs((ev --[[@as any]]).conns) do
                    fx:AssertForTest("round_re_disc_" .. round .. "_" .. ch .. "_" .. idx, "断开:" .. ch, conn.connected == false)
                end
            end
            fx:AssertForTest("round_shutdown_tree_nil_" .. round, "shutdown 后释放 PlayerTree", rt:get_player_tree(test_player.UserId) == nil)
            fx:AssertForTest("round_shutdown_current_nil_" .. round, "shutdown 后 ServerRuntime.current() 归零", ServerRuntime.current() == nil)
            fx:AssertForTest("round_shutdown_fish_unit_nil_" .. round, "shutdown 后 FishAi.FishUnit 清空", fish_ai.FishUnit == nil)
            fx:AssertForTest("round_shutdown_carrier_listener_nil_" .. round, "shutdown 后 damage_listener 清空", fish_carrier.damage_listener == nil)
            fx:AssertForTest("round_shutdown_platform_clean_" .. round, "PlatformHost:stop 清理宿主持有字段", platform.shop_action == nil and platform.Save == nil and platform.player_data == nil and platform.remote == nil and platform.router == nil)
            fx:AssertForTest("round_shutdown_pd_clean_" .. round, "PlayerDataHost:stop 清理宿主持有字段", player_data.Save == nil and player_data.remote == nil and player_data.push_item_bar == nil and player_data.zone_snapshot == nil)
            fx:AssertForTest("round_shutdown_save_clean_" .. round, "SaveHost:stop 清理宿主持有字段", save_host.on_ready == nil and save_host.get_players == nil and save_host.Store == nil and save_host.player_data == nil)
            fx:AssertForTest("round_shutdown_fish_ability_clean_" .. round, "FishAbility:stop 清理宿主持有字段", fish_ability.Modifier == nil and fish_ability.ai == nil and fish_ability.behavior_services == nil)
            fx:AssertForTest("round_pd_datamap_empty_" .. round, "PlayerDataHost:stop 清空 DataMap", player_data:get_raw_data(test_player) == nil)
            if not live_active then
                fx:AssertForTest("round_purchase_conn_disconnected_" .. round, "shutdown 后断开 GoodsPurchaseCompleted 连接", purchase_conns[round] and purchase_conns[round].connected == false)
            end
        end
        if not live_active then
            fx:AssertForTest("round2_rebuilt_purchase_conn", "第 2 轮重建独立 GoodsPurchaseCompleted 连接", #purchase_conns == 2 and purchase_conns[1] ~= purchase_conns[2])
        end

        local r_clock = SpokeClock.new(50) ---@type any
        local r_stub = PortsFixture.make_remote_stub()
        r_stub.check_recd = nil
        local leaving_uid = nil
        local router = WorldSignalRouter.new({
            clock = r_clock, remote = r_stub,
            is_leaving = function(uid) return leaving_uid == uid end,
        })
        local handled = {}
        local conn = router:bind_re("ProbeAction", { cooldown = 1.0, require_table = true }, function(_actor, payload)
            handled[#handled + 1] = payload
        end)
        local ev = r_stub.events.ProbeAction ---@type any
        ev.OnServerEvent:Fire(nil, { ok = 1 })
        ev.OnServerEvent:Fire(123, { ok = 1 })
        ev.OnServerEvent:Fire(test_player, "bad")
        fx:AssertForTest("router_guard_invalid", "拦截非法/非table", #handled == 0)
        ev.OnServerEvent:Fire(test_player, { step = 1 })
        ev.OnServerEvent:Fire(test_player, { step = 2 })
        fx:AssertForTest("router_cooldown", "冷却拦截连发", #handled == 1)
        r_clock:step(1.5)
        leaving_uid = test_player.UserId
        ev.OnServerEvent:Fire(test_player, { step = 3 })
        fx:AssertForTest("router_leaving", "离场栅栏拦截", #handled == 1)
        leaving_uid = nil
        ev.OnServerEvent:Fire(test_player, { step = 4 })
        fx:AssertForTest("router_recover", "恢复受理", #handled == 2 and handled[2].step == 4)
        router.remote:send(test_player, "ProbeOut", { k = "u" })
        router.remote:broadcast("ProbeOut", { k = "b" })
        local out_ev = r_stub.events.ProbeOut ---@type any
        fx:AssertForTest("router_outbound", "出站路由",
            out_ev ~= nil and #out_ev.clients == 1 and out_ev.clients[1].payload.k == "u"
            and #out_ev.broadcasts == 1 and out_ev.broadcasts[1].k == "b")
        router:shutdown()
        fx:AssertForTest("router_shutdown", "shutdown断RE", conn ~= nil and conn.connected == false)
    end, { scope = "server_double_start_shutdown" })

    Framework.CaseForTest(ctx, SUITE_ID, "ports_and_player_tree_fail_fast", "ServerRuntime.new 与 PlayerTree.spawn 缺失窄端口构造期 Fail-Fast", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local ServerRuntime = require("server.runtime.server_runtime")
        local PlayerTree = require("server.gameplay.player_tree.player_tree")
        local base_ports = {
            net = { remote = PortsFixture.make_remote_stub() },
            storage = {},
            world_query = { zone_snapshot = ZoneMarkers.resolve_baked(GameCfg) },
            combat = {},
        }
        local function expect_fail(label, fn, expected_sub)
            local ok, err = pcall(fn) -- 故意触发构造期 Fail-Fast 校验
            fx:AssertForTest(label, "缺失关键端口应立即报错: " .. expected_sub, not ok and tostring(err):find(expected_sub, 1, true) ~= nil)
        end

        expect_fail("rt_missing_net", function()
            ServerRuntime.new({ ports = { storage = {}, world_query = base_ports.world_query, combat = {} } })
        end, "ports.net")
        expect_fail("rt_bad_remote", function()
            ServerRuntime.new({ ports = { net = { remote = {} }, storage = {}, world_query = base_ports.world_query, combat = {} } })
        end, "get_re")
        expect_fail("rt_bad_save", function()
            ServerRuntime.new({ ports = { net = {}, storage = { save = {} }, world_query = base_ports.world_query, combat = {} } })
        end, "ports.storage.save")
        expect_fail("rt_missing_zone_snapshot", function()
            ServerRuntime.new({ ports = { net = {}, storage = {}, world_query = {}, combat = {} } })
        end, "zone_snapshot")
        local p = { UserId = 1 }
        local ready_data = { Player = p, inited = true, load_state = "ready" }
        expect_fail("pt_missing_data", function()
            PlayerTree.spawn({
                player = p, clock = SpokeClock.new(0),
                ports = { net = {}, storage = {}, world_query = base_ports.world_query, combat = {} },
            })
        end, "缺少 data")
        expect_fail("pt_missing_combat", function()
            PlayerTree.spawn({
                player = p, clock = SpokeClock.new(0), data = ready_data,
                ports = { net = {}, storage = {}, world_query = base_ports.world_query },
            })
        end, "ports.combat")
        expect_fail("pt_missing_zone_snapshot", function()
            PlayerTree.spawn({
                player = p, clock = SpokeClock.new(0), data = ready_data,
                ports = { net = {}, storage = {}, world_query = {}, combat = {} },
            })
        end, "zone_snapshot")
    end, { scope = "server_ports_fail_fast" })

    Framework.CaseForTest(ctx, SUITE_ID, "world_query_failure_reasons_and_verify_failed", "L4 WorldQuery 失败分支返回 ok==false 与显式 reason（含回读校验）", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local function assert_fail(label, ok, reason, expected)
            local matched = ok == false and type(reason) == "string" and (expected == nil or reason:find(expected, 1, true) ~= nil)
            fx:AssertForTest(label, "预期失败 reason=" .. tostring(expected or reason), matched)
        end

        local ok_p, list_p, reason_p = WorldQuery.players_list({ GetPlayers = function() error("svc-down") end })
        assert_fail("players_list_err", ok_p, reason_p, "read_error")
        fx:AssertForTest("players_list_empty_on_fail", "失败时返回空表", type(list_p) == "table" and #list_p == 0)

        local ok_pc, _, reason_pc = WorldQuery.player_from_character({}, nil)
        assert_fail("player_from_char_missing_unit", ok_pc, reason_pc, "missing-unit")

        local ok_cu1, _, r_cu1 = WorldQuery.create_unit({}, "", {})
        assert_fail("create_unit_invalid_kind", ok_cu1, r_cu1, "invalid-kind")
        local ok_cu2, _, r_cu2 = WorldQuery.create_unit({ CreateUnit = function() error("boom") end }, "EggyUnit", {})
        assert_fail("create_unit_error", ok_cu2, r_cu2, "create-error:")
        local ok_cu3, _, r_cu3 = WorldQuery.create_unit({ CreateUnit = function() return nil end }, "EggyUnit", {})
        assert_fail("create_unit_nil", ok_cu3, r_cu3, "create-returned-nil")

        local ok_nc, r_nc = WorldQuery.set_no_collision(nil, {})
        assert_fail("set_no_collision_invalid", ok_nc, r_nc, "invalid-pair")

        local stub_ctrl = {}
        local ok_lift_ok, r_lift_ok = WorldQuery.set_lifted_enabled(stub_ctrl, true)
        fx:AssertForTest("set_lifted_enabled_happy", "正常回读应返回 ok==true", ok_lift_ok == true and r_lift_ok == nil)
        local ctrl_throw = setmetatable({}, { __newindex = function() error("ro") end })
        local ok_lift_bad, r_lift_bad = WorldQuery.set_lifted_enabled(ctrl_throw, true)
        assert_fail("set_lifted_enabled_write_error", ok_lift_bad, r_lift_bad, "write_error")
        local ctrl_reject = setmetatable({}, { __newindex = function() end, __index = function() return false end })
        local ok_lift_vf, r_lift_vf = WorldQuery.set_lifted_enabled(ctrl_reject, true)
        assert_fail("set_lifted_enabled_mismatch", ok_lift_vf, r_lift_vf, "verify-failed")

        local parent_reject = setmetatable({}, { __newindex = function() end, __index = function() return "wrong" end })
        local ok_par, r_par = WorldQuery.set_unit_parent(parent_reject, {})
        assert_fail("set_unit_parent_verify_failed", ok_par, r_par, "verify-failed")

        local body_reject = setmetatable({}, { __newindex = function() end, __index = function() return 99 end })
        local ok_bt, r_bt = WorldQuery.set_body_type(body_reject, 2)
        assert_fail("set_body_type_verify_failed", ok_bt, r_bt, "verify-failed")

        local ok_pos, r_pos = WorldQuery.set_position(nil, { x = 0, y = 0, z = 0 })
        assert_fail("set_position_missing_unit", ok_pos, r_pos, "missing-unit")
        local ok_fwd, _, r_fwd = WorldQuery.get_forward(nil)
        assert_fail("get_forward_missing_unit", ok_fwd, r_fwd, "missing-unit")
        local ok_anim, r_anim = WorldQuery.play_animation({}, "")
        assert_fail("play_animation_missing_anim", ok_anim, r_anim, "missing-anim")
        local ok_eat, r_eat = WorldQuery.play_fisherman_eat({ FindFirstChild = function() return nil end }, "Fisherman", "eat")
        assert_fail("play_fisherman_eat_not_found", ok_eat, r_eat, "not-found")
        local ok_dst, r_dst = WorldQuery.destroy_unit(nil)
        assert_fail("destroy_unit_missing", ok_dst, r_dst, "missing-unit")
        local ok_dc, r_dc = WorldQuery.disconnect_all({ { Disconnect = function() error("dc-err") end } })
        assert_fail("disconnect_all_error", ok_dc, r_dc, "write_error")
    end, { scope = "server_world_query_failures" })
end

---@return table report
function RuntimePortsStopTest.RunOfflineForTest()
    ensure_studio()
    local report = Framework.WithRunForTest({
        kind = Framework.KIND.INTEGRATION,
        realm = Framework.REALM.SERVER,
        selection = SUITE_ID,
        scope = "server_integration_offline",
    }, function(ctx)
        RuntimePortsStopTest.RunForTest(ctx, {})
    end)
    return report
end

return RuntimePortsStopTest
