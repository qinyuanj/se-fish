-- 玩家药水成长同步（归属 L2 server.gameplay）：
-- 读取 Player 当前体型、血量上限与移速快照，体型表现交 L3 BodyProjection 投影，
-- 血量上限与移速统一经 PlayerLifeController 暴露在 Player 上的入口写入，并在血量超上限时经 life 钳制。

local Number = require("common.rules.number")
local BodyProjection = require("server.host.body_projection")

local PlayerGrowth = {}

--- 体型段 applied 表：成功与失败都回传同样的快照字段。
---@param character any
---@param tree table
---@return table
local function body_applied(character, tree)
  local scale = tree.memos.body_scale:now()
  local capped = tree.memos.body_scale_capped:now()
  local ok, derived_or_err = BodyProjection.apply_body_presentation(character, scale, capped)
  local derived = derived_or_err
  if not ok then
    derived = tree.memos.body_derived:now()
  end
  return {
    Ok = ok,
    Error = (not ok) and tostring(derived_or_err) or nil,
    Scale = scale,
    Health = tree.memos.max_health:now(),
    capped = capped,
    derived = derived,
  }
end

--- 血量钳制：上限投影成功后，当前血量超出新上限时经 life 收回。
---@param life table?
---@param player any
---@param tree table
---@param cap number
local function clamp_health(life, player, tree, cap)
  local current = tree.states.health and tree.states.health:now()
  if not life then
    return
  end
  if not Number.is_finite_number(current) then
    return
  end
  if current <= cap then
    return
  end
  life:set_health(player, cap)
end

--- 血量上限投影：非法上限直接判失败，合法上限向下取整后统一经 Player 控制器入口写入。
---@param tree table
---@param life table?
---@param player any
---@return boolean ok, string|nil err
local function apply_health(tree, life, player)
  local cap = tree.memos.max_health:now()
  if not Number.is_finite_number(cap) or cap < 1 then
    return false, "bad-max"
  end
  cap = math.floor(cap)
  if type(tree.sync_controller_max_health) ~= "function" then
    return false, "no-sync-max-health"
  end
  local ok, err = tree:sync_controller_max_health(cap)
  if not ok then
    return false, err
  end
  clamp_health(life, player, tree, cap)
  return true, nil
end

--- 汇总三段投影的失败原因，并回写 Ok 与拼接后的 Error。
---@param applied table
---@param ok_health boolean
---@param health_err any
---@param ok_speed boolean
---@param speed_err any
---@return table
local function finalize(applied, ok_health, health_err, ok_speed, speed_err)
  local errors = {}
  if not applied.Ok then
    errors[#errors + 1] = tostring(applied.Error)
  end
  if not ok_health then
    errors[#errors + 1] = "MaxHealth:" .. tostring(health_err)
  end
  if not ok_speed then
    errors[#errors + 1] = tostring(speed_err)
  end
  applied.Ok = #errors == 0
  if not applied.Ok then
    applied.Error = table.concat(errors, "; ")
  end
  return applied
end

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
    applied = body_applied(character, tree)
  end
  local ok_health, health_err = apply_health(tree, life, player)
  local ok_speed = false
  local speed_err = "no-apply-walk"
  if type(tree.apply_walk) == "function" then
    local ok_w, err_w = tree:apply_walk()
    ok_speed = ok_w == true
    speed_err = err_w
  end
  return finalize(applied, ok_health, health_err, ok_speed, speed_err)
end

return PlayerGrowth
