-- 宿主单位生命周期适配器（L3 common.host）：绑定 Unit.Destroying 到 SpokeTree。
local Spoke = require("common.packages.spoke.api")

---@class UnitLifecycleHandle
---@field root SpokeTreeInstance
---@field unit any
---@field is_alive SpokeState
---@field package _conn any
---@field package _disposed boolean
---@field package _pending boolean
local Handle = {}
Handle.__index = Handle

local UnitLifecycle = {}

---@param self UnitLifecycleHandle
function Handle.dispose(self)
  if self._disposed then return end
  local tree = (self --[[@as { root: SpokeTreeInstance? }]]).root
  if tree == nil then
    self._pending = true
    return
  end
  self._disposed = true
  self.is_alive:set(false)
  tree:dispose()
  local conn = self._conn
  self._conn = nil
  if conn ~= nil and type(conn.Disconnect) == "function" then
    pcall(function() conn:Disconnect() end)
  end
end

---@param unit any
---@param init fun(scope: SpokeEffectBuilder, handle: UnitLifecycleHandle)
---@param options? { name?: string, services?: table<string, any>, logger?: table }
---@return UnitLifecycleHandle
function UnitLifecycle.bind(unit, init, options)
  if type(init) ~= "function" then
    error("UnitLifecycle.bind expects an init function", 2)
  end
  local ok_sig, signal, connect = pcall(function()
    local s = unit.Destroying
    return s, s and s.Connect
  end)
  if not ok_sig or type(connect) ~= "function" then
    error("UnitLifecycle.bind expects a Unit with a Destroying signal", 2)
  end

  options = options or {}
  local name = options.name
  if type(name) ~= "string" or name == "" then
    local ok_name, unit_name = pcall(function() return unit.Name end)
    name = (ok_name and type(unit_name) == "string" and unit_name ~= "") and unit_name or "UnitLifecycle"
  end

  ---@type UnitLifecycleHandle
  local handle = setmetatable({
    ---@diagnostic disable-next-line: assign-type-mismatch
    root = nil,
    unit = unit,
    is_alive = Spoke.State.new(true),
    _conn = nil,
    _disposed = false,
    _pending = false,
  }, Handle)

  local services = nil
  if type(options.services) == "table" or options.logger ~= nil then
    services = {}
    if type(options.services) == "table" then
      for key, value in pairs(options.services) do services[key] = value end
    end
    if options.logger ~= nil then services.logger = options.logger end
  end

  local tree = Spoke.SpokeTree.spawn(name .. ":SpokeTree", Spoke.Effect.new("Init", function(scope)
    init(scope, handle)
  end), services)
  handle.root = tree

  if handle._pending then
    handle._pending = false
    handle:dispose()
    return handle
  end

  handle._conn = signal:Connect(function() handle:dispose() end)
  return handle
end

return UnitLifecycle
