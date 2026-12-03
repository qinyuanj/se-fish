local ContentFish = require('common.cfg.fish')

local CAST_WEIGHTS = { 8, 8, 8, 32, 24, 16, 2, 2, 2, 8, 6, 4, 10 }
local CAST_ZERO_BAIT = { [1] = true, [7] = true }
local CAST_HIGH_ROD = { [4] = true, [5] = true, [6] = true, [10] = true, [11] = true, [12] = true, [13] = true }

local function build_cast_zone(bait, rod_level, ids)
    local rows = {}
    for index, id in ipairs(ids) do
        rows[index] = {
            Id = id,
            Bait = CAST_ZERO_BAIT[index] and 0 or bait,
            RodLevel = CAST_HIGH_ROD[index] and rod_level or 1,
            DrawWeight = CAST_WEIGHTS[index],
        }
    end
    return rows
end

local function seq_cast_ids(start_num, elite_id)
    local ids = {}
    for offset = 0, 11 do
        ids[offset + 1] = 'item' .. (start_num + offset)
    end
    ids[13] = elite_id
    return ids
end

local Casting = {
    Distance = 5,
    HookDelaySec = 3,
    ActionCooldownSec = 0.12,
    LandedHoldSec = 1.2,
    FishingAnimation = 'official://animation/24450',
    LandedAnimation = 'official://animation/24450',
    -- 活鱼落在玩家正前方的水平距离与离地高度（米），要在原生抓举的命中范围内（#27 接口契约）；
    -- 取 M0 抓举夹具实测能抓中的角色局部 (0, 0.5, 2)（issue #25 台账 §6.5，tmp/qa25/lift-unforced.lua）
    LandingOffset = 2,
    LandingHeight = 0.5,
    AirSourceHeight = 12,
    LineEffect = 'official://effect/5379',
    LineTipOffset = { x = 0, y = 1.0, z = 0 },
    Zones = {
        WaterCircle2 = (function()
            local rows = build_cast_zone('worm', 1, {
                'tilapia', 'carp', 'knifeFish', 'bass', 'catfish', 'goldfish',
                'item7', 'item8', 'item9', 'item10', 'item11', 'item12', 'eel',
            })
            table.insert(rows, 7, table.remove(rows))
            return rows
        end)(),
        ['reefIsland.water'] = build_cast_zone('item118', 6, seq_cast_ids(81, 'fish47Elite')),
        ['shrimpPond.water'] = build_cast_zone('sausage', 2, {
            'shrimp', 'riverShrimp', 'crayfish', 'bostonLobster', 'aussieLobster', 'milkLobster',
            'rareShrimp', 'rareRiverShrimp', 'rareCrayfish', 'rareBostonLobster', 'rareAussieLobster', 'rareMilkLobster', 'fish15Elite',
        }),
        ['crabLake.water'] = build_cast_zone('item115', 3, seq_cast_ids(33, 'fish23Elite')),
        ['forestIsland.water'] = build_cast_zone('item116', 4, seq_cast_ids(49, 'fish31Elite')),
        ['beachIsland.water'] = build_cast_zone('item117', 5, seq_cast_ids(65, 'fish39Elite')),
    },
    BossBait = { duck = 'alligatorGar', item121 = 'fish16Boss', item122 = 'fish24Boss', item123 = 'fish32Boss',
        item124 = 'fish40Boss', item125 = 'fish48Boss', item126 = 'fish56Boss' },
}

local source_cast_rows = {}
local boss_bait_catalog = {}
for _, species in pairs(ContentFish.Definitions) do
    if species.Grade == 'boss' then
        boss_bait_catalog[species.Bait] = species.Id
    else
        local rows = source_cast_rows[species.ZoneId] or {}
        rows[#rows + 1] = { Id = species.Id, Bait = species.Bait,
            RodLevel = species.RodLevel, DrawWeight = species.DrawWeight, source = species.source }
        source_cast_rows[species.ZoneId] = rows
    end
end
for _, rows in pairs(source_cast_rows) do
    table.sort(rows, function(a, b)
        return tonumber(a.source:match('R(%d+)$')) < tonumber(b.source:match('R(%d+)$'))
    end)
end
Casting.Catalog = source_cast_rows
Casting.BossBaitCatalog = boss_bait_catalog
Casting.Zones['fishPond.water'] = Casting.Zones.WaterCircle2
Casting.Zones['volcanoIsland.water'] = source_cast_rows.volcanoIsland

return Casting
