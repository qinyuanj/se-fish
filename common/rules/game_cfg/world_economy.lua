-- 商店、兑换链、抽奖、盲盒、摆渡、交互与烧烤装配（由 common/rules/game_cfg.lua 门面调用）。
local M = {}

---@param zones table[]
---@param content_shop table
---@param content_lottery table
---@param content_blindbox table
function M.build(zones, content_shop, content_lottery, content_blindbox)
    local interact = {
        Fisherman = {
            Radius = 5,
            Slack = 0.5,
            BubbleHeight = 3,
            DialogText = '我好饿啊，什么都吃！',
            BaitPrice = { worm = 1 },
        },
        Fishermen = {},
    }

    local shop = {
        Stands = {},
        BubblePreset = 'map://preset/uf5ad80a4c6a40d59b7f6e0eb99a58c0',
        BubbleHeight = 7,
        HintText = '看看有什么可买的',
        Radius = 5,
        Slack = 0.5,
        Pages = content_shop.Pages,
        Goods = {},
        UpgradeKinds = {},
        Catalog = content_shop.Goods,
        Excluded = content_shop.Excluded,
    }
    for i = 1, 7 do
        shop.Stands[i] = { AnchorName = 'Z' .. i .. '_Shop', Level = i }
    end

    for _, row in ipairs(content_shop.Goods) do
        shop.Goods[#shop.Goods + 1] = {
            Number = row.number,
            ItemId = row.itemKey,
            Name = row.itemName,
            Desc = row.description,
            Price = row.price,
            Page = row.page,
            MinStandLevel = row.minStandLevel,
            PurchaseLimit = row.purchaseLimit,
            Upgrade = row.upgrade,
            source = row.source,
        }
        local upgrade = row.upgrade
        if upgrade then
            local kind = shop.UpgradeKinds[upgrade.kind]
            if not kind then
                kind = { Increment = upgrade.increment, MaxLevel = 0, RoundUp = upgrade.roundUp == true, Prices = {} }
                shop.UpgradeKinds[upgrade.kind] = kind
            end
            kind.MaxLevel = math.max(kind.MaxLevel, upgrade.level)
            kind.Prices[upgrade.level] = row.price
        end
    end

    function shop.list_for_page(stand_level, page, includeLocked)
        local rows = {}
        if type(stand_level) ~= 'number' or type(page) ~= 'string' then return rows end
        for _, row in ipairs(shop.Goods) do
            if row.Page == page and (includeLocked or row.MinStandLevel <= stand_level) then
                rows[#rows + 1] = row
            end
        end
        table.sort(rows, function(a, b)
            local a_new = a.MinStandLevel == stand_level and 0 or 1
            local b_new = b.MinStandLevel == stand_level and 0 or 1
            if a_new ~= b_new then return a_new < b_new end
            return a.Number < b.Number
        end)
        return rows
    end

    function shop.damage_scale(kind, level)
        local spec = shop.UpgradeKinds[kind]
        if not spec or not spec.Increment or spec.RoundUp or type(level) ~= 'number' then return nil end
        level = math.max(0, math.min(spec.MaxLevel, math.floor(level)))
        return 1 + spec.Increment * level
    end

    function shop.magazine_size(base, level)
        local spec = shop.UpgradeKinds.magazine
        if type(base) ~= 'number' or base ~= base or not spec then return nil end
        level = math.max(0, math.min(spec.MaxLevel, math.floor(level or 0)))
        return math.ceil(base * (1 + spec.Increment * level))
    end

    local content = {
        Shop = content_shop,
        Lottery = content_lottery,
        Blindbox = content_blindbox,
        Exchanges = {
            { ZoneId = 'fishPond', EliteFish = 'eel', EliteToken = 'eelHead', BossBait = 'duck', BossFish = 'alligatorGar', BossToken = 'garHead', Result = 'shrimpTicket', source = 'GameSpec.md#8.1-鱼塘' },
            { ZoneId = 'shrimpPond', EliteFish = 'fish15Elite', EliteToken = 'item31', BossBait = 'item121', BossFish = 'fish16Boss', BossToken = 'item32', Result = 'item147', source = 'GameSpec.md#8.1-虾池' },
            { ZoneId = 'crabLake', EliteFish = 'fish23Elite', EliteToken = 'item47', BossBait = 'item122', BossFish = 'fish24Boss', BossToken = 'item48', Result = 'item148', source = 'GameSpec.md#8.1-蟹湖' },
            { ZoneId = 'forestIsland', EliteFish = 'fish31Elite', EliteToken = 'item63', BossBait = 'item123', BossFish = 'fish32Boss', BossToken = 'item64', Result = 'item149', source = 'GameSpec.md#8.1-树林岛' },
            { ZoneId = 'beachIsland', EliteFish = 'fish39Elite', EliteToken = 'item79', BossBait = 'item124', BossFish = 'fish40Boss', BossToken = 'item80', Result = 'item150', source = 'GameSpec.md#8.1-沙滩岛' },
            { ZoneId = 'reefIsland', EliteFish = 'fish47Elite', EliteToken = 'item95', BossBait = 'item125', BossFish = 'fish48Boss', BossToken = 'item96', Result = 'item151', source = 'GameSpec.md#8.1-礁石岛' },
            { ZoneId = 'volcanoIsland', EliteFish = 'fish55Elite', EliteToken = 'item111', BossBait = 'item126', BossFish = 'fish56Boss', BossToken = 'item112', Result = 'achievement.final', source = 'GameSpec.md#8.1-火山岛' },
        },
    }

    ---@type table<string, any>
    local lottery = {}
    for key, value in pairs(content_lottery) do lottery[key] = value end
    lottery.Radius = 5
    lottery.Slack = 0.5
    lottery.BubbleHeight = 7
    lottery.BubblePreset = shop.BubblePreset
    lottery.HintText = '极品食物换大奖'
    lottery.RuleHintText = '抽奖规则'
    lottery.ActionCooldownSec = 1
    lottery.SpinSec = 3
    lottery.AxisStopIntervalSec = 0.5
    lottery.AxisOrder = { 'left', 'right', 'middle' }
    lottery.ResultTimeoutSec = 5
    ---@param zone_snapshot table?
    ---@return string[]
    function lottery.machine_anchors(zone_snapshot)
        local names = {}
        local scenes = type(zone_snapshot) == 'table' and (zone_snapshot.Zones or zone_snapshot) or nil
        if not scenes then return names end
        for _, zone in ipairs(zones) do
            ---@cast zone table<string, any>
            local scene = scenes[zone.Id]
            if scene and scene.lottery_name then names[#names + 1] = scene.lottery_name end
        end
        return names
    end

    ---@type table<string, any>
    local blindbox = {}
    for key, value in pairs(content_blindbox) do blindbox[key] = value end
    blindbox.ActionCooldownSec = 1
    blindbox.ResultTimeoutSec = 65
    blindbox.HintText = '盲盒'
    blindbox.FullNoticeText = '道具栏和背包已满：抽中的物品将落在面前地上，其他玩家可拾取'
    blindbox.UnavailableText = '盲盒暂未开放，请稍后再试'

    local ferry = { Routes = {} }
    local ferryLegGeometry = { BoatRange = 6, Radius = 5, Slack = 0.5, BubbleHeight = 6 }
    local returnPrices = { 10, 30, 90, 270, 810, 2430 }
    for index = 1, 6 do
        local from = assert(zones[index])
        local to = assert(zones[index + 1])
        local exchange = assert(content.Exchanges[index])
        ---@type table<string, any>
        local outbound = { AnchorName = 'Z' .. index .. '_FerryOut',
            Ticket = exchange.Result, CountdownSec = 5, Zone = to.Id }
        ---@type table<string, any>
        local back = { AnchorName = 'Z' .. (index + 1) .. '_FerryReturn',
            Price = returnPrices[index], Zone = from.Id }
        for key, value in pairs(ferryLegGeometry) do outbound[key], back[key] = value, value end
        ferry.Routes[index] = { Id = from.Id .. '>' .. to.Id,
            FromZoneId = from.Id, ToZoneId = to.Id, Outbound = outbound, Return = back }
    end
    ferry.HomeZone = assert(zones[1]).Id
    ferry.Outbound = ferry.Routes[1].Outbound
    ferry.Return = ferry.Routes[1].Return
    function ferry.route(route_id)
        if type(route_id) ~= 'string' then return nil end
        for _, route in ipairs(ferry.Routes) do
            if route.Id == route_id then return route end
        end
    end

    for index, chain in ipairs(content.Exchanges) do
        local zone = assert(zones[index])
        local fishermanName = 'Z' .. index .. '_Fisherman'
        interact.Fishermen[index] = {
            ZoneId = zone.Id, AnchorNames = { fishermanName },
            ModelName = index == 1 and 'FishermanModel' or ('Z' .. index .. '_FishermanModel'),
            Exchange = { [chain.EliteToken] = chain.BossBait, [chain.BossToken] = chain.Result }, Chain = index,
        }
    end

    local grill = {
        Radius = 2, Slack = 0.5, BubbleHeight = 2.5, RiseSec = 2, HoldSec = 0.5, FallSec = 2,
        MaxRate = 1.5, BurnSec = 4.5, BurnDamage = 30, BurnRadius = 3, BubbleText = '烧烤',
        NoFishText = '你没有可烤的鱼', BurntText = '你的鱼烤糊了！', CookedPrefix = '烤',
        TokenWarnText = '信物烤制后将失去兑换和抽奖资格，再次点击确认烤制',
        FullText = '背包已满，烤好的鱼先留在烤炉上', TakeoutText = '取出',
        source = '策划案--渔力全开.docx#烧烤',
        Points = {},
    }
    for index = 3, #zones do
        grill.Points[#grill.Points + 1] = {
            ZoneId = zones[index].Id, AnchorName = 'Z' .. index .. '_Grill',
        }
    end

    return {
        Interact = interact,
        Shop = shop,
        Content = content,
        Lottery = lottery,
        Blindbox = blindbox,
        Ferry = ferry,
        Grill = grill,
    }
end

return M
