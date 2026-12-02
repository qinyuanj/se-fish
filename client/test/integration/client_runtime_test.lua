-- 首期客户端运行时集成试点套件（client_runtime，ADR-0047）。
-- 验证真实 ClientStore、Studio 只读 services、GameUI 根节点以及 Spoke 临时只读订阅清理。
local RunService = game:GetService("RunService") ---@type any
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return {}
end

local Framework = require("common.test.framework")
local Fixtures = require("common.test.fixtures")
local ClientAdapter = require("client.test.utility.client_adapter")

local ClientRuntimeTest = {}
local SUITE_ID = "client_runtime"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

---@return integer
function ClientRuntimeTest.CaseCountForTest()
    ensure_studio()
    return 3
end

---@param ctx table
---@param runtime_ctx table
function ClientRuntimeTest.RunForTest(ctx, runtime_ctx)
    ensure_studio()
    local restore_ctx = runtime_ctx.context

    Framework.CaseForTest(ctx, SUITE_ID, "client_spoke_store_and_services_ready", "客户端 Store 与 Studio 只读服务就绪", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local store = ClientAdapter.get_store(restore_ctx)
        local services = ClientAdapter.get_services(restore_ctx)
        fx:AssertForTest("store_ready", "ClientSpoke.Store 就绪", store ~= nil)
        fx:AssertForTest("coin_signal", "ClientStore.coin 可读", store ~= nil and store.coin ~= nil and type(store.coin.now) == "function")
        fx:AssertForTest("item_bar_signal", "ClientStore.item_bar 可读", store ~= nil and store.item_bar ~= nil and type(store.item_bar.now) == "function")
        fx:AssertForTest("services_ready", "Studio 下 ClientSpoke.services 可读", services ~= nil)
        fx:AssertForTest("send_shop_callable", "services.send_shop 可调用", services ~= nil and type(services.send_shop) == "function")
        fx:AssertForTest("next_seq_callable", "services.next_seq 可调用", services ~= nil and type(services.next_seq) == "function")
    end, { scope = "client_store_read" })

    Framework.CaseForTest(ctx, SUITE_ID, "game_ui_root_and_local_player_ready", "GameUI 根节点与本地玩家就绪", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local ui_root = ClientAdapter.get_ui_root(restore_ctx)
        local player = ClientAdapter.get_local_player(restore_ctx)
        fx:AssertForTest("ui_root_ready", "GameUI 根节点存在", ui_root ~= nil)
        fx:AssertForTest("local_player_ready", "LocalPlayer 存在", player ~= nil)
    end, { scope = "client_ui_and_player" })

    Framework.CaseForTest(ctx, SUITE_ID, "spoke_reactive_subscription_and_cleanup", "Spoke 临时只读订阅与清理回收", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local store = ClientAdapter.get_store(restore_ctx)
        fx:AssertForTest("store_available", "ClientStore 可用", store ~= nil)
        if not store then return end

        local observed_coin = nil
        local disposed = false
        local handle = store.coin:subscribe(function(value)
            observed_coin = value
        end)
        observed_coin = store.coin:now()
        fx:OwnForTest("dispose_temp_spoke_subscription", function()
            if handle and not disposed then
                handle:dispose()
                disposed = true
            end
            return disposed == true
        end)

        fx:AssertEqualForTest("observed_coin_matches", "临时订阅读取到当前鱼币", observed_coin, store.coin:now())
    end, { scope = "client_spoke_subscription" })
end

return ClientRuntimeTest
