-- 服务端道具栏 Operate 状态机（L2 server.gameplay，从 player_data_host.lua 迁入）：
-- 处理手持、吃鱼、吃药成长、快捷丢弃与武器准备状态机，有 SaveHost 时经 tree:execute_tx 提交 CAS 事务。
local DeepCopy = require("common.rules.deep_copy")
local GameCfg = require("common.rules.game_cfg")
local Spoke = require("common.packages.spoke.api")
local PlayerGrowth = require("server.gameplay.player.growth")
local PlayerInventoryOps = require("server.gameplay.player.inventory.ops")

local PlayerInventoryOperate = {}

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar
local BACKPACK = GameCfg.Items.ContainerId.Backpack
local POTION_STATES = { item168 = "potion_big_count", item167 = "potion_speed_count" }
local OPERATION_KINDS = { eat = true, discard = true, attack = true }

local is_positive_int = PlayerInventoryOps.is_positive_int
local reply_item_bar = PlayerInventoryOps.reply_item_bar
local world_of = PlayerInventoryOps.world_of
local supports_save_tx = PlayerInventoryOps.supports_save_tx
local execute_tx = PlayerInventoryOps.execute_tx
local tree_capacities = PlayerInventoryOps.tree_capacities
local decrement_bar_slot = PlayerInventoryOps.decrement_bar_slot

local function tree_potion_count(tree, item_id)
  local state_key = POTION_STATES[item_id]
  if state_key and tree.states[state_key] then
    return tree.states[state_key]:now() or 0
  end
  local growth = tree.data and tree.data.extra and tree.data.extra.growth
  local potions = growth and growth.potions
  return potions and potions[item_id] or 0
end

local function set_tree_potion_count(tree, item_id, count)
  local state_key = POTION_STATES[item_id]
  if state_key and tree.states[state_key] then
    tree.states[state_key]:set(count)
    return
  end
  if tree.data then
    tree.data.extra = type(tree.data.extra) == "table" and tree.data.extra or {}
    tree.data.extra.growth = type(tree.data.extra.growth) == "table" and tree.data.extra.growth or {}
    tree.data.extra.growth.potions = type(tree.data.extra.growth.potions) == "table" and tree.data.extra.growth.potions or {}
    tree.data.extra.growth.potions[item_id] = count
  end
end

local function finish_op(op_ctx, result)
  reply_item_bar(op_ctx.scope_ctx, op_ctx.player, result)
end

local function deny_op(op_ctx, reason)
  finish_op(op_ctx, { ok = false, reason = reason })
end

local function prepare_operation(op_ctx)
  local tree = op_ctx.tree
  if not OPERATION_KINDS[op_ctx.op] then
    deny_op(op_ctx, "unknown-op")
    return false
  end
  if op_ctx.op == "attack" then
    local weapons = tree.states.weapons:now() or {}
    if type(op_ctx.weapon) ~= "string" or (weapons[op_ctx.weapon] or 0) < 1 then
      deny_op(op_ctx, "bad-weapon")
      return false
    end
    return true
  end
  local bar_cap, pack_cap = tree_capacities(tree)
  if op_ctx.container == BACKPACK then
    if op_ctx.op ~= "eat" then
      deny_op(op_ctx, "unknown-op")
      return false
    end
    if not is_positive_int(op_ctx.slot) or op_ctx.slot > pack_cap then
      deny_op(op_ctx, "bad-slot")
      return false
    end
    local pack = tree.states.backpack:now() or {}
    op_ctx.entry = pack[op_ctx.slot]
    return true
  end
  if not is_positive_int(op_ctx.slot) or op_ctx.slot > bar_cap then
    deny_op(op_ctx, "bad-slot")
    return false
  end
  local bar = tree.states.item_bar:now() or {}
  local entry = bar[op_ctx.slot]
  op_ctx.entry = entry
  if op_ctx.op == "discard" then
    local world = world_of(op_ctx.scope_ctx)
    op_ctx.drop_api = world ~= nil and type(world.try_drop) == "function"
    op_ctx.drop = entry and {
      itemId = entry.itemId, mult = entry.mult, cooked = entry.cooked, slot = op_ctx.slot,
    } or nil
    op_ctx.will_drop = true
  end
  return true
end

local function precheck_operation(op_ctx)
  local vitals = op_ctx.scope_ctx.vitals
  if op_ctx.op == "attack" then
    if vitals and type(vitals.can_act) == "function" and not vitals:can_act(op_ctx.player) then
      deny_op(op_ctx, "cannot-act")
      return false
    end
    return true
  end
  local entry = op_ctx.entry
  if not entry or (entry.count or 0) <= 0 then
    deny_op(op_ctx, "empty")
    return false
  end
  if op_ctx.op == "discard" and vitals and type(vitals.can_act) == "function"
      and not vitals:can_act(op_ctx.player) then
    deny_op(op_ctx, "cannot-act")
    return false
  end
  if op_ctx.op == "eat" and vitals then
    local ok_eat = (GameCfg.Items.is_potion(entry.itemId) and type(vitals.can_act) == "function")
      and vitals:can_act(op_ctx.player)
      or vitals:can_eat(op_ctx.player, entry.itemId)
    if not ok_eat then
      deny_op(op_ctx, "cannot-eat")
      return false
    end
  end
  return true
end

local function ensure_slot_selected_draft(target, slot)
  if target.data.selected_slot ~= slot then
    target:select_slot(slot)
  end
end

local function sync_bar_slot_held(tree, bar, slot)
  local remain = bar[slot]
  if remain and (remain.count or 0) > 0 then
    if tree.states.selected_slot:now() ~= slot then tree:set_selected_slot(slot) end
    tree:set_held({ kind = "slot", id = remain.itemId, slot = slot })
  end
end

local function draft_op_transform(op_ctx, target)
  local held = target.extra.inventory.selection.held
  if op_ctx.op == "attack" then
    if held.kind == "weapon" and held.id == op_ctx.weapon then return nil, "combat-pending" end
    if not target:hold_weapon(op_ctx.weapon) then return nil, "bad-weapon" end
    return { ok = true, op = "attack", held = true }
  end
  local cid = op_ctx.container or ITEM_BAR
  local slot = op_ctx.slot
  local container = target.data.containers[cid]
  local entry = container and container[slot]
  if not entry or (entry.count or 0) <= 0 then return nil, "empty" end
  if op_ctx.op == "discard" then
    if not op_ctx.drop_api then return nil, "drop-unavailable" end
    local drop_count = op_ctx.payload and op_ctx.payload.all == true and (entry.count or 1)
      or (op_ctx.payload and op_ctx.payload.count ~= nil and op_ctx.payload.count or 1)
    if not is_positive_int(drop_count) or drop_count > (entry.count or 1) then
      return nil, "bad-count"
    end
    ensure_slot_selected_draft(target, slot)
    local cooked = entry.cooked ~= nil and entry.cooked or (type(entry.saved) == "table" and entry.saved.k or nil)
    local taken = {
      itemId = entry.itemId, count = drop_count, mult = entry.mult,
      cooked = cooked, saved = cooked ~= nil and { k = cooked } or nil, kind = "item",
    }
    if not target:discard_slot(slot, drop_count) then return nil, "empty" end
    op_ctx.dropped_entry = taken
    return { ok = true, op = "discard", held = false, itemId = taken.itemId, count = drop_count }
  end
  if GameCfg.Items.is_potion(entry.itemId) then
    local limit = GameCfg.Items.PotionLimits[entry.itemId]
    local count = target.extra.growth.potions[entry.itemId] or 0
    if limit and count >= limit then return nil, "potion-capped" end
    target.extra.growth.potions[entry.itemId] = count + 1
    if cid == ITEM_BAR then ensure_slot_selected_draft(target, slot) end
    target:update_data(function(d)
      local cur = d.containers[cid][slot]
      if cur and (cur.count or 1) > 1 then
        cur.count = cur.count - 1
      else
        d.containers[cid][slot] = nil
      end
    end, true)
    return { ok = true, op = "eat", held = false, itemId = entry.itemId, action = "potion" }
  end
  if cid == ITEM_BAR then ensure_slot_selected_draft(target, slot) end
  local item_id = target:eat_slot(slot, cid)
  if not item_id then return nil, "empty" end
  return { ok = true, op = "eat", held = false, itemId = item_id, cooked = GameCfg.Items.cook_rate(entry) }
end

local function tree_op_transform(op_ctx, tree)
  local held = tree.states.held:now() or {}
  if op_ctx.op == "attack" then
    if held.kind == "weapon" and held.id == op_ctx.weapon then return nil, "combat-pending" end
    local weapons = tree.states.weapons:now() or {}
    if type(op_ctx.weapon) ~= "string" or (weapons[op_ctx.weapon] or 0) < 1 then
      return nil, "bad-weapon"
    end
    Spoke.batch(function()
      tree:set_selected_weapon(op_ctx.weapon)
      tree:set_selected_slot(nil)
      tree:set_held({ kind = "weapon", id = op_ctx.weapon })
    end)
    return { ok = true, op = "attack", held = true }
  end
  local slot = op_ctx.slot
  if op_ctx.container == BACKPACK then
    local pack = DeepCopy.copy(tree.states.backpack:now() or {})
    local entry = pack[slot]
    if not entry or (entry.count or 0) <= 0 then return nil, "empty" end
    if GameCfg.Items.is_potion(entry.itemId) then
      local limit = GameCfg.Items.PotionLimits[entry.itemId]
      local count = tree_potion_count(tree, entry.itemId)
      if limit and count >= limit then return nil, "potion-capped" end
      Spoke.batch(function()
        set_tree_potion_count(tree, entry.itemId, count + 1)
        if (entry.count or 1) > 1 then entry.count = entry.count - 1 else pack[slot] = nil end
        tree:set_backpack(pack)
      end)
      return { ok = true, op = "eat", held = false, itemId = entry.itemId, action = "potion" }
    end
    local def = GameCfg.Items.Definitions[entry.itemId]
    if not def or type(def.EatPercent) ~= "number" then return nil, "cannot-eat" end
    local cooked = GameCfg.Items.cook_rate(entry)
    local item_id = entry.itemId
    Spoke.batch(function()
      if (entry.count or 1) > 1 then entry.count = entry.count - 1 else pack[slot] = nil end
      tree:set_backpack(pack)
    end)
    return { ok = true, op = "eat", held = false, itemId = item_id, cooked = cooked }
  end
  local bar = DeepCopy.copy(tree.states.item_bar:now() or {})
  local entry = bar[slot]
  if not entry or (entry.count or 0) <= 0 then return nil, "empty" end
  if op_ctx.op == "discard" then
    if not op_ctx.drop_api then return nil, "drop-unavailable" end
    local drop_count = op_ctx.payload and op_ctx.payload.all == true and (entry.count or 1)
      or (op_ctx.payload and op_ctx.payload.count ~= nil and op_ctx.payload.count or 1)
    if not is_positive_int(drop_count) or drop_count > (entry.count or 1) then
      return nil, "bad-count"
    end
    local cooked = entry.cooked ~= nil and entry.cooked or (type(entry.saved) == "table" and entry.saved.k or nil)
    local taken = {
      itemId = entry.itemId, count = drop_count, mult = entry.mult,
      cooked = cooked, saved = cooked ~= nil and { k = cooked } or nil, kind = "item",
    }
    Spoke.batch(function()
      decrement_bar_slot(tree, bar, slot, drop_count)
      sync_bar_slot_held(tree, bar, slot)
    end)
    op_ctx.dropped_entry = taken
    return { ok = true, op = "discard", held = false, itemId = taken.itemId, count = drop_count }
  end
  if GameCfg.Items.is_potion(entry.itemId) then
    local limit = GameCfg.Items.PotionLimits[entry.itemId]
    local count = tree_potion_count(tree, entry.itemId)
    if limit and count >= limit then return nil, "potion-capped" end
    Spoke.batch(function()
      set_tree_potion_count(tree, entry.itemId, count + 1)
      decrement_bar_slot(tree, bar, slot, 1)
      sync_bar_slot_held(tree, bar, slot)
    end)
    return { ok = true, op = "eat", held = false, itemId = entry.itemId, action = "potion" }
  end
  local def = GameCfg.Items.Definitions[entry.itemId]
  if not def or type(def.EatPercent) ~= "number" then return nil, "cannot-eat" end
  local cooked = GameCfg.Items.cook_rate(entry)
  local item_id = entry.itemId
  Spoke.batch(function()
    decrement_bar_slot(tree, bar, slot, 1)
    sync_bar_slot_held(tree, bar, slot)
  end)
  return { ok = true, op = "eat", held = false, itemId = item_id, cooked = cooked }
end

local function finalize_operation(op_ctx, result)
  local tree = op_ctx.tree
  local vitals = op_ctx.scope_ctx.vitals
  if op_ctx.op == "discard" and op_ctx.will_drop then
    local world = world_of(op_ctx.scope_ctx)
    local dropped, drop_info
    if world and type(world.try_drop) == "function" then
      dropped, drop_info = world:try_drop(op_ctx.player, ITEM_BAR, op_ctx.slot, op_ctx.dropped_entry)
    end
    if world and type(world.try_drop) == "function" and not dropped then
      print("[PlayerInventoryActions] 丢弃未落到地面", op_ctx.player.UserId, tostring(op_ctx.drop and op_ctx.drop.itemId))
    end
    if not dropped then
      finish_op(op_ctx, { ok = false, op = "discard", reason = "drop-rejected" })
      return
    end
    if type(drop_info) == "table" then
      result.drop_id = drop_info.drop_id
      result.item_id = drop_info.item_id
      result.item_name = drop_info.item_name
      result.count = drop_info.count
      result.source = drop_info.source
      result.slot = drop_info.slot
      result.undo_sec = drop_info.undo_sec
    end
  end
  if op_ctx.op == "eat" and result.itemId and result.action ~= "potion" and vitals then
    vitals:eat(op_ctx.player, result.itemId, result.cooked)
  end
  if result.action == "potion" then
    local apply_fn = op_ctx.scope_ctx.apply_growth or function(p)
      return PlayerGrowth.apply_growth(tree, vitals, p)
    end
    local ok, applied = pcall(apply_fn, op_ctx.player) -- 隔离药水成长投影异常，防止阻断物品栏响应
    if not ok or type(applied) ~= "table" or not applied.Ok then
      print("[PlayerInventoryActions] 成长应用失败", op_ctx.player.UserId, tostring(applied))
    end
    if vitals and type(vitals.sync_growth) == "function" then
      vitals:sync_growth(op_ctx.player)
    end
  end
  finish_op(op_ctx, result)
end

function PlayerInventoryOperate.operate(scope_ctx, tree, player, payload)
  local raw_c = payload.container
  local op_ctx = {
    scope_ctx = scope_ctx, tree = tree, player = player, data = tree.data, payload = payload,
    op = payload.op, weapon = payload.weapon, slot = payload.slot,
    container = (raw_c == BACKPACK or raw_c == "backpack") and BACKPACK or ITEM_BAR,
  }
  if not prepare_operation(op_ctx) then return end
  local save = scope_ctx.save
  if not supports_save_tx(save) then
    if not precheck_operation(op_ctx) then return end
    local result, reason = tree_op_transform(op_ctx, tree)
    if not result then
      finish_op(op_ctx, { ok = false, op = op_ctx.op, reason = reason })
      return
    end
    finalize_operation(op_ctx, result)
    return
  end
  execute_tx(
    { tree = tree, save = save, data = tree.data, remote = scope_ctx.remote },
    player, op_ctx.op, payload,
    function(draft) return draft_op_transform(op_ctx, draft) end,
    function(t) return tree_op_transform(op_ctx, t) end,
    function(written, res, is_replay)
      if not written then
        deny_op(op_ctx, tostring(res))
      elseif is_replay then
        finish_op(op_ctx, res)
      else
        finalize_operation(op_ctx, res)
      end
    end,
    "operate:" .. op_ctx.op,
    function() return precheck_operation(op_ctx) end
  )
end

return PlayerInventoryOperate
