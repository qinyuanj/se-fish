-- 服务端世界掉落、丢弃撤销与地面拾取转发（L2 server.gameplay，从 player_data_actions.lua 迁入）：
-- 统一基于 PlayerTree 与 GroundLootSlots 驱动，有 SaveHost 时经 tree:execute_tx 走 CAS 事务提交。
local GameCfg = require("common.rules.game_cfg")
local InventoryStack = require("common.rules.inventory_stack")
local GroundLoot = require("server.gameplay.shared.ground_loot")
local PlayerInventoryOps = require("server.gameplay.player_tree.inventory.ops")

local PlayerInventoryWorld = {}

local is_positive_int = PlayerInventoryOps.is_positive_int
local reply_item_bar = PlayerInventoryOps.reply_item_bar
local reply_loot = PlayerInventoryOps.reply_loot
local world_of = PlayerInventoryOps.world_of
local save_paused = PlayerInventoryOps.save_paused
local persist_player_data = PlayerInventoryOps.persist_player_data
local item_bar_recd_ok = PlayerInventoryOps.item_bar_recd_ok
local player_can_act = PlayerInventoryOps.player_can_act
local supports_save_tx = PlayerInventoryOps.supports_save_tx
local execute_tx = PlayerInventoryOps.execute_tx

local function reply_undo_fail(ctx, player, drop_id, reason, message)
  local fail = {
    ok = false, action = "UndoDiscard", drop_id = drop_id, reason = reason, message = message,
  }
  reply_loot(ctx, player, fail)
  reply_item_bar(ctx, player, fail)
end

local function handle_undo_discard(ctx, player, raw, payload)
  local drop_id = payload.drop_id
  if not raw or raw.Player ~= player or raw.load_state ~= "ready" then
    reply_undo_fail(ctx, player, drop_id, "not-ready", "存档尚未就绪")
    return
  end
  if type(drop_id) ~= "string" or drop_id == "" then
    reply_undo_fail(ctx, player, drop_id, "bad", "撤销丢弃失败")
    return
  end
  if not player_can_act(ctx, player) then
    reply_undo_fail(ctx, player, drop_id, "cannot-act", "当前无法撤销丢弃")
    return
  end
  if save_paused(ctx, player) or not raw.inited then
    reply_undo_fail(ctx, player, drop_id, "save-busy", "存档同步中，请稍后再试")
    return
  end
  local world = world_of(ctx)
  if not world then
    reply_undo_fail(ctx, player, drop_id, "unavailable", "当前无法撤销丢弃")
    return
  end
  if not item_bar_recd_ok(ctx, player) then
    reply_undo_fail(ctx, player, drop_id, "cooldown", "操作过快，请稍后再试")
    return
  end
  if supports_save_tx(ctx.save) and type(world.begin_undo_discard) == "function"
      and type(world.commit_undo_discard) == "function" and type(world.abort_undo_discard) == "function" then
    local ok_begin, undo_ctx = world:begin_undo_discard(player, drop_id)
    if not ok_begin or type(undo_ctx) ~= "table" then return end
    execute_tx(ctx, player, "UndoDiscard", payload, function(draft)
      local ok_restore, dst_container, dst_slot = draft:restore_item(
        undo_ctx.spec, undo_ctx.rec.container, undo_ctx.rec.slot
      )
      if not ok_restore then return nil, dst_container or "full" end
      return { ok = true, container = dst_container, slot = dst_slot }
    end, function(tree)
      local ok_restore, dst_c, dst_s = GroundLoot.grant(
        GameCfg.Items, tree, undo_ctx.spec, undo_ctx.rec.container, undo_ctx.rec.slot
      )
      if not ok_restore then return nil, "full" end
      return { ok = true, container = dst_c, slot = dst_s }
    end, function(written, res)
      if not written then
        local reason = tostring(res or "rejected")
        local msg = reason == "full" and "背包已满"
          or ((reason == "save-busy" or reason == "pending") and "存档同步中，请稍后再试" or "撤销丢弃失败")
        world:abort_undo_discard(player, drop_id, reason, msg)
        return
      end
      world:commit_undo_discard(player, drop_id, res.container, res.slot)
    end)
    return
  end
  local env = world.ground_loot_env
  local world_save = env and env.opts and env.opts.save
  local ok
  if type(world.handle_item_bar_action) == "function" then
    ok = world:handle_item_bar_action(player, payload, true) == true
  elseif type(world.try_undo_discard) == "function" then
    ok = world:try_undo_discard(player, drop_id) == true
  else
    reply_undo_fail(ctx, player, drop_id, "unavailable", "当前无法撤销丢弃")
    return
  end
  if ok and world_save ~= ctx.save then
    persist_player_data(ctx, player, raw, "item_bar:UndoDiscard")
  end
end

local function handle_drop(ctx, player, raw, payload)
  local is_counted = (payload.container == GameCfg.Items.ContainerId.Bait
    or payload.container == "weapon" or payload.container == "weapons")
    and type(payload.item_id) == "string" and payload.item_id ~= ""
  local index = is_counted and payload.item_id or (payload.index ~= nil and payload.index or payload.slot)
  if not raw or raw.Player ~= player or raw.load_state ~= "ready" then
    reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = "not-ready" })
    return
  end
  local container_id = not is_counted and InventoryStack.normalize_container_id(payload.container) or nil
  if not is_counted and (not container_id or not is_positive_int(index)) then
    reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = "bad" })
    return
  end
  if not player_can_act(ctx, player) then
    reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = "cannot-act" })
    return
  end
  if save_paused(ctx, player) or not raw.inited then
    reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = "save-busy" })
    return
  end
  local world = world_of(ctx)
  if not world then
    reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = "unavailable" })
    return
  end
  if not item_bar_recd_ok(ctx, player) then
    reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = "cooldown" })
    return
  end
  if is_counted and type(world.try_drop) == "function" then
    local ok_drop, info = world:try_drop(player, payload.container, index)
    if ok_drop and type(info) == "table" then
      reply_item_bar(ctx, player, {
        ok = true, action = "Drop", drop_id = info.drop_id,
        item_id = info.item_id, count = info.count or 1,
      })
    else
      reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = tostring(info or "rejected") })
    end
    return
  end
  if supports_save_tx(ctx.save) and type(world.try_drop) == "function" then
    execute_tx(ctx, player, payload.action, payload, function(draft)
      local taken, cid_or_err = draft:take_container_slot(container_id, index, payload.count, payload.all)
      if not taken then return nil, cid_or_err or "empty" end
      return { ok = true, taken = taken, container = cid_or_err, index = index }
    end, function(tree)
      local amount = payload.all == true and nil or (payload.count ~= nil and payload.count or 1)
      local taken = GroundLoot.take_slot(GameCfg.Items, tree, container_id, index, amount)
      if not taken then return nil, "empty" end
      return { ok = true, taken = taken, container = container_id, index = index }
    end, function(written, res)
      if not written then
        reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = tostring(res or "rejected") })
        return
      end
      local ok_drop, drop_info = world:try_drop(player, res.container, res.index, res.taken)
      if ok_drop and type(drop_info) == "table" then
        reply_item_bar(ctx, player, {
          ok = true, action = "Drop", drop_id = drop_info.drop_id,
          item_id = drop_info.item_id, item_name = drop_info.item_name,
          count = drop_info.count, source = drop_info.source,
          container = drop_info.container, slot = drop_info.slot,
          index = res.index, undo_sec = drop_info.undo_sec,
        })
        return
      end
      -- 地面放置失败：自动回滚已扣除的格位并通知失败，防止吞物
      execute_tx(ctx, player, "DropRollback", {}, function(draft)
        local ok_back, dst_c, dst_s = draft:restore_item(res.taken, res.container, res.index)
        if not ok_back then return nil, dst_c or "rollback-failed" end
        return { ok = true, container = dst_c, slot = dst_s }
      end, function(tree)
        local ok_back, dst_c, dst_s = GroundLoot.grant(GameCfg.Items, tree, res.taken, res.container, res.index)
        if not ok_back then return nil, "rollback-failed" end
        return { ok = true, container = dst_c, slot = dst_s }
      end, function(rb_written, rb_res)
        if not rb_written then
          print("[PlayerInventoryActions] DropRollback 失败", player and player.UserId, tostring(rb_res))
        end
        reply_item_bar(ctx, player, { ok = false, action = "Drop", index = res.index, reason = "drop-rejected" })
      end)
    end)
    return
  end
  local env = world.ground_loot_env
  local world_save = env and env.opts and env.opts.save
  local ok, drop_info
  if type(world.handle_item_bar_action) == "function" then
    ok, drop_info = world:handle_item_bar_action(player, payload, true)
  elseif type(world.try_drop) == "function" then
    ok, drop_info = world:try_drop(player, payload.container, index, nil, { count = payload.count, all = payload.all })
  end
  if ok == true then
    if world_save ~= ctx.save then
      persist_player_data(ctx, player, raw, "item_bar:Drop")
    end
    if type(drop_info) == "table" then
      reply_item_bar(ctx, player, {
        ok = true, action = "Drop", drop_id = drop_info.drop_id,
        item_id = drop_info.item_id, item_name = drop_info.item_name,
        count = drop_info.count, source = drop_info.source,
        container = drop_info.container, slot = drop_info.slot,
        index = index, undo_sec = drop_info.undo_sec,
      })
    end
  else
    reply_item_bar(ctx, player, { ok = false, action = "Drop", index = index, reason = tostring(drop_info or "drop-rejected") })
  end
end

local WORLD_PICKUP_ACTIONS = {
  Pickup = { method = "try_pickup", run = function(world, player, payload) return world:try_pickup(player, payload.value) end },
  PickupAll = { method = "try_pickup_all", run = function(world, player, payload) return world:try_pickup_all(player, payload.ids) end },
}

local WORLD_DIRECT_HANDLERS = {
  UndoDiscard = handle_undo_discard,
  Drop = handle_drop,
}

PlayerInventoryWorld.WORLD_ITEM_ACTIONS = { Pickup = true, PickupAll = true, Drop = true, UndoDiscard = true }

function PlayerInventoryWorld.handle_world_item_action(ctx, player, raw, action, payload)
  local direct = WORLD_DIRECT_HANDLERS[action]
  if direct ~= nil then
    direct(ctx, player, raw, payload)
    return
  end
  local function fail_pickup_all(reason)
    if action == "PickupAll" then
      reply_loot(ctx, player, { ok = false, action = "PickupAll", reason = reason, pickedCount = 0, items = {} })
    end
  end
  if not raw or raw.Player ~= player or raw.load_state ~= "ready" then
    fail_pickup_all("not-ready")
    return
  end
  if action == "Pickup" and type(payload.value) ~= "string" and type(payload.value) ~= "number" then
    return
  end
  if action == "PickupAll" and payload.ids ~= nil and type(payload.ids) ~= "table" then
    fail_pickup_all("bad")
    return
  end
  local world = world_of(ctx)
  if not world then
    fail_pickup_all("unavailable")
    return
  end
  local env = world.ground_loot_env
  local world_save = env and env.opts and env.opts.save
  if not raw.inited or save_paused(ctx, player) then
    fail_pickup_all("save-busy")
    if action == "Pickup" then
      local id = tostring(payload.value)
      if world_save ~= ctx.save or (env and env.records and env.records[id] ~= nil) then
        reply_loot(ctx, player, { ok = false, action = "Pickup", id = id, reason = "save-busy" })
      end
    end
    return
  end
  if not item_bar_recd_ok(ctx, player) then
    fail_pickup_all("cooldown")
    return
  end
  local ok
  if type(world.handle_item_bar_action) == "function" then
    ok = world:handle_item_bar_action(player, payload, true) == true
  else
    local fb = WORLD_PICKUP_ACTIONS[action]
    ok = fb ~= nil and type(world[fb.method]) == "function" and fb.run(world, player, payload) == true
  end
  if ok and world_save ~= ctx.save then
    persist_player_data(ctx, player, raw, "item_bar:" .. action)
  end
end

return PlayerInventoryWorld
