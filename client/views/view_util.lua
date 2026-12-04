local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local Tokens = require("client.ui.tokens")

local ViewUtil = {}

ViewUtil.is_finite_number = Number.is_finite_number
ViewUtil.write_field = EngineRead.write_field

function ViewUtil.is_record(value)
  return EngineRead.is_object(value)
end

function ViewUtil.read_vec2(value)
  local ok, vec = EngineRead.read_vec2(value, "ViewUtil.read_vec2")
  if ok and vec ~= nil then return vec.x, vec.y end
  return nil
end

function ViewUtil.read_vec3(value)
  local ok, vec = EngineRead.read_vec3(value, "ViewUtil.read_vec3")
  if ok and vec ~= nil then return vec.x, vec.y, vec.z end
  return nil
end

local function squared_distance(a, b, with_y)
  local ax, ay, az = ViewUtil.read_vec3(a)
  local bx, by, bz = ViewUtil.read_vec3(b)
  if ax == nil or bx == nil then return nil end
  local dx, dz = ax - bx, az - bz
  if not with_y then return dx * dx + dz * dz end
  local dy = ay - by
  return dx * dx + dy * dy + dz * dz
end

function ViewUtil.distance_sq_xz(a, b) return squared_distance(a, b, false) end
function ViewUtil.distance_sq_xyz(a, b) return squared_distance(a, b, true) end

local function valid_resolution(raw)
  local x, y = ViewUtil.read_vec2(raw)
  if x ~= nil and y ~= nil and x > 0 and y > 0 then return { x = x, y = y } end
  return nil
end

local function try_read_res(label, fn)
  local ok, raw = pcall(fn)
  if ok then return valid_resolution(raw) end
  print("[ViewUtil] 读取分辨率失败", label, tostring(raw))
  return nil
end

local function read_host_resolution_raw()
  local ok_p, players, reason_p = EngineRead.get_service("Players", "ViewUtil.get_resolution")
  if not ok_p then return false, reason_p end
  local cur = players
  for _, field in ipairs({ "LocalPlayer", "PlayerGui", "EuiManager" }) do
    local ok_f, next_obj, reason_f = EngineRead.read_field(cur, field, "ViewUtil.get_resolution")
    if not ok_f then return reason_f == "missing", reason_f end
    cur = next_obj
  end
  local ok_raw, raw, reason_raw = EngineRead.call_method(cur, "GetDeviceResolution", "ViewUtil.get_resolution")
  if not ok_raw then return reason_raw == "missing", reason_raw end
  return true, raw
end

--- 设备分辨率：options → services（get_device_resolution / resolution）→ 宿主 EUI 依次回退。
---@param ctx table|nil
---@param options table|nil
---@return table|nil
function ViewUtil.get_resolution(ctx, options)
  if type(options) == "table" and type(options.get_resolution) == "function" then
    local res = try_read_res("options.get_resolution", options.get_resolution)
    if res ~= nil then return res end
  end
  local services = type(ctx) == "table" and ctx.services or nil
  if type(services) == "table" then
    if type(services.get_device_resolution) == "function" then
      local res = try_read_res("services.get_device_resolution", services.get_device_resolution)
      if res ~= nil then return res end
    end
    local fallback_res = services.resolution
    local res = type(fallback_res) == "function"
      and try_read_res("services.resolution", fallback_res)
      or valid_resolution(fallback_res)
    if res ~= nil then return res end
  end
  if game ~= nil then
    local ok, raw_or_reason = read_host_resolution_raw()
    if not ok then
      print("[ViewUtil] 读取宿主 EUI 分辨率失败", tostring(raw_or_reason))
    else
      local res = valid_resolution(raw_or_reason)
      if res ~= nil then return res end
    end
  end
  print("[ViewUtil] 未获取到有效设备分辨率，返回 nil")
  return nil
end

function ViewUtil.wrap_text(text, columns)
  local limit = math.max(1, math.floor(tonumber(columns) or 1))
  local out, count = {}, 0
  for character in tostring(text):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    if character == "\n" then
      out[#out + 1] = character
      count = 0
    else
      if count >= limit then
        out[#out + 1] = "\n"
        count = 0
      end
      out[#out + 1] = character
      count = count + 1
    end
  end
  return table.concat(out)
end

function ViewUtil.notify(ctx, text)
  if text == nil or text == "" then return end
  local fn = type(ctx) == "table" and ctx.services and ctx.services.notify or nil
  if type(fn) == "function" then fn(text) end
end

function ViewUtil.vec2(x, y) return Tokens.vec2(x, y) end
function ViewUtil.color(rgba) return Tokens.color(rgba) end

function ViewUtil.create_anchor_scene_node(scope, ctx, entry, height, kind, fallback_name)
  local services = type(ctx) == "table" and ctx.services or nil
  local create_scene = services and (services.create_anchor_scene_node or services.create_scene_node)
  local node = type(create_scene) == "function"
    and ctx.own_node(scope, create_scene(entry, height, kind))
    or ctx.create_node(scope, "EUIImage", { Name = fallback_name, Visible = true })
  local ok_name, existing_name = EngineRead.read_field(node, "Name", "ViewUtil.create_anchor_scene_node")
  if node ~= nil and (not ok_name or existing_name == nil) then
    EngineRead.write_field(node, "Name", fallback_name, "ViewUtil.create_anchor_scene_node")
  end
  return node
end

--- 解析注入时钟：override_now → ctx.services.now → ctx.clock.now，都缺时抛错。
---@param ctx table|nil
---@param label string|nil 报错前缀
---@param override_now function|nil
---@return function
function ViewUtil.resolve_clock(ctx, label, override_now)
  if type(override_now) == "function" then return override_now end
  if type(ctx) == "table" then
    for _, src in ipairs({ ctx.services, ctx.clock }) do
      if type(src) == "table" and type(src.now) == "function" then return src.now end
    end
  end
  error("[" .. tostring(label or "ViewUtil") .. "] 缺少注入时钟（services.now 或 ctx.clock.now）", 3)
end

function ViewUtil.read_now(clock_now, label)
  local ok, value = pcall(clock_now)
  if ok and Number.is_finite_number(value) then return value end
  print("[" .. tostring(label or "ViewUtil") .. "] 读取时钟失败", tostring(value))
  return nil
end

---@param item_bar table|nil
---@param strict_finite boolean
---@return number
function ViewUtil.item_bar_slots(item_bar, strict_finite)
  local raw = type(item_bar) == "table" and item_bar.slotCount or nil
  local valid = strict_finite and Number.is_finite_number(raw) or type(raw) == "number"
  return valid and raw or GameCfg.Items.ItemBarSlots
end

---@param value any
---@return table|nil
function ViewUtil.read_xy(value)
  if not EngineRead.is_object(value) then return nil end
  local ok, x, y = pcall(function() return value.x, value.y end) -- 兼容 Vector2/FVector2 坐标读取
  if not (ok and Number.is_finite_number(x) and Number.is_finite_number(y)) then
    ok, x, y = pcall(function() return value.X, value.Y end)
  end
  if ok and Number.is_finite_number(x) and Number.is_finite_number(y) then return { x = x, y = y } end
  return nil
end

---@param touch table|userdata
---@param field string
---@return table|nil
function ViewUtil.read_touch_xy(touch, field)
  if not EngineRead.is_object(touch) then return nil end
  local ok, pos = pcall(function() return touch[field] end) -- 兼容引擎 Touch 对象字段读取
  return ok and ViewUtil.read_xy(pos) or nil
end

---@param scope table EffectBuilder
---@param ctx table RootView 上下文
---@param kind string
---@param parent table|userdata
---@param name string
---@param x number
---@param y number
---@param width number
---@param height number
---@param props table|nil
---@return table node
function ViewUtil.create_at(scope, ctx, kind, parent, name, x, y, width, height, props)
  props = props or {}
  props.Parent, props.Name = parent, name
  props.Position, props.Size = Vector2.New(x, y), Vector2.New(width, height)
  local node = ctx.create_node(scope, kind, props)
  node.TouchEnabled, node.SwallowTouchEnabled = (kind == "EUIButton"), false
  return node
end

---@param name string
---@param mount fun(scope: table, ctx: table, options: table|nil)
---@param options table|nil
---@return table spec
function ViewUtil.hud_spec(name, mount, options)
  return { name = name, mount = function(scope, ctx) mount(scope, ctx, options) end }
end

--- 归一化「当前手持武器」：先认 held.kind == "weapon" 且库存 > 0，再退到 selectedWeapon。
---@param state any ItemBar / 装备状态快照
---@return string|nil
function ViewUtil.equipped_weapon(state)
  if type(state) ~= "table" then return nil end
  local weapons = type(state.weapons) == "table" and state.weapons or {}
  local held = state.held
  if type(held) == "table" and held.kind == "weapon" and (weapons[held.id] or 0) > 0 then
    return held.id
  end
  local selected = state.selectedWeapon
  if selected ~= nil and (weapons[selected] or 0) > 0 then return selected end
  return nil
end

--- 增量同步一个 Dock 项：已有则更新其 Spoke State，否则建 State 与 Effect 并挂接 Dock。
---@param spoke table Spoke API（由调用方传入以维持既有模块依赖边界）
---@param dock table Spoke dock
---@param entries table key -> { state: table, ... }
---@param seen table 本轮出现过的 key 集合
---@param key string
---@param state_label string
---@param effect_label string
---@param data any
---@param mount_fn fun(cs: table, item_state: table)
---@param extra table|nil 新建 entry 时合并的额外字段（如 index）
function ViewUtil.sync_dock_entry(spoke, dock, entries, seen, key, state_label, effect_label, data, mount_fn, extra)
  seen[key] = true
  local existing = entries[key]
  if existing ~= nil then
    existing.state:set(data)
    return
  end
  local item_state = spoke.State.new(state_label, data)
  local entry = { state = item_state }
  if extra then
    for k, v in pairs(extra) do entry[k] = v end
  end
  entries[key] = entry
  dock:call(key, spoke.Effect.new(effect_label, function(cs)
    mount_fn(cs, item_state)
  end))
end

---@param entries table key -> 记录
---@param seen table 本轮出现过的 key 集合
---@param dock table 具备 drop(key) 的 Spoke dock
function ViewUtil.drop_stale_keys(entries, seen, dock)
  local to_drop = {}
  for key in pairs(entries) do
    if not seen[key] then to_drop[#to_drop + 1] = key end
  end
  table.sort(to_drop)
  for _, key in ipairs(to_drop) do
    entries[key] = nil
    dock:drop(key)
  end
end

---@param self table 视图句柄（格位记录取自 self.slot_entries）
---@param seen table 本轮出现过的 key 集合
---@param rects table index -> 命中矩形
function ViewUtil.drop_stale_slots(self, seen, rects)
  local to_drop = {}
  for dock_key, entry in pairs(self.slot_entries) do
    if not seen[dock_key] then to_drop[#to_drop + 1] = { key = dock_key, index = entry.index } end
  end
  table.sort(to_drop, function(a, b) return a.key < b.key end)
  for _, item in ipairs(to_drop) do
    self.slot_entries[item.key] = nil
    rects[item.index] = nil
    self.slot_dock:drop(item.key)
  end
end

---@param pos any 触摸坐标
---@param rects table index -> { x, y, hw, hh }
---@param container any 命中后返回的容器 id
---@return table|nil
function ViewUtil.slot_hit(pos, rects, container)
  for index, rect in pairs(rects or {}) do
    if math.abs(pos.x - rect.x) <= rect.hw and math.abs(pos.y - rect.y) <= rect.hh then
      return { container = container, index = index }
    end
  end
  return nil
end

---@param self table 视图句柄
---@param pos any
---@return table|nil
function ViewUtil.slot_at_position(self, pos)
  if pos == nil or self.ctx.store.hud_visible:now() == false then return nil end
  local own = self:resolve_own_slot(pos)
  if own ~= nil then return own end
  if type(self.resolve_drop_target) == "function" then return self.resolve_drop_target(pos) end
  return nil
end

---@param self table 视图句柄
function ViewUtil.register_drop_resolver(self)
  if type(self.on_drop_resolver) == "function" then self.on_drop_resolver(self.resolve_own_slot_fn) end
end

---@param ms table memo scope
---@param store table ClientStore
---@param active any 浮层自己的活跃信号
---@param backpack_open any 背包开关信号
---@return boolean
function ViewUtil.overlay_active(ms, store, active, backpack_open)
  return ms:d(store.hud_visible) ~= false and ms:d(active) ~= nil and not ms:d(backpack_open)
end

---@param self table 视图句柄
function ViewUtil.revoke_drop_resolver(self)
  if type(self.on_drop_resolver) == "function" then self.on_drop_resolver(nil) end
end

---@param target table 句柄
---@param source table 行为方法表
---@return table
function ViewUtil.merge_methods(target, source)
  for name, method in pairs(source) do target[name] = method end
  return target
end

---@param scope table EffectBuilder
---@param ctx table RootView 上下文
---@param behavior table 行为方法表
---@param fields table 句柄初始业务字段
---@param effect_spec { name: string, method: string }
---@return table handle
function ViewUtil.mount_panel(scope, ctx, behavior, fields, effect_spec)
  local handle = fields
  handle.scope, handle.ctx = scope, ctx
  handle.services = ctx.services or {}
  ViewUtil.merge_methods(handle, behavior)
  handle:create_nodes()
  scope:effect(effect_spec.name, function(es) handle[effect_spec.method](handle, es) end)
  return handle
end

---@param field string 句柄上的字段名
---@return fun(self: table, value: any)
function ViewUtil.refresh_setter(field)
  return function(self, value)
    self[field] = value
    self:refresh()
  end
end

return ViewUtil
