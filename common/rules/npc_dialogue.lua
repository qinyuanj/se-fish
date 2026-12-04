local GameCfg = require('common.rules.game_cfg')
local Dialogue = {}

local function zoneName(id)
    for _, zone in ipairs(GameCfg.Zones) do if zone.Id == id then return zone.Name end end
    return tostring(id)
end

local function itemName(id)
    local achievement = type(id) == 'string' and id:match('^achievement%.(.+)$')
    if achievement then
        local ach = GameCfg.Achievements[achievement]
        return ach and ach.Name or tostring(id)
    end
    local item = GameCfg.Items.Definitions[id]
    return item and item.Name or tostring(id)
end

-- 按分区 id 在配置表里取第一条：分区表用 Id，钓鱼佬/兑换链表用 ZoneId（拆分前 Lines 开头三个循环）。
local function findByZone(list, zoneId, key)
    for _, value in ipairs(list) do
        if value[key] == zoneId then return value end
    end
    return nil
end

-- 开场三行：分区名、精英信物兑换、首领信物兑换。文案逐字沿用拆分前。
local function openingLines(zone, npc, chain)
    return {
        zone.Name .. '的钓鱼佬：我什么都吃！选中鱼获或鱼饵再喂食，就能换金币。',
        '未烤的' .. itemName(chain.EliteToken) .. '换' .. itemName(npc.Exchange[chain.EliteToken])
            .. '；首领饵在任何水域都能钓出对应首领。',
        '未烤的' .. itemName(chain.BossToken) .. '换' .. itemName(npc.Exchange[chain.BossToken]) .. '。',
    }
end

-- 火山岛讲通关成就，其余分区讲船票（拆分前 Lines 里的 if/else）。
local function featureLine(zoneId, chain)
    if zoneId == 'volcanoIsland' then
        return '交付' .. itemName(chain.BossToken)
            .. '后达成通关成就；成就不占格，已达成后不会再次消耗信物。'
    end
    return '交船票后倒计时出发，船边其他玩家可搭便船；返程按人支付金币。'
end

-- 单条航线的一句：本区是出发地讲出航，是目的地讲返程，两者都不是返回 nil。
local function routeLine(route, zoneId)
    if route.FromZoneId == zoneId then
        return '交' .. itemName(route.Outbound.Ticket) .. '后'
            .. route.Outbound.CountdownSec .. '秒前往' .. zoneName(route.ToZoneId)
            .. '；从那里返程每人' .. route.Return.Price .. '金币。'
    elseif route.ToZoneId == zoneId then
        return '从本区返回' .. zoneName(route.FromZoneId)
            .. '，每人支付' .. route.Return.Price .. '金币后立即出发。'
    end
    return nil
end

-- 把与本区相关的航线文案按配置顺序追加（拆分前 Lines 里的 for + if/elseif）。
local function appendFerryLines(lines, zoneId)
    for _, route in ipairs(GameCfg.Ferry.Routes) do
        local line = routeLine(route, zoneId)
        if line then lines[#lines + 1] = line end
    end
end

local function has_grill(zone_id, zone_snapshot)
    local scene = GameCfg.zone_scene(zone_id, zone_snapshot)
    if scene ~= nil then return scene.grill_name ~= nil end
    for _, point in ipairs((GameCfg.Grill or {}).Points or {}) do
        if point.ZoneId == zone_id then return true end
    end
    return false
end

-- 烧烤点提示（拆分前 Lines 里的 if/else）。
local function grillLine(zone, zone_snapshot)
    if has_grill(zone.Id, zone_snapshot) then
        return '本区有烧烤点。烤制后按取出时的程度变现或恢复；烤糊会损毁并伤人。'
    end
    return '本区没有烧烤点，蟹湖起可以烤鱼。'
end

-- 与分区无关的四条规则说明。
local function appendRuleLines(lines)
    lines[#lines + 1] = '烤制后的信物只能变现，不能兑换；烤鱼不能抽奖。'
    lines[#lines + 1] = '抽奖只收未烤的极品鱼获和信物：两同图案返金币，三同图案得大奖。'
    lines[#lines + 1] = '满格交信物先用本次释放的格位放产物；抽奖时放不下的占格大奖会落地。'
    lines[#lines + 1] = '满格取不出烤鱼时留在烧烤点，先腾出格位再取。'
end

function Dialogue.lines(zoneId, zone_snapshot)
    local zone = findByZone(GameCfg.Zones, zoneId, 'Id')
    local npc = findByZone(GameCfg.Interact.Fishermen, zoneId, 'ZoneId')
    local chain = findByZone(GameCfg.Content.Exchanges, zoneId, 'ZoneId')
    if not zone or not npc or not chain then return nil end
    local lines = openingLines(zone, npc, chain)
    lines[#lines + 1] = featureLine(zoneId, chain)
    appendFerryLines(lines, zoneId)
    lines[#lines + 1] = grillLine(zone, zone_snapshot)
    appendRuleLines(lines)
    return lines
end

function Dialogue.describe(zoneId, zone_snapshot)
    local lines = Dialogue.lines(zoneId, zone_snapshot)
    return lines and table.concat(lines, '\n') or nil
end

return Dialogue
