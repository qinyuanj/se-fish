-- 玩家药水成长同步（归属 L2 server.gameplay）：
-- 读取 PlayerTree 当前体型、血量上限与移速快照，单向调用 L4 AttrLeaf 投影至角色控制器，并在血量超上限时经 life 钳制。

local Number = require("common.number")
local AttrLeaf = require("server.host.attr_leaf")

local PlayerGrowth = {}

---@param tree table?
---@param life table?
---@param player any
---@return table
function PlayerGrowth.apply_growth(tree, life, player)
  if not tree then return { Ok = false, Error = "no-player-tree" } end
  local character = tree.states and tree.states.character and tree.states.character:now()
  local applied
  if not character then
    applied = { Ok = false, Error = "no-character" }
  else
    local scale = tree.memos.body_scale:now()
    local capped = tree.memos.body_scale_capped:now()
    local ok_body, derived_or_err = AttrLeaf.apply_body_presentation(character, scale, capped)
    applied = {
      Ok = ok_body,
      Error = not ok_body and tostring(derived_or_err) or nil,
      Scale = scale,
      Health = tree.memos.max_health:now(),
      capped = capped,
      derived = ok_body and derived_or_err or tree.memos.body_derived:now(),
    }
  end
  local errors = {}
  if not applied.Ok then errors[#errors + 1] = tostring(applied.Error) end
  local cap = tree.memos.max_health:now()
  local ok_health, health_err
  if not Number.is_finite_number(cap) or cap < 1 then
    ok_health, health_err = false, "bad-max"
  else
    cap = math.floor(cap)
    ok_health, health_err = AttrLeaf.apply_max_health(character, cap)
    if ok_health then
      local current = tree.states.health and tree.states.health:now()
      if life and Number.is_finite_number(current) and current > cap then
        life:set_health(player, cap)
      end
    end
  end
  if not ok_health then errors[#errors + 1] = "MaxHealth:" .. tostring(health_err) end
  local ok_speed, speed_err = AttrLeaf.apply_walk_speed(character, tree.memos.walk_speed:now())
  if not ok_speed then errors[#errors + 1] = tostring(speed_err) end
  applied.Ok = #errors == 0
  if not applied.Ok then applied.Error = table.concat(errors, "; ") end
  return applied
end

return PlayerGrowth
