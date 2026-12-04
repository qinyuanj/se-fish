-- 获得提示流纯数据模型与服务端事件归一化（归属 L2 client.views，由 loot_feed_view 复用）：
-- 负责 2 秒内同种物品合并、最多显示 3 条裁剪、2.5 秒获得淡出与 5 秒丢弃撤销倒计时、
-- 已被拾取/已撤销状态切换、ItemBarState 增量差量统计与服务端下行事件解析。

local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local Tokens = require("client.ui.tokens")

local LootFeedModel = {}

LootFeedModel.MAX_VISIBLE = 3
LootFeedModel.MERGE_WINDOW_SEC = 2.0
LootFeedModel.GAIN_DURATION_SEC = 2.5
LootFeedModel.DISCARD_DURATION_SEC = 5.0
LootFeedModel.FADE_OUT_SEC = 0.35
LootFeedModel.EVENT_DEDUP_WINDOW_SEC = 0.5
LootFeedModel.UNDO_NOTIFY_DEDUP_SEC = 0.05

--- 解析物品显示名称：优先显式名称 → GameCfg.Items.Definitions → GameCfg.Fish → 原始 ID。
---@param item_id any
---@param fallback_name any
---@return string
function LootFeedModel.resolve_item_name(item_id, fallback_name)
  if type(fallback_name) == "string" and fallback_name ~= "" then return fallback_name end
  if type(item_id) == "string" and item_id ~= "" then
    if item_id == "coin" then return "金币" end
    local defs = GameCfg.Items and GameCfg.Items.Definitions
    local def = defs and defs[item_id] or nil
    if type(def) == "table" and type(def.Name) == "string" and def.Name ~= "" then return def.Name end
    local fish = GameCfg.Fish and GameCfg.Fish[item_id] or nil
    if type(fish) == "table" and type(fish.Name) == "string" and fish.Name ~= "" then return fish.Name end
    return item_id
  end
  return "物品"
end

--- 解析图标资产与染色：优先物品配置 def.Icon，缺失时按品类回退已登记官方资产。
---@param item_id any
---@param kind string
---@return string, table
function LootFeedModel.resolve_icon(item_id, kind)
  if item_id == "coin" then return Tokens.ASSET.COIN, Tokens.COLOR.TINT_WHITE end
  local defs = GameCfg.Items and GameCfg.Items.Definitions
  ---@type table<string, any>|nil
  local def = type(item_id) == "string" and defs and defs[item_id] or nil
  if type(def) == "table" and type(def.Icon) == "string" and def.Icon ~= "" then
    local tint = type(def.IconColor) == "table" and def.IconColor or Tokens.COLOR.TINT_WHITE
    return def.Icon, tint
  end
  if kind == "discard" then return Tokens.ASSET.CIRCLE, Tokens.COLOR.DANGER end
  if type(def) == "table" then
    if def.Type == "鱼饵" then return Tokens.ASSET.CIRCLE, Tokens.COLOR.FRIENDLY_CYAN end
    if def.Type == "鱼" or def.Type == "鱼获" or def.Type == "食物" or def.Type == "极品食物" then
      return Tokens.ASSET.ICON_FOOD, Tokens.COLOR.TINT_WHITE
    end
  end
  return Tokens.ASSET.CIRCLE, Tokens.COLOR.TEXT_GOLD
end

--- 创建纯内存提示流状态。
---@param options table|nil
---@return table
function LootFeedModel.new_state(options)
  options = options or {}
  return {
    entries = {},
    seq = 0,
    max_visible = type(options.max_visible) == "number" and math.max(1, math.floor(options.max_visible)) or LootFeedModel.MAX_VISIBLE,
    merge_window = type(options.merge_window) == "number" and options.merge_window or LootFeedModel.MERGE_WINDOW_SEC,
    gain_duration = type(options.gain_duration) == "number" and options.gain_duration or LootFeedModel.GAIN_DURATION_SEC,
    discard_duration = type(options.discard_duration) == "number" and options.discard_duration or LootFeedModel.DISCARD_DURATION_SEC,
  }
end

local function trim_to_limit(state)
  while #state.entries > state.max_visible do
    local drop_idx = 1
    for i = 1, #state.entries do
      if state.entries[i].kind == "gain" then drop_idx = i; break end
    end
    table.remove(state.entries, drop_idx)
  end
end

--- 清理已过期或已撤销的条目。
---@param state table
---@param now number
---@return boolean changed
function LootFeedModel.prune(state, now)
  if type(state) ~= "table" or type(now) ~= "number" then return false end
  local changed = false
  for i = #state.entries, 1, -1 do
    local row = state.entries[i]
    if row.undone == true or now >= row.expires_at then
      table.remove(state.entries, i)
      changed = true
    end
  end
  return changed
end

--- 推入一条获得提示；2 秒内同种物品自动合并数量并刷新 2.5 秒计时。
---@param state table
---@param entry table
---@param now number
---@return table|nil
function LootFeedModel.push_gain(state, entry, now)
  if type(state) ~= "table" or type(entry) ~= "table" then return nil end
  local ts = type(now) == "number" and now or 0
  LootFeedModel.prune(state, ts)
  local item_id = entry.item_id or entry.itemId or entry.fish_id or entry.fishId
  local name = LootFeedModel.resolve_item_name(item_id, entry.item_name or entry.name)
  local add_count = math.max(1, math.floor(tonumber(entry.count) or 1))
  local key = (type(item_id) == "string" and item_id ~= "") and item_id or name

  for i = #state.entries, 1, -1 do
    local row = state.entries[i]
    if row.kind == "gain" and row.merge_key == key and (ts - row.updated_at) <= state.merge_window then
      row.count = row.count + add_count
      row.updated_at = ts
      row.expires_at = ts + state.gain_duration
      state.seq = state.seq + 1
      row.rev = state.seq
      return row
    end
  end

  local icon, color = LootFeedModel.resolve_icon(item_id, "gain")
  state.seq = state.seq + 1
  local row = {
    id = "gain:" .. tostring(state.seq), kind = "gain", merge_key = key,
    item_id = item_id, name = name, count = add_count,
    icon = entry.icon or icon, icon_color = entry.color or color,
    created_at = ts, updated_at = ts, expires_at = ts + state.gain_duration, rev = state.seq,
  }
  state.entries[#state.entries + 1] = row
  trim_to_limit(state)
  return row
end

local function row_matches_id(row, target_id)
  if target_id == nil then return false end
  if row.loot_id == target_id or row.id == target_id then return true end
  return row.loot_id ~= nil and tostring(row.loot_id) == tostring(target_id)
end

--- 推入一条丢弃撤销行（带 5 秒倒计时与可点击撤销按钮）。
---@param state table
---@param entry table
---@param now number
---@return table|nil
function LootFeedModel.push_discard(state, entry, now)
  if type(state) ~= "table" or type(entry) ~= "table" then return nil end
  local ts = type(now) == "number" and now or 0
  LootFeedModel.prune(state, ts)
  local item_id = entry.item_id or entry.itemId
  local loot_id = entry.drop_id or entry.loot_id or entry.lootId
  local duration = (type(entry.undo_sec) == "number" and entry.undo_sec > 0) and entry.undo_sec or state.discard_duration
  if loot_id ~= nil then
    for _, existing in ipairs(state.entries) do
      if existing.kind == "discard" and not existing.undone and row_matches_id(existing, loot_id) then
        existing.updated_at = ts
        existing.expires_at = ts + duration
        state.seq = state.seq + 1
        existing.rev = state.seq
        return existing
      end
    end
  end
  local name = LootFeedModel.resolve_item_name(item_id, entry.item_name or entry.name)
  local count = math.max(1, math.floor(tonumber(entry.count) or 1))
  local icon, color = LootFeedModel.resolve_icon(item_id, "discard")

  state.seq = state.seq + 1
  local row = {
    id = "discard:" .. tostring(state.seq), kind = "discard",
    drop_id = loot_id, loot_id = loot_id, item_id = item_id, name = name, count = count,
    icon = icon, icon_color = color,
    created_at = ts, updated_at = ts, expires_at = ts + duration,
    picked_up = entry.picked_up == true, undone = false, seen_on_ground = false, rev = state.seq,
  }
  state.entries[#state.entries + 1] = row
  trim_to_limit(state)
  return row
end

--- 标记对应丢弃行已被拾取。
---@param state table
---@param target_id any
---@return boolean changed
function LootFeedModel.mark_picked_up(state, target_id)
  if type(state) ~= "table" or target_id == nil then return false end
  local changed = false
  for _, row in ipairs(state.entries) do
    if row.kind == "discard" and not row.picked_up and row_matches_id(row, target_id) then
      row.picked_up = true
      row.undo_pending = false
      row.undo_sent_at = nil
      state.seq = state.seq + 1
      row.rev = state.seq
      changed = true
    end
  end
  return changed
end

--- 复位处于撤销中状态的丢弃行（回执失败/冷却拦截/超时兜底）。
---@param state table
---@param target_id any|nil
---@return boolean changed
function LootFeedModel.reset_undo_pending(state, target_id)
  if type(state) ~= "table" then return false end
  local changed = false
  for _, row in ipairs(state.entries) do
    if row.kind == "discard" and row.undo_pending == true
        and (target_id == nil or row_matches_id(row, target_id)) then
      row.undo_pending = false
      row.undo_sent_at = nil
      state.seq = state.seq + 1
      row.rev = state.seq
      changed = true
    end
  end
  return changed
end

--- 标记对应丢弃行已撤销并移除；同时返回被移除条目列表以便抑制误弹获得提示。
---@param state table
---@param target_id any
---@return boolean changed
---@return table[] removed
function LootFeedModel.mark_undone(state, target_id)
  if type(state) ~= "table" or target_id == nil then return false, {} end
  local changed = false
  local removed = {}
  for i = #state.entries, 1, -1 do
    local row = state.entries[i]
    if row.kind == "discard" and row_matches_id(row, target_id) then
      row.undone = true
      row.undo_pending = false
      row.undo_sent_at = nil
      removed[#removed + 1] = row
      table.remove(state.entries, i)
      changed = true
    end
  end
  return changed, removed
end

local function is_boss_bait(item_id)
  if type(item_id) ~= "string" then return false end
  local defs = GameCfg.Items and GameCfg.Items.Definitions
  local def = defs and defs[item_id] or nil
  if type(def) == "table" and def.BossBait == true then return true end
  local boss_map = GameCfg.Casting and GameCfg.Casting.BossBait
  return type(boss_map) == "table" and boss_map[item_id] ~= nil
end

local function collect_inventory_counts(snapshot)
  local counts = {}
  if type(snapshot) ~= "table" then return counts end
  local function add_list(list)
    if type(list) ~= "table" then return end
    for _, slot in pairs(list) do
      if type(slot) == "table" then
        local id = slot.itemId or slot.id
        local cnt = tonumber(slot.count) or 0
        if type(id) == "string" and id ~= "" and cnt > 0 then
          counts[id] = (counts[id] or 0) + math.floor(cnt)
        end
      end
    end
  end
  local function add_map(map, skip_boss_bait)
    if type(map) ~= "table" then return end
    for id, cnt in pairs(map) do
      if type(id) == "string" and id ~= "" and type(cnt) == "number" and cnt > 0 then
        if not (skip_boss_bait and is_boss_bait(id)) then
          counts[id] = (counts[id] or 0) + math.floor(cnt)
        end
      end
    end
  end
  add_list(snapshot.slots); add_list(snapshot.backpack)
  -- 服务端快照已把快捷栏首领饵并入 snapshot.bait，统计 bait 时跳过首领饵防翻倍
  add_map(snapshot.bait, true); add_map(snapshot.weapons, false)
  return counts
end

--- 对比前后 ItemBarState 快照，返回新增物品的确定性列表。
---@param prev_snapshot table|nil
---@param next_snapshot table|nil
---@return { item_id: string, count: number }[]
function LootFeedModel.diff_inventory(prev_snapshot, next_snapshot)
  if type(prev_snapshot) ~= "table" or type(next_snapshot) ~= "table" then return {} end
  local prev_counts = collect_inventory_counts(prev_snapshot)
  local next_counts = collect_inventory_counts(next_snapshot)
  local ids = {}
  for id, cnt in pairs(next_counts) do
    local delta = cnt - (prev_counts[id] or 0)
    if delta > 0 then ids[#ids + 1] = { item_id = id, count = delta } end
  end
  table.sort(ids, function(a, b) return a.item_id < b.item_id end)
  return ids
end

local function undo_failure_action(p, lid)
  if (p.reason == "already_picked_up" or p.picked_up == true) and lid ~= nil then
    return { { kind = "picked_up", loot_id = lid } }
  end
  if p.reason == "expired" then
    return { { kind = "undo_expired", loot_id = lid, message = p.message } }
  end
  return { { kind = "undo_failed", loot_id = lid, reason = p.reason, message = p.message } }
end

--- 解析服务端下行事件为标准提示流动作列表。
---@param event any
---@return table[]|nil
function LootFeedModel.extract_server_event(event)
  if type(event) ~= "table" or type(event.payload) ~= "table" then return nil end
  local ch, p = event.channel, event.payload
  local lid = p.drop_id or p.lootId or p.loot_id
  local item_id = p.itemId or p.item_id or p.fishId or p.fish_id
  local item_name = p.item_name or p.itemName or p.name
  if ch == "LootFeedEvent" then
    return { p }
  elseif ch == Protocol.S2C.LootResult then
    if p.ok == true then
      if p.action == "Drop" and item_id then
        return { { kind = "discard", drop_id = lid, loot_id = lid, item_id = item_id, name = item_name, count = p.count or 1, undo_sec = p.undo_sec } }
      elseif p.action == "UndoDiscard" then
        return { { kind = "undone", loot_id = lid, item_id = item_id, count = p.count } }
      elseif p.action == "PickupAll" and type(p.items) == "table" then
        local out = {}
        for _, it in ipairs(p.items) do
          local rid = type(it) == "table" and (it.itemId or it.item_id) or nil
          if type(rid) == "string" and rid ~= "" then
            out[#out + 1] = { kind = "gain", item_id = rid, name = it.item_name or it.name, count = it.count or 1 }
          end
        end
        return #out > 0 and out or nil
      elseif item_id then
        return { { kind = "gain", item_id = item_id, name = item_name, count = p.count or 1 } }
      end
    elseif p.action == "UndoDiscard" then
      return undo_failure_action(p, lid)
    elseif p.picked_up == true and lid ~= nil then
      return { { kind = "picked_up", loot_id = lid } }
    end
  elseif ch == Protocol.S2C.ItemBarResult then
    if p.ok == true then
      if (p.action == "Discard" or p.action == "Drop" or p.op == "discard") and item_id then
        return { { kind = "discard", drop_id = lid, loot_id = lid, item_id = item_id, name = item_name, count = p.count or 1, undo_sec = p.undo_sec } }
      elseif p.action == "Pickup" and item_id then
        return { { kind = "gain", item_id = item_id, name = item_name, count = p.count or 1 } }
      elseif p.action == "UndoDiscard" then
        return { { kind = "undone", loot_id = lid, item_id = item_id, count = p.count } }
      end
    elseif p.action == "UndoDiscard" then
      return undo_failure_action(p, lid)
    end
  elseif ch == Protocol.S2C.ShopResult and p.ok == true and p.action ~= "Sell" and item_id then
    local shop_count = p.count
    if type(shop_count) ~= "number" and type(p.itemAfter) == "number" and type(p.itemBefore) == "number" then
      shop_count = math.max(1, math.floor(p.itemAfter - p.itemBefore))
    end
    return { { kind = "gain", item_id = item_id, name = item_name, count = shop_count or 1 } }
  elseif ch == Protocol.S2C.BlindboxResult and p.ok == true and type(p.draws) == "table" then
    local out = {}
    for _, draw in ipairs(p.draws) do
      if type(draw) == "table" and draw.landed ~= true then
        local rid = draw.itemKey
        if type(rid) == "string" and rid ~= "" then
          out[#out + 1] = {
            kind = "gain",
            item_id = rid,
            name = draw.itemName or draw.name,
            count = draw.count or 1,
          }
        end
      end
    end
    return #out > 0 and out or nil
  elseif ch == Protocol.S2C.CastState and p.phase == "landed" and type(p.fishId) == "string" and p.fishId ~= "" then
    return { { kind = "gain", item_id = p.fishId, name = item_name, count = 1, cast_id = p.castId } }
  end
  return nil
end

--- 创建双向短窗去重追踪器（event_gains 与 snapshot_gains 分桶）。
---@return { event_gains: table<string, { count: number, at: number }>, snapshot_gains: table<string, { count: number, at: number }> }
function LootFeedModel.new_dedup_tracker()
  return { event_gains = {}, snapshot_gains = {} }
end

--- 记录短窗去重额度（供离散事件与 ItemBarState 双向抵扣）。
---@param bucket table<string, { count: number, at: number }>
---@param item_id any
---@param count any
---@param now number
---@param window_sec number|nil
function LootFeedModel.record_credit(bucket, item_id, count, now, window_sec)
  if type(bucket) ~= "table" or type(item_id) ~= "string" or item_id == "" then return end
  local ts = type(now) == "number" and now or 0
  local win = type(window_sec) == "number" and window_sec or LootFeedModel.EVENT_DEDUP_WINDOW_SEC
  local add = math.max(1, math.floor(tonumber(count) or 1))
  local prev = bucket[item_id]
  if prev ~= nil and (ts - prev.at) <= win then
    prev.count = prev.count + add
    prev.at = ts
  else
    for k, v in pairs(bucket) do
      if (ts - v.at) > win then bucket[k] = nil end
    end
    bucket[item_id] = { count = add, at = ts }
  end
end

--- 从短窗去重额度中抵扣指定数量，返回尚未被抵扣的剩余数量。
---@param bucket table<string, { count: number, at: number }>
---@param item_id any
---@param amount any
---@param now number
---@param window_sec number|nil
---@return number remaining
function LootFeedModel.consume_credit(bucket, item_id, amount, now, window_sec)
  ---@type number
  local req = math.max(0, math.floor(tonumber(amount) or 0))
  if req <= 0 or type(bucket) ~= "table" or type(item_id) ~= "string" or item_id == "" then return req end
  local ts = type(now) == "number" and now or 0
  local win = type(window_sec) == "number" and window_sec or LootFeedModel.EVENT_DEDUP_WINDOW_SEC
  local recent = bucket[item_id]
  if recent ~= nil then
    if (ts - recent.at) <= win then
      local absorbed = math.min(recent.count, req)
      recent.count = recent.count - absorbed
      req = req - absorbed
      if recent.count <= 0 then bucket[item_id] = nil end
    else
      bucket[item_id] = nil
    end
  end
  return req
end

return LootFeedModel
