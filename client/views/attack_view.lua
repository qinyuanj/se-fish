-- Spoke 主 HUD 武器攻击按钮、远程独立换弹/弹量 HUD 与伤害飘字视图（#300 / #421，归属 L2 client.views）：
-- 攻击按钮与远程换弹/弹量 HUD 直接挂载于 ctx.root_node，子节点采用相对父容器左下角局部居中坐标杜绝二次叠加；
-- 伤害飘字居中于屏幕中上部安全区（Tokens.Z.HUD_ACCENT + 圆体描边 + 位移飘字），不再停留在 (0, 0)。

local GameCfg = require("common.game_cfg")
local PressGesture = require("client.press_gesture")
local Spoke = require("common.packages.spoke.api")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State
local AttackView = {}

local HINTS = {
  ["cannot-act"] = "现在不能攻击",
  unavailable = "武器未就绪",
  cooldown = "出手太快",
  reloading = "换弹中",
  empty = "弹匣已空，自动换弹",
  ["not-a-gun"] = "手持的不是枪械",
  ["mag-full"] = "弹匣是满的",
  ["bad-slot"] = "格子不存在",
  ["bad-throwable"] = "这个不能投掷",
  ["bad-target"] = "落点无效",
  ["bad-weapon"] = "武器未配置",
  ["bad-aim"] = "瞄准无效",
}

local DAMAGE_FLOAT_W, DAMAGE_FLOAT_H = 160, 48
local DAMAGE_DRIFT_Y = 48

local function is_finite(value)
  return type(value) == "number" and value == value and math.abs(value) ~= math.huge
end

local function is_gun(weapon_id)
  return weapon_id ~= nil and GameCfg.Ability.Guns[weapon_id] ~= nil
end

---@param ctx table
---@return table<string, { x: number, y: number, w: number, h: number }>|nil
local function hud_rects(ctx)
  local resolution = ViewUtil.get_resolution(ctx)
  if resolution == nil then
    return nil
  end
  local layout = MainHudLayout.compute({
    width = resolution.x,
    height = resolution.y,
    itemBarSlots = GameCfg.Items.InitialItemBarSlots,
  })
  return layout and layout.rects or nil
end

local function shop_mag_level(shop)
  local levels = type(shop) == "table" and shop.upgrade_levels or nil
  local raw = type(levels) == "table" and levels.magazine or 0
  return is_finite(raw) and math.max(0, math.floor(raw)) or 0
end

local function computed_max_ammo(weapon_id, shop)
  local gun = weapon_id and GameCfg.Ability.Guns[weapon_id] or nil
  if gun == nil then return nil end
  local base = gun.Magazine or 1
  local scaled = GameCfg.Shop and GameCfg.Shop.magazine_size
    and GameCfg.Shop.magazine_size(base, shop_mag_level(shop)) or base
  return is_finite(scaled) and math.max(1, math.floor(scaled)) or base
end

-- 攻击键句柄：按钮/标签节点、按压手势、自动开火计时与远程弹量/换弹 HUD 状态都留在句柄上；
-- 方法名沿用拆分前的局部函数名，挂载入口只做装配。
---@class AttackHandle: table<string, any>
---@type AttackHandle
local AttackBehavior = {}

---@param self AttackHandle
---@return number|nil
function AttackBehavior.now_of(self)
  return ViewUtil.read_now(self.clock_now, "AttackView")
end

---@param self AttackHandle
---@return table|nil
function AttackBehavior.current_gun(self)
  local weapon_id = ViewUtil.equipped_weapon(self.ctx.store.item_bar:now())
  return weapon_id and GameCfg.Ability.Guns[weapon_id] or nil
end

--- 发一条武器上行；attack 附带当前瞄准方向。
---@param self AttackHandle
---@param action string
function AttackBehavior.send(self, action)
  local services = self.services
  if type(services.send_weapon) ~= "function" then return end
  local payload = { action = action }
  if action == "attack" and type(services.aim_direction) == "function" then
    local ok, direction = pcall(services.aim_direction)
    if not ok then
      print("[AttackView] 读取瞄准方向失败", tostring(direction))
    elseif ViewUtil.is_record(direction) then
      local x, y, z = ViewUtil.read_vec3(direction)
      payload.aim = x ~= nil and { x = x, y = y, z = z } or direction
    end
  end
  services.send_weapon(payload)
end

--- 逐帧推进按压手势，自动武器按间隔连发。
---@param self AttackHandle
function AttackBehavior.tick(self)
  local t = self:now_of(); if t == nil then return end
  self.gesture:update(t)
  local gun = self:current_gun()
  if gun and gun.Auto and t >= self.next_auto then
    self.next_auto = t + (gun.IntervalSec or 0.2)
    self.auto_fired = true
    self:send("attack")
  end
end

---@param self AttackHandle
function AttackBehavior.on_touch_began(self)
  local t = self:now_of(); if t == nil then return end
  self.touch_handled = false
  self.auto_fired = false; self.next_auto = 0; self.gesture:begin(t); self.pressing:set(true)
end

---@param self AttackHandle
function AttackBehavior.on_touch_ended(self)
  self.pressing:set(false)
  self.touch_handled = true
  local t = self:now_of(); if t == nil then return end
  local result = self.gesture:finish(t)
  if result == "tap" then
    if not self.auto_fired then self:send("attack") end
  elseif result == "long" then
    local gun = self:current_gun()
    if gun and not gun.Auto then self:send("reload") end
  end
end

--- 单击兜底：已由 OnTouchBegan/OnTouchEnded 结算的同一次点击吞掉防重，直接点击则发一次 attack。
---@param self AttackHandle
function AttackBehavior.on_clicked(self)
  if self.touch_handled then
    self.touch_handled = false
    return
  end
  self:send("attack")
end

--- 绑按压：触摸开始/结束与按压期帧订阅，并保留防重 OnClicked 单击入口。
---@param self AttackHandle
---@param ps table phase scope
---@param button table
function AttackBehavior.bind_touch(self, ps, button)
  local ctx = self.ctx
  if button.OnTouchBegan and button.OnTouchEnded then
    ctx.connect(ps, button.OnTouchBegan, function() self:on_touch_began() end)
    ctx.connect(ps, button.OnTouchEnded, function() self:on_touch_ended() end)
    ps:phase("AttackPressPhase", self.pressing, function(press_scope)
      if ctx.clock and ctx.clock.on_frame then
        press_scope:subscribe(ctx.clock.on_frame, function() self:tick() end)
      end
    end)
  end
  if button.OnClicked then
    ctx.connect(ps, button.OnClicked, function() self:on_clicked() end)
  end
end

--- 建攻击键节点：外层容器按屏幕坐标定位，内部按钮采用局部居中坐标 (w/2, h/2) 杜绝二次叠加。
---@param self AttackHandle
---@param ps table phase scope
function AttackBehavior.mount_control(self, ps)
  local ctx = self.ctx
  local rects = hud_rects(ctx)
  local rect = rects and rects.attack_control or nil
  if rect == nil then
    return
  end
  local control = Primitives.container(ps, ctx, {
    name = "AttackControl",
    parent = ctx.root_node,
    rect = rect,
    z_order = Tokens.Z.HUD_CONTENT,
    touch = false,
    swallow = false,
  })
  local local_rect = Layout.rect(rect.w / 2, rect.h / 2, rect.w, rect.h)
  local button, label = Controls.button(ps, ctx, {
    name = "BtnAttack",
    parent = control,
    rect = local_rect,
    text = "攻击",
    variant = "circle_gold",
    font_size = Tokens.FONT_SIZE.SUBTITLE,
    bold = true,
    outline = true,
    z_order = 1,
    touch = false,
    label_name = "AttackLabel",
  })
  local screen_open = ctx.store.hud_visible
  ps:effect("AttackEnabled", function(es)
    button.TouchEnabled = es:d(screen_open) == true
  end)

  ps:effect("AttackCaption", function(es)
    local weapon_id = ViewUtil.equipped_weapon(es:d(ctx.store.item_bar))
    if label ~= nil then
      label.Text = is_gun(weapon_id) and "射击" or "攻击"
    end
  end)

  self.button, self.label = button, label
  self.pressing = State.new("AttackView.pressing", false)
  self.auto_fired = false
  self.touch_handled = false
  self.next_auto = 0
  self.gesture = PressGesture.new({ long_press_sec = GameCfg.Ability.Throw.LongPressSec })
  self:bind_touch(ps, button)
end

--- 读取或初始化指定枪械的弹匣状态，并结算到期换弹与商店弹匣升级。
---@param self AttackHandle
---@param weapon_id string|nil
---@param shop any
---@return table|nil
function AttackBehavior.resolve_ammo_state(self, weapon_id, shop)
  if not is_gun(weapon_id) then return nil end
  local expected_max = computed_max_ammo(weapon_id, shop)
  local entry = self.mags[weapon_id]
  if entry == nil then
    entry = { ammo = expected_max, max_ammo = expected_max, reload_until = nil, dirty = false }
    self.mags[weapon_id] = entry
  elseif expected_max ~= nil and expected_max > (entry.max_ammo or 0) then
    if not entry.dirty and entry.ammo == entry.max_ammo then
      entry.ammo = expected_max
    end
    entry.max_ammo = expected_max
  end
  local now = self:now_of()
  if entry.reload_until ~= nil and now ~= nil and now >= entry.reload_until then
    entry.reload_until = nil
    entry.ammo = entry.max_ammo
  end
  return entry
end

--- 同步换弹倒计时帧驱相位开关。
---@param self AttackHandle
function AttackBehavior.sync_reloading_flag(self)
  local now = self:now_of()
  local weapon_id = ViewUtil.equipped_weapon(self.ctx.store.item_bar:now())
  local entry = weapon_id and self.mags[weapon_id] or nil
  local active = entry ~= nil and entry.reload_until ~= nil and now ~= nil and now < entry.reload_until
  if self.reloading:now() ~= active then
    self.reloading:set(active)
  end
end

function AttackBehavior.bump_ammo(self)
  self.ammo_rev:set((self.ammo_rev:now() or 0) + 1)
  self:sync_reloading_flag()
end

function AttackBehavior.apply_weapon_result(self, payload)
  if type(payload) ~= "table" then return end
  local weapon_id = payload.weapon or ViewUtil.equipped_weapon(self.ctx.store.item_bar:now())
  local entry = self:resolve_ammo_state(weapon_id, self.ctx.store.shop and self.ctx.store.shop:now() or nil)
  if entry == nil then return end
  local changed = false
  if is_finite(payload.maxAmmo) and payload.maxAmmo > 0 then entry.max_ammo = math.floor(payload.maxAmmo); changed = true end
  if is_finite(payload.ammo) and payload.ammo >= 0 then entry.ammo = math.floor(payload.ammo); entry.dirty = true; changed = true end
  local now = self:now_of()
  local starts_reload = (payload.ok == true and payload.action == "reload")
    or (payload.ok == false and payload.reason == "empty" and payload.autoReload == true)
    or (payload.ok == false and payload.reason == "reloading")
    or (payload.ok == true and payload.action == "ammo" and is_finite(payload.reloadSec) and payload.reloadSec > 0)
  if starts_reload and now ~= nil then
    local sec = is_finite(payload.reloadSec) and payload.reloadSec or GameCfg.Ability.GunShared.ReloadSec
    if sec > 0 then entry.reload_until = now + sec; changed = true end
  elseif payload.ok == true and (payload.action == "attack" or payload.action == "ammo") then
    entry.reload_until = nil; changed = true
  elseif payload.ok == false and payload.reason == "mag-full" then
    entry.reload_until = nil; entry.ammo = entry.max_ammo; changed = true
  end
  if changed then self:bump_ammo() end
end

function AttackBehavior.render_ammo_hud(self, es)
  local item_bar = es:d(self.ctx.store.item_bar)
  local shop = self.ctx.store.shop and es:d(self.ctx.store.shop) or nil
  local hud_visible = es:d(self.ctx.store.hud_visible) ~= false
  es:d(self.ammo_rev)
  local entry = self:resolve_ammo_state(ViewUtil.equipped_weapon(item_bar), shop)
  if entry == nil or self.ammo_label == nil or self.reload_button == nil then return end
  local now = self:now_of()
  local rem = (entry.reload_until ~= nil and now ~= nil) and math.max(0, entry.reload_until - now) or 0
  if rem > 0 then
    self.ammo_label.Text = string.format("换弹中 %.1fs", rem)
    Controls.set_button_text(self.reload_button, "换弹中")
    Controls.set_button_enabled(self.reload_button, false)
  else
    local ammo = math.max(0, math.min(entry.ammo or 0, entry.max_ammo or 0))
    local max_ammo = math.max(1, entry.max_ammo or 1)
    self.ammo_label.Text = string.format("%d/%d", ammo, max_ammo)
    Controls.set_button_text(self.reload_button, "换弹")
    Controls.set_button_enabled(self.reload_button, hud_visible and ammo < max_ammo, "hud")
  end
end

--- 挂载独立换弹键与弹量胶囊（按 MainHudLayout 排布）。
---@param self AttackHandle
---@param ps table
function AttackBehavior.mount_ranged_hud(self, ps)
  local ctx = self.ctx
  local rects = hud_rects(ctx)
  local reload_rect, ammo_rect = rects and rects.reload_button or nil, rects and rects.ammo_label or nil
  if reload_rect == nil or ammo_rect == nil then return end
  local reload_control = Primitives.container(ps, ctx, {
    name = "ReloadControl", parent = ctx.root_node, rect = reload_rect,
    z_order = Tokens.Z.HUD_CONTENT, touch = false, swallow = false,
  })
  local reload_button = Controls.button(ps, ctx, {
    name = "BtnReload", parent = reload_control,
    rect = Layout.rect(reload_rect.w / 2, reload_rect.h / 2, reload_rect.w, reload_rect.h),
    text = "换弹", variant = "hud", font_size = Tokens.FONT_SIZE.BODY, bold = true, outline = true, z_order = 1,
    on_click = function() self:send("reload") end,
  })
  local ammo_hud = Primitives.capsule(ps, ctx, {
    name = "AmmoHud", parent = ctx.root_node, rect = ammo_rect,
    opacity = Tokens.OPACITY.HUD_CAPSULE, z_order = Tokens.Z.HUD_CONTENT,
  })
  local ammo_label = Primitives.label(ps, ctx, {
    name = "AmmoLabel", parent = ammo_hud,
    rect = Layout.rect(ammo_rect.w / 2, ammo_rect.h / 2, math.max(4, ammo_rect.w - 8), math.max(4, ammo_rect.h - 4)),
    text = "", font_size = Tokens.FONT_SIZE.CAPTION, bold = true, color = Tokens.COLOR.WHITE,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1,
  })
  self.reload_button, self.ammo_label = reload_button, ammo_label
  ps:on_cleanup(function() self.reload_button, self.ammo_label = nil, nil end)
  ps:effect("RangedAmmoRender", function(es) self:render_ammo_hud(es) end)
  self:sync_reloading_flag()
end

--- 服务端事件：弹量/换弹同步、武器失败提示与伤害飘字数值。
---@param self AttackHandle
---@param event any
function AttackBehavior.on_server_event(self, event)
  if type(event) ~= "table" then return end
  if event.channel == "WeaponResult" then
    local payload = event.payload
    self:apply_weapon_result(payload)
    if type(payload) == "table" and payload.ok == false then
      ViewUtil.notify(self.ctx, HINTS[payload.reason] or ("武器操作失败 " .. tostring(payload.reason)))
    end
  elseif event.channel == "DamageNotice" and type(event.payload) == "table" then
    local amount = tonumber(event.payload.amount)
    if amount == nil or amount ~= amount or math.abs(amount) == math.huge then return end
    local notice = self.damage_notice
    notice:set({
      amount = math.floor(amount + 0.5),
      critical = event.payload.critical == true,
      seq = (notice:now() and notice:now().seq or 0) + 1,
    })
  end
end

--- 伤害飘字：置于屏幕中上部 HUD 强调层（Tokens.Z.HUD_ACCENT + 圆体描边 + 上飘位移），
--- 打开模态弹窗时自动抑制，杜绝穿模盖住弹窗文字或停留在 (0, 0)。
---@param self AttackHandle
---@param es table EffectScope
function AttackBehavior.on_damage_float(self, es)
  local notice = es:d(self.damage_notice)
  if type(notice) ~= "table" then return end
  if es:d(self.ctx.store.active_modal) ~= nil then return end
  local res = Primitives.resolution(self.ctx) or { x = 1920, y = 1080 }
  local jitter_x = (((notice.seq or 0) % 5) - 2) * 28
  local base_x = Layout.snap4(res.x / 2 + jitter_x)
  local base_y = Layout.snap4(res.y * 0.62)
  local node = Primitives.label(es, self.ctx, {
    name = "DamageFloat",
    parent = self.ctx.root_node,
    rect = Layout.rect(base_x, base_y, DAMAGE_FLOAT_W, DAMAGE_FLOAT_H),
    text = tostring(notice.amount),
    font_size = notice.critical and Tokens.FONT_SIZE.TITLE or Tokens.FONT_SIZE.SUBTITLE,
    bold = true,
    color = notice.critical and Tokens.COLOR.TEXT_GOLD or Tokens.COLOR.WHITE,
    outline = true,
    outline_color = Tokens.COLOR.OUTLINE_DARK,
    z_order = Tokens.Z.HUD_ACCENT,
  })
  Primitives.tween_position(node, base_x, base_y + DAMAGE_DRIFT_Y, Tokens.ANIM.SLOW)
end

--- 挂载攻击键与远程换弹/弹量 HUD：造句柄、注册可见性 memo 与 phase、接事件与飘字投影。
---@param scope table
---@param ctx table
---@param options table|nil
function AttackView.mount(scope, ctx, options)
  options = type(options) == "table" and options or {}
  local services = ctx.services or {}
  local backpack_open = options.backpack_open or services.backpack_open or nil
  ---@type AttackHandle
  local self = {
    scope = scope,
    ctx = ctx,
    services = services,
    clock_now = ViewUtil.resolve_clock(ctx, "AttackView"),
    backpack_open = backpack_open,
    damage_notice = nil,
    pressing = nil,
    gesture = nil,
    auto_fired = false,
    next_auto = 0,
    button = nil,
    label = nil,
    reload_button = nil,
    ammo_label = nil,
    mags = {},
    ammo_rev = State.new("AttackView.ammo_rev", 0),
    reloading = State.new("AttackView.reloading", false),
  }
  for name, method in pairs(AttackBehavior) do self[name] = method end

  local active = scope:memo("AttackVisible", function(ms)
    return ms:d(ctx.store.hud_visible) ~= false and ViewUtil.equipped_weapon(ms:d(ctx.store.item_bar)) ~= nil
  end)
  scope:phase("AttackButton", active, function(ps) self:mount_control(ps) end)

  local ranged_active = scope:memo("RangedHudVisible", function(ms)
    if ms:d(ctx.store.hud_visible) == false then
      return false
    end
    if self.backpack_open ~= nil and ms:d(self.backpack_open) == true then
      return false
    end
    return is_gun(ViewUtil.equipped_weapon(ms:d(ctx.store.item_bar)))
  end)
  scope:phase("RangedAmmoHud", ranged_active, function(ps) self:mount_ranged_hud(ps) end)
  scope:phase("RangedReloadTick", self.reloading, function(ts)
    if ctx.clock and ctx.clock.on_frame then
      ts:subscribe(ctx.clock.on_frame, function() self:bump_ammo() end)
    end
  end)

  self.damage_notice = State.new("AttackView.damage_notice", nil)
  scope:subscribe(ctx.store.on_server_event, function(event) self:on_server_event(event) end)
  scope:effect("DamageFloat", function(es) self:on_damage_float(es) end)
  scope:on_cleanup(function()
    self.mags = {}
    self.reload_button = nil
    self.ammo_label = nil
    self.reloading:set(false)
  end)
end

function AttackView.spec(options)
  return ViewUtil.hud_spec("Attack", AttackView.mount, options)
end

return AttackView
