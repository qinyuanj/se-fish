-- M4-D / M4-E 服务端 Studio 运行时 LoseClient 暂停、OnRelay 恢复强制推送与商店/序号一致性套件。
local RunService = game:GetService("RunService") ---@type any
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return {}
end

local Framework = require("common.test.framework")
local Fixtures = require("common.test.fixtures")
local GameCfg = require("common.rules.game_cfg")
local SpokeClock = require("common.rules.spoke_clock")
local ZoneMarkers = require("common.rules.zone_markers")
local PlayerData = require("server.rules.player_data")
local PlayerTree = require("server.gameplay.player_tree.player_tree")
local InteractionPoints = require("server.host.interaction_points")
local PortsFixture = require("server.test.utility.runtime_ports_fixture")

local LoseClientSyncTest = {}
local SUITE_ID = "lose_client_sync"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

---@return integer
function LoseClientSyncTest.CaseCountForTest()
    ensure_studio()
    return 3
end

---@param ctx table
---@param runtime_ctx table
function LoseClientSyncTest.RunForTest(ctx, runtime_ctx)
    ensure_studio()
    local session = runtime_ctx.session

    Framework.CaseForTest(ctx, SUITE_ID, "lose_client_pauses_autosave_and_relay_restores", "LoseClient 暂停自动存盘且 OnRelay 恢复并强制同步", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local runtime = session.runtime
        local save_host = session.save_host
        fx:AssertForTest("runtime_has_lose_client", "ServerRuntime 暴露 on_player_lose_client", runtime ~= nil and type(runtime.on_player_lose_client) == "function")
        fx:AssertForTest("runtime_has_relay", "ServerRuntime 暴露 on_player_relay", runtime ~= nil and type(runtime.on_player_relay) == "function")
        if not runtime or type(runtime.on_player_lose_client) ~= "function" then return end

        local st0 = save_host and save_host:status(session.user_id) or {}
        local base_paused = type(st0) == "table" and st0.autosavePaused == true
        fx:TrackForTest("restore_autosave_state", function()
            if type(runtime.clear_client_lost) == "function" then
                runtime:clear_client_lost(session.player)
            end
            if save_host and type(save_host.set_autosave_paused) == "function" then
                save_host:set_autosave_paused(session.user_id, base_paused)
            end
            return true
        end)

        if save_host and type(save_host.set_autosave_paused) == "function" then
            save_host:set_autosave_paused(session.user_id, false)
        end
        fx:AssertForTest("lose_client_ok", "on_player_lose_client 返回 true", runtime:on_player_lose_client(session.player) == true)
        fx:AssertForTest("client_lost_marked", "is_client_lost 标记为 true", runtime:is_client_lost(session.user_id) == true)
        local st_lost = save_host and save_host:status(session.user_id) or {}
        fx:AssertForTest("autosave_paused_on_lose", "LoseClient 后自动存盘已暂停", type(st_lost) == "table" and st_lost.autosavePaused == true)

        fx:AssertForTest("relay_ok", "on_player_relay 返回 true", runtime:on_player_relay(session.player) == true)
        fx:AssertForTest("client_lost_cleared", "OnRelay 后清除 client_lost 标记", runtime:is_client_lost(session.user_id) == false)
        local st_restored = save_host and save_host:status(session.user_id) or {}
        fx:AssertForTest("autosave_restored_on_relay", "OnRelay 后自动存盘恢复启用", type(st_restored) == "table" and st_restored.autosavePaused == false)
    end, { scope = "server_lose_client_and_relay" })

    Framework.CaseForTest(ctx, SUITE_ID, "item_bar_snapshot_contains_shop_and_monotonic_seq", "ItemBarState 快照携带商店权威字段与单调递增 seq", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local tree = session.tree
        fx:AssertForTest("tree_present", "PlayerTree 就绪", tree ~= nil)
        if not tree then return end

        local snap = tree:get_item_bar_snapshot()
        fx:AssertForTest("snap_has_shop_purchases", "ItemBarSnapshot 含 shopPurchases 表", type(snap.shopPurchases) == "table")
        fx:AssertForTest("snap_has_shop_upgrades", "ItemBarSnapshot 含 shopUpgrades 表", type(snap.shopUpgrades) == "table")

        local seq_before = tree.tree_env and tree.tree_env.item_bar_seq or 0
        fx:AssertForTest("push_1_ok", "第 1 次强制推送成功", tree:push_item_bar_state() == true)
        local seq_mid = tree.tree_env and tree.tree_env.item_bar_seq or 0
        fx:AssertForTest("push_2_ok", "第 2 次强制推送成功", tree:push_item_bar_state() == true)
        local seq_after = tree.tree_env and tree.tree_env.item_bar_seq or 0
        fx:AssertForTest("seq_strictly_increasing", "item_bar_seq 严格单调递增", seq_mid > seq_before and seq_after > seq_mid)
    end, { scope = "server_shop_snapshot_and_seq" })

    Framework.CaseForTest(ctx, SUITE_ID, "shop_dispatch_item_bar_seq_strictly_aligned", "PlayerTree:dispatch_action 连续购物的 ShopResult.itemBarSeq 与 ItemBarState.seq 严格对齐", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local zone_snap = ZoneMarkers.resolve_baked(GameCfg)
        local stand = GameCfg.Shop and GameCfg.Shop.Stands and GameCfg.Shop.Stands[1]
        local shop_pos = stand and ZoneMarkers.anchor_position_of(zone_snap, stand.AnchorName) or { x = 0, y = 0, z = 0 }
        local prev_zone_snap = InteractionPoints.zone_snapshot
        InteractionPoints.zone_snapshot = zone_snap

        local test_player = {
            UserId = 900902,
            attrs = {},
            SetAttribute = function(self, k, v) self.attrs[k] = v end,
            GetAttribute = function(self, k) return self.attrs[k] end,
            Character = { Position = { x = shop_pos.x, y = shop_pos.y, z = shop_pos.z } },
        }
        local data = PlayerData.new(test_player, nil, { zone_snapshot = zone_snap }) ---@type any
        fx:AssertForTest("isolated_data_ready", "隔离 PlayerData 就绪", data:complete_load(nil) == true)
        data:add_coin(50)

        local next_op_seq = 0
        local sync_save_host = {
            resolve_request = function(_, _p, _d, kind, req_id)
                next_op_seq = next_op_seq + 1
                return {
                    id = tostring(test_player.UserId) .. ":" .. tostring(next_op_seq),
                    sequence = next_op_seq,
                    kind = kind,
                    request_key = "test:" .. tostring(kind) .. ":" .. tostring(req_id),
                }, "new"
            end,
            execute = function(_, _p, cur_data, _op, transform, done)
                local snap = cur_data:serialize()
                local draft = PlayerData.new({ UserId = test_player.UserId, SetAttribute = function() end }, nil, {
                    zone_snapshot = zone_snap,
                })
                draft:init()
                draft:apply_save(snap)
                local res, err = transform(draft)
                if type(res) ~= "table" then
                    done(false, err)
                    return false
                end
                cur_data:apply_save(draft:serialize())
                done(true, res)
                return true
            end,
        }

        local remote = PortsFixture.make_remote_stub()
        local pushed_bars = {}
        local tree = PlayerTree.spawn({
            player = test_player,
            data = data,
            clock = SpokeClock.new(100),
            ports = {
                net = {
                    remote = remote,
                    on_item_bar_state = function(_p, snap)
                        pushed_bars[#pushed_bars + 1] = snap
                    end,
                },
                storage = { save = sync_save_host },
                world_query = { zone_snapshot = zone_snap },
                combat = {},
            },
        })
        fx:TrackForTest("cleanup_isolated_shop_tree", function()
            InteractionPoints.zone_snapshot = prev_zone_snap
            if tree and not tree:is_disposed() then tree:dispose() end
            return true
        end)

        fx:AssertForTest("dispatch_buy_1_ok", "第 1 笔 dispatch_action('shop') 成功",
            tree:dispatch_action("shop", { action = "Buy", number = 13, seq = 1 }) == true)
        fx:AssertForTest("dispatch_buy_2_ok", "第 2 笔 dispatch_action('shop') 成功",
            tree:dispatch_action("shop", { action = "Buy", number = 13, seq = 2 }) == true)

        local shop_ev = remote.events.ShopResult
        local results = shop_ev and shop_ev.clients or {}
        fx:AssertEqualForTest("shop_result_count", "收到 2 条 ShopResult", #results, 2)
        fx:AssertEqualForTest("item_bar_push_count", "收到 2 条 ItemBarState", #pushed_bars, 2)
        if #results >= 2 and #pushed_bars >= 2 then
            local r1, r2 = results[1].payload, results[2].payload
            local b1, b2 = pushed_bars[1], pushed_bars[2]
            ---@cast b1 table<string, any>
            ---@cast b2 table<string, any>
            local b1_purchases = type(b1.shopPurchases) == "table" and b1.shopPurchases or {}
            local b2_purchases = type(b2.shopPurchases) == "table" and b2.shopPurchases or {}
            fx:AssertForTest("buy1_ok", "第 1 笔 ShopResult.ok 为 true", r1.ok == true)
            fx:AssertForTest("buy2_ok", "第 2 笔 ShopResult.ok 为 true", r2.ok == true)
            fx:AssertEqualForTest("buy1_seq_aligned", "ShopResult#1.itemBarSeq == ItemBarState#1.seq == 1", r1.itemBarSeq, 1)
            fx:AssertEqualForTest("bar1_seq_is_1", "ItemBarState#1.seq == 1", b1.seq, 1)
            fx:AssertEqualForTest("buy2_seq_aligned", "ShopResult#2.itemBarSeq == ItemBarState#2.seq == 2", r2.itemBarSeq, 2)
            fx:AssertEqualForTest("bar2_seq_is_2", "ItemBarState#2.seq == 2", b2.seq, 2)
            fx:AssertEqualForTest("buy2_purchase_total", "第 2 笔累计限购为 2", r2.purchaseTotal, 2)
            fx:AssertEqualForTest("bar1_purchase_total", "ItemBarState#1 限购为 1", b1_purchases["13"], 1)
            fx:AssertEqualForTest("bar2_purchase_total", "ItemBarState#2 限购为 2", b2_purchases["13"], 2)
        end
    end, { scope = "server_shop_dispatch_seq_alignment" })
end

return LoseClientSyncTest
