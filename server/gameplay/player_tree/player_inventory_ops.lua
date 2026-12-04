-- 服务端背包与快捷栏底层辅助与 PlayerTree 变更原语（L2 server.gameplay）：
-- 提供统一的事务提交 execute_tx、权限/冷却校验与无 SaveHost 时的直写原语。
local DeepCopy = require("common.rules.deep_copy")
local GameCfg = require("common.rules.game_cfg")
local InventoryStack = require("common.rules.inventory_stack")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local Spoke = require("common.packages.spoke.api")
local RemoteSend = require("server.host.remote_send")
local WorldSignalRouter = require("server.host.world_signal_router")

local PlayerInventoryOps = {}

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar
local BACKPACK = GameCfg.Items.ContainerId.Backpack

function PlayerInventoryOps.is_positive_int(value)
  return Number.is_finite_number(value) and value == math.floor(value) and value >= 1
end

function PlayerInventoryOps.is_weapon(item_id)
  local def = type(item_id) == "string" and GameCfg.Items.Definitions[item_id] or nil
  return type(def) == "table" and (def.Type == "近战武器" or def.Type == "远程武器")
end

function PlayerInventoryOps.reply_on(ctx, channel, player, payload)
  local remote = (ctx and ctx.remote) or WorldSignalRouter.default_remote()
  if not remote then return end
  RemoteSend.fire_client(remote, channel, player, payload, "PlayerInventoryActions." .. tostring(channel))
end

function PlayerInventoryOps.reply_item_bar(ctx, player, payload)
  PlayerInventoryOps.reply_on(ctx, Protocol.S2C.ItemBarResult, player, payload)
end

function PlayerInventoryOps.reply_loot(ctx, player, payload)
  PlayerInventoryOps.reply_on(ctx, Protocol.S2C.LootResult, player, payload)
end

function PlayerInventoryOps.world_of(ctx)
  if ctx.world ~= nil then return ctx.world end
  if type(ctx.world_of) == "function" then return ctx.world_of() end
  local tree = ctx.tree
  if tree and tree.world ~= nil then return tree.world end
  local runtime = ctx.runtime
  return runtime and type(runtime.get_world) == "function" and runtime:get_world() or nil
end

function PlayerInventoryOps.save_paused(ctx, player)
  local save = ctx.save
  return save ~= nil and type(save.is_paused) == "function" and save:is_paused(player.UserId) == true
end

function PlayerInventoryOps.persist_player_data(ctx, player, data, reason)
  local save = ctx.save
  if save == nil or type(save.save) ~= "function" then return end
  if data and data.inited then
    save:save(player.UserId, data:serialize(), reason)
  end
end

function PlayerInventoryOps.item_bar_recd_ok(ctx, player)
  local remote = (ctx and ctx.remote) or WorldSignalRouter.default_remote()
  return not (remote and remote.check_recd and remote:check_recd(player, Protocol.C2S.ItemBarAction, GameCfg.Items.ActionCooldownSec))
end

function PlayerInventoryOps.player_can_act(ctx, player)
  if ctx.vitals and type(ctx.vitals.can_act) == "function" then
    return ctx.vitals:can_act(player) == true
  end
  local tree = ctx.tree
  if tree and tree.memos and tree.memos.can_act and type(tree.memos.can_act.now) == "function" then
    return tree.memos.can_act:now() == true
  end
  return true
end

function PlayerInventoryOps.supports_save_tx(save)
  return type(save) == "table"
      and type(save.execute) == "function"
      and (type(save.next_operation) == "function" or type(save.resolve_request) == "function")
end

function PlayerInventoryOps.tree_capacities(tree)
  local bar_cap = tree.memos and tree.memos.item_bar_capacity and tree.memos.item_bar_capacity:now()
    or GameCfg.Items.InitialItemBarSlots
  local pack_cap = tree.memos and tree.memos.backpack_capacity and tree.memos.backpack_capacity:now()
    or GameCfg.Items.InitialBackpackSlots
  return bar_cap, pack_cap
end

local function container_cap(tree, cid)
  local bar_cap, pack_cap = PlayerInventoryOps.tree_capacities(tree)
  if cid == ITEM_BAR then return bar_cap end
  if cid == BACKPACK then return pack_cap end
  return nil
end

function PlayerInventoryOps.execute_tx(ctx, player, action, payload, draft_transform, tree_transform, on_done, tx_kind, precheck)
  if PlayerInventoryOps.save_paused(ctx, player) then
    on_done(false, "save-busy")
    return
  end
  local tree, save, data = ctx.tree, ctx.save, ctx.data
  if not PlayerInventoryOps.supports_save_tx(save) then
    if type(precheck) == "function" and not precheck() then return end
    local result, reason = tree_transform(tree)
    if not result then
      on_done(false, reason)
      return
    end
    PlayerInventoryOps.persist_player_data(ctx, player, data, tx_kind or ("item_bar:" .. action))
    on_done(true, result)
    return
  end
  local kind = tx_kind or ("item_bar:" .. action)
  local operation, mode
  local is_operate = type(tx_kind) == "string" and tx_kind:sub(1, 8) == "operate:"
  if is_operate or (type(payload) == "table" and (payload.operation ~= nil or payload.seq ~= nil)) then
    if type(payload) == "table" and payload.operation ~= nil and type(payload.operation) ~= "table" then
      on_done(false, "bad-operation")
      return
    end
    if type(save.resolve_request) == "function" then
      local req = type(payload) == "table" and (payload.operation ~= nil and payload.operation or payload.seq) or nil
      operation, mode = save:resolve_request(player, data, kind, req)
      if not operation then
        on_done(false, tostring(mode or "invalid"))
        return
      end
    end
  end
  if operation == nil and type(save.next_operation) == "function" then
    operation = save:next_operation(player, kind)
    if not operation then
      on_done(false, "save-busy")
      return
    end
  end
  if operation == nil then
    on_done(false, "save-busy")
    return
  end
  if mode == "replay" then
    local accepted, failure = save:execute(player, data, operation,
      function() return nil, "expired" end,
      function(written, result) on_done(written == true, result, true) end)
    if not accepted then on_done(false, tostring(failure or "expired"), true) end
    return
  end
  if type(precheck) == "function" and not precheck() then return end
  local accepted, failure = tree:execute_tx(save, operation, draft_transform, function(written, result)
    if not written then
      on_done(false, result)
      return
    end
    on_done(true, result)
  end)
  if not accepted then
    on_done(false, tostring(failure or "pending"))
  end
end

function PlayerInventoryOps.move_slot(tree, from_id, index, target_id, slot)
  local is_pos = PlayerInventoryOps.is_positive_int
  local from_cap, target_cap = container_cap(tree, from_id), container_cap(tree, target_id)
  if not from_cap or not target_cap or not is_pos(index) or index > from_cap
      or not is_pos(slot) or slot > target_cap or (from_id == target_id and index == slot) then
    return false
  end
  local bar = DeepCopy.copy(tree.states.item_bar:now() or {})
  local pack = DeepCopy.copy(tree.states.backpack:now() or {})
  local containers = { [ITEM_BAR] = bar, [BACKPACK] = pack }
  local src, dst = containers[from_id], containers[target_id]
  if not src[index] then return false end
  src[index], dst[slot] = dst[slot], src[index]
  if src[index] then src[index].containerId = from_id end
  dst[slot].containerId = target_id
  Spoke.batch(function()
    if from_id == ITEM_BAR or target_id == ITEM_BAR then tree:set_item_bar(bar) end
    if from_id == BACKPACK or target_id == BACKPACK then tree:set_backpack(pack) end
    local selected = tree.states.selected_slot:now()
    if selected ~= nil and ((from_id == ITEM_BAR and selected == index) or (target_id == ITEM_BAR and selected == slot)) then
      tree:set_selected_slot(nil)
    end
    local held = tree.states.held:now() or {}
    if held.kind == "slot" and ((from_id == ITEM_BAR and held.slot == index) or (target_id == ITEM_BAR and held.slot == slot)) then
      tree:set_held(nil)
    end
  end)
  return true
end

function PlayerInventoryOps.move_to_item_bar(tree, index, target_slot, swap_if_full)
  local is_pos = PlayerInventoryOps.is_positive_int
  local bar_cap, pack_cap = PlayerInventoryOps.tree_capacities(tree)
  if not is_pos(index) or index > pack_cap then return false end
  local pack = DeepCopy.copy(tree.states.backpack:now() or {})
  local entry = pack[index]
  if not entry or (entry.count or 1) <= 0 then return false end
  local bar = DeepCopy.copy(tree.states.item_bar:now() or {})
  local function place_empty(dest)
    pack[index] = nil
    bar[dest] = entry
    entry.containerId = ITEM_BAR
    Spoke.batch(function()
      tree:set_backpack(pack)
      tree:set_item_bar(bar)
    end)
    return true, { slot = dest, swapped = false }
  end
  if target_slot ~= nil and is_pos(target_slot) and target_slot <= bar_cap then
    local te = bar[target_slot]
    if not te or (te.count or 0) <= 0 then return place_empty(target_slot) end
  end
  for s = 1, bar_cap do
    if not bar[s] or (bar[s].count or 0) <= 0 then return place_empty(s) end
  end
  if swap_if_full ~= true then return false end
  local dest = target_slot
  local held = tree.states.held:now() or {}
  local selected = tree.states.selected_slot:now()
  if dest == nil then
    if held.kind == "slot" and is_pos(held.slot) and held.slot <= bar_cap then dest = held.slot
    elseif is_pos(selected) and selected <= bar_cap then dest = selected
    else dest = 1 end
  end
  if not is_pos(dest) or dest > bar_cap then return false end
  local displaced = bar[dest]
  bar[dest] = entry
  entry.containerId = ITEM_BAR
  pack[index] = displaced
  if displaced then displaced.containerId = BACKPACK end
  Spoke.batch(function()
    tree:set_item_bar(bar)
    tree:set_backpack(pack)
    if selected == dest then tree:set_selected_slot(nil) end
    if held.kind == "slot" and held.slot == dest then tree:set_held(nil) end
  end)
  return true, { slot = dest, swapped = true }
end

function PlayerInventoryOps.unequip_weapon(tree)
  Spoke.batch(function()
    tree:set_selected_weapon(nil)
    local held = tree.states.held:now() or {}
    if held.kind == "weapon" then tree:set_held(nil) end
  end)
  return true
end

function PlayerInventoryOps.equip_weapon(tree, weapon)
  if weapon == nil or weapon == "" then return PlayerInventoryOps.unequip_weapon(tree) end
  local weapons = tree.states.weapons:now() or {}
  if not PlayerInventoryOps.is_weapon(weapon) or (weapons[weapon] or 0) < 1 then return false end
  Spoke.batch(function()
    tree:set_selected_weapon(weapon)
    tree:set_selected_slot(nil)
    tree:set_held({ kind = "weapon", id = weapon })
  end)
  return true
end

function PlayerInventoryOps.sort_backpack(tree)
  local _, pack_cap = PlayerInventoryOps.tree_capacities(tree)
  local sorted, total = InventoryStack.sort_entries(tree.states.backpack:now() or {}, pack_cap, BACKPACK)
  tree:set_backpack(sorted)
  return true, total
end

function PlayerInventoryOps.split_stack(tree, from_container, slot, count, target_container, target_slot)
  local is_pos = PlayerInventoryOps.is_positive_int
  local from_id = InventoryStack.normalize_container_id(from_container)
  local from_cap = from_id and container_cap(tree, from_id) or nil
  if not from_id or not from_cap or not is_pos(slot) or slot > from_cap or not is_pos(count) then
    return false, "bad"
  end
  local bar = DeepCopy.copy(tree.states.item_bar:now() or {})
  local pack = DeepCopy.copy(tree.states.backpack:now() or {})
  local containers = { [ITEM_BAR] = bar, [BACKPACK] = pack }
  local src_container = containers[from_id]
  if not src_container then return false, "bad" end
  local entry = src_container[slot]
  local current = type(entry) == "table" and InventoryStack.normalize_count(entry.count) or nil
  if not entry or not current then return false, "empty" end
  if not InventoryStack.is_stackable(entry.itemId, entry) then return false, "not-stackable" end
  if current < 2 or count >= current then return false, "bad-count" end
  local dest_id, dest_slot
  if target_container ~= nil or target_slot ~= nil then
    dest_id = InventoryStack.normalize_container_id(target_container or from_id)
    local dest_cap = dest_id and container_cap(tree, dest_id) or nil
    if not dest_id or not dest_cap or not is_pos(target_slot) or target_slot > dest_cap then
      return false, "bad-target"
    end
    if dest_id == from_id and target_slot == slot then return false, "bad-target" end
    local dst_container = containers[dest_id]
    local existing = dst_container and dst_container[target_slot]
    if existing and (existing.count or 0) > 0 then return false, "target-occupied" end
    dest_slot = target_slot
  else
    local bar_cap, pack_cap = PlayerInventoryOps.tree_capacities(tree)
    local order = from_id == ITEM_BAR and { { ITEM_BAR, bar_cap }, { BACKPACK, pack_cap } }
      or { { BACKPACK, pack_cap }, { ITEM_BAR, bar_cap } }
    for _, pair in ipairs(order) do
      local c = containers[pair[1]]
      for idx = 1, pair[2] do
        if not c[idx] or (c[idx].count or 0) <= 0 then dest_id, dest_slot = pair[1], idx; break end
      end
      if dest_id ~= nil then break end
    end
    if dest_id == nil then return false, "full" end
  end
  local dst_container = containers[dest_id]
  if not dst_container then return false, "bad-target" end
  src_container[slot].count = current - count
  dst_container[dest_slot] = { itemId = entry.itemId, count = count, containerId = dest_id }
  Spoke.batch(function()
    if from_id == ITEM_BAR or dest_id == ITEM_BAR then tree:set_item_bar(bar) end
    if from_id == BACKPACK or dest_id == BACKPACK then tree:set_backpack(pack) end
  end)
  return true, {
    from_container = from_id, from_slot = slot, to_container = dest_id, to_slot = dest_slot,
    item_id = entry.itemId, count = count, remaining = current - count,
  }
end

function PlayerInventoryOps.decrement_bar_slot(tree, bar, slot, take)
  local entry = bar[slot]
  if not entry or (entry.count or 0) <= 0 then return nil end
  local current = entry.count or 1
  local removed = false
  if current > take then
    entry.count = current - take
  else
    bar[slot] = nil
    removed = true
  end
  local selected_slot = tree.states.selected_slot:now()
  local held = tree.states.held:now() or {}
  tree:set_item_bar(bar)
  if removed then
    if selected_slot == slot then tree:set_selected_slot(nil) end
    if held.kind == "slot" and held.slot == slot then tree:set_held(nil) end
  end
  return entry
end

return PlayerInventoryOps
