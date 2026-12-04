-- 玩家物品栏子系统公共门面（Skynet 展开模式，L2 server.gameplay.player_tree.inventory）。
local Actions = require("server.gameplay.player_tree.inventory.actions")

local Inventory = {}

Inventory.mount = Actions.mount
Inventory.consume_selected_bait = Actions.consume_selected_bait
Inventory.handle_unready_payload = Actions.handle_unready_payload

return Inventory
