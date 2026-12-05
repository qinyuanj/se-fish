local PondShrimp = require('common.cfg.fish.pond_shrimp')
local CrabForest = require('common.cfg.fish.crab_forest')
local BeachReef = require('common.cfg.fish.beach_reef')
local Volcano = require('common.cfg.fish.volcano')

local function clone_table(src)
    if type(src) ~= 'table' then return src end
    local dst = {}
    for k, v in pairs(src) do
        dst[k] = clone_table(v)
    end
    return dst
end

local M = {
    ---@type table<string, any>
    Definitions = {},
    ---@type table<string, string>
    SourceIdMap = {},
}

for _, chunk in ipairs({ PondShrimp, CrabForest, BeachReef, Volcano }) do
    for key, species in pairs(chunk) do
        assert(M.Definitions[key] == nil, 'common/cfg/fish.lua: 重复的鱼种键 ' .. tostring(key))
        M.Definitions[key] = clone_table(species)
    end
end

for key, species in pairs(M.Definitions) do
    M.SourceIdMap[species.SourceId .. ':' .. species.Tier] = key
end

return M
