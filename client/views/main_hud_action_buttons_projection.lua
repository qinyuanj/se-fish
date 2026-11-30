-- 主 HUD 右侧动作键的投影与交互行为（#412 从 main_hud_action_buttons_view 拆出，归属 L2 client.views）：
-- 版面投影、主动作键分支文案、点击 / 按住上行与服务端动作失败回执提示；呼吸冷却与上钩高亮仍在视图模块。
-- 统一走 Tokens.Z 全局层级表、4px 栅格与圆体描边，保持 ViewUtil.color 与上下文显隐逻辑不变。

local GameCfg = require("common.game_cfg")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local ViewUtil = require("client.views.view_util")
local HudWidgets = require("client.views.hud_widgets")

local MainHudActionButtonsProjection = {}

local LABEL_FONT_SIZE = Tokens.FONT_SIZE.BUTTON
local LABEL_INSET_X = Tokens.SPACE.LG
local LABEL_INSET_Y = 8

local COLORS = {
  WHITE = Tokens.COLOR.WHITE,
  TEXT_DARK = Tokens.COLOR.TEXT_DARK,
  NORMAL = Tokens.COLOR.TINT_WHITE,
  PRESS = Tokens.COLOR.GOLD_PRESS,
  DANGER = Tokens.COLOR.DANGER,
  DANGER_PRESS = Tokens.COLOR.DANGER_PRESS,
  DISABLED = Tokens.COLOR.DISABLED,
}

local make_color = ViewUtil.color

MainHudActionButtonsProjection.COLORS = COLORS

local function held_slot(item_bar)
  local held = type(item_bar) == "table" and item_bar.held or nil
  return type(held) == "table" and held.kind == "slot" and held.slot or nil
end

local function selected_entry(item_bar)
  if type(item_bar) ~= "table" or item_bar.selectedSlot == nil or type(item_bar.slots) ~= "table" then
    return nil, nil
  end
  local slot = item_bar.selectedSlot
  return item_bar.slots[slot], slot
end

-- 选中格 + 定义表判定：食物与属性药水走消耗入口，鱼竿认 Level。
local function selected_food(item_bar)
  local entry, slot = selected_entry(item_bar)
  local def = entry and GameCfg.Items.Definitions[entry.itemId] or nil
  if def ~= nil and (type(def.EatPercent) == "number" or GameCfg.Items.is_potion(def)) then
    return entry, slot, def
  end
  return nil, nil, nil
end

local function selected_rod(item_bar)
  local entry, slot = selected_entry(item_bar)
  local def = entry and GameCfg.Items.Definitions[entry.itemId] or nil
  if def ~= nil and type(def.Level) == "number" then
    return entry, slot, def
  end
  return nil, nil, nil
end

local function line_still_out(phase)
  return phase == "cast" or phase == "unhooked"
end

-- 相位直判优先：上钩 / 收线中 / 上岸 / 放下，都不看选中格。
local function phase_mode(phase, drop)
  if phase == "hooked" then
    return "hooked"
  end
  if line_still_out(phase) then
    return "lineOut"
  end
  if phase == "landed" then
    return "landed"
  end
  if drop then
    return "drop"
  end
  return nil
end

-- 相位没有定论时由选中格说话：食物优先于鱼竿。
local function item_mode(item_bar)
  if selected_food(item_bar) ~= nil then
    return "food"
  end
  if selected_rod(item_bar) ~= nil then
    return "rod"
  end
  return nil
end

-- 相位只认 cast 表上的 phase，缺省按 idle。
local function cast_phase(cast)
  if type(cast) ~= "table" then return "idle" end
  return cast.phase or "idle"
end

-- 空手待机且手上还留着东西（holding 非空）= 可以「放下」。
local function cast_drop(phase, cast)
  if phase ~= "idle" or type(cast) ~= "table" then return false end
  return cast.holding ~= nil
end

-- 特殊道具效果名；没选中道具时没有效果。
local function special_effect_of(special_item)
  if type(special_item) ~= "table" then return nil end
  return special_item.effect
end

local function resolve_mode(item_bar, cast, special_item)
  local phase = cast_phase(cast)
  local drop = cast_drop(phase, cast)
  local special_effect = special_effect_of(special_item)
  if phase == "idle" and not drop and special_effect ~= nil then
    return "special", phase, special_effect
  end
  return phase_mode(phase, drop) or item_mode(item_bar) or "none", phase, special_effect
end

local function cast_action_color(phase, alert_now)
  if alert_now == nil then
    return phase == "landed" and make_color(COLORS.DISABLED) or make_color(COLORS.NORMAL)
  end
  local alert = GameCfg.HookAlert
  local k = (math.sin(alert_now * 2 * math.pi / alert.BreathPeriodSec) + 1) / 2
  local base = COLORS.NORMAL
  local h = alert.HighlightColor
  return make_color({
    math.floor(base[1] + (h[1] - base[1]) * k),
    math.floor(base[2] + (h[2] - base[2]) * k),
    math.floor(base[3] + (h[3] - base[3]) * k),
    h[4] or 255,
  })
end

MainHudActionButtonsProjection.resolve_mode = resolve_mode
MainHudActionButtonsProjection.cast_action_color = cast_action_color

local SPECIAL_ITEM_HINTS = {
  cooldown = "原子吐息冷却中",
  ["not-godzilla"] = "需要选中哥斯拉变身",
  ["not-wings"] = "需要选中风神之翼",
  ["not-alive"] = "现在不能行动",
  ["no-character"] = "角色未就绪",
}

--- 投影 / 交互行为表：与视图方法共用同一套 handle（self）约定。
local ProjectionBehavior = {}

--- 建 ItemDiscard / ItemAction2 按钮与同级高 ZOrder 圆体描边文案标签（全部由 ctx.create_node 托管）。
--- ItemAction2 用暖金胶囊 10049（匹配 176×64 比例），ItemDiscard 用珊瑚红平铺色块，彻底停用横拉 11089 实木格。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.create_nodes(self)
  local ctx, s = self.ctx, self.s
  local layout = self.initial_layout
  local discard_label_rect = Layout.inset(layout.rects.discard, LABEL_INSET_X, LABEL_INSET_Y, 0)
  local action_label_rect = Layout.inset(layout.rects.item_action, LABEL_INSET_X, LABEL_INSET_Y, 2)
  self.btn_discard = HudWidgets.button(ctx, s, {
    name = "ItemDiscard",
    x = layout.rects.discard.x,
    y = layout.rects.discard.y,
    w = layout.rects.discard.w,
    h = layout.rects.discard.h,
    image = Tokens.ASSET.BLOCK,
    normal = COLORS.DANGER,
    press = COLORS.DANGER_PRESS,
    disabled = COLORS.DISABLED,
    touch = false,
    visible = false,
    z_order = Tokens.Z.HUD_CONTENT,
  })
  self.label_discard = HudWidgets.label(ctx, s, {
    name = "BtnDiscardLabel",
    x = discard_label_rect.x,
    y = discard_label_rect.y,
    w = discard_label_rect.w,
    h = discard_label_rect.h,
    text = "丢弃选中物",
    font_size = LABEL_FONT_SIZE,
    bold = true,
    outline = true,
    text_color = make_color(COLORS.WHITE),
    z_order = Tokens.Z.HUD_ACCENT,
    visible = false,
  })
  self.btn_action = HudWidgets.button(ctx, s, {
    name = "ItemAction2",
    x = layout.rects.item_action.x,
    y = layout.rects.item_action.y,
    w = layout.rects.item_action.w,
    h = layout.rects.item_action.h,
    image = Tokens.ASSET.BTN_PILL_GOLD,
    press_image = Tokens.ASSET.BTN_PILL_GOLD_PRESS,
    disable_image = Tokens.ASSET.BTN_DISABLED,
    normal = COLORS.NORMAL,
    press = COLORS.PRESS,
    disabled = COLORS.DISABLED,
    touch = false,
    visible = false,
    z_order = Tokens.Z.HUD_CONTENT,
  })
  self.label_action = HudWidgets.label(ctx, s, {
    name = "BtnItemActionLabel",
    x = action_label_rect.x,
    y = action_label_rect.y,
    w = action_label_rect.w,
    h = action_label_rect.h,
    text = "抛竿",
    font_size = LABEL_FONT_SIZE,
    bold = true,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_GOLD,
    text_color = make_color(COLORS.WHITE),
    z_order = Tokens.Z.HUD_ACCENT,
    visible = false,
  })
end

--- 按投影结果排四块位置（文案严格内缩安全留白）。
---@param self MainHudActionButtonsHandle
---@param layout table
function ProjectionBehavior.place_buttons(self, layout)
  HudWidgets.place(self.btn_discard, layout.rects.discard)
  HudWidgets.place(self.label_discard, Layout.inset(layout.rects.discard, LABEL_INSET_X, LABEL_INSET_Y, 0))
  HudWidgets.place(self.btn_action, layout.rects.item_action)
  HudWidgets.place(self.label_action, Layout.inset(layout.rects.item_action, LABEL_INSET_X, LABEL_INSET_Y, 2))
end

--- 被遮挡（背包展开）或主 HUD 隐藏时整体熄灯。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.hide_buttons(self)
  self.btn_discard.Visible = false
  self.btn_discard.TouchEnabled = false
  self.label_discard.Visible = false
  self.btn_action.Visible = false
  self.btn_action.TouchEnabled = false
  self.label_action.Visible = false
end

--- 丢弃按钮投影：有选中格才亮，选中格与手持格相同时文案改「确认丢弃」。
---@param self MainHudActionButtonsHandle
---@param item_bar any
function ProjectionBehavior.project_discard(self, item_bar)
  local sel_entry, sel_slot = selected_entry(item_bar)
  local discard_visible = sel_entry ~= nil
  self.btn_discard.Visible = discard_visible
  self.btn_discard.TouchEnabled = discard_visible
  self.label_discard.Visible = discard_visible
  self.label_discard.Text = (discard_visible and held_slot(item_bar) == sel_slot) and "确认丢弃" or "丢弃选中物"
end

-- 吐息文案：还在冷却就带倒计时，冷却好了只剩「原子吐息」。
local function breath_label(left)
  if left > 0 then
    return string.format("吐息冷却 %d秒", math.ceil(left))
  end
  return "原子吐息"
end

-- 不需要额外判定的模式：可见 / 可用 / 文案都是常量。
local SIMPLE_VIEWS = {
  lineOut = { visible = true, enabled = true, text = "收竿" },
  landed = { visible = true, enabled = false, text = "已上岸" },
  drop = { visible = true, enabled = true, text = "放下" },
  rod = { visible = true, enabled = true, text = "抛竿" },
}

-- special 键只看特殊道具效果：风神之翼常亮、哥斯拉按吐息冷却、其余不给文案。
local function special_view_state(self, special_effect)
  if special_effect == "wings" then
    return true, true, "长按飞行"
  end
  if special_effect == "godzilla" then
    local left = self:breath_remaining()
    return true, left <= 0, breath_label(left)
  end
  return true, nil, nil
end

-- 食物键：药水「使用」、食物「吃」；没拿在手上时加「手持」前缀。
local function food_view_state(item_bar)
  local _, food_slot, def = selected_food(item_bar)
  local verb = GameCfg.Items.is_potion(def) and "使用" or "吃"
  return true, true, (held_slot(item_bar) == food_slot and verb or "手持") .. def.Name
end

--- 主动作键的可见态 / 可用态 / 文案：与拆分前的 if 链逐分支对应。
---@param self MainHudActionButtonsHandle
---@param item_bar any
---@param mode string
---@param special_effect string|nil
---@param reel_flag boolean
---@return boolean visible
---@return boolean|nil enabled
---@return string|nil text
function ProjectionBehavior.action_view_state(self, item_bar, mode, special_effect, reel_flag)
  if mode == "special" then
    return special_view_state(self, special_effect)
  end
  if mode == "hooked" then
    return true, reel_flag, "点击收线"
  end
  if mode == "food" then
    return food_view_state(item_bar)
  end
  local spec = SIMPLE_VIEWS[mode]
  if spec == nil then
    return false, false, "使用"
  end
  return spec.visible, spec.enabled, spec.text
end

--- 高亮期按下色跟随常态色，否则回落按压色；三元拼接单独成句。
---@param alert_now number|nil
---@param normal_color table
local function press_color(alert_now, normal_color)
  if alert_now ~= nil and normal_color then return normal_color end
  return make_color(COLORS.PRESS)
end

--- 主动作键投影：文案 / 可用态 / 呼吸高亮色。
---@param self MainHudActionButtonsHandle
---@param item_bar any
---@param cast any
---@param special_item any
---@param reel_flag boolean
function ProjectionBehavior.project_action(self, item_bar, cast, special_item, reel_flag)
  local mode, phase, special_effect = resolve_mode(item_bar, cast, special_item)
  local visible, enabled, text = self:action_view_state(item_bar, mode, special_effect, reel_flag)

  local now = self.ctx.clock.now()
  local alert_now = (mode == "hooked" and reel_flag and self.hook_alert_until ~= nil and now < self.hook_alert_until)
    and now or nil
  local normal_color = cast_action_color(phase, alert_now)

  self.btn_action.Visible = visible
  self.label_action.Visible = visible
  self.btn_action.ButtonNormalColor = normal_color
  self.btn_action.ButtonPressColor = press_color(alert_now, normal_color)
  if enabled ~= nil then
    self.btn_action.TouchEnabled = enabled == true
  end
  if text ~= nil then
    self.label_action.Text = text
  end
end

--- 投影体：排版、遮挡隐藏、丢弃键与主动作键。
---@param self MainHudActionButtonsHandle
---@param es table
function ProjectionBehavior.project(self, es)
  local store = self.ctx.store
  local item_bar = es:d(store.item_bar)
  local cast = es:d(store.cast)
  local special_item = es:d(store.special_item)
  local hud_visible = es:d(store.hud_visible) ~= false
  local occluded = self.backpack_open ~= nil and es:d(self.backpack_open) == true
  local layout = es:d(self.layout_sig) or MainHudLayout.from_resolution(self.resolution, ViewUtil.item_bar_slots(item_bar, true))
  local reel_flag = self.reel_active_sig ~= nil and (es:d(self.reel_active_sig) == true) or self.is_reel_active_fn(cast) == true

  self:place_buttons(layout)
  if occluded or not hud_visible then
    self:hide_buttons()
    return
  end
  self:project_discard(item_bar)
  self:project_action(item_bar, cast, special_item, reel_flag)
end

--- 丢弃键点击：有选中格时按 Operate 上行。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.on_discard_clicked(self)
  if not self:is_interactive() then
    return
  end
  local item_bar = self.ctx.store.item_bar:now()
  if type(item_bar) == "table" and item_bar.selectedSlot ~= nil then
    self.send_operate({ op = "discard", slot = item_bar.selectedSlot })
  end
end

-- 吐息：哥斯拉且冷却已好才发得出去。
local function click_special(self, _item_bar, _cast, special_effect)
  if special_effect ~= "godzilla" or self:breath_remaining() > 0 then
    return
  end
  self.send_special({ action = "breath" })
end

-- 收线：只有在收线窗口里才点得动。
local function click_hooked(self, _item_bar, cast)
  if not self:current_reel_active(cast) or type(cast) ~= "table" then
    return
  end
  self.on_reel_click(cast.reelSession)
end

local function click_food(self, item_bar)
  local _, food_slot = selected_food(item_bar)
  if food_slot ~= nil then
    self.send_operate({ op = "eat", slot = food_slot })
  end
end

local function click_rod(self, item_bar)
  local entry, slot = selected_rod(item_bar)
  if entry ~= nil and slot ~= nil then
    self.send_cast("Cast", { slot = slot, itemId = entry.itemId })
  end
end

local function click_reel(self)
  self.send_cast("Reel")
end

local function click_drop(self)
  self.send_cast("Drop")
end

-- 模式 -> 点击处理；参数依次是 handle、选中格、抛竿状态、特殊效果。
local ACTION_CLICKS = {
  special = click_special,
  hooked = click_hooked,
  lineOut = click_reel,
  drop = click_drop,
  food = click_food,
  rod = click_rod,
}

--- 主动作键点击：按 resolve_mode 分发到吐息 / 收线 / 收竿 / 放下 / 吃 / 抛竿。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.on_action_clicked(self)
  if not self:is_interactive() then
    return
  end
  local store = self.ctx.store
  local item_bar = store.item_bar:now()
  local cast = store.cast:now()
  local mode, _, special_effect = resolve_mode(item_bar, cast, store.special_item:now())
  local click = ACTION_CLICKS[mode]
  if click == nil then
    return
  end
  click(self, item_bar, cast, special_effect)
end

--- 长按开始：风神之翼进入按住飞行。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.on_touch_began(self)
  if not self:is_interactive() then
    return
  end
  local store = self.ctx.store
  local mode, _, special_effect = resolve_mode(
    store.item_bar:now(),
    store.cast:now(),
    store.special_item:now()
  )
  if mode == "special" and special_effect == "wings" then
    self.flying_held = true
    self.send_special({ action = "fly", holding = true })
  end
end

--- 长按结束：仍手持风神之翼时松开飞行。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.on_touch_ended(self)
  local special_item = self.ctx.store.special_item:now()
  if type(special_item) == "table" and special_item.effect == "wings" then
    self.flying_held = false
    self.send_special({ action = "fly", holding = false })
  end
end

local ITEM_BAR_HINTS = {
  ["potion-capped"] = "该药水已达使用上限，可丢弃给其他玩家",
}

--- 特殊道具拒绝原因查表：查不到时回落成带原因的通用文案。
---@param reason any
local function action_result_hint(reason)
  return SPECIAL_ITEM_HINTS[reason] or ("操作失败 " .. tostring(reason))
end

--- 服务端动作回执失败提示：按通道分发 SpecialItemResult 与 ItemBarResult 的拒绝原因。
---@param self MainHudActionButtonsHandle
---@param event any
function ProjectionBehavior.on_action_result(self, event)
  if type(event) ~= "table" then return end
  local result = event.payload
  if type(result) ~= "table" or result.ok ~= false then return end
  local notify = self.ctx.services and self.ctx.services.notify
  if type(notify) ~= "function" then return end
  if event.channel == "SpecialItemResult" then
    notify(action_result_hint(result.reason))
  elseif event.channel == "ItemBarResult" and ITEM_BAR_HINTS[result.reason] ~= nil then
    notify(ITEM_BAR_HINTS[result.reason])
  end
end

--- 卸载：仍按住飞行时补发松开，清掉冷却与高亮窗口。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.cleanup(self)
  if self.flying_held then
    self.flying_held = false
    self.send_special({ action = "fly", holding = false })
  end
  self.breath_until = nil
  self.hook_alert_until = nil
  self.alerted_session = nil
end

--- 响应式投影：不依赖高频帧状态的那一路。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.bind_projection(self)
  self.s:effect("ActionButtonsProjection", function(es) self:project(es) end)
end

--- 点击与按住交互绑定（全部经 ctx.connect 托管），并挂上行提示与卸载清理。
---@param self MainHudActionButtonsHandle
function ProjectionBehavior.bind_interactions(self)
  local ctx, s = self.ctx, self.s
  ctx.connect(s, self.btn_discard.OnClicked, function() self:on_discard_clicked() end)
  ctx.connect(s, self.btn_action.OnClicked, function() self:on_action_clicked() end)

  if self.btn_action.OnTouchBegan ~= nil and self.btn_action.OnTouchEnded ~= nil then
    ctx.connect(s, self.btn_action.OnTouchBegan, function() self:on_touch_began() end)
    ctx.connect(s, self.btn_action.OnTouchEnded, function() self:on_touch_ended() end)
  end

  s:subscribe(ctx.store.on_server_event, function(event) self:on_action_result(event) end)
  s:on_cleanup(function() self:cleanup() end)
end

MainHudActionButtonsProjection.Behavior = ProjectionBehavior

return MainHudActionButtonsProjection
