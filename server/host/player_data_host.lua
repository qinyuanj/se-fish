-- L4 玩家存档生命周期宿主：仅保留 DataMap 管理、进出服存档加载/释放与 ItemBarState 推送转发，
-- 玩法操作状态机全部归属 L2 server/gameplay/player_tree/inventory/actions.lua（经 inventory.lua 门面暴露）。
local PlayerData = require("server.rules.player_data")

---@class PlayerDataHost
---@field SpokeHost boolean
---@field Save any
---@field remote any
---@field push_item_bar (fun(player: any): boolean)?
---@field zone_snapshot table?
local PlayerDataHost = { SpokeHost = true }
local DataMap = {}

function PlayerDataHost.get_data_inst(_self, player)
  local data = player and DataMap[player.UserId]
  if data and data.Player == player and data.inited and data.load_state == "ready" then
    return data
  end
end

function PlayerDataHost.get_raw_data(_self, player)
  return player and DataMap[player.UserId] or nil
end

function PlayerDataHost:send_item_bar(player, forcePush)
  local data = self:get_data_inst(player)
  if not data then
    return false
  end
  local push = self.push_item_bar
  if type(push) == "function" then
    return forcePush and push(player) == true or false
  end
  print("[PlayerDataHost] 缺少 PlayerTree，无法同步 ItemBarState", player and player.UserId)
  return false
end

function PlayerDataHost:on_player_added(player)
  local current = DataMap[player.UserId]
  if current and current.Player == player then
    return
  end
  if current then
    self:on_player_removing(current.Player)
  end
  local data = PlayerData.new(player, nil, { zone_snapshot = self.zone_snapshot })
  DataMap[player.UserId] = data
  data:init(self.Save ~= nil)
  if self.Save then
    self.Save:load_into(player, data)
  end
end

function PlayerDataHost:on_player_removing(player)
  local data = player and DataMap[player.UserId]
  if data and data.Player == player then
    DataMap[player.UserId] = nil
    if self.Save and type(self.Save.save_leaving) == "function" then
      self.Save:save_leaving(player, data)
    end
    data:destroy()
    if self.Save and type(self.Save.release_session) == "function" then
      self.Save:release_session(player.UserId, player)
    end
  end
end

function PlayerDataHost:stop()
  for user_id, data in pairs(DataMap) do
    DataMap[user_id] = nil
    if type(data) == "table" and type(data.destroy) == "function" then
      pcall(data.destroy, data) -- 停服清理尚未离场玩家的 PlayerData 实例
    end
  end
  self.Save = nil
  self.remote = nil
  self.push_item_bar = nil
  self.zone_snapshot = nil
end

return PlayerDataHost
