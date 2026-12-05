local EarlySeafood = require('common.cfg.items.early_seafood')
local LateSeafood = require('common.cfg.items.late_seafood')
local GearAndProps = require('common.cfg.items.gear_and_props')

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
    ---@type table<integer, string>
    SourceIdMap = {},
}

for _, chunk in ipairs({ EarlySeafood, LateSeafood, GearAndProps }) do
    for key, item in pairs(chunk) do
        assert(M.Definitions[key] == nil, 'common/cfg/items.lua: 重复的物品键 ' .. tostring(key))
        M.Definitions[key] = clone_table(item)
    end
end

for key, item in pairs(M.Definitions) do
    M.SourceIdMap[item.SourceId] = key
end

return M
