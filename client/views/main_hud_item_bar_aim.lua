-- 主 HUD 道具栏的爆炸物瞄准与投掷行为（归属 L2 client.views）：
-- 点按直投、长按实时在 3D 世界地面挂载落点指示器 ThrowLandingIndicator 与顶部提示胶囊。

local Spoke = require("common.packages.spoke.api")
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local ClientHostAdapter = require("client.host.host_adapter")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State
local MainHudItemBarAim = {}
local finite = Number.is_finite_number

local AIM_HINT_TEXT = "拖动调整落点，松开手指投掷"
local LANDING_LABEL_TEXT = "爆炸落点"
local BANNER_W, BANNER_H = 440, 48
local RING_SIZE, CENTER_SIZE = 144, 40
local LABEL_W, LABEL_H = 144, 36
local INDICATOR_Y_OFFSET = 0.15

local Behavior = {}

local function make_vec3(x, y, z)
  return (Vector3 ~= nil and type(Vector3.New) == "function") and Vector3.New(x, y, z) or { x = x, y = y, z = z }
end

local function read_upper(v)
  if not EngineRead.is_object(v) then return nil end
  local ok, r = pcall(function() return { v.X, v.Y, v.Z } end) -- 兼容引擎大写向量属性读取
  if not ok or type(r) ~= "table" then return nil end
  local x, y, z = r[1], r[2], r[3]
  if not (finite(x) and finite(y) and finite(z)) then return nil end
  ---@cast x number
  ---@cast y number
  ---@cast z number
  return { x = x, y = y, z = z }
end

---@param v any
---@return { x: number, y: number, z: number }|nil
local function read_vec3(v)
  local x, y, z = ViewUtil.read_vec3(v)
  if x == nil then return read_upper(v) end
  ---@cast x number
  ---@cast y number
  ---@cast z number
  return { x = x, y = y, z = z }
end

local function services_of(self)
  return type(self.ctx) == "table" and self.ctx.services or nil
end

local function zone_snapshot_of(self)
  local services = services_of(self)
  local snap = type(services) == "table" and services.zone_snapshot or nil
  if type(snap) == "table" then return snap end
  local coord = type(self.ctx) == "table" and self.ctx.ui_coord or nil
  local arbiter = type(coord) == "table" and coord.interact_arbiter or nil
  if type(arbiter) == "table" and type(arbiter.get_snapshot) == "function" then
    return arbiter:get_snapshot()
  end
  return nil
end

local function query_zone_loaded(zone_loaded, zone_id)
  if type(zone_loaded) ~= "function" or type(zone_id) ~= "string" or zone_id == "" then return true end
  local ok, loaded = pcall(zone_loaded, zone_id) -- 宿主钓鱼区在场查询异常时按未在场降级
  return ok and loaded == true
end

local function resolve_zone_id(pos, zones)
  local p = read_vec3(pos)
  if p == nil or type(zones) ~= "table" then return nil end
  for _, zone in ipairs(GameCfg.Zones) do
    local scene = zones[zone.Id]
    local bounds = type(scene) == "table" and scene.Boundary or nil
    if type(bounds) == "table"
        and finite(bounds.MinX) and finite(bounds.MaxX)
        and finite(bounds.MinZ) and finite(bounds.MaxZ)
        and p.x >= bounds.MinX and p.x <= bounds.MaxX
        and p.z >= bounds.MinZ and p.z <= bounds.MaxZ then
      return zone.Id
    end
  end
  return nil
end

local function clear_aim(self)
  if self.aim_slot:now() ~= nil then self.aim_slot:set(nil) end
  if self.aim_target:now() ~= nil then self.aim_target:set(nil) end
end

local function water_zone_at(x, z, zone_snapshot)
  local waters = (type(zone_snapshot) == "table" and zone_snapshot.Waters)
    or (GameCfg.Water and GameCfg.Water.Zones) or {}
  for _, zone in ipairs(waters) do
    local center, hx, hz = zone.Center, zone.HalfX or zone.HalfXZ, zone.HalfZ or zone.HalfXZ
    if center ~= nil and finite(center.x) and finite(center.z) and finite(hx) and finite(hz)
        and math.abs(x - center.x) <= hx and math.abs(z - center.z) <= hz then
      return zone
    end
  end
  return nil
end

local function clamp_throw_landing(target, origin_pos, range)
  local p = read_vec3(target)
  if p == nil then return nil end
  local tx, ty, tz = p.x, p.y, p.z
  local origin = read_vec3(origin_pos)
  if origin ~= nil and finite(range) and range > 0 then
    local dx, dz = tx - origin.x, tz - origin.z
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist > range then
      local scale = range / dist
      tx, tz = origin.x + dx * scale, origin.z + dz * scale
    end
  end
  return { x = tx, y = ty, z = tz }
end

---@param self MainHudItemBarHandle
---@param index number
---@return boolean
function Behavior.is_explosive_slot(self, index)
  local state = self.ctx.store.item_bar:now()
  local slots = type(state) == "table" and type(state.slots) == "table" and state.slots or nil
  local entry = slots and slots[index] or nil
  local def = entry and GameCfg.Items.Definitions[entry.itemId] or nil
  return def ~= nil and def.Type == "爆炸物"
end

---@param self MainHudItemBarHandle
---@return table|nil, any
function Behavior.read_player_origin(self)
  local store = self.ctx.store
  local pos = store.position and store.position:now() or nil
  local character = store.local_character and store.local_character:now() or nil
  local services = services_of(self)
  if character == nil and services and type(services.local_character) == "function" then
    character = services.local_character()
  end
  if pos == nil and character ~= nil then
    local read_pos = (services and type(services.read_character_position) == "function")
      and services.read_character_position or ClientHostAdapter.read_character_position
    pos = read_pos(character)
  end
  return pos, character
end

---@param self MainHudItemBarHandle
---@param screen_pos any
---@return table|nil
function Behavior.resolve_landing_target(self, screen_pos)
  local services = services_of(self)
  local origin_pos, character = self:read_player_origin()
  local range = GameCfg.Ability.Throw.Range
  local aim_fn = self.resolve_aim_target
    or (services and services.resolve_aim_target)
    or ClientHostAdapter.resolve_aim_target
  local raw = (screen_pos ~= nil and type(aim_fn) == "function")
    and aim_fn(screen_pos, origin_pos and origin_pos.y or nil) or nil
  local valid = read_vec3(raw)
  local res
  if valid ~= nil then
    res = origin_pos ~= nil and clamp_throw_landing(valid, origin_pos, range) or valid
  elseif origin_pos ~= nil then
    local fallback_fn = self.resolve_fallback_throw_target
      or (services and services.resolve_fallback_throw_target)
      or ClientHostAdapter.resolve_fallback_throw_target
    local raw_fb = type(fallback_fn) == "function"
      and fallback_fn(origin_pos, range, character) or nil
    local fb = read_vec3(raw_fb)
    res = fb ~= nil and clamp_throw_landing(fb, origin_pos, range) or nil
  end
  if res ~= nil and (valid ~= nil or origin_pos ~= nil) then
    local zone = water_zone_at(res.x, res.z, services and services.zone_snapshot)
    if zone ~= nil and finite(zone.SurfaceY) then res.y = zone.SurfaceY end
  end
  return res
end

---@param self MainHudItemBarHandle
---@param screen_pos any
function Behavior.refresh_aim_target(self, screen_pos)
  local next_target = self:resolve_landing_target(screen_pos)
  local cur = self.aim_target:now()
  local eq = (cur == next_target)
    or (type(cur) == "table" and type(next_target) == "table"
      and cur.x == next_target.x and cur.y == next_target.y and cur.z == next_target.z)
  if not eq then self.aim_target:set(next_target) end
end

---@param self MainHudItemBarHandle
---@param index number
---@return boolean
function Behavior.consume_throw_click(self, index)
  local handled = self.throw_handled
  if handled ~= nil and handled.index == index and handled.valid then
    handled.valid = false
    return true
  end
  return false
end

---@param self MainHudItemBarHandle
---@param slot number
---@param target table|nil
function Behavior.emit_throw(self, slot, target)
  local services = services_of(self)
  if type(services) ~= "table" or type(services.send_weapon) ~= "function" then return end
  self.weapon_seq = self.weapon_seq + 1
  local payload = { action = "throw", slot = slot, seq = self.weapon_seq }
  if type(target) == "table" then payload.target = target end
  services.send_weapon(payload)
end

---@param self MainHudItemBarHandle
---@param press table
function Behavior.enter_throw_aim(self, press)
  press.aiming = true
  self.drag_source = nil
  self:refresh_aim_target(press.moved_pos)
  if type(self.on_aim_begin) == "function" then self.on_aim_begin(press.index) end
  self.aim_slot:set(press.index)
end

---@param self MainHudItemBarHandle
function Behavior.tick_press(self)
  local press = self.slot_press
  if press == nil or self.ctx.store.hud_visible:now() == false then self.press_active:set(false); return end
  local now = self:now_sec(); if now == nil then return end
  if not press.is_explosive then self:tick_detail_press(press, now); return end
  if self.backpack_open:now() == true or not self:is_explosive_slot(press.index) then
    self.press_active:set(false); return
  end
  if not press.aiming then
    if press.gesture:update(now) then self:enter_throw_aim(press) end
  else
    self:refresh_aim_target(press.moved_pos)
  end
end

---@param self MainHudItemBarHandle
---@param slot_index number
---@param moved any
function Behavior.handle_press_move(self, slot_index, moved)
  local press = self.slot_press
  if press == nil or press.index ~= slot_index or moved == nil then return end
  if not press.aiming then
    press.gesture:move(moved)
    if press.gesture.canceled then self.press_active:set(false) end
    return
  end
  press.moved_pos, press.pos, press.moved = moved, moved, true
  self:refresh_aim_target(moved)
end

---@param self MainHudItemBarHandle
---@param slot_index number
---@param ended any
---@return boolean handled
function Behavior.finish_aim_throw(self, slot_index, ended)
  local press = self.slot_press
  if press == nil or press.index ~= slot_index or not press.aiming then return false end
  self.slot_press = nil
  if press.moved_pos ~= nil and ended ~= nil
      and (ended.x ~= press.moved_pos.x or ended.y ~= press.moved_pos.y) then
    self:refresh_aim_target(ended)
  end
  local target = self.aim_target:now()
  clear_aim(self)
  self.throw_handled = { index = slot_index, valid = true }
  self.send_throw(slot_index, target)
  return true
end

---@param self MainHudItemBarHandle
---@param slot_index number
---@param ended any
function Behavior.apply_press_gesture(self, slot_index, ended)
  local press = self.slot_press
  if press == nil or press.index ~= slot_index then return end
  self.slot_press = nil
  local now = self:now_sec(); if now == nil then return end
  local res = press.gesture:finish(now, ended)
  if press.is_explosive and self:is_explosive_slot(slot_index) then
    if res == "tap" or res == "long" then
      self.throw_handled = { index = slot_index, valid = true }
      self.send_throw(slot_index, res == "long" and self:resolve_landing_target(press.moved_pos) or nil)
    end
  elseif res == "long" then
    self:open_slot_detail(slot_index, true)
  end
end

---@param self MainHudItemBarHandle
---@param hud_visible boolean
---@param bp_open boolean
function Behavior.refresh_aim_state(self, hud_visible, bp_open)
  if not hud_visible or bp_open then
    if not hud_visible then self.drag_source = nil end
    self.slot_press = nil
    if self.press_active:now() then self.press_active:set(false) end
    clear_aim(self)
  end
end

---@param self MainHudItemBarHandle
---@param ps table
---@param initial_target table|nil
---@return any
function Behavior.create_landing_indicator(self, ps, initial_target)
  local services = services_of(self)
  local valid_target = read_vec3(initial_target)
  if valid_target == nil and type(services) == "table" and type(services.zone_loaded) == "function" then
    return nil
  end
  local pos = {
    x = valid_target and valid_target.x or 0,
    y = (valid_target and valid_target.y or 0) + INDICATOR_Y_OFFSET,
    z = valid_target and valid_target.z or 0,
  }
  return Primitives.scene_node_at(ps, self.ctx, pos, "ThrowLandingIndicator")
end

local function landing_dot(ps, ctx, parent, name, size, color, opacity, z_order)
  Primitives.image(ps, ctx, {
    name = name, parent = parent, rect = Layout.rect(0, 0, size, size),
    image = Tokens.ASSET.CIRCLE, color = color, opacity = opacity, z_order = z_order,
  })
end

local function aim_label(ps, ctx, parent, name, rect, text, color, z_order)
  Primitives.label(ps, ctx, {
    name = name, parent = parent, rect = rect, text = text,
    font_size = Tokens.FONT_SIZE.BODY, bold = true, color = color,
    outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = z_order,
  })
end

---@param self MainHudItemBarHandle
---@param target table|nil
---@param current_zone_id string|nil
---@return boolean
function Behavior.is_landing_indicator_ready(self, target, current_zone_id)
  local services = services_of(self)
  local zone_loaded = type(services) == "table" and services.zone_loaded or nil
  if type(zone_loaded) ~= "function" then return true end
  local valid_target = read_vec3(target)
  if valid_target == nil then return false end
  local snap = zone_snapshot_of(self)
  local zones = type(snap) == "table" and type(snap.Zones) == "table" and snap.Zones or nil
  local cur_zone = (type(current_zone_id) == "string" and current_zone_id ~= "") and current_zone_id or nil
  if cur_zone == nil and zones ~= nil then
    local origin_pos = self:read_player_origin()
    cur_zone = resolve_zone_id(origin_pos, zones)
  end
  if cur_zone ~= nil and not query_zone_loaded(zone_loaded, cur_zone) then
    return false
  end
  local target_zone = zones ~= nil and resolve_zone_id(valid_target, zones) or nil
  if target_zone ~= nil and target_zone ~= cur_zone and not query_zone_loaded(zone_loaded, target_zone) then
    return false
  end
  return true
end

function Behavior.mount_aim_overlay(self, ps)
  if self.resolution == nil then return end
  local w, h, ctx = self.resolution.x, self.resolution.y, self.ctx
  local services = services_of(self)
  local has_zone_gate = type(services) == "table" and type(services.zone_loaded) == "function"
  local probe_rev = has_zone_gate and State.new("MainHudItemBarAim.probe_rev", 0) or nil
  local indicator_ready = ps:memo("ThrowLandingReady", function(ms)
    if probe_rev ~= nil then ms:d(probe_rev) end
    local target = ms:d(self.aim_target)
    local zone_id = ctx.store.zone_id ~= nil and ms:d(ctx.store.zone_id) or nil
    if ctx.store.position ~= nil then ms:d(ctx.store.position) end
    return self:is_landing_indicator_ready(target, zone_id)
  end)
  if probe_rev ~= nil and ctx.clock and ctx.clock.on_frame then
    ps:subscribe(ctx.clock.on_frame, function()
      local zone_id = ctx.store.zone_id ~= nil and ctx.store.zone_id:now() or nil
      local next_ready = self:is_landing_indicator_ready(self.aim_target:now(), zone_id)
      if next_ready ~= indicator_ready:now() then
        probe_rev:set(probe_rev:now() + 1)
      end
    end)
  end
  ps:phase("ThrowLandingIndicatorPhase", indicator_ready, function(ips)
    local indicator = self:create_landing_indicator(ips, self.aim_target:now())
    if indicator ~= nil then
      landing_dot(ips, ctx, indicator, "ThrowLandingRing", RING_SIZE, Tokens.COLOR.DANGER, 0.72, 1)
      landing_dot(ips, ctx, indicator, "ThrowLandingCenter", CENTER_SIZE, Tokens.COLOR.TEXT_GOLD, 0.95, 2)
      aim_label(ips, ctx, indicator, "ThrowLandingLabel", Layout.rect(0, 48, LABEL_W, LABEL_H),
        LANDING_LABEL_TEXT, Tokens.COLOR.TEXT_GOLD, 3)
    end
    ips:effect("ThrowLandingSync", function(es)
      local target = es:d(self.aim_target)
      if indicator ~= nil and target ~= nil then
        Primitives.safe_write(indicator, "Position", make_vec3(target.x, target.y + INDICATOR_Y_OFFSET, target.z))
        Primitives.safe_write(indicator, "Visible", true)
      end
    end)
  end)
  local cur_layout = self.layout_sig ~= nil and self.layout_sig:now() or nil
  local hint_rect = cur_layout and cur_layout.rects and cur_layout.rects.hint_secondary or nil
  local banner_rect = hint_rect ~= nil
    and Layout.rect(hint_rect.x, hint_rect.y, BANNER_W, BANNER_H)
    or Layout.top_center(w, h, 84, BANNER_W, BANNER_H)
  local banner = Primitives.capsule(ps, ctx, {
    name = "ThrowAimBanner", parent = ctx.root_node, rect = banner_rect,
    opacity = Tokens.OPACITY.HUD_SURFACE, z_order = Tokens.Z.HUD_POPUP_BG,
  })
  Primitives.tween_fade_in(banner, Tokens.OPACITY.HUD_SURFACE, Tokens.ANIM.FAST)
  aim_label(ps, ctx, ctx.root_node, "ThrowAimBannerLabel", banner_rect,
    AIM_HINT_TEXT, Tokens.COLOR.WHITE, Tokens.Z.HUD_POPUP_LABEL)
  self.notify(AIM_HINT_TEXT)
end

---@param self MainHudItemBarHandle
function Behavior.bind_press_phase(self)
  self.s:phase("ThrowPressPhase", self.press_active, function(ps)
    local clock = self.ctx.clock
    if clock and clock.on_frame then
      ps:subscribe(clock.on_frame, function() self:tick_press() end)
    end
  end)
end

---@param self MainHudItemBarHandle
function Behavior.bind_aim_phase(self)
  local aim_active = self.s:memo("ThrowAimActive", function(ms)
    return ViewUtil.overlay_active(ms, self.ctx.store, self.aim_slot, self.backpack_open)
  end)
  self.s:phase("ThrowAimPhase", aim_active, function(ps) self:mount_aim_overlay(ps) end)
end

MainHudItemBarAim.Behavior = Behavior

return MainHudItemBarAim
