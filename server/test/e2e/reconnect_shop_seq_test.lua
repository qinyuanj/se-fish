-- M4-D / M4-E 跨端重连商店权威一致性与乱序 seq 丢弃 E2E 服务端套件。
local RunService = game:GetService("RunService") ---@type any
local ReconnectShopSeqTest = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return ReconnectShopSeqTest
end

local Framework = require("common.test.framework")
local Fixtures = require("common.test.fixtures")
local RuntimeAdapter = require("server.test.utility.runtime_adapter")

local SUITE_ID = "reconnect_shop_seq"
local WORM_GOODS_NUMBER = 13
local WORM_PRICE = 1
local WORM_BAIT_ID = "worm"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

local function is_save_host_idle(save_host, user_id)
    if not save_host then return true end
    if type(save_host.is_idle) == "function" then
        return save_host:is_idle(user_id) == true
    end
    local flying = type(save_host.flying) == "table" and save_host.flying[user_id] ~= nil
    local pending = type(save_host.pending) == "table" and save_host.pending[user_id] ~= nil
    local sess = type(save_host.sessions) == "table" and save_host.sessions[user_id] or nil
    local transition = type(sess) == "table" and sess.transition == true
    return not flying and not pending and not transition
end

local function wait_save_idle(fx, save_host, user_id)
    if not save_host then return true end
    local idle_cb = type(save_host.after_idle) ~= "function"
    if not idle_cb then
        save_host:after_idle(user_id, function()
            idle_cb = true
        end)
    end
    local ok_wait, settled = pcall(fx.WaitForTest, fx, function()
        return idle_cb and is_save_host_idle(save_host, user_id)
    end, "wait_save_host_idle", 120, 0.05)
    return ok_wait and settled == true
end

---@return integer
function ReconnectShopSeqTest.CaseCountForTest()
    ensure_studio()
    return 1
end

---@param ctx table
---@param e2e_ctx table
function ReconnectShopSeqTest.RunForTest(ctx, e2e_ctx)
    ensure_studio()
    local session = e2e_ctx.session
    local baseline = e2e_ctx.baseline
    local data = session.data
    local base_coin = tonumber(baseline.snapshot.coin) or 0
    local base_worm = tonumber((baseline.snapshot.bait or {})[WORM_BAIT_ID]) or 0
    local stand_pos = RuntimeAdapter.find_shop_stand_position(1)
    local case_id = "reconnect_syncs_authoritative_shop_and_rejects_stale_seq"

    Framework.CaseForTest(ctx, SUITE_ID, case_id, "购买后重连强推保持商店与成长状态一致并拦截旧 seq", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })

        -- 前置必须先排空前序套件留下的异步写档（如 studio_test_restore），避免并发竞争与状态回写错位。
        local save_idle = wait_save_idle(fx, session.save_host, session.user_id)
        fx:AssertForTest("save_host_idle_before_case", "前置等待 SaveHost 在飞写档排空", save_idle)
        if not save_idle then return end

        if session.save_host and type(session.save_host.set_autosave_paused) == "function" then
            session.save_host:set_autosave_paused(session.user_id, false)
        end
        if stand_pos then
            local moved = RuntimeAdapter.move_player_to(session, stand_pos)
            fx:AssertForTest("player_near_shop", "玩家前置移动到 1 级商店范围内", moved == true)
            if not moved then return end
        end
        if data.data.FishCoin < WORM_PRICE then
            data:update_data(function(d) d.FishCoin = WORM_PRICE end, false)
        end
        if session.data_host and type(session.data_host.sync_player_tree) == "function" then
            session.data_host:sync_player_tree(session.player, true)
        end

        local coin_before_buy = data.data.FishCoin
        local worm_before_buy = data.data.Bait[WORM_BAIT_ID] or 0
        local purchases_before = data:purchase_count(WORM_GOODS_NUMBER)

        fx:TrackForTest("restore_e2e_reconnect_baseline", function()
            local ok_res, res_err = RuntimeAdapter.restore_baseline(session, baseline, { persist = true })
            if not ok_res then
                fx:AssertForTest("server_restore_ok", "服务端基线恢复", false, res_err)
                return false
            end
            local ok_wait, wait_reply = e2e_ctx.execute_step(SUITE_ID, case_id,
                "wait_restore", "reconnect.wait_restore", { coin = base_coin, worm = base_worm })
            if not ok_wait then
                fx:AssertForTest("client_restore_step", "客户端等待基线同步完成", false, tostring(wait_reply))
                return false
            end
            local obs = wait_reply and wait_reply.data and wait_reply.data.observation or {}
            return obs.synced == true
        end)

        -- 前置同步检查：确保客户端已收到最新的金币、鱼饵与商店购买计数后再发起正式购买。
        local ok_snap, snap_reply = e2e_ctx.execute_step(SUITE_ID, case_id,
            "snapshot_before_buy", "reconnect.snapshot", {
                goods_number = WORM_GOODS_NUMBER,
                wait_coin = coin_before_buy,
                wait_worm = worm_before_buy,
                wait_purchases = purchases_before,
            })
        fx:AssertForTest("client_snapshot_ok", "客户端购买前快照步骤成功", ok_snap == true, tostring(snap_reply))
        if not ok_snap then return end
        local snap_obs = snap_reply and snap_reply.data and snap_reply.data.observation or {}
        fx:AssertForTest("client_snapshot_synced", "客户端商店前置快照已同步", snap_obs.synced == true, tostring(snap_obs.wait_error))
        fx:AssertEqualForTest("client_coin_before_synced", "客户端购买前金币与服务端一致", snap_obs.coin, coin_before_buy)
        fx:AssertEqualForTest("client_worm_before_synced", "客户端购买前蚯蚓与服务端一致", snap_obs.worm, worm_before_buy)
        fx:AssertEqualForTest("client_purchases_before_synced", "客户端购买前限购计数与服务端一致", snap_obs.shop_purchases, purchases_before)
        if snap_obs.synced ~= true then return end

        -- 步骤 1：购买蚯蚓 1 份，推进服务端 shopPurchases["13"]
        local ok_buy, buy_reply = e2e_ctx.execute_step(SUITE_ID, case_id,
            "buy_once", "reconnect.buy_worm", { number = WORM_GOODS_NUMBER })
        fx:AssertForTest("e2e_buy_ok", "跨端购买步骤执行成功", ok_buy == true, tostring(buy_reply))
        if not ok_buy then return end
        local buy_obs = buy_reply and buy_reply.data and buy_reply.data.observation or {}
        fx:AssertForTest(
            "client_buy_settled",
            "客户端观测到商店购买同步完成",
            buy_obs.settled == true,
            "wait_error=" .. tostring(buy_obs.wait_error)
                .. " coin_before=" .. tostring(buy_obs.coin_before)
                .. " coin=" .. tostring(buy_obs.coin)
                .. " worm_before=" .. tostring(buy_obs.worm_before)
                .. " worm=" .. tostring(buy_obs.worm)
                .. " purchases_before=" .. tostring(buy_obs.purchases_before)
                .. " shop_purchases=" .. tostring(buy_obs.shop_purchases)
        )
        if buy_obs.settled ~= true then return end

        local expected_purchases = purchases_before + 1
        local ok_srv, srv_err = pcall(fx.WaitForTest, fx, function() -- 轮询等待服务端购买计数落账
            return data:purchase_count(WORM_GOODS_NUMBER) == expected_purchases
        end, "wait_server_purchase_count", 60, 0.05)
        local actual_purchases = data:purchase_count(WORM_GOODS_NUMBER)
        fx:AssertForTest(
            "server_purchases_updated",
            "服务端购买次数递增 1",
            ok_srv and actual_purchases == expected_purchases,
            "expected=" .. tostring(expected_purchases)
                .. " actual=" .. tostring(actual_purchases)
                .. (not ok_srv and (" wait_err=" .. tostring(srv_err)) or "")
        )

        -- 步骤 2：服务端模拟失联与原地重连强推权威快照
        local runtime = session.runtime
        fx:AssertForTest("runtime_available", "ServerRuntime 可用", runtime ~= nil and type(runtime.on_player_lose_client) == "function")
        if runtime and type(runtime.on_player_lose_client) == "function" then
            fx:AssertForTest("lose_client_marked", "LoseClient 生效", runtime:on_player_lose_client(session.player) == true)
            fx:AssertForTest("relay_push_ok", "OnRelay 强推权威快照", runtime:on_player_relay(session.player) == true)
        end

        -- 步骤 3：校验客户端观测到的商店限购与 connected 状态及乱序 seq 丢弃能力
        local ok_obs, obs_reply = e2e_ctx.execute_step(SUITE_ID, case_id,
            "verify_after_relay", "reconnect.verify_shop_and_seq", {
                goods_number = WORM_GOODS_NUMBER,
                expected_purchases = expected_purchases,
            })
        fx:AssertForTest("client_verify_step_ok", "客户端校验步骤成功", ok_obs == true, tostring(obs_reply))
        local obs = obs_reply and obs_reply.data and obs_reply.data.observation or {}
        fx:AssertForTest("client_connected_after_relay", "重连后客户端 connected 为 true", obs.connected == true)
        fx:AssertEqualForTest("client_purchases_match_server", "重连后客户端购买次数与服务端严格一致", obs.shop_purchases, expected_purchases)
        fx:AssertForTest("client_stale_seq_dropped", "乱序旧 seq 快照被客户端丢弃", obs.stale_rejected == true)
    end, { scope = "reconnect_shop_seq_e2e" })
end

return ReconnectShopSeqTest
