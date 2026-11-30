local GameCfg = require('common.game_cfg')
local SceneGeometry = require('common.cfg.scene_geometry')
local SceneWaterGeometry = require('common.cfg.scene_water_geometry')

local ZoneMarkers = {
    ---@type boolean
    ready = false,
    ---@type table<string, any>
    Zones = {},
    ---@type table<string, any>
    anchor_positions = {},
}

local zoneNames = { '01 鱼塘', '02 虾池', '03 蟹湖', '04 树林岛', '05 沙滩岛', '06 礁石岛', '07 火山岛' }

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

local function vector(value, label, name)
    if value == nil then error('区域标记' .. label .. '缺失: ' .. name) end
    local result = { x = value.x, y = value.y, z = value.z }
    if not finite(result.x) or not finite(result.y) or not finite(result.z) then
        error('区域标记' .. label .. '非法: ' .. name)
    end
    return result
end

local function sizeOf(unit, name)
    local size = vector(unit.Size, '尺寸', name)
    if size.x <= 0 or size.y <= 0 or size.z <= 0 then error('区域标记尺寸非法: ' .. name) end
    return size
end

local function waterOrder(name, prefix)
    local suffix = name:sub(#prefix + 1)
    if suffix == '' then return 0 end
    return suffix:match('^%d+$') and tonumber(suffix) or nil
end

local function is_water_name(name, prefix)
    return type(name) == 'string' and name:sub(1, #prefix) == prefix and waterOrder(name, prefix) ~= nil
end

local function sort_waters(waters, prefix)
    table.sort(waters, function(first, second)
        return waterOrder(first.Name, prefix) < waterOrder(second.Name, prefix)
    end)
end

local function make_catalog_api(zones, counts)
    local function unique(name)
        local count = counts[name] or 0
        if count == 0 then error('区域标记缺失: ' .. name) end
        if count > 1 then error('区域标记重名: ' .. name .. ' x' .. count) end
    end
    return {
        Zones = zones,
        Unit = function(zoneIndex, name)
            unique(name)
            local unit = zones[zoneIndex].by_name[name]
            if not unit then error('区域标记不在所属区: ' .. zoneNames[zoneIndex] .. '/' .. name) end
            return unit
        end,
        unique = unique,
    }
end

local function catalog(world)
    ---@type table<string, integer>
    local counts = {}
    for _, unit in ipairs(world:GetDescendants()) do
        counts[unit.Name] = (counts[unit.Name] or 0) + 1
    end
    local api = make_catalog_api({}, counts)
    for index, zoneName in ipairs(zoneNames) do
        api.unique(zoneName)
        local folder = world:FindFirstChild(zoneName)
        if not folder then error('区域目录缺失: ' .. zoneName) end
        local prefix = 'Z' .. index .. '_Water'
        local byName, waters = {}, {}
        for _, unit in ipairs(folder:GetDescendants()) do
            byName[unit.Name] = unit
            if is_water_name(unit.Name, prefix) then waters[#waters + 1] = unit end
        end
        sort_waters(waters, prefix)
        api.Zones[index] = { Name = zoneName, by_name = byName, Waters = waters }
    end
    return api
end

local function catalogBaked(geom, waterGeom)
    if type(geom) ~= 'table' or type(geom.zones) ~= 'table' then
        error('只读场景几何表缺失或非法: common.cfg.scene_geometry')
    end
    if type(waterGeom) ~= 'table' or type(waterGeom.zones) ~= 'table' then
        error('只读水域几何表缺失或非法: common.cfg.scene_water_geometry')
    end
    ---@type table<string, integer>
    local counts, zones = {}, {}
    local function add_count(name) counts[name] = (counts[name] or 0) + 1 end
    for index, zoneName in ipairs(zoneNames) do
        local zg = geom.zones[index]
        if type(zg) ~= 'table' then error('区域目录缺失: ' .. zoneName) end
        local prefix = 'Z' .. index .. '_'
        local byName, waters = {}, {}
        for side, wall in pairs(zg.boundary or {}) do
            local name = prefix .. 'Boundary' .. side
            add_count(name)
            byName[name] = { Name = name, Position = { x = wall.x, y = wall.y, z = wall.z },
                Size = { x = wall.sx, y = wall.sy, z = wall.sz } }
        end
        for name, point in pairs(zg.points or {}) do
            add_count(name)
            byName[name] = { Name = name, Position = { x = point.x, y = point.y, z = point.z } }
        end
        for _, row in ipairs(waterGeom.zones[index] or {}) do
            local name = row[1]
            add_count(name)
            local entry = { Name = name, Position = { x = row[2], y = row[3], z = row[4] },
                Size = { x = row[5], y = row[6], z = row[7] } }
            byName[name] = entry
            if is_water_name(name, prefix .. 'Water') then waters[#waters + 1] = entry end
        end
        sort_waters(waters, prefix .. 'Water')
        add_count(zoneName)
        zones[index] = { Name = zoneName, by_name = byName, Waters = waters }
    end
    return make_catalog_api(zones, counts)
end

local function boundary(markers, zoneIndex, maxFlightHeight)
    local prefix = 'Z' .. zoneIndex .. '_Boundary'
    ---@type table<string, { Position: { x: number, y: number, z: number }, Size: { x: number, y: number, z: number } }>
    local walls = {}
    for _, side in ipairs({ 'West', 'East', 'South', 'North' }) do
        local name = prefix .. side
        local unit = markers.Unit(zoneIndex, name)
        walls[side] = { Position = vector(unit.Position, '坐标', name), Size = sizeOf(unit, name) }
    end
    local west, east, south, north = walls.West, walls.East, walls.South, walls.North
    if west.Position.x >= east.Position.x or south.Position.z >= north.Position.z then
        error('区域边界方向非法: ' .. zoneNames[zoneIndex])
    end
    if west.Size.x >= west.Size.z or east.Size.x >= east.Size.z
        or south.Size.z >= south.Size.x or north.Size.z >= north.Size.x then
        error('区域边界墙朝向非法: ' .. zoneNames[zoneIndex])
    end
    local bottom, top = math.huge, -math.huge
    for _, wall in pairs(walls) do
        bottom = math.min(bottom, wall.Position.y)
        top = math.max(top, wall.Position.y + wall.Size.y)
    end
    return {
        MinX = west.Position.x, MaxX = east.Position.x,
        MinZ = south.Position.z, MaxZ = north.Position.z,
        bottom_y = bottom, top_y = top,
        max_flight_height = maxFlightHeight,
        can_climb = false,
        entity_names = { prefix .. 'West', prefix .. 'East', prefix .. 'South', prefix .. 'North' },
    }
end

local function inside(bounds, position)
    return position.x > bounds.MinX and position.x < bounds.MaxX
        and position.z > bounds.MinZ and position.z < bounds.MaxZ
end

local function copyPoint(pointValue)
    return { x = pointValue.x, y = pointValue.y, z = pointValue.z }
end

function ZoneMarkers.contract(cfg)
    cfg = cfg or GameCfg
    local entries = {}
    local function add(zoneIndex, role, name)
        entries[#entries + 1] = { zone_index = zoneIndex, role = role, Name = name }
    end
    for index = 1, #cfg.Zones do
        local prefix = 'Z' .. index .. '_'
        add(index, 'Safe', prefix .. 'Safe')
        add(index, 'Fisherman', cfg.Interact.Fishermen[index].AnchorNames[1])
        add(index, 'Shop', cfg.Shop.Stands[index].AnchorName)
        add(index, 'Lottery', prefix .. 'Lottery')
        if index >= 3 then add(index, 'Grill', prefix .. 'Grill') end
        for baitIndex = 1, index == 1 and 5 or 2 do add(index, 'Bait' .. baitIndex, prefix .. 'Bait' .. baitIndex) end
        for _, side in ipairs({ 'West', 'East', 'South', 'North' }) do
            add(index, 'Boundary', prefix .. 'Boundary' .. side)
        end
    end
    for index, route in ipairs(cfg.Ferry.Routes) do
        add(index, 'FerryOut', route.Outbound.AnchorName)
        add(index + 1, 'FerryReturn', route.Return.AnchorName)
    end
    return entries
end

local function resolveZone(markers, cfg, index, snapshot)
    local zone, zoneName, prefix = cfg.Zones[index], zoneNames[index], 'Z' .. index .. '_'
    local scene = {
        State = 'resolved', Entities = {}, Waters = {},
        Boundary = boundary(markers, index, cfg.Ability.Flight.MaxHeight),
        BaitSpots = { ItemId = zone.BaitItemId, RespawnSec = 15, Count = 1, positions = {} },
    }
    local function point(role, name)
        local position = vector(markers.Unit(index, name).Position, '坐标', name)
        if not inside(scene.Boundary, position) then
            error('区域标记越出本区边界: ' .. zoneName .. '/' .. name)
        end
        scene.Entities[#scene.Entities + 1] = { Name = name, role = role, Position = position, State = 'observed' }
        return position
    end
    scene.safe_point_name = prefix .. 'Safe'
    scene.SafePoint = point('Safe', scene.safe_point_name)
    scene.fisherman_name = cfg.Interact.Fishermen[index].AnchorNames[1]
    point('Fisherman', scene.fisherman_name)
    scene.shop_name = cfg.Shop.Stands[index].AnchorName
    point('Shop', scene.shop_name)
    scene.lottery_name = prefix .. 'Lottery'
    point('Lottery', scene.lottery_name)
    if index >= 3 then
        scene.grill_name = prefix .. 'Grill'
        point('Grill', scene.grill_name)
    end
    for baitIndex = 1, index == 1 and 5 or 2 do
        local name = prefix .. 'Bait' .. baitIndex
        local position = point('Bait' .. baitIndex, name)
        scene['Bait' .. baitIndex .. 'Name'] = name
        scene.BaitSpots.positions[#scene.BaitSpots.positions + 1] = position
        snapshot.BaitSpots[#snapshot.BaitSpots + 1] = {
            Id = zone.Id .. ':bait-' .. baitIndex, ItemId = zone.BaitItemId,
            Count = 1, Position = position, ZoneId = zone.Id,
        }
    end
    local waterUnits = markers.Zones[index].Waters
    if #waterUnits == 0 then error('区域水域缺失: ' .. zoneName) end
    local casting = cfg.Casting.Zones[zone.WaterId]
    if not casting then error('区域抽鱼池缺失: ' .. zone.Id) end
    for waterIndex, unit in ipairs(waterUnits) do
        local name = unit.Name
        markers.unique(name)
        local center = vector(unit.Position, '坐标', name)
        local size = sizeOf(unit, name)
        local waterId = waterIndex == 1 and zone.WaterId or (zone.WaterId .. '.' .. waterIndex)
        local water = {
            Id = waterId, ZoneId = zone.Id, entity_name = name,
            Center = center, HalfX = size.x / 2, HalfZ = size.z / 2,
            SurfaceY = center.y + size.y,
        }
        for _, other in ipairs(snapshot.Waters) do
            if math.abs(water.Center.x - other.Center.x) < water.HalfX + other.HalfX
                and math.abs(water.Center.z - other.Center.z) < water.HalfZ + other.HalfZ then
                error('区域水域重叠: ' .. name .. ' / ' .. other.entity_name)
            end
        end
        if not inside(scene.Boundary, center) then error('区域水域越出本区边界: ' .. name) end
        scene.Waters[#scene.Waters + 1] = water
        scene.Entities[#scene.Entities + 1] = { Name = name, role = 'Water', Position = center, State = 'observed' }
        snapshot.Waters[#snapshot.Waters + 1] = water
        snapshot.ZoneIdByWater[waterId] = zone.Id
        snapshot.Casting[waterId] = casting
    end
    if index == 6 then
        scene.air_combat = { min_y = 5, max_y = 30, Radius = 35, Center = copyPoint(scene.SafePoint) }
    elseif index == 7 then
        scene.cruise_water = scene.Waters[1]
        scene.boss_arena = { Center = copyPoint(scene.SafePoint), HalfX = 30, HalfZ = 25 }
    end
    snapshot.Zones[zone.Id] = scene
    snapshot.ContentWaterIds[zone.WaterId] = zone.Id
end

local function resolveFromCatalog(markers, cfg)
    ZoneMarkers.ready, ZoneMarkers.Zones, ZoneMarkers.anchor_positions = false, {}, {}
    ---@type table<string, any>
    local snapshot = { Zones = {}, Waters = {}, BaitSpots = {}, ZoneIdByWater = {}, ContentWaterIds = {}, Casting = {}, AnchorPositions = {} }
    for index = 1, #cfg.Zones do resolveZone(markers, cfg, index, snapshot) end
    for index, route in ipairs(cfg.Ferry.Routes) do
        local from, to = cfg.Zones[index], cfg.Zones[index + 1]
        if route.FromZoneId ~= from.Id or route.ToZoneId ~= to.Id then error('航线与区序不一致: ' .. route.Id) end
        local outName, backName = route.Outbound.AnchorName, route.Return.AnchorName
        local outbound = vector(markers.Unit(index, outName).Position, '坐标', outName)
        local returning = vector(markers.Unit(index + 1, backName).Position, '坐标', backName)
        local fromScene, toScene = snapshot.Zones[from.Id], snapshot.Zones[to.Id]
        if not inside(fromScene.Boundary, outbound) then error('区域标记越出本区边界: ' .. outName) end
        if not inside(toScene.Boundary, returning) then error('区域标记越出本区边界: ' .. backName) end
        fromScene.Entities[#fromScene.Entities + 1] = { Name = outName, role = 'Ferry', Position = outbound, State = 'observed' }
        toScene.Entities[#toScene.Entities + 1] = { Name = backName, role = 'Ferry', Position = returning, State = 'observed' }
    end
    local scenes = snapshot.Zones
    for _, zone in ipairs(cfg.Zones) do zone.Scene = scenes[zone.Id] end
    cfg.Water.Zones = snapshot.Waters
    cfg.Water.ZoneIdByWater = snapshot.ZoneIdByWater
    cfg.Water.ContentWaterIds = snapshot.ContentWaterIds
    cfg.BaitSpots.Spots = snapshot.BaitSpots
    for waterId, casting in pairs(snapshot.Casting) do cfg.Casting.Zones[waterId] = casting end
    local fallback = scenes[cfg.Zones[1].Id].Boundary
    cfg.Ability.Flight.FallbackBounds = {
        MinX = fallback.MinX, MaxX = fallback.MaxX, MinZ = fallback.MinZ, MaxZ = fallback.MaxZ,
        bottom_y = fallback.bottom_y, top_y = fallback.top_y, max_flight_height = fallback.max_flight_height,
    }
    snapshot.ferry_routes = {}
    for index, route in ipairs(cfg.Ferry.Routes) do
        route.Outbound.destination = scenes[route.ToZoneId].SafePoint
        route.Return.destination = scenes[route.FromZoneId].SafePoint
        snapshot.ferry_routes[index] = {
            State = 'resolved', FromZoneId = route.FromZoneId, ToZoneId = route.ToZoneId,
            Outbound = route.Outbound, Return = route.Return,
        }
    end
    cfg.Ferry.planned_routes = snapshot.ferry_routes
    for _, scene in pairs(snapshot.Zones) do
        for _, entity in ipairs(scene.Entities or {}) do
            if entity.Name and entity.Position then
                snapshot.AnchorPositions[entity.Name] = copyPoint(entity.Position)
            end
        end
    end
    snapshot.ready = true
    ZoneMarkers.ready = true
    ZoneMarkers.Zones = snapshot.Zones
    ZoneMarkers.anchor_positions = snapshot.AnchorPositions
    return snapshot
end

function ZoneMarkers.resolve(world, config)
    local cfg = config or GameCfg
    if not world then error('ZoneMarkers.Resolve 需要 World') end
    return resolveFromCatalog(catalog(world), cfg)
end

function ZoneMarkers.resolve_baked(config, geom, waterGeom)
    local cfg = config or GameCfg
    return resolveFromCatalog(catalogBaked(geom or SceneGeometry, waterGeom or SceneWaterGeometry), cfg)
end

function ZoneMarkers.anchor_position(name)
    if type(name) ~= 'string' or name == '' then return nil end
    local pos = ZoneMarkers.anchor_positions[name]
    return pos and copyPoint(pos) or nil
end

function ZoneMarkers.start()
    local snapshot = ZoneMarkers.resolve_baked(GameCfg)
    print('[ZoneMarkers] ready', 'source=baked', 'waters=' .. #snapshot.Waters,
        'baits=' .. #snapshot.BaitSpots, 'routes=' .. #snapshot.ferry_routes)
    return snapshot
end

return ZoneMarkers
