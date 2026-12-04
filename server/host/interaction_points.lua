local BodyRead = require("server.host.body_read")
local Number = require("common.rules.number")
local ZoneMarkers = require("common.rules.zone_markers")

-- 交互半径判定：距离落在「角色交互半径 + 配置容差」以内才算够得着。
local function within_interaction_reach(character, point, position, center)
  return Number.flat_distance(position, center)
      <= BodyRead.interaction_radius(character, point.Radius) + (point.Slack or 0)
end

---@class InteractionPoints
---@field zone_snapshot table?
local InteractionPoints = {}

-- 运行期唯一锚点来源是编辑态导出的只读几何表（ADR-0013 / #410）：
-- 场景标记已开启静态优化，游戏内不再创建完整 Unit，不能再用 World 服务按名查单位。
function InteractionPoints.find_anchor(self, name)
  local snapshot = type(self) == "table" and self.zone_snapshot or nil
  local position = ZoneMarkers.anchor_position_of(snapshot, name)
  if not position then
    print("[InteractionPoints] 导出几何缺少锚点", name)
    return nil
  end
  return { Name = name, Position = position }
end

function InteractionPoints:in_range(player, point)
  local character = player and player.Character
  local position = character and character.Position
  if not position then return nil end
  local names = point.AnchorNames or { point.AnchorName }
  for _, name in ipairs(names) do
    local anchor = self:find_anchor(name)
    local center = anchor and anchor.Position
    if center and within_interaction_reach(character, point, position, center) then
      return anchor
    end
  end
  return nil
end

return InteractionPoints
