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

--- 构造客户端出站宿主适配器（返回可直接作为 RootView ctx.services 的服务表）。
---@param opts table|nil { remote?, store_writer?, game_ui?, players?, world?, zone_markers?, weapon_aim?, main_hud_layout?, grill_shared?, log? }
---@return table services
function ClientHostAdapter.new(opts)
  opts = type(opts) == "table" and opts or {}

  -- common.re_util 与 client.game_ui 在文件加载期直读全局 game:GetService，
  -- 离线单测注入 opts.remote / opts.game_ui 时无 _G.game，故仅在缺省生产分支按需加载。
  local remote = opts.remote
  local store_writer = opts.store_writer
  local game_ui = opts.game_ui
  local zone_markers = opts.zone_markers ~= nil and opts.zone_markers or ZoneMarkers
  local weapon_aim = opts.weapon_aim ~= nil and opts.weapon_aim or WeaponAim
  local main_hud_layout = opts.main_hud_layout ~= nil and opts.main_hud_layout or MainHudLayout
  local log = type(opts.log) == "function" and opts.log or print

  local function get_remote()
    if remote == nil then
      remote = require("common.re_util")
    end
    return remote
  end

  local function get_game_ui()
    if game_ui == nil then
      game_ui = require("client.game_ui")
    end
    return game_ui
  end

  local function get_zone_markers()
    return zone_markers
  end

  local function get_weapon_aim()
    return weapon_aim
  end

  local function get_players()
    if opts.players ~= nil then
      return opts.players
    end
    return default_service("Players")
  end

  local action_seq = 0
  local compendium_seq = 0
  local records_seq = 0

  local function next_action_seq()
    action_seq = action_seq + 1
    return action_seq
  end

  local function fire_re(channel, payload)
    local re_util = get_remote()
    if re_util == nil or type(re_util.get_re) ~= "function" then
      return
    end
    local event = re_util:get_re(channel)
    if event ~= nil and type(event.FireServer) == "function" then
      if payload == nil then
        event:FireServer()
      else
        event:FireServer(payload)
      end
    end
  end

  local function get_eui_manager()
    local players = get_players()
    local player = players and players.LocalPlayer or nil
    local eui = player and player.PlayerGui and player.PlayerGui.EuiManager or nil
    if not eui then
      local ui = get_game_ui()
      if ui ~= nil and type(ui.get_eui_manager) == "function" then
        eui = ui:get_eui_manager()
      end
    end
    return eui
  end

  -- 分辨率不可用时返回 nil，不硬编码 1920x1080
  local function read_device_resolution()
    local eui = get_eui_manager()
    if not eui or type(eui.GetDeviceResolution) ~= "function" then
      log("[client.host_adapter] EUI 未就绪，无法读取设备分辨率")
      return nil
    end
    local ok, raw = pcall(function() return eui:GetDeviceResolution() end)
    if not ok then
      log("[client.host_adapter] 读取设备分辨率失败", tostring(raw))
      return nil
    end
    local ok_x, x = pcall(function() return raw and raw.x or nil end)
    local ok_y, y = pcall(function() return raw and raw.y or nil end)
    if ok_x and ok_y and Number.is_finite_number(x) and Number.is_finite_number(y) and x > 0 and y > 0 then
      return { x = x, y = y }
    end
    log("[client.host_adapter] 设备分辨率无效", tostring(raw))
    return nil
  end

  local function open_modal(id, payload)
    if store_writer ~= nil and type(store_writer.open_modal) == "function" then
      store_writer:open_modal(id, payload)
    end
  end

  local function close_modal(id)
    if store_writer ~= nil and type(store_writer.close_modal) == "function" then
      store_writer:close_modal(id)
    end
  end

  local function set_overlay(id, active)
    if store_writer ~= nil and type(store_writer.set_overlay) == "function" then
      store_writer:set_overlay(id, active)
    end
  end

  local function notify(text)
    if store_writer ~= nil and type(store_writer.show_notice) == "function" then
      store_writer:show_notice(text)
    end
  end

  local function send_gm(payload)
    fire_re("GMAction", payload)
  end

  local function send_hud_operate(payload)
    local body = shallow_copy(payload)
    body.seq = next_action_seq()
    body.action = "Operate"
    fire_re("ItemBarAction", body)
  end

  local function send_item_bar(payload)
    fire_re("ItemBarAction", payload)
  end

  local function send_cast(payload)
    fire_re("CastAction", payload)
  end

  local function send_special(payload)
    fire_re("SpecialItemAction", payload)
  end

  local function send_lottery(payload)
    fire_re("LotteryAction", payload)
  end

  local function send_blindbox(payload)
    fire_re("BlindboxAction", payload)
  end

  local function send_platform(payload)
    fire_re("PlatformAction", payload)
  end

  local function send_story(payload)
    fire_re("StoryRead", payload)
  end

  local function send_survival(payload)
    fire_re("SurvivalAction", payload)
  end

  local function send_reel(payload)
    fire_re("ReelInRE", payload)
  end

  local function send_close(payload)
    fire_re("CloseReelIn", payload)
  end

  local function send_ferry(payload)
    fire_re("FerryAction", payload)
  end

  local function send_grill(payload)
    if type(payload) ~= "table" then
      return
    end
    local body = shallow_copy(payload)
    if not is_positive_int(body.seq) then
      body.seq = next_action_seq()
    end
    fire_re("GrillAction", body)
  end

  local function send_party(payload)
    fire_re("PartyAction", payload)
  end

  local function send_shop(payload)
    fire_re("ShopAction", payload)
  end

  local function send_interact(payload)
    fire_re("InteractAction", payload)
  end

  local function send_weapon(payload)
    fire_re("WeaponAction", payload)
  end

  local function request_compendium()
    compendium_seq = compendium_seq + 1
    fire_re("CompendiumRequest", { seq = compendium_seq })
  end

  local function request_records(fish_id)
    records_seq = records_seq + 1
    fire_re("RecordsRequest", { fishId = fish_id, seq = records_seq })
  end

  local function request_blindbox_state()
    fire_re("BlindboxStateRequest")
  end

  local function request_initial_sync()
    fire_re("RequestLoot")
    fire_re("RequestQuest")
    fire_re("RequestStory")
  end

  local function open_platform_shop()
    open_modal("platform")
    send_platform({ action = "OpenCoinShop" })
    return true
  end

  local function local_character()
    local players = get_players()
    return players and players.LocalPlayer and players.LocalPlayer.Character or nil
  end

  local function aim_direction()
    local aim = get_weapon_aim()
    if aim == nil or type(aim.attack_payload) ~= "function" then
      return nil
    end
    local payload = aim:attack_payload()
    return payload and payload.aim or nil
  end

  local function create_scene_node_at(position, name)
    local eui = get_eui_manager()
    if not eui then
      error("场景节点创建时 EUI 未就绪", 2)
    end
    local node = eui:CreateSceneNodeAtPosition(position)
    node.Name = name
    return node
  end

  -- 气泡根节点只按编辑态导出的只读坐标创建（ADR-0013 / #410）：
  -- 场景标记已静态化，游戏内不再有可挂载的完整 Unit，不能再按名字找锚点。
  local function create_anchor_scene_node(entry, height)
    local eui = get_eui_manager()
    local center = entry and entry.position or nil
    if not eui or not center then
      return nil
    end
    return eui:CreateSceneNodeAtPosition(Vector3.New(center.x, center.y + height, center.z))
  end

  local function find_lottery_anchor(name)
    local markers = get_zone_markers()
    if markers == nil or type(markers.anchor_position) ~= "function" then
      return nil
    end
    local position = markers.anchor_position(name)
    if not position then
      return nil
    end
    return { Name = name, Position = position }
  end

  local function create_lottery_scene_node(preset, anchor, offset)
    local eui = get_eui_manager()
    local position = anchor and anchor.Position or nil
    if not eui or not position then
      return nil
    end
    local ox = offset and (offset.x or offset.X) or 0
    local oy = offset and (offset.y or offset.Y) or 0
    local oz = offset and (offset.z or offset.Z) or 0
    return eui:CreateSceneUIByPrefabKeyAtPosition(
      preset,
      Vector3.New(position.x + ox, position.y + oy, position.z + oz)
    )
  end

  local function hud_entry_rect(name)
    local resolution = read_device_resolution()
    if resolution == nil then
      return nil
    end
    return main_hud_layout.compute({ width = resolution.x, height = resolution.y }).rects[name]
  end

  return {
    open_modal = open_modal,
    close_modal = close_modal,
    set_overlay = set_overlay,
    notify = notify,
    next_seq = next_action_seq,
    send_gm = send_gm,
    send_hud_operate = send_hud_operate,
    send_item_bar = send_item_bar,
    send_cast = send_cast,
    send_special = send_special,
    send_lottery = send_lottery,
    send_blindbox = send_blindbox,
    send_platform = send_platform,
    send_story = send_story,
    send_survival = send_survival,
    send_reel = send_reel,
    send_close = send_close,
    send_ferry = send_ferry,
    send_grill = send_grill,
    send_party = send_party,
    send_shop = send_shop,
    send_interact = send_interact,
    send_weapon = send_weapon,
    request_compendium = request_compendium,
    request_records = request_records,
    request_blindbox_state = request_blindbox_state,
    request_initial_sync = request_initial_sync,
    open_platform_shop = open_platform_shop,
    get_eui_manager = get_eui_manager,
    get_device_resolution = read_device_resolution,
    hud_entry_rect = hud_entry_rect,
    local_character = local_character,
    aim_direction = aim_direction,
    create_scene_node_at = create_scene_node_at,
    create_anchor_scene_node = create_anchor_scene_node,
    find_lottery_anchor = find_lottery_anchor,
    create_lottery_scene_node = create_lottery_scene_node,
    grill_shared = opts.grill_shared,
  }
end

return ClientHostAdapter
