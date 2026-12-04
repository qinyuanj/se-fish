local EngineRead = require("common.host.engine_read")
local REUtil = require("common.host.re_util")
local SpokeClock = require("common.rules.spoke_clock")

local WorldSignalRouter = {}

local bound_player_signals = setmetatable({}, { __mode = "k" })
local bound_world_signals = setmetatable({}, { __mode = "k" })
local default_router = nil

function WorldSignalRouter.is_valid_player(player)
  return EngineRead.is_valid_player(player)
end

function WorldSignalRouter.bind_player(scope, signal, player, fn)
  if not signal or not WorldSignalRouter.is_valid_player(player) then return end
  local slot = bound_player_signals[signal]
  if not slot then
    local handlers = {}
    local connection = signal:Connect(function(actor, ...)
      if not WorldSignalRouter.is_valid_player(actor) then return end
      local entry = handlers[actor.UserId]
      if entry and entry.player == actor then
        entry.fn(actor, ...)
      end
    end)
    slot = { connection = connection, handlers = handlers }
    bound_player_signals[signal] = slot
  end
  local uid = player.UserId
  local entry = { player = player, fn = fn }
  slot.handlers[uid] = entry
  scope:on_cleanup(function()
    if slot.handlers[uid] == entry then
      slot.handlers[uid] = nil
    end
  end)
end

function WorldSignalRouter.bind_world(scope, signal, owner, fn)
  if not signal then return end
  local slot = bound_world_signals[signal]
  if not slot then
    ---@type { owner: any, fn: (fun(...))?, connection: any }
    local entry = { owner = nil, fn = nil }
    local connection = signal:Connect(function(...)
      if entry.owner ~= nil and entry.fn ~= nil then
        entry.fn(...)
      end
    end)
    entry.connection = connection
    bound_world_signals[signal] = entry
    slot = entry
  end
  slot.owner = owner
  slot.fn = fn
  scope:on_cleanup(function()
    if slot.owner == owner then
      slot.owner = nil
      slot.fn = nil
    end
  end)
end

local function check_cooldown(router, remote, actor, channel, duration)
  if not duration then return false end
  if router and type(router.check_recd) == "function" then
    return router:check_recd(actor, channel, duration) == true
  end
  if type(remote) == "table" and type(remote.check_recd) == "function" then
    return remote:check_recd(actor, channel, duration) == true
  end
  return WorldSignalRouter.default():check_recd(actor, channel, duration) == true
end

local function is_actor_leaving(router, opts, actor)
  if opts.allow_leaving == true then return false end
  local uid = actor and actor.UserId
  if uid == nil then return false end
  if type(opts.is_leaving) == "function" then
    return opts.is_leaving(uid) == true
  end
  if router and type(router.is_leaving_player) == "function" then
    return router:is_leaving_player(uid) == true
  end
  return false
end

local function bind_re_impl(target, channel, opts, handler)
  if type(opts) == "function" and handler == nil then
    handler, opts = opts, {}
  elseif type(opts) == "number" then
    opts = { cooldown = opts }
  end
  opts = type(opts) == "table" and opts or {}
  if type(channel) ~= "string" or channel == "" or type(handler) ~= "function" then
    return nil
  end

  local router, remote, scope
  if type(target) == "table" and target._is_router then
    router, remote = target, target.raw_remote
  elseif type(target) == "table" and target._router then
    router, remote = target._router, target
  elseif type(target) == "table" and type(target.on_cleanup) == "function" then
    scope = target
    local sub = opts.router or opts.remote
    if type(sub) == "table" and sub._is_router then
      router = sub
      remote = type(opts.remote) == "table" and opts.remote or sub.raw_remote
    elseif type(sub) == "table" and sub._router then
      router, remote = sub._router, sub
    elseif type(sub) == "table" and type(sub.get_re) == "function" then
      remote, router = sub, opts.router
    else
      router = WorldSignalRouter.default()
      remote = router.raw_remote
    end
  elseif type(target) == "table" and type(target.get_re) == "function" then
    remote, router = target, opts.router
  else
    return nil
  end

  scope = scope or opts.scope
  if router == nil and type(remote) == "table" and remote._router then
    router = remote._router
  end
  if type(remote) ~= "table" or type(remote.get_re) ~= "function" then
    return nil
  end

  local log_ctx = {
    context = opts.context or ("WorldSignalRouter.bind_re:" .. channel),
    logger = opts.logger or (router and router.logger),
  }
  local ok_ev, event = EngineRead.call_method(remote, "get_re", log_ctx, channel)
  if not ok_ev or not event then return nil end
  local ok_sig, sig = EngineRead.read_field(event, "OnServerEvent", log_ctx)
  if not ok_sig or not sig or type(sig.Connect) ~= "function" then return nil end

  local cooldown = opts.cooldown
  local require_table = opts.require_table == true
  local validate_player = opts.validate_player ~= false

  local function passes_guard(actor, payload)
    if validate_player and not WorldSignalRouter.is_valid_player(actor) then return false end
    if is_actor_leaving(router, opts, actor) then return false end
    if require_table and type(payload) ~= "table" then return false end
    return true
  end

  if scope and opts.player ~= nil then
    local player = opts.player
    if validate_player and not WorldSignalRouter.is_valid_player(player) then return nil end
    local slots = (router and router._player_re_slots) or bound_player_signals
    local slot = slots[sig]
    if not slot then
      local handlers = {}
      local conn = sig:Connect(function(actor, payload)
        if not passes_guard(actor, payload) then return end
        local entry = handlers[actor.UserId]
        if not entry or entry.player ~= actor then return end
        if check_cooldown(router, remote, actor, channel, entry.cooldown) then return end
        entry.fn(actor, payload)
      end)
      slot = { connection = conn, handlers = handlers }
      slots[sig] = slot
      if router and conn then router.connections[#router.connections + 1] = conn end
    end
    local uid = player.UserId
    local entry = { player = player, fn = handler, cooldown = cooldown }
    slot.handlers[uid] = entry
    scope:on_cleanup(function()
      if slot.handlers[uid] == entry then
        slot.handlers[uid] = nil
      end
    end)
    return slot.connection
  end

  if scope and opts.owner ~= nil then
    local owner = opts.owner
    local slots = (router and router._world_re_slots) or bound_world_signals
    local slot = slots[sig]
    if not slot then
      ---@type { owner: any, fn: (fun(actor: any, payload: any))?, cooldown: number?, connection: any }
      local entry = { owner = nil, fn = nil, cooldown = nil }
      local conn = sig:Connect(function(actor, payload)
        if entry.owner == nil or entry.fn == nil then return end
        if not passes_guard(actor, payload) then return end
        if check_cooldown(router, remote, actor, channel, entry.cooldown) then return end
        entry.fn(actor, payload)
      end)
      entry.connection = conn
      slots[sig] = entry
      slot = entry
      if router and conn then router.connections[#router.connections + 1] = conn end
    end
    slot.owner, slot.fn, slot.cooldown = owner, handler, cooldown
    scope:on_cleanup(function()
      if slot.owner == owner then
        slot.owner, slot.fn, slot.cooldown = nil, nil, nil
      end
    end)
    return slot.connection
  end

  local conn = sig:Connect(function(actor, payload)
    if not passes_guard(actor, payload) then return end
    if check_cooldown(router, remote, actor, channel, cooldown) then return end
    handler(actor, payload)
  end)
  if conn then
    if router then router.connections[#router.connections + 1] = conn end
    if scope then
      scope:on_cleanup(function()
        EngineRead.disconnect(conn, log_ctx)
      end)
    end
  end
  return conn
end

function WorldSignalRouter.bind_re(target, channel, opts, handler)
  return bind_re_impl(target, channel, opts, handler)
end

--- 创建服务端信号与远程事件路由器实例（接管每通道固定窗口冷却 RECDCheckMap，注入 SpokeClock）。
---@param opts? { clock?: table, remote?: any, is_leaving?: (fun(uid: any): boolean)?, logger?: any }
---@return table router
function WorldSignalRouter.new(opts)
  opts = type(opts) == "table" and opts or {}
  local clock = opts.clock or SpokeClock.new(0)
  ---@type any
  local raw_remote
  if opts.remote == false then
    raw_remote = nil
  elseif opts.remote ~= nil then
    raw_remote = opts.remote
  else
    raw_remote = REUtil.new()
  end
  local cooldowns_by_uid = {}

  ---@type table<string, any>
  local router = {
    _is_router = true,
    clock = clock,
    raw_remote = raw_remote,
    logger = opts.logger,
    connections = {},
    _player_re_slots = setmetatable({}, { __mode = "k" }),
    _world_re_slots = setmetatable({}, { __mode = "k" }),
    _is_leaving = opts.is_leaving,
  }

  function router.set_leaving_guard(_, fn)
    router._is_leaving = fn
  end

  function router.is_leaving_player(_, user_id)
    if user_id == nil or type(router._is_leaving) ~= "function" then
      return false
    end
    return router._is_leaving(user_id) == true
  end

  function router.check_recd(_, player, re_name, duration)
    if type(raw_remote) == "table" and type(raw_remote.check_recd) == "function" then
      return raw_remote:check_recd(player, re_name, duration) == true
    end
    if not duration then duration = 1 end
    local uid = player and player.UserId
    if uid == nil then return true end
    local p_map = cooldowns_by_uid[uid]
    if not p_map then
      p_map = {}
      cooldowns_by_uid[uid] = p_map
    end
    local work_time = p_map[re_name]
    local now_time = (clock and type(clock.now) == "function" and clock.now()) or 0
    if not work_time or work_time < now_time then
      p_map[re_name] = now_time + duration
      return false
    end
    return true
  end

  function router.on_player_removing(_, player)
    local uid = player and player.UserId
    if uid ~= nil then
      cooldowns_by_uid[uid] = nil
    end
  end

  function router.bind_re(self, channel, bind_opts, handler)
    return bind_re_impl(self, channel, bind_opts, handler)
  end

  function router.shutdown(_)
    for i = #router.connections, 1, -1 do
      local conn = router.connections[i]
      router.connections[i] = nil
      if conn ~= nil then
        EngineRead.disconnect(conn, { context = "WorldSignalRouter.shutdown", logger = router.logger })
      end
    end
    router._player_re_slots = setmetatable({}, { __mode = "k" })
    router._world_re_slots = setmetatable({}, { __mode = "k" })
    cooldowns_by_uid = {}
    if default_router == router then
      default_router = nil
    end
  end

  local remote_port = {
    _router = router,
    get_re = function(_, event_name)
      if type(raw_remote) ~= "table" or type(raw_remote.get_re) ~= "function" then return nil end
      return raw_remote:get_re(event_name)
    end,
    check_recd = function(_, player, re_name, duration)
      return router:check_recd(player, re_name, duration)
    end,
    send = function(_, player, channel, payload)
      if type(raw_remote) ~= "table" or type(raw_remote.get_re) ~= "function" then
        return false, "missing"
      end
      local ctx = { context = "WorldSignalRouter.send:" .. tostring(channel), logger = router.logger }
      local ok_ev, re, reason_ev = EngineRead.call_method(raw_remote, "get_re", ctx, channel)
      if not ok_ev or not EngineRead.is_object(re) then
        return false, reason_ev or "missing"
      end
      local ok_s, _, reason_s = EngineRead.call_method(re, "FireClient", ctx, player, payload)
      return ok_s, reason_s
    end,
    broadcast = function(_, channel, payload)
      if type(raw_remote) ~= "table" or type(raw_remote.get_re) ~= "function" then
        return false, "missing"
      end
      local ctx = { context = "WorldSignalRouter.broadcast:" .. tostring(channel), logger = router.logger }
      local ok_ev, re, reason_ev = EngineRead.call_method(raw_remote, "get_re", ctx, channel)
      if not ok_ev or not EngineRead.is_object(re) then
        return false, reason_ev or "missing"
      end
      local ok_b, _, reason_b = EngineRead.call_method(re, "FireAllClients", ctx, payload)
      return ok_b, reason_b
    end,
    bind_re = function(_, channel, bind_opts, handler)
      return router:bind_re(channel, bind_opts, handler)
    end,
  }

  router.remote = remote_port
  function router.get_re(_, event_name)
    return remote_port:get_re(event_name)
  end

  return router
end

function WorldSignalRouter.shutdown(router)
  if type(router) == "table" and type(router.shutdown) == "function" then
    router:shutdown()
  end
end

function WorldSignalRouter.set_default(router)
  default_router = router
end

function WorldSignalRouter.default()
  if not default_router then
    default_router = WorldSignalRouter.new()
  end
  return default_router
end

function WorldSignalRouter.default_remote()
  return WorldSignalRouter.default().remote
end

function WorldSignalRouter.check_recd(_, player, re_name, duration)
  return WorldSignalRouter.default():check_recd(player, re_name, duration)
end

return WorldSignalRouter
