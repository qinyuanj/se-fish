-- 钓场商店 CRAP 拆分（slice-28）的行为测试：沿用真 ServerRuntime + 假交互点距离的夹具，
-- 逐条驱动 purchase_limited / settle_item / settle_upgrade / settle_purchase / grant_reason /
-- valid_action / valid_request_head / valid_seq / missing_buy_payload / read_shop_request /
-- apply_commit / after_commit 的各个分支。

local GameCfg = require('common.game_cfg')
local Host = require('tests.support.shop_feed_host')

describe("钓场商店 CRAP 拆分行为（slice-28）", function()
    local ctx

    before_each(function()
        ctx = { seq = 0, savedDebug = GameCfg.Debug, savedShop = GameCfg.Shop }
    end)

    after_each(function()
        if ctx.host then ctx.host:shutdown() end
        GameCfg.Shop = ctx.savedShop
    end)

    -- 每例独立起一次宿主：quest 钩子必须在构造期注入。
    local function boot(options)
        ctx.host = Host.start(options)
        GameCfg.Debug = { Enabled = true, InitialGrants = ctx.savedDebug.InitialGrants }
        ctx.me, ctx.data = ctx.host:join(1, GameCfg.Shop.Stands[1].AnchorName)
        ctx.replies = ctx.host.results[1].ShopResult
        return ctx
    end

    local function send(payload)
        local reply = ctx.host:send(ctx.me, 'ShopAction', payload)
        return reply and reply.ok or false
    end

    local function buy(item_id, extra)
        ctx.seq = ctx.seq + 1
        local payload = { action = 'Buy', itemId = item_id, seq = ctx.seq }
        for k, v in pairs(extra or {}) do payload[k] = v end
        return send(payload)
    end

    local function buy_number(number, extra)
        ctx.seq = ctx.seq + 1
        local payload = { action = 'Buy', number = number, seq = ctx.seq }
        for k, v in pairs(extra or {}) do payload[k] = v end
        return send(payload)
    end

    local function last_reason()
        local last = ctx.replies[#ctx.replies]
        return last and last.reason
    end

    it("道具行与升级行成功结算：扣钱、发货、推库存、限购与余额不足", function()
        boot()
        ctx.data:AddCoin(1000, nil, 'test')
        local synced = ctx.host.sync_counts and ctx.host.sync_counts[1] or 0
        -- 道具行：CanGrant 通过 → SpendCoin → GrantItem → NotePurchase
        assert.is_true(buy('starterRod'))
        assert.is_true(buy_number(13))
        assert.same(synced + 2, ctx.host.sync_counts[1])
        assert.same(994 and 1000 - 5 - 1, ctx.data.data.FishCoin)
        assert.same('starterRod', ctx.data:GetItemBarSnapshot().slots[2].itemId)
        -- 升级行：CanShopUpgrade 通过 → 套用升级
        assert.is_true(buy_number(51))
        assert.same(1, ctx.data:shop_upgrade_level('melee'))
        assert.same(944, ctx.data.data.FishCoin)
        -- 同一行再买：purchase_limited 直接挡下，钱与等级都不动
        assert.is_false(buy_number(51))
        assert.same('limit', last_reason())
        assert.same(944, ctx.data.data.FishCoin)
        assert.same(1, ctx.data:shop_upgrade_level('melee'))
    end)

    it("金币不够时升级行与道具行都回 coin 且不落地", function()
        boot()
        ctx.data:AddCoin(4, nil, 'test')
        -- 升级行：CanShopUpgrade 已通过，SpendCoin 拒绝
        assert.is_false(buy_number(51))
        assert.same('coin', last_reason())
        assert.same(0, ctx.data:shop_upgrade_level('melee'))
        assert.same(4, ctx.data.data.FishCoin)
        -- 道具行：同为 SpendCoin 拒绝
        assert.is_false(buy('starterRod'))
        assert.same('coin', last_reason())
        assert.same(4, ctx.data.data.FishCoin)
        assert.is_nil(ctx.data:GetItemBarSnapshot().slots[2])
    end)

    it("背包满时道具行回 full 且不扣钱，蚯蚓仍可买", function()
        boot()
        ctx.data:AddCoin(20, nil, 'test')
        for _ = 1, 7 do ctx.data:AddItem('carp', 1) end
        assert.is_false(buy('starterRod'))
        assert.same('full', last_reason())
        assert.same(20, ctx.data.data.FishCoin)
        assert.is_true(buy('worm'))
        assert.same(19, ctx.data.data.FishCoin)
    end)

    it("越级升级行回 level，旧 UpgradeStorage 通道逐级扩容并计入限购", function()
        boot()
        -- 7 级摊位才上架高级升级行
        GameCfg.Shop = setmetatable({ Stands = { { AnchorName = 'Z7_Shop', Level = 7 } } },
            { __index = ctx.savedShop })
        ctx.me.Character.Position.x = ctx.host.anchors.Z7_Shop.Position.x
        ctx.data:AddCoin(10000, nil, 'test')
        -- 0 级时直接买近战 2 级行：CanShopUpgrade 回 level
        assert.is_false(buy_number(50))
        assert.same('level', last_reason())
        assert.same(10000, ctx.data.data.FishCoin)
        -- 旧通道：valid_action 第二支 + UpgradeStorage 结算
        ctx.seq = ctx.seq + 1
        assert.is_true(send({ action = 'UpgradeStorage', seq = ctx.seq }))
        assert.same(1, ctx.data.data.upgrade_level)
        -- 级别回滚后同一条行仍计 1/1：purchase_limited 回 limit
        ctx.data.data.upgrade_level = 0
        ctx.seq = ctx.seq + 1
        assert.is_false(send({ action = 'UpgradeStorage', seq = ctx.seq }))
        assert.same('limit', last_reason())
    end)

    it("非法载荷、动作、序号与缺字段都不回包也不扣钱", function()
        boot()
        ctx.data:AddCoin(100, nil, 'test')
        -- 载荷非表：valid_request_head 第三支
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', 'nope'))
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', nil))
        -- 动作不在白名单：valid_action 两支都返回假
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', { action = 'Nope', seq = 1 }))
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', {}))
        -- 序号非法：非数字 / 小数 / 小于 1 / 超过上限
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', { action = 'Buy', number = 13, seq = 'x' }))
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', { action = 'Buy', number = 13, seq = 1.5 }))
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', { action = 'Buy', number = 13, seq = 0 }))
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', { action = 'Buy', number = 13, seq = 2147483648 }))
        -- Buy 既没 number 也没 itemId：missing_buy_payload 回真
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', { action = 'Buy', seq = 1 }))
        -- number 非整数
        assert.is_nil(ctx.host:send(ctx.me, 'ShopAction', { action = 'Buy', number = 1.5, seq = 1 }))
        assert.same(100, ctx.data.data.FishCoin)
        assert.same(0, #ctx.replies)
        -- 合法请求照常结算，说明上面的拒绝都发生在校验层
        assert.is_true(buy_number(13))
        assert.same(99, ctx.data.data.FishCoin)
    end)

    it("同一 seq 重放只结算一次，带 operation 的载荷走回放", function()
        boot()
        ctx.data:AddCoin(100, nil, 'test')
        local payload = { action = 'Buy', number = 13, seq = 1 }
        assert.is_true(send(payload))
        assert.same(99, ctx.data.data.FishCoin)
        -- 同一 seq 再来一次：read_shop_request 通过，take_operation 判重放不结算
        local replayed = ctx.host:send(ctx.me, 'ShopAction',
            { action = 'Buy', number = 13, seq = 1 })
        assert.is_true(replayed.ok)
        assert.same(99, ctx.data.data.FishCoin)
        assert.is_true(#ctx.replies >= 2)
    end)
end)
