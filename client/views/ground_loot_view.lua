local BodyScale = require("common.body_scale")
local GameCfg = require("common.game_cfg")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local GroundLootView = {}

local TOGGLE_W = 152
local TOGGLE_H = 56
local BUBBLE_W = 160
local BUBBLE_H = 56

--- 掉落表的合法行：表且带 id（优先 id，回落到引擎侧 Id）；顺序不保证，调用方排序。
local function collect_rows(source)
  local list = {}
  for _, row in pairs(source) do
    if type(row) == "table" and (row.id ~= nil or row.Id ~= nil) then
      list[#list + 1] = row
    end
  end
  return list
end

local function rows_of(loot)
  if type(loot) ~= "table" then return {} end
  local source = type(loot.list) == "table" and loot.list or loot
  local list = collect_rows(source)
  table.sort(list, function(a, b)
    return tostring(a.id or a.Id) < tostring(b.id or b.Id)
  end)
  return list
end

local function near(position, row, radius)
  local dist_sq = ViewUtil.distance_sq_xyz(position, row)
  return dist_sq ~= nil and dist_sq <= radius * radius
end

--- 掉落行的稳定标识：优先 id，回落到引擎侧 Id。
local function row_id(row)
  return row.id or row.Id
end

--- 半径内的掉落行；气泡列表与瞄准可用性共用同一把尺子。
local function rows_near(position, loot, radius)
  local list = {}
  for _, row in ipairs(rows_of(loot)) do
    if near(position, row, radius) then
      list[#list + 1] = row
    end
  end
  return list
end

--- 拾取半径基线：调用方给定优先，其次全局配置。
local function base_pickup_radius(options)
  return options.radius or GameCfg.Loot.PickupRadius
end

--- 按角色体型折算后的实际交互半径。
local function effective_radius(options, character, base_radius)
  return options.radius or BodyScale.interaction_radius(character, base_radius)
end

--- 响应式读取 store 切片的当前值。
local function slice_now(store, key)
  local slice = store[key]
  return slice and slice:now() or nil
end

--- 交互半径内最近的一条掉落 id。
local function nearest_id(position, rows, limit_sq)
  local best_id, best_dist = nil, nil
  for _, row in ipairs(rows) do
    local dist_sq = ViewUtil.distance_sq_xyz(position, row)
    if dist_sq ~= nil and dist_sq <= limit_sq then
      if best_dist == nil or dist_sq < best_dist then
        best_dist = dist_sq
        best_id = row_id(row)
      end
    end
  end
  return best_id
end

--- 覆盖层里 aim_pickup 是否开启；非表一律视为关闭。
local function aim_overlay_active(flags)
  return type(flags) == "table" and flags.aim_pickup == true
end

--- 通过客户端服务切换瞄准覆盖层；服务缺失或未注入时静默跳过。
local function set_aim_flag(ctx, active)
  local fn = ctx.services and ctx.services.set_overlay
  if type(fn) == "function" then
    fn("aim_pickup", active == true)
  end
end

--- 瞄准可用性：主 HUD 可见、坐标就绪且在交互半径内有掉落。
local function has_nearby_loot(ms, store, options, base_radius)
  if ms:d(store.hud_visible) == false then return false end
  local position = ms:d(store.position)
  if position == nil then return false end
  local character = ms:d(store.local_character)
  return #rows_near(position, ms:d(store.loot), effective_radius(options, character, base_radius)) > 0
end

--- 服务器 LootResult：满包时提示，其余频道与结果一律忽略。
local function on_loot_result(ctx, event)
  if type(event) ~= "table" or event.channel ~= "LootResult" then return end
  local result = event.payload
  if type(result) == "table" and result.reason == "full" then
    ViewUtil.notify(ctx, "背包已满")
  end
end

--- 蒙版点击：外部回调优先，其次发送最近掉落，最后收起瞄准层。
local function aim_pick(ctx, options)
  if type(options.on_pick) == "function" then
    options.on_pick(ctx)
  elseif type(options.send) == "function" then
    local id = GroundLootView.pick_nearest(ctx.store, options.radius)
    if id ~= nil then
      options.send({ action = "Pickup", value = id })
    end
  end
  set_aim_flag(ctx, false)
end

function GroundLootView.pick_nearest(store, radius)
  if type(store) ~= "table" then return nil end
  local position = slice_now(store, "position")
  if position == nil then return nil end
  local character = slice_now(store, "local_character")
  local effective = BodyScale.interaction_radius(character, radius or GameCfg.Loot.PickupRadius)
  return nearest_id(position, rows_of(slice_now(store, "loot")), effective * effective)
end

function GroundLootView.bubble_spec(options)
  options = type(options) == "table" and options or {}
  local base_radius = base_pickup_radius(options)
  return {
    items = function(es, store)
      local loot = es:d(store.loot)
      local position = es:d(store.position)
      local character = es:d(store.local_character)
      local radius = effective_radius(options, character, base_radius)
      return rows_near(position, loot, radius)
    end,
    key_of = function(item)
      return "loot:" .. tostring(row_id(item))
    end,
    mount = function(scope, ctx, item_signal)
      local row = item_signal:now() or {}
      local id = row_id(row)
      local res = Primitives.resolution(ctx, options) or { x = 1920, y = 1080 }
      Controls.button(scope, ctx, {
        name = "BtnPickup_" .. tostring(id),
        rect = Layout.bottom_center(res.x, 180, BUBBLE_W, BUBBLE_H),
        text = "拾取",
        variant = "gold",
        font_size = Tokens.FONT_SIZE.BODY,
        z_order = Tokens.Z.HUD_CONTENT,
        on_click = function()
          if type(options.send) == "function" then
            options.send({ action = "Pickup", value = id })
          end
        end,
      })
    end,
  }
end

-- 瞄准拾取上下文按钮：摆在右侧 item_action 左侧安全空位，避开 StatusTopLeft / MenuEntry / ActionRight / CenterClear。
function GroundLootView.aim_toggle_spec(options)
  options = type(options) == "table" and options or {}
  local base_radius = base_pickup_radius(options)
  return {
    name = "GroundLootAimToggle",
    mount = function(scope, ctx)
      local has_nearby = scope:memo("GroundLootNearby", function(ms)
        return has_nearby_loot(ms, ctx.store, options, base_radius)
      end)

      scope:phase("GroundLootAimTogglePhase", has_nearby, function(ps)
        local res = Primitives.resolution(ctx, options) or { x = 1920, y = 1080 }
        local layout = MainHudLayout.compute({ width = res.x, height = res.y })
        local action_rect = layout.rects.item_action or Layout.rect(res.x - 416, 544, 176, 64)
        local btn_x = Layout.snap4(action_rect.x - action_rect.w / 2 - Tokens.SPACE.MD - TOGGLE_W / 2)
        local btn_y = Layout.snap4(action_rect.y)
        Controls.button(ps, ctx, {
          name = "BtnAimPickup",
          rect = Layout.rect(btn_x, btn_y, TOGGLE_W, TOGGLE_H),
          text = "瞄准拾取",
          variant = "hud",
          font_size = Tokens.FONT_SIZE.BODY,
          z_order = Tokens.Z.HUD_CONTENT,
          on_click = function()
            set_aim_flag(ctx, not aim_overlay_active(ctx.store.overlays:now()))
          end,
        })
        ps:on_cleanup(function()
          set_aim_flag(ctx, false)
        end)
      end)

      scope:subscribe(ctx.store.on_server_event, function(event)
        on_loot_result(ctx, event)
      end)
    end,
  }
end

-- 瞄准拾取全屏捕获层：纯 EUILayout（严禁空图 EUIButton 或暗黑 EUIImage）+ 顶部深海蓝胶囊提示条。
function GroundLootView.aim_spec(options)
  options = type(options) == "table" and options or {}
  return {
    when = function(ms, store)
      return aim_overlay_active(ms:d(store.overlays))
    end,
    mount = function(scope, ctx)
      local res = Primitives.resolution(ctx, options) or { x = 1920, y = 1080 }

      Primitives.dismiss_mask(scope, ctx, {
        name = "AimPickupMask",
        width = res.x,
        height = res.y,
        z_order = Tokens.Z.OVERLAY_MASK,
        swallow = true,
        on_click = function() aim_pick(ctx, options) end,
      })

      local layout = MainHudLayout.compute({ width = res.x, height = res.y })
      local hint_rect = layout.rects.hint_primary or Layout.top_center(res.x, res.y, 20, 520, 56)
      local hint_bg = Primitives.capsule(scope, ctx, {
        name = "LootAimHintBg",
        rect = hint_rect,
        z_order = Tokens.Z.OVERLAY_PANEL,
      })
      Primitives.label(scope, ctx, {
        name = "LootAimHint",
        parent = hint_bg,
        rect = Layout.rect(hint_rect.w / 2, hint_rect.h / 2, hint_rect.w - 32, hint_rect.h - 8),
        text = "点击屏幕拾取附近物品",
        font_size = Tokens.FONT_SIZE.BODY,
        bold = true,
        color = Tokens.COLOR.WHITE,
        outline = true,
        outline_color = Tokens.COLOR.OUTLINE_DARK,
        z_order = 1,
      })
    end,
  }
end

return GroundLootView
