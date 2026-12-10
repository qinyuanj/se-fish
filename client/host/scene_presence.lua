-- 客户端场景在场查询（L4 宿主边界）：开流式加载后，区域根与场景模型可能尚未流入客户端。
-- 客户端对 World 树的按名查询只允许经过这里，且只在调用时查询、从不缓存单位引用。
local GameCfg = require("common.rules.game_cfg")

local ScenePresence = {}

local function find(world, name, recursive)
  if world == nil or type(name) ~= "string" then return nil end
  local ok, unit = pcall(function() return world:FindFirstChild(name, recursive) end) -- 宿主树查询失败按未加载处理
  return ok and unit or nil
end

---@class ScenePresenceHandle
---@field zone_loaded fun(zone_id: string): boolean
---@field find_unit fun(name: string): any

---@param world any
---@return ScenePresenceHandle
function ScenePresence.new(world)
  local roots = {}
  for _, zone in ipairs(GameCfg.Zones) do
    roots[zone.Id] = zone.SceneRoot
  end
  return {
    zone_loaded = function(zone_id) return find(world, roots[zone_id], false) ~= nil end,
    find_unit = function(name) return find(world, name, true) end,
  }
end

return ScenePresence
