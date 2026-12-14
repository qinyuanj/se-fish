-- 服务端 ServerRuntime 共享测试宿主夹具：
-- 为 tests/native/spec/server_*_test.lua 提供统一的 RemoteEvent 总线、
-- 玩家/角色/控制器/单位/存档替身、ServerRuntime 启动器与引擎沙盒，消除重复样板。

local GameCfg = require("common.rules.game_cfg")
local PlayerData = require("server.rules.player_data")
local ServerRuntime = require("server.runtime.server_runtime")
local SpokeClock = require("common.rules.spoke_clock")
local ModuleCache = require("tests.support.module_cache")
local signal = require("tests.support.signal_double")

local M = { signal = signal }
local ENGINE_DEFAULT_MAX_HEALTH = 100

local DEFAULT_ENGINE_GLOBALS = {
  Vector3 = function() return { New = function(x, y, z) return { x = x or 0, y = y or 0, z = z or 0 } end } end,
  Color = function() return { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end } end,
  Quaternion = function()
    return {
      Identity = function() return { x = 0, y = 0, z = 0, w = 1 } end,
      FromEulerAngles = function() return { GetForward = function() return { x = 0, y = 0, z = 1 } end } end,
    }
  end,
  Enums = function()
    return {
      AnimationPriority = { Action = 2 },
      ControllerStateType = { EggyRoll = "EggyRoll", EggyRush = "EggyRush" },
      SkeletalSocketType = { Spine = "socket_body" },
    }
  end,
}

function M.vec(x, y, z) return { x = x or 0, y = y or 0, z = z or 0 } end

function M.silent_logger()
  local entries = {}
  return {
    entries = entries,
    error = function(_, msg) entries[#entries + 1] = msg end,
    info = function(_, msg) entries[#entries + 1] = msg end,
  }
end

function M.engine_globals(names)
  local patch = {}
  for _, name in ipairs(names or { "Vector3", "Color", "Quaternion", "Enums" }) do
    if DEFAULT_ENGINE_GLOBALS[name] then patch[name] = DEFAULT_ENGINE_GLOBALS[name]() end
  end
  return patch
end

function M.patch_globals(patch)
  local saved = {}
  for k, v in pairs(patch or {}) do
    saved[k] = rawget(_G, k)
    rawset(_G, k, v)
  end
  local done = false
  return function()
    if done then return end
    done = true
    for k in pairs(patch or {}) do rawset(_G, k, saved[k]) end
  end
end

function M.with_globals(patch, fn)
  local restore = M.patch_globals(patch)
  local ok, res = pcall(fn)
  restore()
  if not ok then error(res, 0) end
  return res
end

function M.clear_modules(names)
  for _, name in ipairs(names or {}) do package.loaded[name] = nil end
end

function M.track_frame_subscriptions(runtime)
  local on_frame = runtime.clock.on_frame
  local orig_sub, active = on_frame.subscribe, 0
  on_frame.subscribe = function(self, cb)
    local h = orig_sub(self, cb)
    local orig_dispose, counted = h.dispose, true
    active = active + 1
    h.dispose = function(d)
      if counted then counted = false; active = active - 1 end
      return orig_dispose(d)
    end
    return h
  end
  return function() return active end
end

function M.remote(opts)
  opts = opts or {}
  local events, on_client, on_broadcast = {}, opts.on_client, opts.on_broadcast
  local function get_channel(name)
    local ch = events[name]
    if not ch then
      ch = {
        clients = {}, broadcasts = {},
        OnServerEvent = signal(), OnClientEvent = signal(), FireServer = function() end,
        FireClient = function(self, target, payload)
          self.clients[#self.clients + 1] = { player = target, value = payload }
          if on_client then on_client(name, target, payload) end
        end,
        FireAllClients = function(self, payload)
          self.clients[#self.clients + 1] = { player = "all", value = payload }
          self.broadcasts[#self.broadcasts + 1] = payload
          if on_broadcast then on_broadcast(name, payload) end
        end,
      }
      events[name] = ch
    end
    return ch
  end
  local bus = { events = events, check_recd = opts.check_recd or function() return false end }
  function bus:get_re(name) return get_channel(name) end
  function bus:channel(name) return get_channel(name) end
  function bus:fire(name, player, ...) return get_channel(name).OnServerEvent:Fire(player, ...) end
  function bus:bind(name)
    return function(dispatch)
      get_channel(name).OnServerEvent:Connect(function(player, payload) dispatch(player, payload) end)
    end
  end
  function bus:client_values(name, player)
    local out = {}
    for _, row in ipairs(events[name] and events[name].clients or {}) do
      if player == nil or row.player == player then out[#out + 1] = row.value end
    end
    return out
  end
  function bus:last_client(name, player)
    local found
    for _, row in ipairs(events[name] and events[name].clients or {}) do
      if player == nil or row.player == player then found = row.value end
    end
    return found
  end
  return bus
end

function M.unit_tracker(opts)
  opts = opts or {}
  local units, tracker = {}, nil
  tracker = { units = units, seq = 0 }
  function tracker.create(kind, props)
    if opts.before_create then opts.before_create(kind, props) end
    tracker.seq = tracker.seq + 1
    local id = tracker.seq
    local unit = {
      id = id, Id = id, UnitId = id, kind = kind, Kind = kind, UnitType = kind,
      Name = props and props.Name, Parent = props and props.Parent,
      Position = props and props.Position or M.vec(10, 2, -18),
      Rotation = { GetForward = function() return M.vec(0, 0, 1) end },
      props = props, attrs = {}, attaches = {}, destroyed = false, Destroyed = false, ModelVisible = true,
      StartposAttach = function(self, target, socket, offset)
        self.attaches[#self.attaches + 1] = { target = target, socket = socket, offset = offset }
      end,
      SetAttribute = function(self, k, v) self.attrs[k] = v end,
      GetAttribute = function(self, k) return self.attrs[k] end,
      FindFirstChild = function() return nil end,
      Destroy = function(self) self.destroyed = true; self.Destroyed = true end,
    }
    if opts.copy_props and type(props) == "table" then
      for k, v in pairs(props) do unit[k] = v end
    end
    if opts.lift_signals then
      unit.AddNoCollisionPairWithUnit = function() end
      unit.OnLiftedBegin, unit.OnLiftedEnd = signal(), signal()
      if props and props.EnableController then
        unit.Controller = M.controller({ max_health = 300, health = 300 })
      end
    end
    units[#units + 1] = unit
    return unit
  end
  function tracker:alive_count(prefix)
    local n = 0
    for _, u in ipairs(units) do
      if not u.Destroyed and not u.destroyed and (not prefix or tostring(u.Name):sub(1, #prefix) == prefix) then
        n = n + 1
      end
    end
    return n
  end
  return tracker
end

local function make_players_service(list)
  return {
    PlayerAdded = signal(),
    PlayerRemoving = signal(),
    GetPlayers = function() return list end,
    GetPlayerFromCharacter = function(_, ch)
      for _, p in ipairs(list) do if p.Character == ch then return p end end
      return nil
    end,
  }
end

function M.controller(opts)
  opts = opts or {}
  if opts.strict_engine then
    local max_hp = opts.max_health or ENGINE_DEFAULT_MAX_HEALTH
    local st = {
      health = opts.health or max_hp, max_health = max_hp,
      walk_speed = opts.walk_speed or 16, jump_power = opts.jump_power or 23,
      dead = false, reborns = 0,
    }
    local sigs = { HealthChanged = signal(), Died = signal(), OnReborn = signal() }
    local api = { HealthChanged = sigs.HealthChanged, Died = sigs.Died, OnReborn = sigs.OnReborn }
    local function set_health(v)
      if st.dead then return end
      local clamped = math.max(0, math.min(v, st.max_health))
      if clamped == st.health then return end
      st.health = clamped
      sigs.HealthChanged:Fire(st.health)
      if st.health <= 0 then st.dead = true; sigs.Died:Fire() end
    end
    function api.TakeDamage(_, amount) set_health(st.health - amount) end
    function api.GetState() return st.dead and "Dead" or "Idle" end
    function api.Reborn()
      st.reborns = st.reborns + 1; st.dead = false; st.health = st.max_health
      sigs.OnReborn:Fire()
    end
    local GET = { Health = "health", MaxHealth = "max_health", WalkSpeed = "walk_speed", JumpPower = "jump_power", reborns = "reborns" }
    return setmetatable({}, {
      __index = function(_, k) local f = GET[k]; if f then return st[f] end; return api[k] end,
      __newindex = function(_, k, v)
        if k == "Health" then set_health(v)
        elseif k == "MaxHealth" then st.max_health = v; if st.health > v then st.health = v end
        elseif k == "WalkSpeed" then st.walk_speed = v
        elseif k == "JumpPower" then st.jump_power = v
        elseif type(v) == "function" then api[k] = v end
      end,
    })
  end

  local max_hp = opts.max_health or GameCfg.Vitals.MaxHealth
  local ctrl = {
    Health = opts.health or max_hp, MaxHealth = max_hp,
    WalkSpeed = opts.walk_speed or 16, JumpPower = opts.jump_power or 23,
    GravityEnabled = true, reborns = 0, reborn_count = 0,
    HealthChanged = signal(), Died = signal(), OnReborn = signal(),
  }
  function ctrl:TakeDamage(amount)
    self.Health = math.max(0, self.Health - amount)
    self.HealthChanged:Fire(self.Health)
    if self.Health <= 0 then self.Died:Fire() end
  end
  function ctrl:Reborn()
    self.reborns = self.reborns + 1; self.reborn_count = self.reborn_count + 1
    self.Health = self.MaxHealth; self.OnReborn:Fire()
  end
  if opts.state_enabled then
    local enabled = {}
    for k, v in pairs(opts.state_enabled) do enabled[k] = v end
    ctrl.state_enabled = enabled
    ctrl.SetStateEnabled = function(_, state, flag) enabled[state] = flag end
  end
  return ctrl
end

function M.character(opts)
  opts = opts or {}
  local ctrl = opts.controller or M.controller(opts)
  local ch = {
    Name = opts.character_name or opts.name or "Hero",
    Position = opts.position or M.vec(opts.x, opts.y, opts.z),
    Size = { y = 2 },
    Rotation = { GetForward = function() return M.vec(opts.fx or 0, 0, opts.fz or 1) end },
    Controller = ctrl, attrs = {}, scale = 1,
  }
  function ch:GetAttribute(k) return self.attrs[k] end
  function ch:SetAttribute(k, v) self.attrs[k] = v end
  function ch:SetScale(v) self.scale = v.x end
  function ch:GetChildren() return {} end
  if opts.appearance then
    ch.Calls, ch.Units = {}, {}
    ch.EggyAppearance = {
      BindAppearance = function(_, a, s, o, r, sc) ch.Calls[#ch.Calls + 1] = { "bind", a, s, o, r, sc }; return 77 end,
      UnbindAppearance = function(_, id) ch.Calls[#ch.Calls + 1] = { "unbind", id }; return true end,
      SetAppearanceByAssetId = function(_, a) ch.Calls[#ch.Calls + 1] = { "skin", a }; return true end,
      ResetAppearance = function() ch.Calls[#ch.Calls + 1] = { "resetSkin" }; return true end,
    }
  end
  if opts.animator then
    local anims, tracks, evs = {}, {}, {}
    ch.played_anims, ch.played_tracks, ch.anim_events = anims, tracks, evs
    ch.Animator = {
      LoadAnimation = function(_, anim)
        anims[#anims + 1] = anim
        local tr = {
          anim = anim, Looped = false, Priority = nil, played = 0, stopped = 0, stop_fade = nil,
          Play = function(self) self.played = self.played + 1; evs[#evs + 1] = { op = "play", anim = anim, looped = self.Looped, track = self } end,
          Stop = function(self, fade) self.stopped = self.stopped + 1; self.stop_fade = fade; evs[#evs + 1] = { op = "stop", anim = anim, fade = fade, track = self } end,
        }
        tracks[#tracks + 1] = tr
        return tr
      end,
    }
  end
  if opts.lift then
    function ctrl:Lift(body) if body and body.OnLiftedBegin then body.OnLiftedBegin:Fire(ch) end end
  end
  return ch
end

function M.player(id, opts)
  opts = opts or {}
  local p = {
    UserId = id, Name = opts.name or ("p" .. tostring(id)), attrs = {},
    CharacterAdded = signal(), CharacterRemoving = signal(),
    Character = opts.character == false and nil or (opts.character or M.character(opts)),
  }
  function p:SetAttribute(k, v) self.attrs[k] = v end
  function p:GetAttribute(k) return self.attrs[k] end
  return p
end

function M.ready_data(player, ov)
  ov = ov or {}
  local containers = {
    [GameCfg.Items.ContainerId.ItemBar] = ov.item_bar or {},
    [GameCfg.Items.ContainerId.Backpack] = ov.backpack or {},
  }
  return {
    Player = player, inited = ov.inited ~= false, load_state = ov.load_state or "ready",
    data = {
      coin = ov.coin or 0, Zone = ov.zone or "fishPond", selected_slot = ov.selected_slot,
      upgrade_level = ov.upgrade_level or 0, containers = containers,
      Bait = ov.bait or {}, weapons = ov.weapons or {},
    },
    extra = {
      growth = {
        potions = { item168 = ov.body_potions or 0, item167 = ov.speed_potions or 0 },
        upgrades = ov.upgrades or {},
      },
      inventory = { selection = { held = ov.held or {} } },
      survival = {
        health = ov.health or GameCfg.Vitals.MaxHealth, hunger = ov.hunger or GameCfg.Vitals.MaxHunger,
        downed = ov.downed == true, dead = ov.dead == true,
        weakRemaining = ov.weak_remaining or 0, downedRemaining = ov.downed_remaining or 0, deadRemaining = ov.dead_remaining or 0,
      },
      cooldowns = ov.cooldowns or {}, squad = ov.squad,
    },
    item_count = function(self, item_id)
      local total = 0
      for _, c in pairs(self.data.containers) do
        for _, e in pairs(c) do if e.itemId == item_id and (e.count or 0) > 0 then total = total + e.count end end
      end
      return total
    end,
    consume_item = function(self, item_id)
      for _, c in pairs(self.data.containers) do
        for _, e in pairs(c) do
          if e.itemId == item_id and (e.count or 0) > 0 then e.count = e.count - 1; return true end
        end
      end
      return false
    end,
    magazine_size = function(self, base) return GameCfg.Shop.magazine_size(base, self.extra.growth.upgrades.magazine or 0) end,
  }
end

function M.save_stub(opts)
  opts = opts or {}
  local seq, expected = 0, opts.expected_data
  return {
    resolve_request = function(_, player, current, kind, request_id)
      if (expected ~= nil and current ~= expected) or type(request_id) ~= "number" then return nil, "invalid" end
      seq = seq + 1
      if opts.on_resolve then opts.on_resolve(player, current, kind, request_id, seq) end
      return { id = tostring(player.UserId) .. ":" .. seq, sequence = seq, kind = kind, request_key = kind .. ":" .. request_id }, "new"
    end,
    execute = function(_, _, current, _, transform, done)
      if expected ~= nil and current ~= expected then return false, "invalid" end
      local ok, result, reason = pcall(transform, current)
      done(ok and type(result) == "table", ok and type(result) == "table" and result or (ok and reason or tostring(result)))
      return true
    end,
  }
end

function M.start(opts)
  opts = opts or {}
  local now = opts.initial_now or opts.now or 1000
  local clock = opts.clock or SpokeClock.new(now)
  local remote = opts.remote or M.remote(opts.remote_opts)
  local units = opts.units or M.unit_tracker(opts.unit_opts)
  local players_list, datas = {}, {}
  local rt_opts = {
    clock = clock, initial_now = now, remote = remote,
    player_data = opts.player_data or { get_data_inst = function(_, p) return datas[p.UserId] end },
    players = opts.players or function() return players_list end,
    players_service = opts.players_service or make_players_service(players_list),
    create_unit = opts.create_unit or units.create,
  }
  for k, v in pairs(opts.runtime_opts or {}) do rt_opts[k] = v end
  local runtime = ServerRuntime.new(rt_opts)
  runtime:start(); runtime:mark_started()

  local env = {
    runtime = runtime, clock = clock, remote = remote, events = remote.events,
    units = units, created = units.units, players = players_list, datas = datas,
  }
  function env:add(player, data)
    data = data or PlayerData.new(player, nil, { zone_snapshot = rt_opts.zone_snapshot })
    if not data.inited then data:init() end
    data.load_state, data.Player, datas[player.UserId] = "ready", player, data
    local seen = false
    for _, p in ipairs(players_list) do if p == player then seen = true; break end end
    if not seen then players_list[#players_list + 1] = player end
    runtime:on_player_added(player)
    return data, runtime:on_save_ready(player, data)
  end
  function env:remove(player)
    runtime:on_player_removing(player); datas[player.UserId] = nil
    for i, p in ipairs(players_list) do if p == player then table.remove(players_list, i); break end end
  end
  function env:tree(player) return runtime:get_player_tree(type(player) == "table" and player.UserId or player) end
  function env:advance(s) clock:advance(s) end
  function env:step(dt, t) runtime:step(dt, t) end
  function env:fire(name, p, ...) return remote:fire(name, p, ...) end
  function env:last(name, p) return remote:last_client(name, p) end
  function env:values(name, p) return remote:client_values(name, p) end
  function env:alive_units(prefix) return units:alive_count(prefix) end
  function env:shutdown() runtime:shutdown() end
  return env
end

function M.engine_env(opts)
  opts = opts or {}
  local now = opts.now or 1000
  local queue, values, players_list, datas = {}, {}, {}, {}
  local remote = opts.remote or M.remote(opts.remote_opts)
  local units = opts.units or M.unit_tracker(opts.unit_opts)
  local heartbeat = signal()
  local players_service = make_players_service(players_list)
  local env
  local store = {
    GetAsync = function(_, k) return values[k] end,
    UpdateAsync = function(_, k, fn) local v = fn(values[k]); if v then values[k] = v end; return v end,
    SetAsync = function(_, k, v) values[k] = v end,
  }
  local world_service = {
    GetServerTime = function()
      if opts.get_server_time then return opts.get_server_time() end
      if opts.use_runtime_clock and env.runtime then return env.runtime.clock.now() end
      return now
    end,
    FindFirstChild = opts.find_first_child or function() return nil end,
    GetChildren = function() return {} end,
    CreateUnit = function(_, kind, props) return units.create(kind, props) end,
    CreateAsset = function(_, preset)
      local u = { Preset = preset, Destroyed = false, attrs = {} }
      function u:Destroy() self.Destroyed = true end
      function u:SetAttribute(k, v) self.attrs[k] = v end
      function u:GetAttribute(k) return self.attrs[k] end
      function u:FindFirstChild() return nil end
      return { u }
    end,
  }
  local services = {
    Task = {
      Spawn = function(_, fn) if opts.sync_task then if fn then fn() end else queue[#queue + 1] = fn end end,
      Delay = function() end, Wait = function() end,
    },
    DataStoreService = { GetDataStore = function() return store end },
    World = world_service, Players = players_service, PhysicsService = {},
    RunService = { Heartbeat = heartbeat, IsServer = function() return true end, IsClient = function() return false end },
  }
  local gpatch = { game = { BindToClose = function() end, GetService = function(_, n) return services[n] or {} end } }
  if opts.install_reutil then gpatch.REUtil = remote end
  if opts.install_remote_event then
    gpatch.RemoteEvent = { New = function(n) return n and remote:get_re(n) or M.remote():get_re("anon") end }
  end
  if opts.engine_globals then
    for k, v in pairs(M.engine_globals(opts.engine_globals)) do gpatch[k] = v end
  end
  local restore_globals = M.patch_globals(gpatch)
  local saved_debug, saved_slot, saved_re_mod = GameCfg.Debug, GameCfg.Save.QaSlot, package.loaded["common.host.re_util"]
  if opts.debug ~= nil then GameCfg.Debug = opts.debug end
  if opts.qa_slot ~= nil then GameCfg.Save.QaSlot = opts.qa_slot end
  if opts.install_reutil then package.loaded["common.host.re_util"] = remote end

  env = {
    queue = queue, tasks = queue, values = values, store = store, players = players_list, datas = datas,
    players_service = players_service, world_service = world_service, services = services,
    heartbeat = heartbeat, remote = remote, events = remote.events, units = units, created = units.units,
  }
  function env:now() return now end
  function env:set_now(t) now = t end
  function env:tick(dt) now = now + dt; heartbeat:Fire(dt) end
  function env:drain(limit)
    local steps = 0
    while #queue > 0 do
      steps = steps + 1
      assert(steps < (limit or 100), "异步任务未收敛")
      table.remove(queue, 1)()
    end
  end
  function env:load_host(path) return ModuleCache.loadfile(path)() end
  function env:mount_runtime(rt_opts)
    local pd_mod = self:load_host("server/rules/player_data.lua")
    local save = self:load_host("server/host/save_host.lua")
    if rt_opts and rt_opts.zone_snapshot then save.zone_snapshot = rt_opts.zone_snapshot end
    self.player_data_mod, self.save = pd_mod, save
    local cfg = {
      initial_now = now, remote = remote, save = save,
      player_data = { get_data_inst = function(_, p) return datas[p.UserId] end },
      players_service = players_service, world_service = world_service, create_unit = units.create,
      on_item_bar_state = function(p, snap) remote:get_re("ItemBarState"):FireClient(p, snap) end,
    }
    for k, v in pairs(rt_opts or {}) do cfg[k] = v end
    self.runtime = ServerRuntime.new(cfg)
    self.runtime:start(); self.runtime:mark_started()
    return self.runtime
  end
  function env:join_saved(player, before_ready)
    local data = self.player_data_mod.new(player)
    data:init(true)
    self.save:load_into(player, data)
    self:drain()
    if before_ready then before_ready(data) end
    datas[player.UserId] = data
    players_list[#players_list + 1] = player
    self.runtime:on_player_added(player)
    self.runtime:on_save_ready(player, data)
    self:drain()
    return player, data
  end
  function env:restore()
    if env.runtime and env.runtime.shutdown then env.runtime:shutdown(); env.runtime = nil end
    restore_globals()
    GameCfg.Debug, GameCfg.Save.QaSlot, package.loaded["common.host.re_util"] = saved_debug, saved_slot, saved_re_mod
  end
  return env
end

function M.boot_main(opts)
  opts = opts or {}
  local env = M.engine_env({
    now = opts.now or 100, remote_opts = opts.remote_opts,
    install_reutil = true, install_remote_event = true, engine_globals = { "Vector3", "Color" },
    debug = opts.debug, qa_slot = opts.qa_slot ~= nil and opts.qa_slot or "",
  })
  local errors, mgrs, sbox_mods, preloaded = {}, {}, opts.sandbox_modules or {}, opts.modules or {}
  local sandbox
  sandbox = setmetatable({
    RemoteEvent = rawget(_G, "RemoteEvent"),
    print = function(...) local parts = { ... }; if parts[1] == "[server.main]" then errors[#errors + 1] = parts end end,
    require = function(path)
      if path == "common.host.re_util" then return env.remote end
      if path == "server.MgrUtil" then return { Start = function() end } end
      if preloaded[path] ~= nil then return preloaded[path] end
      if path == "common.rules.zone_markers" then
        return { resolve_baked = function() return { Zones = {}, AnchorPositions = {} } end, anchor_position_of = function() end }
      end
      if sbox_mods[path] then
        local k = path:match("([%w_]+)$")
        if not mgrs[k] then mgrs[k] = assert(loadfile(path:gsub("%.", "/") .. ".lua", "t", sandbox))() end
        return mgrs[k]
      end
      if path == "server.host.platform_host" then return {} end
      return require(path)
    end,
  }, { __index = _G })
  env.errors, env.mgrs, env.sandbox = errors, mgrs, sandbox
  env.runtime = assert(loadfile("server/main.lua", "t", sandbox))()
  return env
end

return M
