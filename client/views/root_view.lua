-- 统一客户端 Spoke 根视图树主干（ADR-0032 / #296，归属 L2 client.views）：
-- 挂载于宿主根 UI 节点，经 SpokeEggy.behaviour 绑定 Unit -> Tree 生命周期；
-- 树内所有动态创建子节点与局部信号均通过 ctx.create_node / ctx.own_node / ctx.connect 在同作用域 on_cleanup 对称释放；
-- 统一承载常驻 HUD、互斥模态弹窗 Phase、覆盖蒙版 Phase、动态集合 Dock，并在 store.on_reconnect 时整体干净重建。

local Spoke = require("common.packages.spoke.api")
local SpokeEggy = require("common.packages.spoke_eggy.api")
local Tokens = require("client.ui.tokens")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local ViewUtil = require("client.views.view_util")

local Effect = Spoke.Effect
local State = Spoke.State

local RootView = {}

local function sorted_keys(map)
  local keys = {}
  if type(map) == "table" then
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys)
  end
  return keys
end

local function readonly_item_signal(state)
  local fields = {
    now = function() return state:now() end,
    d = function(_, reader) return reader:d(state) end,
    subscribe = function(_, fn) return state:subscribe(fn) end,
    unsubscribe = function(_, fn) state:unsubscribe(fn) end,
  }
  return setmetatable({}, {
    __index = fields,
    __newindex = function(_, key) error("DockItemSignal 为只读信号，禁止写入字段: " .. tostring(key), 2) end,
    __metatable = false,
  })
end

local function destroy_node_safely(node)
  if node ~= nil then pcall(function() node:Destroy() end) end
end

local function disconnect_safely(conn)
  if conn ~= nil then pcall(function() conn:Disconnect() end) end
end

local function own_node(scope, node)
  if node ~= nil then
    local destroyed = false
    local ok_sig, destroying_sig = pcall(function() return node.Destroying end)
    local destroying_conn = nil
    if ok_sig and destroying_sig ~= nil and type(destroying_sig.Connect) == "function" then
      destroying_conn = destroying_sig:Connect(function() destroyed = true end)
    end
    scope:on_cleanup(function()
      disconnect_safely(destroying_conn)
      destroying_conn = nil
      if not destroyed then
        destroyed = true
        destroy_node_safely(node)
      end
    end)
  end
  return node
end

local function create_ctx_node(root_node, node_factory, scope, kind, props)
  local final_props = {}
  if type(props) == "table" then
    for k, v in pairs(props) do final_props[k] = v end
  end
  if final_props.Parent == nil then final_props.Parent = root_node end
  local node = node_factory(kind, final_props)
  if node == nil then error("RootView 动态创建 UI 节点失败: " .. tostring(kind), 2) end
  return own_node(scope, node)
end

local function connect_scoped(scope, signal, handler)
  if signal == nil or type(signal.Connect) ~= "function" then return nil end
  local conn = signal:Connect(handler)
  scope:on_cleanup(function() disconnect_safely(conn) end)
  return conn
end

local function mount_overlay_specs(bs, ctx, overlay_specs)
  local store = ctx.store
  for _, overlay_id in ipairs(sorted_keys(overlay_specs)) do
    local spec = overlay_specs[overlay_id]
    if type(spec) == "table" and type(spec.mount) == "function" then
      if type(spec.bind_root) == "function" then spec.bind_root(bs, ctx) end
      local cond
      if type(spec.when) == "function" then
        cond = bs:memo("OverlayWhen:" .. overlay_id, function(ms) return spec.when(ms, store) == true end)
      elseif type(spec.when) == "table" and type(spec.when.now) == "function" then
        cond = spec.when
      else
        cond = bs:memo("OverlayWhen:" .. overlay_id, function(ms)
          local flags = ms:d(store.overlays)
          return type(flags) == "table" and flags[overlay_id] == true
        end)
      end
      bs:phase("Overlay:" .. overlay_id, cond, function(ps) spec.mount(ps, ctx) end)
    end
  end
end

local function mount_dock_specs(bs, ctx, dock_specs, active_docks)
  for _, dock_id in ipairs(sorted_keys(dock_specs)) do
    local spec = dock_specs[dock_id]
    if type(spec) == "table" and type(spec.mount) == "function" then
      local dock = bs:dock("Dock:" .. dock_id)
      active_docks[dock_id] = dock
      ---@type table<string, { state: { set: fun(self: table, value: any) } }>
      local entries = {}
      bs:on_cleanup(function()
        if active_docks[dock_id] == dock then active_docks[dock_id] = nil end
        entries = {}
      end)
      if type(spec.items) == "function" and type(spec.key_of) == "function" then
        bs:effect("DockSync:" .. dock_id, function(es)
          local seen = {}
          for _, item in ipairs(spec.items(es, ctx.store, ctx) or {}) do
            local key = spec.key_of(item)
            if type(key) == "string" and key ~= "" then
              seen[key] = true
              local existing = entries[key]
              if existing ~= nil then
                existing.state:set(item)
              else
                local item_state = State.new("DockItemState:" .. key, item)
                local ro_item = readonly_item_signal(item_state)
                entries[key] = { state = item_state }
                dock:call(key, Effect.new("DockItem:" .. key, function(is) spec.mount(is, ctx, ro_item, key) end))
              end
            end
          end
          ViewUtil.drop_stale_keys(entries, seen, dock)
        end)
      end
    end
  end
end

local function mount_root_body(bs, ctx, sources)
  local root_node = ctx.root_node
  if root_node ~= nil and type(root_node.FindFirstChild) == "function" then
    for _, name in ipairs(Tokens.LEGACY_PRESET_SCREENS) do
      local ok, node = pcall(function() return root_node:FindFirstChild(name, false) end)
      if ok and node ~= nil then pcall(function() node.Visible = false end) end
    end
  end

  local hud_specs = type(sources.hud) == "function" and sources.hud(bs, ctx) or sources.hud
  if type(ctx.ui_coord) ~= "table" then ctx.ui_coord = {} end
  if ctx.ui_coord.interact_arbiter == nil then
    local default_arbiter = InteractPromptArbiter.new(bs, {
      snapshot = type(ctx.services) == "table" and ctx.services.zone_snapshot or nil,
    })
    ctx.ui_coord.interact_arbiter = default_arbiter
    bs:on_cleanup(function()
      if type(ctx.ui_coord) == "table" and ctx.ui_coord.interact_arbiter == default_arbiter then
        ctx.ui_coord.interact_arbiter = nil
      end
    end)
  end
  for index, spec in ipairs(hud_specs) do
    if type(spec.mount) == "function" then
      bs:effect("Hud:" .. (spec.name or ("Hud_" .. tostring(index))), function(hs) spec.mount(hs, ctx) end)
    end
  end

  local store = ctx.store
  for _, modal_id in ipairs(sorted_keys(sources.modals)) do
    local mount_fn = sources.modals[modal_id]
    if type(mount_fn) == "function" then
      local is_open = bs:memo("ModalOpen:" .. modal_id, function(ms) return ms:d(store.active_modal) == modal_id end)
      bs:phase("Modal:" .. modal_id, is_open, function(ps) mount_fn(ps, ctx) end)
    end
  end

  mount_overlay_specs(bs, ctx, sources.overlays)
  mount_dock_specs(bs, ctx, sources.docks, sources.active_docks)
end

---@class RootViewHandle
---@field behaviour table
---@field root table
---@field is_alive table
---@field get_dock fun(self: RootViewHandle, dock_id: string): table|nil
---@field dispose fun(self: RootViewHandle)

---@param root_node table 宿主根 UI 节点（须带 Destroying 信号）
---@param store table 只读 ClientStore
---@param options table|nil { name?, logger?, services?, ui_coord?, create_node?, hud?, modals?, overlays?, docks? }
---@return RootViewHandle view_handle
function RootView.mount(root_node, store, options)
  if root_node == nil then error("RootView.mount 需要非空 root_node", 2) end
  if type(store) ~= "table" then error("RootView.mount 需要只读 ClientStore", 2) end

  options = options or {}
  if options.create_node ~= nil and type(options.create_node) ~= "function" then
    error("RootView.mount 的 options.create_node 必须为函数", 2)
  end
  local node_factory = options.create_node or function(kind)
    error("RootView.mount 缺少 options.create_node 建点工厂，无法创建节点: " .. tostring(kind), 2)
  end
  local active_docks = {}
  local services = {}
  if type(options.services) == "table" then
    for key, value in pairs(options.services) do services[key] = value end
  end
  services.store, services.root_node, services.clock = store, root_node, store.clock

  local sources = {
    hud = options.hud or {}, modals = options.modals or {},
    overlays = options.overlays or {}, docks = options.docks or {}, active_docks = active_docks,
  }

  local behaviour = SpokeEggy.behaviour(root_node, function(s, self)
    local ctx = {
      root_node = root_node, store = store, clock = store.clock, services = services,
      ui_coord = type(options.ui_coord) == "table" and options.ui_coord or {},
      is_alive = self.is_alive, own_node = own_node, connect = connect_scoped,
      create_node = function(scope, kind, props) return create_ctx_node(root_node, node_factory, scope, kind, props) end,
    }
    -- 当 store.on_reconnect 触发时，RootBody 自动逆序清理上一轮全部子节点与监听，再以干净状态重建
    s:effect("RootBody", function(bs)
      if type(options.ui_coord) ~= "table" then ctx.ui_coord = {} end
      mount_root_body(bs, ctx, sources)
    end, store.on_reconnect ~= nil and { store.on_reconnect } or nil)
  end, { name = options.name or "ClientRootView", services = services, logger = options.logger })

  return {
    behaviour = behaviour, root = behaviour.root, is_alive = behaviour.is_alive,
    get_dock = function(_, dock_id) return active_docks[dock_id] end,
    dispose = function(_) behaviour:dispose() end,
  }
end

return RootView
