local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")
local zone_snapshot = ZoneMarkers.resolve_baked(GameCfg)

local EngineRead = require("common.host.engine_read")
local Number = require("common.rules.number")
local REUtil = require("common.host.re_util")
local SpokeClock = require("common.rules.spoke_clock")
local Spoke = require("common.packages.spoke.api")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local CameraZoomView = require("client.views.camera_zoom")
local MainHudVitalsView = require("client.views.main_hud_vitals"); local MainHudEquipPopups = require("client.views.main_hud_equip_popups")
local MainHudItemBarView = require("client.views.main_hud_item_bar"); local MainHudActionButtonsView = require("client.views.main_hud_action_buttons"); local AttackView = require("client.views.attack")
local SurvivalOverlayView = require("client.views.survival_overlay"); local GroundLootView = require("client.views.ground_loot")
local FishCombatView = require("client.views.fish_combat"); local GrillView = require("client.views.grill"); local LotteryView = require("client.views.lottery")
local BlindboxView = require("client.views.blindbox"); local PlatformShopView = require("client.views.platform_shop")
local FerryView = require("client.views.ferry")
local ReelOverlayView = require("client.views.reel_overlay"); local CastSourceView = require("client.views.cast_source"); local ShopView = require("client.views.shop")
local FishermanView = require("client.views.fisherman"); local CompendiumView = require("client.views.compendium"); local GuideView = require("client.views.guide")
local MessageView = require("client.views.message"); local StoryView = require("client.views.story"); local GMView = require("client.views.gm")
local HudMenuView = require("client.views.hud_menu")
local UnifiedMenuView = require("client.views.unified_menu")
local LootFeedView = require("client.views.loot_feed")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local SquadView = require("client.views.squad"); local GameUI = require("client.host.game_ui"); local ClientHostAdapter = require("client.host.host_adapter")
local Task = game:GetService("Task") ---@cast Task Task
local World = game:GetService("World") ---@cast World World
local Players = game:GetService("Players") ---@cast Players Players
local RunService = game:GetService("RunService") ---@type any
local CameraService = game:GetService("CameraService") ---@type any
local PhysicsService = game:GetService("PhysicsService") ---@type any

local function ok_or_nil(ok, value)
    if ok then return value end
    return nil
end

local ok_now, initial_now = pcall(function() return World:GetServerTime() end) ---@cast initial_now any
if not ok_now or not Number.is_finite_number(initial_now) then print("[client.main] 启动读取宿主时钟失败", tostring(initial_now)); initial_now = nil end; local client_clock = SpokeClock.new(initial_now)
local client_store, client_store_writer = ClientStore.new({ clock = client_clock })
---@type table
local host_services
local function build_store_host()
    return {
        get_re = function(name) return REUtil:get_re(name) end,
        heartbeat = RunService.Heartbeat,
        get_server_time = function()
            local ok, now = EngineRead.call_method(World, "GetServerTime", "ClientMain.store_host.get_server_time")
            return ok and Number.is_finite_number(now) and now or nil
        end,
        get_local_player = function()
            return ok_or_nil(EngineRead.read_field(Players, "LocalPlayer", "ClientMain.store_host.get_local_player"))
        end,
        get_local_character = function()
            local ok_p, player = EngineRead.read_field(Players, "LocalPlayer", "ClientMain.store_host.get_local_character")
            if not ok_p then return nil end
            return ok_or_nil(EngineRead.read_character(player, "ClientMain.store_host.get_local_character"))
        end,
        get_local_position = function()
            local ok_p, player = EngineRead.read_field(Players, "LocalPlayer", "ClientMain.store_host.get_local_position")
            if not ok_p then return nil end
            return ok_or_nil(EngineRead.read_player_position(player, "ClientMain.store_host.get_local_position"))
        end,
        read_player_attr = function(player, key)
            return ok_or_nil(EngineRead.read_attribute(player, key, "ClientMain.store_host.read_player_attr"))
        end,
        read_char_attr = function(character, key)
            return ok_or_nil(EngineRead.read_attribute(character, key, "ClientMain.store_host.read_char_attr"))
        end,
        get_player_attr_signal = function(player, key)
            return ok_or_nil(EngineRead.call_method(player, "GetAttributeChangedSignal",
                "ClientMain.store_host.get_player_attr_signal", key))
        end,
        get_player_relay_signal = function(player)
            return ok_or_nil(EngineRead.read_field(player, "OnRelay", "ClientMain.store_host.get_player_relay_signal"))
        end,
        on_relay = function()
            if host_services ~= nil then
                host_services.request_initial_sync()
            end
        end,
        get_zones = function() return zone_snapshot.Zones end,
    }
end

local store_binding = client_store_writer:bind_host(build_store_host()) ---@type ClientStoreBinding|nil
local root_view_handle = nil ---@type RootViewHandle|nil
host_services = ClientHostAdapter.new({
    store = client_store,
    store_writer = client_store_writer, game_ui = GameUI, players = Players,
    world = World, camera_service = CameraService, physics_service = PhysicsService,
    zone_snapshot = zone_snapshot,
})
local studio_services = nil
if RunService and type(RunService.IsStudio) == "function" then
    local ok_studio, in_studio = pcall(function() return RunService:IsStudio() end) -- 探测 Studio 环境，失败按非 Studio 降级
    if not ok_studio then
        print("[client.main] RunService:IsStudio 调用失败，按非 Studio 处理:", tostring(in_studio))
    elseif in_studio == true then
        studio_services = host_services
    end
end
if studio_services ~= nil then
    _G.GM = {
        coin = function(amount, target) host_services.send_gm({ action = "Coin", amount = amount, target = target }) end,
        item = function(itemId, count, target) host_services.send_gm({ action = "Item", itemId = itemId, count = count or 1, target = target }) end,
        set_health = function(value, target) host_services.send_gm({ action = "SetHealth", value = value, target = target }) end,
        set_hunger = function(value, target) host_services.send_gm({ action = "SetHunger", value = value, target = target }) end,
        next_fish = function(fishId, target) host_services.send_gm({ action = "NextFish", fishId = fishId, target = target }) end,
        lock = function(key, value, target) host_services.send_gm({ action = "SetAttrLock", key = key, value = value, target = target }) end,
        unlock_all = function(target) host_services.send_gm({ action = "ResetAttrLocks", target = target }) end,
        restore = function(target) host_services.send_gm({ action = "FullRestore", target = target }) end,
        kill = function(mode, target) host_services.send_gm({ action = "KillSelf", mode = mode, target = target }) end,
        clear_backpack = function(scope, target) host_services.send_gm({ action = "ClearInventory", scope = scope or "all", target = target }) end,
        reset_save = function(persist, target) host_services.send_gm({ action = "ResetSave", persist = persist == true, target = target }) end,
        preset = function(id, target) host_services.send_gm({ action = "ApplySavePreset", preset = id, target = target }) end,
        autosave = function(paused, target) host_services.send_gm({ action = "SetAutosavePaused", paused = paused == true, target = target }) end,
        status = function(target) host_services.send_gm({ action = "GetState", target = target }) end,
    }
    _G.ClientSpoke = { Store = client_store, clock = client_store.clock, services = studio_services }
else
    _G.ClientSpoke = { Store = client_store, clock = client_store.clock }
end

local function get_players() return Players:GetPlayers() end
local function get_local_player() return Players.LocalPlayer end

local rescue_view_state = FishermanView.rescue_state({
    get_players = get_players, get_local_player = get_local_player,
    is_squad_member = function(user_id)
        local squad = client_store.squad:now()
        if squad.state ~= "squad" then return false end
        for _, row in ipairs(squad.members) do
            if not row.self and row.userId == user_id then return true end
        end
        return false
    end,
})
local squad_rescue_view_state = SquadView.rescue_state({ get_players = get_players, get_local_player = get_local_player })
local squad_invite_view_state = SquadView.invite_state({ get_players = get_players, get_local_player = get_local_player })

local function collect_anchors(rows, name, extra)
    local position = ZoneMarkers.anchor_position_of(zone_snapshot, name)
    if position then
        extra.name, extra.position = name, position
        rows[#rows + 1] = extra
    end
end

local function find_fisherman_model(npc)
    if type(npc) ~= "table" then return nil end
    ---@type any
    local target = host_services.find_scene_unit(npc.ModelName)
    if not target then return nil end
    local ok_scale, scale = pcall(function() return target.Scale end) -- 静态化对象可能无 Scale 属性
    if not ok_scale or not scale then return nil end
    return { unit = target, baseScale = scale }
end

local function build_anchors()
    local shop, fisherman, grill = {}, {}, {}
    for _, stand in ipairs(GameCfg.Shop.Stands) do
        collect_anchors(shop, stand.AnchorName, { stand = stand })
    end
    for index, npc in ipairs(GameCfg.Interact.Fishermen) do
        for _, name in ipairs(npc.AnchorNames) do
            collect_anchors(fisherman, name, { npc = npc, index = index })
        end
    end
    for index, point in ipairs(GameCfg.Grill.Points or {}) do
        collect_anchors(grill, point.AnchorName, { point = point, index = index })
    end
    return shop, fisherman, grill
end

Task:Spawn(function()
    local waited, ui_root = 0, GameUI:get_ui_root() ---@type number, any
    while not ui_root and waited < 30 do
        Task:Wait(0.05)
        waited = waited + 0.05
        ui_root = GameUI:get_ui_root()
    end
    if not ui_root then
        print("[client.main] 等待 EUI 根节点超时，跳过 Spoke 根视图树挂载")
        return
    end
    if studio_services ~= nil then
        rawset(_G, "PlatformShop", { open = host_services.open_platform_shop })
    end
    local shop_anchors, fisherman_anchors, grill_anchors = build_anchors()
    root_view_handle = RootView.mount(ui_root, client_store, {
        services = host_services,
        create_node = function(kind, props) return World:CreateUnit(kind, props) end,
        hud = function(scope, ctx)
            local hud_backpack_open = Spoke.State.new("ClientMain.hud_backpack_open", false)
            local hud_open_popup = Spoke.State.new("ClientMain.hud_open_popup", nil)
            local hud_reel, hud_drop_resolvers = {}, {}
            local hud_bridge = {
                backpack_open = hud_backpack_open,
                open_popup = hud_open_popup,
                drop_resolvers = hud_drop_resolvers,
                menu_panel_bounds = nil,
            }
            local ferry_countdown = Spoke.State.new("FerryView.store_countdown", false)
            local ui_coord = {
                reel = hud_reel,
                loot_feed = nil,
                hud_bridge = hud_bridge,
                interact_arbiter = InteractPromptArbiter.new(scope, { snapshot = zone_snapshot }),
                blindbox = { seq = 0, last_operation_id = nil, last_delivery_pending = nil },
                ferry_countdown = ferry_countdown,
                fisherman_shared = {},
                grill_shared = GrillView.new_shared(),
            }
            ctx.ui_coord = ui_coord
            scope:on_cleanup(function()
                ui_coord.loot_feed = nil
                hud_bridge.menu_panel_bounds = nil
                hud_backpack_open:set(false)
                hud_open_popup:set(nil)
                ferry_countdown:set(false)
            end)
            return {
                CameraZoomView.spec(),
                ShopView.presentation_spec(),
                FishermanView.presentation_spec({
                    resolve_model = function(index)
                        return find_fisherman_model(GameCfg.Interact.Fishermen[index])
                    end,
                }),
                FishermanView.rescue_driver_spec(rescue_view_state),
                SquadView.hud_spec(),
                SquadView.rescue_driver_spec(squad_rescue_view_state),
                SquadView.invite_driver_spec(squad_invite_view_state),
                GroundLootView.aim_toggle_spec(),
                MainHudVitalsView.spec(),
                MainHudEquipPopups.spec({
                    open_popup = hud_open_popup, backpack_open = hud_backpack_open,
                }),
                MainHudItemBarView.spec({
                    backpack_open = hud_backpack_open,
                    resolve_drop_target = function(pos) return hud_drop_resolvers.backpack and hud_drop_resolvers.backpack(pos) or nil end,
                    on_drop_resolver = function(fn) hud_drop_resolvers.item_bar = fn end,
                    is_in_drop_panel = function(pos)
                        local b = hud_bridge.menu_panel_bounds
                        return type(pos) == "table" and type(b) == "table"
                            and pos.x >= b.left and pos.x <= b.right and pos.y >= b.bottom and pos.y <= b.top
                    end,
                }),
                AttackView.spec({ backpack_open = hud_backpack_open }),
                GuideView.spec(),
                LootFeedView.spec(),
                MessageView.spec(),
                HudMenuView.spec(),
                GMView.hud_spec(),
                GrillView.spec(),
                FerryView.spec(),
                CastSourceView.spec(),
                MainHudActionButtonsView.spec({
                    backpack_open = hud_backpack_open,
                    on_reel_click = function(session_id)
                        if type(hud_reel.click) == "function" then hud_reel.click(session_id) end
                    end,
                }),
            }
        end,
        modals = {
            menu = UnifiedMenuView.modal_spec({ invite_state = squad_invite_view_state }),
            shop = ShopView.modal_spec(), shop_keeper = ShopView.keeper_dialogue_spec(),
            fisherman = FishermanView.modal_spec(),
            confirm = FishermanView.confirm_modal_spec(), lottery = LotteryView.modal_spec(),
            blindbox = BlindboxView.modal_spec(), platform = PlatformShopView.modal_spec(),
            compendium = CompendiumView.modal_spec(), story = StoryView.modal_spec(), gm = GMView.modal_spec(),
        },
        overlays = {
            lottery_interaction = LotteryView.interaction_spec(),
            survival = SurvivalOverlayView.spec(),
            aim_pickup = GroundLootView.aim_spec({
                on_pick = function()
                    local id = GroundLootView.pick_nearest(client_store)
                    if id ~= nil then host_services.send_item_bar({ action = "Pickup", value = id }) end
                    client_store_writer:set_overlay("aim_pickup", false)
                end,
            }),
            reel = ReelOverlayView.spec(),
        },
        docks = {
            shop = ShopView.bubble_spec({ anchors = shop_anchors }),
            fisherman = FishermanView.bubble_spec({ anchors = fisherman_anchors }),
            grill = GrillView.bubble_spec({ anchors = grill_anchors }),
            rescue = FishermanView.rescue_bubble_spec(rescue_view_state),
            squad_members = SquadView.member_spec(),
            squad_rescue = SquadView.rescue_bubble_spec(squad_rescue_view_state),
            squad_invite = SquadView.invite_bubble_spec(squad_invite_view_state),
            ground_loot = GroundLootView.bubble_spec({ send = host_services.send_item_bar }),
            ferry = FerryView.legs_spec({ zone_snapshot = zone_snapshot }),
            fish_combat = FishCombatView.bar_spec(),
            fish_warning = FishCombatView.warning_spec(),
        },
    })
end)

local StarterGui = game:GetService("StarterGui") ---@cast StarterGui StarterGui
local function disable_core_gui(name)
    local ok, err = pcall(function() StarterGui:SetCoreGuiEnabled(Enums.CoreGuiType[name], false) end)
    if not ok then print("[client.main] StarterGui:SetCoreGuiEnabled 失败", "CoreGuiType." .. name, tostring(err)) end
end
disable_core_gui("LiftButton"); disable_core_gui("Health")

local silhouette_conn = nil ---@type any
if type(host_services.sync_silhouettes) == "function" then
    host_services.sync_silhouettes()
    if RunService ~= nil and RunService.Heartbeat ~= nil and type(RunService.Heartbeat.Connect) == "function" then
        local sil_elapsed = 0.0
        local ok_sil, conn_sil = pcall(function()
            return RunService.Heartbeat:Connect(function(dt)
                sil_elapsed = sil_elapsed + (type(dt) == "number" and dt or 0.033)
                if sil_elapsed >= 0.5 then
                    sil_elapsed = 0.0
                    host_services.sync_silhouettes()
                end
            end)
        end)
        if ok_sil then silhouette_conn = conn_sil end
    end
end

local function shutdown_client()
    if silhouette_conn ~= nil then
        pcall(function() silhouette_conn:Disconnect() end)
        silhouette_conn = nil
    end
    if root_view_handle ~= nil then
        root_view_handle:dispose()
        root_view_handle = nil
    end
    if store_binding ~= nil then
        store_binding:dispose()
        store_binding = nil
    end
end

if game ~= nil and type(game.BindToClose) == "function" then
    local ok_close, err_close = pcall(function() game:BindToClose(shutdown_client) end) -- 宿主退出时对称清理视图树与存储绑定
    if not ok_close then print("[client.main] BindToClose 绑定失败", tostring(err_close)) end
end

host_services.request_initial_sync()
