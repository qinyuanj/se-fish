-- 远观设施与 NPC 3D 头顶路牌（归属 L2 client.views）：
-- 在玩家位于所属钓鱼区远观范围（超出近身交互气泡半径、75 米以内）时展示轻量常驻 3D 标识，
-- 走近交互半径内自动让位给互斥金色交互按钮，钓鱼区流式流出时自动卸载。

local ClientHostAdapter = require("client.host.host_adapter")
local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local ViewUtil = require("client.views.view_util")
local FacilityAnchor = require("client.views.facility_anchor")

local FacilitySignpostView = {}

local SIGN_W, SIGN_H = 208, 40
local MAX_VIEW_RADIUS_SQ = 75 * 75
local CLEARANCE_MARGIN = 0.4

local function zone_id_of_anchor(name)
  local idx = type(name) == "string" and tonumber(name:match("^Z(%d+)_")) or nil
  if not idx then return nil end
  for i, zone in ipairs(GameCfg.Zones or {}) do
    if i == idx then return zone.Id end
  end
  return nil
end

local function push_item(items, seen, snap, anchor_name, title, base_radius, height)
  if type(anchor_name) ~= "string" or anchor_name == "" or seen[anchor_name] then return end
  local pos = ZoneMarkers.anchor_position_of(snap, anchor_name)
  if not pos then return end
  seen[anchor_name] = true
  items[#items + 1] = {
    key = "signpost:" .. anchor_name,
    name = anchor_name,
    zone_id = zone_id_of_anchor(anchor_name),
    position = pos,
    title = title,
    base_radius = base_radius,
    height = height,
  }
end

local function collect_catalog(snap)
  local items, seen = {}, {}
  for _, stand in ipairs(GameCfg.Shop and GameCfg.Shop.Stands or {}) do
    push_item(items, seen, snap, stand.AnchorName, "钓场老板 · 商店", GameCfg.Shop.Radius or 5, 3.6)
  end
  for _, npc in ipairs(GameCfg.Interact and GameCfg.Interact.Fishermen or {}) do
    for _, name in ipairs(npc.AnchorNames or {}) do
      push_item(items, seen, snap, name, "钓鱼佬 · 卖鱼兑换",
        (GameCfg.Interact.Fisherman and GameCfg.Interact.Fisherman.Radius) or 5, 3.4)
    end
  end
  for index, zone in ipairs(GameCfg.Zones or {}) do
    local scene = snap and snap.Zones and snap.Zones[zone.Id] or nil
    local lot_name = (scene and scene.lottery_name) or ("Z" .. tostring(index) .. "_Lottery")
    push_item(items, seen, snap, lot_name, "抽奖机", (GameCfg.Lottery and GameCfg.Lottery.Radius) or 5, 3.4)
  end
  for _, point in ipairs(GameCfg.Grill and GameCfg.Grill.Points or {}) do
    push_item(items, seen, snap, point.AnchorName, "烧烤点", (GameCfg.Grill and GameCfg.Grill.Radius) or 5, 3.4)
  end
  local boat_r = (GameCfg.Ferry and GameCfg.Ferry.Radius) or 5
  for _, route in ipairs(GameCfg.Ferry and GameCfg.Ferry.Routes or {}) do
    if route.Outbound then
      push_item(items, seen, snap, route.Outbound.AnchorName, "去程摆渡",
        route.Outbound.Radius or boat_r, 3.4)
    end
    if route.Return then
      push_item(items, seen, snap, route.Return.AnchorName, "返程摆渡",
        route.Return.Radius or boat_r, 3.4)
    end
  end
  return items
end

function FacilitySignpostView.bubble_spec(options)
  options = type(options) == "table" and options or {}
  local catalog = collect_catalog(options.zone_snapshot)
  return {
    items = function(es, store, ctx)
      local position, character = es:d(store.position), es:d(store.local_character)
      if position == nil then return {} end
      local services = type(ctx) == "table" and ctx.services or nil
      local has_zone_gate = type(services) == "table" and type(services.zone_loaded) == "function"
      if has_zone_gate then
        if store.zone_id then es:d(store.zone_id) end
        local clock = FacilityAnchor.optional_clock(ctx)
        if type(clock) == "table" and clock.second then es:d(clock.second) end
      end
      local visible = {}
      for _, entry in ipairs(catalog) do
        local loaded = not has_zone_gate or entry.zone_id == nil
          or ViewUtil.is_zone_loaded(services, entry.zone_id, "FacilitySignpostView")
        if loaded then
          local dist_sq = ViewUtil.distance_sq_xz(position, entry.position)
          if dist_sq ~= nil and dist_sq <= MAX_VIEW_RADIUS_SQ then
            local min_r = ClientHostAdapter.interaction_radius(character, entry.base_radius) + CLEARANCE_MARGIN
            if dist_sq > min_r * min_r then visible[#visible + 1] = entry end
          end
        end
      end
      return visible
    end,
    key_of = function(entry) return entry.key end,
    mount = function(scope, ctx, item_signal)
      local entry = item_signal:now()
      local node = ViewUtil.create_anchor_scene_node(scope, ctx, entry, entry.height, "signpost",
        "SceneNodeSignpost_" .. tostring(entry.name))
      local rect = Layout.rect(SIGN_W / 2, SIGN_H / 2, SIGN_W, SIGN_H)
      Primitives.strip(scope, ctx, {
        name = "BgSignpost_" .. tostring(entry.name),
        parent = node,
        rect = rect,
        z_order = Tokens.Z.HUD_BG,
      })
      Primitives.label(scope, ctx, {
        name = "LblSignpost_" .. tostring(entry.name),
        parent = node,
        rect = Layout.rect(SIGN_W / 2, SIGN_H / 2, SIGN_W - 16, SIGN_H - 8),
        text = entry.title,
        font_size = Tokens.FONT_SIZE.CAPTION,
        bold = true,
        color = Tokens.COLOR.WHITE,
        outline = true,
        outline_color = Tokens.COLOR.OUTLINE_DARK,
        z_order = Tokens.Z.HUD_CONTENT,
      })
    end,
  }
end

return FacilitySignpostView
