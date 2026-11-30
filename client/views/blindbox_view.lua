local GameCfg = require("common.game_cfg")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ViewUtil = require("client.views.view_util")

local BlindboxView = {}

local PANEL_W = 928
local PANEL_H = 640
local PAD = Tokens.SPACE.PANEL_PAD

---@class BlindboxSessionState
---@field seq number
---@field last_operation_id any
---@field last_delivery_pending any

-- 以 store 为弱键保存单次会话的盲盒状态，面板关闭重开不丢序号，重连时归零。
---@type table<table, BlindboxSessionState|nil>
local session_by_store = setmetatable({}, { __mode = "k" })

---@param session BlindboxSessionState
local function reset_session(session)
  session.seq = 0
  session.last_operation_id = nil
  session.last_delivery_pending = nil
end

---@param store table|nil
---@return BlindboxSessionState
local function get_session(store)
  if type(store) ~= "table" then
    return { seq = 0, last_operation_id = nil, last_delivery_pending = nil }
  end
  local existing = session_by_store[store]
  if existing then return existing end
  ---@type BlindboxSessionState
  local created = { seq = 0, last_operation_id = nil, last_delivery_pending = nil }
  session_by_store[store] = created
  local on_reconnect = store.on_reconnect
  if type(on_reconnect) == "table" and type(on_reconnect.subscribe) == "function" then
    on_reconnect:subscribe(function()
      reset_session(created)
    end)
  end
  return created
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

-- 单次抽奖的标签：保底/大奖二选一，落地状态按待交付与否换词。
local function draw_tags(draw, result)
  local tags = {}
  if draw.guaranteed then tags[#tags + 1] = "保底" elseif draw.jackpot then tags[#tags + 1] = "大奖" end
  if draw.landed then tags[#tags + 1] = result.deliveryPending and "待交付" or "落在地上" end
  return tags
end

-- 一条结果行：序号 + 名称 +（标签…）。
local function draw_line(index, draw, result)
  local tags = draw_tags(draw, result)
  local suffix = #tags > 0 and ("（" .. table.concat(tags, "，") .. "）") or ""
  return string.format("%d. %s%s", index, draw.itemName or draw.itemKey or "?", suffix)
end

local function result_text(result)
  local lines = {}
  for index, draw in ipairs(result.draws or {}) do
    lines[#lines + 1] = draw_line(index, draw, result)
  end
  if #lines == 0 and result.ok == false then return tostring(result.reason or "购买未完成") end
  return table.concat(lines, "\n")
end

-- 盲盒面板句柄：面板节点、请求序号与等待/确认标记都留在句柄上。
---@class BlindboxPanelHandle: table<string, any>
---@type BlindboxPanelHandle
local BlindboxBehavior = {}

--- 建面板节点：浅奶白底板 + 保底提示卡片 + 蓝单抽/金十连按钮 + 结果卡片。
---@param self BlindboxPanelHandle
function BlindboxBehavior.create_nodes(self)
  local scope, ctx = self.scope, self.ctx
  local panel = Modal.panel(scope, ctx, "ScreenBlindbox", GameCfg.Blindbox.HintText, {
    width = PANEL_W,
    height = PANEL_H,
    close_name = "BtnBlindboxClose",
    modal_id = "blindbox",
  })
  self.panel = panel

  local content_w = PANEL_W - PAD * 2
  local pity_card = Modal.surface(scope, ctx, panel, "BlindboxPityCard",
    Layout.from_top_left(PANEL_H, PAD, 84, content_w, 64), { z_order = 1 })
  self.pity = Primitives.label(scope, ctx, {
    name = "LabelBlindboxPity",
    parent = pity_card,
    rect = Layout.from_top_left(64, 20, 8, content_w - 40, 48),
    text = "",
    font_size = Tokens.FONT_SIZE.BODY,
    bold = true,
    color = Tokens.COLOR.TEXT_GOLD_DARK,
    align_x = 1,
    align_y = 1,
    z_order = 2,
  })

  self.single = Controls.button(scope, ctx, {
    name = "BtnBlindboxSingle",
    parent = panel,
    rect = Layout.from_top_left(PANEL_H, 144, 168, 296, 64),
    text = string.format("单抽（%d金豆）", GameCfg.Platform.Goods.blindboxSingle.beans),
    variant = "blue",
    font_size = Tokens.FONT_SIZE.BUTTON,
    z_order = 2,
    on_click = function() self:draw(1) end,
  })
  self.ten = Controls.button(scope, ctx, {
    name = "BtnBlindboxTen",
    parent = panel,
    rect = Layout.from_top_left(PANEL_H, 488, 168, 296, 64),
    text = string.format("十连（%d金豆）", GameCfg.Platform.Goods.blindboxTen.beans),
    variant = "gold",
    font_size = Tokens.FONT_SIZE.BUTTON,
    z_order = 2,
    on_click = function() self:draw(10) end,
  })

  local result_card = Modal.surface(scope, ctx, panel, "BlindboxResultCard",
    Layout.from_top_left(PANEL_H, PAD, 252, content_w, 356), { z_order = 1 })
  self.result_label = Primitives.label(scope, ctx, {
    name = "LabelBlindboxResult",
    parent = result_card,
    rect = Layout.from_top_left(356, 24, 20, content_w - 48, 316),
    text = "",
    font_size = Tokens.FONT_SIZE.BODY,
    color = Tokens.COLOR.TEXT_DARK,
    align_x = 1,
    align_y = 0,
    z_order = 2,
  })
end

--- 面板提示统一走 ViewUtil.notify（services.notify 缺失或文本为空时忽略）。
BlindboxBehavior.notify = ViewUtil.notify

-- 单侧空位数：容量内没有条目、或条目数为 0 都算空。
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
  local services = self.services
  if type(services.send_blindbox) == "function" then
    services.send_blindbox({ action = "Draw", count = count, seq = next_seq })
  end
end

---@param self BlindboxPanelHandle
---@param es table EffectScope
function BlindboxBehavior.on_inventory_projection(self, es)
  self.snapshot = es:d(self.ctx.store.item_bar)
  self.confirm_full = nil
end

-- State 握手：带 recovery 时接管原请求身份并挂起等待，随后只刷新保底与按钮。
local function apply_state_result(self, result)
  if result.recovery then
    self.request_seq, self.request_id = result.recovery.seq, result.recovery.requestId
    self.session.seq = math.max(self.session.seq, tonumber(self.request_seq) or 0)
    self.awaiting, self.awaiting_elapsed = true, 0
    self:notify("购买结果待对账，请勿重复购买；真实订单由平台核对")
  end
  self.pity_count = tonumber(result.pity) or 0
  self:refresh_buttons()
end

-- 待对账分支：挂起等待并回同一条提示，避免玩家重复购买。
local function apply_pending_result(self)
  self.awaiting, self.awaiting_elapsed = true, 0
  self.result_label.Text = "购买或交付结果待对账，请勿重复购买"
  self:notify("购买或交付结果待对账，请勿重复购买；真实订单由平台核对")
end

-- 失败回包文案：unavailable 走盲盒专用文案，其余按平台原因表回退。
local function failure_text(reason)
  if reason == "unavailable" then return GameCfg.Blindbox.UnavailableText end
  return GameCfg.Platform.ReasonText[reason] or GameCfg.Platform.UnavailableText
end

-- 失败回包投影：待对账/unknown 照旧挂起，其余解锁并回可读文案。
local function apply_failure_result(self, result)
  if result.deliveryPending or result.reason == "unknown" then
    apply_pending_result(self)
  else
    self.awaiting, self.awaiting_elapsed = false, 0
    local text = failure_text(result.reason)
    self.result_label.Text = text
    self:notify(text)
  end
  self:refresh_buttons()
end

-- 回包里的请求身份同步：带 requestId 才认，待交付时按 originalSeq 接管序号。
local function sync_request_identity(self, result)
  if not result.requestId then return end
  self.request_id = result.requestId
  if result.deliveryPending and result.originalSeq then self.request_seq = result.originalSeq end
end

-- 同一次交付的重放：operation id 与待交付标记都相同才丢弃。
local function is_replayed_delivery(self, result)
  local operation_id = result.operation and result.operation.id
  if not operation_id then return false end
  return operation_id == self.session.last_operation_id
    and result.deliveryPending == self.session.last_delivery_pending
end

-- 成功回包投影：重放只解锁不回文案，首发则记 operation、更保底、写结果与落地提示。
local function apply_success_result(self, result)
  if result.deliveryPending then self:notify("奖品已记录，落地交付待恢复；请稍后查看，勿重复购买") end
  if is_replayed_delivery(self, result) then
    self.awaiting, self.awaiting_elapsed = false, 0
    self:refresh_buttons()
    return
  end
  self.session.last_operation_id = result.operation and result.operation.id
  self.session.last_delivery_pending = result.deliveryPending
  self.awaiting, self.awaiting_elapsed = false, 0
  self.pity_count = tonumber(result.pityAfter) or self.pity_count
  self.result_label.Text = result_text(result)
  if (result.grounded or 0) > 0 then
    self:notify(string.format("背包已满：%d 件物品落在面前地上，其他玩家可拾取", result.grounded))
  end
  self:refresh_buttons()
end

--- 盲盒回包投影：状态对账、序号去重、失败文案与结果行。
---@param self BlindboxPanelHandle
---@param es table EffectScope
function BlindboxBehavior.on_result_projection(self, es)
  local result = es:d(self.ctx.store.blindbox_result)
  if type(result) ~= "table" then return end
  if result.action == "State" then
    apply_state_result(self, result)
    return
  end
  if self.awaiting and result.seq and result.seq ~= self.request_seq then return end
  sync_request_identity(self, result)
  if not result.ok then
    apply_failure_result(self, result)
    return
  end
  apply_success_result(self, result)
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
    local services = self.services
    if type(services.send_blindbox) == "function" then
      services.send_blindbox({ action = "Query", count = 1, seq = self.request_seq, requestId = self.request_id })
    end
    self:notify("盲盒回包超时，正在查询原请求，请勿重复购买")
  end
end

--- 挂载盲盒面板：造句柄、建节点、接投影与帧订阅。
---@param scope table
---@param ctx table
local function mount(scope, ctx)
  ---@type BlindboxPanelHandle
  local self = {
    scope = scope,
    ctx = ctx,
    services = ctx.services or {},
    session = get_session(ctx.store),
    request_seq = nil,
    request_id = nil,
    awaiting = false,
    awaiting_elapsed = 0,
    confirm_full = nil,
    snapshot = nil,
    pity_count = 0,
    panel = nil,
    pity = nil,
    result_label = nil,
    single = nil,
    ten = nil,
  }
  for name, method in pairs(BlindboxBehavior) do self[name] = method end
  self:create_nodes()

  scope:effect("BlindboxInventoryProjection", function(es) self:on_inventory_projection(es) end)
  scope:effect("BlindboxResultProjection", function(es) self:on_result_projection(es) end)
  scope:subscribe(ctx.clock.on_frame, function(frame) self:on_frame(frame) end)
  self:refresh_buttons()
end

function BlindboxView.entry_spec()
  return {
    name = "BlindboxEntry",
    mount = function(scope, ctx)
      local services = ctx.services or {}
      local rect = type(services.hud_entry_rect) == "function" and services.hud_entry_rect("BlindboxEntry") or nil
      local btn = Controls.button(scope, ctx, {
        name = "BtnBlindboxEntry",
        parent = ctx.root_node,
        rect = rect or Layout.rect(100, 160, 112, 48),
        text = GameCfg.Blindbox.HintText,
        variant = "hud",
        font_size = Tokens.FONT_SIZE.BODY,
        z_order = Tokens.Z.HUD_CONTENT,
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
