local EngineRead = require("common.engine_read")
local REUtil = require("common.re_util")
local SpokeClock = require("common.spoke_clock")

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

--- 创建服务端信号与远程事件路由器实例（接管每通道固定窗口冷却 RECDCheckMap，注入 SpokeClock）。
---@param opts? { clock?: table, remote?: table }
---@return table router
function WorldSignalRouter.new(opts)
  opts = type(opts) == "table" and opts or {}
  local clock = opts.clock or SpokeClock.new(0)
  local raw_remote = opts.remote or REUtil.new()
  local cooldowns_by_uid = {}

  local router = {}

  function router.check_recd(_, player, re_name, duration)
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

  function router.shutdown(_)
    cooldowns_by_uid = {}
    if default_router == router then
      default_router = nil
    end
  end

  local remote_port = {
    get_re = function(_, event_name)
      return raw_remote:get_re(event_name)
    end,
    check_recd = function(_, player, re_name, duration)
      return router:check_recd(player, re_name, duration)
    end,
    send = function(_, player, channel, payload)
      local re = raw_remote:get_re(channel)
      if re then re:FireClient(player, payload) end
    end,
    broadcast = function(_, channel, payload)
      local re = raw_remote:get_re(channel)
      if re then re:FireAllClients(payload) end
    end,
  }

  router.remote = remote_port
  function router.get_re(_, event_name)
    return remote_port:get_re(event_name)
  end

  return router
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
