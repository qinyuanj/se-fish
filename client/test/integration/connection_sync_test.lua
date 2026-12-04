-- M4-D / M4-E 客户端 Studio 运行时连接态、同步横幅、意图拦截与有序序号集成套件。
local RunService = game:GetService("RunService") ---@type any
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return {}
end

local Framework = require("common.test.framework")
local Fixtures = require("common.test.fixtures")
local Protocol = require("common.rules.protocol")
local ClientStore = require("client.store.client_store")
local ClientHostAdapter = require("client.host.host_adapter")
local RootView = require("client.views.root_view")
local MainHudVitalsView = require("client.views.main_hud_vitals_view")
local ClientAdapter = require("client.test.utility.client_adapter")

local ConnectionSyncTest = {}
local SUITE_ID = "connection_sync"

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

local function make_signal()
    local list = {}
    return {
        Connect = function(_, fn)
            local entry = { fn = fn, active = true }
            list[#list + 1] = entry
            return {
                Disconnect = function()
                    if not entry.active then return end
                    entry.active = false
                end,
            }
        end,
        Fire = function(_, ...)
            for _, entry in ipairs(list) do
                if entry.active then entry.fn(...) end
            end
        end,
    }
end

local function make_mock_ui_root()
    local nodes = {}
    local destroying = make_signal()
    local root = {
        Name = "MockUIRoot",
        Size = { x = 1920, y = 1080 },
        Destroying = destroying,
        FindFirstChild = function(_, name)
            return nodes[name]
        end,
    }
    local function create_node(kind, props)
        props = props or {}
        local node = {
            Kind = kind,
            Name = props.Name,
            Parent = props.Parent,
            Visible = props.Visible ~= false,
            Text = props.Text or "",
            Position = props.Position,
            Size = props.Size,
            Destroyed = false,
            Destroying = make_signal(),
            Destroy = function(self)
                if self.Destroyed then return end
                self.Destroyed = true
                self.Destroying:Fire()
            end,
        }
        for k, v in pairs(props) do
            if node[k] == nil then node[k] = v end
        end
        if node.Name then nodes[node.Name] = node end
        return node
    end
    return root, create_node, nodes
end

local function make_mock_remote()
    local channels, sent = {}, {}
    local function get_re(name)
        if not channels[name] then
            channels[name] = {
                OnClientEvent = make_signal(),
                FireServer = function(_, payload)
                    sent[#sent + 1] = { channel = name, payload = payload }
                end,
            }
        end
        return channels[name]
    end
    return { get_re = function(_, name) return get_re(name) end }, channels, sent
end

---@return integer
function ConnectionSyncTest.CaseCountForTest()
    ensure_studio()
    return 6
end

---@param ctx table
---@param runtime_ctx table
function ConnectionSyncTest.RunForTest(ctx, runtime_ctx)
    ensure_studio()
    local restore_ctx = runtime_ctx.context

    Framework.CaseForTest(ctx, SUITE_ID, "live_client_connected_and_banner_hidden", "在线客户端已就绪且同步横幅隐藏", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local store = ClientAdapter.get_store(restore_ctx)
        local ui_root = ClientAdapter.get_ui_root(restore_ctx)
        fx:AssertForTest("store_connected_ready", "在线 Store.connected 为 true", store ~= nil and store.connected ~= nil and store.connected:now() == true)
        if ui_root and type(ui_root.FindFirstChild) == "function" then
            local ok_find, banner = pcall(function() return ui_root:FindFirstChild("LabelSyncingBanner", true) end) -- 探测同步横幅节点
            fx:AssertForTest("live_banner_exists", "真实 UI 树存在 LabelSyncingBanner", ok_find and banner ~= nil)
            if ok_find and banner ~= nil then
                fx:AssertForTest("live_banner_hidden", "就绪后 LabelSyncingBanner 隐藏", banner.Visible == false)
            end
        end
    end, { scope = "live_connected_banner" })

    Framework.CaseForTest(ctx, SUITE_ID, "disconnected_banner_and_intent_block", "首包到达前展示同步横幅并拦截意图发包", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local store, writer = ClientStore.new({ initial_now = 100 })
        local remote, _, sent = make_mock_remote()
        local services = ClientHostAdapter.new({ store = store, store_writer = writer, remote = remote })
        local ui_root, create_node, nodes = make_mock_ui_root()
        local view = RootView.mount(ui_root, store, {
            create_node = create_node,
            services = { get_device_resolution = function() return { x = 1920, y = 1080 } end },
            hud = { MainHudVitalsView.spec() },
        })
        fx:OwnForTest("dispose_sync_view", function()
            view:dispose()
            return true
        end)

        fx:AssertForTest("initial_disconnected", "初始 connected 为 false", store.connected:now() == false)
        fx:AssertForTest("banner_visible", "同步横幅可见", nodes.LabelSyncingBanner ~= nil and nodes.LabelSyncingBanner.Visible == true)
        fx:AssertEqualForTest("banner_text", "同步横幅文案正确", nodes.LabelSyncingBanner and nodes.LabelSyncingBanner.Text, "正在同步玩家数据…")

        -- 离散通知不得误置 connected
        writer:ingest_event(Protocol.S2C.DamageNotice, { amount = 10 })
        writer:ingest_event(Protocol.S2C.ShopResult, { ok = true, number = 13, count = 1, coinAfter = 90 })
        fx:AssertForTest("discrete_keeps_disconnected", "离散通知不置 connected", store.connected:now() == false)

        -- 意图包被拦截并弹出提示，只读拉取放行
        services.send_shop({ action = "Buy", number = 13, seq = 1 })
        services.send_item_bar({ action = "SelectSlot", value = 1 })
        local undo_blocked = services.undo_discard({ drop_id = 42 })
        fx:AssertForTest("undo_discard_blocked_when_disconnected", "未同步前 undo_discard 返回 false", undo_blocked == false)
        fx:AssertEqualForTest("intent_blocked", "未同步前拦截意图发包", #sent, 0)
        local msg = store.message:now()
        fx:AssertEqualForTest("sync_notice", "拦截后展示同步提示", msg and msg.text, "数据同步中，请稍候")

        services.request_initial_sync()
        fx:AssertForTest("readonly_allowed", "只读初始同步放行", #sent >= 1 and sent[1].channel == Protocol.C2S.RequestItemBar)
    end, { scope = "disconnected_intent_block" })

    Framework.CaseForTest(ctx, SUITE_ID, "snapshot_unlocks_and_relay_resets", "首包快照解锁并经 OnRelay 复位同步态", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local store, writer = ClientStore.new({ initial_now = 100 })
        local remote, channels, sent = make_mock_remote()
        local relay_sig = make_signal()
        local binding = writer:bind_host({
            get_re = function(name) return remote:get_re(name) end,
            get_local_player = function() return { UserId = 1, OnRelay = relay_sig } end,
            get_player_relay_signal = function(p) return p.OnRelay end,
        })
        fx:OwnForTest("dispose_binding", function()
            binding:dispose()
            return true
        end)

        local services = ClientHostAdapter.new({ store = store, store_writer = writer, remote = remote })
        local ui_root, create_node, nodes = make_mock_ui_root()
        local view = RootView.mount(ui_root, store, {
            create_node = create_node,
            services = { get_device_resolution = function() return { x = 1920, y = 1080 } end },
            hud = { MainHudVitalsView.spec() },
        })
        fx:OwnForTest("dispose_relay_view", function()
            view:dispose()
            return true
        end)

        channels[Protocol.S2C.ItemBarState].OnClientEvent:Fire({ seq = 1, slots = {}, coin = 50 })
        fx:AssertForTest("connected_after_snapshot", "首包快照后 connected 为 true", store.connected:now() == true)
        fx:AssertForTest("banner_hidden_after_snapshot", "首包后横幅隐藏", nodes.LabelSyncingBanner.Visible == false)
        services.send_shop({ action = "Buy", number = 13, seq = 1 })
        fx:AssertEqualForTest("intent_allowed_after_snapshot", "就绪后意图发包放行", #sent, 1)

        relay_sig:Fire()
        fx:AssertForTest("disconnected_after_relay", "OnRelay 触发复位 connected 为 false", store.connected:now() == false)
        fx:AssertForTest("banner_reshown_after_relay", "OnRelay 后横幅重新展示", nodes.LabelSyncingBanner.Visible == true)
        fx:AssertEqualForTest("relay_requests_item_bar", "OnRelay 主动发包 RequestItemBar", sent[#sent].channel, Protocol.C2S.RequestItemBar)
    end, { scope = "snapshot_and_relay_reset" })

    Framework.CaseForTest(ctx, SUITE_ID, "shop_overwrite_and_ordered_seq", "商店权威覆盖写入与高频快照乱序 seq 丢弃", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local store, writer = ClientStore.new({ initial_now = 100 })
        fx:AssertForTest("item_bar_seq_10", "接受 seq=10 的 ItemBarState", writer:ingest_event(Protocol.S2C.ItemBarState, {
            seq = 10,
            slots = {},
            coin = 200,
            upgrade_level = 2,
            shopPurchases = { ["33"] = 3, ["13"] = 5 },
            shopUpgrades = { melee = 2, ranged = 1 },
        }))
        local shop = store.shop:now()
        fx:AssertEqualForTest("shop_key_normalized", "字符串编号键归一化为数字键", shop.purchases[33], 3)
        fx:AssertEqualForTest("shop_limit_synced", "限购次数权威对齐", shop.purchases[13], 5)
        fx:AssertEqualForTest("shop_upgrades_synced", "商店强化等级权威对齐", shop.upgrade_levels.melee, 2)
        fx:AssertEqualForTest("shop_storage_level_synced", "扩容等级对齐", shop.upgrade_level, 2)

        local stale_ok = writer:ingest_event(Protocol.S2C.ItemBarState, {
            seq = 9,
            slots = {},
            coin = 1,
            shopPurchases = { ["33"] = 0 },
            shopUpgrades = { melee = 0 },
        })
        fx:AssertForTest("stale_item_bar_rejected", "乱序旧 seq=9 被丢弃", stale_ok == false)
        fx:AssertEqualForTest("coin_not_reverted", "旧包未回退金币", store.coin:now(), 200)
        fx:AssertEqualForTest("shop_not_reverted", "旧包未回退商店购买记录", store.shop:now().purchases[33], 3)

        fx:AssertForTest("survival_seq_5", "SurvivalState seq=5 写入", writer:ingest_event(Protocol.S2C.SurvivalState, { seq = 5, phase = "downed", endsAt = 120 }))
        fx:AssertForTest("survival_stale_rejected", "SurvivalState 旧 seq=4 丢弃", writer:ingest_event(Protocol.S2C.SurvivalState, { seq = 4, phase = "alive" }) == false)
        fx:AssertEqualForTest("survival_kept", "SurvivalState 保持 downed", store.survival:now().phase, "downed")
    end, { scope = "shop_overwrite_and_ordered_seq" })

    Framework.CaseForTest(ctx, SUITE_ID, "cross_channel_newer_item_bar_blocks_stale_shop_result", "先到新 ItemBarState 时滞后 ShopResult 不得回退商店与金币", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local store, writer = ClientStore.new({ initial_now = 100 })
        fx:AssertForTest("newer_item_bar_accepted", "先到 seq=12 ItemBarState 落账", writer:ingest_event(Protocol.S2C.ItemBarState, {
            seq = 12,
            slots = {},
            coin = 480,
            shopPurchases = { ["13"] = 4 },
        }))
        fx:AssertForTest("stale_shop_result_ingested", "滞后 itemBarSeq=11 ShopResult 入站不报错", writer:ingest_event(Protocol.S2C.ShopResult, {
            ok = true,
            itemBarSeq = 11,
            number = "13",
            coinAfter = 490,
            purchaseTotal = 3,
        }))
        local shop = store.shop:now()
        fx:AssertEqualForTest("purchases_kept_at_4", "商店限购保持新快照 4", shop.purchases[13], 4)
        fx:AssertForTest("no_string_key_13", "未产生字符串键 '13'", shop.purchases["13"] == nil)
        fx:AssertEqualForTest("coin_kept_at_480", "金币保持新快照 480", store.coin:now(), 480)

        -- 无 itemBarSeq（重放或旧桩）但 purchaseTotal 低于已落账值时同样不回退
        fx:AssertForTest("nil_seq_stale_purchase_total", "无 itemBarSeq 的旧 purchaseTotal 回包入站不报错", writer:ingest_event(Protocol.S2C.ShopResult, {
            ok = true,
            number = "13",
            coinAfter = 495,
            purchaseTotal = 2,
        }))
        fx:AssertEqualForTest("purchases_still_4_after_nil_seq", "无 itemBarSeq 旧 purchaseTotal 未回退限购", store.shop:now().purchases[13], 4)
        fx:AssertEqualForTest("coin_still_480_after_nil_seq", "无 itemBarSeq 旧 purchaseTotal 未回退金币", store.coin:now(), 480)
    end, { scope = "cross_channel_newer_item_bar_blocks_stale_shop_result" })

    Framework.CaseForTest(ctx, SUITE_ID, "cross_channel_newer_shop_result_blocks_stale_item_bar", "先到新 ShopResult 时旧 ItemBarState 不得回退商店与金币", function()
        local fx = Fixtures.NewForTest(ctx, { scope = "case" })
        local store, writer = ClientStore.new({ initial_now = 100 })
        fx:AssertForTest("newer_shop_result_accepted", "先到 itemBarSeq=12 ShopResult 落账", writer:ingest_event(Protocol.S2C.ShopResult, {
            ok = true,
            itemBarSeq = 12,
            number = "13",
            coinAfter = 480,
            purchaseTotal = 4,
        }))
        fx:AssertEqualForTest("shop_key_normalized_after_result", "字符串 number='13' 归一化为数字键 13", store.shop:now().purchases[13], 4)
        fx:AssertForTest("shop_no_string_key_after_result", "ShopResult 未写入字符串键 '13'", store.shop:now().purchases["13"] == nil)

        fx:AssertForTest("stale_item_bar_arrives", "买前旧 seq=11 ItemBarState 晚到", writer:ingest_event(Protocol.S2C.ItemBarState, {
            seq = 11,
            slots = {},
            coin = 500,
            shopPurchases = { ["13"] = 2 },
        }))
        local shop = store.shop:now()
        fx:AssertEqualForTest("purchases_not_reverted_by_item_bar", "旧 ItemBarState 未回退 purchases[13]", shop.purchases[13], 4)
        fx:AssertForTest("no_string_key_after_stale_bar", "旧 ItemBarState 未写入字符串键 '13'", shop.purchases["13"] == nil)
        fx:AssertEqualForTest("coin_not_reverted_by_item_bar", "旧 ItemBarState 未回退金币", store.coin:now(), 480)

        -- 服务端连购对齐序列：ShopResult#2 (itemBarSeq=2) 先于 ItemBarState#1 (seq=1) 到达 ClientStore 不发生回退
        local seq2_store, seq2_writer = ClientStore.new({ initial_now = 100 })
        fx:AssertForTest("shop_result_2_first", "ShopResult#2 (itemBarSeq=2) 先到达", seq2_writer:ingest_event(Protocol.S2C.ShopResult, {
            ok = true,
            itemBarSeq = 2,
            number = "13",
            coinAfter = 48,
            purchaseTotal = 2,
        }))
        fx:AssertForTest("item_bar_1_late", "ItemBarState#1 (seq=1) 后到达", seq2_writer:ingest_event(Protocol.S2C.ItemBarState, {
            seq = 1,
            slots = {},
            coin = 49,
            shopPurchases = { ["13"] = 1 },
        }))
        fx:AssertEqualForTest("seq2_coin_kept", "ShopResult#2 先行下金币保持 48", seq2_store.coin:now(), 48)
        fx:AssertEqualForTest("seq2_purchases_kept", "ShopResult#2 先行下限购保持 2", seq2_store.shop:now().purchases[13], 2)
    end, { scope = "cross_channel_newer_shop_result_blocks_stale_item_bar" })
end

return ConnectionSyncTest
