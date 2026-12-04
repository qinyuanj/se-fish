-- Spoke 主 HUD 左下获得提示流与丢弃撤销行视图（归属 L2 client.views）：
-- 位于左下 loot_feed 矩形区（摇杆 ENGINE_RESERVED 上方），避开中央主视野；
-- 纯数据与事件归并逻辑见 client/views/loot_feed_model.lua，本文件只负责 EUI 节点复用、淡入淡出与 Spoke 绑定。

local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local Model = require("client.views.loot_feed_model")

local LootFeedView = {}

local ROW_H = 48
local ROW_GAP = 8
local COMPACT_ROW_H = 36
local COMPACT_ROW_GAP = 4
local ICON_SIZE = 24
local UNDO_BTN_W = 104
local UNDO_BTN_H = 44
local COMPACT_UNDO_BTN_H = 32
local UNDO_PENDING_TIMEOUT_SEC = 1.5

local UNDO_FAIL_HINTS = {
  full = "背包已满，无法撤销",
  cooldown = "操作太快，请稍后再试",
  ["cannot-act"] = "当前无法撤销丢弃",
  ["save-busy"] = "存档同步中，请稍后再试",
  save_paused = "存档同步中，请稍后再试",
}

-- 透出纯模型常量与函数，供单测与 Wave 2 直接调用。
LootFeedView.MAX_VISIBLE = Model.MAX_VISIBLE
LootFeedView.MERGE_WINDOW_SEC = Model.MERGE_WINDOW_SEC
LootFeedView.GAIN_DURATION_SEC = Model.GAIN_DURATION_SEC
LootFeedView.DISCARD_DURATION_SEC = Model.DISCARD_DURATION_SEC
LootFeedView.FADE_OUT_SEC = Model.FADE_OUT_SEC
LootFeedView.resolve_item_name = Model.resolve_item_name
LootFeedView.resolve_icon = Model.resolve_icon
LootFeedView.new_state = Model.new_state
LootFeedView.prune = Model.prune
LootFeedView.push_gain = Model.push_gain
LootFeedView.push_discard = Model.push_discard
LootFeedView.mark_picked_up = Model.mark_picked_up
LootFeedView.mark_undone = Model.mark_undone
LootFeedView.diff_inventory = Model.diff_inventory

local function resolve_clock(ctx)
  if type(ctx) ~= "table" then return nil end
  if type(ctx.store) == "table" and type(ctx.store.clock) == "table" then
    return ctx.store.clock
  end
  return ctx.clock
end

local function compute_opacity(remaining)
  if remaining <= 0 then return 0 end
  if remaining < Model.FADE_OUT_SEC then
    return Tokens.OPACITY.HUD_STRIP * math.max(0, remaining / Model.FADE_OUT_SEC)
  end
  return Tokens.OPACITY.HUD_STRIP
end

local function format_row_text(row, now)
  if row.kind == "discard" then
    local rem = math.max(1, math.ceil(row.expires_at - now))
    local suffix = row.count > 1 and (" ×" .. tostring(row.count)) or ""
    return string.format("已丢弃 %s%s (%ds)", row.name, suffix, rem)
  end
  return string.format("%s ×%d", row.name, row.count)
end

---@param scope table
---@param ctx table
---@param options table|nil { max_visible?, merge_window?, gain_duration?, discard_duration?, diff_item_bar?, on_undo_discard?, get_resolution? }
---@return table controller
function LootFeedView.mount(scope, ctx, options)
  options = options or {}
  local resolution = ViewUtil.get_resolution(ctx, options)
    or Primitives.resolution(ctx, options)
    or { x = 1920, y = 1080 }
  local layout = MainHudLayout.compute({
    width = resolution.x,
    height = resolution.y,
    itemBarSlots = 0,
    reeling = false,
  })
  local feed_rect = layout.rects.loot_feed or Layout.from_bottom_left(20, 388, 360, 168)
  local row_w = Layout.snap4(feed_rect.w, 240)
  local compact_rows = feed_rect.h < (ROW_H * Model.MAX_VISIBLE + ROW_GAP * (Model.MAX_VISIBLE - 1))
  local row_h = compact_rows and COMPACT_ROW_H or ROW_H
  local row_gap = compact_rows and COMPACT_ROW_GAP or ROW_GAP
  local undo_btn_h = compact_rows and COMPACT_UNDO_BTN_H or UNDO_BTN_H
  local label_h = math.max(24, row_h - 8)
  local label_fs = compact_rows and Tokens.FONT_SIZE.MICRO or Tokens.FONT_SIZE.CAPTION
  local max_fit = math.max(1, math.floor((feed_rect.h + row_gap) / (row_h + row_gap)))
  local state = Model.new_state(options)
  local slot_count = math.min(state.max_visible, max_fit)

  local container = Primitives.container(scope, ctx, {
    name = "LootFeedContainer",
    parent = ctx.root_node,
    rect = feed_rect,
    z_order = Tokens.Z.HUD_CONTENT,
    visible = true,
    touch = false,
    swallow = false,
  })
  if type(ctx.store) == "table" and ctx.store.active_modal ~= nil then
    scope:effect("LootFeedZOrderSync", function(es)
      -- 模态打开（如统一菜单背包页）时抬升至遮罩之上确保左下撤销条可点；常态回落 HUD 层避让左侧 GM 抽屉
      local modal_open = es:d(ctx.store.active_modal) ~= nil
      container.LocalZOrder = modal_open and Tokens.Z.LOOT_FEED or Tokens.Z.HUD_CONTENT
    end)
  end

  local clock = resolve_clock(ctx)
  local function read_now()
    if type(clock) == "table" and type(clock.now) == "function" then
      local val = clock.now()
      if type(val) == "number" then return val end
    end
    return 0
  end

  local label_left = 12 + ICON_SIZE + 8
  local gain_label_w = Layout.snap4(row_w - label_left - 12, 80)
  local discard_label_w = Layout.snap4(row_w - label_left - UNDO_BTN_W - 12, 80)
  local slots = {} ---@type { bg: any, icon: any, label: any, undo_btn: any, bound_entry: table|nil, last_id: string|nil }[]
  ---@type fun()
  local render

  local function handle_undo(slot_index)
    local slot = slots[slot_index]
    ---@type table|nil
    local entry = slot and slot.bound_entry or nil
    if entry == nil or entry.kind ~= "discard" or entry.picked_up or entry.undone or entry.undo_pending then return end
    local cb = options.on_undo_discard or (ctx.services and ctx.services.undo_discard)
    local async_mode = type(ctx.store) == "table" and ctx.store.on_server_event ~= nil
    if async_mode then
      entry.undo_pending = true
      entry.undo_sent_at = read_now()
    end
    if type(cb) == "function" and cb(entry) == false then
      if async_mode then
        entry.undo_pending = false
        entry.undo_sent_at = nil
      end
      return
    end
    if not async_mode then Model.mark_undone(state, entry.id) end
    render()
  end

  for i = 1, slot_count do
    local row_y = row_h / 2 + (i - 1) * (row_h + row_gap)
    local bg = Primitives.strip(scope, ctx, {
      name = "LootFeedRow_" .. tostring(i),
      parent = container,
      rect = Layout.rect(row_w / 2, row_y, row_w, row_h),
      color = Tokens.COLOR.HUD_STRIP,
      opacity = Tokens.OPACITY.HUD_STRIP,
      z_order = 1,
      visible = false,
    })
    local icon = Primitives.image(scope, ctx, {
      name = "LootFeedIcon_" .. tostring(i),
      parent = bg,
      rect = Layout.rect(12 + ICON_SIZE / 2, row_h / 2, ICON_SIZE, ICON_SIZE),
      image = Tokens.ASSET.CIRCLE,
      color = Tokens.COLOR.TEXT_GOLD,
      z_order = 1,
      touch = false,
      swallow = false,
    })
    local label = Primitives.label(scope, ctx, {
      name = "LootFeedLabel_" .. tostring(i),
      parent = bg,
      rect = Layout.rect(label_left + gain_label_w / 2, row_h / 2, gain_label_w, label_h),
      text = "",
      font_size = label_fs,
      bold = true,
      color = Tokens.COLOR.WHITE,
      outline = true,
      outline_color = Tokens.COLOR.OUTLINE_DARK,
      align_x = 0,
      align_y = 1,
      z_order = 2,
    })
    local undo_btn = Controls.button(scope, ctx, {
      name = "BtnLootFeedUndo_" .. tostring(i),
      parent = bg,
      rect = Layout.rect(row_w - 4 - UNDO_BTN_W / 2, row_h / 2, UNDO_BTN_W, undo_btn_h),
      text = "撤销",
      variant = "hud_gold",
      font_size = label_fs,
      z_order = 3,
      visible = false,
      on_click = function() handle_undo(i) end,
    })
    slots[i] = { bg = bg, icon = icon, label = label, undo_btn = undo_btn, bound_entry = nil, last_id = nil }
  end

  render = function()
    local now = read_now()
    for _, row in ipairs(state.entries) do
      if row.kind == "discard" and row.undo_pending == true
          and type(row.undo_sent_at) == "number" and (now - row.undo_sent_at) >= UNDO_PENDING_TIMEOUT_SEC then
        row.undo_pending = false
        row.undo_sent_at = nil
      end
    end
    Model.prune(state, now)
    local start_idx = math.max(1, #state.entries - slot_count + 1)
    for i = 1, slot_count do
      local slot = slots[i]
      if slot ~= nil then
        local entry = state.entries[start_idx + i - 1]
        slot.bound_entry = entry
        if entry == nil then
          slot.bg.Visible = false
          slot.undo_btn.Visible = false
          slot.label.Text = ""
          slot.last_id = nil
        else
          local is_new = slot.last_id ~= entry.id
          slot.last_id = entry.id
          slot.bg.Visible = true
          slot.icon.Image = entry.icon
          slot.icon.Color = Tokens.color(entry.icon_color)
          slot.label.Text = format_row_text(entry, now)
          local is_discard = entry.kind == "discard"
          local lw = is_discard and discard_label_w or gain_label_w
          Layout.apply(slot.label, Layout.rect(label_left + lw / 2, row_h / 2, lw, label_h))
          slot.undo_btn.Visible = is_discard
          if is_discard then
            if entry.picked_up then
              Controls.set_button_enabled(slot.undo_btn, false)
              Controls.set_button_text(slot.undo_btn, "已被拾取")
            elseif entry.undo_pending then
              Controls.set_button_enabled(slot.undo_btn, false)
              Controls.set_button_text(slot.undo_btn, "撤销中")
            else
              Controls.set_button_enabled(slot.undo_btn, true, "hud_gold")
              Controls.set_button_text(slot.undo_btn, "撤销")
            end
          end
          if is_new then
            Primitives.tween_fade_in(slot.bg, Tokens.OPACITY.HUD_STRIP, Tokens.ANIM.FAST)
          else
            slot.bg.Opacity = compute_opacity(entry.expires_at - now)
          end
        end
      end
    end
  end

  local dedup = Model.new_dedup_tracker()
  local recent_event_gains = dedup.event_gains
  local recent_snapshot_gains = dedup.snapshot_gains
  ---@type table<string, { kind: string, at: number }>
  local recent_undo_results = {}
  local last_landed_cast_id = nil

  local function try_record_undo(target_id, kind, dedup_window, now, force_allow)
    if target_id == nil then return true end
    local key = tostring(target_id)
    local prev = recent_undo_results[key]
    if not force_allow and prev ~= nil and prev.kind == kind and (now - prev.at) <= dedup_window then
      return false
    end
    for k, v in pairs(recent_undo_results) do
      if (now - v.at) > Model.EVENT_DEDUP_WINDOW_SEC then recent_undo_results[k] = nil end
    end
    recent_undo_results[key] = { kind = kind, at = now }
    return true
  end

  local function build_ground_present_set(ground)
    local present = {}
    if type(ground) ~= "table" then return present end
    local source = type(ground.list) == "table" and ground.list or ground
    for key, item in pairs(source) do
      if type(item) == "table" then
        local id = item.id or item.Id or item.lootId or item.loot_id or key
        if id ~= nil then
          present[id] = true
          present[tostring(id)] = true
        end
      end
    end
    return present
  end

  local function apply_action(action, from_server_event)
    if type(action) ~= "table" then return end
    local now = read_now()
    if action.kind == "discard" then
      local row = Model.push_discard(state, action, now)
      -- 服务端 place_row 会先发 LootState 再发 LootResult(Drop)，推入时立即同步一次在场标记
      if row ~= nil and row.loot_id ~= nil and type(ctx.store) == "table" and ctx.store.loot ~= nil then
        local present = build_ground_present_set(ctx.store.loot:now())
        if present[row.loot_id] or present[tostring(row.loot_id)] then
          row.seen_on_ground = true
        end
      end
      render()
    elseif action.kind == "picked_up" then
      if Model.mark_picked_up(state, action.loot_id or action.id) then render() end
    elseif action.kind == "undone" then
      local target_id = action.loot_id or action.id
      if not try_record_undo(target_id, "undone", Model.EVENT_DEDUP_WINDOW_SEC, now, false) then
        return
      end
      local changed, removed = Model.mark_undone(state, target_id)
      local suppressed_already = false
      for _, row in ipairs(removed) do
        if row.undo_gain_suppressed == true then
          suppressed_already = true
        elseif type(row.item_id) == "string" and row.item_id ~= "" then
          Model.record_credit(recent_event_gains, row.item_id, row.count, now)
        end
      end
      if #removed == 0 and not suppressed_already and type(action.item_id) == "string" and action.item_id ~= "" then
        Model.record_credit(recent_event_gains, action.item_id, action.count or 1, now)
      end
      if changed then render() end
    elseif action.kind == "undo_expired" then
      local target_id = action.loot_id or action.id
      local changed
      if target_id ~= nil then
        changed = Model.mark_undone(state, target_id)
      else
        changed = Model.reset_undo_pending(state, nil)
      end
      if try_record_undo(target_id, "undo_expired", Model.UNDO_NOTIFY_DEDUP_SEC, now, changed) then
        ViewUtil.notify(ctx, action.message or "撤销已超时")
      end
      if changed then render() end
    elseif action.kind == "undo_failed" then
      local target_id = action.loot_id or action.id
      local changed = Model.reset_undo_pending(state, target_id)
      if try_record_undo(target_id, "undo_failed", Model.UNDO_NOTIFY_DEDUP_SEC, now, changed) then
        ViewUtil.notify(ctx, action.message or UNDO_FAIL_HINTS[action.reason] or "撤销失败，请重试")
      end
      if changed then render() end
    else
      if action.cast_id ~= nil then
        if last_landed_cast_id == action.cast_id then return end
        last_landed_cast_id = action.cast_id
        Model.push_gain(state, action, now)
        render()
        return
      end
      local entry = action
      ---@type number
      local req_count = math.max(1, math.floor(tonumber(action.count) or 1))
      if from_server_event then
        local item_id = action.item_id or action.itemId or action.fish_id or action.fishId
        local remaining = Model.consume_credit(recent_snapshot_gains, item_id, req_count, now)
        if remaining <= 0 then return end
        if remaining ~= req_count then
          entry = {}
          for k, v in pairs(action) do entry[k] = v end
          entry.count = remaining
        end
        req_count = remaining
      end
      local row = Model.push_gain(state, entry, now)
      if row ~= nil and from_server_event and type(row.item_id) == "string" and row.item_id ~= "" then
        Model.record_credit(recent_event_gains, row.item_id, req_count, now)
      end
      render()
    end
  end

  if type(ctx.store) == "table" and ctx.store.on_server_event ~= nil then
    scope:subscribe(ctx.store.on_server_event, function(event)
      local actions = Model.extract_server_event(event)
      if actions ~= nil then
        for _, act in ipairs(actions) do apply_action(act, true) end
      end
    end)
  end

  if type(ctx.store) == "table" and ctx.store.loot_feed ~= nil then
    local last_feed = nil
    scope:effect("LootFeedStoreProjection", function(es)
      local feed = es:d(ctx.store.loot_feed)
      if feed == nil or feed == last_feed then return end
      last_feed = feed
      if type(feed) == "table" then
        if feed[1] ~= nil then
          for _, item in ipairs(feed) do apply_action(item, true) end
        else
          apply_action(feed, true)
        end
      end
    end)
  end

  if options.diff_item_bar ~= false and type(ctx.store) == "table" and ctx.store.item_bar ~= nil then
    ---@type table|nil
    local prev_item_bar = nil
    scope:effect("LootFeedItemBarDiff", function(es)
      local cur = es:d(ctx.store.item_bar)
      if type(cur) ~= "table" then prev_item_bar = nil; return end
      if prev_item_bar == nil then prev_item_bar = cur; return end
      local now = read_now()
      local deltas = Model.diff_inventory(prev_item_bar, cur)
      prev_item_bar = cur
      local any = false
      for _, d in ipairs(deltas) do
        -- 1. 抵消同窗口内已由离散服务端事件入账或已撤销归还的数量（累加扣减，防覆盖重复计数）
        local remaining = Model.consume_credit(recent_event_gains, d.item_id, d.count, now)
        -- 2. 若 ItemBarState 先于 UndoDiscard 回执到达，抵消正处于撤销中的同物品丢弃行数量
        if remaining > 0 then
          for _, row in ipairs(state.entries) do
            if row.kind == "discard" and row.undo_pending == true and row.undo_gain_suppressed ~= true
                and row.item_id == d.item_id then
              local absorbed = math.min(row.count or 1, remaining)
              remaining = remaining - absorbed
              row.undo_gain_suppressed = true
              if remaining <= 0 then break end
            end
          end
        end
        if remaining > 0 then
          Model.push_gain(state, { item_id = d.item_id, count = remaining }, now)
          Model.record_credit(recent_snapshot_gains, d.item_id, remaining, now)
          any = true
        end
      end
      if any then render() end
    end)
  end

  if type(ctx.store) == "table" and ctx.store.loot ~= nil then
    scope:effect("LootFeedGroundWatch", function(es)
      local ground = es:d(ctx.store.loot)
      if type(ground) ~= "table" then return end
      local present = build_ground_present_set(ground)
      local changed = false
      for _, row in ipairs(state.entries) do
        if row.kind == "discard" and row.loot_id ~= nil and not row.undone and not row.picked_up then
          if present[row.loot_id] or present[tostring(row.loot_id)] then
            row.seen_on_ground = true
          elseif row.seen_on_ground then
            row.picked_up = true
            row.undo_pending = false
            row.undo_sent_at = nil
            changed = true
          end
        end
      end
      if changed then render() end
    end)
  end

  if type(clock) == "table" then
    local function on_tick()
      if #state.entries > 0 then render() end
    end
    if clock.on_frame ~= nil then scope:subscribe(clock.on_frame, on_tick) end
    if clock.on_second ~= nil then scope:subscribe(clock.on_second, on_tick) end
  end

  local controller = {
    state = state,
    push_gain = function(_, entry) apply_action(entry, false) end,
    push_discard = function(_, entry)
      local payload = {}
      for k, v in pairs(entry or {}) do payload[k] = v end
      payload.kind = "discard"
      apply_action(payload, false)
    end,
    mark_picked_up = function(_, target_id)
      if Model.mark_picked_up(state, target_id) then render() end
    end,
    clear = function(_) state.entries = {}; render() end,
  }

  if type(ctx.ui_coord) == "table" then ctx.ui_coord.loot_feed = controller end
  scope:on_cleanup(function()
    for i = #state.entries, 1, -1 do state.entries[i] = nil end
    for k in pairs(recent_event_gains) do recent_event_gains[k] = nil end
    for k in pairs(recent_snapshot_gains) do recent_snapshot_gains[k] = nil end
    for k in pairs(recent_undo_results) do recent_undo_results[k] = nil end
    last_landed_cast_id = nil
    if type(ctx.ui_coord) == "table" and ctx.ui_coord.loot_feed == controller then
      ctx.ui_coord.loot_feed = nil
    end
  end)

  return controller
end

---@param options table|nil
---@return table spec
function LootFeedView.spec(options)
  return ViewUtil.hud_spec("LootFeed", LootFeedView.mount, options)
end

return LootFeedView
