-- 官方购买无订单 ID，也没有取消/失败事件，且禁止用 UserId+goodsId 自行防重。
-- 本地适配器只能关联 pending flow 并超时兜底；跨会话防重、补发与对账依赖真实平台能力。
local M = {}

---@param adrenaline_item_id string
function M.build(adrenaline_item_id)
    local platform = {
        BeanCurrency = '金豆',
        FlowTimeoutSec = 60,
        ActionCooldownSec = 1,
        Goods = {
            blindboxSingle = { beans = 10, name = '盲盒单抽' },
            blindboxTen = { beans = 90, name = '盲盒十连' },
            reviveFull = { beans = 5, name = '满血复活' },
            adrenaline1 = { beans = 1, count = 1, name = '肾上腺素', itemId = adrenaline_item_id },
            adrenaline5 = { beans = 4, count = 5, name = '肾上腺素×5', itemId = adrenaline_item_id },
        },
        Ads = {
            revive = { name = '广告满血复活' },
        },
        UnavailableText = '平台功能暂不可用，请稍后再试',
        Share = { Enabled = false, UnavailableText = '分享功能暂未开放' },
        NotOpenText = '占位支付与广告通道未开放，请稍后再试',
        ReasonText = {
            busy = '已有一笔平台购买正在处理，请稍候',
            cancel = '已取消购买',
            fail = '购买未完成，请查看平台订单状态',
            timeout = '平台未响应，本次购买已结束',
            pending = '存档同步中，请稍后再试',
            ['not_open'] = '占位支付与广告通道未开放，请稍后再试',
        },
        OfferTitle = '购买肾上腺素',
        TestDriverTitle = '测试支付（仅调试构建）',
    }

    platform.Placeholder = {
        Enabled = true,
        AllowInPublish = false,
        Label = '占位支付通道',
        Notice = '占位支付通道：不发放真实付费权益',
        Goods = {
            blindboxSingle = 'placeholder.goods.blindbox.single',
            blindboxTen = 'placeholder.goods.blindbox.ten',
            reviveFull = 'placeholder.goods.revive.full',
            adrenaline1 = 'placeholder.goods.adrenaline.single',
            adrenaline5 = 'placeholder.goods.adrenaline.five',
        },
        Ads = {
            revive = 'placeholder.ad.revive',
        },
        AdsLabel = '占位广告通道',
        AdsNotice = '占位广告通道：不发放真实付费权益',
        CoinGrantText = '到账 %d%s（%s）',
        CoinPage = {
            Unit = '元',
            CoinPerUnit = 100,
            Offers = {
                { key = 'coinPouch', goodsId = 'placeholder.goods.coin.pouch', name = '金币小袋', price = 6 },
                { key = 'coinBag', goodsId = 'placeholder.goods.coin.bag', name = '金币大袋', price = 30 },
            },
        },
    }

    return platform
end

return M
