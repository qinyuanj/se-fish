local chunks = {
  (require('common.cfg.items.early_seafood')),
  (require('common.cfg.items.late_seafood')),
  (require('common.cfg.items.gear_and_props')),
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
  ---@type table<integer, string>
  SourceIdMap = {},
}

for _, chunk in ipairs(chunks) do
  for key, item in pairs(chunk) do
    assert(M.Definitions[key] == nil, 'common/cfg/items.lua: dup ' .. tostring(key))
    M.Definitions[key] = clone(item)
    M.SourceIdMap[item.SourceId] = key
  end
end

return M
