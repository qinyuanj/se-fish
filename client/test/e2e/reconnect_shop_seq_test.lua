-- M4-D / M4-E 跨端重连商店权威一致性与乱序 seq 丢弃 E2E 客户端动作模块。
local RunService = game:GetService("RunService") ---@type any
local ReconnectShopSeqClient = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return ReconnectShopSeqClient
end

local Framework = require("common.test.framework")
local Protocol = require("common.rules.protocol")
local ClientStore = require("client.store.client_store")
local ClientAdapter = require("client.test.utility.client_adapter")

local WORM_GOODS_NUMBER = 13
local WORM_BAIT_ID = "worm"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

local function wait_pred(pred, label, attempts, interval)
    local ok_w, res = pcall(Framework.WaitForForTest, pred, label, attempts or 60, interval or 0.05) -- 超时状态作为观测返回服务端
    if not ok_w then return false, tostring(res) end
    return res == true, nil
end

---@return string
function ReconnectShopSeqClient.SuiteIdForTest()
    ensure_studio()
    return "reconnect_shop_seq"
end

---@return table<string, fun(ctx: table, params: table, runtime_ctx: table): table>
function ReconnectShopSeqClient.ActionsForTest()
    ensure_studio()
    return {
        ["reconnect.snapshot"] = function(_ctx, params, runtime_ctx)
            local store = ClientAdapter.get_store(runtime_ctx)
            if not store then error("CLIENT_STORE_NOT_READY") end
            local goods_number = tonumber(params and params.goods_number) or WORM_GOODS_NUMBER
            local wait_coin = params and params.wait_coin or nil
            local wait_worm = params and params.wait_worm or nil
            local wait_purchases = params and params.wait_purchases or nil
            local synced, wait_err = true, nil
            if wait_coin ~= nil or wait_worm ~= nil or wait_purchases ~= nil then
                synced, wait_err = wait_pred(function()
                    local coin_ok = wait_coin == nil or ClientAdapter.read_coin(store) == wait_coin
                    local worm_ok = wait_worm == nil or ClientAdapter.read_bait_count(store, WORM_BAIT_ID) == wait_worm
                    local purchases_ok = wait_purchases == nil
                        or ClientAdapter.read_shop_purchases(store, goods_number) == wait_purchases
                    return coin_ok and worm_ok and purchases_ok
                end, "wait_reconnect_snapshot_sync", 80, 0.05)
            end
            return {
                synced = synced,
                wait_error = wait_err,
                coin = ClientAdapter.read_coin(store),
                worm = ClientAdapter.read_bait_count(store, WORM_BAIT_ID),
                shop_purchases = ClientAdapter.read_shop_purchases(store, goods_number),
            }
        end,

        ["reconnect.buy_worm"] = function(_ctx, params, runtime_ctx)
            local store = ClientAdapter.get_store(runtime_ctx)
            local services = ClientAdapter.get_services(runtime_ctx)
            if not store or not services then error("CLIENT_NOT_READY") end
            local goods_number = tonumber(params and params.number) or WORM_GOODS_NUMBER
            local coin_before = ClientAdapter.read_coin(store)
            local worm_before = ClientAdapter.read_bait_count(store, WORM_BAIT_ID)
            local purchases_before = ClientAdapter.read_shop_purchases(store, goods_number)
            local seq = services.next_seq()
            services.send_shop({ action = "Buy", number = goods_number, seq = seq })
            local settled, wait_err = wait_pred(function()
                local cur_coin = ClientAdapter.read_coin(store)
                local cur_worm = ClientAdapter.read_bait_count(store, WORM_BAIT_ID)
                local cur_purchases = ClientAdapter.read_shop_purchases(store, goods_number)
                return coin_before ~= nil
                    and cur_coin ~= nil
                    and cur_coin < coin_before
                    and cur_worm > worm_before
                    and cur_purchases > purchases_before
            end, "wait_reconnect_buy", 80, 0.05)
            return {
                settled = settled,
                wait_error = wait_err,
                coin_before = coin_before,
                coin = ClientAdapter.read_coin(store),
                worm_before = worm_before,
                worm = ClientAdapter.read_bait_count(store, WORM_BAIT_ID),
                purchases_before = purchases_before,
                shop_purchases = ClientAdapter.read_shop_purchases(store, goods_number),
                seq = seq,
            }
        end,

        ["reconnect.verify_shop_and_seq"] = function(_ctx, params, runtime_ctx)
            local store = ClientAdapter.get_store(runtime_ctx)
            if not store then error("CLIENT_STORE_NOT_READY") end
            local goods_number = tonumber(params and params.goods_number) or WORM_GOODS_NUMBER
            local expected_purchases = tonumber(params and params.expected_purchases)
            wait_pred(function()
                return ClientAdapter.read_shop_purchases(store, goods_number) == expected_purchases
            end, "wait_shop_purchases_sync", 60, 0.05)

            -- 在隔离的临时 ClientStore 上验证高频覆盖快照乱序 seq 丢弃语义（不污染真实 store）
            local iso_store, iso_writer = ClientStore.new({ initial_now = 100 })
            iso_writer:ingest_event(Protocol.S2C.ItemBarState, {
                seq = 12,
                slots = {},
                coin = 777,
                shopPurchases = { [tostring(goods_number)] = expected_purchases or 1 },
            })
            local stale_accepted = iso_writer:ingest_event(Protocol.S2C.ItemBarState, {
                seq = 11,
                slots = {},
                coin = 0,
                shopPurchases = { [tostring(goods_number)] = 0 },
            })

            return {
                connected = store.connected ~= nil and store.connected:now() == true,
                shop_purchases = ClientAdapter.read_shop_purchases(store, goods_number),
                stale_rejected = stale_accepted == false
                    and iso_store.coin:now() == 777
                    and iso_store.shop:now().purchases[goods_number] == (expected_purchases or 1),
            }
        end,

        ["reconnect.wait_restore"] = function(_ctx, params, runtime_ctx)
            local store = ClientAdapter.get_store(runtime_ctx)
            if not store then error("CLIENT_STORE_NOT_READY") end
            local target_coin = params and params.coin or nil
            local target_worm = params and params.worm or nil
            local synced = wait_pred(function()
                local c_ok = target_coin == nil or ClientAdapter.read_coin(store) == target_coin
                local w_ok = target_worm == nil or ClientAdapter.read_bait_count(store, WORM_BAIT_ID) == target_worm
                return c_ok and w_ok
            end, "wait_reconnect_restore", 80, 0.05)
            return { synced = synced }
        end,
    }
end

return ReconnectShopSeqClient
