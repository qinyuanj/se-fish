--- L4 场景几何扫描器：从引擎 World 树采集 7 区标记目录，供 ZoneMarkers.resolve_from_catalog 使用。
local GameCfg = require('common.rules.game_cfg')

local ZoneScanner = {}

local ZONE_NAMES = {}
for index, zone in ipairs(GameCfg.Zones) do ZONE_NAMES[index] = zone.SceneRoot end

local function water_order(name, prefix)
	local suffix = name:sub(#prefix + 1)
	if suffix == '' then return 0 end
	return suffix:match('^%d+$') and tonumber(suffix) or nil
end

local function is_water_name(name, prefix)
	return type(name) == 'string' and name:sub(1, #prefix) == prefix and water_order(name, prefix) ~= nil
end

---@param world any
---@return { zones: table<integer, table>, counts: table<string, integer> }
function ZoneScanner.scan(world)
	if not world then error('ZoneScanner.scan 需要 World') end
	---@type table<string, integer>
	local counts = {}
	for _, unit in ipairs(world:GetDescendants()) do
		counts[unit.Name] = (counts[unit.Name] or 0) + 1
	end
	---@type table<integer, table>
	local zones = {}
	for index, zone_name in ipairs(ZONE_NAMES) do
		local count = counts[zone_name] or 0
		if count == 0 then error('区域标记缺失: ' .. zone_name) end
		if count > 1 then error('区域标记重名: ' .. zone_name .. ' x' .. count) end
		local folder = world:FindFirstChild(zone_name)
		if not folder then error('区域目录缺失: ' .. zone_name) end
		local prefix = 'Z' .. index .. '_Water'
		local by_name, waters = {}, {}
		for _, unit in ipairs(folder:GetDescendants()) do
			by_name[unit.Name] = unit
			if is_water_name(unit.Name, prefix) then waters[#waters + 1] = unit end
		end
		table.sort(waters, function(first, second)
			return water_order(first.Name, prefix) < water_order(second.Name, prefix)
		end)
		zones[index] = { Name = zone_name, by_name = by_name, Waters = waters }
	end
	return { zones = zones, counts = counts }
end

return ZoneScanner
