local Validate = {}
local Ledger = require('common.cfg.content_ledger')

local function positive(value) return type(value) == 'number' and value > 0 end
local function nonnegative(value) return type(value) == 'number' and value >= 0 end
local function integer(value) return type(value) == 'number' and value % 1 == 0 end
local function count(map) local n = 0; for _ in pairs(map or {}) do n = n + 1 end; return n end

-- 分组表：台账名 -> 内容行 + 业务主键。
local function ledger_groups(cfg)
    return {
        Fish = { rows = cfg.Fish, key = function(row) return row.Id end },
        Items = { rows = cfg.Items.Definitions, key = function(row) return row.Id end },
        Shop = { rows = cfg.Content.Shop.Goods, key = function(row) return row.number end },
        Lottery = { rows = cfg.Content.Lottery.Patterns, key = function(row) return row.number end },
        Blindbox = { rows = cfg.Content.Blindbox.Entries, key = function(row) return row.number end },
    }
end

-- 落点必须在业务树内。
local function in_business_tree(path)
    return type(path) == 'string'
        and (path:sub(1, 7) == 'server/' or path:sub(1, 8) == 'common/' or path:sub(1, 7) == 'client/')
end

-- 来源一致，内容表不带标记。
local function check_ledger_source(name, row, entry, fail)
    if row.implemented ~= nil then fail(row.source, name .. ' 的内容表不得自带实现标记') end
    if entry.source ~= row.source then
        fail(row.source, name .. ' 的台账来源与内容表不符 ' .. tostring(entry.source))
    end
end

-- 必须显式标记可用状态。
local function check_ledger_flag(name, row, entry, fail)
    if entry.implemented ~= true and entry.implemented ~= false then
        fail(row.source, name .. ' 的台账未标记可用状态')
    end
end

-- 未实现不带落点，已实现须有落点。
local function check_ledger_path(row, entry, fail)
    local path = entry.path
    if entry.implemented == false and path ~= nil then
        fail(row.source, '标记为未实现但已有实现路径 ' .. tostring(path))
    elseif entry.implemented == true and not in_business_tree(path) then
        fail(row.source, '标记为已实现但没有代码落点')
    end
end

-- 可用商品须在架且价格/等级一致。
local function check_ledger_shop(name, row, entry, activeGoods, fail)
    if name ~= 'Shop' or entry.implemented ~= true then return end
    local active = activeGoods[row.number]
    if not active or active.Price ~= row.price or active.MinShopLevel ~= row.minShopLevel then
        fail(row.source, '标为可用但现有商店未上架该商品或价格/等级不同')
    end
end

-- 单行台账的四段判定。
local function check_ledger_row(name, row, entry, activeGoods, fail)
    check_ledger_source(name, row, entry, fail)
    check_ledger_flag(name, row, entry, fail)
    check_ledger_path(row, entry, fail)
    check_ledger_shop(name, row, entry, activeGoods, fail)
end

-- 逐行正查 + 反查多余登记。
local function check_ledger_group(name, group, activeGoods, fail)
    ---@type table<any, any>
    local ledger = Ledger[name] or {}
    local seen = {}
    for _, row in pairs(group.rows) do
        local id = group.key(row)
        local entry = ledger[id]
        if not entry then
            fail(row.source, name .. ' 的实现标记未登记到纯台账 ' .. tostring(id))
        else
            seen[id] = true
            check_ledger_row(name, row, entry, activeGoods, fail)
        end
    end
    for id, entry in pairs(ledger) do
        if not seen[id] then fail(tostring(entry.source), name .. ' 的台账登记了不存在的内容 ' .. tostring(id)) end
    end
end

-- 五张表逐组校验。
local function check_ledger(cfg, fail, activeGoods)
    for name, group in pairs(ledger_groups(cfg)) do
        check_ledger_group(name, group, activeGoods, fail)
    end
end

-- ===== 拆分前 Validate.check 体内的分段：提到模块级，fail 显式传入 =====
-- 各段只负责一段内容表的校验；错误最后在入口统一排序，所以分段顺序不影响输出。
-- 错误文案、条数与返回的 counts 口径与拆分前完全一致。

-- 钓鱼区：ID 去重、水域登记与普通鱼饵存在性；返回按 ID / 水域索引的表。
local function check_zones(cfg, fail)
    local zones, waters = {}, {}
    for _, zone in ipairs(cfg.Zones or {}) do
        if zones[zone.Id] then fail(zone.source, '钓鱼区 ID 重复 ' .. tostring(zone.Id)) end
        zones[zone.Id], waters[zone.WaterId] = zone, zone
        if not cfg.Items.Definitions[zone.BaitItemId] then fail(zone.source, '普通鱼饵不存在 ' .. tostring(zone.BaitItemId)) end
    end
    return zones, waters
end

-- 物品：键与 ID 一致、编号去重、编号映射与售价。
local function check_items(cfg, fail)
    local items, numbers = cfg.Items.Definitions, {}
    for key, item in pairs(items) do
        local source = item.source
        if key ~= item.Id then fail(source, '物品键与 ID 不同 ' .. tostring(key)) end
        if numbers[item.SourceId] then fail(source, '物品编号重复 ' .. tostring(item.SourceId) .. '（' .. numbers[item.SourceId] .. '）') end
        numbers[item.SourceId] = source
        if cfg.Items.SourceIdMap[item.SourceId] ~= key then fail(source, '物品编号映射失效 ' .. tostring(item.SourceId)) end
        if not nonnegative(item.BasePrice) then fail(source, '出售价格无效') end
    end
end

-- 单条鱼种的掉落：物品存在、件数为正整数。
local function check_drops(species, items, source, fail)
    if type(species.Drops) ~= 'table' or #species.Drops == 0 then
        fail(source, '缺少掉落')
        return
    end
    for _, drop in ipairs(species.Drops) do
        if not items[drop.ItemId] then fail(source, '掉落物不存在 ' .. tostring(drop.ItemId)) end
        if not integer(drop.Count) or drop.Count < 1 then fail(source, '掉落数量无效') end
    end
end

-- 身份：键、编号+品级去重、映射。
local function check_fish_identity(key, species, cfg, fishNumbers, fail)
    local source = species.source
    if key ~= species.Id then fail(source, '鱼种键与 ID 不同 ' .. tostring(key)) end
    local sourceKey = tostring(species.SourceId) .. ':' .. tostring(species.Grade)
    if fishNumbers[sourceKey] then fail(source, '鱼种编号和品级重复 ' .. sourceKey .. '（' .. fishNumbers[sourceKey] .. '）') end
    fishNumbers[sourceKey] = source
    if cfg.FishSourceIdMap[sourceKey] ~= key then fail(source, '鱼种编号映射失效 ' .. sourceKey) end
end

-- 区与水域成套且互指。
local function fish_zone_valid(species, zones, waters)
    local water = waters[species.WaterId]
    return zones[species.ZoneId] ~= nil and water ~= nil and water.Id == species.ZoneId
end

-- 数值区间：血量/重量/权重/竿级/价格。
local function fish_stats_valid(species)
    return positive(species.Health) and positive(species.BaseWeight) and positive(species.DrawWeight)
        and integer(species.RodLevel) and species.RodLevel >= 1 and species.RodLevel <= 7
        and nonnegative(species.BasePrice)
end

-- 单条鱼种的四段判定。
local function check_fish_row(key, species, cfg, items, zones, waters, fishNumbers, fail)
    local source = species.source
    check_fish_identity(key, species, cfg, fishNumbers, fail)
    if not fish_zone_valid(species, zones, waters) then
        fail(source, '钓鱼区或水域 ID 无效 ' .. tostring(species.ZoneId) .. '/' .. tostring(species.WaterId))
    end
    if not fish_stats_valid(species) then fail(source, '血量/重量/抽签权重/竿级/价格无效') end
    if species.Bait ~= 0 and not items[species.Bait] then fail(source, '鱼饵不存在 ' .. tostring(species.Bait)) end
    check_drops(species, items, source, fail)
end

-- 逐条校验，返回普通抽鱼区集合。
local function check_fish(cfg, items, zones, waters, fail)
    local fishNumbers, zoneSeen = {}, {}
    for key, species in pairs(cfg.Fish) do
        check_fish_row(key, species, cfg, items, zones, waters, fishNumbers, fail)
        if species.Grade ~= 'boss' then zoneSeen[species.ZoneId] = true end
    end
    return zoneSeen
end

-- 每个钓鱼区都要有普通抽鱼表。
local function check_zone_coverage(cfg, zoneSeen, fail)
    for _, zone in ipairs(cfg.Zones or {}) do
        if not zoneSeen[zone.Id] then fail(zone.source, '缺少普通抽鱼表 ' .. zone.Id) end
    end
end

-- 编号去重 + 禁售。
local function check_shop_number(row, numbers, fail)
    if numbers[row.number] then
        fail(row.source, '商品编号重复 ' .. tostring(row.number) .. '（' .. numbers[row.number] .. '）')
    end
    numbers[row.number] = row.source
    if row.number == 27 or row.itemName == '夜明珠' then fail(row.source, '作废或禁止售卖商品') end
end

-- 物品存在且同名；未引用直接放行。
local function check_shop_item(row, items, fail)
    if not row.itemKey then return end
    local item = items[row.itemKey]
    if not item then
        fail(row.source, '商品物品不存在 ' .. row.itemKey)
        return
    end
    if row.itemName ~= item.Name then fail(row.source, '商品名称与物品表不一致 ' .. row.itemName) end
end

-- 价格/等级/限购区间。
local function shop_row_stats_valid(row)
    return positive(row.price) and integer(row.minShopLevel) and row.minShopLevel >= 1 and row.minShopLevel <= 7
        and nonnegative(row.purchaseLimit) and integer(row.purchaseLimit)
end

-- 单条商品的三段判定。
local function check_shop_row(row, items, numbers, fail)
    check_shop_number(row, numbers, fail)
    check_shop_item(row, items, fail)
    if not shop_row_stats_valid(row) then fail(row.source, '商品价格/商店等级/限购无效') end
end

-- 逐行校验并收集在架表。
local function check_shop(cfg, items, fail)
    local goods, numbers, active = cfg.Content.Shop.Goods, {}, {}
    for _, row in ipairs(cfg.Shop.Goods or {}) do active[row.Number] = row end
    for _, row in ipairs(goods) do check_shop_row(row, items, numbers, fail) end
    return active
end

-- 三同奖项：武器组/物品/无效。
local function check_lottery_reward(row, items, fail)
    local reward = row.tripleReward or {}
    if reward.kind == 'weaponChoice' then
        if #reward.itemKeys ~= 5 then fail(row.source, '三同武器组须五件') end
        for _, key in ipairs(reward.itemKeys) do
            if not items[key] then fail(row.source, '大奖武器不存在 ' .. tostring(key)) end
        end
    elseif reward.kind == 'item' then
        if not items[reward.itemKey] then fail(row.source, '三同物品不存在 ' .. tostring(reward.itemKey)) end
    else
        fail(row.source, '三同奖项无效')
    end
end

-- 权重、两同倍率、三同引用；返回权重和。
local function check_lottery(cfg, items, fail)
    local lottery, weight = cfg.Content.Lottery.Patterns, 0
    for _, row in ipairs(lottery) do
        weight = weight + (row.weight or 0)
        if not positive(row.weight) or not positive(row.pairMultiplier) then fail(row.source, '抽奖图案权重/两同倍率无效') end
        check_lottery_reward(row, items, fail)
    end
    return weight
end

-- 物品须同名称/类别/价格。
local function blindbox_item_valid(item, row)
    return item ~= nil and item.Name == row.itemName and item.Type == '极品食物' and item.BasePrice == row.basePrice
end

-- 物品去重、一致性、固定倍率。
local function check_blindbox_row(row, items, keys, fail)
    if keys[row.itemKey] then fail(row.source, '盲盒物品重复 ' .. tostring(row.itemKey)) end
    keys[row.itemKey] = true
    local item = items[row.itemKey]
    if not item then
        fail(row.source, '盲盒物品不存在 ' .. tostring(row.itemKey))
    elseif not blindbox_item_valid(item, row) then
        fail(row.source, '盲盒物品名称/类别/基础价与物品表不符')
    end
    if not positive(row.weight) or row.multiplier ~= 1 then fail(row.source, '盲盒权重或固定倍率无效') end
end

-- 权重和、大奖数、物品键集合。
local function check_blindbox(cfg, items, fail)
    local blindbox, weight, jackpot, keys = cfg.Content.Blindbox.Entries, 0, 0, {}
    for _, row in ipairs(blindbox) do
        weight = weight + (row.weight or 0)
        if row.jackpot then jackpot = jackpot + 1 end
        check_blindbox_row(row, items, keys, fail)
    end
    return weight, jackpot, keys
end

-- 盲盒价格/保底规则与保底物品落点。
local function check_blindbox_rules(cfg, jackpotCount, blindboxKeys, fail)
    local blind = cfg.Content.Blindbox
    if blind.Currency ~= '金豆' or blind.SinglePrice ~= 10 or blind.TenPrice ~= 90
        or blind.Pity.afterMisses ~= 49 or blind.Pity.guaranteedDraw ~= 50
        or jackpotCount ~= 2 then fail('GameSpec.md#15', '盲盒价格/保底大奖规则无效') end
    for _, key in ipairs(blind.Pity.prizeItemKeys) do
        if not blindboxKeys[key] then fail('GameSpec.md#15', '保底物品不在奖池 ' .. tostring(key)) end
    end
end

-- 精英鱼存在、elite、同区。
local function elite_fish_valid(elite, chain)
    return elite ~= nil and elite.Grade == 'elite' and elite.ZoneId == chain.ZoneId
end

-- 首领鱼存在、boss、同区。
local function boss_fish_valid(boss, chain)
    return boss ~= nil and boss.Grade == 'boss' and boss.ZoneId == chain.ZoneId
end

-- 精英信物须在第二格掉落。
local function elite_token_valid(elite, chain)
    return elite == nil or elite.Drops[2] == nil or elite.Drops[2].ItemId == chain.EliteToken
end

-- 首领饵与首领信物须一致。
local function boss_token_valid(boss, chain)
    local drop = boss and boss.Drops[2] or nil
    return boss == nil or (boss.Bait == chain.BossBait and drop ~= nil and drop.ItemId == chain.BossToken)
end

-- 精英/首领一致性与掉落位。
local function check_chain_fish(chain, fish, fail)
    local source = chain.source
    local elite, boss = fish[chain.EliteFish], fish[chain.BossFish]
    if not elite_fish_valid(elite, chain) then fail(source, '精英鱼不存在或钓鱼区不匹配 ' .. tostring(chain.EliteFish)) end
    if not boss_fish_valid(boss, chain) then fail(source, '首领不存在或钓鱼区不匹配 ' .. tostring(chain.BossFish)) end
    if not elite_token_valid(elite, chain) then fail(source, '精英信物与掉落不匹配') end
    if not boss_token_valid(boss, chain) then fail(source, '首领饵或首领信物与鱼种不匹配') end
end

-- 单条兑换链的物品引用：精英信物、首领饵、首领信物与兑换结果。
local function check_chain_items(chain, items, fail)
    local source = chain.source
    if not items[chain.EliteToken] then fail(source, '精英信物不存在 ' .. tostring(chain.EliteToken)) end
    if not items[chain.BossBait] or not items[chain.BossBait].BossBait then fail(source, '首领饵不存在 ' .. tostring(chain.BossBait)) end
    if not items[chain.BossToken] then fail(source, '首领信物不存在 ' .. tostring(chain.BossToken)) end
    if chain.Result ~= 'achievement.final' and not items[chain.Result] then fail(source, '兑换物品不存在 ' .. tostring(chain.Result)) end
end

-- 信物兑换链：逐条校验并断言链数为七组。
local function check_exchanges(cfg, items, fish, fail)
    local chains = cfg.Content.Exchanges or {}
    for _, chain in ipairs(chains) do
        check_chain_fish(chain, fish, fail)
        check_chain_items(chain, items, fail)
    end
    if #chains ~= 7 then fail('GameSpec.md#8.1', '信物兑换链不是七组') end
end

-- 汇总数量与权重（既是校验项也是返回给调用方的统计口径）。
local function build_counts(cfg, fish, items, lotteryWeight, blindboxWeight)
    return { zones = #(cfg.Zones or {}), fish = count(fish), items = count(items),
        shop = #cfg.Content.Shop.Goods, lottery = #cfg.Content.Lottery.Patterns,
        blindbox = #cfg.Content.Blindbox.Entries, lotteryWeight = lotteryWeight, blindboxWeight = blindboxWeight }
end

-- GameSpec.md#19 数量/权重下限
local EXPECTED_COUNTS = { zones = 7, fish = 98, items = 172, shop = 50, lottery = 7,
    blindbox = 42, lotteryWeight = 100, blindboxWeight = 1000 }

local function check_counts(counts, fail)
    for field, expected in pairs(EXPECTED_COUNTS) do
        if counts[field] ~= expected then fail('GameSpec.md#19', field .. ' 数量/权重应为 ' .. expected .. '，实际 ' .. counts[field]) end
    end
end

function Validate.check(cfg)
    local errors = {}
    local function fail(source, message) errors[#errors + 1] = tostring(source or '配置') .. ': ' .. message end
    local zones, waters = check_zones(cfg, fail)
    local items, fish = cfg.Items.Definitions, cfg.Fish
    check_items(cfg, fail)
    local zoneSeen = check_fish(cfg, items, zones, waters, fail)
    check_zone_coverage(cfg, zoneSeen, fail)
    local activeGoods = check_shop(cfg, items, fail)
    local lotteryWeight = check_lottery(cfg, items, fail)
    local blindboxWeight, jackpotCount, blindboxKeys = check_blindbox(cfg, items, fail)
    check_blindbox_rules(cfg, jackpotCount, blindboxKeys, fail)
    check_exchanges(cfg, items, fish, fail)
    check_ledger(cfg, fail, activeGoods)
    local counts = build_counts(cfg, fish, items, lotteryWeight, blindboxWeight)
    check_counts(counts, fail)
    table.sort(errors)
    return { errors = errors, counts = counts }
end

return Validate
