local GameCfg = require("common.rules.game_cfg")
local ClientHostAdapter = require("client.host.host_adapter")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")

local LotteryInteraction = {}
local BUBBLE_W, BUBBLE_H = 224, 84

---@class LotteryInteractionHandle: table<string, any>
---@type LotteryInteractionHandle
local LotteryBehavior = {}

---@param self LotteryInteractionHandle
---@param stored_character any
---@return any
function LotteryBehavior.resolve_character(self, stored_character)
  if stored_character ~= nil then return stored_character end
  return type(self.services.local_character) == "function" and self.services.local_character() or nil
end

---@param self LotteryInteractionHandle
---@param preset any
---@param anchor any
---@param offset any
---@return any
function LotteryBehavior.create_scene(self, preset, anchor, offset)
  if type(self.services.create_lottery_scene_node) ~= "function" then return nil end
  local ok, node = pcall(self.services.create_lottery_scene_node, preset, anchor, offset)
  if not ok or not node then print("[LotteryInteraction] 文字泡预设创建失败", tostring(node)); return nil end
  return node
end

local function resolve_machine_specs(snap)
  local list = {}
  local scenes = type(snap) == "table" and (snap.Zones or snap) or nil
  if type(scenes) ~= "table" then return list end
  for _, zone in ipairs(GameCfg.Zones) do
    ---@cast zone table<string, any>
    local scene = scenes[zone.Id]
    local name = type(scene) == "table" and scene.lottery_name or nil
    if type(name) == "string" and name ~= "" then
      list[#list + 1] = { zone_id = zone.Id, name = name }
    end
  end
  return list
end

---@param self LotteryInteractionHandle
---@param zone_id string
---@return boolean
function LotteryBehavior.is_zone_loaded(self, zone_id)
  local check = self.services.zone_loaded
  if type(check) ~= "function" then return true end
  local ok, loaded = pcall(check, zone_id)
  if not ok then
    print("[LotteryInteraction] 查询钓鱼区在场状态失败", tostring(zone_id), tostring(loaded))
    return false
  end
  return loaded == true
end

---@param self LotteryInteractionHandle
---@param stored_pos any
---@param stored_character any
function LotteryBehavior.update(self, stored_pos, stored_character)
  local current = self:resolve_character(stored_character)
  local pos = stored_pos or (current and current.Position or nil)
  local radius = ClientHostAdapter.interaction_radius(current, GameCfg.Lottery.Radius)
  local radius_sq = radius * radius
  local in_range_machine = nil
  for _, spec in ipairs(self.machine_specs) do
    local bubble = self.bubbles[spec.zone_id]
    if bubble ~= nil then
      local dist_sq = pos ~= nil and ViewUtil.distance_sq_xz(pos, bubble.center) or nil
      local in_range = dist_sq ~= nil and dist_sq <= radius_sq
      if in_range then in_range_machine = bubble end
      local near = in_range and (not self.arbiter or self.arbiter:is_exclusive(pos, current, bubble.name))
      if bubble.near ~= near then
        bubble.near = near
        local ok, err = pcall(function() bubble.node.Visible = near end)
        if not ok then print("[LotteryInteraction] 气泡显隐失败", tostring(err)) end
      end
    end
  end
  if self.machine == in_range_machine then return end
  self.machine = in_range_machine
  if not in_range_machine and self.ctx.store.active_modal:now() == "lottery"
    and type(self.services.close_modal) == "function" then
    self.services.close_modal("lottery")
  end
end

---@param self LotteryInteractionHandle
---@param zone_id string
---@param anchor any
function LotteryBehavior.mount_zone_bubble(self, zone_id, anchor)
  local services = self.services
  local offset = Vector3 and Vector3.New and Vector3.New(0, GameCfg.Lottery.BubbleHeight, 0) or nil
  local token = {}
  self.mounted_zones[zone_id] = token
  self.bubble_dock:effect(zone_id, "LotteryBubble:" .. zone_id, function(bs)
    local node = self:create_scene(GameCfg.Lottery.BubblePreset, anchor, offset)
    if not node then
      if self.mounted_zones[zone_id] == token then self.mounted_zones[zone_id] = nil end
      return
    end
    local bubble = { zone_id = zone_id, node = node, name = anchor.Name, center = anchor.Position, near = false }
    self.bubbles[zone_id] = bubble
    bs:on_cleanup(function()
      if self.mounted_zones[zone_id] == token then self.mounted_zones[zone_id] = nil end
      if self.bubbles[zone_id] == bubble then self.bubbles[zone_id] = nil end
      local ok, err = pcall(function() if not node.Destroyed then node:Destroy() end end)
      if not ok then print("[LotteryInteraction] 气泡根节点销毁失败", tostring(err)) end
    end)

    Controls.button(bs, self.ctx, {
      name = "BtnLotteryEnter", parent = node, rect = Layout.rect(BUBBLE_W / 2, BUBBLE_H / 2, BUBBLE_W, BUBBLE_H),
      icon_only = true, variant = "gold", z_order = 1,
      on_click = function()
        self.machine = bubble
        if type(services.open_modal) == "function" then services.open_modal("lottery") end
      end,
    })
    Primitives.label(bs, self.ctx, {
      name = "LabelLotteryEnterTheme", parent = node,
      rect = Layout.rect(BUBBLE_W / 2, BUBBLE_H / 2, BUBBLE_W - 24, BUBBLE_H - 16),
      text = InteractPromptArbiter.facility_prompt("lottery"), font_size = Tokens.FONT_SIZE.BODY, bold = true,
      color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_GOLD, z_order = 2,
    })
    node.Visible = false
    self:update(self.ctx.store.position:now(), self.ctx.store.local_character:now())
  end)
end

---@param self LotteryInteractionHandle
function LotteryBehavior.sync_bubbles(self)
  if #self.machine_specs == 0 then
    local snap = self.services.zone_snapshot or (self.arbiter and self.arbiter:get_snapshot())
    self.machine_specs = resolve_machine_specs(snap)
  end
  local find = self.services.find_lottery_anchor
  for _, spec in ipairs(self.machine_specs) do
    local zone_id = spec.zone_id
    if self:is_zone_loaded(zone_id) then
      if not self.mounted_zones[zone_id] then
        local anchor = type(find) == "function" and find(spec.name) or nil
        if not anchor or not anchor.Position then
          if not self.missing_logged[spec.name] then
            self.missing_logged[spec.name] = true
            print("[LotteryInteraction] 找不到抽奖机锚点", spec.name)
          end
        else
          self:mount_zone_bubble(zone_id, anchor)
        end
      end
    elseif self.mounted_zones[zone_id] or self.bubbles[zone_id] ~= nil then
      self.mounted_zones[zone_id] = nil
      self.bubble_dock:drop(zone_id)
    end
  end
end

---@param self LotteryInteractionHandle
---@param es table EffectScope
function LotteryBehavior.on_position_sync(self, es)
  if self.arbiter then self.arbiter:watch(es) end
  es:d(self.ctx.store.zone_id)
  local pos = es:d(self.ctx.store.position)
  local character = es:d(self.ctx.store.local_character)
  self:sync_bubbles()
  self:update(pos, character)
end

local function mount(scope, ctx)
  ---@type LotteryInteractionHandle
  local self = ViewUtil.merge_methods({
    scope = scope, ctx = ctx, services = ctx.services or {}, bubbles = {},
    machine_specs = {}, missing_logged = {}, mounted_zones = {},
    bubble_dock = scope:dock("LotteryBubbles"),
    arbiter = ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil,
  }, LotteryBehavior)
  scope:on_cleanup(function()
    local had_machine = self.machine ~= nil
    self.machine = nil
    self.bubbles = {}
    self.mounted_zones = {}
    if had_machine and self.ctx.store.active_modal:now() == "lottery"
      and type(self.services.close_modal) == "function" then
      pcall(self.services.close_modal, "lottery")
    end
  end)
  scope:effect("LotteryInteractionSync", function(es) self:on_position_sync(es) end)
  if ctx.clock and ctx.clock.on_second then
    scope:subscribe(ctx.clock.on_second, function()
      self:sync_bubbles()
      self:update(self.ctx.store.position:now(), self.ctx.store.local_character:now())
    end)
  end
end

function LotteryInteraction.spec()
  return { name = "LotteryInteraction", when = function() return true end, mount = mount }
end

return LotteryInteraction
