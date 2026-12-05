-- 首期跨端 E2E 客户端白名单动作模块（shop_purchase，ADR-0047）。
-- 仅暴露预注册具名动作：通过正式 ClientSpoke.services.send_shop 发包，并回报客户端真实观测事实。
local RunService = game:GetService("RunService") ---@type any
local ShopPurchaseTest = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return ShopPurchaseTest
end

local Framework = require("common.test.framework")
local ClientAdapter = require("client.test.utility.client_adapter")

local WORM_GOODS_NUMBER = 13
local WORM_BAIT_ID = "worm"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

local function read_observation(store, goods_number)
    local target_num = goods_number or WORM_GOODS_NUMBER
    return {
        coin = ClientAdapter.read_coin(store),
        worm = ClientAdapter.read_bait_count(store, WORM_BAIT_ID),
        shop_purchases = ClientAdapter.read_shop_purchases(store, target_num),
    }
end

local function poll_options(params, default_attempts)
    local attempts = type(params) == "table" and tonumber(params.attempts) or default_attempts
    local interval = type(params) == "table" and tonumber(params.interval) or 0.05
    return attempts, interval
end

local function wait_store_predicate(predicate, label, attempts, interval)
    local ok_wait, result = pcall(Framework.WaitForForTest, predicate, label, attempts, interval) -- 等待超时作为观测事实回传服务端断言
    if not ok_wait then
        print("[client.test.e2e.shop_purchase_test] 等待状态同步失败:", label, tostring(result))
        return false, tostring(result)
    end
    return result == true, nil
end

local function wait_coin_and_worm(store, target_coin, target_worm, label, attempts, interval)
    return wait_store_predicate(function()
        local cur_coin = ClientAdapter.read_coin(store)
        local cur_worm = ClientAdapter.read_bait_count(store, WORM_BAIT_ID)
        local coin_ok = target_coin == nil or cur_coin == target_coin
        local worm_ok = target_worm == nil or cur_worm == target_worm
        return coin_ok and worm_ok
    end, label, attempts, interval)
end

---@return string
function ShopPurchaseTest.SuiteIdForTest()
    ensure_studio()
    return "shop_purchase"
end

---@return table<string, fun(ctx: table, params: table, runtime_ctx: table): table>
function ShopPurchaseTest.ActionsForTest()
    ensure_studio()
    return {
        ["shop.snapshot"] = function(_ctx, params, runtime_ctx)
            local store = ClientAdapter.get_store(runtime_ctx)
            if not store then error("CLIENT_STORE_NOT_READY") end
            local attempts, interval = poll_options(params, 40)
            local wait_coin = type(params) == "table" and params.wait_coin or nil
            local wait_worm = type(params) == "table" and params.wait_worm or nil
            local synced, wait_err = true, nil
            if wait_coin ~= nil or wait_worm ~= nil then
                synced, wait_err = wait_coin_and_worm(
                    store, wait_coin, wait_worm, "wait_client_snapshot_sync", attempts, interval
                )
            end
            local obs = read_observation(store, WORM_GOODS_NUMBER)
            obs.synced = synced
            obs.wait_error = wait_err
            return obs
        end,

        ["shop.buy_worm"] = function(_ctx, params, runtime_ctx)
            local store = ClientAdapter.get_store(runtime_ctx)
            local services = ClientAdapter.get_services(runtime_ctx)
            if not store then error("CLIENT_STORE_NOT_READY") end
            if not services or type(services.send_shop) ~= "function" or type(services.next_seq) ~= "function" then
                error("CLIENT_SERVICES_NOT_READY")
            end

            local goods_number = type(params) == "table" and tonumber(params.number) or WORM_GOODS_NUMBER
            local attempts, interval = poll_options(params, 160)

            local coin_before = ClientAdapter.read_coin(store)
            local worm_before = ClientAdapter.read_bait_count(store, WORM_BAIT_ID)
            local purchases_before = ClientAdapter.read_shop_purchases(store, goods_number)
            local seq = services.next_seq()

            -- 走正式客户端商店发包接口，不绕过网络与结算链路。
            services.send_shop({ action = "Buy", number = goods_number, seq = seq })

            local settled, wait_err = wait_store_predicate(function()
                local cur_coin = ClientAdapter.read_coin(store)
                local cur_worm = ClientAdapter.read_bait_count(store, WORM_BAIT_ID)
                return coin_before ~= nil and cur_coin ~= nil and cur_coin ~= coin_before and cur_worm ~= worm_before
            end, "wait_shop_purchase_client_sync", attempts, interval)

            local obs = read_observation(store, goods_number)
            obs.coin_before = coin_before
            obs.worm_before = worm_before
            obs.purchases_before = purchases_before
            obs.coin_after = obs.coin
            obs.worm_after = obs.worm
            obs.seq = seq
            obs.goods_number = goods_number
            obs.settled = settled
            obs.wait_error = wait_err
            return obs
        end,

        ["shop.wait_restore"] = function(_ctx, params, runtime_ctx)
            local store = ClientAdapter.get_store(runtime_ctx)
            if not store then error("CLIENT_STORE_NOT_READY") end
            local attempts, interval = poll_options(params, 160)
            local target_coin = type(params) == "table" and params.coin or nil
            local target_worm = type(params) == "table" and params.worm or nil

            local synced, wait_err = wait_coin_and_worm(
                store, target_coin, target_worm, "wait_client_restore_sync", attempts, interval
            )

            local obs = read_observation(store, WORM_GOODS_NUMBER)
            obs.synced = synced
            obs.wait_error = wait_err
            return obs
        end,
    }
end

return ShopPurchaseTest
