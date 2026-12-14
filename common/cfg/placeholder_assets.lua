local FishCustomAssets = require('common.cfg.fish_custom_assets')

local function uniform(s) return { x = s, y = s, z = s } end
local S55, S58, S66, S72, S78 = uniform(0.55), uniform(0.58), uniform(0.66), uniform(0.72), uniform(0.78)

local function vis(icon_id, mesh_id, scale, socket)
    local mesh = type(mesh_id) == 'string' and mesh_id:find('://', 1, true) and mesh_id or ('official://mesh/' .. mesh_id)
    return {
        Icon = icon_id and ('official://image/' .. icon_id) or nil,
        Mesh = mesh, Scale = scale, Socket = socket,
    }
end

-- 复用武器原型：同一族武器共享正式模型/图标/挂点，由 ItemColors 区分进阶变体染色
local MELEE_DAGGER = vis(15808, 55828, S55, 'r_weapon')
local MELEE_AXE = vis(16285, 57366, { x = 0.55, y = 0.48, z = 0.48 }, 'r_weapon')
local MELEE_KNUCKLE = vis(15086, 400803, S55, 'r_weapon')
local RANGED_HAND_CANNON = vis(15371, 400893, S72, 'r_weapon')

local Assets = {
    Tiers = {
        normal = { 255, 255, 255, 255 }, rare = { 255, 205, 65, 255 },
        elite = { 255, 130, 65, 255 }, boss = { 240, 80, 80, 255 },
    },
    Categories = {
        ['食物'] = vis(13008, 7000557, S66, 'r_weapon'),
        ['极品食物'] = vis(11164, 7000557, S66, 'r_weapon'),
        ['鱼饵'] = vis(14066, 7000571, S66),
        ['鱼竿'] = vis(12024, 50450, { x = 0.44, y = 0.55, z = 0.44 }, 'l_weapon'),
        ['近战武器'] = MELEE_DAGGER,
        ['远程武器'] = vis(15369, 40595, S66, 'r_weapon'),
        ['过关道具'] = vis(14105, 55941, S55),
        ['属性道具'] = vis(14497, 7000260, S55),
        ['特殊道具'] = vis(11164, 59482, S78),
        ['自救道具'] = vis(16611, 400620, S55),
        ['爆炸物'] = vis(14077, 400814, S55),
    },
    -- 具备正式官方/自定义资产的物品显式视觉表（数据表驱动，优先于分类默认）
    ItemVisuals = {
        -- 远程武器（12 种）
        item137 = vis(15369, 40595, S66, 'r_weapon'), item138 = vis(15175, 40596, S66, 'r_weapon'),
        item139 = vis(14101, 40600, S66, 'r_weapon'), item140 = vis(14150, 40594, S66, 'r_weapon'),
        item141 = vis(15375, 400759, S66, 'r_weapon'), item142 = vis(15163, 40598, S66, 'r_weapon'),
        item162 = RANGED_HAND_CANNON, item163 = vis(15369, 40595, S72, 'r_weapon'),
        item164 = RANGED_HAND_CANNON, abeShotgun = vis(14159, 56162, S72, 'r_weapon'),
        item165 = vis(15368, 40594, S72, 'r_weapon'), item166 = vis(15163, 400800, S72, 'r_weapon'),
        -- 近战（余下见下方按族批量填充）、爆炸物、属性/自救、特殊道具与官方鱼饵
        item134 = MELEE_KNUCKLE,
        item143 = vis(15692, 7000524, S55), item144 = vis(14077, 400814, S55), item145 = vis(14107, 400810, S55),
        item167 = vis(14498, 50338, S55), item168 = vis(14497, 7000260, S55), item171 = vis(16611, 400620, S55),
        item170 = vis(14047, FishCustomAssets.GodzillaMini, S58),
        duck = vis(15934, 9000164, S78), item118 = vis(15940, 7000550, S78),
        item121 = vis(16126, 55127, S66), item122 = vis(11132, 7000528, S66), item126 = vis(nil, 40095, S55),
    },
    ItemColors = {
        item152 = { 110, 220, 100, 255 }, item153 = { 190, 215, 240, 255 }, item154 = { 255, 205, 65, 255 },
        item155 = { 100, 110, 130, 255 }, item156 = { 220, 220, 220, 255 }, item157 = { 190, 215, 240, 255 },
        item158 = { 255, 205, 65, 255 },  item159 = { 255, 120, 55, 255 },  item160 = { 235, 80, 80, 255 },
        item161 = { 150, 200, 255, 255 }, item162 = { 230, 185, 110, 255 }, item163 = { 130, 220, 255, 255 },
        item164 = { 255, 240, 95, 255 },  item165 = { 255, 205, 65, 255 },  item166 = { 255, 120, 55, 255 },
        item167 = { 110, 220, 100, 255 }, item168 = { 255, 160, 190, 255 }, item169 = { 150, 220, 255, 255 },
        item170 = { 100, 210, 130, 255 }, item171 = { 255, 100, 100, 255 }, abeShotgun = { 235, 150, 90, 255 },
    },
    Special = {
        wings = { Mesh = 'official://mesh/59482', Socket = 'origin', Offset = { x = 0, y = 1, z = -0.3 }, Scale = S78 },
        godzilla = {
            Mesh = FishCustomAssets.GodzillaMini, UnitType = 'AnimatedUnit',
            AttackAnim = FishCustomAssets.GodzillaMiniAttackAnim,
            Socket = 'origin', Offset = { x = 0, y = 1, z = -0.3 }, Scale = S58,
        },
    },
}

for _, id in ipairs({ 'item135', 'item152', 'item153', 'item154', 'item155', 'item156' }) do
    Assets.ItemVisuals[id] = MELEE_DAGGER
end
for _, id in ipairs({ 'item136', 'item157', 'item158', 'item159', 'item160', 'item161' }) do
    Assets.ItemVisuals[id] = MELEE_AXE
end

--- 显示层补全：只补图标 / 模型 / 颜色，判定数值一个都不碰（重复 apply 保持幂等）。
function Assets.apply(cfg)
    for _, fish in pairs(cfg.Fish) do
        fish.VisualColor = fish.VisualColor or Assets.Tiers[fish.Tier]
    end
    for id, item in pairs(cfg.Items.Definitions) do
        local category = Assets.Categories[item.Type]
        if category then
            local fish = cfg.Fish[id]
            local override = Assets.ItemVisuals[id]
            item.Icon = item.Icon or (override and override.Icon) or (fish and 'official://image/11164' or category.Icon)
            item.Visual = item.Visual or override or category
            item.IconColor = item.IconColor or Assets.ItemColors[id]
                or (fish and fish.VisualColor) or { 255, 255, 255, 255 }
        end
    end
end

return Assets
