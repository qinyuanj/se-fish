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
local CombatAndFish = require('common.rules.game_cfg.combat_and_fish')
local GameplaySystems = require('common.rules.game_cfg.gameplay_systems')
local WorldEconomy = require('common.rules.game_cfg.world_economy')

GameCfg.Zones = {
    { Id = 'fishPond', SceneRoot = '01 鱼塘', Name = '鱼塘', WaterId = 'fishPond.water', BaitItemId = 'worm', source = '钓鱼表!R2' },
    { Id = 'shrimpPond', SceneRoot = '02 虾池', Name = '虾池', WaterId = 'shrimpPond.water', BaitItemId = 'sausage', source = '钓鱼表!R16' },
    { Id = 'crabLake', SceneRoot = '03 蟹湖', Name = '蟹湖', WaterId = 'crabLake.water', BaitItemId = 'item115', source = '钓鱼表!R30' },
    { Id = 'forestIsland', SceneRoot = '04 树林岛', Name = '树林岛', WaterId = 'forestIsland.water', BaitItemId = 'item116', source = '钓鱼表!R44' },
    { Id = 'beachIsland', SceneRoot = '05 沙滩岛', Name = '沙滩岛', WaterId = 'beachIsland.water', BaitItemId = 'item117', source = '钓鱼表!R58' },
    { Id = 'reefIsland', SceneRoot = '06 礁石岛', Name = '礁石岛', WaterId = 'reefIsland.water', BaitItemId = 'item118', source = '钓鱼表!R72' },
    { Id = 'volcanoIsland', SceneRoot = '07 火山岛', Name = '火山岛', WaterId = 'volcanoIsland.water', BaitItemId = 'item119', source = '钓鱼表!R86' },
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

-- 状态效果默认时长：weak 走生存配置，其余走技能状态表。entity_effects 与 player/effects 共用这一份口径。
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
    WarnIntervalSec = 15,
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

local systems = GameplaySystems.build()
GameCfg.Survival = systems.Survival
GameCfg.Rescue = systems.Rescue
GameCfg.Squad = systems.Squad
GameCfg.Quest = systems.Quest
GameCfg.Story = systems.Story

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

local combat_fish = CombatAndFish.build(ContentAbility)
GameCfg.FishUnit = combat_fish.FishUnit
GameCfg.FishCombat = combat_fish.FishCombat
GameCfg.FishCarrier = combat_fish.FishCarrier
GameCfg.DamageFloat = combat_fish.DamageFloat
GameCfg.FishCombatLabel = combat_fish.FishCombatLabel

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
    ItemScale = 0.66,
}

GameCfg.Save = {
    Store = 'sefish_save_v2',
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
    Scale = 0.66,
    Spots = {},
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

local economy = WorldEconomy.build(GameCfg.Zones, ContentShop, ContentLottery, ContentBlindbox)
GameCfg.Interact = economy.Interact
GameCfg.Shop = economy.Shop
GameCfg.Content = economy.Content
GameCfg.Lottery = economy.Lottery
GameCfg.Blindbox = economy.Blindbox
GameCfg.Ferry = economy.Ferry
GameCfg.Grill = economy.Grill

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
    end
    if type(rate) ~= 'number' or rate <= 0 or rate ~= rate or rate >= math.huge then return nil end
    return rate
end

function GameCfg.Items.sale_price(itemId, mult, cooked)
    local rate = type(cooked) == 'number' and cooked > 0 and cooked == cooked and cooked < math.huge and cooked or nil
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

GameCfg.Casting = ContentCasting
GameCfg.Ability = ContentAbility

-- 判定语义见 common/math_water_judge.lua。标记 Position.y 是底面，水面 SurfaceY = Position.y + Size.y；
-- 运行时 Size 已含 Scale，半宽直接取 Size/2（#12 W-4、#31 实测）。
GameCfg.Water = { Zones = {}, ZoneIdByWater = {}, ContentWaterIds = {} }

GameCfg.HighFreqInput = {
    WindowSec = 1.0,
    MaxCount = 10,
    AggregateSec = 0.1,
}
GameCfg.Reel = {
    Initial = 50,
    DecayPerSec = 5,
    ClickGain = 5,
    FastClickGain = 15,
    GraceSec = 0.18,
    Tolerance = 5,
    ChaseSec = 0.18,
    PendingTimeoutSec = 1,
}

--- 按鱼种品级解析收线参数：普通/极品鱼采用快收增益（+15%），精英/首领维持拉锯增益（+5%）。
---@param fish_id string?
---@param click_gain_override number?
---@return table
function GameCfg.reel_cfg_for_fish(fish_id, click_gain_override)
    local base = GameCfg.Reel
    local gain = click_gain_override
    if type(gain) ~= 'number' or gain <= 0 then
        local species = type(fish_id) == 'string' and GameCfg.Fish and GameCfg.Fish[fish_id] or nil
        local fast = species ~= nil and (species.Tier == 'normal' or species.Tier == 'rare')
        gain = fast and (base.FastClickGain or 15) or base.ClickGain
    end
    if gain == base.ClickGain then
        return base
    end
    return {
        Initial = base.Initial,
        DecayPerSec = base.DecayPerSec,
        ClickGain = gain,
        FastClickGain = base.FastClickGain,
        GraceSec = base.GraceSec,
        Tolerance = base.Tolerance,
        ChaseSec = base.ChaseSec,
        PendingTimeoutSec = base.PendingTimeoutSec,
    }
end

require('common.cfg.fish_custom_assets').apply(GameCfg)
GameCfg.PlaceholderAssets = PlaceholderAssets
GameCfg.PlaceholderAssets.apply(GameCfg)

return GameCfg
