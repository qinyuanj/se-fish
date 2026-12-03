local GameCfg = require("common.game_cfg")
local ZoneMarkers = require("common.zone_markers")
local zone_snapshot = ZoneMarkers.resolve_baked(GameCfg)

local Number = require("common.number")
local SpokeClock = require("common.spoke_clock")
local Spoke = require("common.packages.spoke.api")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local CameraZoomView = require("client.views.camera_zoom_view")
local MainHudVitalsView = require("client.views.main_hud_vitals_view"); local MainHudEquipPopups = require("client.views.main_hud_equip_popups")
local MainHudItemBarView = require("client.views.main_hud_item_bar_view"); local MainHudActionButtonsView = require("client.views.main_hud_action_buttons_view"); local AttackView = require("client.views.attack_view")
local SurvivalOverlayView = require("client.views.survival_overlay_view"); local GroundLootView = require("client.views.ground_loot_view")
local FishCombatView = require("client.views.fish_combat_view"); local GrillView = require("client.views.grill_view"); local LotteryView = require("client.views.lottery_view")
local BlindboxView = require("client.views.blindbox_view"); local PlatformShopView = require("client.views.platform_shop_view"); local LotteryInteraction = require("client.views.lottery_interaction")
local FerryView = require("client.views.ferry_view")
local ReelOverlayView = require("client.views.reel_overlay_view"); local CastSourceView = require("client.views.cast_source_view"); local ShopView = require("client.views.shop_view")
local FishermanView = require("client.views.fisherman_view"); local CompendiumView = require("client.views.compendium_view"); local GuideView = require("client.views.guide_view")
local MessageView = require("client.views.message_view"); local StoryView = require("client.views.story_view"); local GMView = require("client.views.gm_view")
local HudMenuView = require("client.views.hud_menu_view")
local UnifiedMenuView = require("client.views.unified_menu_view")
local LootFeedView = require("client.views.loot_feed_view")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
InteractPromptArbiter.set_snapshot(zone_snapshot)
local SquadView = require("client.views.squad_view"); local GameUI = require("client.game_ui"); local ClientHostAdapter = require("client.host_adapter")
local Task = game:GetService("Task") ---@cast Task Task
local World = game:GetService("World") ---@cast World World
local Players = game:GetService("Players") ---@cast Players Players
local RunService = game:GetService("RunService") ---@type any

local ok_now, initial_now = pcall(function() return World:GetServerTime() end) ---@cast initial_now any
if not ok_now or not Number.is_finite_number(initial_now) then print("[client.main] 启动读取宿主时钟失败", tostring(initial_now)); initial_now = nil end; local client_clock = SpokeClock.new(initial_now)
local client_store, client_store_writer = ClientStore.new({ clock = client_clock })
client_store_writer:bind_host(nil, { zone_snapshot = zone_snapshot })
local fisherman_shared = {}
local grill_shared = GrillView.new_shared()
local host_services = ClientHostAdapter.new({
    store_writer = client_store_writer, game_ui = GameUI, players = Players,
    world = World, zone_snapshot = zone_snapshot, grill_shared = grill_shared,
})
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
    clear_bag = function(scope, target) host_services.send_gm({ action = "ClearInventory", scope = scope or "all", target = target }) end,
    reset_save = function(persist, target) host_services.send_gm({ action = "ResetSave", persist = persist == true, target = target }) end,
    preset = function(id, target) host_services.send_gm({ action = "ApplySavePreset", preset = id, target = target }) end,
    autosave = function(paused, target) host_services.send_gm({ action = "SetAutosavePaused", paused = paused == true, target = target }) end,
    status = function(target) host_services.send_gm({ action = "GetState", target = target }) end,
}
local studio_services = nil
if RunService and type(RunService.IsStudio) == "function" then
    local ok_studio, in_studio = pcall(function() return RunService:IsStudio() end) -- 探测 Studio 环境，失败按非 Studio 降级
    if not ok_studio then
        print("[client.main] RunService:IsStudio 调用失败，按非 Studio 处理:", tostring(in_studio))
    elseif in_studio == true then
        studio_services = host_services
    end
end
_G.ClientSpoke = studio_services
    and { Store = client_store, clock = client_store.clock, services = studio_services }
    or { Store = client_store, clock = client_store.clock }
_G.PlatformShop = _G.PlatformShop ---@type { open: fun(): boolean }?

local function get_players() return Players:GetPlayers() end
local function get_local_player() return Players.LocalPlayer end

local rescue_view_state = FishermanView.rescue_state({
    get_players = get_players, get_local_player = get_local_player,
    is_squad_member = function(user_id)
        local party = client_store.party:now()
        if party.state ~= "party" then return false end
        for _, row in ipairs(party.members) do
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
    if type(npc) ~= "table" or type(npc.ModelName) ~= "string" then return nil end
    local ok, unit = pcall(function() return World:FindFirstChild(npc.ModelName, true) end)
    if not ok or not unit then return nil end
    ---@type any
    local target = unit
    local ok_scale, scale = pcall(function() return target.Scale end) -- 静态化对象可能无 Scale 属性
    if not ok_scale or not scale then return nil end
    return { unit = target, baseScale = scale }
end

local function build_fisherman_models()
    local rows = {}
    for index, npc in ipairs(GameCfg.Interact.Fishermen) do
        local entry = find_fisherman_model(npc)
        if entry then rows[index] = entry end
    end
    return rows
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
    _G.PlatformShop = { open = host_services.open_platform_shop }
    local shop_anchors, fisherman_anchors, grill_anchors = build_anchors()
    RootView.mount(ui_root, client_store, {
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
            ctx.services.reel = hud_reel
            ctx.services.hud_bridge = hud_bridge
            scope:on_cleanup(function()
                ctx.services.reel = nil
                ctx.services.hud_bridge = nil
                hud_backpack_open:set(false)
                hud_open_popup:set(nil)
            end)
            return {
                CameraZoomView.spec(),
                ShopView.presentation_spec(),
                FishermanView.presentation_spec({
                    shared = fisherman_shared,
                    models = build_fisherman_models(),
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
            lottery_interaction = LotteryInteraction.spec(),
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
            fisherman = FishermanView.bubble_spec({ shared = fisherman_shared, anchors = fisherman_anchors }),
            grill = GrillView.bubble_spec({ shared = grill_shared, anchors = grill_anchors }),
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

host_services.request_initial_sync()
