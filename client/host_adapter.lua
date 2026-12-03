-- 客户端出站宿主适配器（归属 L4 宿主适配层）：
-- 统一封装上行 RemoteEvent 发送、客户端单调序号、设备分辨率读取、本地角色/瞄准查询与 EUI 场景节点创建。

local BodyScale = require("common.body_scale")
local EngineRead = require("common.engine_read")
local Number = require("common.number")
local Protocol = require("common.protocol")
local ZoneMarkers = require("common.zone_markers")
local MainHudLayout = require("client.main_hud_layout")
local WeaponAim = require("client.weapon_aim")

local ClientHostAdapter = {}

local function positive_finite(value)
  return Number.is_finite_number(value) and value > 0 and value or nil
end

--- 安全读取角色属性 InteractRange（仅返回正有限数，否则 nil）。
---@param character any
---@return number|nil
function ClientHostAdapter.read_interact_range(character)
  if character == nil then return nil end
  local ok, val = EngineRead.read_attribute(character, "InteractRange", "ClientHostAdapter.interact_range")
  if not ok then return nil end
  return positive_finite(val)
end

--- 安全读取角色属性 CameraDistance（仅返回正有限数，否则 nil）。
---@param character any
---@return number|nil
function ClientHostAdapter.read_camera_distance(character)
  if character == nil then return nil end
  local ok, val = EngineRead.read_attribute(character, "CameraDistance", "ClientHostAdapter.camera_distance")
  if not ok then return nil end
  return positive_finite(val)
end

--- 根据角色当前 InteractRange 计算缩放后的交互半径。
---@param character any
---@param base_radius number
---@return number
function ClientHostAdapter.interaction_radius(character, base_radius)
  if character == nil then return base_radius end
  return BodyScale.interaction_radius_from_range(ClientHostAdapter.read_interact_range(character), base_radius)
end

local function shallow_copy(source)
  local copy = {}
  if type(source) == "table" then
    for k, v in pairs(source) do copy[k] = v end
  end
  return copy
end

local function default_service(name)
  if game == nil or type(game.GetService) ~= "function" then return nil end
  local ok, svc = pcall(function() return game:GetService(name) end)
  return ok and svc or nil
end

local function get_game_ui(state)
  if state.game_ui == nil then state.game_ui = require("client.game_ui") end
  return state.game_ui
end

local function get_players(state)
  return state.opts.players ~= nil and state.opts.players or default_service("Players")
end

local function next_action_seq(state)
  state.action_seq = state.action_seq + 1
  return state.action_seq
end

local function fire_re(state, channel, payload)
  if state.remote == nil then state.remote = require("common.re_util") end
  local re_util = state.remote
  if re_util == nil or type(re_util.get_re) ~= "function" then return end
  local event = re_util:get_re(channel)
  if event == nil or type(event.FireServer) ~= "function" then return end
  if payload == nil then event:FireServer() else event:FireServer(payload) end
end

local function get_eui_manager(state)
  local players = get_players(state)
  local player = players and players.LocalPlayer or nil
  local eui = player and player.PlayerGui and player.PlayerGui.EuiManager or nil
  if not eui then
    local ui = get_game_ui(state)
    if ui ~= nil and type(ui.get_eui_manager) == "function" then eui = ui:get_eui_manager() end
  end
  return eui
end

local function read_device_resolution(state)
  local eui = get_eui_manager(state)
  if not eui or type(eui.GetDeviceResolution) ~= "function" then
    state.log("[client.host_adapter] EUI 未就绪，无法读取设备分辨率")
    return nil
  end
  local ok, raw = pcall(function() return eui:GetDeviceResolution() end)
  if not ok then
    state.log("[client.host_adapter] 读取设备分辨率失败", tostring(raw))
    return nil
  end
  local ok_x, x = pcall(function() return raw and raw.x or nil end)
  local ok_y, y = pcall(function() return raw and raw.y or nil end)
  if not ok_x or not ok_y or not Number.is_finite_number(x) or not Number.is_finite_number(y) or x <= 0 or y <= 0 then
    state.log("[client.host_adapter] 设备分辨率无效", tostring(raw))
    return nil
  end
  return { x = x, y = y }
end

local function store_call(state, method, ...)
  local writer = state.store_writer
  if writer ~= nil and type(writer[method]) == "function" then writer[method](writer, ...) end
end

local SIMPLE_SENDERS = {
  { "send_gm", remote = Protocol.C2S.GMAction }, { "send_item_bar", remote = Protocol.C2S.ItemBarAction },
  { "send_cast", remote = Protocol.C2S.CastAction }, { "send_special", remote = Protocol.C2S.SpecialItemAction },
  { "send_lottery", remote = Protocol.C2S.LotteryAction }, { "send_blindbox", remote = Protocol.C2S.BlindboxAction },
  { "send_platform", remote = Protocol.C2S.PlatformAction }, { "send_story", remote = Protocol.C2S.StoryRead },
  { "send_survival", remote = Protocol.C2S.SurvivalAction }, { "send_reel", remote = Protocol.C2S.ReelIn },
  { "send_close", remote = Protocol.C2S.CloseReelIn }, { "send_ferry", remote = Protocol.C2S.FerryAction },
  { "send_party", remote = Protocol.C2S.PartyAction }, { "send_shop", remote = Protocol.C2S.ShopAction },
  { "send_interact", remote = Protocol.C2S.InteractAction }, { "send_weapon", remote = Protocol.C2S.WeaponAction },
  { "request_blindbox_state", remote = Protocol.C2S.BlindboxStateRequest },
}

local STORE_METHODS = {
  open_modal = "open_modal",
  close_modal = "close_modal",
  set_menu_tab = "set_menu_tab",
  clear_red_dot = "clear_red_dot",
  set_overlay = "set_overlay",
  notify = "show_notice",
}

--- 构造客户端出站宿主适配器（返回可直接作为 RootView ctx.services 的服务表）。
---@param opts table|nil { remote?, store_writer?, game_ui?, players?, world?, zone_snapshot?, zone_markers?, weapon_aim?, main_hud_layout?, grill_shared?, log? }
---@return table services
function ClientHostAdapter.new(opts)
  opts = type(opts) == "table" and opts or {}
  local state = {
    opts = opts,
    remote = opts.remote,
    store_writer = opts.store_writer,
    game_ui = opts.game_ui,
    zone_snapshot = opts.zone_snapshot,
    zone_markers = opts.zone_markers,
    weapon_aim = opts.weapon_aim ~= nil and opts.weapon_aim or WeaponAim,
    main_hud_layout = opts.main_hud_layout ~= nil and opts.main_hud_layout or MainHudLayout,
    log = type(opts.log) == "function" and opts.log or print,
    action_seq = 0, compendium_seq = 0, records_seq = 0,
  }
  local services = {
    zone_snapshot = state.zone_snapshot,
    grill_shared = state.opts.grill_shared,
    next_seq = function() return next_action_seq(state) end,
    get_eui_manager = function() return get_eui_manager(state) end,
    get_device_resolution = function() return read_device_resolution(state) end,
    send_hud_operate = function(payload)
      local body = shallow_copy(payload)
      body.seq, body.action = next_action_seq(state), "Operate"
      fire_re(state, Protocol.C2S.ItemBarAction, body)
    end,
    undo_discard = function(entry)
      local drop_id = type(entry) == "table" and (entry.drop_id or entry.loot_id) or nil
      if drop_id == nil then return false end
      fire_re(state, Protocol.C2S.ItemBarAction, { action = "UndoDiscard", drop_id = drop_id })
      return true
    end,
    send_grill = function(payload)
      if type(payload) ~= "table" then return end
      local body = shallow_copy(payload)
      if not Number.is_finite_number(body.seq) or body.seq < 1 or body.seq ~= math.floor(body.seq) then
        body.seq = next_action_seq(state)
      end
      fire_re(state, Protocol.C2S.GrillAction, body)
    end,
    request_compendium = function()
      state.compendium_seq = state.compendium_seq + 1
      fire_re(state, Protocol.C2S.CompendiumRequest, { seq = state.compendium_seq })
    end,
    request_records = function(fish_id)
      state.records_seq = state.records_seq + 1
      fire_re(state, Protocol.C2S.RecordsRequest, { fishId = fish_id, seq = state.records_seq })
    end,
    request_initial_sync = function()
      fire_re(state, Protocol.C2S.RequestItemBar)
      fire_re(state, Protocol.C2S.RequestLoot)
      fire_re(state, Protocol.C2S.RequestQuest)
      fire_re(state, Protocol.C2S.RequestStory)
      state.compendium_seq = state.compendium_seq + 1
      fire_re(state, Protocol.C2S.CompendiumRequest, { seq = state.compendium_seq })
    end,
    open_platform_shop = function()
      store_call(state, "open_modal", "platform")
      fire_re(state, Protocol.C2S.PlatformAction, { action = "OpenCoinShop" })
      return true
    end,
    hud_entry_rect = function(name)
      local res = read_device_resolution(state)
      return res and state.main_hud_layout.compute({ width = res.x, height = res.y }).rects[name] or nil
    end,
    local_character = function()
      local players = get_players(state)
      return players and players.LocalPlayer and players.LocalPlayer.Character or nil
    end,
    aim_direction = function()
      local aim = state.weapon_aim
      if aim == nil or type(aim.attack_payload) ~= "function" then return nil end
      local payload = aim:attack_payload()
      return payload and payload.aim or nil
    end,
    interaction_radius = ClientHostAdapter.interaction_radius,
    read_camera_distance = ClientHostAdapter.read_camera_distance,
    create_scene_node_at = function(position, name)
      local eui = get_eui_manager(state)
      if not eui then error("场景节点创建时 EUI 未就绪", 2) end
      local node = eui:CreateSceneNodeAtPosition(position)
      node.Name = name
      return node
    end,
    -- 气泡根节点只按编辑态导出的只读坐标创建（ADR-0013 / #410）
    create_anchor_scene_node = function(entry, height)
      local eui = get_eui_manager(state)
      local center = entry and entry.position or nil
      return (eui and center) and eui:CreateSceneNodeAtPosition(Vector3.New(center.x, center.y + height, center.z)) or nil
    end,
    find_lottery_anchor = function(name)
      local pos = ZoneMarkers.anchor_position_of(state.zone_snapshot, name)
      if not pos and state.zone_markers ~= nil and type(state.zone_markers.anchor_position) == "function" then
        pos = state.zone_markers.anchor_position(name)
      end
      return pos and { Name = name, Position = pos } or nil
    end,
    create_lottery_scene_node = function(preset, anchor, offset)
      local eui = get_eui_manager(state)
      local pos = anchor and anchor.Position or nil
      if not eui or not pos then return nil end
      local ox = offset and (offset.x or offset.X) or 0
      local oy = offset and (offset.y or offset.Y) or 0
      local oz = offset and (offset.z or offset.Z) or 0
      return eui:CreateSceneUIByPrefabKeyAtPosition(preset, Vector3.New(pos.x + ox, pos.y + oy, pos.z + oz))
    end,
  }
  for _, entry in ipairs(SIMPLE_SENDERS) do
    services[entry[1]] = function(payload) fire_re(state, entry.remote, payload) end
  end
  for name, method in pairs(STORE_METHODS) do
    services[name] = function(...) store_call(state, method, ...) end
  end
  return services
end

return ClientHostAdapter
