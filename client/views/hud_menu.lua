-- 主 HUD 右上角统一「背包」入口视图（归属 L2 client.views）：
-- 合并原菜单抽屉入口与背包入口为单个带红点徽章的右上角按钮，点击直接打开统一菜单（默认停在背包页）。

local GameCfg = require("common.rules.game_cfg")
local InventoryStack = require("common.rules.inventory_stack")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local HudMenuView = {}

local RED_DOT_SIZE = 16

local function call_service(ctx, name, ...)
  local services = type(ctx) == "table" and ctx.services or nil
  local fn = type(services) == "table" and services[name] or nil
  if type(fn) == "function" then fn(...) end
end

local function has_any_red_dot(dots)
  if type(dots) ~= "table" then return false end
  return dots.backpack == true or dots.compendium == true
end

local function fish_counts_of(snapshot)
  local counts = {}
  if type(snapshot) ~= "table" then return counts end
  for _, list_key in ipairs({ "slots", "backpack" }) do
    local list = snapshot[list_key]
    if type(list) == "table" then
      for _, entry in pairs(list) do
        if type(entry) == "table" and InventoryStack.is_fish_item(entry.itemId) then
          local n = Number.is_finite_number(entry.count) and math.max(1, math.floor(entry.count)) or 1
          counts[entry.itemId] = (counts[entry.itemId] or 0) + n
        end
      end
    end
  end
  return counts
end

local function has_new_fish(prev_counts, next_counts)
  for id, count in pairs(next_counts) do
    if count > (prev_counts[id] or 0) then return true end
  end
  return false
end

--- 图鉴红点同步：初始化时主动拉取基线，上岸/获鱼/落账后自动拉取更新（受最小间隔节流）。
local function bind_compendium_sync(s, ctx)
  local services = type(ctx) == "table" and ctx.services or nil
  if type(services) ~= "table" or type(services.request_compendium) ~= "function" then return end
  local cooldown = (GameCfg.Compendium and GameCfg.Compendium.RequestCooldownSec) or 0.2
  local last_pull = -math.huge
  local pending_after_land = false
  local prev_fish = fish_counts_of(ctx.store.item_bar and ctx.store.item_bar:now() or nil)

  local function read_now()
    if type(ctx.clock) == "table" and type(ctx.clock.now) == "function" then
      local t = ctx.clock.now()
      if Number.is_finite_number(t) then return t end
    end
    return nil
  end

  local function pull(force)
    local now = read_now()
    if not force and now ~= nil and (now - last_pull) < cooldown then return end
    if now ~= nil then last_pull = now end
    services.request_compendium()
  end

  if ctx.store.compendium == nil or ctx.store.compendium:now() == nil then
    pull(true)
  end

  if ctx.store.on_server_event ~= nil then
    s:subscribe(ctx.store.on_server_event, function(event)
      if type(event) ~= "table" then return end
      local payload = event.payload
      if event.channel == Protocol.S2C.ReelState and type(payload) == "table" and payload.action == "landed" then
        pending_after_land = true
        pull(false)
      elseif event.channel == Protocol.S2C.CastState and type(payload) == "table" and payload.phase == "landed" then
        pending_after_land = true
        pull(false)
      elseif event.channel == Protocol.S2C.QuestState and pending_after_land then
        pending_after_land = false
        pull(false)
      elseif event.channel == Protocol.S2C.ItemBarState and type(payload) == "table" then
        local next_fish = fish_counts_of(payload)
        if has_new_fish(prev_fish, next_fish) then
          prev_fish = next_fish
          pending_after_land = false
          pull(false)
        else
          prev_fish = next_fish
        end
      end
    end)
  end
end

--- 挂载右上角统一「背包」入口按钮与红点徽章。
---@param s table EffectBuilder
---@param ctx table RootView 上下文
---@param options table|nil { get_resolution? }
function HudMenuView.mount(s, ctx, options)
  options = options or {}
  local resolution = ViewUtil.get_resolution(ctx, options)
  if resolution == nil then return end
  local layout = MainHudLayout.compute({
    width = resolution.x, height = resolution.y, itemBarSlots = GameCfg.Items.ItemBarSlots,
  })
  ---@type { x: number, y: number, w: number, h: number }|nil
  local entry_rect = layout.rects.MenuEntry
  if entry_rect == nil then return end

  local entry_btn, entry_label = Controls.button(s, ctx, {
    name = "BtnMenuEntry", parent = ctx.root_node, rect = entry_rect,
    text = "背包", variant = "hud", font_size = Tokens.FONT_SIZE.BODY, bold = true,
    z_order = Tokens.Z.HUD_CONTENT,
    on_click = function()
      if ctx.store.hud_visible:now() ~= false and ctx.store.active_modal:now() == nil then
        call_service(ctx, "open_modal", "menu", { tab = "backpack" })
      end
    end,
  })
  entry_btn.Opacity = Tokens.OPACITY.HUD_SURFACE

  local red_dot = Primitives.image(s, ctx, {
    name = "MenuEntryRedDot",
    parent = entry_btn,
    rect = Layout.from_top_right(entry_rect.w, entry_rect.h, 4, 4, RED_DOT_SIZE, RED_DOT_SIZE),
    image = Tokens.ASSET.CIRCLE,
    color = Tokens.COLOR.DANGER,
    opacity = Tokens.OPACITY.SOLID,
    z_order = 3,
    visible = false,
    touch = false,
    swallow = false,
  })

  s:effect("HudMenuEntryProjection", function(es)
    local hud_visible = es:d(ctx.store.hud_visible) ~= false
    local active_modal = es:d(ctx.store.active_modal)
    local dots = ctx.store.red_dots ~= nil and es:d(ctx.store.red_dots) or nil
    entry_btn.Visible = hud_visible
    entry_btn.TouchEnabled = hud_visible and active_modal == nil
    if entry_label ~= nil then entry_label.Visible = hud_visible end
    red_dot.Visible = hud_visible and has_any_red_dot(dots)
  end)

  bind_compendium_sync(s, ctx)
end

--- 返回 RootView HUD spec。
---@param options table|nil { get_resolution? }
---@return table spec
function HudMenuView.spec(options)
  return ViewUtil.hud_spec("HudMenu", HudMenuView.mount, options)
end

return HudMenuView
