-- 跨设施交互气泡互斥仲裁（ADR-0013 / #410）：
-- 在全图 5 类设施（商店/渔民/抽奖/烧烤/摆渡）的只读导出坐标中选出距离当前角色最近的唯一激活锚点，
-- 防止相邻设施或 BodyScale 放大交互半径后出现多个气泡叠字误触。
local BodyScale = require("common.body_scale")
local GameCfg = require("common.game_cfg")
local ZoneMarkers = require("common.zone_markers")
local ViewUtil = require("client.views.view_util")

local InteractPromptArbiter = {}

---@type { name: string, base_radius: number, rank: integer }[]|nil
local cached_facilities = nil

--- 登记一个候选设施；名称或半径非法时跳过（只读导出表可能缺字段）。
---@param list { name: string, base_radius: number, rank: integer }[]
---@param name any
---@param base_radius any
---@param rank integer
local function add_facility(list, name, base_radius, rank)
  if type(name) == "string" and name ~= "" and type(base_radius) == "number" then
    list[#list + 1] = { name = name, base_radius = base_radius, rank = rank }
  end
end

--- 收集商店锚点（决胜序 1）。
---@param list { name: string, base_radius: number, rank: integer }[]
local function collect_shop(list)
  for _, stand in ipairs((GameCfg.Shop and GameCfg.Shop.Stands) or {}) do
    add_facility(list, stand.AnchorName, GameCfg.Shop.Radius, 1)
  end
end

--- 收集渔民锚点（决胜序 2，一名 NPC 可有多个锚点）。
---@param list { name: string, base_radius: number, rank: integer }[]
local function collect_fishermen(list)
  for _, npc in ipairs((GameCfg.Interact and GameCfg.Interact.Fishermen) or {}) do
    for _, name in ipairs(npc.AnchorNames or {}) do
      add_facility(list, name, GameCfg.Interact.Fisherman.Radius, 2)
    end
  end
end

--- 收集抽奖机锚点（决胜序 3，锚点名由配置函数在期构建时产出）。
---@param list { name: string, base_radius: number, rank: integer }[]
local function collect_lottery(list)
  local machine_anchors = GameCfg.Lottery and GameCfg.Lottery.machine_anchors
  local names = machine_anchors and machine_anchors() or nil
  for _, name in ipairs(names or {}) do
    add_facility(list, name, GameCfg.Lottery.Radius, 3)
  end
end

--- 收集烧烤点锚点（决胜序 4）。
---@param list { name: string, base_radius: number, rank: integer }[]
local function collect_grill(list)
  for _, point in ipairs((GameCfg.Grill and GameCfg.Grill.Points) or {}) do
    add_facility(list, point.AnchorName, GameCfg.Grill.Radius, 4)
  end
end

--- 收集摆渡锚点（决胜序 5，往返各一，半径随航线各自配置）。
---@param list { name: string, base_radius: number, rank: integer }[]
local function collect_ferry(list)
  for _, route in ipairs((GameCfg.Ferry and GameCfg.Ferry.Routes) or {}) do
    local outbound, inbound = route.Outbound, route.Return
    if outbound then add_facility(list, outbound.AnchorName, outbound.Radius, 5) end
    if inbound then add_facility(list, inbound.AnchorName, inbound.Radius, 5) end
  end
end

--- 构建全图 5 类设施的扁平配置清单并缓存，避免心跳热路径重复遍历配置与分配临时表。
---@return { name: string, base_radius: number, rank: integer }[]
local function facility_list()
  if cached_facilities then return cached_facilities end
  local list = {}
  collect_shop(list)
  collect_fishermen(list)
  collect_lottery(list)
  collect_grill(list)
  collect_ferry(list)
  cached_facilities = list
  return list
end

--- 候选是否优于当前最优：先比平距，平距相同再比设施决胜序，最后比锚点名以保证结果唯一。
---@param candidate { name: string, dist_sq: number, rank: integer }
---@param best { name: string|nil, dist_sq: number, rank: integer }
---@return boolean
local function anchor_better(candidate, best)
  if candidate.dist_sq < best.dist_sq - 1e-9 then return true end
  if math.abs(candidate.dist_sq - best.dist_sq) > 1e-9 then return false end
  if candidate.rank ~= best.rank then return candidate.rank < best.rank end
  return candidate.name < tostring(best.name)
end

--- 在只读导出坐标表里扫一遍候选设施，返回唯一最近的入圈锚点名；未导出或平距非法的锚点不参与。
---@param position any
---@param positions table
---@param scale_factor number
---@return string|nil
local function nearest_in_radius(position, positions, scale_factor)
  local best = { name = nil, dist_sq = math.huge, rank = 99 }
  for _, entry in ipairs(facility_list()) do
    local center = positions[entry.name]
    if center ~= nil then
      local dist_sq = ViewUtil.distance_sq_xz(position, center)
      if dist_sq ~= nil then
        local radius = entry.base_radius * scale_factor
        local candidate = { name = entry.name, dist_sq = dist_sq, rank = entry.rank }
        if dist_sq <= radius * radius and anchor_better(candidate, best) then
          best = candidate
        end
      end
    end
  end
  return best.name
end

--- 在全图 5 类交互设施中选出距离当前角色最近的唯一激活锚点名。
--- 按各设施基础半径乘当前角色 BodyScale 交互半径倍率判入圈，平距按 shop < fisherman < lottery < grill < ferry 决胜。
---@param position any
---@param character any
---@return string|nil
function InteractPromptArbiter.nearest_anchor(position, character)
  if position == nil or not ZoneMarkers.ready then
    return nil
  end
  local positions = ZoneMarkers.anchor_positions
  if type(positions) ~= "table" then
    return nil
  end
  return nearest_in_radius(position, positions, BodyScale.interaction_radius(character, 1))
end

--- 判断目标锚点是否拥有当前跨设施互斥提示权；未就绪、名称非法或导出表缺锚点一律拒绝。
---@param position any
---@param character any
---@param anchor_name string|nil
---@return boolean
function InteractPromptArbiter.is_exclusive(position, character, anchor_name)
  if type(anchor_name) ~= "string" or anchor_name == "" then
    return false
  end
  if not ZoneMarkers.ready then
    return false
  end
  local positions = ZoneMarkers.anchor_positions
  if type(positions) ~= "table" or positions[anchor_name] == nil then
    return false
  end
  return InteractPromptArbiter.nearest_anchor(position, character) == anchor_name
end

return InteractPromptArbiter
