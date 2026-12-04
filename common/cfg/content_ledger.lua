local ITEM_ORDER = {
    'tilapia', 'carp', 'knifeFish', 'bass', 'catfish', 'goldfish',
    'item7', 'item8', 'item9', 'item10', 'item11', 'item12', 'eelMeat', 'garMeat', 'eelHead', 'garHead',
    'shrimp', 'riverShrimp', 'crayfish', 'bostonLobster', 'aussieLobster', 'milkLobster',
    'rareShrimp', 'rareRiverShrimp', 'rareCrayfish', 'rareBostonLobster', 'rareAussieLobster', 'rareMilkLobster',
    'item29', 'item30', 'item31', 'item32', 'item33', 'item34', 'item35', 'item36', 'item37', 'item38',
    'item39', 'item40', 'item41', 'item42', 'item43', 'item44', 'item45', 'item46', 'item47', 'item48',
    'item49', 'item50', 'item51', 'item52', 'item53', 'item54', 'item55', 'item56', 'item57', 'item58',
    'item59', 'item60', 'item61', 'item62', 'item63', 'item64', 'item65', 'item66', 'item67', 'item68',
    'item69', 'item70', 'item71', 'item72', 'item73', 'item74', 'item75', 'item76', 'item77', 'item78',
    'item79', 'item80', 'item81', 'item82', 'item83', 'item84', 'item85', 'item86', 'item87', 'item88',
    'item89', 'item90', 'item91', 'item92', 'item93', 'item94', 'item95', 'item96', 'item97', 'item98',
    'item99', 'item100', 'item101', 'item102', 'item103', 'item104', 'item105', 'item106', 'item107', 'item108',
    'item109', 'item110', 'item111', 'item112', 'worm', 'sausage', 'item115', 'item116', 'item117', 'item118',
    'item119', 'duck', 'item121', 'item122', 'item123', 'item124', 'item125', 'item126',
    'starterRod', 'shrimpRod', 'crabRod', 'normalRod', 'proRod', 'airforceRod', 'unscientificRod',
    'item134', 'item135', 'item136', 'item137', 'item138', 'item139', 'item140', 'item141', 'item142',
    'item143', 'item144', 'item145', 'shrimpTicket', 'item147', 'item148', 'item149', 'item150', 'item151',
    'item152', 'item153', 'item154', 'item155', 'item156', 'item157', 'item158', 'item159', 'item160', 'item161',
    'item162', 'item163', 'item164', 'abeShotgun', 'item165', 'item166', 'item167', 'item168', 'item169', 'item170', 'item171',
}

local FISH_ORDER = {
    'tilapia', 'carp', 'knifeFish', 'bass', 'catfish', 'goldfish',
    'item7', 'item8', 'item9', 'item10', 'item11', 'item12', 'eel', 'alligatorGar',
    'shrimp', 'riverShrimp', 'crayfish', 'bostonLobster', 'aussieLobster', 'milkLobster',
    'rareShrimp', 'rareRiverShrimp', 'rareCrayfish', 'rareBostonLobster', 'rareAussieLobster', 'rareMilkLobster',
    'fish15Elite', 'fish16Boss',
    'item33', 'item34', 'item35', 'item36', 'item37', 'item38', 'item39', 'item40', 'item41', 'item42', 'item43', 'item44', 'fish23Elite', 'fish24Boss',
    'item49', 'item50', 'item51', 'item52', 'item53', 'item54', 'item55', 'item56', 'item57', 'item58', 'item59', 'item60', 'fish31Elite', 'fish32Boss',
    'item65', 'item66', 'item67', 'item68', 'item69', 'item70', 'item71', 'item72', 'item73', 'item74', 'item75', 'item76', 'fish39Elite', 'fish40Boss',
    'item81', 'item82', 'item83', 'item84', 'item85', 'item86', 'item87', 'item88', 'item89', 'item90', 'item91', 'item92', 'fish47Elite', 'fish48Boss',
    'item97', 'item98', 'item99', 'item100', 'item101', 'item102', 'item103', 'item104', 'item105', 'item106', 'item107', 'item108', 'fish55Elite', 'fish56Boss',
}

local ITEM_IMPL = {}
for i = 1, 28 do ITEM_IMPL[ITEM_ORDER[i]] = 'server/host/player_data_host.lua' end
for i = 81, 96 do ITEM_IMPL[ITEM_ORDER[i]] = 'server/host/player_data_host.lua' end
for _, key in ipairs({ 'worm', 'sausage', 'duck', 'item125' }) do ITEM_IMPL[key] = 'server/host/player_data_host.lua' end
for _, key in ipairs({ 'starterRod', 'shrimpRod', 'crabRod', 'normalRod', 'proRod', 'airforceRod', 'unscientificRod' }) do
    ITEM_IMPL[key] = 'server/gameplay/player_tree/fishing_phase.lua'
end
ITEM_IMPL.shrimpTicket = 'server/gameplay/shared/ferry_route.lua'
ITEM_IMPL.item151 = 'server/gameplay/shared/ferry_route.lua'
ITEM_IMPL.item169 = 'server/gameplay/player_tree/special_item_phase.lua'
ITEM_IMPL.item170 = 'server/gameplay/player_tree/special_item_phase.lua'

local Fish, Items, Shop, Lottery, Blindbox = {}, {}, {}, {}, {}
for index, key in ipairs(FISH_ORDER) do
    Fish[key] = { source = '钓鱼表!R' .. (index + 1), implemented = true, path = 'server/gameplay/fish/fish_tree.lua' }
end
for index, key in ipairs(ITEM_ORDER) do
    local path = ITEM_IMPL[key]
    Items[key] = path and { source = '物品表!R' .. (index + 1), implemented = true, path = path }
        or { source = '物品表!R' .. (index + 1), implemented = false }
end
for n = 1, 51 do
    if n ~= 27 then Shop[n] = { source = '商店表!R' .. (n + 1), implemented = true, path = 'server/gameplay/player_tree/player_shop.lua' } end
end
for n = 1, 7 do
    Lottery[n] = { source = '抽奖表!R' .. (n + 2), implemented = true, path = 'server/gameplay/player_tree/player_lottery.lua' }
end
for n = 1, 42 do
    Blindbox[n] = { source = '地图盲盒表!R' .. (n + 2), implemented = true, path = 'server/gameplay/player_tree/player_blindbox.lua' }
end

return { Fish = Fish, Items = Items, Shop = Shop, Lottery = Lottery, Blindbox = Blindbox }
