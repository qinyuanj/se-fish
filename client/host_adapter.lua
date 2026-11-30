-- 客户端出站宿主适配器（归属 L4 宿主适配层）：
-- 统一封装上行 RemoteEvent 发送、客户端单调序号、设备分辨率读取、本地角色/瞄准查询与 EUI 场景节点创建；
-- 生产入口 client/main.lua 一次构造即可产出完整的 RootView services 表，
-- 离线单测通过 opts 注入 remote / store_writer / players / game_ui 等替身，避免视图直连 common.re_util。

local Number = require("common.number")
local ZoneMarkers = require("common.zone_markers")
local MainHudLayout = require("client.main_hud_layout")
local WeaponAim = require("client.weapon_aim")

local ClientHostAdapter = {}

local function is_positive_int(value)
  return Number.is_finite_number(value) and value >= 1 and value == math.floor(value)
end

local function shallow_copy(source)
  local copy = {}
  if type(source) == "table" then
    for k, v in pairs(source) do
      copy[k] = v
    end
  end
  return copy
end

local function default_service(name)
  if game == nil or type(game.GetService) ~= "function" then
    return nil
  end
  local ok, svc = pcall(function() return game:GetService(name) end)
  return ok and svc or nil
end

local function normalize_opts(opts)
  return type(opts) == "table" and opts or {}
end

local function use_if_set(value, fallback)
  if value ~= nil then
    return value
  end
  return fallback
end

local function resolve_log(opts)
  if type(opts.log) == "function" then
    return opts.log
  end
  return print
end

-- 依赖解析集中一处，new 只负责装配；注入覆盖与缺省模块都在这里定形。
local function resolve_state(opts)
  opts = normalize_opts(opts)
  return {
    opts = opts,
    remote = opts.remote,
    store_writer = opts.store_writer,
    game_ui = opts.game_ui,
    zone_markers = use_if_set(opts.zone_markers, ZoneMarkers),
    weapon_aim = use_if_set(opts.weapon_aim, WeaponAim),
    main_hud_layout = use_if_set(opts.main_hud_layout, MainHudLayout),
    log = resolve_log(opts),
    action_seq = 0,
    compendium_seq = 0,
    records_seq = 0,
  }
end

-- common.re_util 与 client.game_ui 在文件加载期直读全局 game:GetService，
-- 离线单测注入对应替身时无 _G.game，故仅在缺省生产分支按需加载并缓存。
local function get_remote(state)
  if state.remote == nil then
    state.remote = require("common.re_util")
  end
  return state.remote
end

local function get_game_ui(state)
  if state.game_ui == nil then
    state.game_ui = require("client.game_ui")
  end
  return state.game_ui
end

local function get_zone_markers(state)
  return state.zone_markers
end

local function get_weapon_aim(state)
  return state.weapon_aim
end

local function get_players(state)
  if state.opts.players ~= nil then
    return state.opts.players
  end
  return default_service("Players")
end

local function next_action_seq(state)
  state.action_seq = state.action_seq + 1
  return state.action_seq
end

local function fire_re(state, channel, payload)
  local re_util = get_remote(state)
  if re_util == nil or type(re_util.get_re) ~= "function" then
    return
  end
  local event = re_util:get_re(channel)
  if event == nil or type(event.FireServer) ~= "function" then
    return
  end
  if payload == nil then
    event:FireServer()
  else
    event:FireServer(payload)
  end
end

local function get_eui_manager(state)
  local players = get_players(state)
  local player = players and players.LocalPlayer or nil
  local eui = player and player.PlayerGui and player.PlayerGui.EuiManager or nil
  if not eui then
    local ui = get_game_ui(state)
    if ui ~= nil and type(ui.get_eui_manager) == "function" then
      eui = ui:get_eui_manager()
    end
  end
  return eui
end

local function fetch_resolution(state, eui)
  local ok, raw = pcall(function() return eui:GetDeviceResolution() end)
  if not ok then
    state.log("[client.host_adapter] 读取设备分辨率失败", tostring(raw))
    return false, nil
  end
  return true, raw
end

local function read_axis(raw, key)
  local ok, value = pcall(function() return raw and raw[key] or nil end)
  return value, ok
end

local function valid_resolution(x, y)
  return Number.is_finite_number(x) and Number.is_finite_number(y) and x > 0 and y > 0
end

local function resolution_from_raw(state, raw)
  local x, ok_x = read_axis(raw, "x")
  local y, ok_y = read_axis(raw, "y")
  if not ok_x or not ok_y or not valid_resolution(x, y) then
    state.log("[client.host_adapter] 设备分辨率无效", tostring(raw))
    return nil
  end
  return { x = x, y = y }
end

-- 分辨率不可用时返回 nil，不硬编码 1920x1080
local function read_device_resolution(state)
  local eui = get_eui_manager(state)
  if not eui or type(eui.GetDeviceResolution) ~= "function" then
    state.log("[client.host_adapter] EUI 未就绪，无法读取设备分辨率")
    return nil
  end
  local ok, raw = fetch_resolution(state, eui)
  if not ok then
    return nil
  end
  return resolution_from_raw(state, raw)
end

local function store_call(state, method, ...)
  local writer = state.store_writer
  if writer == nil or type(writer[method]) ~= "function" then
    return
  end
  writer[method](writer, ...)
end

local function service_open_modal(state, id, payload)
  store_call(state, "open_modal", id, payload)
end

local function service_close_modal(state, id)
  store_call(state, "close_modal", id)
end

local function service_set_overlay(state, id, active)
  store_call(state, "set_overlay", id, active)
end

local function service_notify(state, text)
  store_call(state, "show_notice", text)
end

local function service_next_seq(state)
  return next_action_seq(state)
end

local function service_send_hud_operate(state, payload)
  local body = shallow_copy(payload)
  body.seq = next_action_seq(state)
  body.action = "Operate"
  fire_re(state, "ItemBarAction", body)
end

local function service_send_grill(state, payload)
  if type(payload) ~= "table" then
    return
  end
  local body = shallow_copy(payload)
  if not is_positive_int(body.seq) then
    body.seq = next_action_seq(state)
  end
  fire_re(state, "GrillAction", body)
end

local function service_request_compendium(state)
  state.compendium_seq = state.compendium_seq + 1
  fire_re(state, "CompendiumRequest", { seq = state.compendium_seq })
end

local function service_request_records(state, fish_id)
  state.records_seq = state.records_seq + 1
  fire_re(state, "RecordsRequest", { fishId = fish_id, seq = state.records_seq })
end

local function service_request_initial_sync(state)
  fire_re(state, "RequestLoot")
  fire_re(state, "RequestQuest")
  fire_re(state, "RequestStory")
end

local function service_open_platform_shop(state)
  store_call(state, "open_modal", "platform")
  fire_re(state, "PlatformAction", { action = "OpenCoinShop" })
  return true
end

local function service_local_character(state)
  local players = get_players(state)
  return players and players.LocalPlayer and players.LocalPlayer.Character or nil
end

local function service_aim_direction(state)
  local aim = get_weapon_aim(state)
  if aim == nil or type(aim.attack_payload) ~= "function" then
    return nil
  end
  local payload = aim:attack_payload()
  return payload and payload.aim or nil
end

local function service_create_scene_node_at(state, position, name)
  local eui = get_eui_manager(state)
  if not eui then
    error("场景节点创建时 EUI 未就绪", 2)
  end
  local node = eui:CreateSceneNodeAtPosition(position)
  node.Name = name
  return node
end

-- 气泡根节点只按编辑态导出的只读坐标创建（ADR-0013 / #410）：
-- 场景标记已静态化，游戏内不再有可挂载的完整 Unit，不能再按名字找锚点。
local function service_create_anchor_scene_node(state, entry, height)
  local eui = get_eui_manager(state)
  local center = entry and entry.position or nil
  if not eui or not center then
    return nil
  end
  return eui:CreateSceneNodeAtPosition(Vector3.New(center.x, center.y + height, center.z))
end

local function service_find_lottery_anchor(state, name)
  local markers = get_zone_markers(state)
  if markers == nil or type(markers.anchor_position) ~= "function" then
    return nil
  end
  local position = markers.anchor_position(name)
  if not position then
    return nil
  end
  return { Name = name, Position = position }
end

local function offset_axis(offset, lower, upper)
  if offset == nil then
    return 0
  end
  return offset[lower] or offset[upper] or 0
end

local function lottery_scene_position(anchor, offset)
  local position = anchor and anchor.Position or nil
  if position == nil then
    return nil
  end
  local ox = offset_axis(offset, "x", "X")
  local oy = offset_axis(offset, "y", "Y")
  local oz = offset_axis(offset, "z", "Z")
  return Vector3.New(position.x + ox, position.y + oy, position.z + oz)
end

local function service_create_lottery_scene_node(state, preset, anchor, offset)
  local eui = get_eui_manager(state)
  if not eui then
    return nil
  end
  local position = lottery_scene_position(anchor, offset)
  if not position then
    return nil
  end
  return eui:CreateSceneUIByPrefabKeyAtPosition(preset, position)
end

local function service_hud_entry_rect(state, name)
  local resolution = read_device_resolution(state)
  if resolution == nil then
    return nil
  end
  return state.main_hud_layout.compute({ width = resolution.x, height = resolution.y }).rects[name]
end

local function make_sender(state, channel)
  return function(payload)
    fire_re(state, channel, payload)
  end
end

local function bind(state, fn)
  return function(...)
    return fn(state, ...)
  end
end

local function add_simple_senders(state, services)
  services.send_gm = make_sender(state, "GMAction")
  services.send_item_bar = make_sender(state, "ItemBarAction")
  services.send_cast = make_sender(state, "CastAction")
  services.send_special = make_sender(state, "SpecialItemAction")
  services.send_lottery = make_sender(state, "LotteryAction")
  services.send_blindbox = make_sender(state, "BlindboxAction")
  services.send_platform = make_sender(state, "PlatformAction")
  services.send_story = make_sender(state, "StoryRead")
  services.send_survival = make_sender(state, "SurvivalAction")
  services.send_reel = make_sender(state, "ReelInRE")
  services.send_close = make_sender(state, "CloseReelIn")
  services.send_ferry = make_sender(state, "FerryAction")
  services.send_party = make_sender(state, "PartyAction")
  services.send_shop = make_sender(state, "ShopAction")
  services.send_interact = make_sender(state, "InteractAction")
  services.send_weapon = make_sender(state, "WeaponAction")
  services.request_blindbox_state = make_sender(state, "BlindboxStateRequest")
end

local function build_services(state)
  local services = {}
  add_simple_senders(state, services)
  services.open_modal = bind(state, service_open_modal)
  services.close_modal = bind(state, service_close_modal)
  services.set_overlay = bind(state, service_set_overlay)
  services.notify = bind(state, service_notify)
  services.next_seq = bind(state, service_next_seq)
  services.send_hud_operate = bind(state, service_send_hud_operate)
  services.send_grill = bind(state, service_send_grill)
  services.request_compendium = bind(state, service_request_compendium)
  services.request_records = bind(state, service_request_records)
  services.request_initial_sync = bind(state, service_request_initial_sync)
  services.open_platform_shop = bind(state, service_open_platform_shop)
  services.get_eui_manager = bind(state, get_eui_manager)
  services.get_device_resolution = bind(state, read_device_resolution)
  services.hud_entry_rect = bind(state, service_hud_entry_rect)
  services.local_character = bind(state, service_local_character)
  services.aim_direction = bind(state, service_aim_direction)
  services.create_scene_node_at = bind(state, service_create_scene_node_at)
  services.create_anchor_scene_node = bind(state, service_create_anchor_scene_node)
  services.find_lottery_anchor = bind(state, service_find_lottery_anchor)
  services.create_lottery_scene_node = bind(state, service_create_lottery_scene_node)
  services.grill_shared = state.opts.grill_shared
  return services
end

--- 构造客户端出站宿主适配器（返回可直接作为 RootView ctx.services 的服务表）。
---@param opts table|nil { remote?, store_writer?, game_ui?, players?, world?, zone_markers?, weapon_aim?, main_hud_layout?, grill_shared?, log? }
---@return table services
function ClientHostAdapter.new(opts)
  return build_services(resolve_state(opts))
end

return ClientHostAdapter
