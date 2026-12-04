local GameCfg = require("common.rules.game_cfg")
local PlayerData = require("server.rules.player_data")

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

describe("server/main.lua 宿主 CastAction 绑定不双重 check_recd 自锁", function()
  local saved_game, saved_re_new, saved_vec3, saved_color

  before_each(function()
    saved_game = rawget(_G, "game")
    saved_re_new = rawget(_G, "RemoteEvent")
    saved_vec3 = rawget(_G, "Vector3")
    saved_color = rawget(_G, "Color")
  end)

  after_each(function()
    rawset(_G, "game", saved_game)
    rawset(_G, "RemoteEvent", saved_re_new)
    rawset(_G, "Vector3", saved_vec3)
    rawset(_G, "Color", saved_color)
    for _, m in ipairs({
      "common.host.re_util",
      "common.rules.zone_markers",
      "server.host.ability_api",
      "server.host.player_data_host",
      "server.host.save_host",
      "server.host.platform_host",
      "server.host.world_signal_router",
      "server.host.remote_send",
      "server.host.fish_ability",
      "server.host.fish_ai",
      "server.host.fish_carrier",
      "server.host.interaction_points",
      "server.main",
    }) do
      package.loaded[m] = nil
    end
  end)

  it("经 server/main.lua 绑定后客户端首次发 CastAction 能正常进入 cast 相位而非误判 cooldown", function()
    local now = 1000
    local events = {}
    rawset(_G, "Vector3", { New = function(x, y, z) return { x = x, y = y, z = z } end })
    rawset(_G, "Color", { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end })
    rawset(_G, "RemoteEvent", {
      New = function(name)
        events[name] = events[name] or {
          clients = {},
          OnServerEvent = signal(),
          FireClient = function(self, target, payload)
            self.clients[#self.clients + 1] = { player = target, value = payload }
          end,
          FireAllClients = function() end,
        }
        return events[name]
      end,
    })

    local services = {
      World = {
        GetServerTime = function() return now end,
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
    for _, m in ipairs({ "common.host.re_util", "server.host.ability_api", "server.host.world_signal_router", "server.main" }) do
      package.loaded[m] = nil
    end
    package.loaded["common.rules.zone_markers"] = {
      resolve_baked = function() return require("tests.support.zone_fixtures").snapshot(GameCfg) end,
      anchor_position_of = function() end,
    }
    package.loaded["server.host.ability_api"] = {
      set_cast_guard = function() end,
      cast_ability = function() return true end,
      attach_anchor = function() return true end,
    }
    local dummy_api = setmetatable({
      Funcs = setmetatable({}, { __index = function() return function() end end }),
    }, { __index = function() return function() end end })
    package.loaded["server.packages.modifier_system.api"] = dummy_api
    package.loaded["server.packages.ability_system.api"] = dummy_api

    local player = {
      UserId = "u_cast_1",
      Name = "Tester",
      attrs = {},
      Character = {
        Controller = {
          Health = 100, MaxHealth = 100, WalkSpeed = 7,
          HealthChanged = signal(), Died = signal(), OnReborn = signal(),
        },
        Position = { x = -11.75, y = 2, z = -20 },
        Rotation = { GetForward = function() return { x = 0, y = 0, z = 1 } end },
      },
      CharacterAdded = signal(),
      CharacterRemoving = signal(),
      SetAttribute = function(self, k, v) self.attrs[k] = v end,
      GetAttribute = function(self, k) return self.attrs[k] end,
    }
    local data = PlayerData.new(player)
    data:init()
    assert.is_true(data:add_item(GameCfg.Items.Id.StarterRod, 1))
    assert.is_true(data:select_slot(1))
    assert.is_true(data:add_bait(GameCfg.Items.Id.Worm, 3))
    assert.is_true(data:select_bait(GameCfg.Items.Id.Worm))

    local pd_host = require("server.host.player_data_host")
    pd_host.get_data_inst = function(_, target) if target == player then return data end end
    pd_host.send_item_bar = function() end

    local runtime = dofile("server/main.lua")
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)

    local cast_re = events["CastAction"]
    assert.is_truthy(cast_re)
    if events["CastState"] then events["CastState"].clients = {} end
    cast_re.OnServerEvent:Fire(player, { action = "Cast", slot = 1, itemId = GameCfg.Items.Id.StarterRod })

    local sent = events["CastState"].clients
    assert.is_true(#sent >= 1)
    local last = sent[#sent].value
    assert.are.equal("cast", last.phase)

    -- 同一时刻立即发 Reel 仍受 FishingPhase 内部 ActionCooldownSec 限流保护，不误收竿
    cast_re.OnServerEvent:Fire(player, { action = "Reel" })
    assert.are.equal("cast", events["CastState"].clients[#events["CastState"].clients].value.phase)

    -- 跨过冷却窗口后发 Reel 可正常收竿回到 idle
    local dt = (GameCfg.Casting.ActionCooldownSec or 0.3) + 0.1
    now = now + dt
    services.RunService.Heartbeat:Fire(dt)
    cast_re.OnServerEvent:Fire(player, { action = "Reel" })
    assert.are.equal("idle", events["CastState"].clients[#events["CastState"].clients].value.phase)
    runtime:shutdown()
  end)
end)
