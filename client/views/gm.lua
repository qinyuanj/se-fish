local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ViewUtil = require("client.views.view_util")
local GmDrawerView = require("client.views.gm_drawer_view")

local GMView = {}

local PANEL_W, PANEL_H, PAD = 1040, 680, Tokens.SPACE.PANEL_PAD

local GM_ACTIONS = {
  { "BtnGMCoin", "+100 金币", { action = "Coin", amount = 100 } },
  { "BtnGMCoinLarge", "+6300 金币", { action = "Coin", amount = 6300 } },
  { "BtnGMItem", "罗非鱼 ×1", { action = "Item", itemId = GameCfg.Items.Id.Tilapia, count = 1 } },
  { "BtnGMItemFive", "罗非鱼 ×5", { action = "Item", itemId = GameCfg.Items.Id.Tilapia, count = 5 } },
  { "BtnGMAddAttack", "挥砍伤害 +25", { action = "AddAttack" } },
  { "BtnGMGetAttack", "查询挥砍伤害", { action = "GetAttack" } },
  { "BtnGMNextFish", "下一条鲈鱼", { action = "NextFish", fishId = "bass" } },
  { "BtnGMSetHealth", "恢复 100 生命", { action = "SetHealth", value = 100 } },
  { "BtnGMSetHunger", "恢复 100 饥饿", { action = "SetHunger", value = 100 } },
  { "BtnGMGetState", "读取状态", { action = "GetState" } },
  { "BtnGMSaveState", "显式保存", { action = "SaveState" } },
  { "BtnGMReadState", "显式读档", { action = "ReadState" } },
  { "BtnGMSelectSaveSlot", "切换存档槽", { action = "SelectSaveSlot", slot = 1 } },
}
local GM_INPUT_FIELDS = { "coin", "upgrade_level", "container", "index", "itemId", "count", "mult", "slot" }
local NUMERIC_FIELDS = { coin = true, upgrade_level = true, index = true, count = true, mult = true }

local function gm_fish_ids()
  local fish_ids, others = { "eel", "alligatorGar" }, {}
  for fish_id in pairs(GameCfg.Fish) do
    if fish_id ~= "eel" and fish_id ~= "alligatorGar" then others[#others + 1] = fish_id end
  end
  table.sort(others)
  for _, fish_id in ipairs(others) do fish_ids[#fish_ids + 1] = fish_id end
  return fish_ids
end

---@class GMPanelHandle: table<string, any>
---@type GMPanelHandle
local GMBehavior = {}

---@param self GMPanelHandle
---@param payload table
function GMBehavior.send(self, payload)
  if type(self.services.send_gm) ~= "function" then return end
  local out = {}
  for key, value in pairs(payload) do out[key] = value end
  self.services.send_gm(out)
end

---@param self GMPanelHandle
function GMBehavior.refresh_fish(self)
  local first = (self.fish_page - 1) * 6
  for index, button in ipairs(self.fish_buttons) do
    local fish_id = self.fish_ids[first + index]
    button.Visible = fish_id ~= nil
    Controls.set_button_enabled(button, fish_id ~= nil, "card")
    Controls.set_button_text(button, fish_id and GameCfg.Fish[fish_id].Name or "")
  end
  if self.fish_page_label then
    self.fish_page_label.Text = string.format("鱼类 %d/%d", self.fish_page, math.max(1, math.ceil(#self.fish_ids / 6)))
  end
end

---@param self GMPanelHandle
---@param index number
function GMBehavior.next_fish(self, index)
  local fish_id = self.fish_ids[(self.fish_page - 1) * 6 + index]
  if fish_id then self:send({ action = "NextFish", fishId = fish_id }) end
end

---@param self GMPanelHandle
function GMBehavior.prev_fish_page(self)
  self.fish_page = math.max(1, self.fish_page - 1)
  self:refresh_fish()
end

---@param self GMPanelHandle
function GMBehavior.next_fish_page(self)
  self.fish_page = math.min(math.max(1, math.ceil(#self.fish_ids / 6)), self.fish_page + 1)
  self:refresh_fish()
end

---@param self GMPanelHandle
---@param action string
---@return table
function GMBehavior.state_payload(self, action)
  ---@type table<string, any>
  local payload = { action = action }
  for field, input in pairs(self.inputs) do
    local text = input.Text
    if type(text) == "string" and text ~= "" then
      if NUMERIC_FIELDS[field] then
        payload[field] = tonumber(text)
      else
        payload[field] = text
      end
    end
  end
  return payload
end

---@param self GMPanelHandle
function GMBehavior.create_nodes(self)
  local scope, ctx = self.scope, self.ctx
  local panel = Modal.panel(scope, ctx, "ScreenGM", "GM 调试面板", {
    width = PANEL_W, height = PANEL_H, close_name = "BtnGMClose", modal_id = "gm",
  })
  self.panel = panel

  self.result = Primitives.label(scope, ctx, {
    name = "LabelGMResult", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 84, PANEL_W - PAD * 2, 36),
    text = "等待操作", font_size = Tokens.FONT_SIZE.CAPTION, bold = true,
    color = Tokens.COLOR.TEXT_GOLD_DARK, align_x = 0, align_y = 1, z_order = 2,
  })

  Controls.button(scope, ctx, {
    name = "BtnGMFishPrev", parent = panel, rect = Layout.from_top_left(PANEL_H, PAD, 132, 136, 40),
    text = "上一页鱼", variant = "blue", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function() self:prev_fish_page() end,
  })
  self.fish_page_label = Primitives.label(scope, ctx, {
    name = "LabelGMFishPage", parent = panel, rect = Layout.from_top_left(PANEL_H, 180, 132, 160, 40),
    text = "", font_size = Tokens.FONT_SIZE.CAPTION, bold = true, color = Tokens.COLOR.TEXT_DARK,
    align_x = 1, align_y = 1, z_order = 2,
  })
  Controls.button(scope, ctx, {
    name = "BtnGMFishNext", parent = panel, rect = Layout.from_top_left(PANEL_H, 352, 132, 136, 40),
    text = "下一页鱼", variant = "blue", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
    on_click = function() self:next_fish_page() end,
  })

  self.fish_ids = gm_fish_ids()
  for index = 1, 6 do
    self.fish_buttons[index] = Controls.button(scope, ctx, {
      name = "BtnGMNextFish_" .. tostring(index), parent = panel,
      rect = Layout.grid_cell(PANEL_H, PAD, 184, 6, index, 156, 44, 8, 8),
      text = "", variant = "card", font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2,
      on_click = function() self:next_fish(index) end,
    })
  end
  self:refresh_fish()

  for index, field in ipairs(GM_INPUT_FIELDS) do
    local rect = Layout.grid_cell(PANEL_H, PAD, 244, 4, index, 232, 40, 16, 12)
    local input = ctx.create_node(scope, "EUIInputField", {
      Parent = panel, Name = "GMInput_" .. field, Position = Tokens.vec2(rect.x, rect.y),
      Size = Tokens.vec2(rect.w, rect.h), Text = "", Visible = true, TouchEnabled = true, LocalZOrder = 2,
    })
    input.TouchEnabled = true
    pcall(function() input.PlaceholderText = field end)
    self.inputs[field] = input
  end

  local function add_action(idx, name, text, variant, on_click)
    Controls.button(scope, ctx, {
      name = name, parent = panel, rect = Layout.grid_cell(PANEL_H, PAD, 356, 5, idx, 184, 56, 12, 16),
      text = text, variant = variant, font_size = Tokens.FONT_SIZE.CAPTION, z_order = 2, on_click = on_click,
    })
  end
  for index, action in ipairs(GM_ACTIONS) do
    add_action(index, action[1], action[2], "surface", function() self:send(action[3]) end)
  end
  add_action(#GM_ACTIONS + 1, "BtnGMApplyState", "应用状态补丁", "gold", function()
    self:send(self:state_payload("ApplyState"))
  end)
  add_action(#GM_ACTIONS + 2, "BtnGMSelectNamedSlot", "应用下次进图槽", "blue", function()
    self:send(self:state_payload("SelectSaveSlot"))
  end)
end

---@param self GMPanelHandle
---@param es table EffectScope
function GMBehavior.on_result_projection(self, es)
  local value = es:d(self.ctx.store.gm_result)
  if type(value) ~= "table" then return end
  local text = value.ok
    and ("服务端确认：" .. tostring(value.action or "操作") .. " 成功")
    or ("操作失败：" .. tostring(value.reason or "请求未通过"))
  if value.damage then text = text .. "，伤害=" .. tostring(value.damage) end
  self.result.Text = text
  local snapshot = value.snapshot
  if type(snapshot) ~= "table" then return end
  if snapshot.coin ~= nil then self.inputs.coin.Text = tostring(snapshot.coin) end
  if snapshot.upgrade_level ~= nil then self.inputs.upgrade_level.Text = tostring(snapshot.upgrade_level) end
  if value.status and value.status.slot ~= nil then self.inputs.slot.Text = tostring(value.status.slot) end
end

local function mount(scope, ctx)
  ---@type GMPanelHandle
  return ViewUtil.mount_panel(scope, ctx, GMBehavior, {
    fish_ids = {}, fish_page = 1, fish_buttons = {}, inputs = {},
  }, { name = "GMResultProjection", method = "on_result_projection" })
end

function GMView.modal_spec()
  return mount
end

--- 返回可折叠左侧开发试玩 GM 抽屉 HUD spec（仅调试开关开启时挂载）。
---@param opts table|nil { get_resolution?, debug_enabled? }
---@return table spec
function GMView.hud_spec(opts)
  return GmDrawerView.spec(opts)
end

return GMView
