-- 服务端共享世界 Auto SpokeTree（ADR-0032 §1 / #295）：
-- 全局唯一宿主容器，按 GameCfg.Zones 顺序挂载 7 个钓鱼区子域骨架
-- （地面物品、鱼饵刷新点、摆渡航线 Dock）与全局小队 SquadDock。
-- 本模块归属 L2（server.gameplay），零反向依赖存量旧债务模块。

local GameCfg = require("common.rules.game_cfg")
local Spoke = require("common.packages.spoke.api")
local SpokeClock = require("common.rules.spoke_clock")
local GroundLoot = require("server.gameplay.shared.ground_loot")
local FerryRoute = require("server.gameplay.shared.ferry_route")
local SquadDock = require("server.gameplay.shared.squad_dock")
local InteractionPoints = require("server.host.interaction_points")

local SpokeTree = Spoke.SpokeTree
local Effect = Spoke.Effect

local SharedWorldTree = {}

---@class SharedWorldSpawnOpts
---@field clock table
---@field zones? table[]
---@field logger? table
---@field on_mount_zone? fun(s: table, zone: table)
---@field on_mount_world? fun(s: table, world: table)
---@field create_unit? fun(unit_type: string, props: table): any
---@field remote? table
---@field bait_spots? table
---@field lookup_tree? fun(user_id: any): any
---@field player_data? table
---@field save? table
---@field interact? table
---@field players_service? any
---@field session_epoch? any

-- 参数表校验：三条错误消息与抛错位置保持原样。level 取 3 是因为多了一层 helper 栈帧，
-- 取 2 会把消息位置指到本模块内部而不是 spawn 的调用方。
local function check_spawn_options(opts)
  if type(opts) ~= "table" then
    error("SharedWorldTree.spawn 需要参数表", 3)
  end
  if not SpokeClock.is_valid(opts.clock) then
    error("SharedWorldTree.spawn 需要有效的 SpokeClock 实例", 3)
  end
  local zone_defs = opts.zones or GameCfg.Zones
  if type(zone_defs) ~= "table" or #zone_defs == 0 then
    error("SharedWorldTree.spawn 需要非空钓鱼区配置", 3)
  end
  return zone_defs
end

-- 单个钓鱼区骨架：三个子域 Dock 建好、导出，再交给宿主挂载钩子。
local function mount_zone(zs, zone_cfg, index, world, on_mount_zone)
  local zone_id = zone_cfg.Id
  local zone = {
    index = index,
    id = zone_id,
    name = zone_cfg.Name,
    water_id = zone_cfg.WaterId,
    bait_item_id = zone_cfg.BaitItemId,
    ground_loot = zs:dock("GroundLoot:" .. zone_id),
    bait_spots = zs:dock("BaitSpots:" .. zone_id),
    ferry_routes = zs:dock("FerryRoutes:" .. zone_id),
  }
  zs:export("zone", zone)
  world.zones[zone_id] = zone
  world.zone_list[index] = zone
  if type(on_mount_zone) == "function" then
    on_mount_zone(zs, zone)
  end
end

-- GroundLoot 挂载参数：宿主注入的可选依赖原样透传。
local function ground_loot_opts(opts, scope)
  return {
    scope = scope,
    create_unit = opts.create_unit,
    remote = opts.remote,
    bait_spots = opts.bait_spots,
    zone_snapshot = opts.zone_snapshot,
    player_data = opts.player_data,
    save = opts.save,
    logger = opts.logger,
    lookup_tree = opts.lookup_tree,
  }
end

-- 根 Effect：导出时钟与 world 句柄，按配置顺序挂载全部钓鱼区与共享小队 Dock。
local function init_world(s, world, zone_defs, opts)
  s:export("clock", world.clock)
  s:export("world", world)

  -- 严格按配置顺序挂载 7 个钓鱼区子域骨架，保证声明顺序即坐标与逆序清理顺序。
  for index, zone_cfg in ipairs(zone_defs) do
    s:effect("FishingZone:" .. zone_cfg.Id, function(zs)
      mount_zone(zs, zone_cfg, index, world, opts.on_mount_zone)
    end)
  end

  world.squads = s:dock("SquadDock")

  if type(opts.on_mount_world) == "function" then
    opts.on_mount_world(s, world)
  end
  -- 子 Effect 按声明顺序在根 Init 后运行：此时七个区的 Dock 已建好，GroundLoot 才能初始补货。
  s:effect("GroundLoot", function(gs)
    GroundLoot.mount(world, ground_loot_opts(opts, gs))
  end)
end

-- 全树起来之后再挂摆渡航线与共享小队：两者都要读已建好的区 Dock。
local function mount_shared_docks(world, opts)
  FerryRoute.mount(world, {
    remote = opts.remote,
    player_data = opts.player_data,
    save = opts.save,
    interact = opts.interact or InteractionPoints,
    zone_snapshot = opts.zone_snapshot,
    players_service = opts.players_service,
    lookup_tree = opts.lookup_tree,
  })
  SquadDock.mount(world, {
    remote = opts.remote,
    player_data = opts.player_data,
    lookup_tree = opts.lookup_tree,
    session_epoch = opts.session_epoch,
    logger = opts.logger,
  })
end

-- 句柄方法：纯读取或委托，逐个独立成文件级函数，不把分支堆进 spawn。
local function handle_get_zone(self, zone_id)
  return self.zones[zone_id]
end

local function handle_is_disposed(self)
  return self.tree ~= nil and self.tree.is_detached == true
end

local function handle_is_faulted(self)
  return self.tree ~= nil and self.tree.fault ~= nil
end

local function handle_fault(self)
  return self.tree and self.tree.fault or nil
end

local function handle_dispose(self)
  if self.tree and not self.tree.is_detached then
    self.tree:dispose()
  end
end

---@class SharedWorldHandle
---@field clock table
---@field zones table
---@field zone_list table[]
---@field squads any
---@field tree SpokeTreeInstance?
---@param opts SharedWorldSpawnOpts
function SharedWorldTree.spawn(opts)
  local zone_defs = check_spawn_options(opts)

  -- 方法在建树前就装好：Init 期间下游若回调 world 方法也能取到。
  local world = {
    clock = opts.clock,
    zones = {},
    zone_list = {},
    squads = nil,
    tree = nil,
    get_zone = handle_get_zone,
    is_disposed = handle_is_disposed,
    is_faulted = handle_is_faulted,
    fault = handle_fault,
    dispose = handle_dispose,
  }

  local root = Effect.new("SharedWorldRoot", function(s)
    init_world(s, world, zone_defs, opts)
  end)
  world.tree = SpokeTree.spawn("SharedWorldTree", root,
    opts.logger and { logger = opts.logger } or nil)
  mount_shared_docks(world, opts)
  return world
end

return SharedWorldTree
