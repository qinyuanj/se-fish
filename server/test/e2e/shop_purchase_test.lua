-- 首期跨端 E2E 服务端场景：钓场商店购买蚯蚓与金币/鱼饵跨端同步闭环（shop_purchase，ADR-0047）。
-- 走正式 ShopAction -> PlayerShop -> SaveHost -> PlayerTree -> ClientStore 链路；
-- 若玩家初始不在 1 级商店范围或金币不足 1，做显式可审计的前置布景，并在清理阶段逆序还原双端基线。
local RunService = game:GetService("RunService") ---@type any
local ShopPurchaseTest = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return ShopPurchaseTest
end

local Framework = require("common.test.framework")
local Fixtures = require("common.test.fixtures")
local RuntimeAdapter = require("server.test.utility.runtime_adapter")

local SUITE_ID = "shop_purchase"
local WORM_GOODS_NUMBER = 13
local WORM_PRICE = 1
local WORM_BAIT_ID = "worm"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

---@return integer
function ShopPurchaseTest.CaseCountForTest()
    ensure_studio()
    return 1
end

---@param ctx table
---@param e2e_ctx table
function ShopPurchaseTest.RunForTest(ctx, e2e_ctx)
    ensure_studio()
    local session = e2e_ctx.session
    local baseline = e2e_ctx.baseline
    local data = session.data
    local base_coin = tonumber(baseline.snapshot.coin) or 0
    local base_worm = tonumber((baseline.snapshot.bait or {})[WORM_BAIT_ID]) or 0

    local overrides = {}
    local stand_pos = RuntimeAdapter.find_shop_stand_position(1)
    if stand_pos then overrides[#overrides + 1] = "move_to_shop_stand_lv1" end
    if base_coin < WORM_PRICE then overrides[#overrides + 1] = "seed_min_coin_1" end

    Framework.CaseForTest(ctx, SUITE_ID, "buy_worm_via_formal_shop_flow", "商店正式购买蚯蚓并验证双端状态同步", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })

        -- 前置布景（可审计）：确保自动存档未暂停（PlayerShop 结算依赖 SaveHost:execute），
        -- 玩家处于 1 级商店摊位交互范围内，且至少拥有 1 金币。
        if session.save_host and type(session.save_host.set_autosave_paused) == "function" then
            session.save_host:set_autosave_paused(session.user_id, false)
        end
        if stand_pos then
            local moved = RuntimeAdapter.move_player_to(session, stand_pos)
            fx:AssertForTest("player_near_shop", "玩家前置移动到 1 级商店范围内", moved == true)
        end
        local coin_before_buy = data.data.FishCoin
        if coin_before_buy < WORM_PRICE then
            data:update_data(function(d) d.FishCoin = WORM_PRICE end, false)
            coin_before_buy = data.data.FishCoin
            if session.data_host and type(session.data_host.sync_player_tree) == "function" then
                session.data_host:sync_player_tree(session.player, true)
            end
        end
        local worm_before_buy = data.data.Bait[WORM_BAIT_ID] or 0

        -- 预登记用例级清理：恢复服务端基线并要求客户端同步观测到基线还原。
        fx:TrackForTest("restore_and_verify_client_baseline", function()
            local ok_res, res_err = RuntimeAdapter.restore_baseline(session, baseline, { persist = true })
            if not ok_res then
                fx:AssertForTest("server_case_restore", "服务端用例基线恢复", false, res_err)
                return false
            end
            local ok_wait, wait_reply = e2e_ctx.execute_step(
                SUITE_ID,
                "buy_worm_via_formal_shop_flow",
                "verify_client_restore",
                "shop.wait_restore",
                { coin = base_coin, worm = base_worm }
            )
            if not ok_wait then
                fx:AssertForTest("client_restore_step", "客户端等待基线同步完成", false, tostring(wait_reply))
                return false
            end
            local obs = wait_reply and wait_reply.data and wait_reply.data.observation or {}
            local restored_match = obs.coin == base_coin and obs.worm == base_worm
            fx:AssertForTest(
                "client_baseline_restored",
                "客户端 Store 观察到基线恢复",
                restored_match,
                "expected_coin=" .. tostring(base_coin) .. " actual_coin=" .. tostring(obs.coin)
                    .. " expected_worm=" .. tostring(base_worm) .. " actual_worm=" .. tostring(obs.worm)
            )
            return restored_match
        end)

        -- 步骤 1：确认客户端 Store 与服务端购买前状态一致。
        local ok_snap, snap_reply = e2e_ctx.execute_step(
            SUITE_ID,
            "buy_worm_via_formal_shop_flow",
            "snapshot_before_buy",
            "shop.snapshot",
            { wait_coin = coin_before_buy, wait_worm = worm_before_buy }
        )
        fx:AssertForTest("client_snapshot_ok", "客户端购买前快照成功", ok_snap == true, tostring(snap_reply))
        if not ok_snap then return end
        local snap_obs = snap_reply and snap_reply.data and snap_reply.data.observation or {}
        fx:AssertEqualForTest("client_coin_before_synced", "客户端购买前金币与服务端一致", snap_obs.coin, coin_before_buy)
        fx:AssertEqualForTest("client_worm_before_synced", "客户端购买前蚯蚓与服务端一致", snap_obs.worm, worm_before_buy)

        -- 步骤 2：服务端通过控制协议触发客户端执行正式商店购买动作。
        local ok_buy, buy_reply = e2e_ctx.execute_step(
            SUITE_ID,
            "buy_worm_via_formal_shop_flow",
            "buy_worm",
            "shop.buy_worm",
            { number = WORM_GOODS_NUMBER }
        )
        fx:AssertForTest("client_buy_step_ok", "客户端执行正式购买动作成功", ok_buy == true, tostring(buy_reply))
        if not ok_buy then return end

        local expected_coin = coin_before_buy - WORM_PRICE
        local expected_worm = worm_before_buy + 1

        -- 步骤 3：服务端独立查询权威状态（绝不仅凭客户端回执判通过）。
        local ok_settle, settled_server = pcall(fx.WaitForTest, fx, function()
            return data.data.FishCoin == expected_coin and (data.data.Bait[WORM_BAIT_ID] or 0) == expected_worm
        end, "wait_server_authority_shop_settle", 60, 0.05)

        fx:AssertForTest(
            "server_shop_settled",
            "服务端权威状态完成扣费与发奖",
            ok_settle and settled_server == true,
            not ok_settle and tostring(settled_server) or nil
        )
        fx:AssertEqualForTest("server_coin_after", "服务端权威鱼币扣减 1", data.data.FishCoin, expected_coin)
        fx:AssertEqualForTest("server_worm_after", "服务端权威蚯蚓增加 1", data.data.Bait[WORM_BAIT_ID] or 0, expected_worm)

        -- 步骤 4：交叉验证客户端上报的真实消费观测值。
        local buy_obs = buy_reply and buy_reply.data and buy_reply.data.observation or {}
        fx:AssertForTest("client_buy_settled", "客户端观测到商店同步完成", buy_obs.settled == true)
        fx:AssertEqualForTest("client_coin_after", "客户端消费态鱼币扣减 1", buy_obs.coin_after, expected_coin)
        fx:AssertEqualForTest("client_worm_after", "客户端消费态蚯蚓增加 1", buy_obs.worm_after, expected_worm)
    end, {
        scope = "formal_shop_e2e_with_explicit_staging",
        fixtureOverrides = overrides,
    })
end

return ShopPurchaseTest
