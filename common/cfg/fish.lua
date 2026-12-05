local chunks = {
  (require('common.cfg.fish.pond_shrimp')),
  (require('common.cfg.fish.crab_forest')),
  (require('common.cfg.fish.beach_reef')),
  (require('common.cfg.fish.volcano')),
}
local function clone(v)
  if type(v) ~= 'table' then return v end
  local t = {}
  for k, x in pairs(v) do t[k] = clone(x) end
  return t
end

local M = {
  ---@type table<string, any>
  Definitions = {},
  ---@type table<string, string>
  SourceIdMap = {},
}

for _, chunk in ipairs(chunks) do
  for key, sp in pairs(chunk) do
    assert(M.Definitions[key] == nil, 'common/cfg/fish.lua: dup ' .. tostring(key))
    M.Definitions[key] = clone(sp)
    M.SourceIdMap[sp.SourceId .. ':' .. sp.Tier] = key
  end
end

return M
