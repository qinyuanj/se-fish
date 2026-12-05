local ClientHostAdapter = require("client.host.host_adapter")
local GameCfg = require("common.rules.game_cfg")
local Protocol = require("common.rules.protocol")
local MainHudLayout = require("client.rules.main_hud_layout")
local PressGesture = require("client.rules.press_gesture")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")

local GroundLootView = {}

local TOGGLE_W, TOGGLE_H, BUBBLE_W, BUBBLE_H = 152, 56, 192, 56
local BUBBLE_HEIGHT = 1.2
local ARBITER_SOURCE = "ground_loot"
local CLUSTER_KEY = "loot:cluster"

local function row_id(row)
  return row.id or row.Id
end

local function rows_of(loot)
  if type(loot) ~= "table" then return {} end
  local source = type(loot.list) == "table" and loot.list or loot
  local list = {}
  for _, row in pairs(source) do
    if type(row) == "table" and row_id(row) ~= nil then list[#list + 1] = row end
  end
  table.sort(list, function(a, b) return tostring(row_id(a)) < tostring(row_id(b)) end)
  return list
end

local function rows_near(position, loot, radius)
  local list, limit_sq = {}, radius * radius
  for _, row in ipairs(rows_of(loot)) do
    local dist_sq = ViewUtil.distance_sq_xyz(position, row)
    if dist_sq ~= nil and dist_sq <= limit_sq then
      list[#list + 1] = { row = row, dist_sq = dist_sq, id = tostring(row_id(row)) }
    end
  end
  table.sort(list, function(a, b)
    if math.abs(a.dist_sq - b.dist_sq) > 1e-9 then return a.dist_sq < b.dist_sq end
    return a.id < b.id
  end)
  local ordered = {}
  for i = 1, #list do ordered[i] = list[i].row end
  return ordered
end

local function effective_radius(options, character, base_radius)
  return options.radius or ClientHostAdapter.interaction_radius(character, base_radius)
end

local function slice_now(store, key)
  local slice = store[key]
  return slice and slice:now() or nil
end

local function set_aim_flag(ctx, active)
  local fn = ctx.services and ctx.services.set_overlay
  if type(fn) == "function" then fn("aim_pickup", active == true) end
end

local function item_display_name(row)
  if type(row) ~= "table" then return nil end
  local item_id = row.itemId or row.item_id
  local defs = GameCfg.Items and GameCfg.Items.Definitions or nil
  local def = item_id ~= nil and defs and defs[item_id] or nil
  if type(def) == "table" and type(def.Name) == "string" and def.Name ~= "" then
    return def.Name
  end
  return nil
end

local function cluster_label(cluster)
  local count = type(cluster) == "table" and tonumber(cluster.count) or 0
  if count > 1 then
    return "拾取 (" .. tostring(count) .. ")"
  end
  local name = type(cluster) == "table" and item_display_name(cluster.nearest) or nil
  if name ~= nil then
    return InteractPromptArbiter.format_prompt("拾取", name)
  end
  return "拾取"
end

local function sync_anchor_position(node, pos)
  if node == nil or pos == nil or Vector3 == nil or type(Vector3.New) ~= "function" then return end
  ViewUtil.write_field(
    node, "Position", Vector3.New(pos.x, pos.y + BUBBLE_HEIGHT, pos.z),
    "GroundLootView.sync_anchor_position"
  )
end

function GroundLootView.pick_nearest(store, radius)
  if type(store) ~= "table" then return nil end
  local position = slice_now(store, "position")
  if position == nil then return nil end
  local effective = ClientHostAdapter.interaction_radius(slice_now(store, "local_character"), radius or GameCfg.Loot.PickupRadius)
  local ordered = rows_near(position, slice_now(store, "loot"), effective)
  return ordered[1] ~= nil and row_id(ordered[1]) or nil
end

function GroundLootView.bubble_spec(options)
  options = type(options) == "table" and options or {}
  local base_radius = options.radius or GameCfg.Loot.PickupRadius
  return {
    items = function(es, store, ctx)
      local arbiter = ctx and ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil
      if arbiter then arbiter:watch(es) end
      local position = es:d(store.position)
      local character = es:d(store.local_character)
      local loot = es:d(store.loot)
      if position == nil then
        if arbiter then arbiter:clear_source(ARBITER_SOURCE) end
        return {}
      end
      local radius = effective_radius(options, character, base_radius)
      local rows = rows_near(position, loot, radius)
      if #rows == 0 then
        if arbiter then arbiter:clear_source(ARBITER_SOURCE) end
        return {}
      end
      local nearest = rows[1]
      if nearest == nil then
        if arbiter then arbiter:clear_source(ARBITER_SOURCE) end
        return {}
      end
      local nx, ny, nz = ViewUtil.read_vec3(nearest)
      if nx == nil then
        if arbiter then arbiter:clear_source(ARBITER_SOURCE) end
        return {}
      end
      local nearest_pos = { x = nx, y = ny, z = nz }
      if arbiter then
        arbiter:set_source(ARBITER_SOURCE, {
          {
            id = CLUSTER_KEY,
            position = nearest_pos,
            radius = radius,
            kind = "ground_loot",
            use_xyz = true,
          },
        })
        if not arbiter:is_winner(ARBITER_SOURCE, CLUSTER_KEY, position, character) then
          return {}
        end
      end
      return {
        {
          id = row_id(nearest),
          count = #rows,
          nearest = nearest,
          rows = rows,
          position = nearest_pos,
        },
      }
    end,
    key_of = function() return CLUSTER_KEY end,
    mount = function(scope, ctx, item_signal)
      local initial = item_signal:now() or {}
      local node = ViewUtil.create_anchor_scene_node(
        scope, ctx, initial, BUBBLE_HEIGHT, "ground_loot", "SceneNodeGroundLoot"
      )
      sync_anchor_position(node, initial.position)

      local gesture = PressGesture.new(options.gesture)
      local handled_by_touch = false
      local function now_sec()
        return ctx.clock and type(ctx.clock.now) == "function" and ctx.clock.now() or 0
      end
      local function pickup_nearest()
        if type(options.send) ~= "function" then return end
        local current = item_signal:now()
        local id = type(current) == "table" and current.id or nil
        if id ~= nil then options.send({ action = "Pickup", value = id }) end
      end
      local function pickup_all()
        if type(options.send) ~= "function" then return end
        local current = item_signal:now()
        local rows = type(current) == "table" and current.rows or nil
        local ids = {}
        for _, row in ipairs(rows or {}) do
          local id = row_id(row)
          if id ~= nil then ids[#ids + 1] = id end
        end
        if #ids > 0 then
          options.send({ action = "PickupAll", ids = ids })
        end
      end

      local btn = Controls.button(scope, ctx, {
        name = "BtnPickupCluster", parent = node,
        rect = Layout.rect(BUBBLE_W / 2, BUBBLE_H / 2, BUBBLE_W, BUBBLE_H),
        text = cluster_label(initial), variant = "gold",
        font_size = Tokens.FONT_SIZE.BODY, z_order = Tokens.Z.HUD_CONTENT,
        on_click = function()
          if handled_by_touch then
            handled_by_touch = false
            return
          end
          pickup_nearest()
        end,
      })

      if btn.OnTouchBegan ~= nil then
        ctx.connect(scope, btn.OnTouchBegan, function(touch_info)
          handled_by_touch = false
          gesture:begin(now_sec(), ViewUtil.read_touch_xy(touch_info, "BeganPosition"))
        end)
      end
      if btn.OnTouchMoved ~= nil then
        ctx.connect(scope, btn.OnTouchMoved, function(touch_info)
          gesture:move(ViewUtil.read_touch_xy(touch_info, "MovedPosition"))
        end)
      end
      if btn.OnTouchEnded ~= nil then
        ctx.connect(scope, btn.OnTouchEnded, function(touch_info)
          local already_long = gesture.long_fired == true
          local result = gesture:finish(now_sec(), ViewUtil.read_touch_xy(touch_info, "EndedPosition"))
          if result == "long" and not already_long then
            handled_by_touch = true
            pickup_all()
          elseif result == "tap" then
            handled_by_touch = true
            pickup_nearest()
          end
        end)
      end
      if ctx.clock ~= nil and ctx.clock.on_frame ~= nil then
        scope:subscribe(ctx.clock.on_frame, function()
          if gesture.active and gesture:update(now_sec()) then
            handled_by_touch = true
            pickup_all()
          end
        end)
      end

      scope:effect("GroundLootClusterSync", function(es)
        local current = es:d(item_signal) or {}
        Controls.set_button_text(btn, cluster_label(current))
        sync_anchor_position(node, current.position)
      end)

      scope:on_cleanup(function()
        gesture:cancel()
        if ctx.is_alive ~= nil and not ctx.is_alive:now() then
          local arbiter = ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil
          if arbiter then arbiter:clear_source(ARBITER_SOURCE) end
        end
      end)
    end,
  }
end

function GroundLootView.aim_toggle_spec(options)
  options = type(options) == "table" and options or {}
  local base_radius = options.radius or GameCfg.Loot.PickupRadius
  return {
    name = "GroundLootAimToggle",
    mount = function(scope, ctx)
      local has_nearby = scope:memo("GroundLootNearby", function(ms)
        if ms:d(ctx.store.hud_visible) == false then return false end
        local position = ms:d(ctx.store.position)
        if position == nil then return false end
        return #rows_near(position, ms:d(ctx.store.loot), effective_radius(options, ms:d(ctx.store.local_character), base_radius)) > 0
      end)

      scope:phase("GroundLootAimTogglePhase", has_nearby, function(ps)
        local res = Primitives.resolution(ctx, options) or { x = 1920, y = 1080 }
        local layout = MainHudLayout.compute({ width = res.x, height = res.y })
        local action_rect = layout.rects.item_action or Layout.rect(res.x - 416, 544, 176, 64)
        Controls.button(ps, ctx, {
          name = "BtnAimPickup",
          rect = Layout.rect(Layout.snap4(action_rect.x - action_rect.w / 2 - Tokens.SPACE.MD - TOGGLE_W / 2), Layout.snap4(action_rect.y), TOGGLE_W, TOGGLE_H),
          text = "瞄准拾取", variant = "hud", font_size = Tokens.FONT_SIZE.BODY, z_order = Tokens.Z.HUD_CONTENT,
          on_click = function()
            local flags = ctx.store.overlays:now()
            set_aim_flag(ctx, not (type(flags) == "table" and flags.aim_pickup == true))
          end,
        })
        ps:on_cleanup(function() set_aim_flag(ctx, false) end)
      end)

      scope:subscribe(ctx.store.on_server_event, function(event)
        if type(event) == "table" and event.channel == Protocol.S2C.LootResult
          and type(event.payload) == "table" and event.payload.reason == "full" then
          ViewUtil.notify(ctx, "背包已满")
        end
      end)
    end,
  }
end

function GroundLootView.aim_spec(options)
  options = type(options) == "table" and options or {}
  return {
    when = function(ms, store)
      local flags = ms:d(store.overlays)
      return type(flags) == "table" and flags.aim_pickup == true
    end,
    mount = function(scope, ctx)
      local res = Primitives.resolution(ctx, options) or { x = 1920, y = 1080 }
      Primitives.dismiss_mask(scope, ctx, {
        name = "AimPickupMask", width = res.x, height = res.y, z_order = Tokens.Z.OVERLAY_MASK, swallow = true,
        on_click = function()
          if type(options.on_pick) == "function" then
            options.on_pick(ctx)
          elseif type(options.send) == "function" then
            local id = GroundLootView.pick_nearest(ctx.store, options.radius)
            if id ~= nil then options.send({ action = "Pickup", value = id }) end
          end
          set_aim_flag(ctx, false)
        end,
      })

      local layout = MainHudLayout.compute({ width = res.x, height = res.y })
      local hint_rect = layout.rects.hint_primary or Layout.top_center(res.x, res.y, 20, 520, 56)
      local hint_bg = Primitives.capsule(scope, ctx, { name = "LootAimHintBg", rect = hint_rect, z_order = Tokens.Z.OVERLAY_PANEL })
      Primitives.label(scope, ctx, {
        name = "LootAimHint", parent = hint_bg,
        rect = Layout.rect(hint_rect.w / 2, hint_rect.h / 2, hint_rect.w - 32, hint_rect.h - 8),
        text = "点击屏幕拾取附近物品", font_size = Tokens.FONT_SIZE.BODY, bold = true,
        color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1,
      })
    end,
  }
end

return GroundLootView
