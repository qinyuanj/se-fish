local FishCustomAssets = require('common.cfg.fish_custom_assets')

-- 复用武器原型：同一族武器共享正式模型/图标/挂点，由 ItemColors 区分进阶变体染色
local RANGED_SCALE = { x = 0.66, y = 0.66, z = 0.66 }
local RANGED_ELITE_SCALE = { x = 0.72, y = 0.72, z = 0.72 }
local EXPLOSIVE_SCALE = { x = 0.55, y = 0.55, z = 0.55 }
local MELEE_DAGGER = { Icon = 'official://image/15808', Mesh = 'official://mesh/55828', Scale = { x = 0.55, y = 0.55, z = 0.55 }, Socket = 'r_weapon' }
local MELEE_AXE = { Icon = 'official://image/16285', Mesh = 'official://mesh/57366', Scale = { x = 0.55, y = 0.48, z = 0.48 }, Socket = 'r_weapon' }
local MELEE_KNUCKLE = { Icon = 'official://image/15086', Mesh = 'official://mesh/400803', Scale = { x = 0.55, y = 0.55, z = 0.55 }, Socket = 'r_weapon' }
local RANGED_HAND_CANNON = { Icon = 'official://image/15371', Mesh = 'official://mesh/400893', Scale = RANGED_ELITE_SCALE, Socket = 'r_weapon' }

local Assets = {
    Tiers = {
        normal = { 255, 255, 255, 255 },
        rare = { 255, 205, 65, 255 },
        elite = { 255, 130, 65, 255 },
        boss = { 240, 80, 80, 255 },
    },
    Categories = {
        ['食物'] = { Icon = 'official://image/13008', Mesh = 'official://mesh/7000557', Scale = { x = 0.66, y = 0.66, z = 0.66 }, Socket = 'r_weapon' },
        ['极品食物'] = { Icon = 'official://image/11164', Mesh = 'official://mesh/7000557', Scale = { x = 0.66, y = 0.66, z = 0.66 }, Socket = 'r_weapon' },
        ['鱼饵'] = { Icon = 'official://image/14066', Mesh = 'official://mesh/7000571', Scale = { x = 0.66, y = 0.66, z = 0.66 } },
        ['鱼竿'] = { Icon = 'official://image/12024', Mesh = 'official://mesh/50450', Scale = { x = 0.44, y = 0.55, z = 0.44 }, Socket = 'l_weapon' },
        ['近战武器'] = { Icon = 'official://image/15808', Mesh = 'official://mesh/55828', Scale = { x = 0.55, y = 0.55, z = 0.55 }, Socket = 'r_weapon' },
        ['远程武器'] = { Icon = 'official://image/15369', Mesh = 'official://mesh/40595', Scale = RANGED_SCALE, Socket = 'r_weapon' },
        ['过关道具'] = { Icon = 'official://image/14105', Mesh = 'official://mesh/55941', Scale = { x = 0.55, y = 0.55, z = 0.55 } },
        ['属性道具'] = { Icon = 'official://image/14497', Mesh = 'official://mesh/7000260', Scale = { x = 0.55, y = 0.55, z = 0.55 } },
        ['特殊道具'] = { Icon = 'official://image/11164', Mesh = 'official://mesh/59482', Scale = { x = 0.78, y = 0.78, z = 0.78 } },
        ['自救道具'] = { Icon = 'official://image/16611', Mesh = 'official://mesh/400620', Scale = { x = 0.55, y = 0.55, z = 0.55 } },
        ['爆炸物'] = { Icon = 'official://image/14077', Mesh = 'official://mesh/400814', Scale = EXPLOSIVE_SCALE },
    },
    -- 具备正式官方/自定义资产的物品显式视觉表（数据表驱动，优先于分类默认）
    ItemVisuals = {
        -- 远程武器（12 种）
        item137 = { Icon = 'official://image/15369', Mesh = 'official://mesh/40595', Scale = RANGED_SCALE, Socket = 'r_weapon' },
        item138 = { Icon = 'official://image/15175', Mesh = 'official://mesh/40596', Scale = RANGED_SCALE, Socket = 'r_weapon' },
        item139 = { Icon = 'official://image/14101', Mesh = 'official://mesh/40600', Scale = RANGED_SCALE, Socket = 'r_weapon' },
        item140 = { Icon = 'official://image/14150', Mesh = 'official://mesh/40594', Scale = RANGED_SCALE, Socket = 'r_weapon' },
        item141 = { Icon = 'official://image/15375', Mesh = 'official://mesh/400759', Scale = RANGED_SCALE, Socket = 'r_weapon' },
        item142 = { Icon = 'official://image/15163', Mesh = 'official://mesh/40598', Scale = RANGED_SCALE, Socket = 'r_weapon' },
        item162 = RANGED_HAND_CANNON,
        item163 = { Icon = 'official://image/15369', Mesh = 'official://mesh/40595', Scale = RANGED_ELITE_SCALE, Socket = 'r_weapon' },
        item164 = RANGED_HAND_CANNON,
        abeShotgun = { Icon = 'official://image/14159', Mesh = 'official://mesh/56162', Scale = RANGED_ELITE_SCALE, Socket = 'r_weapon' },
        item165 = { Icon = 'official://image/15368', Mesh = 'official://mesh/40594', Scale = RANGED_ELITE_SCALE, Socket = 'r_weapon' },
        item166 = { Icon = 'official://image/15163', Mesh = 'official://mesh/400800', Scale = RANGED_ELITE_SCALE, Socket = 'r_weapon' },
        -- 近战武器（13 种）
        item134 = MELEE_KNUCKLE,
        item135 = MELEE_DAGGER,
        item152 = MELEE_DAGGER,
        item153 = MELEE_DAGGER,
        item154 = MELEE_DAGGER,
        item155 = MELEE_DAGGER,
        item156 = MELEE_DAGGER,
        item136 = MELEE_AXE,
        item157 = MELEE_AXE,
        item158 = MELEE_AXE,
        item159 = MELEE_AXE,
        item160 = MELEE_AXE,
        item161 = MELEE_AXE,
        -- 爆炸物（3 种）
        item143 = { Icon = 'official://image/15692', Mesh = 'official://mesh/7000524', Scale = EXPLOSIVE_SCALE },
        item144 = { Icon = 'official://image/14077', Mesh = 'official://mesh/400814', Scale = EXPLOSIVE_SCALE },
        item145 = { Icon = 'official://image/14107', Mesh = 'official://mesh/400810', Scale = EXPLOSIVE_SCALE },
        -- 属性与自救道具
        item167 = { Icon = 'official://image/14498', Mesh = 'official://mesh/50338', Scale = { x = 0.55, y = 0.55, z = 0.55 } },
        item168 = { Icon = 'official://image/14497', Mesh = 'official://mesh/7000260', Scale = { x = 0.55, y = 0.55, z = 0.55 } },
        item171 = { Icon = 'official://image/16611', Mesh = 'official://mesh/400620', Scale = { x = 0.55, y = 0.55, z = 0.55 } },
        -- 特殊道具（哥斯拉地面/背包视觉走自定义模型与龙图标，无 Socket 由 SpecialItemPhase 独占挂点）
        item170 = { Icon = 'official://image/14047', Mesh = FishCustomAssets.GodzillaMini, Scale = { x = 0.58, y = 0.58, z = 0.58 } },
        -- 具备官方对应模型的鱼饵（5 种）
        duck = { Icon = 'official://image/15934', Mesh = 'official://mesh/9000164', Scale = { x = 0.78, y = 0.78, z = 0.78 } },
        item118 = { Icon = 'official://image/15940', Mesh = 'official://mesh/7000550', Scale = { x = 0.78, y = 0.78, z = 0.78 } },
        item121 = { Icon = 'official://image/16126', Mesh = 'official://mesh/55127', Scale = { x = 0.66, y = 0.66, z = 0.66 } },
        item122 = { Icon = 'official://image/11132', Mesh = 'official://mesh/7000528', Scale = { x = 0.66, y = 0.66, z = 0.66 } },
        item126 = { Mesh = 'official://mesh/40095', Scale = { x = 0.55, y = 0.55, z = 0.55 } },
    },
    ItemColors = {
        item152 = { 110, 220, 100, 255 }, item153 = { 190, 215, 240, 255 },
        item154 = { 255, 205, 65, 255 }, item155 = { 100, 110, 130, 255 },
        item156 = { 220, 220, 220, 255 }, item157 = { 190, 215, 240, 255 },
        item158 = { 255, 205, 65, 255 }, item159 = { 255, 120, 55, 255 },
        item160 = { 235, 80, 80, 255 }, item161 = { 150, 200, 255, 255 },
        item162 = { 230, 185, 110, 255 }, item163 = { 130, 220, 255, 255 },
        item164 = { 255, 240, 95, 255 }, item165 = { 255, 205, 65, 255 },
        item166 = { 255, 120, 55, 255 }, item167 = { 110, 220, 100, 255 },
        item168 = { 255, 160, 190, 255 }, item169 = { 150, 220, 255, 255 },
        item170 = { 100, 210, 130, 255 }, item171 = { 255, 100, 100, 255 }, abeShotgun = { 235, 150, 90, 255 },
    },
    Special = {
        wings = { Mesh = 'official://mesh/59482', Socket = 'origin', Offset = { x = 0, y = 1, z = -0.3 },
            Scale = { x = 0.78, y = 0.78, z = 0.78 } },
        godzilla = {
            Mesh = FishCustomAssets.GodzillaMini,
            UnitType = 'AnimatedUnit',
            AttackAnim = FishCustomAssets.GodzillaMiniAttackAnim,
            Socket = 'origin',
            Offset = { x = 0, y = 1, z = -0.3 },
            Scale = { x = 0.58, y = 0.58, z = 0.58 },
        },
    },
}

--- 品级色只补缺：已交付的 VisualColor 不被占位覆盖（重复 Apply 保持幂等）。
local function fill_tier_color(fish)
    fish.VisualColor = fish.VisualColor or Assets.Tiers[fish.Tier]
end

--- 图标：显式配置 > 物品视觉表 > 同 id 鱼占位图标 > 分类图标。
local function item_icon(category, override, item, fish)
    return item.Icon or (override and override.Icon) or (fish and 'official://image/11164' or category.Icon)
end

--- 图标色优先级：显式配置 > 物品专属色 > 同 id 鱼的品级色 > 白色兜底。
local function item_icon_color(item, id, fish)
    return item.IconColor or Assets.ItemColors[id]
        or (fish and fish.VisualColor) or { 255, 255, 255, 255 }
end

--- 显示层补全：只补图标 / 模型 / 颜色，判定数值一个都不碰。
function Assets.apply(cfg)
    for _, fish in pairs(cfg.Fish) do
        fill_tier_color(fish)
    end
    for id, item in pairs(cfg.Items.Definitions) do
        local category = Assets.Categories[item.Type]
        if category then
            local fish = cfg.Fish[id]
            local override = Assets.ItemVisuals[id]
            item.Icon = item_icon(category, override, item, fish)
            item.Visual = item.Visual or override or category
            item.IconColor = item_icon_color(item, id, fish)
        end
    end
end

return Assets
