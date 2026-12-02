-- 首期服务端运行时集成试点套件（player_runtime，ADR-0047）。
-- 聚焦真实在线玩家会话：ServerRuntime、PlayerData、PlayerTree 同步与 SaveHost 自动存档暂停/基线逆序还原。
local RunService = game:GetService("RunService") ---@type any
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return {}
end

local Framework = require("common.test.framework")
local Fixtures = require("common.test.fixtures")

local PlayerRuntimeTest = {}
local SUITE_ID = "player_runtime"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

---@return integer
function PlayerRuntimeTest.CaseCountForTest()
    ensure_studio()
    return 3
end

---@param ctx table
---@param runtime_ctx table
function PlayerRuntimeTest.RunForTest(ctx, runtime_ctx)
    ensure_studio()
    local session = runtime_ctx.session

    Framework.CaseForTest(ctx, SUITE_ID, "server_runtime_and_player_data_ready", "服务端运行时与玩家数据就绪", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local data = session.data
        fx:AssertForTest("data_inited", "玩家数据已初始化", data ~= nil and data.inited == true)
        fx:AssertForTest("coin_is_number", "鱼币为合法数值", type(data.data.FishCoin) == "number")
        fx:AssertForTest("bait_is_table", "鱼饵容器为表", type(data.data.Bait) == "table")
        fx:AssertForTest("containers_is_table", "物品栏容器为表", type(data.data.containers) == "table")
        if session.tree ~= nil then
            local coin_state = session.tree.states and session.tree.states.coin or nil
            local coin_val = coin_state and type(coin_state.now) == "function" and coin_state:now()
            fx:AssertEqualForTest("tree_coin_matches_data", "PlayerTree 鱼币与 PlayerData 一致", coin_val, data.data.FishCoin)
        end
    end, { scope = "server_runtime_read" })

    Framework.CaseForTest(ctx, SUITE_ID, "autosave_pause_and_temp_coin_mutation_roundtrip", "自动存档暂停与临时鱼币变更往返", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local data = session.data
        local save_host = session.save_host

        local captured_coin = fx:CaptureForTest("coin_baseline", function() return data.data.FishCoin end)
        local base_coin = tonumber(captured_coin) or 0
        local base_paused = false
        if save_host and type(save_host.status) == "function" then
            local st = save_host:status(session.user_id)
            base_paused = type(st) == "table" and st.autosavePaused == true
            fx:TrackForTest("restore_autosave_pause", function()
                save_host:set_autosave_paused(session.user_id, base_paused)
                return true
            end)
            save_host:set_autosave_paused(session.user_id, true)
            local after_pause = save_host:status(session.user_id)
            fx:AssertForTest("autosave_paused", "自动存档已暂停", type(after_pause) == "table" and after_pause.autosavePaused == true)
        end

        fx:TrackForTest("restore_coin", function()
            data:update_data(function(d) d.FishCoin = base_coin end, false)
            if session.data_host and type(session.data_host.sync_player_tree) == "function" then
                session.data_host:sync_player_tree(session.player, true)
            end
            return true
        end)

        local delta = 17
        data:update_data(function(d) d.FishCoin = base_coin + delta end, false)
        if session.data_host and type(session.data_host.sync_player_tree) == "function" then
            session.data_host:sync_player_tree(session.player, true)
        end
        fx:AssertEqualForTest("coin_incremented", "鱼币实时递增", data.data.FishCoin, base_coin + delta)
        local coin_state = session.tree and session.tree.states and session.tree.states.coin or nil
        if coin_state and type(coin_state.now) == "function" then
            fx:AssertEqualForTest("tree_coin_synced", "PlayerTree 同步到递增鱼币", coin_state:now(), base_coin + delta)
        end
    end, { scope = "server_coin_roundtrip" })

    Framework.CaseForTest(ctx, SUITE_ID, "player_bait_mutation_and_tree_sync_restore", "鱼饵临时变更与 PlayerTree 同步恢复", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local data = session.data
        local bait_id = "worm"
        local captured_count = fx:CaptureForTest("worm_baseline", function() return data.data.Bait[bait_id] or 0 end)
        local base_count = tonumber(captured_count) or 0

        fx:TrackForTest("restore_worm", function()
            data:update_data(function(d)
                if base_count <= 0 then
                    d.Bait[bait_id] = nil
                else
                    d.Bait[bait_id] = base_count
                end
            end, false)
            if session.data_host and type(session.data_host.sync_player_tree) == "function" then
                session.data_host:sync_player_tree(session.player, true)
            end
            return true
        end)

        data:update_data(function(d) d.Bait[bait_id] = base_count + 2 end, false)
        if session.data_host and type(session.data_host.sync_player_tree) == "function" then
            session.data_host:sync_player_tree(session.player, true)
        end
        fx:AssertEqualForTest("worm_added", "蚯蚓鱼饵数量增加 2", data.data.Bait[bait_id] or 0, base_count + 2)
    end, { scope = "server_bait_roundtrip" })
end

return PlayerRuntimeTest
