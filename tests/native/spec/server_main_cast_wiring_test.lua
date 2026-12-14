local GameCfg = require("common.rules.game_cfg")
local PlayerData = require("server.rules.player_data")
local ZoneFixtures = require("tests.support.zone_fixtures")
local Host = require("tests.support.server_runtime_host")

local CLEAR_LIST = {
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
}

describe("server/main.lua 宿主 CastAction 绑定不双重 check_recd 自锁", function()
  local env

  after_each(function()
    if env then env:restore() end
    env = nil
    Host.clear_modules(CLEAR_LIST)
  end)

  it("经 server/main.lua 绑定后客户端首次发 CastAction 能正常进入 cast 相位而非误判 cooldown", function()
    env = Host.engine_env({
      now = 1000,
      sync_task = true,
      install_remote_event = true,
      engine_globals = { "Vector3", "Color" },
    })

    Host.clear_modules({ "common.host.re_util", "server.host.ability_api", "server.host.world_signal_router", "server.main" })
    package.loaded["common.rules.zone_markers"] = {
      resolve_baked = function() return ZoneFixtures.snapshot(GameCfg) end,
      anchor_position_of = function() end,
    }
    package.loaded["server.host.ability_api"] = {
      set_cast_guard = function() end,
      cast_ability = function() return true end,
      equip_slot = function() return true end,
      stop_ability = function() return true end,
      clear_unit = function() end,
    }

    local player = Host.player("u_cast_1", {
      name = "Tester",
      x = -11.75, y = 2, z = -20,
      health = 100, max_health = 100, walk_speed = 7,
    })
    local data = PlayerData.new(player)
    data:init()
    assert.is_true(data:add_item(GameCfg.Items.Id.StarterRod, 1))
    assert.is_true(data:select_slot(1))
    assert.is_true(data:add_bait(GameCfg.Items.Id.Worm, 3))
    assert.is_true(data:select_bait(GameCfg.Items.Id.Worm))

    local pd_host = require("server.host.player_data_host")
    pd_host.get_data_inst = function(_, target) if target == player then return data end end
    pd_host.send_item_bar = function() end

    env.runtime = dofile("server/main.lua")
    env.runtime:on_player_added(player)
    env.runtime:on_save_ready(player, data)

    local cast_re = env.events["CastAction"]
    assert.is_truthy(cast_re)
    if env.events["CastState"] then env.events["CastState"].clients = {} end
    cast_re.OnServerEvent:Fire(player, { action = "Cast", slot = 1, itemId = GameCfg.Items.Id.StarterRod })

    local sent = env.events["CastState"].clients
    assert.is_true(#sent >= 1)
    assert.are.equal("cast", sent[#sent].value.phase)

    -- 同一时刻立即发 Reel 仍受 FishingPhase 内部 ActionCooldownSec 限流保护，不误收竿
    cast_re.OnServerEvent:Fire(player, { action = "Reel" })
    assert.are.equal("cast", sent[#sent].value.phase)

    -- 跨过冷却窗口后发 Reel 可正常收竿回到 idle
    local dt = (GameCfg.Casting.ActionCooldownSec or 0.3) + 0.1
    env:tick(dt)
    cast_re.OnServerEvent:Fire(player, { action = "Reel" })
    assert.are.equal("idle", sent[#sent].value.phase)
  end)
end)
