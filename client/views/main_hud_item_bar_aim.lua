-- 主 HUD 道具栏的爆炸物瞄准与投掷行为（归属 L2 client.views）：
-- 点按直投、长按实时在 3D 世界地面挂载落点指示器 ThrowLandingIndicator 与顶部提示胶囊，
-- 按住拖动按 GameCfg.Ability.Throw.Range 钳制且贴合水面，松手按锁定落点投出并对称销毁。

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

local Behavior = {}

local function make_vec3(x, y, z)
  if Vector3 ~= nil and type(Vector3.New) == "function" then
    return Vector3.New(x, y, z)
  end
  return { x = x, y = y, z = z }
end

---@param v any
---@return { x: number, y: number, z: number }|nil
local function read_vec3(v)
  local x, y, z = ViewUtil.read_vec3(v)
  if x == nil then return nil end
  ---@cast x number
  ---@cast y number
  ---@cast z number
  return { x = x, y = y, z = z }
end

local function target_equals(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  return a.x == b.x and a.y == b.y and a.z == b.z
end

local function zone_bounds(zone)
  local center = zone.Center
  local hx = zone.HalfX or zone.HalfXZ
  local hz = zone.HalfZ or zone.HalfXZ
  if center == nil or not Number.is_finite_number(center.x) or not Number.is_finite_number(center.z)
    or not Number.is_finite_number(hx) or not Number.is_finite_number(hz) then
    return nil
  end
  return center, hx, hz
end

local function zone_contains_xz(zone, x, z)
  local center, hx, hz = zone_bounds(zone)
  if center == nil then return false end
  return math.abs(x - center.x) <= hx and math.abs(z - center.z) <= hz
end

local function water_zone_at(x, z)
  local zones = GameCfg.Water and GameCfg.Water.Zones or {}
  for _, zone in ipairs(zones) do
    if zone_contains_xz(zone, x, z) then return zone end
  end
  return nil
end

--- 按投掷最大射程钳制水平落点并贴合水区水面高度（与服务端 PlayerWeapon.resolve_landing 同口径）。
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
      tx = origin.x + dx * scale
      tz = origin.z + dz * scale
    end
  end
  local zone = water_zone_at(tx, tz)
  if zone ~= nil and Number.is_finite_number(zone.SurfaceY) then
    ty = zone.SurfaceY
  end
  return { x = tx, y = ty, z = tz }
end

local function ground_plane_hit(origin, direction, ground_y)
  if not Number.is_finite_number(ground_y) then return nil end
  local o, d = read_vec3(origin), read_vec3(direction)
  if o == nil or d == nil or d.y >= -1e-4 then return nil end
  local t = (ground_y - o.y) / d.y
  if not Number.is_finite_number(t) or t <= 0 then return nil end
  return { x = o.x + d.x * t, y = ground_y, z = o.z + d.z * t }
end

---@param physics any
---@param origin any
---@param direction any
---@return { x: number, y: number, z: number }|nil
local function cast_physics_hit(physics, origin, direction)
  if physics == nil or not physics.Raycast then return nil end
  local hit = physics:Raycast(origin, direction, nil) or nil
  if hit == nil then return nil end
  return read_vec3(hit.Position) or nil
end

---@param ray any
---@param ground_y number|nil
---@return { x: number, y: number, z: number }|nil
local function physics_hit_position(ray, ground_y)
  local origin, direction = ray.Origin, ray.Direction
  if origin == nil or direction == nil then return nil end
  ---@type any 宿主 PhysicsService 不在引擎存根里，按 any 标注
  local physics = game ~= nil and game:GetService("PhysicsService") or nil
  local p = cast_physics_hit(physics, origin, direction)
  if p ~= nil then return p end
  return ground_plane_hit(origin, direction, ground_y)
end

---@param ray any
---@param ground_y number|nil
---@return { x: number, y: number, z: number }|nil
local function raycast_target(ray, ground_y)
  if ray == nil then return nil end
  local ok, target = pcall(physics_hit_position, ray, ground_y) -- 宿主 PhysicsService 射线检测失败时安全回退
  if not ok or type(target) ~= "table" then return nil end
  return read_vec3(target)
end

---@return any|nil 相机中心射线；相机未就绪或读取抛错时返回 nil。
local function read_center_camera_ray()
  local ok, ray = pcall(function()
    ---@type any
    local camera = game ~= nil and game:GetService("CameraService") or nil
    return camera and camera:ViewportPointToRay(0.5, 0.5) or nil
  end)
  if not ok then return nil end
  return ray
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
    x = origin.x + (dir.x / hlen) * range,
    y = origin.y,
    z = origin.z + (dir.z / hlen) * range,
  }, origin, range)
end

---@param character any
---@return { x: number, y: number, z: number }|nil
local function read_character_forward(character)
  local ok, raw = pcall(function() -- 角色朝向不可读时安全回退 nil
    return character and character.Rotation and character.Rotation:GetForward() or nil
  end)
  if not ok then return nil end
  return read_vec3(raw)
end

---@param origin_pos any
---@param character any
---@param range number
---@return { x: number, y: number, z: number }|nil
local function fallback_throw_target(origin_pos, character, range)
  local origin = read_vec3(origin_pos)
  if origin == nil then return nil end
  local cam_ray = read_center_camera_ray()
  if cam_ray ~= nil then
    local hit = raycast_target(cam_ray, origin.y)
    if hit ~= nil then
      return clamp_throw_landing(hit, origin, range)
    end
    local from_ray = landing_from_horizontal_direction(origin, cam_ray.Direction, range)
    if from_ray ~= nil then return from_ray end
  end
  local forward = read_character_forward(character)
  return landing_from_horizontal_direction(origin, forward, range)
end

function MainHudItemBarAim.default_resolve_aim_target(pos, ground_y)
  if pos == nil then
    return nil
  end
  local ok_ray, ray = pcall(function() -- 宿主 CameraService 未就绪或射线转换失败时安全回退无目标直投
    ---@type any 宿主 CameraService 不在引擎存根里，按 any 标注
    local camera = game ~= nil and game:GetService("CameraService") or nil
    return camera and camera:ScreenPointToRay(pos.x, pos.y, GameCfg.Ability.Throw.Range * 2) or nil
  end)
  if not ok_ray or ray == nil then
    return nil
  end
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

local function resolve_character(self, store)
  local character = store.local_character and store.local_character:now() or nil
  if character == nil and self.ctx.services and type(self.ctx.services.local_character) == "function" then
    character = self.ctx.services.local_character()
  end
  return character
end

local function read_character_position(character)
  if character == nil then return nil end
  local ok, raw = pcall(function() return character.Position end) -- 角色对象可能已销毁
  if not ok or raw == nil then return nil end
  return read_vec3(raw)
end

---@param self MainHudItemBarHandle
---@return table|nil, any
function Behavior.read_player_origin(self)
  local store = self.ctx.store
  local pos = store.position and store.position:now() or nil
  local character = resolve_character(self, store)
  if pos == nil and character ~= nil then
    pos = read_character_position(character)
  end
  return pos, character
end

--- 综合触摸坐标射线、相机中心射线/角色前方与射程钳制，返回与服务端 resolve_landing 同口径的落点。
---@param self MainHudItemBarHandle
---@param screen_pos any
---@return table|nil
function Behavior.resolve_landing_target(self, screen_pos)
  local origin_pos, character = self:read_player_origin()
  local range = GameCfg.Ability.Throw.Range
  local ground_y = origin_pos and origin_pos.y or nil
  local raw = nil
  if screen_pos ~= nil and type(self.resolve_aim_target) == "function" then
    raw = self.resolve_aim_target(screen_pos, ground_y)
  end
  local valid = read_vec3(raw)
  if valid ~= nil then
    if origin_pos ~= nil then
      return clamp_throw_landing(valid, origin_pos, range)
    end
    return valid
  end
  if origin_pos ~= nil then
    return fallback_throw_target(origin_pos, character, range)
  end
  return nil
end

--- 刷新当前瞄准锁定的落点状态（相同坐标跳过写入避免无谓重绘）。
---@param self MainHudItemBarHandle
---@param screen_pos any
function Behavior.refresh_aim_target(self, screen_pos)
  local next_target = self:resolve_landing_target(screen_pos)
  if not target_equals(self.aim_target:now(), next_target) then
    self.aim_target:set(next_target)
  end
end

--- 点按直投或松手直投后紧跟的 OnClicked 只吞一次，避免同一次操作再发 SelectSlot。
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

--- 默认投掷上行：带单调序号，目标可选。
---@param self MainHudItemBarHandle
---@param slot number
---@param target table|nil
function Behavior.emit_throw(self, slot, target)
  local services = type(self.ctx) == "table" and self.ctx.services or nil
  if type(services) ~= "table" or type(services.send_weapon) ~= "function" then
    return
  end
  self.weapon_seq = self.weapon_seq + 1
  local payload = { action = "throw", slot = slot, seq = self.weapon_seq }
  if type(target) == "table" then
    payload.target = target
  end
  services.send_weapon(payload)
end

--- 进入长按实时落点瞄准态（由按压帧监听在达到 LongPressSec 时触发）。
---@param self MainHudItemBarHandle
---@param press table
function Behavior.enter_throw_aim(self, press)
  press.aiming = true
  self.drag_source = nil
  self:refresh_aim_target(press.pos)
  if type(self.on_aim_begin) == "function" then
    self.on_aim_begin(press.index)
  end
  self.aim_slot:set(press.index)
end

--- 按压期逐帧推进：达到长按阈值立即开启地面落点指示；已在瞄准态则每帧刷新落点。
---@param self MainHudItemBarHandle
function Behavior.tick_press(self)
  local press = self.slot_press
  if press == nil or self.ctx.store.hud_visible:now() == false or self.backpack_open:now() == true then
    self.press_active:set(false)
    return
  end
  if not self:is_explosive_slot(press.index) then
    self.press_active:set(false)
    return
  end
  local now = self:now_sec()
  if now == nil then return end
  if not press.aiming then
    if press.gesture:update(now) then
      self:enter_throw_aim(press)
    end
  else
    self:refresh_aim_target(press.pos)
  end
end

--- 触摸拖动：未进长按态前按手势容差判定（避免干扰拖拽换格）；已进长按态则实时更新落点指示。
---@param self MainHudItemBarHandle
---@param slot_index number
---@param moved any
function Behavior.handle_press_move(self, slot_index, moved)
  local press = self.slot_press
  if press == nil or press.index ~= slot_index or moved == nil then
    return
  end
  if not press.aiming then
    press.gesture:move(moved)
    if press.gesture.canceled then
      self.press_active:set(false)
    end
    return
  end
  press.pos = moved
  press.moved = true
  self:refresh_aim_target(moved)
end

--- 抬起时若正处于长按瞄准态，直接按当前地面指示器锁定坐标投掷并销毁指示器。
---@param self MainHudItemBarHandle
---@param slot_index number
---@param ended any
---@return boolean handled
function Behavior.finish_aim_throw(self, slot_index, ended)
  local press = self.slot_press
  if press == nil or press.index ~= slot_index or not press.aiming then
    return false
  end
  self.slot_press = nil
  if ended ~= nil and (press.pos == nil or ended.x ~= press.pos.x or ended.y ~= press.pos.y) then
    self:refresh_aim_target(ended)
  end
  local target = self.aim_target:now()
  self.aim_slot:set(nil)
  self.aim_target:set(nil)
  self.throw_handled = { index = slot_index, valid = true }
  self.send_throw(slot_index, target)
  return true
end

--- 爆炸物点按 / 兜底长按手势判定：短按直投（target = nil），未经过帧回调的长按兜底直投。
---@param self MainHudItemBarHandle
---@param slot_index number
---@param ended any
function Behavior.apply_press_gesture(self, slot_index, ended)
  local press = self.slot_press
  if press == nil or press.index ~= slot_index then
    return
  end
  self.slot_press = nil
  if not self:is_explosive_slot(slot_index) then
    return
  end
  local now = self:now_sec()
  if now == nil then return end
  local result = press.gesture:finish(now, ended)
  if result == "tap" then
    self.throw_handled = { index = slot_index, valid = true }
    self.send_throw(slot_index, nil)
  elseif result == "long" then
    self.throw_handled = { index = slot_index, valid = true }
    local target = self:resolve_landing_target(ended or press.pos)
    self.send_throw(slot_index, target)
  end
end

--- 关屏或展开背包时收掉拖拽 / 按压 / 瞄准态，避免越界手势与地面指示器残留。
---@param self MainHudItemBarHandle
---@param hud_visible boolean
---@param bp_open boolean
function Behavior.refresh_aim_state(self, hud_visible, bp_open)
  if not hud_visible or bp_open then
    if not hud_visible then
      self.drag_source = nil
    end
    self.slot_press = nil
    if self.press_active:now() then
      self.press_active:set(false)
    end
    if self.aim_slot:now() ~= nil then
      self.aim_slot:set(nil)
    end
    if self.aim_target:now() ~= nil then
      self.aim_target:set(nil)
    end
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

local function aim_banner_rect(self, w, h)
  local cur_layout = self.layout_sig ~= nil and self.layout_sig:now() or nil
  local hint_rect = cur_layout and cur_layout.rects and cur_layout.rects.hint_secondary or nil
  if hint_rect ~= nil then
    return Layout.rect(hint_rect.x, hint_rect.y, BANNER_W, BANNER_H)
  end
  return Layout.top_center(w, h, 84, BANNER_W, BANNER_H)
end

local function mount_landing_indicator(self, ps, indicator)
  if indicator == nil then return end
  local ctx = self.ctx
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

function Behavior.mount_aim_overlay(self, ps)
  if self.resolution == nil then return end
  local w, h, ctx = self.resolution.x, self.resolution.y, self.ctx
  local indicator = self:create_landing_indicator(ps, self.aim_target:now())
  mount_landing_indicator(self, ps, indicator)
  local banner_rect = aim_banner_rect(self, w, h)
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
      ps:subscribe(clock.on_frame, function()
        self:tick_press()
      end)
    end
  end)
end

---@param self MainHudItemBarHandle
function Behavior.bind_aim_phase(self)
  local aim_active = self.s:memo("ThrowAimActive", function(ms)
    return ViewUtil.overlay_active(ms, self.ctx.store, self.aim_slot, self.backpack_open)
  end)
  self.s:phase("ThrowAimPhase", aim_active, function(ps)
    self:mount_aim_overlay(ps)
  end)
end

MainHudItemBarAim.Behavior = Behavior

return MainHudItemBarAim
