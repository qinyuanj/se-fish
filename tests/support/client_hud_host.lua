-- 客户端 HUD / Spoke 视图测试共享宿主（归属 tests/support）：
-- 统一封装数学/颜色全局双、RootView + ClientStore + Eui 节点工厂、重连/销毁清理核验与常见手势辅助。

local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local Layout = require("client.ui.layout")
local SpokeClock = require("common.rules.spoke_clock")
local GameCfg = require("common.rules.game_cfg")
local ClientHostAdapter = require("client.host.host_adapter")
local luassert = require("luassert")

local Host = {}

local TOUCH_SIGNALS = { "OnTouchBegan", "OnTouchMoved", "OnTouchEnded", "OnTouchCanceled" }

local function copy_table(src)
  local dst = {}
  if type(src) == "table" then
    for k, v in pairs(src) do dst[k] = v end
  end
  return dst
end

local function make_color_ctor(mode)
  if mode == "rgba" then
    return { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
  end
  return { New = function(...) return { ... } end }
end

--- 安装数学/颜色全局测试双，返回恢复函数（可手动调用或交给 use_globals）。
function Host.install_globals(opts)
  opts = opts or {}
  local keys = { "Vector2", "Vector3", "Vector4", "Color" }
  for _, k in ipairs(opts.extra_globals or {}) do keys[#keys + 1] = k end
  local saved = {}
  for _, k in ipairs(keys) do saved[k] = rawget(_G, k) end
  local saved_debug = opts.save_debug and GameCfg.Debug.Enabled or nil

  _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
  _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
  _G.Vector4 = { New = function(a, b, c, d) return { x = a, y = b, z = c, w = d } end }
  _G.Color = make_color_ctor(opts.color_mode)

  return function()
    for _, k in ipairs(keys) do _G[k] = saved[k] end
    if opts.save_debug then GameCfg.Debug.Enabled = saved_debug end
  end
end

--- 在 describe 块内注册 before_each / after_each 自动装卸全局测试双。
function Host.use_globals(opts)
  local restore
  local busted = require("busted")
  busted.before_each(function() restore = Host.install_globals(opts) end)
  busted.after_each(function()
    if restore then restore() restore = nil end
  end)
end

--- 在单次回调期间临时覆写指定 _G 字段，异常时也保证完整还原。
function Host.with_globals(overrides, fn)
  local saved = {}
  for k, v in pairs(overrides) do
    saved[k] = rawget(_G, k)
    if v == Host.NIL then
      _G[k] = nil
    else
      _G[k] = v
    end
  end
  local ok, err = pcall(fn)
  for k in pairs(overrides) do _G[k] = saved[k] end
  if not ok then error(err, 0) end
end

--- 用于 Host.with_globals 将全局显式置 nil 的哨兵。
Host.NIL = {}

--- 捕获 fn 执行期间的 print 输出并返回换行拼接文本。
function Host.capture_print(fn)
  local saved = _G.print
  local logs = {}
  _G.print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    logs[#logs + 1] = table.concat(parts, "\t")
  end
  local ok, err = pcall(fn)
  _G.print = saved
  if not ok then error(err, 0) end
  return table.concat(logs, "\n")
end

--- 构造基于 ClientHostAdapter 的上行 RE 采集 services，返回 services, sent。
function Host.mock_remote_services()
  local sent = {}
  local services = ClientHostAdapter.new({
    remote = {
      get_re = function(_, name)
        return {
          FireServer = function(_, payload)
            sent[#sent + 1] = { name = name, payload = payload }
          end,
        }
      end,
    },
  })
  return services, sent
end

--- 构造最小 game.GetService 测试双。
function Host.mock_game_services(map)
  return { GetService = function(_, service) return map[service] end }
end

--- 标准 EUI 节点工厂（不额外注入 Color，自动补全触摸信号与 UnitType）。
function Host.make_node_factory(opts)
  opts = opts or {}
  local nodes = opts.nodes or {}
  local created = opts.created or {}
  local function create_node(kind, props)
    props = props or {}
    if opts.before_create then
      local custom, handled = opts.before_create(kind, props)
      if handled then return custom end
    end
    local touch_default = opts.touch_default ~= false
    local touch = props.TouchEnabled
    if touch == nil and touch_default then touch = (kind == "EUIButton") end
    local node = Eui.node({
      Name = props.Name or (opts.auto_name and (kind .. "_" .. tostring(#created + 1)) or nil),
      Kind = kind,
      Parent = props.Parent,
      Visible = props.Visible,
      Text = props.Text ~= nil and props.Text or props.ButtonText,
      Position = props.Position,
      Size = props.Size,
      Anchor = props.Anchor,
      Opacity = props.Opacity,
      LocalZOrder = props.LocalZOrder,
      TouchEnabled = touch,
      SwallowTouchEnabled = props.SwallowTouchEnabled,
    })
    node.UnitType = kind
    node.OnTouchMoved = Eui.Signal()
    node.OnTouchCanceled = Eui.Signal()
    for k, v in pairs(props) do
      if k ~= "Parent" and k ~= "Name" then node[k] = v end
    end
    if opts.on_create_node then opts.on_create_node(node, kind, props) end
    if node.Name ~= nil then nodes[node.Name] = node end
    created[#created + 1] = node
    return node
  end
  return create_node, nodes, created
end

--- 挂载 ClientStore + RootView 测试宿主。
function Host.mount(opts)
  opts = opts or {}
  local clock = opts.clock
  local store, writer = opts.store, opts.writer
  if not store then
    if clock then
      store, writer = ClientStore.new({ clock = clock })
    else
      local now = opts.initial_now
      if now ~= nil then clock = SpokeClock.new(now) end
      store, writer = ClientStore.new(clock and { clock = clock } or {})
    end
  end

  local width = opts.width or 1920
  local height = opts.height or 1080
  local root = opts.root or Eui.node({ Name = opts.root_name or "UIRoot", Size = { x = width, y = height } })
  local nodes = opts.nodes or {}
  local created = {}
  local scene_nodes = {}
  local notices = opts.notices or {}
  local sent = opts.sent or {}

  local create_node = opts.create_node or Host.make_node_factory({
    nodes = nodes,
    created = created,
    touch_default = opts.touch_default,
    auto_name = opts.auto_name,
    before_create = opts.before_create,
    on_create_node = opts.on_create_node,
  })

  local services = copy_table(opts.services)
  if services.get_device_resolution == nil and not opts.without_device_resolution then
    services.get_device_resolution = opts.get_resolution or function() return { x = width, y = height } end
  end
  if services.now == nil then services.now = function() return store.clock.now() end end
  if services.notify == nil then services.notify = function(text) notices[#notices + 1] = text end end
  if writer then
    if services.open_modal == nil then services.open_modal = function(id, payload) writer:open_modal(id, payload) end end
    if services.close_modal == nil then services.close_modal = function(id) writer:close_modal(id) end end
    if services.set_menu_tab == nil then services.set_menu_tab = function(tab) writer:set_menu_tab(tab) end end
    if services.clear_red_dot == nil then services.clear_red_dot = function(key) writer:clear_red_dot(key) end end
    if services.set_overlay == nil then services.set_overlay = function(id, active) writer:set_overlay(id, active) end end
  end
  if services.create_scene_node_at == nil then
    services.create_scene_node_at = function(position, name)
      local node = Eui.node({ Name = name, Kind = "EUISceneNode", Position = position, Visible = true })
      node.IsSceneNode = true
      node.OnTouchMoved = Eui.Signal()
      node.OnTouchCanceled = Eui.Signal()
      if name ~= nil then nodes[name] = node end
      scene_nodes[#scene_nodes + 1] = node
      created[#created + 1] = node
      return node
    end
  end

  local view = RootView.mount(root, store, {
    create_node = create_node,
    services = services,
    ui_coord = opts.ui_coord,
    hud = opts.hud,
    modals = opts.modals,
    overlays = opts.overlays,
    docks = opts.docks,
  })
  if not opts.allow_fault then
    luassert.is_nil(view.root.fault)
  end

  local env = {
    clock = clock,
    store = store,
    writer = writer,
    root = root,
    root_node = root,
    view = view,
    nodes = nodes,
    created = created,
    scene_nodes = scene_nodes,
    notices = notices,
    sent = sent,
    services = services,
  }

  function env:child(name) return self.root:FindFirstChild(name, true) end
  function env:click(target)
    local node = type(target) == "string" and (self:child(target) or self.nodes[target]) or target
    if not node then return false end
    return Eui.click(node)
  end
  function env:btn_text(target)
    local node = type(target) == "string" and (self:child(target) or self.nodes[target]) or target
    luassert.is_not_nil(node, tostring(target))
    luassert.equals("", node.ButtonText or "")
    local sub = node:FindFirstChild("LabelButtonText", false)
    luassert.is_not_nil(sub, tostring(node.Name) .. " 缺少子 LabelButtonText")
    return sub.Text
  end
  function env:ingest(channel, payload) return self.writer:ingest_event(channel, payload) end
  function env:spatial(pos, zones) self.writer:update_spatial(pos, zones or {}) end
  function env:advance(dt) self.writer:advance_clock(dt) end
  function env:step(dt, server_now) self.writer:step_clock(dt, server_now) end
  function env:alive_count(prefix)
    local n = 0
    for _, node in ipairs(self.created) do
      if not node.Destroyed and (prefix == nil or (type(node.Name) == "string" and node.Name:find(prefix, 1, true) == 1)) then
        n = n + 1
      end
    end
    return n
  end
  function env:node_alive(name)
    for _, node in ipairs(self.created) do
      if not node.Destroyed and node.Name == name then return node end
    end
  end
  function env:snapshot_created()
    local batch = {}
    for i = 1, #self.created do batch[i] = self.created[i] end
    return batch
  end
  function env:assert_cleaned(list, check_touch, label)
    local prefix = label or "清理后"
    for _, node in ipairs(list or self.created) do
      local tag = prefix .. ": " .. tostring(node.Name)
      luassert.is_true(node.Destroyed, tag)
      if node.OnClicked then luassert.equals(0, node.OnClicked:Count(), tag) end
      if check_touch then
        for _, sig in ipairs(TOUCH_SIGNALS) do
          if node[sig] then luassert.equals(0, node[sig]:Count(), tag .. " " .. sig) end
        end
      end
    end
  end
  function env:dispose()
    if self.view then self.view:dispose() self.view = nil end
  end

  return env
end

--- 断言节点位置与尺寸完全对齐指定矩形。
function Host.assert_at(node, rect, label)
  luassert.is_not_nil(node, label)
  luassert.same({ x = rect.x, y = rect.y }, { x = node.Position.x, y = node.Position.y }, label)
  luassert.same({ x = rect.w, y = rect.h }, { x = node.Size.x, y = node.Size.y }, label)
end

--- 返回节点的 Layout 矩形。
function Host.rect_of(node)
  return Layout.rect(node.Position.x, node.Position.y, node.Size.x, node.Size.y)
end

--- 将节点局部坐标沿父链换算到根屏幕坐标。
function Host.to_screen(node, root)
  local x, y = node.Position.x, node.Position.y
  local cur = node.Parent
  while cur ~= nil and cur ~= root do
    if cur.Position ~= nil and cur.Size ~= nil then
      x = x + (cur.Position.x - cur.Size.x / 2)
      y = y + (cur.Position.y - cur.Size.y / 2)
    end
    cur = cur.Parent
  end
  return { x = x, y = y }
end

--- 模拟完整拖拽（OnTouchBegan -> OnTouchEnded）。
function Host.drag(node, from_pos, to_pos)
  node.OnTouchBegan:Fire({ BeganPosition = { x = from_pos.x, y = from_pos.y } })
  node.OnTouchEnded:Fire({ EndedPosition = { x = to_pos.x, y = to_pos.y } })
end

--- 模拟按住（OnTouchBegan + advance_clock），返回节点便于链式操作。
function Host.press_hold(node, pos, dt, writer)
  local p = pos or node.Position or { x = 0, y = 0 }
  node.OnTouchBegan:Fire({ BeganPosition = { x = p.x, y = p.y } })
  if dt and writer then writer:advance_clock(dt) end
end

return Host
