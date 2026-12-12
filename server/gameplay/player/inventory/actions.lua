-- 服务端物品栏与道具栏总分发与 Spoke 挂载入口（L2 server.gameplay，从 player_data_host.lua 迁入）：
-- 统一基于 Player 权威状态驱动，协调常规道具栏、扩展背包、世界掉落与 Operate 状态机。
local DeepCopy = require("common.rules.deep_copy")
local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local Spoke = require("common.packages.spoke.api")
local PlayerInventoryExtended = require("server.gameplay.player.inventory.extended")
local PlayerInventoryOperate = require("server.gameplay.player.inventory.operate")
local PlayerInventoryOps = require("server.gameplay.player.inventory.ops")
local PlayerInventoryWorld = require("server.gameplay.player.inventory.world")
local RemoteSend = require("server.host.remote_send")
local WorldSignalRouter = require("server.host.world_signal_router")

local PlayerInventoryActions = {}

local is_positive_int = PlayerInventoryOps.is_positive_int
local save_paused = PlayerInventoryOps.save_paused
local persist_player_data = PlayerInventoryOps.persist_player_data
local item_bar_recd_ok = PlayerInventoryOps.item_bar_recd_ok
local tree_capacities = PlayerInventoryOps.tree_capacities
local decrement_bar_slot = PlayerInventoryOps.decrement_bar_slot

local function has_plain_bait(tree, item_id)
  if type(item_id) ~= "string" then return false end
  local bait = tree.states.bait:now() or {}
  return (bait[item_id] or 0) >= 1
end

local function container_item_count(container, item_id)
  local total = 0
  for _, entry in pairs(container or {}) do
    if type(entry) == "table" and entry.itemId == item_id and (entry.count or 1) > 0 then
      total = total + (entry.count or 1)
    end
  end
  return total
end

local function boss_bait_total(tree, item_id)
  return container_item_count(tree.states.item_bar:now(), item_id)
    + container_item_count(tree.states.backpack:now(), item_id)
end

local function has_bait(tree, item_id)
  if has_plain_bait(tree, item_id) then return true end
  local boss_bait = GameCfg.Casting.BossBait
  return boss_bait ~= nil and boss_bait[item_id] ~= nil and boss_bait_total(tree, item_id) >= 1
end

local function valid_action_value(action, value, tree)
  local bar_cap, pack_cap = tree_capacities(tree)
  if action == "SelectSlot" or action == "DiscardSlot" or action == "EatSlot" then
    return is_positive_int(value) and value <= bar_cap
  end
  if action == "MoveToItemBar" then
    return is_positive_int(value) and value <= pack_cap
  end
  if action == "SelectBait" and value == nil then return true end
  return type(value) == "string" and has_bait(tree, value)
end

local function tree_select_slot(tree, slot)
  local bar_cap = tree_capacities(tree)
  if not is_positive_int(slot) or slot > bar_cap then return false end
  local bar = tree.states.item_bar:now() or {}
  local entry = bar[slot]
  local held = tree.states.held:now() or {}
  local selected = tree.states.selected_slot:now()
  local held_conflict = held.kind ~= "slot" or held.slot ~= slot
  local should_select = (held_conflict or selected ~= slot) and entry and (entry.count or 0) > 0
  Spoke.batch(function()
    if should_select then
      tree:set_selected_slot(slot)
      tree:set_held({ kind = "slot", id = entry.itemId, slot = slot })
    else
      tree:set_selected_slot(nil)
      if held.kind == "slot" then tree:set_held(nil) end
    end
  end)
  return true
end

local function tree_select_bait(tree, item_id)
  if item_id == nil then
    tree:set_selected_bait(nil)
    return true
  end
  if type(item_id) ~= "string" or not has_bait(tree, item_id) then return false end
  tree:set_selected_bait(item_id)
  return true
end

local function tree_eat_bait(tree, item_id)
  if not has_plain_bait(tree, item_id) then return false end
  local bait = DeepCopy.copy(tree.states.bait:now() or {})
  bait[item_id] = bait[item_id] - 1
  Spoke.batch(function()
    tree:set_bait(bait)
    if tree.states.selected_bait:now() == item_id and bait[item_id] <= 0 then
      tree:set_selected_bait(nil)
    end
  end)
  return true
end

local function tree_eat_slot(tree, slot)
  if type(slot) ~= "number" or slot ~= tree.states.selected_slot:now() then return nil end
  local bar = DeepCopy.copy(tree.states.item_bar:now() or {})
  local entry = bar[slot]
  local def = entry and (entry.count or 1) > 0 and GameCfg.Items.Definitions[entry.itemId]
  if not entry or not def or type(def.EatPercent) ~= "number" then return nil end
  local item_id = entry.itemId
  Spoke.batch(function() decrement_bar_slot(tree, bar, slot, 1) end)
  return item_id
end

local function tree_discard_slot(tree, slot, count)
  local bar_cap = tree_capacities(tree)
  if not is_positive_int(slot) or slot > bar_cap then return false end
  local bar = DeepCopy.copy(tree.states.item_bar:now() or {})
  local entry = bar[slot]
  if not entry then return false end
  local current = entry.count or 1
  local take = count == nil and current or count
  if not is_positive_int(take) or take > current then return false end
  Spoke.batch(function() decrement_bar_slot(tree, bar, slot, take) end)
  return true
end

function PlayerInventoryActions.consume_selected_bait(tree)
  if not tree or not tree.states or not tree.data or not tree.data.inited then
    return false, nil
  end
  local item_id = tree.states.selected_bait:now()
  if not item_id then return true, nil end
  local boss_bait = GameCfg.Casting.BossBait
  if boss_bait and boss_bait[item_id] then
    local bar_cap, pack_cap = tree_capacities(tree)
    local bar = DeepCopy.copy(tree.states.item_bar:now() or {})
    local pack = DeepCopy.copy(tree.states.backpack:now() or {})
    for slot = 1, bar_cap do
      local entry = bar[slot]
      if type(entry) == "table" and entry.itemId == item_id and (entry.count or 1) >= 1 then
        Spoke.batch(function()
          decrement_bar_slot(tree, bar, slot, 1)
          local left = container_item_count(bar, item_id) + container_item_count(pack, item_id)
          if left < 1 then tree:set_selected_bait(nil) end
        end)
        return true, item_id
      end
    end
    for slot = 1, pack_cap do
      local entry = pack[slot]
      if type(entry) == "table" and entry.itemId == item_id and (entry.count or 1) >= 1 then
        Spoke.batch(function()
          local cur = entry.count or 1
          if cur > 1 then entry.count = cur - 1 else pack[slot] = nil end
          tree:set_backpack(pack)
          local left = container_item_count(bar, item_id) + container_item_count(pack, item_id)
          if left < 1 then tree:set_selected_bait(nil) end
        end)
        return true, item_id
      end
    end
    tree:set_selected_bait(nil)
    if type(tree.push_item_bar_state) == "function" then tree:push_item_bar_state() end
    return false, nil
  end
  if not has_plain_bait(tree, item_id) then
    tree:set_selected_bait(nil)
    if type(tree.push_item_bar_state) == "function" then tree:push_item_bar_state() end
    return false, nil
  end
  local bait = DeepCopy.copy(tree.states.bait:now() or {})
  bait[item_id] = bait[item_id] - 1
  Spoke.batch(function()
    tree:set_bait(bait)
    if bait[item_id] <= 0 then tree:set_selected_bait(nil) end
  end)
  return true, item_id
end

local function notify_equipped_bait(scope_ctx, player, action, value)
  if action ~= "SelectBait" or value == nil or not scope_ctx.quest then return end
  scope_ctx.next_fact_id = (scope_ctx.next_fact_id or 0) + 1
  scope_ctx.quest:notify("EquipBait", player, {
    itemId = value,
    eventId = "bait:" .. tostring(player.UserId) .. ":" .. tostring(scope_ctx.next_fact_id),
  })
end

local DIRECT_HANDLERS = {
  SelectSlot = function(_scope_ctx, tree, _player, value)
    return tree_select_slot(tree, value), true, false
  end,
  SelectBait = function(scope_ctx, tree, player, value)
    if not tree_select_bait(tree, value) then return false end
    notify_equipped_bait(scope_ctx, player, "SelectBait", value)
    return true, true, false
  end,
  EatBait = function(scope_ctx, tree, player, value)
    local vitals = scope_ctx.vitals
    if vitals and not vitals:can_eat(player, value) then return false end
    if tree_eat_bait(tree, value) then
      if vitals then vitals:eat(player, value) end
      return true, false, true
    end
    return false
  end,
  EatSlot = function(scope_ctx, tree, player, value)
    local vitals = scope_ctx.vitals
    if not vitals then return false end
    local selected = tree.states.selected_slot:now()
    local bar = tree.states.item_bar:now() or {}
    local entry = value == selected and bar[selected]
    if not entry or (entry.count or 0) <= 0 or not vitals:can_eat(player, entry.itemId) then
      return false
    end
    local cooked = GameCfg.Items.cook_rate(entry)
    local item_id = tree_eat_slot(tree, selected)
    if item_id then
      vitals:eat(player, item_id, cooked)
      return true, false, true
    end
    return false
  end,
  DiscardSlot = function(_scope_ctx, tree, _player, value)
    return tree_discard_slot(tree, value), true, true
  end,
}

function PlayerInventoryActions.handle_unready_payload(ctx, player, raw, payload)
  if type(payload) ~= "table" then return end
  local action = payload.action
  if PlayerInventoryWorld.WORLD_ITEM_ACTIONS[action] then
    PlayerInventoryWorld.handle_world_item_action(ctx, player, raw, action, payload)
    return
  end
  local reason = (raw and raw.load_state == "ready") and "save-busy" or "not-ready"
  local remote = (ctx and ctx.remote) or WorldSignalRouter.default_remote()
  if not remote then return end
  if PlayerInventoryExtended.EXTENDED_ACTIONS[action] then
    RemoteSend.fire_client(remote, Protocol.S2C.ItemBarResult, player, {
      ok = false, action = action, reason = reason,
    }, "PlayerInventoryActions.Unready")
  elseif action == "Operate" then
    RemoteSend.fire_client(remote, Protocol.S2C.ItemBarResult, player, {
      ok = false, action = "Operate", op = payload.op, reason = reason,
    }, "PlayerInventoryActions.Unready")
  end
end

function PlayerInventoryActions.handle_payload(scope_ctx, tree, player, payload)
  if type(payload) ~= "table" then return end
  local action = payload.action
  local data = tree and tree.data or nil
  local ready_data = (data and data.inited) and data or nil
  local ctx = {
    tree = tree, data = ready_data, remote = scope_ctx.remote,
    save = scope_ctx.save, vitals = scope_ctx.vitals, quest = scope_ctx.quest,
    world = scope_ctx.world, world_of = scope_ctx.world_of,
  }
  if PlayerInventoryWorld.WORLD_ITEM_ACTIONS[action] then
    PlayerInventoryWorld.handle_world_item_action(ctx, player, data, action, payload)
    return
  end
  if not ready_data then
    PlayerInventoryActions.handle_unready_payload(ctx, player, data, payload)
    return
  end
  if PlayerInventoryExtended.handle_extended_action(ctx, player, action, payload) then
    return
  end
  if action == "Operate" then
    if item_bar_recd_ok(ctx, player) then
      PlayerInventoryOperate.operate(scope_ctx, tree, player, payload)
    end
    return
  end
  local handler = DIRECT_HANDLERS[action]
  if not handler or save_paused(ctx, player) then return end
  local value = payload.value
  if not valid_action_value(action, value, tree) or not item_bar_recd_ok(ctx, player) then return end
  local ok, _should_push, should_persist = handler(scope_ctx, tree, player, value)
  if not ok then return end
  if should_persist then
    persist_player_data(ctx, player, ready_data, "item_bar:" .. action)
  end
end

function PlayerInventoryActions.operate(scope_ctx, tree, player, payload)
  return PlayerInventoryOperate.operate(scope_ctx, tree, player, payload)
end

function PlayerInventoryActions.mount(scope, tree, opts)
  opts = type(opts) == "table" and opts or {}
  local scope_ctx = {
    tree = tree, remote = opts.remote, save = opts.save, vitals = opts.vitals,
    quest = opts.quest, world = opts.world, world_of = opts.world_of,
    apply_growth = opts.apply_growth, next_fact_id = 0,
  }
  local api = {
    handle = function(payload)
      PlayerInventoryActions.handle_payload(scope_ctx, tree, tree.player, payload)
    end,
    ctx = scope_ctx,
  }
  tree.inventory_actions = api
  scope:on_cleanup(function()
    if tree.inventory_actions == api then
      tree.inventory_actions = nil
    end
  end)
  return api
end

return PlayerInventoryActions
