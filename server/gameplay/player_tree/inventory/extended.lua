-- 服务端背包扩展操作分发（L2 server.gameplay，从 player_data_actions.lua 迁入）：
-- 统一基于 PlayerTree 与 PlayerInventoryOps 驱动，有 SaveHost 时经 tree:execute_tx 走 CAS 事务提交。
local InventoryStack = require("common.rules.inventory_stack")
local PlayerInventoryOps = require("server.gameplay.player_tree.player_inventory_ops")

local PlayerInventoryExtended = {}

local is_positive_int = PlayerInventoryOps.is_positive_int
local reply_item_bar = PlayerInventoryOps.reply_item_bar
local save_paused = PlayerInventoryOps.save_paused
local item_bar_recd_ok = PlayerInventoryOps.item_bar_recd_ok
local player_can_act = PlayerInventoryOps.player_can_act
local execute_tx = PlayerInventoryOps.execute_tx
local tree_capacities = PlayerInventoryOps.tree_capacities

PlayerInventoryExtended.EXTENDED_ACTIONS = {
  MoveToItemBar = true, MoveSlot = true, UnequipWeapon = true,
  EquipWeapon = true, SortBackpack = true, SplitStack = true,
}

function PlayerInventoryExtended.handle_extended_action(ctx, player, action, payload)
  if not PlayerInventoryExtended.EXTENDED_ACTIONS[action] then return false end
  if not player_can_act(ctx, player) then
    reply_item_bar(ctx, player, { ok = false, action = action, reason = "cannot-act" })
    return true
  end
  if save_paused(ctx, player) then
    reply_item_bar(ctx, player, { ok = false, action = action, reason = "save-busy" })
    return true
  end
  if not item_bar_recd_ok(ctx, player) then
    reply_item_bar(ctx, player, { ok = false, action = action, reason = "cooldown" })
    return true
  end

  local tree = ctx.tree
  if not tree then return false end
  local bar_cap, pack_cap = tree_capacities(tree)
  if action == "MoveToItemBar" then
    local index = payload.value ~= nil and payload.value or payload.slot
    local target_slot = payload.target_slot
    if not is_positive_int(index) or index > pack_cap then
      reply_item_bar(ctx, player, { ok = false, action = action, reason = "bad" })
      return true
    end
    if target_slot ~= nil and (not is_positive_int(target_slot) or target_slot > bar_cap) then
      reply_item_bar(ctx, player, { ok = false, action = action, reason = "bad-target" })
      return true
    end
    local swap_if_full = payload.swap_if_full ~= false
    local function finish(info)
      return {
        ok = true, action = action, from_slot = index,
        to_slot = info and info.slot or nil, swapped = info and info.swapped == true or false,
      }
    end
    execute_tx(ctx, player, action, payload, function(draft)
      local ok, info = draft:move_to_item_bar(index, target_slot, swap_if_full)
      if not ok then return nil, "full" end
      return finish(info)
    end, function(t)
      local ok, info = PlayerInventoryOps.move_to_item_bar(t, index, target_slot, swap_if_full)
      if not ok then return nil, "full" end
      return finish(info)
    end, function(written, res)
      if written then reply_item_bar(ctx, player, res)
      else reply_item_bar(ctx, player, { ok = false, action = action, reason = tostring(res or "full") }) end
    end)
  elseif action == "MoveSlot" then
    local from = InventoryStack.normalize_container_id(payload.from)
    local target = InventoryStack.normalize_container_id(payload.target)
    local index, slot = payload.index, payload.slot
    if not from or not target or not is_positive_int(index) or not is_positive_int(slot) then
      reply_item_bar(ctx, player, { ok = false, action = action, reason = "bad" })
      return true
    end
    execute_tx(ctx, player, action, payload, function(draft)
      if not draft:move_slot(from, index, target, slot) then return nil, "bad" end
      return { ok = true, action = action, from = from, index = index, target = target, slot = slot }
    end, function(t)
      if not PlayerInventoryOps.move_slot(t, from, index, target, slot) then return nil, "bad" end
      return { ok = true, action = action, from = from, index = index, target = target, slot = slot }
    end, function(written, res)
      if written then reply_item_bar(ctx, player, res)
      else reply_item_bar(ctx, player, { ok = false, action = action, reason = tostring(res or "bad") }) end
    end)
  elseif action == "UnequipWeapon" or action == "EquipWeapon" then
    local weapon = action == "UnequipWeapon" and nil or payload.weapon
    if weapon ~= nil and type(weapon) ~= "string" then
      reply_item_bar(ctx, player, { ok = false, action = action, reason = "bad-weapon" })
      return true
    end
    execute_tx(ctx, player, action, payload, function(draft)
      local ok = action == "UnequipWeapon" and draft:unequip_weapon() or draft:equip_weapon(weapon)
      if not ok then return nil, "bad-weapon" end
      return { ok = true, action = action, weapon = draft.data.selected_weapon }
    end, function(t)
      local ok = action == "UnequipWeapon" and PlayerInventoryOps.unequip_weapon(t)
        or PlayerInventoryOps.equip_weapon(t, weapon)
      if not ok then return nil, "bad-weapon" end
      return { ok = true, action = action, weapon = t.states.selected_weapon:now() }
    end, function(written, res)
      if written then reply_item_bar(ctx, player, res)
      else reply_item_bar(ctx, player, { ok = false, action = action, reason = tostring(res or "bad-weapon") }) end
    end)
  elseif action == "SortBackpack" then
    execute_tx(ctx, player, action, payload, function(draft)
      local ok, count_or_err = draft:sort_backpack()
      if not ok then return nil, tostring(count_or_err) end
      return { ok = true, action = action, count = count_or_err }
    end, function(t)
      local ok, count_or_err = PlayerInventoryOps.sort_backpack(t)
      if not ok then return nil, tostring(count_or_err) end
      return { ok = true, action = action, count = count_or_err }
    end, function(written, res)
      if written then reply_item_bar(ctx, player, res)
      else reply_item_bar(ctx, player, { ok = false, action = action, reason = tostring(res or "rejected") }) end
    end)
  elseif action == "SplitStack" then
    local slot = payload.slot ~= nil and payload.slot or payload.index
    if not is_positive_int(slot) or not is_positive_int(payload.count) then
      reply_item_bar(ctx, player, { ok = false, action = action, reason = "bad" })
      return true
    end
    if payload.target_slot ~= nil and not is_positive_int(payload.target_slot) then
      reply_item_bar(ctx, player, { ok = false, action = action, reason = "bad-target" })
      return true
    end
    local function finish(info)
      return {
        ok = true, action = action,
        from_container = info.from_container, from_source = InventoryStack.source_label(info.from_container),
        from_slot = info.from_slot, to_container = info.to_container,
        to_source = InventoryStack.source_label(info.to_container), to_slot = info.to_slot,
        item_id = info.item_id, count = info.count, remaining = info.remaining,
      }
    end
    execute_tx(ctx, player, action, payload, function(draft)
      local ok, info = draft:split_stack(payload.container, slot, payload.count, payload.target_container, payload.target_slot)
      if not ok then return nil, tostring(info) end
      return finish(info)
    end, function(t)
      local ok, info = PlayerInventoryOps.split_stack(t, payload.container, slot, payload.count, payload.target_container, payload.target_slot)
      if not ok then return nil, tostring(info) end
      return finish(info)
    end, function(written, res)
      if written then reply_item_bar(ctx, player, res)
      else reply_item_bar(ctx, player, { ok = false, action = action, reason = tostring(res or "rejected") }) end
    end)
  end
  return true
end

return PlayerInventoryExtended
