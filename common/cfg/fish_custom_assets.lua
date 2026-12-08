-- 47 种已导入自定义鱼模型、2 个摆渡载具与哥斯拉挂件的集中资产配置与统一网格解析。
-- 归属 L6（common.cfg），不依赖任何高层模块；纯表与纯函数，加载期不访问引擎 Service。
-- 模型 URI 真源见 docs/art-model-inventory.md 与 data/CustomAsset.lua。

---@class FishAnimClips
---@field idle? string
---@field move? string
---@field walk? string
---@field attack? string|string[]

---@class FishCalibration
---@field Scale? number|{ x: number, y: number, z: number }
---@field YawOffset? number

---@class FishCustomAssetEntry
---@field AssetName string
---@field Mesh string
---@field AnimGroup 'A'|'B'|'C'
---@field Anims? FishAnimClips
---@field PoseProfile? 'elite_crab'
---@field SpeciesIds string[]
---@field LiveScale? number
---@field HeldScale? number
---@field GroundScale? number
---@field GrillScale? number
---@field PreviewScale? number
---@field Calibration? FishCalibration

local FishDisplayScale = require('common.cfg.fish_display_scale')

local M = {}

M.GroupAAnims = {
    idle = 'Swim_1',
    move = 'Swim_2',
    attack = 'Attack_Bite',
}

M.Ferry = {
    cart = 'custom://0h573rCD5r3yi1Qqp',
    boat = 'custom://0h573nzXec7leJ4jq',
}

-- 极品自定义鱼统一金色特效配置（#435 实机探针锁定唯一选型：OfficialAsset.effect["金光点点"]）
M.PrimeVfx = {
    Name = '金光点点',
    EffectId = 'official://effect/432',
    Duration = -1,
    ForceLoop = true,
    LiveScale = 0.8,
    GroundScale = 1.40,
}

---@type table<string, FishCustomAssetEntry>
M.Entries = {
    -- 组 A：通用鱼类 3 动画（25 种）
    fish_001 = { AssetName = 'fish_001', Mesh = 'custom://0h573vyTyI4YdAO8s', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'tilapia', 'item7' } },
    fish_002 = { AssetName = 'fish_002', Mesh = 'custom://0h573zlC3XBo9cItU', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'carp', 'item8' } },
    fish_003 = { AssetName = 'fish_003', Mesh = 'custom://0h5743hWoEyCawa4k', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'knifeFish', 'item9' } },
    -- item11（极品鲈鱼）原表 SourceId=5，按鱼名归位到 fish_004；item10（极品鲶鱼）原表 SourceId=4，按鱼名归位到 fish_005
    fish_004 = { AssetName = 'fish_004', Mesh = 'custom://0h5749JcVMVIup0vY', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'bass', 'item11' } },
    fish_005 = { AssetName = 'fish_005', Mesh = 'custom://0h574DUfKQ3x1SWHW', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'catfish', 'item10' } },
    fish_006 = { AssetName = 'fish_006', Mesh = 'custom://0h574I3FO2ErGuHmT', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'goldfish', 'item12' } },
    fish_007 = { AssetName = 'fish_007', Mesh = 'custom://0h574MOedERH1NUXg', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'eel' } },
    fish_026 = { AssetName = 'fish_026', Mesh = 'custom://0h575SljDUkjJoCWq', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item50', 'item56' } },
    fish_027 = { AssetName = 'fish_027', Mesh = 'custom://0h575X0lrkqxrkq3c', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item51', 'item57' } },
    fish_028 = { AssetName = 'fish_028', Mesh = 'custom://0h577DWgeHrBiTYlI', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item52', 'item58' } },
    fish_029 = { AssetName = 'fish_029', Mesh = 'custom://0h577HBBKayovrwBd', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item53', 'item59' } },
    fish_030 = { AssetName = 'fish_030', Mesh = 'custom://0h575hHkjvUmDM1S9', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item54', 'item60' } },
    fish_031 = { AssetName = 'fish_031', Mesh = 'custom://0h575l9fHnBOuhgSB', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'fish31Elite' } },
    fish_032 = { AssetName = 'fish_032', Mesh = 'custom://0h575pPM1xVMfxYTS', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'fish32Boss' } },
    fish_034 = { AssetName = 'fish_034', Mesh = 'custom://0h577KZnSt5fRJ6Dq', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item66', 'item72' } },
    fish_035 = { AssetName = 'fish_035', Mesh = 'custom://0h5761WbtKvtd1uMu', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item67', 'item73' } },
    fish_036 = { AssetName = 'fish_036', Mesh = 'custom://0h5765gCtrp83PO7u', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item68', 'item74' } },
    fish_037 = { AssetName = 'fish_037', Mesh = 'custom://0h5769lEsexstcd58', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item69', 'item75' } },
    fish_038 = { AssetName = 'fish_038', Mesh = 'custom://0h576EM4QRH9BS09F', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item70', 'item76' } },
    fish_039 = { AssetName = 'fish_039', Mesh = 'custom://0h577NcfEHNBxdNsK', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'fish39Elite' } },
    fish_040 = { AssetName = 'fish_040', Mesh = 'custom://0h576N5OG8LIYRyZo', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'fish40Boss' } },
    fish_052 = { AssetName = 'fish_052', Mesh = 'custom://0h577SuctlWOCmEdA', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item100', 'item106' } },
    fish_053 = { AssetName = 'fish_053', Mesh = 'custom://0h576k80960uaUU6c', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item101', 'item107' } },
    fish_054 = { AssetName = 'fish_054', Mesh = 'custom://0h576o5PlYtvQ8DBk', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'item102', 'item108' } },
    fish_055 = { AssetName = 'fish_055', Mesh = 'custom://0h576rzBGgI7VxKGb', AnimGroup = 'A', Anims = M.GroupAAnims, SpeciesIds = { 'fish55Elite' } },

    -- 组 B：独立专属动画（6 种）
    fish_015 = {
        AssetName = 'fish_015',
        Mesh = 'custom://0h574nOwvGlRkROpR',
        AnimGroup = 'B',
        Anims = { attack = { 'fish_015_a_attack_1', 'fish_015_a_attack_2' }, walk = 'fish_015_a_walk' },
        SpeciesIds = { 'fish15Elite' },
    },
    fish_024 = {
        AssetName = 'fish_024',
        Mesh = 'custom://0h575LQxQxQaIGF15',
        AnimGroup = 'B',
        Anims = { attack = 'fish_024_a_attack', walk = 'fish_024_a_walk' },
        SpeciesIds = { 'fish24Boss' },
    },
    fish_056 = {
        AssetName = 'fish_056',
        Mesh = 'custom://0h576wxaCb0l7b0m2',
        AnimGroup = 'B',
        Anims = { attack = 'fish_056_a_attack', walk = 'fish_056_a_walk' },
        SpeciesIds = { 'fish56Boss' },
    },
    fish_033 = {
        AssetName = 'fish_033',
        Mesh = 'custom://0h575tTkJQvwpw5Ic',
        AnimGroup = 'B',
        Anims = { walk = 'fish_033_a_walk' },
        SpeciesIds = { 'item65', 'item71' },
    },
    fish_042 = {
        AssetName = 'fish_042',
        Mesh = 'custom://0h576RFkJMUUJSMWl',
        AnimGroup = 'B',
        Anims = { walk = 'fish_042_a_walk' },
        SpeciesIds = { 'item82', 'item88' },
    },
    fish_051 = {
        AssetName = 'fish_051',
        Mesh = 'custom://0h576cZCngziPZ1fn',
        AnimGroup = 'B',
        Anims = { walk = 'fish_051_a_walk' },
        SpeciesIds = { 'item99', 'item105' },
    },

    -- 组 C：无动画活体生物（16 种）
    fish_009 = { AssetName = 'fish_009', Mesh = 'custom://0h574Q0uz6IFpOE1e', AnimGroup = 'C', SpeciesIds = { 'shrimp', 'rareShrimp' } },
    fish_010 = { AssetName = 'fish_010', Mesh = 'custom://0h574TemqjCjL2fYZ', AnimGroup = 'C', SpeciesIds = { 'riverShrimp', 'rareRiverShrimp' } },
    fish_011 = { AssetName = 'fish_011', Mesh = 'custom://0h574Xi6yUuClmFe6', AnimGroup = 'C', SpeciesIds = { 'crayfish', 'rareCrayfish' } },
    fish_012 = { AssetName = 'fish_012', Mesh = 'custom://0h574b3PR7xqojDv4', AnimGroup = 'C', SpeciesIds = { 'bostonLobster', 'rareBostonLobster' } },
    fish_013 = { AssetName = 'fish_013', Mesh = 'custom://0h574edbj0K0kIt2Z', AnimGroup = 'C', SpeciesIds = { 'aussieLobster', 'rareAussieLobster' } },
    fish_014 = { AssetName = 'fish_014', Mesh = 'custom://0h574iIpjOmQiauJJ', AnimGroup = 'C', SpeciesIds = { 'milkLobster', 'rareMilkLobster' } },
    fish_017 = { AssetName = 'fish_017', Mesh = 'custom://0h574s5i6vEHyoOao', AnimGroup = 'C', SpeciesIds = { 'item33', 'item39' } },
    fish_018 = { AssetName = 'fish_018', Mesh = 'custom://0h574vJM41e5EKg5P', AnimGroup = 'C', SpeciesIds = { 'item34', 'item40' } },
    fish_019 = { AssetName = 'fish_019', Mesh = 'custom://0h574yxxslfXKzJWx', AnimGroup = 'C', SpeciesIds = { 'item35', 'item41' } },
    fish_020 = { AssetName = 'fish_020', Mesh = 'custom://0h5754A4pQ9HuFGpA', AnimGroup = 'C', SpeciesIds = { 'item36', 'item42' } },
    fish_021 = { AssetName = 'fish_021', Mesh = 'custom://0h57587tARmGOwZJ9', AnimGroup = 'C', SpeciesIds = { 'item37', 'item43' } },
    fish_022 = { AssetName = 'fish_022', Mesh = 'custom://0h575BT6mcjJWbHAB', AnimGroup = 'C', SpeciesIds = { 'item38', 'item44' } },
    fish_023 = { AssetName = 'fish_023', Mesh = 'custom://0h575GHOqy8fgl516', AnimGroup = 'C', PoseProfile = 'elite_crab', SpeciesIds = { 'fish23Elite' } },
    fish_025 = { AssetName = 'fish_025', Mesh = 'custom://0h575OitLdr632Bbr', AnimGroup = 'C', SpeciesIds = { 'item49', 'item55' } },
    fish_049 = { AssetName = 'fish_049', Mesh = 'custom://0h576V4S1K1m3lT0x', AnimGroup = 'C', SpeciesIds = { 'item97', 'item103' } },
    fish_050 = { AssetName = 'fish_050', Mesh = 'custom://0h576YjATSmoddZLy', AnimGroup = 'C', SpeciesIds = { 'item98', 'item104' } },
}

-- 迷你哥斯拉挂件与哥斯拉 Boss（fish_056）共用同一模型与吐息动作真源
M.GodzillaMini = M.Entries.fish_056.Mesh
local godzilla_anims = M.Entries.fish_056.Anims
M.GodzillaMiniAttackAnim = assert(godzilla_anims and type(godzilla_anims.attack) == 'string' and godzilla_anims.attack,
    'fish_056 缺少 attack 动作配置')

---@type table<string, FishCustomAssetEntry>
M.BySpeciesId = {}

for _, entry in pairs(M.Entries) do
    for _, species_id in ipairs(entry.SpeciesIds) do
        M.BySpeciesId[species_id] = entry
    end
end

--- 按鱼种 ID 或 species 表取自定义资产条目；未导入的 9 种返回 nil。
---@param fish_id_or_species string|table|nil
---@return FishCustomAssetEntry?
function M.get_species_asset(fish_id_or_species)
    if type(fish_id_or_species) == 'string' then
        return M.BySpeciesId[fish_id_or_species]
    end
    if type(fish_id_or_species) == 'table' then
        local id = fish_id_or_species.Id
        if type(id) == 'string' then
            return M.BySpeciesId[id]
        end
    end
    return nil
end

--- 统一解析模型为完整资产 URI（custom://... 或 official://...）。
---@param model_or_species string|number|table|nil
---@return string?
function M.resolve_mesh(model_or_species)
    if model_or_species == nil then
        return nil
    end
    if type(model_or_species) == 'table' then
        local entry = M.get_species_asset(model_or_species)
        if entry then
            return entry.Mesh
        end
        return M.resolve_mesh(model_or_species.Model)
    end
    local text = tostring(model_or_species)
    if text == '' then
        return nil
    end
    if text:sub(1, 9) == 'custom://' or text:sub(1, 11) == 'official://' then
        return text
    end
    if text:match('^%d+$') then
        return 'official://mesh/' .. text
    end
    local by_id = M.BySpeciesId[text]
    if by_id then
        return by_id.Mesh
    end
    return 'official://mesh/' .. text
end

--- 判断给定 URI 或 species 表是否指向自定义网格（custom:// 前缀）。
---@param uri_or_species string|number|table|nil
---@return boolean
function M.is_custom_mesh(uri_or_species)
    local uri = type(uri_or_species) == 'table' and M.resolve_mesh(uri_or_species) or uri_or_species
    return type(uri) == 'string' and uri:sub(1, 9) == 'custom://'
end

--- 判断某鱼种是否应挂载极品自定义金色特效：
--- 必须同时满足「属于已导入 47 种自定义鱼」且「Tier == 'rare'（极品）」。
---@param species_or_id table|string|nil
---@param fish_table? table<string, table>
---@return boolean
function M.should_attach_prime_vfx(species_or_id, fish_table)
    local species = type(species_or_id) == 'table' and species_or_id
        or (type(species_or_id) == 'string' and type(fish_table) == 'table' and fish_table[species_or_id] or nil)
    if type(species) ~= 'table' or species.Tier ~= 'rare' then
        return false
    end
    return M.get_species_asset(species) ~= nil
end

local display_scale = FishDisplayScale.bind(M)
M.Scale = FishDisplayScale.Scale
M.OfficialFishScale = FishDisplayScale.OfficialFishScale
M.apply_calibration_scale = FishDisplayScale.apply_calibration_scale
M.calibration_yaw = FishDisplayScale.calibration_yaw
M.official_mesh_scale = display_scale.official_mesh_scale
M.resolve_display_scale = display_scale.resolve_display_scale
M.resolve_context_visual = display_scale.resolve_context_visual
M.resolve_live_scale = display_scale.resolve_live_scale
M.resolve_prime_vfx_scale = display_scale.resolve_prime_vfx_scale
M.build_prime_vfx_props = display_scale.build_prime_vfx_props

--- 将 47 种已导入自定义鱼的模型 URI 写入 cfg.Fish（仅改 Model 显示字段，不改任何判定数值）。
---@param cfg table
function M.apply(cfg)
    if type(cfg) ~= 'table' or type(cfg.Fish) ~= 'table' then
        return
    end
    for id, species in pairs(cfg.Fish) do
        local entry = M.BySpeciesId[id]
        if entry then
            species.Model = entry.Mesh
        end
    end
end

return M
