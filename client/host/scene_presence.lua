-- 客户端场景在场查询（L4 宿主边界）：开流式加载后，区域根与场景模型可能尚未流入客户端。
-- 客户端对 World 树的按名查询只允许经过这里，且只在调用时查询、从不缓存单位引用。
local GameCfg = require("common.rules.game_cfg")

local ScenePresence = {}

local function find(world, name, recursive)
  if world == nil or type(name) ~= "string" then return nil end
  local ok, unit = pcall(function() return world:FindFirstChild(name, recursive) end) -- 宿主树查询失败按未加载处理
  return ok and unit or nil
end

local SILHOUETTE_PART_SUFFIXES = { "Base", "Peak", "Acc" }

local function set_unit_visible(unit, visible)
  if unit == nil then return end
  pcall(function()
    if type(unit.SetProperty) == "function" then
      unit:SetProperty("ModelVisible", visible)
    else
      unit.ModelVisible = visible
    end
  end)
end

local function set_silhouette_visible(folder, zone_idx, visible)
  if folder == nil then return end
  for _, suffix in ipairs(SILHOUETTE_PART_SUFFIXES) do
    set_unit_visible(find(folder, "Sil_" .. tostring(zone_idx) .. "_" .. suffix, false), visible)
  end
end

---@class ScenePresenceHandle
---@field zone_loaded fun(zone_id: string): boolean
---@field find_unit fun(name: string): any
---@field sync_silhouettes fun()

---@param world any
---@return ScenePresenceHandle
function ScenePresence.new(world)
  local roots = {}
  local zone_list = {}
  for idx, zone in ipairs(GameCfg.Zones) do
    roots[zone.Id] = zone.SceneRoot
    zone_list[#zone_list + 1] = { idx = idx, id = zone.Id, root = zone.SceneRoot }
  end
  local last_loaded = {}
  local function zone_loaded(zone_id) return find(world, roots[zone_id], false) ~= nil end
  local function sync_silhouettes()
    local sil_root = find(world, "剪影", false)
    if sil_root == nil then return end
    for _, entry in ipairs(zone_list) do
      local loaded = find(world, entry.root, false) ~= nil
      if last_loaded[entry.id] ~= loaded then
        last_loaded[entry.id] = loaded
        set_silhouette_visible(find(sil_root, "剪影_" .. entry.root, false), entry.idx, not loaded)
      end
    end
  end
  return {
    zone_loaded = zone_loaded,
    find_unit = function(name) return find(world, name, true) end,
    sync_silhouettes = sync_silhouettes,
  }
end

return ScenePresence
