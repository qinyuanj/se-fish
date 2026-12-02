-- 主 HUD 道具栏的爆炸物瞄准与投掷行为（归属 L2 client.views）：
-- 点按直投、长按实时在 3D 世界地面挂载落点指示器 ThrowLandingIndicator 与顶部提示胶囊。

local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local ViewUtil = require("client.views.view_util")

local MainHudItemBarAim = {}

local AIM_HINT_TEXT = "拖动调整落点，松开手指投掷"
local LANDING_LABEL_TEXT = "爆炸落点"
local BANNER_W, BANNER_H = 440, 48
local RING_SIZE, CENTER_SIZE = 144, 40
local LABEL_W, LABEL_H = 144, 36
local INDICATOR_Y_OFFSET = 0.15
local RAYCAST_MAX_DIST = 200

local Behavior = {}

local function make_vec3(x, y, z)
  return (Vector3 ~= nil and type(Vector3.New) == "function") and Vector3.New(x, y, z) or { x = x, y = y, z = z }
end

local function read_upper(v, has_z)
  if not EngineRead.is_object(v) then return nil end
  local ok, r = pcall(function() return { v.X, v.Y, has_z and v.Z or 0 } end)
  if not ok or type(r) ~= "table" then return nil end
  local x, y, z = r[1], r[2], r[3]
  if not (Number.is_finite_number(x) and Number.is_finite_number(y) and Number.is_finite_number(z)) then return nil end
  ---@cast x number
  ---@cast y number
  ---@cast z number
  return has_z and { x = x, y = y, z = z } or { x = x, y = y }
end

---@param v any
---@return { x: number, y: number }|nil
local function read_vec2(v)
  local x, y = ViewUtil.read_vec2(v)
  if x == nil then return read_upper(v, false) end
  ---@cast x number
  ---@cast y number
  return { x = x, y = y }
end

---@param v any
---@return { x: number, y: number, z: number }|nil
local function read_vec3(v)
  local x, y, z = ViewUtil.read_vec3(v)
  if x == nil then return read_upper(v, true) end
  ---@cast x number
  ---@cast y number
  ---@cast z number
  return { x = x, y = y, z = z }
end

local function water_zone_at(x, z)
  for _, zone in ipairs(GameCfg.Water and GameCfg.Water.Zones or {}) do
    local center = zone.Center
    local hx, hz = zone.HalfX or zone.HalfXZ, zone.HalfZ or zone.HalfXZ
    if center ~= nil and Number.is_finite_number(center.x) and Number.is_finite_number(center.z)
        and Number.is_finite_number(hx) and Number.is_finite_number(hz)
        and math.abs(x - center.x) <= hx and math.abs(z - center.z) <= hz then
      return zone
    end
  end
  return nil
end

---@param target any
---@param origin_pos any
---@param range number
---@return { x: number, y: number, z: number }|nil
local function clamp_throw_landing(target, origin_pos, range)
  local p = read_vec3(target)
  if p == nil then return nil end
  local tx, ty, tz = p.x, p.y, p.z
  local origin = read_vec3(origin_pos)
  if origin ~= nil and Number.is_finite_number(range) and range > 0 then
    local dx, dz = tx - origin.x, tz - origin.z
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist > range then
      local scale = range / dist
      tx, tz = origin.x + dx * scale, origin.z + dz * scale
    end
  end
  local zone = water_zone_at(tx, tz)
  if zone ~= nil and Number.is_finite_number(zone.SurfaceY) then ty = zone.SurfaceY end
  return { x = tx, y = ty, z = tz }
end

---@param ray any
---@param ground_y number|nil
---@return { x: number, y: number, z: number }|nil
local function raycast_target(ray, ground_y)
  if ray == nil then return nil end
  local ok, target = pcall(function()
    local origin, direction = ray.Origin, ray.Direction
    if origin == nil or direction == nil then return nil end
    local d = read_vec3(direction)
    ---@type any
    local physics = game ~= nil and game:GetService("PhysicsService") or nil
    if physics ~= nil and physics.Raycast and d ~= nil then
      local len = math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
      if Number.is_finite_number(len) and len > 1e-6 then
        local scale = RAYCAST_MAX_DIST / len
        local hit = physics:Raycast(origin, make_vec3(d.x * scale, d.y * scale, d.z * scale), nil) or nil
        local pos = hit ~= nil and read_vec3(hit.Position) or nil
        if pos ~= nil then return pos end
      end
    end
    if not Number.is_finite_number(ground_y) then return nil end
    ---@cast ground_y number
    local o = read_vec3(origin)
    if o == nil or d == nil or d.y >= -1e-4 then return nil end
    local t = (ground_y - o.y) / d.y
    if not Number.is_finite_number(t) or t <= 0 then return nil end
    return { x = o.x + d.x * t, y = ground_y, z = o.z + d.z * t }
  end) -- 宿主 PhysicsService 射线检测失败时安全回退
  return (ok and type(target) == "table") and read_vec3(target) or nil
end

---@param camera any
---@return any, any
local function read_live_camera_pose(camera)
  if camera == nil then return nil, nil end
  local ok, raw_pos, raw_dir = pcall(function()
    local live = camera.LiveCamera or camera.MainCamera
    if live == nil then return nil, nil end
    return live.Position, live.Rotation and live.Rotation:GetForward() or nil
  end)
  if not ok or read_vec3(raw_pos) == nil or read_vec3(raw_dir) == nil then return nil, nil end
  return raw_pos, raw_dir
end

---@param camera any
---@return { x: number, y: number }|nil
local function read_viewport_size(camera)
  local raw_pos, raw_dir = read_live_camera_pose(camera)
  local p, f = read_vec3(raw_pos), read_vec3(raw_dir)
  if p == nil or f == nil then return nil end
  local ok, sp = pcall(function()
    return camera:WorldToScreenPoint(make_vec3(p.x + f.x * 10, p.y + f.y * 10, p.z + f.z * 10))
  end)
  local center = ok and read_vec2(sp) or nil
  if center == nil or center.x <= 0 or center.y <= 0 then return nil end
  return { x = center.x * 2, y = center.y * 2 }
end

---@return { x: number, y: number }|nil
local function read_eui_size()
  local ok, size = pcall(function()
    local game_ui = rawget(_G, "GameUI")
    local root = (type(game_ui) == "table" and type(game_ui.get_ui_root) == "function")
      and game_ui:get_ui_root() or nil
    if root == nil and game ~= nil then
      ---@type any
      local players = game:GetService("Players")
      local lp = players and players.LocalPlayer or nil
      local pg = lp and lp.PlayerGui or nil
      local mgr = pg and pg.EuiManager or nil
      root = mgr and mgr:GetRootNode() or nil
    end
    return root and root.Size or nil
  end)
  local sz = ok and read_vec2(size) or nil
  if sz == nil or sz.x <= 0 or sz.y <= 0 then return nil end
  return sz
end

---@param origin { x: number, y: number, z: number }
---@param direction any
---@param range number
---@return { x: number, y: number, z: number }|nil
local function landing_from_horizontal_direction(origin, direction, range)
  local dir = read_vec3(direction)
  if dir == nil then return nil end
  local hlen = math.sqrt(dir.x * dir.x + dir.z * dir.z)
  if not Number.is_finite_number(hlen) or hlen < 1e-6 then return nil end
  return clamp_throw_landing({
    x = origin.x + (dir.x / hlen) * range, y = origin.y, z = origin.z + (dir.z / hlen) * range,
  }, origin, range)
end

---@param origin_pos any
---@param character any
---@param range number
---@return { x: number, y: number, z: number }|nil
local function fallback_throw_target(origin_pos, character, range)
  local origin = read_vec3(origin_pos)
  if origin == nil then return nil end
  local ok_cam, cam_ray = pcall(function()
    ---@type any
    local camera = game ~= nil and game:GetService("CameraService") or nil
    if camera == nil then return nil end
    local live_pos, live_dir = read_live_camera_pose(camera)
    if live_pos ~= nil and live_dir ~= nil then return { Origin = live_pos, Direction = live_dir } end
    return camera:ViewportPointToRay(0.5, 0.5)
  end)
  if ok_cam and cam_ray ~= nil then
    local hit = raycast_target(cam_ray, origin.y)
    if hit ~= nil then return clamp_throw_landing(hit, origin, range) end
    local from_ray = landing_from_horizontal_direction(origin, cam_ray.Direction, range)
    if from_ray ~= nil then return from_ray end
  end
  local ok_fwd, raw_fwd = pcall(function() -- 角色朝向不可读时安全回退 nil
    return character and character.Rotation and character.Rotation:GetForward() or nil
  end)
  return landing_from_horizontal_direction(origin, ok_fwd and read_vec3(raw_fwd) or nil, range)
end

function MainHudItemBarAim.default_resolve_aim_target(pos, ground_y)
  local p = read_vec2(pos)
  if p == nil then return nil end
  local ok_ray, ray = pcall(function() -- 宿主 CameraService 未就绪或射线转换失败时安全回退
    ---@type any
    local camera = game ~= nil and game:GetService("CameraService") or nil
    if camera == nil then return nil end
    local x_px, y_px = p.x, p.y
    local vp, eui = read_viewport_size(camera), read_eui_size()
    if vp ~= nil and eui ~= nil then
      x_px = p.x * (vp.x / eui.x)
      y_px = (eui.y - p.y) * (vp.y / eui.y)
    end
    return camera:ScreenPointToRay(x_px, y_px, 0)
  end)
  if not ok_ray or ray == nil then return nil end
  return raycast_target(ray, ground_y)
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
  if character == nil and self.ctx.services and type(self.ctx.services.local_character) == "function" then
    character = self.ctx.services.local_character()
  end
  if pos == nil and character ~= nil then
    local ok, raw = pcall(function() return character.Position end) -- 角色对象可能已销毁
    pos = (ok and raw ~= nil) and read_vec3(raw) or nil
  end
  return pos, character
end

---@param self MainHudItemBarHandle
---@param screen_pos any
---@return table|nil
function Behavior.resolve_landing_target(self, screen_pos)
  local origin_pos, character = self:read_player_origin()
  local range = GameCfg.Ability.Throw.Range
  local raw = (screen_pos ~= nil and type(self.resolve_aim_target) == "function")
    and self.resolve_aim_target(screen_pos, origin_pos and origin_pos.y or nil) or nil
  local valid = read_vec3(raw)
  if valid ~= nil then
    return origin_pos ~= nil and clamp_throw_landing(valid, origin_pos, range) or valid
  end
  return origin_pos ~= nil and fallback_throw_target(origin_pos, character, range) or nil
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
  local services = type(self.ctx) == "table" and self.ctx.services or nil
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
  self.aim_slot:set(nil)
  self.aim_target:set(nil)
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
    if self.aim_slot:now() ~= nil then self.aim_slot:set(nil) end
    if self.aim_target:now() ~= nil then self.aim_target:set(nil) end
  end
end

---@param self MainHudItemBarHandle
---@param ps table
---@param initial_target table|nil
---@return any
function Behavior.create_landing_indicator(self, ps, initial_target)
  local pos = {
    x = initial_target and initial_target.x or 0,
    y = (initial_target and initial_target.y or 0) + INDICATOR_Y_OFFSET,
    z = initial_target and initial_target.z or 0,
  }
  return Primitives.scene_node_at(ps, self.ctx, pos, "ThrowLandingIndicator")
end

function Behavior.mount_aim_overlay(self, ps)
  if self.resolution == nil then return end
  local w, h, ctx = self.resolution.x, self.resolution.y, self.ctx
  local indicator = self:create_landing_indicator(ps, self.aim_target:now())
  if indicator ~= nil then
    Primitives.image(ps, ctx, {
      name = "ThrowLandingRing", parent = indicator, rect = Layout.rect(0, 0, RING_SIZE, RING_SIZE),
      image = Tokens.ASSET.CIRCLE, color = Tokens.COLOR.DANGER, opacity = 0.72, z_order = 1,
    })
    Primitives.image(ps, ctx, {
      name = "ThrowLandingCenter", parent = indicator, rect = Layout.rect(0, 0, CENTER_SIZE, CENTER_SIZE),
      image = Tokens.ASSET.CIRCLE, color = Tokens.COLOR.TEXT_GOLD, opacity = 0.95, z_order = 2,
    })
    Primitives.label(ps, ctx, {
      name = "ThrowLandingLabel", parent = indicator, rect = Layout.rect(0, 48, LABEL_W, LABEL_H),
      text = LANDING_LABEL_TEXT, font_size = Tokens.FONT_SIZE.BODY, bold = true,
      color = Tokens.COLOR.TEXT_GOLD, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = 3,
    })
  end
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
  Primitives.label(ps, ctx, {
    name = "ThrowAimBannerLabel", parent = ctx.root_node, rect = banner_rect,
    text = AIM_HINT_TEXT, font_size = Tokens.FONT_SIZE.BODY, bold = true,
    color = Tokens.COLOR.WHITE, outline = true, outline_color = Tokens.COLOR.OUTLINE_DARK, z_order = Tokens.Z.HUD_POPUP_LABEL,
  })
  ps:effect("ThrowLandingSync", function(es)
    local target = es:d(self.aim_target)
    if indicator ~= nil and target ~= nil then
      Primitives.safe_write(indicator, "Position", make_vec3(target.x, target.y + INDICATOR_Y_OFFSET, target.z))
      Primitives.safe_write(indicator, "Visible", true)
    end
  end)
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
