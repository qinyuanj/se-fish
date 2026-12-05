local RunService = game:GetService("RunService") ---@cast RunService RunService?
local Players = game:GetService("Players") ---@cast Players Players?
local WorldService = game:GetService("World") ---@cast WorldService World?
local REUtil = require("common.host.re_util")
local Protocol = require("common.rules.protocol")
local SpokeClock = require("common.rules.spoke_clock")
local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")
local zone_snapshot = ZoneMarkers.resolve_baked(GameCfg)
local Number = require("common.rules.number")
local AbilityAPI = require("server.host.ability_api")
local ServerRuntime = require("server.runtime.server_runtime")
local PlayerDataHost = require("server.host.player_data_host")
local SaveHost = require("server.host.save_host")
local PlatformHost = require("server.host.platform_host")
local FishCarrier = require("server.host.fish_carrier")
local FishAi = require("server.host.fish_ai")
local FishAbility = require("server.host.fish_ability")
local InteractionPoints = require("server.host.interaction_points")
InteractionPoints.zone_snapshot = zone_snapshot
local WorldSignalRouter = require("server.host.world_signal_router")
---@type any
local WorldRuntime

local function serverNow()
    local ok, now = pcall(function()
        if not WorldService then error("World service unavailable") end
        return WorldService:GetServerTime()
    end)
    if ok and Number.is_finite_number(now) then return now end
    print("[server.main] 读取宿主时钟失败", tostring(now)); return nil
end

local ModifierPackageApi = require("server.packages.modifier_system.api")
local AbilityPackageApi = require("server.packages.ability_system.api")

local activeCastGuards = {}
local function registerCastGuard(guard)
    activeCastGuards[guard] = true
    return function()
        activeCastGuards[guard] = nil
    end
end
if type(AbilityAPI.set_cast_guard) == "function" then
    AbilityAPI.set_cast_guard(function(unit, abilityIndex)
        for guard in pairs(activeCastGuards) do
            if guard(unit, abilityIndex) ~= true then return false end
        end
        return true
    end, "main")
end

local function applyDotHit(target, damage, source)
    local life = WorldRuntime and WorldRuntime.life
    if life then
        life:apply_hit(life:new_hit(source, "dot"), target, damage)
    end
end

local function safeService(name)
    if not game or type(game.GetService) ~= "function" then return nil end
    local ok, svc = pcall(game.GetService, game, name) -- 启动期探测可选服务（Task/ArchiveService/StoryService），不可用按 nil 降级
    return ok and svc or nil
end

local server_clock = SpokeClock.new(serverNow())
local server_remote = type(REUtil.new) == "function" and REUtil.new() or REUtil
local router = WorldSignalRouter.new({
    clock = server_clock,
    remote = server_remote,
    is_leaving = function(user_id)
        return WorldRuntime ~= nil and WorldRuntime:is_leaving(user_id)
    end,
})
WorldSignalRouter.set_default(router)

WorldRuntime = ServerRuntime.new({
    clock = server_clock,
    random = math.random,
    ports = {
        net = {
            router = router,
            remote = router.remote,
            on_item_bar_state = function(player, snapshot)
                router.remote:send(player, Protocol.S2C.ItemBarState, snapshot)
            end,
            bind_weapon_action = function(dispatch)
                router:bind_re(Protocol.C2S.WeaponAction, { cooldown = GameCfg.Ability.GunShared.ActionCooldownSec }, dispatch)
            end,
            bind_squad_action = function(dispatch)
                router:bind_re(Protocol.C2S.SquadAction, { cooldown = GameCfg.Squad.ActionCooldownSec }, dispatch)
            end,
            bind_squad_state_request = function(dispatch)
                router:bind_re(Protocol.C2S.SquadStateRequest, { cooldown = GameCfg.Squad.StateCooldownSec }, dispatch)
            end,
            bind_ferry_action = function(dispatch)
                router:bind_re(Protocol.C2S.FerryAction, { cooldown = GameCfg.Items.ActionCooldownSec, require_table = true }, dispatch)
            end,
            bind_grill_action = function(dispatch)
                router:bind_re(Protocol.C2S.GrillAction, { cooldown = GameCfg.Items.ActionCooldownSec, require_table = true }, dispatch)
            end,
            bind_shop_action = function(dispatch)
                router:bind_re(Protocol.C2S.ShopAction, { cooldown = GameCfg.Items.ActionCooldownSec }, dispatch)
            end,
            bind_interact_action = function(dispatch)
                router:bind_re(Protocol.C2S.InteractAction, { cooldown = GameCfg.Items.ActionCooldownSec }, dispatch)
            end,
            bind_survival_action = function(dispatch)
                router:bind_re(Protocol.C2S.SurvivalAction, { cooldown = GameCfg.Items.ActionCooldownSec, require_table = true }, dispatch)
            end,
            bind_special_item_action = function(onAction, onQuery)
                router:bind_re(Protocol.C2S.SpecialItemAction, { require_table = true }, onAction)
                router:bind_re(Protocol.C2S.SpecialItemStateRequest, nil, onQuery)
            end,
            bind_loot_request = function(dispatch)
                router:bind_re(Protocol.C2S.RequestLoot, { cooldown = GameCfg.Items.ActionCooldownSec }, dispatch)
            end,
            bind_item_bar_action = function(onAction, onRequest)
                router:bind_re(Protocol.C2S.ItemBarAction, { require_table = true }, onAction)
                router:bind_re(Protocol.C2S.RequestItemBar, { cooldown = GameCfg.Items.ActionCooldownSec }, onRequest)
            end,
            bind_lottery_action = function(dispatch)
                router:bind_re(Protocol.C2S.LotteryAction, { cooldown = GameCfg.Lottery.ActionCooldownSec }, dispatch)
                router:bind_re(Protocol.C2S.LotteryStateRequest, { cooldown = GameCfg.Lottery.ActionCooldownSec }, function(player)
                    if WorldRuntime then WorldRuntime:lottery_state(player) end
                end)
            end,
            bind_blindbox_action = function(dispatch)
                router:bind_re(Protocol.C2S.BlindboxAction, { cooldown = GameCfg.Blindbox.ActionCooldownSec }, dispatch)
                router:bind_re(Protocol.C2S.BlindboxStateRequest, { cooldown = GameCfg.Blindbox.ActionCooldownSec }, function(player)
                    if WorldRuntime then WorldRuntime:blindbox_state(player) end
                end)
            end,
            bind_cast_action = function(dispatch)
                router:bind_re(Protocol.C2S.CastAction, { require_table = true }, dispatch)
                router:bind_re(Protocol.C2S.RequestCastState, { cooldown = GameCfg.Items.ActionCooldownSec }, function(player)
                    dispatch(player, { action = "Request" })
                end)
            end,
            bind_reel_action = function(dispatch)
                router:bind_re(Protocol.C2S.ReelAction, { cooldown = GameCfg.Items.ActionCooldownSec, require_table = true }, function(player, payload)
                    dispatch(player, "click", payload)
                end)
                router:bind_re(Protocol.C2S.CloseReel, { cooldown = GameCfg.Items.ActionCooldownSec, require_table = true }, function(player, payload)
                    dispatch(player, "close", payload)
                end)
            end,
        },
        storage = {
            save = SaveHost,
            player_data = PlayerDataHost,
            platform = PlatformHost,
            delivery_epoch = tostring({}),
        },
        world_query = {
            zone_snapshot = zone_snapshot,
            world_service = WorldService,
            players_service = Players,
            physics = game:GetService("PhysicsService"),
            task_service = safeService("Task"),
            archive_service = safeService("ArchiveService"),
            story_service = safeService("StoryService"),
            lottery_in_range = function(player)
                local cfg = GameCfg.Lottery
                return InteractionPoints:in_range(player, {
                    AnchorNames = cfg.machine_anchors(zone_snapshot), Radius = cfg.Radius, Slack = cfg.Slack,
                })
            end,
            fish_units = function()
                return WorldRuntime and WorldRuntime.fish_host.Fish or {}
            end,
            create_unit = function(unit_type, props)
                return WorldService and WorldService:CreateUnit(unit_type, props) or nil
            end,
        },
        combat = {
            ability = { cast_ability = AbilityAPI.cast_ability },
            ability_api = AbilityAPI,
            fish_ability = FishAbility,
            fish_ai = FishAi,
            fish_carrier = FishCarrier,
            register_cast_guard = registerCastGuard,
            ai = {
                start = function(_, fish_id)
                    local host = WorldRuntime and WorldRuntime.fish_host
                    local fish = host and host.Fish[fish_id]
                    if not fish then return false end
                    return FishAi:attach(fish) == true
                end,
                stop = function(_, fish_id)
                    local host = WorldRuntime and WorldRuntime.fish_host
                    local fish = host and host.Fish[fish_id]
                    if fish then FishAi:remove(fish) end
                    return true
                end,
                command = function(_, fish, ...)
                    return FishAi:command(fish, ...)
                end,
            },
            player_effects = {
                on_dot_tick = function(pt, _kind, damage, source)
                    applyDotHit(pt.player, damage, source)
                end,
            },
            modifier_leaf = { modifier_api = ModifierPackageApi },
            ability_leaf = {
                ability_api = AbilityPackageApi,
                attach_anchor = AbilityAPI.attach_anchor,
                register_cast_guard = registerCastGuard,
            },
            entity_modifiers = {
                modifier_api = ModifierPackageApi,
                on_dot_tick = function(target, _kind, damage, source)
                    local ref = type(target) == "table" and target.ref or target
                    applyDotHit(ref, damage, source)
                end,
            },
        },
    },
})
ServerRuntime.set_current(WorldRuntime)

---@type table<any, any[]>
local player_signal_conns = {}
local function disconnect_player_signals(user_id)
    local list = player_signal_conns[user_id]
    if list == nil then return end
    player_signal_conns[user_id] = nil
    for i = #list, 1, -1 do
        local conn = list[i]
        if conn and type(conn.Disconnect) == "function" then
            pcall(conn.Disconnect, conn) -- 玩家离场或关服时断开 LoseClient/OnRelay 句柄
        end
    end
end

local function bind_player_signals(player)
    if not player or player.UserId == nil then return end
    local uid = player.UserId
    disconnect_player_signals(uid)
    local conns = {}
    local ok_lc, lc_sig = pcall(function() return player.LoseClient end) -- 探测可选引擎信号 Player.LoseClient
    if ok_lc and lc_sig ~= nil and type(lc_sig.Connect) == "function" then
        local conn = lc_sig:Connect(function()
            WorldRuntime:on_player_lose_client(player)
        end)
        if conn ~= nil then conns[#conns + 1] = conn end
    end
    local ok_or, or_sig = pcall(function() return player.OnRelay end) -- 探测可选引擎信号 Player.OnRelay
    if ok_or and or_sig ~= nil and type(or_sig.Connect) == "function" then
        local conn = or_sig:Connect(function()
            WorldRuntime:on_player_relay(player)
        end)
        if conn ~= nil then conns[#conns + 1] = conn end
    end
    if #conns > 0 then player_signal_conns[uid] = conns end
end

local function HandlePlayerAdded(player)
    bind_player_signals(player)
    WorldRuntime:on_player_added(player)
end

local function HandlePlayerRemoving(player)
    if player and player.UserId ~= nil then
        disconnect_player_signals(player.UserId)
    end
    WorldRuntime:on_player_removing(player)
end
local function HandleTimeUpdate(deltaTime)
    local now = serverNow()
    if now == nil then WorldRuntime:step(deltaTime) else WorldRuntime:step(deltaTime, now) end
end

---@param signal any
---@param fn function
---@return any
local function connect_signal(signal, fn)
    if signal and signal.Connect then
        return signal:Connect(fn)
    end
    return nil
end

if Players then
    connect_signal(Players.PlayerAdded, HandlePlayerAdded)
    connect_signal(Players.PlayerRemoving, HandlePlayerRemoving)
    for _, player in pairs(Players:GetPlayers()) do
        HandlePlayerAdded(player)
    end
end

if game ~= nil and type(game.BindToClose) == "function" then
    local ok_close, err_close = pcall(function()
        game:BindToClose(function()
            for uid in pairs(player_signal_conns) do
                disconnect_player_signals(uid)
            end
        end)
    end) -- 关服清理玩家重连/失联信号句柄
    if not ok_close then print("[server.main] BindToClose 绑定玩家信号清理失败", tostring(err_close)) end
end

WorldRuntime:start()
WorldRuntime:mark_started()
if RunService then
    connect_signal(RunService.Heartbeat, HandleTimeUpdate)
end

return WorldRuntime
