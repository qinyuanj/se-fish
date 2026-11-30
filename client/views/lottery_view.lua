local GameCfg = require("common.game_cfg")
local Eligibility = require("common.lottery_eligibility")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ViewUtil = require("client.views.view_util")

local LotteryView = {}

local PANEL_W = 928
local PANEL_H = 640
local PAD = Tokens.SPACE.PANEL_PAD

local FAIL_TEXT = {
  ["not-premium"] = "只能投入极品鱼获或信物",
  ["cooked"] = "烤过的物品不能抽奖",
  ["bad-item"] = "这件物品不能抽奖",
  malformed = "这件物品不能抽奖",
  slot = "请先在道具栏选中一件极品食物",
  range = "请靠近抽奖机",
}

local REEL_SPECS = {
  { key = "left", card = "LotteryReelCardLeft", label = "LabelReelLeft" },
  { key = "middle", card = "LotteryReelCardMiddle", label = "LabelReelMiddle" },
  { key = "right", card = "LotteryReelCardRight", label = "LabelReelRight" },
}

-- 轴到轴下标的映射：表驱动替代嵌套三元；未知轴退到第 3 位（与原实现一致）。
local AXIS_INDEX = { left = 1, right = 2, middle = 3 }

local function pattern_name(number)
  local pattern = GameCfg.Lottery.Patterns[number]
  return pattern and pattern.name or "?"
end

local function axis_index_of(axis)
  return AXIS_INDEX[axis] or 3
end

-- 抽奖面板句柄：面板节点、请求序号与等待/滚动中标记都留在句柄上。
---@class LotteryPanelHandle: table<string, any>
---@type LotteryPanelHandle
local LotteryBehavior = {}

--- 建面板节点：浅奶白底板 + 投注信息条 + 三滚轴浅白卡片 + 结果卡片 + 金主抽奖按钮。
---@param self LotteryPanelHandle
function LotteryBehavior.create_nodes(self)
  local scope, ctx = self.scope, self.ctx
  local panel = Modal.panel(scope, ctx, "ScreenLottery", "抽奖机", {
    width = PANEL_W,
    height = PANEL_H,
    close_name = "BtnLotteryClose",
    modal_id = "lottery",
  })
  self.panel = panel

  local content_w = PANEL_W - PAD * 2
  local bet_card = Modal.surface(scope, ctx, panel, "LotteryBetCard",
    Layout.from_top_left(PANEL_H, PAD, 84, content_w, 64), { z_order = 1 })
  self.bet = Primitives.label(scope, ctx, {
    name = "LabelLotteryBet",
    parent = bet_card,
    rect = Layout.from_top_left(64, 20, 8, content_w - 40, 48),
    text = "",
    font_size = Tokens.FONT_SIZE.BODY,
    bold = true,
    color = Tokens.COLOR.TEXT_DARK,
    align_x = 1,
    align_y = 1,
    z_order = 2,
  })

  self.reels = {}
  for index, spec in ipairs(REEL_SPECS) do
    local card_rect = Layout.grid_cell(PANEL_H, PAD, 168, 3, index, 264, 152, 36, 0)
    local card = Modal.surface(scope, ctx, panel, spec.card, card_rect, {
      color = Tokens.COLOR.MODAL_CARD,
      z_order = 1,
    })
    self.reels[spec.key] = Primitives.label(scope, ctx, {
      name = spec.label,
      parent = card,
      rect = Layout.center_in(264, 152, 232, 120),
      text = "?",
      font_size = 36,
      bold = true,
      color = Tokens.COLOR.TEXT_GOLD_DARK,
      align_x = 1,
      align_y = 1,
      z_order = 2,
    })
  end

  local result_card = Modal.surface(scope, ctx, panel, "LotteryResultCard",
    Layout.from_top_left(PANEL_H, PAD, 340, content_w, 120), { z_order = 1 })
  self.result_label = Primitives.label(scope, ctx, {
    name = "LabelLotteryResult",
    parent = result_card,
    rect = Layout.from_top_left(120, 24, 16, content_w - 48, 88),
    text = "",
    font_size = Tokens.FONT_SIZE.BUTTON,
    bold = true,
    color = Tokens.COLOR.TEXT_DARK,
    align_x = 1,
    align_y = 1,
    z_order = 2,
  })

  self.draw = Controls.button(scope, ctx, {
    name = "BtnLotteryDraw",
    parent = panel,
    rect = Layout.bottom_center(PANEL_W, 44, 320, 68),
    text = "抽奖",
    variant = "gold",
    font_size = Tokens.FONT_SIZE.SUBTITLE,
    z_order = 2,
    on_click = function()
      self:request_draw()
    end,
  })
end

--- 面板提示统一走 ViewUtil.notify（services.notify 缺失或文本为空时忽略）。
LotteryBehavior.notify = ViewUtil.notify

--- 下注快照里当前选中格的条目：快照或格位缺失时返回 nil。
---@param snapshot table|nil
---@return any, table|nil
local function bet_slot_entry(snapshot)
  if snapshot == nil then
    return nil, nil
  end
  local slot = snapshot.selectedSlot
  local entry = slot and snapshot.slots and snapshot.slots[slot] or nil
  return slot, entry
end

--- 按钮可用：有货、可抽奖、且当前既不在等回包也不在滚动。
---@param self LotteryPanelHandle
---@param entry table|nil
---@return boolean
local function bet_enabled(self, entry)
  return entry ~= nil and Eligibility.check(entry) == true and not self.awaiting and not self.spinning
end

--- 下注文案：空 / 可投注（名称与估价）/ 不可投注（失败原因）。
---@param entry table|nil
---@return string
local function bet_text(entry)
  if not entry then return "请先在道具栏选中一件极品食物" end
  local eligible, reason = Eligibility.check(entry)
  if not eligible then return FAIL_TEXT[reason] or "这件物品不能抽奖" end
  local definition = GameCfg.Items.Definitions[entry.itemId]
  local value = GameCfg.Items.sale_price(entry.itemId, entry.mult) or 0
  return string.format("投注：%s（价值 %d 金币）", definition and definition.Name or entry.itemId, value)
end

--- 结果文案：pair 与 triple 各自成句，其余一律「未中奖」。
local RESULT_TEXT = {
  pair = function(result)
    return string.format("%s ×2！金币 +%d", result.patternName or "", result.coins or 0)
  end,
  triple = function(result)
    return string.format("恭喜获得：%s（%s ×3）",
      result.prize and result.prize.name or "大奖", result.patternName or "")
  end,
}

---@param result table
---@return string
local function result_text(result)
  local render = RESULT_TEXT[result.outcome]
  return render and render(result) or "未中奖，再接再厉"
end

--- 三滚轴定格并写结果文案。
---@param self LotteryPanelHandle
---@param result table
function LotteryBehavior.show_result(self, result)
  self.spinning = nil
  local axes = result.axes
  for axis, index in pairs(AXIS_INDEX) do
    self.reels[axis].Text = pattern_name(axes and axes[index])
  end
  self.result_label.Text = result_text(result)
end

--- 按下注槽位刷新下注文案与按钮可用状态。
---@param self LotteryPanelHandle
function LotteryBehavior.refresh_bet(self)
  local slot, entry = bet_slot_entry(self.bet_snapshot)
  self.selected_slot = entry and slot or nil
  Controls.set_button_enabled(self.draw, bet_enabled(self, entry), "gold")
  self.bet.Text = bet_text(entry)
end

--- 抽奖按钮：发一次 Draw 上行并进入等待回包。
---@param self LotteryPanelHandle
function LotteryBehavior.request_draw(self)
  if self.awaiting or self.spinning or not self.selected_slot then return end
  self.seq = self.seq + 1
  self.request_seq = self.seq
  self.awaiting, self.awaiting_elapsed = true, 0
  self:refresh_bet()
  local services = self.services
  if type(services.send_lottery) == "function" then
    services.send_lottery({ action = "Draw", slot = self.selected_slot, seq = self.seq })
  end
end

---@param self LotteryPanelHandle
---@param es table EffectScope
function LotteryBehavior.on_bet_projection(self, es)
  self.bet_snapshot = es:d(self.ctx.store.item_bar)
  self:refresh_bet()
end

--- 失败回执：清等待、写原因、提示并刷新下注。
---@param self LotteryPanelHandle
---@param result table
local function fail_result(self, result)
  self.awaiting, self.awaiting_elapsed = false, 0
  self.result_label.Text = FAIL_TEXT[result.reason] or "抽奖失败，请稍后再试"
  self:notify(self.result_label.Text)
  self:refresh_bet()
  self.initialized = true
end

--- operation id 去重：重复回执返回 true，首次出现记住它。
---@param self LotteryPanelHandle
---@param operation_id any
---@return boolean
local function stale_operation(self, operation_id)
  if not operation_id then return false end
  if operation_id == self.last_operation_id then return true end
  self.last_operation_id = operation_id
  return false
end

--- 已发出请求还在等待时，seq 对不上的回执丢弃。
---@param self LotteryPanelHandle
---@param result table
---@return boolean
local function seq_mismatch(self, result)
  if not self.initialized then return false end
  if not self.awaiting then return false end
  if not result.seq then return false end
  if not self.request_seq then return false end
  return result.seq ~= self.request_seq
end

--- 抽奖回包投影：失败提示、去重（operation id / seq）与滚动启动。
---@param self LotteryPanelHandle
---@param es table EffectScope
function LotteryBehavior.on_result_projection(self, es)
  local result = es:d(self.ctx.store.lottery_result)
  if type(result) ~= "table" then self.initialized = true; return end
  if not result.ok then return fail_result(self, result) end
  if stale_operation(self, result.operation and result.operation.id) then return end
  if seq_mismatch(self, result) then return end
  self.awaiting, self.awaiting_elapsed = false, 0
  if result.recovered or not self.initialized then
    self:show_result(result)
  else
    self.spinning = { t = 0, stopped = {}, result = result }
    self.result_label.Text = "抽奖中…"
  end
  self.initialized = true
  self:refresh_bet()
end

--- 帧间隔：接受 { dt = .. } 表或裸数字。
---@param frame any
---@return any
local function frame_delta(frame)
  return type(frame) == "table" and frame.dt or frame
end

--- 等待回包超时：到点就清等待、提示并刷新下注。
---@param self LotteryPanelHandle
---@param dt number
local function tick_awaiting(self, dt)
  if not self.awaiting then return end
  self.awaiting_elapsed = self.awaiting_elapsed + dt
  if self.awaiting_elapsed < GameCfg.Lottery.ResultTimeoutSec then return end
  self.awaiting, self.awaiting_elapsed = false, 0
  self:notify("抽奖回包超时，请再试一次")
  self:refresh_bet()
end

--- 第 stop_index 段滚轴的定格时间。
---@param stop_index number
---@return number
local function stop_time(stop_index)
  local cfg = GameCfg.Lottery
  return cfg.SpinSec + (stop_index - 1) * cfg.AxisStopIntervalSec
end

--- 推进滚动：到点的滚轴依次定格，返回是否三轴都已停下。
---@param self LotteryPanelHandle
---@param dt number
---@return boolean
local function advance_spinning(self, dt)
  local current = self.spinning
  if not current then return false end
  current.t = current.t + dt
  local order = GameCfg.Lottery.AxisOrder or { "left", "right", "middle" }
  local all_stopped = true
  for stop_index = 1, 3 do
    if not current.stopped[stop_index] then
      if current.t >= stop_time(stop_index) then
        local axis = order[stop_index]
        current.stopped[stop_index] = true
        self.reels[axis].Text = pattern_name(current.result.axes[axis_index_of(axis)])
      else
        all_stopped = false
      end
    end
  end
  return all_stopped
end

--- 逐帧推进：回包超时与滚轴分段定格。
---@param self LotteryPanelHandle
---@param frame any
function LotteryBehavior.on_frame(self, frame)
  local dt = frame_delta(frame)
  if type(dt) ~= "number" or dt < 0 then return end
  tick_awaiting(self, dt)
  if not advance_spinning(self, dt) then return end
  self:show_result(self.spinning.result)
  self:refresh_bet()
end

--- 挂载抽奖面板：造句柄、建节点、接投影与帧订阅。
---@param scope table
---@param ctx table
local function mount(scope, ctx)
  ---@type LotteryPanelHandle
  local self = {
    scope = scope,
    ctx = ctx,
    services = ctx.services or {},
    seq = 0,
    request_seq = nil,
    awaiting = false,
    awaiting_elapsed = 0,
    spinning = nil,
    selected_slot = nil,
    bet_snapshot = nil,
    last_operation_id = nil,
    initialized = false,
    panel = nil,
    bet = nil,
    result_label = nil,
    reels = nil,
    draw = nil,
  }
  for name, method in pairs(LotteryBehavior) do self[name] = method end
  self:create_nodes()

  scope:effect("LotteryBetProjection", function(es) self:on_bet_projection(es) end)
  scope:effect("LotteryResultProjection", function(es) self:on_result_projection(es) end)
  scope:subscribe(ctx.clock.on_frame, function(frame) self:on_frame(frame) end)
end

function LotteryView.modal_spec()
  return mount
end

return LotteryView
