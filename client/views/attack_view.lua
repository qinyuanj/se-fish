-- 攻击键、远程弹量 HUD 与伤害飘字视图（L2 client.views）。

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

local function is_gun(weapon_id)
  return weapon_id ~= nil and GameCfg.Ability.Guns[weapon_id] ~= nil
end

---@param ctx table
---@return table|nil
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
  return ViewUtil.is_finite_number(raw) and math.max(0, math.floor(raw)) or 0
end

-- 商店升级放大弹匣容量；缺配置时保持基础值。
local function scaled_magazine(base, shop)
  return GameCfg.Shop and GameCfg.Shop.magazine_size
    and GameCfg.Shop.magazine_size(base, shop_mag_level(shop)) or base
end

local function computed_max_ammo(weapon_id, shop)
  local gun = weapon_id and GameCfg.Ability.Guns[weapon_id] or nil
  if gun == nil then return nil end
  local base = gun.Magazine or 1
  local scaled = scaled_magazine(base, shop)
  return ViewUtil.is_finite_number(scaled) and math.max(1, math.floor(scaled)) or base
end

-- 攻击键句柄：节点、手势、计时与弹量状态。
---@class AttackHandle: table<string, any>
---@type AttackHandle
local AttackBehavior = {}

---@return number|nil
function AttackBehavior.now_of(self)
  return ViewUtil.read_now(self.clock_now, "AttackView")
end

---@return table|nil
function AttackBehavior.current_gun(self)
  local weapon_id = ViewUtil.equipped_weapon(self.ctx.store.item_bar:now())
  return weapon_id and GameCfg.Ability.Guns[weapon_id] or nil
end

--- 发一条武器上行。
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

--- 逐帧推进按压手势。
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

function AttackBehavior.on_touch_began(self)
  local t = self:now_of(); if t == nil then return end
  self.touch_handled = false
  self.auto_fired = false; self.next_auto = 0; self.gesture:begin(t); self.pressing:set(true)
end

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

--- 单击兜底，吞掉已由触摸结算的重复点击。
function AttackBehavior.on_clicked(self)
  if self.touch_handled then
    self.touch_handled = false
    return
  end
  self:send("attack")
end

--- 绑按压手势与帧订阅。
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

--- 建攻击键节点：容器按屏幕坐标，按钮局部居中。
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

-- 商店升级只抬上限；未打过的弹匣补满。
local function apply_mag(entry, expected_max)
  if expected_max == nil then return end
  if expected_max <= (entry.max_ammo or 0) then return end
  if not entry.dirty and entry.ammo == entry.max_ammo then entry.ammo = expected_max end
  entry.max_ammo = expected_max
end

-- 到点结算换弹：补满并清计时。
local function settle_reload(entry, now)
  if entry.reload_until == nil then return end
  if now == nil or now < entry.reload_until then return end
  entry.reload_until = nil
  entry.ammo = entry.max_ammo
end

--- 读或初始化弹匣状态并结算换弹。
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
  else
    apply_mag(entry, expected_max)
  end
  settle_reload(entry, self:now_of())
  return entry
end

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

local RELOAD_SEC = GameCfg.Ability.GunShared.ReloadSec

local function is_num(v)
  return ViewUtil.is_finite_number(v)
end

-- 是否开始换弹；ok 既非 true 也非 false 的消息不参与判定。
local function starts_reload(p)
  if p.ok == true then
    if p.action ~= "ammo" then return p.action == "reload" end
    return is_num(p.reloadSec) and p.reloadSec > 0
  end
  if p.ok ~= false then return false end
  return p.reason == "reloading" or (p.reason == "empty" and p.autoReload == true)
end

-- 弹量写入：只收合法值。
local function apply_ammo(entry, p)
  local changed = false
  if is_num(p.maxAmmo) and p.maxAmmo > 0 then
    entry.max_ammo = math.floor(p.maxAmmo)
    changed = true
  end
  if is_num(p.ammo) and p.ammo >= 0 then
    entry.ammo = math.floor(p.ammo)
    entry.dirty = true
    changed = true
  end
  return changed
end

local function reload_done(p)
  if p.ok ~= true then return false end
  return p.action == "attack" or p.action == "ammo"
end

local function mag_filled(p)
  if p.ok ~= false then return false end
  return p.reason == "mag-full"
end

-- 换弹计时迁移；返回是否改动。
local function apply_reload(self, entry, p)
  if starts_reload(p) then
    local now, sec = self:now_of(), (is_num(p.reloadSec) and p.reloadSec or RELOAD_SEC)
    if now == nil or sec <= 0 then return false end
    entry.reload_until = now + sec
    return true
  end
  if reload_done(p) then
    entry.reload_until = nil
    return true
  end
  if not mag_filled(p) then return false end
  entry.reload_until = nil
  entry.ammo = entry.max_ammo
  return true
end

function AttackBehavior.apply_weapon_result(self, payload)
  if type(payload) ~= "table" then return end
  local weapon_id = payload.weapon or ViewUtil.equipped_weapon(self.ctx.store.item_bar:now())
  local shop = self.ctx.store.shop
  local entry = self:resolve_ammo_state(weapon_id, shop and shop:now() or nil)
  if entry == nil then return end
  local changed = apply_ammo(entry, payload)
  if apply_reload(self, entry, payload) then changed = true end
  if changed then self:bump_ammo() end
end

-- 换弹剩余秒数；无计时或时钟缺失按 0。
local function reload_left(entry, now)
  if entry.reload_until == nil then return 0 end
  if now == nil then return 0 end
  return math.max(0, entry.reload_until - now)
end

local function show_reloading(self, rem)
  self.ammo_label.Text = string.format("换弹中 %.1fs", rem)
  Controls.set_button_text(self.reload_button, "换弹中")
  Controls.set_button_enabled(self.reload_button, false)
end

local function show_ammo(self, entry, hud_visible)
  local ammo = math.max(0, math.min(entry.ammo or 0, entry.max_ammo or 0))
  local max_ammo = math.max(1, entry.max_ammo or 1)
  self.ammo_label.Text = string.format("%d/%d", ammo, max_ammo)
  Controls.set_button_text(self.reload_button, "换弹")
  Controls.set_button_enabled(self.reload_button, hud_visible and ammo < max_ammo, "hud")
end

function AttackBehavior.render_ammo_hud(self, es)
  local item_bar = es:d(self.ctx.store.item_bar)
  local shop = self.ctx.store.shop
  local hud_visible = es:d(self.ctx.store.hud_visible) ~= false
  es:d(self.ammo_rev)
  local entry = self:resolve_ammo_state(ViewUtil.equipped_weapon(item_bar), shop and es:d(shop) or nil)
  if entry == nil then return end
  if self.ammo_label == nil or self.reload_button == nil then return end
  local rem = reload_left(entry, self:now_of())
  if rem > 0 then return show_reloading(self, rem) end
  show_ammo(self, entry, hud_visible)
end

--- 挂载独立换弹键与弹量胶囊。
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
    rect = Layout.rect(ammo_rect.w / 2, ammo_rect.h / 2, math.max(4, ammo_rect.w - 16), math.max(4, ammo_rect.h - 8)),
    text = "", font_size = Tokens.FONT_SIZE.CAPTION, bold = true, color = Tokens.COLOR.WHITE,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 1,
  })
  self.reload_button, self.ammo_label = reload_button, ammo_label
  ps:on_cleanup(function() self.reload_button, self.ammo_label = nil, nil end)
  ps:effect("RangedAmmoRender", function(es) self:render_ammo_hud(es) end)
  self:sync_reloading_flag()
end

-- 武器失败提示：reason 翻成玩家可读文案。
local function notify_weapon_fail(ctx, payload)
  if type(payload) ~= "table" then return end
  if payload.ok ~= false then return end
  ViewUtil.notify(ctx, HINTS[payload.reason] or ("武器操作失败 " .. tostring(payload.reason)))
end

-- 伤害飘字数值：只认有限数，按整数取值并递增序号。
local function push_damage_notice(self, payload)
  local amount = tonumber(payload.amount)
  if not ViewUtil.is_finite_number(amount) then return end
  ---@cast amount number
  local notice = self.damage_notice
  notice:set({
    amount = math.floor(amount + 0.5),
    critical = payload.critical == true,
    seq = (notice:now() and notice:now().seq or 0) + 1,
  })
end

--- 服务端事件：弹量同步、失败提示与伤害飘字。
---@param event any
function AttackBehavior.on_server_event(self, event)
  if type(event) ~= "table" then return end
  local payload = event.payload
  if event.channel == "WeaponResult" then
    self:apply_weapon_result(payload)
    return notify_weapon_fail(self.ctx, payload)
  end
  if event.channel ~= "DamageNotice" then return end
  if type(payload) ~= "table" then return end
  push_damage_notice(self, payload)
end

--- 伤害飘字：置于屏幕中上部，开模态时抑制。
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

-- 攻击键可见性：HUD 可见且有手持武器。
local function attack_visible(ctx, ms)
  if ms:d(ctx.store.hud_visible) == false then return false end
  return ViewUtil.equipped_weapon(ms:d(ctx.store.item_bar)) ~= nil
end

-- 远程 HUD 可见性：HUD 可见、背包未打开且手持枪械。
local function ranged_visible(ctx, ms, backpack_open)
  if ms:d(ctx.store.hud_visible) == false then return false end
  if backpack_open ~= nil and ms:d(backpack_open) == true then return false end
  return is_gun(ViewUtil.equipped_weapon(ms:d(ctx.store.item_bar)))
end

--- 挂载攻击键与远程 HUD：句柄、可见性 memo、phase 与事件。
---@param scope table
---@param ctx table
---@param options table|nil
function AttackView.mount(scope, ctx, options)
  options = type(options) == "table" and options or {}
  local services = ctx.services or {}
  local backpack_open = options.backpack_open or nil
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

  local active = scope:memo("AttackVisible", function(ms) return attack_visible(ctx, ms) end)
  scope:phase("AttackButton", active, function(ps) self:mount_control(ps) end)
  local ranged_active = scope:memo("RangedHudVisible", function(ms) return ranged_visible(ctx, ms, backpack_open) end)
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
