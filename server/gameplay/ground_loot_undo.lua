-- 地面掉落物 5 秒撤销丢弃逻辑（L2 server.gameplay，从 ground_loot_inventory.lua 拆出）。
-- 无论成功或任何拒绝路径（含冷却、save_paused、can_act、已拾取、超时、满包），
-- 均同时向 LootResult 与 ItemBarResult 发回执，防止客户端撤销按钮卡在「撤销中」。
local InventoryStack = require("common.inventory_stack")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local GroundLootSlots = require("server.gameplay.ground_loot_slots")

local GroundLootUndo = {}

local function reply_undo(helpers, env, player, payload)
  helpers.reply(env, player, payload)
  if type(helpers.reply_item_bar) == "function" then
    helpers.reply_item_bar(env, player, payload)
  end
end

local function undo_fail(helpers, env, player, drop_id, reason, message)
  reply_undo(helpers, env, player, {
    ok = false, action = "UndoDiscard", drop_id = drop_id, reason = reason, message = message,
  })
  return false, reason
end

local function validate_undo_record(helpers, self, player, drop_id, skip_save_check)
  local env = self.ground_loot_env
  if self:is_disposed() then
    return nil, "disposed", "当前无法撤销丢弃"
  end
  if type(drop_id) ~= "string" or drop_id == "" then
    return nil, "bad", "无效的丢弃编号"
  end
  local tree = helpers.lookup_tree(env, player)
  if not helpers.player_can_act(tree) then
    return nil, "cannot-act", "当前无法撤销丢弃"
  end
  if not skip_save_check and helpers.save_busy(env, player) then
    return nil, "save-busy", "存档同步中，请稍后再试"
  end
  local rec = env.undo_records and env.undo_records[drop_id] or nil
  if rec == nil or rec.user_id ~= player.UserId then
    return nil, "expired", "撤销已超时"
  end
  if env.clock.now() > rec.expires_at then
    env.undo_records[drop_id] = nil
    return nil, "expired", "撤销已超时"
  end
  if rec.undoing == true then
    return nil, "busy", "撤销处理中，请稍候"
  end
  local row = env.records[drop_id]
  if rec.picked_up == true or row == nil then
    env.undo_records[drop_id] = nil
    return nil, "already_picked_up", "已被拾取"
  end
  return { tree = tree, rec = rec, row = row }, nil, nil
end

function GroundLootUndo.begin_undo_discard(helpers, self, player, drop_id)
  local env = self.ground_loot_env
  local ctx, reason, message = validate_undo_record(helpers, self, player, drop_id, true)
  if ctx == nil then
    return undo_fail(helpers, env, player, drop_id, reason, message)
  end
  ctx.rec.undoing = true
  return true, {
    drop_id = drop_id,
    rec = ctx.rec,
    spec = {
      itemId = ctx.row.itemId,
      count = ctx.row.count or 1,
      mult = ctx.row.mult,
      cooked = ctx.row.cooked,
      saved = ctx.row.cooked ~= nil and { k = ctx.row.cooked } or nil,
    },
  }
end

function GroundLootUndo.abort_undo_discard(helpers, self, player, drop_id, reason, message)
  local env = self.ground_loot_env
  local rec = env.undo_records and env.undo_records[drop_id] or nil
  if rec ~= nil then rec.undoing = nil end
  return undo_fail(helpers, env, player, drop_id, reason or "rejected", message or "撤销丢弃失败")
end

function GroundLootUndo.commit_undo_discard(helpers, self, player, drop_id, placed_container, placed_slot)
  local env = self.ground_loot_env
  local rec = env.undo_records and env.undo_records[drop_id] or nil
  local row = env.records[drop_id]
  if rec == nil or row == nil then
    if rec ~= nil then env.undo_records[drop_id] = nil end
    return undo_fail(helpers, env, player, drop_id, "already_picked_up", "已被拾取")
  end
  SpokeRuntime.batch(function()
    local zone = helpers.zone_of(env.zones, row.zoneId)
    if zone and zone.ground_loot then zone.ground_loot:drop(row.key) end
  end)
  env.undo_records[drop_id] = nil
  helpers.publish(env)
  reply_undo(helpers, env, player, {
    ok = true,
    action = "UndoDiscard",
    drop_id = drop_id,
    item_id = rec.item_id,
    item_name = rec.item_name,
    count = rec.count,
    container = placed_container,
    source = InventoryStack.source_label(placed_container),
    slot = placed_slot,
  })
  return true
end

function GroundLootUndo.try_undo_discard(helpers, self, player, drop_id)
  local env, game_cfg = self.ground_loot_env, helpers.game_cfg
  local items_cfg = game_cfg.Items
  local ctx, reason, message = validate_undo_record(helpers, self, player, drop_id, false)
  if ctx == nil then
    return undo_fail(helpers, env, player, drop_id, reason, message)
  end
  local tree, rec, row = ctx.tree, ctx.rec, ctx.row
  if not GroundLootSlots.can_accept(items_cfg, tree, row.itemId, row.count or 1, row) then
    return undo_fail(helpers, env, player, drop_id, "full", "背包已满")
  end

  local committed, placed_container, placed_slot = false, nil, nil
  SpokeRuntime.batch(function()
    local current = env.records[drop_id]
    if current == nil or not helpers.player_can_act(tree) or helpers.save_busy(env, player) then return end
    if not GroundLootSlots.can_accept(items_cfg, tree, current.itemId, current.count or 1, current) then return end
    local ok_grant, dst_container, dst_slot = GroundLootSlots.grant(items_cfg, tree, current, rec.container, rec.slot)
    if not ok_grant then return end
    local zone = helpers.zone_of(env.zones, current.zoneId)
    if zone and zone.ground_loot then zone.ground_loot:drop(current.key) end
    committed = env.records[drop_id] == nil
    placed_container, placed_slot = dst_container, dst_slot
  end)
  if not committed then
    return undo_fail(helpers, env, player, drop_id, "already_picked_up", "已被拾取")
  end
  env.undo_records[drop_id] = nil
  helpers.persist_player_inventory(env, player, "loot:undo_discard")
  helpers.publish(env)
  reply_undo(helpers, env, player, {
    ok = true,
    action = "UndoDiscard",
    drop_id = drop_id,
    item_id = rec.item_id,
    item_name = rec.item_name,
    count = rec.count,
    container = placed_container,
    source = InventoryStack.source_label(placed_container),
    slot = placed_slot,
  })
  return true
end

return GroundLootUndo
