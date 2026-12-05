local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ViewUtil = require("client.views.view_util")

local BlindboxView = {}

local PANEL_W, PANEL_H, PAD = 928, 640, Tokens.SPACE.PANEL_PAD

---@class BlindboxSessionState
---@field seq number
---@field last_operation_id any
---@field last_delivery_pending any

---@param scope table|nil
---@param ctx table|nil
---@return BlindboxSessionState
local function get_session(scope, ctx)
  local ui_coord = type(ctx) == "table" and ctx.ui_coord or nil
  ---@type BlindboxSessionState
  local session
  if type(ui_coord) == "table" then
    if type(ui_coord.blindbox) ~= "table" then
      ui_coord.blindbox = { seq = 0, last_operation_id = nil, last_delivery_pending = nil }
    end
    session = ui_coord.blindbox
  else
    session = { seq = 0, last_operation_id = nil, last_delivery_pending = nil }
  end
  local on_reconnect = type(ctx) == "table" and type(ctx.store) == "table" and ctx.store.on_reconnect or nil
  if type(scope) == "table" and type(scope.subscribe) == "function"
    and type(on_reconnect) == "table" and type(on_reconnect.subscribe) == "function" then
    scope:subscribe(on_reconnect, function()
      session.seq, session.last_operation_id, session.last_delivery_pending = 0, nil, nil
    end)
  end
  return session
end

local function prize_names()
  local names = {}
  for _, key in ipairs(GameCfg.Blindbox.Pity.prizeItemKeys or {}) do
    for _, entry in ipairs(GameCfg.Blindbox.Entries or {}) do
      if entry.itemKey == key then names[#names + 1] = entry.itemName break end
    end
  end
  return table.concat(names, "或")
end

local function result_text(result)
  local lines = {}
  for index, draw in ipairs(result.draws or {}) do
    local tags = {}
    if draw.guaranteed then tags[#tags + 1] = "保底" elseif draw.jackpot then tags[#tags + 1] = "大奖" end
    if draw.landed then tags[#tags + 1] = result.deliveryPending and "待交付" or "落在地上" end
    local suffix = #tags > 0 and ("（" .. table.concat(tags, "，") .. "）") or ""
    lines[#lines + 1] = string.format("%d. %s%s", index, draw.itemName or draw.itemKey or "?", suffix)
  end
  if #lines == 0 and result.ok == false then return tostring(result.reason or "购买未完成") end
  return table.concat(lines, "\n")
end

---@class BlindboxPanelHandle: table<string, any>
---@type BlindboxPanelHandle
local BlindboxBehavior = {}

--- 建内容区节点：保底提示卡片 + 蓝单抽/金十连按钮 + 结果卡片。
---@param self BlindboxPanelHandle
function BlindboxBehavior.create_content_nodes(self)
  local scope, ctx, parent = self.scope, self.ctx, self.parent
  local area_w, area_h = self.area_w, self.area_h
  local pad, top_y, bottom_pad = self.pad, self.top_offset, self.bottom_pad
  local content_w = area_w - pad * 2

  local pity_card = Modal.surface(scope, ctx, parent, "BlindboxPityCard",
    Layout.from_top_left(area_h, pad, top_y, content_w, 64), { z_order = 1 })
  self.pity = Primitives.label(scope, ctx, {
    name = "LabelBlindboxPity", parent = pity_card, rect = Layout.from_top_left(64, 20, 8, content_w - 40, 48),
    text = "", font_size = Tokens.FONT_SIZE.BODY, bold = true, color = Tokens.COLOR.TEXT_GOLD_DARK,
    align_x = 1, align_y = 1, z_order = 2,
  })

  local btn_y = top_y + 80
  local btn_w = Layout.snap4(math.min(296, math.floor((content_w - 48) / 2)), 200)
  local gap = 48
  local start_x = Layout.snap4((area_w - (btn_w * 2 + gap)) / 2)
  self.single = Controls.button(scope, ctx, {
    name = "BtnBlindboxSingle", parent = parent, rect = Layout.from_top_left(area_h, start_x, btn_y, btn_w, 64),
    text = string.format("单抽（%d金豆）", GameCfg.Platform.Goods.blindboxSingle.beans),
    variant = "blue", font_size = Tokens.FONT_SIZE.BUTTON, z_order = 2,
    on_click = function() self:draw(1) end,
  })
  self.ten = Controls.button(scope, ctx, {
    name = "BtnBlindboxTen", parent = parent, rect = Layout.from_top_left(area_h, start_x + btn_w + gap, btn_y, btn_w, 64),
    text = string.format("十连（%d金豆）", GameCfg.Platform.Goods.blindboxTen.beans),
    variant = "gold", font_size = Tokens.FONT_SIZE.BUTTON, z_order = 2,
    on_click = function() self:draw(10) end,
  })

  local result_top = btn_y + 80
  local result_h = Layout.snap4(math.max(120, area_h - result_top - bottom_pad), 120)
  local result_card = Modal.surface(scope, ctx, parent, "BlindboxResultCard",
    Layout.from_top_left(area_h, pad, result_top, content_w, result_h), { z_order = 1 })
  self.result_label = Primitives.label(scope, ctx, {
    name = "LabelBlindboxResult", parent = result_card,
    rect = Layout.from_top_left(result_h, 24, 20, content_w - 48, result_h - 40),
    text = "", font_size = Tokens.FONT_SIZE.BODY, color = Tokens.COLOR.TEXT_DARK,
    align_x = 1, align_y = 0, z_order = 2,
  })
end

--- 面板提示统一走 ViewUtil.notify（services.notify 缺失或文本为空时忽略）。
BlindboxBehavior.notify = ViewUtil.notify

local function slot_free(slots, capacity)
  slots = slots or {}
  local free = 0
  for index = 1, capacity do
    local entry = slots[index]
    if not entry or (entry.count or 0) <= 0 then free = free + 1 end
  end
  return free
end

--- 背包与道具栏合计空位数；快照结构不全时返回 nil。
---@param self BlindboxPanelHandle
---@return number|nil
function BlindboxBehavior.free_slots(self)
  local snapshot = self.snapshot
  if type(snapshot) ~= "table" then return nil end
  if type(snapshot.slotCount) ~= "number" and type(snapshot.backpackCount) ~= "number" then return nil end
  return slot_free(snapshot.slots, tonumber(snapshot.slotCount) or 0)
    + slot_free(snapshot.backpack, tonumber(snapshot.backpackCount) or 0)
end

---@param self BlindboxPanelHandle
function BlindboxBehavior.refresh_buttons(self)
  local enabled = not self.awaiting
  Controls.set_button_enabled(self.single, enabled, "blue")
  Controls.set_button_enabled(self.ten, enabled, "gold")
  self.pity.Text = string.format("已连续 %d 次未出大奖；再抽 %d 次内必出%s",
    self.pity_count, math.max(1, GameCfg.Blindbox.Pity.afterMisses + 1 - self.pity_count), prize_names())
end

--- 下单：背包空位不足时先要求二次确认，再发 Draw 上行。
---@param self BlindboxPanelHandle
---@param count number
function BlindboxBehavior.draw(self, count)
  if self.awaiting then return end
  local free = self:free_slots()
  if free and free < count and self.confirm_full ~= count then
    self.confirm_full = count
    self:notify(GameCfg.Blindbox.FullNoticeText)
    self.result_label.Text = GameCfg.Blindbox.FullNoticeText .. "\n再点一次确认抽取"
    return
  end
  self.confirm_full = nil
  self.session.seq = self.session.seq + 1
  local next_seq = self.session.seq
  self.request_seq, self.request_id = next_seq, nil
  self.awaiting, self.awaiting_elapsed = true, 0
  self:refresh_buttons()
  if type(self.services.send_blindbox) == "function" then
    self.services.send_blindbox({ action = "Draw", count = count, seq = next_seq })
  end
end

---@param self BlindboxPanelHandle
---@param es table EffectScope
function BlindboxBehavior.on_inventory_projection(self, es)
  self.snapshot = es:d(self.ctx.store.item_bar)
  self.confirm_full = nil
end

--- 盲盒回包投影：状态对账、序号去重、失败文案与结果行。
---@param self BlindboxPanelHandle
---@param es table EffectScope
function BlindboxBehavior.on_result_projection(self, es)
  local result = es:d(self.ctx.store.blindbox_result)
  if type(result) ~= "table" then return end
  if result.action == "State" then
    if result.recovery then
      self.request_seq, self.request_id = result.recovery.seq, result.recovery.requestId
      self.session.seq = math.max(self.session.seq, tonumber(self.request_seq) or 0)
      self.awaiting, self.awaiting_elapsed = true, 0
      self:notify("购买结果待对账，请勿重复购买；真实订单由平台核对")
    end
    self.pity_count = tonumber(result.pity) or 0
    return self:refresh_buttons()
  end
  if self.awaiting and result.seq and result.seq ~= self.request_seq then return end
  if result.requestId then
    self.request_id = result.requestId
    if result.deliveryPending and result.originalSeq then self.request_seq = result.originalSeq end
  end

  if not result.ok then
    if result.deliveryPending or result.reason == "unknown" then
      self.awaiting, self.awaiting_elapsed = true, 0
      self.result_label.Text = "购买或交付结果待对账，请勿重复购买"
      self:notify("购买或交付结果待对账，请勿重复购买；真实订单由平台核对")
    else
      self.awaiting, self.awaiting_elapsed = false, 0
      local text = result.reason == "unavailable" and GameCfg.Blindbox.UnavailableText
        or GameCfg.Platform.ReasonText[result.reason] or GameCfg.Platform.UnavailableText
      self.result_label.Text = text
      self:notify(text)
    end
    return self:refresh_buttons()
  end

  if result.deliveryPending then self:notify("奖品已记录，落地交付待恢复；请稍后查看，勿重复购买") end
  local operation_id = result.operation and result.operation.id
  if operation_id and operation_id == self.session.last_operation_id
    and result.deliveryPending == self.session.last_delivery_pending then
    self.awaiting, self.awaiting_elapsed = false, 0
    return self:refresh_buttons()
  end
  self.session.last_operation_id = operation_id
  self.session.last_delivery_pending = result.deliveryPending
  self.awaiting, self.awaiting_elapsed = false, 0
  self.pity_count = tonumber(result.pityAfter) or self.pity_count
  self.result_label.Text = result_text(result)
  if (result.grounded or 0) > 0 then
    self:notify(string.format("背包已满：%d 件物品落在面前地上，其他玩家可拾取", result.grounded))
  end
  self:refresh_buttons()
end

--- 逐帧推进：等待超时后按原请求号查询，避免重复购买。
---@param self BlindboxPanelHandle
---@param frame any
function BlindboxBehavior.on_frame(self, frame)
  local dt = type(frame) == "table" and frame.dt or frame
  if not self.awaiting or type(dt) ~= "number" or dt < 0 then return end
  self.awaiting_elapsed = self.awaiting_elapsed + dt
  if self.awaiting_elapsed >= GameCfg.Blindbox.ResultTimeoutSec then
    self.awaiting_elapsed = 0
    if type(self.services.send_blindbox) == "function" then
      self.services.send_blindbox({ action = "Query", count = 1, seq = self.request_seq, requestId = self.request_id })
    end
    self:notify("盲盒回包超时，正在查询原请求，请勿重复购买")
  end
end

--- 挂载盲盒内容区（供统一菜单商城页与独立弹窗复用）。
---@param scope table
---@param ctx table
---@param parent any
---@param opts table|nil { width?, height?, pad?, top_offset?, bottom_pad? }
---@return BlindboxPanelHandle
function BlindboxView.mount_content(scope, ctx, parent, opts)
  opts = opts or {}
  ---@type BlindboxPanelHandle
  local self = ViewUtil.merge_methods({
    scope = scope, ctx = ctx, services = ctx.services or {},
    parent = parent,
    area_w = opts.width or PANEL_W,
    area_h = opts.height or PANEL_H,
    pad = opts.pad ~= nil and opts.pad or PAD,
    top_offset = opts.top_offset ~= nil and opts.top_offset or 8,
    bottom_pad = opts.bottom_pad ~= nil and opts.bottom_pad or 16,
    session = get_session(scope, ctx),
    awaiting = false, awaiting_elapsed = 0, pity_count = 0,
  }, BlindboxBehavior)
  self:create_content_nodes()
  scope:effect("BlindboxInventoryProjection", function(es) self:on_inventory_projection(es) end)
  scope:effect("BlindboxResultProjection", function(es) self:on_result_projection(es) end)
  scope:subscribe(ctx.clock.on_frame, function(frame) self:on_frame(frame) end)
  self:refresh_buttons()
  return self
end

local function mount(scope, ctx)
  local panel = Modal.panel(scope, ctx, "ScreenBlindbox", GameCfg.Blindbox.HintText, {
    width = PANEL_W, height = PANEL_H, close_name = "BtnBlindboxClose", modal_id = "blindbox",
  })
  BlindboxView.mount_content(scope, ctx, panel, {
    width = PANEL_W, height = PANEL_H, pad = PAD, top_offset = 84, bottom_pad = PAD,
  })
end

function BlindboxView.entry_spec()
  return {
    name = "BlindboxEntry",
    mount = function(scope, ctx)
      local services = ctx.services or {}
      local rect = type(services.hud_entry_rect) == "function" and services.hud_entry_rect("BlindboxEntry") or nil
      local btn = Controls.button(scope, ctx, {
        name = "BtnBlindboxEntry", parent = ctx.root_node, rect = rect or Layout.rect(100, 160, 112, 48),
        text = GameCfg.Blindbox.HintText, variant = "hud", font_size = Tokens.FONT_SIZE.BODY, z_order = Tokens.Z.HUD_CONTENT,
        on_click = function()
          if type(services.open_modal) == "function" then services.open_modal("blindbox") end
          if type(services.request_blindbox_state) == "function" then services.request_blindbox_state() end
        end,
      })
      if rect then Layout.apply(btn, rect) end
    end,
  }
end

function BlindboxView.modal_spec()
  return mount
end

return BlindboxView
