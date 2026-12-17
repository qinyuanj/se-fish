-- 47 种已导入自定义鱼模型、2 个摆渡载具与哥斯拉挂件的集中资产配置与统一网格解析（L5 common.cfg）。
-- 纯表与纯函数，加载期不访问引擎 Service；模型 URI 真源见 docs/art-model-inventory.md 与 data/CustomAsset.lua。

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

local M = {
    GroupAAnims = { idle = 'Swim_1', move = 'Swim_2', attack = 'Attack_Bite' },
    Ferry = {
        cart = 'custom://0h573rCD5r3yi1Qqp',
        cart_skin = 'custom://0h573rePgPFo2rgq4',
        boat = 'custom://0h573nzXec7leJ4jq',
        boat_skin = 'custom://0h573oIByazd0OB0V',
    },
    -- 极品自定义鱼统一金色特效配置（#435 实机探针锁定唯一选型：OfficialAsset.effect["金光点点"]）
    PrimeVfx = {
        Name = '金光点点', EffectId = 'official://effect/432',
        Duration = -1, ForceLoop = true, LiveScale = 0.8, GroundScale = 1.40,
    },
    ---@type table<string, FishCustomAssetEntry>
    Entries = {},
    ---@type table<string, FishCustomAssetEntry>
    BySpeciesId = {},
}

---@param group 'A'|'B'|'C'
---@param default_anims FishAnimClips?
---@param rows table[]
local function register_entries(group, default_anims, rows)
    for _, row in ipairs(rows) do
        local id, hash, ids, extra = row[1], row[2], row[3], row[4]
        ---@type FishCustomAssetEntry
        local entry = {
            AssetName = id,
            Mesh = 'custom://' .. hash,
            AnimGroup = group,
            Anims = (extra and extra.anims) or default_anims,
            PoseProfile = extra and extra.pose or nil,
            SpeciesIds = ids,
        }
        M.Entries[id] = entry
        for _, species_id in ipairs(ids) do M.BySpeciesId[species_id] = entry end
    end
end

-- 组 A：通用鱼类 3 动画（25 种；item11 极品鲈鱼归 fish_004，item10 极品鲶鱼归 fish_005）
register_entries('A', M.GroupAAnims, {
    { 'fish_001', '0h573vyTyI4YdAO8s', { 'tilapia', 'item7' } },
    { 'fish_002', '0h573zlC3XBo9cItU', { 'carp', 'item8' } },
    { 'fish_003', '0h5743hWoEyCawa4k', { 'knifeFish', 'item9' } },
    { 'fish_004', '0h5749JcVMVIup0vY', { 'bass', 'item11' } },
    { 'fish_005', '0h574DUfKQ3x1SWHW', { 'catfish', 'item10' } },
    { 'fish_006', '0h574I3FO2ErGuHmT', { 'goldfish', 'item12' } },
    { 'fish_007', '0h574MOedERH1NUXg', { 'eel' } },
    { 'fish_026', '0h575SljDUkjJoCWq', { 'item50', 'item56' } },
    { 'fish_027', '0h575X0lrkqxrkq3c', { 'item51', 'item57' } },
    { 'fish_028', '0h577DWgeHrBiTYlI', { 'item52', 'item58' } },
    { 'fish_029', '0h577HBBKayovrwBd', { 'item53', 'item59' } },
    { 'fish_030', '0h575hHkjvUmDM1S9', { 'item54', 'item60' } },
    { 'fish_031', '0h575l9fHnBOuhgSB', { 'fish31Elite' } },
    { 'fish_032', '0h575pPM1xVMfxYTS', { 'fish32Boss' } },
    { 'fish_034', '0h577KZnSt5fRJ6Dq', { 'item66', 'item72' } },
    { 'fish_035', '0h5761WbtKvtd1uMu', { 'item67', 'item73' } },
    { 'fish_036', '0h5765gCtrp83PO7u', { 'item68', 'item74' } },
    { 'fish_037', '0h5769lEsexstcd58', { 'item69', 'item75' } },
    { 'fish_038', '0h576EM4QRH9BS09F', { 'item70', 'item76' } },
    { 'fish_039', '0h577NcfEHNBxdNsK', { 'fish39Elite' } },
    { 'fish_040', '0h576N5OG8LIYRyZo', { 'fish40Boss' } },
    { 'fish_052', '0h577SuctlWOCmEdA', { 'item100', 'item106' } },
    { 'fish_053', '0h576k80960uaUU6c', { 'item101', 'item107' } },
    { 'fish_054', '0h576o5PlYtvQ8DBk', { 'item102', 'item108' } },
    { 'fish_055', '0h576rzBGgI7VxKGb', { 'fish55Elite' } },
})

-- 组 B：独立专属动画（6 种）
register_entries('B', nil, {
    { 'fish_015', '0h574nOwvGlRkROpR', { 'fish15Elite' }, { anims = { attack = { 'fish_015_a_attack_1', 'fish_015_a_attack_2' }, walk = 'fish_015_a_walk' } } },
    { 'fish_024', '0h575LQxQxQaIGF15', { 'fish24Boss' }, { anims = { attack = 'fish_024_a_attack', walk = 'fish_024_a_walk' } } },
    { 'fish_056', '0h576wxaCb0l7b0m2', { 'fish56Boss' }, { anims = { attack = 'fish_056_a_attack', walk = 'fish_056_a_walk' } } },
    { 'fish_033', '0h575tTkJQvwpw5Ic', { 'item65', 'item71' }, { anims = { walk = 'fish_033_a_walk' } } },
    { 'fish_042', '0h576RFkJMUUJSMWl', { 'item82', 'item88' }, { anims = { walk = 'fish_042_a_walk' } } },
    { 'fish_051', '0h576cZCngziPZ1fn', { 'item99', 'item105' }, { anims = { walk = 'fish_051_a_walk' } } },
})

-- 组 C：无动画活体生物（16 种）
register_entries('C', nil, {
    { 'fish_009', '0h574Q0uz6IFpOE1e', { 'shrimp', 'rareShrimp' } },
    { 'fish_010', '0h574TemqjCjL2fYZ', { 'riverShrimp', 'rareRiverShrimp' } },
    { 'fish_011', '0h574Xi6yUuClmFe6', { 'crayfish', 'rareCrayfish' } },
    { 'fish_012', '0h574b3PR7xqojDv4', { 'bostonLobster', 'rareBostonLobster' } },
    { 'fish_013', '0h574edbj0K0kIt2Z', { 'aussieLobster', 'rareAussieLobster' } },
    { 'fish_014', '0h574iIpjOmQiauJJ', { 'milkLobster', 'rareMilkLobster' } },
    { 'fish_017', '0h574s5i6vEHyoOao', { 'item33', 'item39' } },
    { 'fish_018', '0h574vJM41e5EKg5P', { 'item34', 'item40' } },
    { 'fish_019', '0h574yxxslfXKzJWx', { 'item35', 'item41' } },
    { 'fish_020', '0h5754A4pQ9HuFGpA', { 'item36', 'item42' } },
    { 'fish_021', '0h57587tARmGOwZJ9', { 'item37', 'item43' } },
    { 'fish_022', '0h575BT6mcjJWbHAB', { 'item38', 'item44' } },
    { 'fish_023', '0h575GHOqy8fgl516', { 'fish23Elite' }, { pose = 'elite_crab' } },
    { 'fish_025', '0h575OitLdr632Bbr', { 'item49', 'item55' } },
    { 'fish_049', '0h576V4S1K1m3lT0x', { 'item97', 'item103' } },
    { 'fish_050', '0h576YjATSmoddZLy', { 'item98', 'item104' } },
})

-- 迷你哥斯拉挂件与哥斯拉 Boss（fish_056）共用同一模型与吐息动作真源
M.GodzillaMini = M.Entries.fish_056.Mesh
local godzilla_anims = M.Entries.fish_056.Anims
M.GodzillaMiniAttackAnim = assert(godzilla_anims and type(godzilla_anims.attack) == 'string' and godzilla_anims.attack,
    'fish_056 缺少 attack 动作配置')

---@param fish_id_or_species string|table|nil
---@return FishCustomAssetEntry?
function M.get_species_asset(fish_id_or_species)
    if type(fish_id_or_species) == 'string' then return M.BySpeciesId[fish_id_or_species] end
    if type(fish_id_or_species) == 'table' and type(fish_id_or_species.Id) == 'string' then
        return M.BySpeciesId[fish_id_or_species.Id]
    end
    return nil
end

---@param model_or_species string|number|table|nil
---@return string?
function M.resolve_mesh(model_or_species)
    if model_or_species == nil then return nil end
    if type(model_or_species) == 'table' then
        local entry = M.get_species_asset(model_or_species)
        return entry and entry.Mesh or M.resolve_mesh(model_or_species.Model)
    end
    local text = tostring(model_or_species)
    if text == '' then return nil end
    if text:sub(1, 9) == 'custom://' or text:sub(1, 11) == 'official://' then return text end
    if text:match('^%d+$') then return 'official://mesh/' .. text end
    local by_id = M.BySpeciesId[text]
    return by_id and by_id.Mesh or ('official://mesh/' .. text)
end

---@param uri_or_species string|number|table|nil
---@return boolean
function M.is_custom_mesh(uri_or_species)
    local uri = type(uri_or_species) == 'table' and M.resolve_mesh(uri_or_species) or uri_or_species
    return type(uri) == 'string' and uri:sub(1, 9) == 'custom://'
end

--- 必须同时满足「属于已导入 47 种自定义鱼」且「Tier == 'rare'（极品）」。
---@param species_or_id table|string|nil
---@param fish_table? table<string, table>
---@return boolean
function M.should_attach_prime_vfx(species_or_id, fish_table)
    local species = type(species_or_id) == 'table' and species_or_id
        or (type(species_or_id) == 'string' and type(fish_table) == 'table' and fish_table[species_or_id] or nil)
    return type(species) == 'table' and species.Tier == 'rare' and M.get_species_asset(species) ~= nil
end

local display_scale = FishDisplayScale.bind(M)
M.Scale, M.OfficialFishScale = FishDisplayScale.Scale, FishDisplayScale.OfficialFishScale
M.apply_calibration_scale, M.calibration_yaw = FishDisplayScale.apply_calibration_scale, FishDisplayScale.calibration_yaw
M.official_mesh_scale = display_scale.official_mesh_scale
M.resolve_display_scale = display_scale.resolve_display_scale
M.resolve_context_visual = display_scale.resolve_context_visual
M.resolve_live_scale = display_scale.resolve_live_scale
M.resolve_prime_vfx_scale = display_scale.resolve_prime_vfx_scale
M.build_prime_vfx_props = display_scale.build_prime_vfx_props

--- 将 47 种已导入自定义鱼的模型 URI 写入 cfg.Fish（仅改 Model 显示字段，不改任何判定数值）。
---@param cfg table
function M.apply(cfg)
    if type(cfg) ~= 'table' or type(cfg.Fish) ~= 'table' then return end
    for id, species in pairs(cfg.Fish) do
        local entry = M.BySpeciesId[id]
        if entry then species.Model = entry.Mesh end
    end
end

return M
