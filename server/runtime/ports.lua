-- 服务端运行时窄端口归一化与构造期 Fail-Fast 校验（L1 server.runtime.ports）。

local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")

local RuntimePorts = {}

local function fail_port(msg)
  error("ServerRuntime.new: " .. msg, 3)
end

local function require_port_table(ports, name)
  local sub = ports[name]
  if type(sub) ~= "table" then
    fail_port("缺少窄端口 ports." .. name)
  end
  return sub
end

local function validate_explicit_ports(ports)
  local net = require_port_table(ports, "net")
  local storage = require_port_table(ports, "storage")
  local world_query = require_port_table(ports, "world_query")
  local combat = require_port_table(ports, "combat")

  if net.remote ~= nil and (type(net.remote) ~= "table" or type(net.remote.get_re) ~= "function") then
    fail_port("ports.net.remote 缺少 get_re")
  end
  if storage.save ~= nil and storage.save ~= false then
    local save = storage.save
    if type(save) ~= "table"
        or type(save.load_into) ~= "function"
        or type(save.execute) ~= "function"
        or type(save.save) ~= "function" then
      fail_port("ports.storage.save 缺少必需方法")
    end
  end
  if type(world_query.zone_snapshot) ~= "table" then
    fail_port("ports.world_query.zone_snapshot 缺失")
  end
  for _, key in ipairs({ "ability_api", "fish_carrier", "fish_ability" }) do
    if combat[key] ~= nil and type(combat[key]) ~= "table" then
      fail_port("ports.combat." .. key .. " 必须是 table")
    end
  end
  return { net = net, storage = storage, world_query = world_query, combat = combat }
end

--- 将显式 `opts.ports` 或兼容扁平 `opts` 归一化为 4 个窄端口并执行构造期校验。
---@param opts table
---@return table
function RuntimePorts.normalize(opts)
  if opts.ports ~= nil then
    if type(opts.ports) ~= "table" then
      fail_port("ports 必须是 table")
    end
    return validate_explicit_ports(opts.ports)
  end
  return {
    net = {
      router = opts.router,
      remote = opts.remote,
      on_item_bar_state = opts.on_item_bar_state,
      bind_weapon_action = opts.bind_weapon_action,
      bind_squad_action = opts.bind_squad_action,
      bind_squad_state_request = opts.bind_squad_state_request,
      bind_ferry_action = opts.bind_ferry_action,
      bind_grill_action = opts.bind_grill_action,
      bind_shop_action = opts.bind_shop_action,
      bind_interact_action = opts.bind_interact_action,
      bind_survival_action = opts.bind_survival_action,
      bind_special_item_action = opts.bind_special_item_action,
      bind_loot_request = opts.bind_loot_request,
      bind_item_bar_action = opts.bind_item_bar_action,
      bind_lottery_action = opts.bind_lottery_action,
      bind_blindbox_action = opts.bind_blindbox_action,
      bind_cast_action = opts.bind_cast_action,
      bind_reel_action = opts.bind_reel_action,
    },
    storage = {
      save = opts.save,
      player_data = opts.player_data,
      platform = opts.platform,
      delivery_epoch = opts.delivery_epoch or opts.session_epoch,
      compendium = opts.compendium,
      quest = opts.quest,
    },
    world_query = {
      zone_snapshot = opts.zone_snapshot or ZoneMarkers.resolve_baked(GameCfg),
      zones = opts.zones,
      world_service = opts.world_service,
      players_service = opts.players_service,
      physics = opts.physics,
      task_service = opts.task_service,
      archive_service = opts.archive_service,
      story_service = opts.story_service,
      create_unit = opts.create_unit,
      lottery_in_range = opts.lottery_in_range,
      fish_units = opts.fish_units,
      bait_spots = opts.bait_spots,
      interact = opts.interact,
      zone_markers = opts.zone_markers,
      ferry_vehicle_host = opts.ferry_vehicle_host,
    },
    combat = {
      ability = opts.ability,
      ability_api = opts.ability_api,
      fish_ability = opts.fish_ability,
      fish_ai = opts.fish_ai,
      fish_unit = opts.fish_unit,
      fish_carrier = opts.fish_carrier,
      cast = opts.cast,
      ai = opts.ai,
      register_cast_guard = opts.register_cast_guard,
      player_effects = opts.player_effects,
      ability_leaf = opts.ability_leaf,
      entity_modifiers = opts.entity_modifiers,
      damage_filter = opts.damage_filter,
      speed_writer = opts.speed_writer,
      growth_writer = opts.growth_writer,
      max_health_of = opts.max_health_of,
      on_player_downed = opts.on_player_downed,
    },
  }
end

return RuntimePorts
