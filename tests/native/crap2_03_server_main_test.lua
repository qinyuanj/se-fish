local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function() end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

describe("server/main.lua 把鱼载体伤害转交给鱼宿主（CRAP 2-03）", function()
  local saved = {}
  local modules = {
    "common.re_util", "common.zone_markers", "server.ability_api",
    "server.host.player_data_host", "server.host.save_host", "server.host.platform_host",
    "server.fish_ability", "server.host.fish_ai", "server.host.fish_carrier",
    "server.host.interaction_points", "server.main",
  }

  before_each(function()
    for _, name in ipairs({ "game", "RemoteEvent", "REUtil", "Vector3", "Color" }) do
      saved[name] = rawget(_G, name)
    end
  end)

  after_each(function()
    for _, name in ipairs({ "game", "RemoteEvent", "REUtil", "Vector3", "Color" }) do
      rawset(_G, name, saved[name])
    end
    saved = {}
    for _, name in ipairs(modules) do package.loaded[name] = nil end
  end)

  local function boot()
    rawset(_G, "Vector3", { New = function(x, y, z) return { x = x, y = y, z = z } end })
    rawset(_G, "Color", { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end })
    rawset(_G, "RemoteEvent", {
      New = function(name)
        return { name = name, OnServerEvent = signal(),
          FireClient = function() end, FireAllClients = function() end }
      end,
    })
    local services = {
      World = {
        GetServerTime = function() return 1000 end,
        CreateUnit = function(_, kind, props)
          return { Name = props and props.Name, Kind = kind, Destroy = function() end }
        end,
        CreateAsset = function() return {} end,
        FindFirstChild = function() return nil end,
        GetChildren = function() return {} end,
      },
      RunService = {
        IsServer = function() return true end,
        IsClient = function() return false end,
        Heartbeat = signal(),
      },
      Players = {
        PlayerAdded = signal(),
        PlayerRemoving = signal(),
        GetPlayers = function() return {} end,
      },
      PhysicsService = {},
      Task = {
        Spawn = function(_, fn) if fn then fn() end end,
        Delay = function() end,
        Wait = function() end,
      },
    }
    rawset(_G, "game", { GetService = function(_, name) return services[name] end })
    require("tests.support.zone_fixtures")
    for _, name in ipairs({ "common.re_util", "server.ability_api", "server.main" }) do
      package.loaded[name] = nil
    end
    package.loaded["common.zone_markers"] = { start = function() end }
    package.loaded["server.ability_api"] = {
      add_cast_guard = function() end,
      cast_ability = function() return true end,
      attach_anchor = function() return true end,
    }
    local dummy_api = setmetatable({
      Funcs = setmetatable({}, { __index = function() return function() end end }),
    }, { __index = function() return function() end end })
    package.loaded["server.packages.attr_rule.api"] = dummy_api
    package.loaded["server.packages.modifier_system.api"] = dummy_api
    package.loaded["server.packages.ability_system.api"] = dummy_api
    local runtime = dofile("server/main.lua")
    return runtime, require("server.host.fish_carrier")
  end

  it("命中鱼载体时把伤害交给鱼宿主，缺载体或缺攻击者时静默跳过", function()
    local runtime, FishCarrier = boot()
    local host = runtime.fish_host
    local carrier = { Id = "carrier-1" }
    local fish = { Id = "fish-1" }
    local attacker = { UserId = "u_damage" }
    local recorded = {}
    host.find_by_carrier = function(_, target) if target == carrier then return fish end end
    host.note_damage = function(_, target, source, actual)
      recorded[#recorded + 1] = { fish = target, attacker = source, actual = actual }
    end

    FishCarrier.damage_listener(carrier, 12, { sourcePlayer = attacker })
    assert.equals(1, #recorded)
    assert.are.equal(fish, recorded[1].fish)
    assert.are.equal(attacker, recorded[1].attacker)
    assert.equals(12, recorded[1].actual)

    FishCarrier.damage_listener(nil, 12, { sourcePlayer = attacker })
    assert.equals(1, #recorded)
    FishCarrier.damage_listener(carrier, 12, nil)
    assert.equals(1, #recorded)
    FishCarrier.damage_listener(carrier, 12, {})
    assert.equals(1, #recorded)
    FishCarrier.damage_listener({ Id = "other" }, 12, { sourcePlayer = attacker })
    assert.equals(1, #recorded)
  end)
end)
