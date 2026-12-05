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

---@param self LotteryInteractionHandle
---@param stored_pos any
---@param stored_character any
function LotteryBehavior.update(self, stored_pos, stored_character)
  local current = self:resolve_character(stored_character)
  local pos = stored_pos or (current and current.Position or nil)
  local radius = ClientHostAdapter.interaction_radius(current, GameCfg.Lottery.Radius)
  local radius_sq = radius * radius
  local in_range_machine = nil
  for _, bubble in ipairs(self.bubbles) do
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
  if self.machine == in_range_machine then return end
  self.machine = in_range_machine
  if not in_range_machine and self.ctx.store.active_modal:now() == "lottery"
    and type(self.services.close_modal) == "function" then
    self.services.close_modal("lottery")
  end
end

---@param self LotteryInteractionHandle
---@param anchor any
function LotteryBehavior.create_bubble(self, anchor)
  local services = self.services
  local offset = Vector3 and Vector3.New and Vector3.New(0, GameCfg.Lottery.BubbleHeight, 0) or nil
  local node = self:create_scene(GameCfg.Lottery.BubblePreset, anchor, offset)
  if not node then return end
  local bubble = { node = node, name = anchor.Name, center = anchor.Position, near = false }
  self.bubbles[#self.bubbles + 1] = bubble
  self.scope:on_cleanup(function()
    local ok, err = pcall(function() if not node.Destroyed then node:Destroy() end end)
    if not ok then print("[LotteryInteraction] 气泡根节点销毁失败", tostring(err)) end
  end)

  Controls.button(self.scope, self.ctx, {
    name = "BtnLotteryEnter", parent = node, rect = Layout.rect(BUBBLE_W / 2, BUBBLE_H / 2, BUBBLE_W, BUBBLE_H),
    icon_only = true, variant = "gold", z_order = 1,
    on_click = function()
      self.machine = bubble
      if type(services.open_modal) == "function" then services.open_modal("lottery") end
    end,
  })
  Primitives.label(self.scope, self.ctx, {
    name = "LabelLotteryEnterTheme", parent = node,
    rect = Layout.rect(BUBBLE_W / 2, BUBBLE_H / 2, BUBBLE_W - 24, BUBBLE_H - 16),
    text = InteractPromptArbiter.facility_prompt("lottery"), font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_GOLD, z_order = 2,
  })
  node.Visible = false
end

---@param self LotteryInteractionHandle
function LotteryBehavior.mount_bubbles(self)
  local find = self.services.find_lottery_anchor
  local snap = self.services.zone_snapshot or (self.arbiter and self.arbiter:get_snapshot())
  for _, name in ipairs(GameCfg.Lottery.machine_anchors(snap)) do
    local anchor = type(find) == "function" and find(name) or nil
    if not anchor or not anchor.Position then
      print("[LotteryInteraction] 找不到抽奖机锚点", name)
    else
      self:create_bubble(anchor)
    end
  end
end

---@param self LotteryInteractionHandle
---@param es table EffectScope
function LotteryBehavior.on_position_sync(self, es)
  if self.arbiter then self.arbiter:watch(es) end
  self:update(es:d(self.ctx.store.position), es:d(self.ctx.store.local_character))
end

local function mount(scope, ctx)
  ---@type LotteryInteractionHandle
  local self = ViewUtil.merge_methods({
    scope = scope, ctx = ctx, services = ctx.services or {}, bubbles = {},
    arbiter = ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil,
  }, LotteryBehavior)
  self:mount_bubbles()
  scope:effect("LotteryInteractionSync", function(es) self:on_position_sync(es) end)
end

function LotteryInteraction.spec()
  return { name = "LotteryInteraction", when = function() return true end, mount = mount }
end

return LotteryInteraction
