-- 服务端端口隔离、桩构造与单例备份恢复夹具（供 runtime_ports_stop_test 使用，ADR-0047）。
local RunService = game:GetService("RunService") ---@type any
local Fixture = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return Fixture
end

local GameCfg = require("common.rules.game_cfg")
local PlatformHost = require("server.host.platform_host")
local PlayerDataHost = require("server.host.player_data_host")
local SaveHost = require("server.host.save_host")
local FishCarrier = require("server.host.fish_carrier")

---@return table
function Fixture.make_remote_stub()
    local events = {}
    return {
        events = events,
        get_re = function(_, name)
            local ev = events[name]
            if not ev then
                local conns = {}
                ---@type any
                local ev_tbl = {
                    conns = conns,
                    clients = {},
                    broadcasts = {},
                    OnServerEvent = {
                        Connect = function(_, fn)
                            local c = {
                                fn = fn,
                                connected = true,
                                Disconnect = function(conn) conn.connected = false end,
                            }
                            conns[#conns + 1] = c
                            return c
                        end,
                        Fire = function(_, ...)
                            for _, c in ipairs(conns) do
                                if c.connected then c.fn(...) end
                            end
                        end,
                    },
                    FireClient = function(self, player, payload)
                        self.clients[#self.clients + 1] = { player = player, payload = payload }
                    end,
                    FireAllClients = function(self, payload)
                        self.broadcasts[#self.broadcasts + 1] = payload
                    end,
                }
                ev = ev_tbl
                events[name] = ev
            end
            return ev
        end,
        check_recd = function() return false end,
    }
end

---@param proto table?
---@param extra table?
---@param omit_keys table<string, boolean>?
---@return any
function Fixture.make_isolated_host(proto, extra, omit_keys)
    local inst = {}
    for k, v in pairs(proto or {}) do
        if type(v) == "function" and not (omit_keys and omit_keys[k]) then
            inst[k] = v
        end
    end
    for k, v in pairs(extra or {}) do
        inst[k] = v
    end
    return inst
end

---@return table archive_store, table purchase_conns, fun() restore_globals
function Fixture.setup_offline_env(live_active)
    local saved_game = rawget(_G, "game")
    local saved_v3 = rawget(_G, "Vector3")
    local saved_color = rawget(_G, "Color")
    local saved_re = rawget(_G, "RemoteEvent")
    local purchase_conns = {}
    local mem_store = {}
    local archive_store = {
        GetAsync = function(_, k) return mem_store[k] end,
        SetAsync = function(_, k, v) mem_store[k] = v return true end,
        UpdateAsync = function(_, k, fn)
            local nv = fn(mem_store[k])
            if nv ~= nil then mem_store[k] = nv end
            return nv
        end,
    }
    if not live_active then
        if saved_v3 == nil then rawset(_G, "Vector3", { New = function(x, y, z) return { x = x, y = y, z = z } end }) end
        if saved_color == nil then rawset(_G, "Color", { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }) end
        rawset(_G, "RemoteEvent", saved_re or {
            New = function()
                return { OnServerEvent = { Connect = function() return { Disconnect = function() end } end }, FireClient = function() end, FireAllClients = function() end }
            end,
        })
        local run_svc = { IsStudio = function() return true end, IsServer = function() return true end, IsClient = function() return false end }
        local task_svc = { Spawn = function(_, fn) fn() end, Wait = function() end }
        local commodity_svc = {
            GoodsPurchaseCompleted = {
                Connect = function(_, fn)
                    local c = {
                        fn = fn,
                        connected = true,
                        Disconnect = function(conn) conn.connected = false end,
                    }
                    purchase_conns[#purchase_conns + 1] = c
                    return c
                end,
            },
        }
        rawset(_G, "game", {
            BindToClose = function() end,
            GetService = function(_, name)
                if name == "RunService" then return run_svc end
                if name == "Task" then return task_svc end
                if name == "CommodityService" then return commodity_svc end
                if name == "DataStoreService" then return { GetDataStore = function() return archive_store end } end
                if name == "Players" then return { GetPlayers = function() return {} end } end
                return nil
            end,
        })
    end
    local function restore_globals()
        if not live_active then
            rawset(_G, "game", saved_game)
            rawset(_G, "Vector3", saved_v3)
            rawset(_G, "Color", saved_color)
            rawset(_G, "RemoteEvent", saved_re)
        end
    end
    return archive_store, purchase_conns, restore_globals
end

---@param live_active boolean
---@param archive_store table
---@return table hosts, fun() restore_singletons
function Fixture.prepare_hosts(live_active, archive_store)
    local prev_damage_listener = FishCarrier.damage_listener
    local prev_carrier_remote = FishCarrier.remote
    local ServerRuntime = require("server.runtime.server_runtime") ---@type any
    local FishAi = require("server.host.fish_ai") ---@type any
    local AbilityAPI = require("server.host.ability_api") ---@type any
    local FishAbility = require("server.host.fish_ability") ---@type any
    local PlayerData = require("server.rules.player_data") ---@type any
    local PlayerGM = require("server.gameplay.player_tree.player_gm") ---@type any
    local SwingRegistry = require("server.rules.swing_registry") ---@type any

    local prev_current = ServerRuntime.current()
    local prev_fish_unit = FishAi.FishUnit
    local prev_behavior_services = AbilityAPI.behavior_services
    local prev_gm = {
        player_data = PlayerGM.player_data,
        save = PlayerGM.Save,
        cast = PlayerGM.cast,
        vitals = PlayerGM.Vitals,
        get_tree = PlayerGM.get_tree,
        remote = PlayerGM.remote,
        players_service = PlayerGM.players_service,
    }

    local pd_map = {}
    local player_data = live_active and Fixture.make_isolated_host(PlayerDataHost, {
        get_data_inst = function(_, p)
            local d = p and pd_map[p.UserId]
            if d and d.Player == p and d.inited and d.load_state == "ready" then return d end
        end,
        get_raw_data = function(_, p) return p and pd_map[p.UserId] or nil end,
        on_player_added = function(self, p)
            local current = pd_map[p.UserId]
            if current and current.Player == p then return end
            if current then self:on_player_removing(current.Player) end
            local d = PlayerData.new(p, nil, { zone_snapshot = self.zone_snapshot })
            pd_map[p.UserId] = d
            d:init(self.Save ~= nil)
            if self.Save then self.Save:load_into(p, d) end
        end,
        on_player_removing = function(self, p)
            local d = p and pd_map[p.UserId]
            if d and d.Player == p then
                pd_map[p.UserId] = nil
                if self.Save and type(self.Save.save_leaving) == "function" then self.Save:save_leaving(p, d) end
                d:destroy()
                if self.Save and type(self.Save.release_session) == "function" then self.Save:release_session(p.UserId, p) end
            end
        end,
        stop = function(self)
            for uid, d in pairs(pd_map) do
                pd_map[uid] = nil
                if type(d) == "table" and type(d.destroy) == "function" then pcall(d.destroy, d) end
            end
            self.Save, self.remote, self.push_item_bar, self.zone_snapshot = nil, nil, nil, nil
        end,
    }) or PlayerDataHost

    local hosts = {
        ServerRuntime = ServerRuntime,
        platform = live_active and Fixture.make_isolated_host(PlatformHost, { flows = {}, next_flow_id = 0 }, { shop_action = true }) or PlatformHost,
        player_data = player_data,
        save_host = live_active and Fixture.make_isolated_host(SaveHost, {
            game_cfg = GameCfg, player_data_cls = PlayerData,
            ledger = {}, pending = {}, flying = {}, sessions = {}, waiters = {},
            store_checked = true, Store = archive_store, _bind_to_close_registered = true,
            load_into = function() end,
        }, { on_ready = true, get_players = true }) or SaveHost,
        fish_ability = live_active and Fixture.make_isolated_host(FishAbility, {
            pending_fish_cleanup = {}, pending_fish_equip = {},
        }) or FishAbility,
        ability_api = live_active and Fixture.make_isolated_host(AbilityAPI, {
            behavior_services = {}, set_cast_guard = function() end,
        }) or AbilityAPI,
        fish_ai = live_active and Fixture.make_isolated_host(FishAi, {}) or FishAi,
        fish_carrier = live_active and Fixture.make_isolated_host(FishCarrier, {
            carriers = {}, subscribers = {},
        }, { damage_listener = true }) or FishCarrier,
    }

    local function restore_singletons()
        ServerRuntime.set_current(prev_current)
        FishAi.FishUnit = prev_fish_unit
        FishCarrier.damage_listener = prev_damage_listener
        FishCarrier.remote = prev_carrier_remote
        PlayerGM.configure(prev_gm)
        AbilityAPI.behavior_services = prev_behavior_services
        if live_active and prev_current and prev_current.life then
            AbilityAPI.set_cast_guard(function(unit, _index) return prev_current.life:can_cast(unit) end, "life")
        elseif not live_active then
            AbilityAPI.set_cast_guard(nil, "life")
        end
        if live_active and prev_current and prev_current.clock then
            SwingRegistry.set_clock(function() return prev_current.clock.now() end)
        end
    end

    return hosts, restore_singletons
end

return Fixture
