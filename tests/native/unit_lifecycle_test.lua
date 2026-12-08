-- common.host.unit_lifecycle 契约测试：边界校验、Destroying 清理顺序、init 内提前 dispose、幂等与零宿主全局读取。
local UnitLifecycle = require("common.host.unit_lifecycle")

local function fake_unit(name)
  local signal = { connections = {} }
  function signal:Connect(fn)
    local conn = { fn = fn, is_connected = true, disconnects = 0 }
    function conn:Disconnect()
      self.is_connected, self.fn, self.disconnects = false, nil, self.disconnects + 1
    end
    self.connections[#self.connections + 1] = conn
    return conn
  end
  function signal:fire()
    for _, conn in ipairs(self.connections) do
      if conn.is_connected and conn.fn then conn.fn() end
    end
  end
  return { Name = name, Destroying = signal }, signal
end

describe("UnitLifecycle.bind", function()
  it("拒绝非法入参并按 Destroying 先翻 is_alive 再拆树、幂等断连", function()
    local unit, signal = fake_unit("FishingPanel")
    assert.has_error(function() UnitLifecycle.bind(unit, "bad") end)
    assert.has_error(function() UnitLifecycle.bind({}, function() end) end)
    assert.has_error(function() UnitLifecycle.bind(nil, function() end) end)

    local seen, cleanups, root_in_init = {}, 0, "unset"
    local handle = UnitLifecycle.bind(unit, function(scope, self)
      root_in_init = self.root
      scope:effect(function(tick) seen[#seen + 1] = tick:d(self.is_alive) end)
      scope:on_cleanup(function() cleanups = cleanups + 1 end)
    end)

    assert.is_nil(root_in_init)
    assert.equals("FishingPanel:SpokeTree", handle.root.name)
    assert.same({ true }, seen)

    signal:fire()
    assert.same({ true, false }, seen)
    assert.is_false(handle.is_alive:now())
    assert.is_true(handle.root.is_detached)
    assert.equals(1, cleanups)
    assert.is_false(signal.connections[1].is_connected)

    handle:dispose()
    signal:fire()
    assert.equals(1, cleanups)
    assert.equals(1, signal.connections[1].disconnects)
  end)

  it("支持 init 内提前 dispose、透传 services/logger 且不读宿主全局", function()
    local short_unit, short_sig = fake_unit("Short")
    local cleaned = 0
    local short = UnitLifecycle.bind(short_unit, function(scope, self)
      scope:on_cleanup(function() cleaned = cleaned + 1 end)
      self:dispose()
    end, { name = "Custom" })
    assert.equals("Custom:SpokeTree", short.root.name)
    assert.is_false(short.is_alive:now())
    assert.is_true(short.root.is_detached)
    assert.equals(1, cleaned)
    assert.equals(0, #short_sig.connections)

    local unit, signal = fake_unit("Probe")
    local imported_tag, logs, touched, saved = nil, {}, {}, {}
    local globals = { "game", "RunService", "World", "workspace", "EUI" }
    for _, key in ipairs(globals) do
      saved[key] = rawget(_G, key)
      rawset(_G, key, setmetatable({}, {
        __index = function(_, field) touched[#touched + 1] = key .. "." .. tostring(field) end,
        __call = function() touched[#touched + 1] = key .. "()" end,
      }))
    end
    local ok, err = pcall(function()
      local h = UnitLifecycle.bind(unit, function(scope)
        imported_tag = scope:import("tag")
        scope:log("hi")
      end, {
        services = { tag = "ok" },
        logger = { log = function(_, m) logs[#logs + 1] = tostring(m) end, error = function() end },
      })
      signal:fire()
      h:dispose()
    end)
    for _, key in ipairs(globals) do rawset(_G, key, saved[key]) end

    assert.is_true(ok, tostring(err))
    assert.equals("ok", imported_tag)
    assert.same({}, touched)
  end)
end)
