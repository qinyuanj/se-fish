local GameCfg = {}
local ContentItems = require('common.cfg.items')
local ContentFish = require('common.cfg.fish')
local ContentShop = require('common.cfg.shop')
local ContentLottery = require('common.cfg.lottery')
local ContentBlindbox = require('common.cfg.blindbox')
local ContentPlatform = require('common.cfg.platform')
local ContentCasting = require('common.cfg.casting')
local ContentAbility = require('common.cfg.ability')
local FishCatch = require('common.rules.fish_catch')
local PlaceholderAssets = require('common.cfg.placeholder_assets')

GameCfg.Zones = {
    { Id = 'fishPond', Name = '鱼塘', WaterId = 'fishPond.water', BaitItemId = 'worm', source = '钓鱼表!R2' },
    { Id = 'shrimpPond', Name = '虾池', WaterId = 'shrimpPond.water', BaitItemId = 'sausage', source = '钓鱼表!R16' },
    { Id = 'crabLake', Name = '蟹湖', WaterId = 'crabLake.water', BaitItemId = 'item115', source = '钓鱼表!R30' },
    { Id = 'forestIsland', Name = '树林岛', WaterId = 'forestIsland.water', BaitItemId = 'item116', source = '钓鱼表!R44' },
    { Id = 'beachIsland', Name = '沙滩岛', WaterId = 'beachIsland.water', BaitItemId = 'item117', source = '钓鱼表!R58' },
    { Id = 'reefIsland', Name = '礁石岛', WaterId = 'reefIsland.water', BaitItemId = 'item118', source = '钓鱼表!R72' },
    { Id = 'volcanoIsland', Name = '火山岛', WaterId = 'volcanoIsland.water', BaitItemId = 'item119', source = '钓鱼表!R86' },
}

-- 按钓鱼区 Id 从只读 zone_snapshot 取该区的场景几何表。
--- 取分区场景表：从只读 zone_snapshot 按 zone_id 索引；未传快照时返回 nil。
---@param zone_id string?
---@param zone_snapshot table?
---@return table? scene
function GameCfg.zone_scene(zone_id, zone_snapshot)
    if type(zone_id) ~= 'string' or type(zone_snapshot) ~= 'table' then return nil end
    local scenes = zone_snapshot.Zones or zone_snapshot
    return scenes[zone_id]
end

-- 状态效果默认时长：weak 走生存配置，其余走技能状态表。modifier_leaf 与 player_effects 共用这一份口径。
---@param kind string
---@return number
function GameCfg.status_duration(kind)
    if kind == "weak" then
        return GameCfg.Survival.WeakSec
    end
    local effect = GameCfg.Ability.StatusEffects and GameCfg.Ability.StatusEffects[kind]
    return effect and effect.DurationSec or 0
end


GameCfg.InteractionBubble = {
    Width = 220,
    Height = 84,
    FontSize = 40,
    Gap = 20,
    Image = 'official://image/11017',
    BackgroundColor = { 35, 57, 78, 245 },
}

GameCfg.Items = {
    ContainerId = { ItemBar = 'itemBar', Backpack = 'backpack', Bait = 'bait' },
    ItemBarSlots = 8,
    InitialItemBarSlots = 2,
    InitialBackpackSlots = 5,
    BackpackSlotsPerUpgrade = 5,
    MaxBackpackSlots = 40,
    UpgradePrices = { 100, 200, 400, 800, 1600, 3200 },
    Id = { Tilapia = 'tilapia', Carp = 'carp', KnifeFish = 'knifeFish', Bass = 'bass', Catfish = 'catfish', Goldfish = 'goldfish', Worm = 'worm', Sausage = 'sausage', StarterRod = 'starterRod',
        Shrimp = 'shrimp', RiverShrimp = 'riverShrimp', Crayfish = 'crayfish', BostonLobster = 'bostonLobster', AussieLobster = 'aussieLobster', MilkLobster = 'milkLobster',
        RareShrimp = 'rareShrimp', RareRiverShrimp = 'rareRiverShrimp', RareCrayfish = 'rareCrayfish',
        RareBostonLobster = 'rareBostonLobster', RareAussieLobster = 'rareAussieLobster', RareMilkLobster = 'rareMilkLobster',
        EelMeat = 'eelMeat', EelHead = 'eelHead', GarMeat = 'garMeat', GarHead = 'garHead', Duck = 'duck', ShrimpTicket = 'shrimpTicket',
        ShrimpRod = 'shrimpRod', CrabRod = 'crabRod', NormalRod = 'normalRod', ProRod = 'proRod', AirforceRod = 'airforceRod', UnscientificRod = 'unscientificRod' },
    ActionCooldownSec = 0.12,
    PotionLimits = { item167 = 20, item168 = 10 },
    RodVisual = PlaceholderAssets.Categories['鱼竿'],
    Definitions = ContentItems.Definitions,
    SourceIdMap = ContentItems.SourceIdMap,
}
GameCfg.Vitals = {
    HeldDamage = { ItemId = 'item126', DamagePerSec = 1 },
    MaxHealth = 300,
    MaxHunger = 300,
    HungerPerSec = 1,
    StarveDamagePerSec = 5,
    MaxCatchUpSec = 5,
    ReviveDelaySec = 5,
    ReviveGraceSec = 2,
    FlashPeriodSec = 0.5,
    WarnIntervalSec = 5,
    WarnText = '我要饿死了！',
    HealthRing = 'official://image/30013',
    HungerRing = 'official://image/30013',
    RingBg = 'official://image/30014',
    HealthColor = { 230, 60, 60, 255 },
    HungerColor = { 240, 170, 40, 255 },
    FlashImage = 'official://image/11017',
    FlashColor = { 255, 0, 0, 150 },
    FlashThickness = 40,
}

GameCfg.Survival = {
    DownedSec = 15,
    DeadSec = 30,
    ReviveHealthPercent = 10,
    ReviveHungerPercent = 10,
    WeakSec = 60,
    WeakSpeedScale = 0.5,
    AdrenalineItemId = 'item171',
    HelpCries = { '要死啦！', '救救我！' },
    HelpRadius = 30,
    HelpCooldownSec = 1,
    DownedTitle = '你还能再抢救一下！',
    DeadTitle = '你已经死了！倒计时结束后虚弱复活。',
    AdrenalineText = '给自己一针肾上腺素',
    CallHelpText = '向队友呼救',
    AdReviveText = '看广告满血复活',
    PaidReviveText = '5金豆满血复活',
    NoAdrenalineText = '没有肾上腺素，可前往地图商店购买',
    PlatformPendingText = '平台复活即将开放，请等待倒计时虚弱复活',
    PlatformWaitText = '平台处理中，复活倒计时已暂停',
    PlatformResumeText = '未完成满血复活，免费复活倒计时继续',
    WeakText = '虚弱中：移动速度减半',
    UnavailableText = '操作暂时不可用，请稍后再试',
}

GameCfg.Rescue = {
    Target = 'downedPlayer',
    Action = 'Rescue',
    PromptText = '抢救',
    RescuingTitle = '正在抢救…',
    BusyText = '正在抢救中',
    Range = 2,
    BubbleHeight = 1.2,
    DurationSec = 2,
    InterruptMoveMeters = 1,
    InterruptOnDamage = true,
}

GameCfg.Party = {
    MaxMembers = 3,
    MinMembers = 2,
    InviteRange = 2,
    InviteTimeoutSec = 10,
    ActionCooldownSec = 0.2,
    StateCooldownSec = 0.5,
    HealthSyncIntervalSec = 0.5,
    HUD = {
        ColorBlockImage = 'official://image/11017',
        RowWidth = 232,
        RowHeight = 56,
        RowGap = 8,
        MarginRight = 360,
        MarginTop = 60,
        MaxRows = 2,
        BarWidth = 208,
        BarHeight = 16,
        InviteWidth = 384,
        InviteHeight = 124,
        InviteTop = 12,
        InviteButtonWidth = 140,
        InviteButtonHeight = 40,
        InviteButtonGap = 24,
        InviteButtonY = 32,
        InviteText = '收到了组队邀请',
        InviteCountdownText = '秒后自动拒绝',
        AcceptText = '接受',
        DeclineText = '拒绝',
        DisbandText = '小队已解散',
        LeftText = '你已离开小队',
        RestoredText = '已回到原来的小队',
        RestoreFullText = '原小队已满 3 人，暂时回不去',
        UnavailableText = '组队操作暂时不可用',
        TooFarText = '距离太远，走到 2 米内再邀请',
        FullText = '小队已满 3 人',
        OfflineText = '对方不在线',
        TargetInPartyText = '对方已在小队中',
        NoInviteText = '邀请已失效'
    },
}

GameCfg.Debug = {
    Enabled = true,
    InitialGrants = {
        { itemId = GameCfg.Items.Id.StarterRod, count = 1, containerId = GameCfg.Items.ContainerId.ItemBar },
        { itemId = GameCfg.Items.Id.Worm, count = 10, containerId = GameCfg.Items.ContainerId.Bait },
    },
}

GameCfg.Fish = ContentFish.Definitions
for _, species in pairs(GameCfg.Fish) do
    ---@cast species table<string, any>
    if species.ZoneId == 'volcanoIsland' then
        if species.Tier == 'elite' then species.Combat = 'mosasaur' end
        if species.Tier == 'boss' then species.Combat = 'godzilla' end
    end
end
GameCfg.FishSourceIdMap = ContentFish.SourceIdMap

GameCfg.FishUnit = {
    LiftSocket = 'origin',
    LiftSocketOffset = { x = 0, y = 1.9, z = 0 },
    -- 服务端 Lift() 后等 OnLiftedBegin 的确认窗；没确认才重试，最多 LiftAttempts 次
    -- （Lift 是占用语义，确认前连调会把刚抓起的鱼放开）
    LiftConfirmSec = 1,
    LiftAttempts = 3,
    -- 上岸后等待抓举的兜底时长；超时按放下处理让鱼自行逃走，避免永久停在原地
    AwaitLiftTimeoutSec = 10,
    AwaitDriftTolerance = 0.05,
    LinearDamping = 0.5,
    AngularDamping = 0.5,
    DropOffset = 1.5,
    DropHeight = 0.5,
    DropFallSec = 0.35,
    DropGroundHeight = 0,
    EscapeSpeed = 3,
    TurnSec = 3,
    RayHz = 8,
    RayDistance = 1.5,
    RayRetries = 3,
    PerPlayerEscapeCap = 1,
    GlobalEscapePerPlayer = 2,
}

GameCfg.Loot = {
    PickupRadius = 2,
    PickupSlack = 0.5,
    GroundRayUp = 1,
    GroundRayDown = 20,
    Height = 0.2,
    BubbleHeight = 1.2,
    DropSpacing = 1,
    PerZoneCap = 200,
    FlashBeforeRecycleSec = 30,
    RecycleRetrySec = 5,
    FlashIntervalSec = 0.5,
    PendingCap = 40,
    DropOffset = 1.5,
    ItemMesh = 'official://mesh/7000571',
    ItemScale = 0.3,
}

GameCfg.Save = {
    Store = 'sefish_save_v1',
    KeyPrefix = 'u',
    QaSlot = '',
    MaxRetries = 3,
    RetryDelaySec = 1,
    AutosaveSec = 60,
}

GameCfg.Records = {
    Store = 'sefish_records_v1',
    KeyPrefix = 'rec:',
    Scale = 100,
    MaxScaled = 1e9,
    MaxNameLength = 32,
    HolderFallback = '玩家%s',
    HolderCacheTtlSec = 30,
    MissCacheTtlSec = 5,
    FlushIntervalSec = 5,
    MaxRetries = 3,
    RetryDelaySec = 1,
    RequestCooldownSec = 0.2,
    Texts = {
        Format = '全服纪录：%.2f kg（%s）',
        Missing = '全服纪录：未取得数据',
        Unavailable = '全服纪录：未取得数据',
    },
}

GameCfg.BaitSpots = {
    RespawnSec = 15,
    Mesh = 'official://mesh/7000571',
    Scale = 0.3,
    Spots = {},
}

GameCfg.Quest = {
    Title = '新手任务',
    NextNotice = '任务完成，下一步：%s',
    DoneText = '新手任务完成！',
    Steps = {
        { Kind = 'PickBait', ItemId = 'worm', Need = 5, Text = '拾取 5 只蚯蚓' },
        { Kind = 'Feed', ItemId = 'worm', Need = 5, Text = '喂钓鱼佬吃 5 只蚯蚓' },
        { Kind = 'Buy', ItemId = 'starterRod', Need = 1, Text = '向钓场老板购买 1 把新手鱼竿' },
        { Kind = 'EquipBait', ItemId = 'worm', Need = 1, Text = '拾取蚯蚓，选中鱼饵栏挂饵' },
        { Kind = 'CastWater', Need = 1, Text = '水边第一次抛竿' },
        { Kind = 'Land', Need = 1, Text = '上钩后连续点击收线，将鱼钓上岸' },
        { Kind = 'DropShore', Need = 1, Text = '将活鱼放在岸上' },
        { Kind = 'Kill', Need = 1, Text = '揍它！把鱼打死！' },
        { Kind = 'Feed', Category = 'fish', Need = 1, Text = '拾取鱼获，再喂给钓鱼佬' },
    },
}

GameCfg.Story = {
    StoryId = nil,
    ReadKey = 'opening',
    Title = '钓鱼怎么这么危险啊喂！',
    StartTimeoutSec = 3,
    FallbackText = '欢迎来到钓场！钓鱼佬什么都吃，钓场老板卖鱼竿——跟着左上角的新手任务开始吧。',
    Lines = {
        '欢迎来到钓场！这里的鱼可不会乖乖束手就擒。',
        '先拾取蚯蚓、挂饵抛竿。上钩后连续收线，把活鱼钓上岸。',
        '将活鱼放在岸上，打死后拾取鱼获。喂给钓鱼佬就能换金币。',
        '钓场老板售卖鱼竿、鱼饵和武器。信物能换首领饵和下一钓鱼区的船票。',
        '跟着左上角的九步新手任务开始吧！任务本身不额外发奖励。',
    },
}

GameCfg.HookAlert = {
    DurationSec = 3,
    Text = '鱼上钩了！狂点收线',
    HighlightColor = { 255, 190, 40, 255 },
    BreathPeriodSec = 0.6,
    Sound = 'official://audio/10001',
    Volume = 100,
}

GameCfg.CastFeedback = {
    SplashDurationSec = 2.5,
    FloatSize = 56,
    FloatColor = { 255, 225, 70, 255 },
}

GameCfg.Interact = {
    Fisherman = {
        Radius = 5,
        Slack = 0.5,
        BubbleHeight = 3,
        DialogText = '我好饿啊，什么都吃！',
        BaitPrice = { worm = 1 },
    },
}

GameCfg.Shop = {
    Stands = {},
    BubblePreset = 'map://preset/uf5ad80a4c6a40d59b7f6e0eb99a58c0',
    BubbleHeight = 7,
    HintText = '看看有什么可买的',
    Radius = 5,
    Slack = 0.5,
    Pages = ContentShop.Pages,
    Goods = {},
    UpgradeKinds = {},
}
for i = 1, 7 do
    GameCfg.Shop.Stands[i] = { AnchorName = 'Z' .. i .. '_Shop', Level = i }
end

for _, row in ipairs(ContentShop.Goods) do
    GameCfg.Shop.Goods[#GameCfg.Shop.Goods + 1] = {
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
        local kind = GameCfg.Shop.UpgradeKinds[upgrade.kind]
        if not kind then
            kind = { Increment = upgrade.increment, MaxLevel = 0, RoundUp = upgrade.roundUp == true, Prices = {} }
            GameCfg.Shop.UpgradeKinds[upgrade.kind] = kind
        end
        kind.MaxLevel = math.max(kind.MaxLevel, upgrade.level)
        kind.Prices[upgrade.level] = row.price
    end
end

function GameCfg.Shop.list_for_page(stand_level, page, includeLocked)
    local rows = {}
    if type(stand_level) ~= 'number' or type(page) ~= 'string' then return rows end
    for _, row in ipairs(GameCfg.Shop.Goods) do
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

function GameCfg.Shop.damage_scale(kind, level)
    local spec = GameCfg.Shop.UpgradeKinds[kind]
    if not spec or not spec.Increment or spec.RoundUp or type(level) ~= 'number' then return nil end
    level = math.max(0, math.min(spec.MaxLevel, math.floor(level)))
    return 1 + spec.Increment * level
end

function GameCfg.Shop.magazine_size(base, level)
    local spec = GameCfg.Shop.UpgradeKinds.magazine
    if type(base) ~= 'number' or base ~= base or not spec then return nil end
    level = math.max(0, math.min(spec.MaxLevel, math.floor(level or 0)))
    return math.ceil(base * (1 + spec.Increment * level))
end

GameCfg.Content = { Shop = ContentShop, Lottery = ContentLottery, Blindbox = ContentBlindbox }
GameCfg.Content.Exchanges = {
    { ZoneId = 'fishPond', EliteFish = 'eel', EliteToken = 'eelHead', BossBait = 'duck', BossFish = 'alligatorGar', BossToken = 'garHead', Result = 'shrimpTicket', source = 'GameSpec.md#8.1-鱼塘' },
    { ZoneId = 'shrimpPond', EliteFish = 'fish15Elite', EliteToken = 'item31', BossBait = 'item121', BossFish = 'fish16Boss', BossToken = 'item32', Result = 'item147', source = 'GameSpec.md#8.1-虾池' },
    { ZoneId = 'crabLake', EliteFish = 'fish23Elite', EliteToken = 'item47', BossBait = 'item122', BossFish = 'fish24Boss', BossToken = 'item48', Result = 'item148', source = 'GameSpec.md#8.1-蟹湖' },
    { ZoneId = 'forestIsland', EliteFish = 'fish31Elite', EliteToken = 'item63', BossBait = 'item123', BossFish = 'fish32Boss', BossToken = 'item64', Result = 'item149', source = 'GameSpec.md#8.1-树林岛' },
    { ZoneId = 'beachIsland', EliteFish = 'fish39Elite', EliteToken = 'item79', BossBait = 'item124', BossFish = 'fish40Boss', BossToken = 'item80', Result = 'item150', source = 'GameSpec.md#8.1-沙滩岛' },
    { ZoneId = 'reefIsland', EliteFish = 'fish47Elite', EliteToken = 'item95', BossBait = 'item125', BossFish = 'fish48Boss', BossToken = 'item96', Result = 'item151', source = 'GameSpec.md#8.1-礁石岛' },
    { ZoneId = 'volcanoIsland', EliteFish = 'fish55Elite', EliteToken = 'item111', BossBait = 'item126', BossFish = 'fish56Boss', BossToken = 'item112', Result = 'achievement.final', source = 'GameSpec.md#8.1-火山岛' },
}
GameCfg.Items.CookedFlag = 'cooked'
GameCfg.Items.CookedPriceScale = 1.5
GameCfg.Items.PotionType = '属性道具'
function GameCfg.Items.is_potion(item_or_def)
    local def = type(item_or_def) == 'table' and item_or_def
        or (type(item_or_def) == 'string' and GameCfg.Items.Definitions[item_or_def] or nil)
    return type(def) == 'table' and def.Type == GameCfg.Items.PotionType
end
function GameCfg.Items.cook_rate(entry)
    if type(entry) ~= 'table' then return nil end
    local rate = entry.cooked
    if type(rate) ~= 'number' and type(entry.saved) == 'table' then
        rate = entry.saved.k
        if type(rate) ~= 'number' and entry.saved[GameCfg.Items.CookedFlag] == true then
            rate = GameCfg.Items.CookedPriceScale
        end
    end
    if type(rate) ~= 'number' or rate <= 0 or rate ~= rate or rate >= math.huge then return nil end
    return rate
end

function GameCfg.Items.sale_price(itemId, mult, cooked)
    local rate = cooked == true and GameCfg.Items.CookedPriceScale
        or (type(cooked) == 'number' and cooked or nil)
    local species = type(itemId) == 'string' and GameCfg.Fish[itemId]
    if species then
        local fish_cooked = rate and FishCatch.cooked_price(species, mult, rate)
        return fish_cooked or FishCatch.price(species, mult)
    end
    local def = type(itemId) == 'string' and GameCfg.Items.Definitions[itemId]
    local base = type(def) == 'table' and def.BasePrice
    if type(base) ~= 'number' then return nil end
    return math.floor(base * (type(mult) == 'number' and mult or 1) * (rate or 1) + 1e-9)
end

GameCfg.Achievements = {
    final = { Name = '通关成就', PlatformId = nil, PlaceholderId = 390001 },
}
GameCfg.Compendium = { RefreshSec = 3, RootPollSec = 0.5, RequestCooldownSec = 0.2 }
GameCfg.AchievementDelivery = { RetrySec = 15 }
GameCfg.Shop.Catalog = ContentShop.Goods
GameCfg.Shop.Excluded = ContentShop.Excluded
---@type table<string, any>
local LotteryCfg = {}
for key, value in pairs(ContentLottery) do LotteryCfg[key] = value end
GameCfg.Lottery = LotteryCfg
GameCfg.Lottery.Radius = 5
GameCfg.Lottery.Slack = 0.5
GameCfg.Lottery.BubbleHeight = 7
GameCfg.Lottery.BubblePreset = GameCfg.Shop.BubblePreset
GameCfg.Lottery.HintText = '极品食物换大奖'
GameCfg.Lottery.RuleHintText = '抽奖规则'
GameCfg.Lottery.ActionCooldownSec = 1
GameCfg.Lottery.SpinSec = 3
GameCfg.Lottery.AxisStopIntervalSec = 0.5
GameCfg.Lottery.AxisOrder = { 'left', 'right', 'middle' }
GameCfg.Lottery.ResultTimeoutSec = 5
---@param zone_snapshot table?
---@return string[]
function GameCfg.Lottery.machine_anchors(zone_snapshot)
    local names = {}
    local scenes = type(zone_snapshot) == 'table' and (zone_snapshot.Zones or zone_snapshot) or nil
    if not scenes then return names end
    for _, zone in ipairs(GameCfg.Zones) do
        ---@cast zone table<string, any>
        local scene = scenes[zone.Id]
        if scene and scene.lottery_name then names[#names + 1] = scene.lottery_name end
    end
    return names
end
---@type table<string, any>
local BlindboxCfg = {}
for key, value in pairs(ContentBlindbox) do BlindboxCfg[key] = value end
GameCfg.Blindbox = BlindboxCfg
GameCfg.Blindbox.ActionCooldownSec = 1
GameCfg.Blindbox.ResultTimeoutSec = 65
GameCfg.Blindbox.HintText = '盲盒'
GameCfg.Blindbox.FullNoticeText = '道具栏和背包已满：抽中的物品将落在面前地上，其他玩家可拾取'
GameCfg.Blindbox.UnavailableText = '盲盒暂未开放，请稍后再试'

GameCfg.Platform = ContentPlatform.build(GameCfg.Survival.AdrenalineItemId)

-- 占位支付/广告通道配置：未配置或形态损坏时按「未开通」处理，读不到就返回 nil。
function GameCfg.platform_placeholder()
    local config = GameCfg.Platform.Placeholder
    return type(config) == 'table' and config or nil
end

-- 按 key 取占位金币页的兑换档位：CoinPage.Offers 里 key 相同的那一条。
function GameCfg.platform_coin_offer(key)
    local page = GameCfg.platform_placeholder()
    page = page and page.CoinPage
    local offers = type(page) == 'table' and page.Offers or nil
    if type(offers) ~= 'table' or type(key) ~= 'string' then return nil end
    for _, offer in ipairs(offers) do
        if offer.key == key then return offer end
    end
end

GameCfg.Ferry = {
}

GameCfg.Casting = ContentCasting

GameCfg.FishCombat = {
    eel = ContentAbility.FishAbilities.eel,
    shrimp = { BiteRange = 2.5, BiteCooldownSec = 2, HeadHalfAngleDeg = 90,
        ActiveSec = 15, StunSec = 5, ClawDamage = 20, TailDamage = 20, KnockHorizontal = 3, KnockUp = 1 },
    dragon = { BiteRange = 2.5, BiteCooldownSec = 1.5, HeadHalfAngleDeg = 90,
        SpecialSec = 30, RainSec = 6, RainRadius = 10, RainDamage = 50, PeckDamage = 50,
        RainEffect = 'official://preset/1850',
        DiveSec = 2, DiveHeight = 6, DiveRadius = 2.5, DiveDamage = 50, StunSec = 5 },
    gar = { BiteRange = 2.5, BiteCooldownSec = 1.5, HeadHalfAngleDeg = 90, ModelYawOffset = 0,
        Warning = { EffectPreset = 'official://preset/7190', EffectLength = 10, GroundOffset = 0.1,
            -- 官方技能包 CirclePointer 使用7191，基准半径10米；高跃整圆落点共用此预设。
            CirclePreset = 'official://preset/7191', CircleRadius = 10,
            EffectYawOffset = 0, GraceSec = 0.5 } },
    kingCrab = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
        JabIntervalSec = 5, JabsPerSide = 3, JabStepSec = 0.2, JabDamage = 15,
        ActiveSec = 30, StunSec = 5 },
    crabBoss = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
        PinchDamage = 20, PinchCooldownSec = 4, PinchStrikes = 2, PinchStepSec = 0.2,
        ChargeSec = 30, ChargeDamage = 20, ChargeWindowSec = 1.2, ChargeRange = 2.5,
        SpinSec = 25, SpinDurationSec = 5, SpinDamage = 30, SpinRadius = 3 },
    swordfish = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
        SwingDamage = 20, SwingCooldownSec = 2,
        JumpIntervalSec = 50, JumpDistance = 10, JumpRadius = 5, JumpDamage = 100,
        JumpSec = 1.5, JumpHeight = 6 },
    shark = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
        SweepDamage = 25, SweepCooldownSec = 3,
        RollDamage = 25,
        JumpIntervalSec = 20, JumpDistance = 15, JumpRadius = 10, JumpDamage = 200,
        JumpSec = 1.5, JumpHeight = 6 },
    walrus = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
        SwingDamage = 25, SwingCooldownSec = 2,
        ChargeSec = 40, ChargeDamage = 120, ChargeDistance = 20,
        ChargeWindupSec = 1, ChargeSpeed = 20, ChargeContactRange = 2.5 },
    orca = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
        ClawDamage = 30, ClawCooldownSec = 2, ClawWindupSec = 1,
        RoarSec = 10, RoarDamage = 30, RoarWindupSec = 1, RoarRange = 15,
        TailSec = 10, TailDamage = 160, TailWindupSec = 0.8, TailRadius = 4,
        JumpIntervalSec = 25, JumpDistance = 15, JumpRadius = 10, JumpDamage = 240,
        JumpSec = 1.5, JumpHeight = 6 },
}

GameCfg.Ability = ContentAbility

-- 判定语义见 common/math_water_judge.lua。标记 Position.y 是底面，水面 SurfaceY = Position.y + Size.y；
-- 运行时 Size 已含 Scale，半宽直接取 Size/2（#12 W-4、#31 实测）。
GameCfg.Water = { Zones = {}, ZoneIdByWater = {}, ContentWaterIds = {} }

GameCfg.Ferry.Routes = {}
local ferryLegGeometry = { BoatRange = 6, Radius = 5, Slack = 0.5, BubbleHeight = 6 }
local returnPrices = { 10, 30, 90, 270, 810, 2430 }
for index = 1, 6 do
    local from = assert(GameCfg.Zones[index])
    local to = assert(GameCfg.Zones[index + 1])
    local exchange = assert(GameCfg.Content.Exchanges[index])
    ---@type table<string, any>
    local outbound = { AnchorName = 'Z' .. index .. '_FerryOut',
        Ticket = exchange.Result, CountdownSec = 5, Zone = to.Id }
    ---@type table<string, any>
    local back = { AnchorName = 'Z' .. (index + 1) .. '_FerryReturn',
        Price = returnPrices[index], Zone = from.Id }
    for key, value in pairs(ferryLegGeometry) do outbound[key], back[key] = value, value end
    GameCfg.Ferry.Routes[index] = { Id = from.Id .. '>' .. to.Id,
        FromZoneId = from.Id, ToZoneId = to.Id, Outbound = outbound, Return = back }
end
GameCfg.Ferry.HomeZone = GameCfg.Zones[1].Id
GameCfg.Ferry.Outbound = GameCfg.Ferry.Routes[1].Outbound
GameCfg.Ferry.Return = GameCfg.Ferry.Routes[1].Return
function GameCfg.Ferry.route(route_id)
    if type(route_id) ~= 'string' then return nil end
    for _, route in ipairs(GameCfg.Ferry.Routes) do
        if route.Id == route_id then return route end
    end
end

GameCfg.Interact.Fishermen = {}
for index, chain in ipairs(GameCfg.Content.Exchanges) do
    local zone = assert(GameCfg.Zones[index])
    local fishermanName = 'Z' .. index .. '_Fisherman'
    GameCfg.Interact.Fishermen[index] = {
        ZoneId = zone.Id, AnchorNames = { fishermanName },
        ModelName = index == 1 and 'FishermanModel' or ('Z' .. index .. '_FishermanModel'),
        Exchange = { [chain.EliteToken] = chain.BossBait, [chain.BossToken] = chain.Result }, Chain = index,
    }
end

GameCfg.Grill = {
    Radius = 2, Slack = 0.5, BubbleHeight = 2.5, RiseSec = 2, HoldSec = 0.5, FallSec = 2,
    MaxRate = 1.5, BurnSec = 4.5, BurnDamage = 30, BurnRadius = 3, BubbleText = '烧烤',
    NoFishText = '你没有可烤的鱼', BurntText = '你的鱼烤糊了！', CookedPrefix = '烤',
    TokenWarnText = '信物烤制后将失去兑换和抽奖资格，再次点击确认烤制',
    FullText = '背包已满，烤好的鱼先留在烤炉上', TakeoutText = '取出',
    source = '策划案--渔力全开.docx#烧烤',
}
GameCfg.Grill.Points = {}
for index = 3, #GameCfg.Zones do
    GameCfg.Grill.Points[#GameCfg.Grill.Points + 1] = {
        ZoneId = GameCfg.Zones[index].Id, AnchorName = 'Z' .. index .. '_Grill',
    }
end

GameCfg.HighFreqInput = {
    WindowSec = 1.0,
    MaxCount = 10,
    AggregateSec = 0.1,
}
GameCfg.ReelIn = {
    Initial = 50,
    DecayPerSec = 5,
    ClickGain = 5,
    GraceSec = 0.18,
    Tolerance = 5,
    ChaseSec = 0.18,
    PendingTimeoutSec = 1,
}

-- 官方占位鱼网格注册表（自定义网格见 common/cfg/fish_custom_assets.lua）
GameCfg.FishCarrier = {
    Models = {
        ["7000544"] = { Name = "大马哈鱼", Mesh = "official://mesh/7000544", Preset = "official://preset/9000092" },
        ["7000545"] = { Name = "旗鱼",    Mesh = "official://mesh/7000545", Preset = "official://preset/9000093" },
        ["7000546"] = { Name = "鲨鱼",    Mesh = "official://mesh/7000546", Preset = "official://preset/9000094" },
        ["7000547"] = { Name = "鳐鱼",    Mesh = "official://mesh/7000547", Preset = "official://preset/9000095" },
        ["7000548"] = { Name = "彩圆儿",  Mesh = "official://mesh/7000548", Preset = "official://preset/9000096" },
        ["7000549"] = { Name = "蝴蝶鱼",  Mesh = "official://mesh/7000549", Preset = "official://preset/9000097" },
        ["7000550"] = { Name = "海龟",    Mesh = "official://mesh/7000550", Preset = "official://preset/9000098" },
        ["7000551"] = { Name = "黑鱼",    Mesh = "official://mesh/7000551", Preset = "official://preset/9000099" },
        ["7000552"] = { Name = "锦鲤",    Mesh = "official://mesh/7000552", Preset = "official://preset/9000110" },
        ["7000553"] = { Name = "鲶鱼",    Mesh = "official://mesh/7000553", Preset = "official://preset/9000111" },
        ["7000554"] = { Name = "螃蟹",    Mesh = "official://mesh/7000554", Preset = "official://preset/9000112" },
        ["7000555"] = { Name = "七彩鱼",  Mesh = "official://mesh/7000555", Preset = "official://preset/9000113" },
        ["7000556"] = { Name = "三文鱼",  Mesh = "official://mesh/7000556", Preset = "official://preset/9000114" },
        ["7000557"] = { Name = "鳊鱼",    Mesh = "official://mesh/7000557", Preset = "official://preset/9000115" },
        ["7000558"] = { Name = "草鱼",    Mesh = "official://mesh/7000558", Preset = "official://preset/9000116" },
        ["7000559"] = { Name = "金鱼",    Mesh = "official://mesh/7000559", Preset = "official://preset/9000117" },
        ["7000560"] = { Name = "鲫鱼",    Mesh = "official://mesh/7000560", Preset = "official://preset/9000118" },
        ["7000561"] = { Name = "兰寿",    Mesh = "official://mesh/7000561", Preset = "official://preset/9000119" },
        ["7000562"] = { Name = "食人鱼",  Mesh = "official://mesh/7000562", Preset = "official://preset/9000120" },
        ["7000563"] = { Name = "小丑鱼",  Mesh = "official://mesh/7000563", Preset = "official://preset/9000121" },
    },
}

GameCfg.DamageFloat = {
    DurationSec = 1,
    RisePixels = 90,
    SpreadPixels = 32,
    HeadHeight = 1.6,
    Width = 130,
    Height = 70,
    NormalFontSize = 36,
    CriticalFontSize = 48,
    NormalColor = { 255, 255, 255, 255 },
    CriticalColor = { 255, 185, 45, 255 },
    PoolSize = 24,
}

GameCfg.FishCombatLabel = {
    MovingRefreshSec = 0.5,
    HeadHeight = 2.4,
    Width = 640,
    Height = 90,
    FontSize = 30,
    BarCells = 10,
    AttackColor = { 255, 230, 60, 255 },
    SleepColor = { 140, 200, 255, 255 },
    IdleColor = { 255, 255, 255, 255 },
}

require('common.cfg.fish_custom_assets').apply(GameCfg)
GameCfg.PlaceholderAssets = PlaceholderAssets
GameCfg.PlaceholderAssets.apply(GameCfg)

return GameCfg
