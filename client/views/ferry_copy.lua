-- 摆渡客户端水陆自适应文案与提示格式化（L2 client.views，按 VehicleKind 分流车/船表述）。
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
local GameCfg = require("common.rules.game_cfg")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")

local FerryCopy = {}

-- 顶栏倒计时胶囊上方常驻警告文案（规格定案原文，水陆共用）。
FerryCopy.WARNING_TEXT = "中途下车（船），概不负责！"

local VEHICLE_COPY = {
  cart = {
    board_paid = "船票已交，%s 秒后发车",
    embarked = "已登上摆渡车",
    dismounted = "已下车",
    dismount_btn = "下车",
    teleport_board = "传送失败，船票已退",
    not_aboard_dismount = "你当前不在车上",
    waiting_fmt = "等同车乘客载入%s %d 秒",
    sailing_fmt = "前往%s行驶中 %d 秒",
    prompt_board = "ferry_cart",
    prompt_hitch = "ferry_cart_hitch",
    prompt_return = "ferry_cart_return",
    fail = {
      ticket = "需要本区船票（本区首领信物喂钓鱼佬可换）",
      coin = "金币不够，司机不发车",
      range = "离车太远了",
      sailing = "这条航线已经在行驶或倒计时了，等下一班",
      not_aboard = "没赶上车，船票已退",
      anchor = "航班取消，船票已退",
      interrupted = "上次航班已取消，船票已退",
      downed_evac = "乘车途中倒地，已送回出发区",
      downed = "当前状态无法上车",
      watchdog = "行驶异常，船票已退",
    },
  },
  boat = {
    board_paid = "船票已交，%s 秒后开船",
    embarked = "已登上摆渡船",
    dismounted = "已下船",
    dismount_btn = "下船",
    teleport_board = "传送失败，船票已退",
    not_aboard_dismount = "你当前不在船上",
    waiting_fmt = "等同船乘客载入%s %d 秒",
    sailing_fmt = "前往%s航行中 %d 秒",
    prompt_board = "ferry_boat",
    prompt_hitch = "ferry_boat_hitch",
    prompt_return = "ferry_boat_return",
    fail = {
      ticket = "需要本区船票（本区首领信物喂钓鱼佬可换）",
      coin = "金币不够，船家不开船",
      range = "离船太远了",
      sailing = "这条航线已经在航行或倒计时了，等下一班",
      not_aboard = "没赶上船，船票已退",
      anchor = "航班取消，船票已退",
      interrupted = "上次航班已取消，船票已退",
      downed_evac = "乘船途中倒地，已送回出发区",
      downed = "当前状态无法登船",
      watchdog = "航行异常，船票已退",
    },
  },
}

local COMMON_FAIL_REASONS = {
  route = "当前航线暂不可用，请稍后再试",
  pending = "上一趟摆渡还没结清，稍后再试",
  mid_voyage = "中途下车（船），概不负责！已送回出发区",
  cooldown = "操作太快了，稍后再试",
}

---@class FerryVehicleCopy
---@field board_paid string
---@field embarked string
---@field dismounted string
---@field dismount_btn string
---@field teleport_board string
---@field not_aboard_dismount string
---@field waiting_fmt string
---@field sailing_fmt string
---@field prompt_board string
---@field prompt_hitch string
---@field prompt_return string
---@field fail table<string, string>

---@param route_or_id table|string|nil
---@return FerryVehicleCopy
function FerryCopy.of(route_or_id)
  local kind = FerryVehicleRules.resolve_vehicle_kind(route_or_id)
  return VEHICLE_COPY[kind] or VEHICLE_COPY.boat
end

---@param route_id string|nil
---@param action string|nil
---@return string
function FerryCopy.zone_name(route_id, action)
  local route = GameCfg.Ferry.route(route_id)
  if not route then return "目的地" end
  local zone_id = action == "Return" and route.FromZoneId or route.ToZoneId
  for _, zone in ipairs(GameCfg.Zones) do
    if zone.Id == zone_id then return zone.Name end
  end
  return zone_id
end

---@param route_or_id table|string|nil
---@param role "outbound"|"hitchhike"|"return"
---@return string
function FerryCopy.prompt_text(route_or_id, role)
  local copy = FerryCopy.of(route_or_id)
  ---@type string
  local kind = copy.prompt_board
  if role == "hitchhike" then
    kind = copy.prompt_hitch
  elseif role == "return" then
    kind = copy.prompt_return
  end
  return InteractPromptArbiter.facility_prompt(kind)
end

---@param route_id string
---@param phase string|nil
---@param remaining number
---@return string, string
function FerryCopy.countdown_texts(route_id, phase, remaining)
  local copy = FerryCopy.of(route_id)
  ---@type string
  local format = "前往%s %d 秒"
  if phase == "sailing" then
    format = copy.sailing_fmt
  elseif phase == "waiting" then
    format = copy.waiting_fmt
  end
  local text = string.format(format, FerryCopy.zone_name(route_id), math.ceil(remaining))
  return text, copy.dismount_btn
end

---@param result table
---@return string|nil
function FerryCopy.result_notice(result)
  local copy = FerryCopy.of(result.route_id)
  if result.ok then
    if result.action == "Board" then
      return result.seconds == nil
        and ("已经到" .. FerryCopy.zone_name(result.route_id) .. "了")
        or string.format(copy.board_paid, tostring(result.seconds))
    elseif result.action == "Return" then
      return "已经回到" .. FerryCopy.zone_name(result.route_id, "Return") .. "，金币 -" .. tostring(result.price)
    elseif result.action == "Embark" then
      return copy.embarked
    elseif result.action == "Dismount" then
      return copy.dismounted
    end
    return nil
  end
  return result.reason == "teleport"
    and (result.action == "Board" and copy.teleport_board or "传送失败，金币已退")
    or (result.action == "Dismount" and result.reason == "not_aboard" and copy.not_aboard_dismount)
    or COMMON_FAIL_REASONS[result.reason] or copy.fail[result.reason] or "摆渡暂时不可用"
end

return FerryCopy
