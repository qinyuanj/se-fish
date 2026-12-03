-- M4-D / M4-E 服务端 Studio 运行时 LoseClient 暂停、OnRelay 恢复强制推送与商店/序号一致性套件。
local RunService = game:GetService("RunService") ---@type any
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return {}
end

local Framework = require("common.test.framework")
local Fixtures = require("common.test.fixtures")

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
    return 2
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
end

return LoseClientSyncTest
