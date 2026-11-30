-- slice-34 定向用例：钉住 common/npc_dialogue.lua 拆出的辅助路径。
-- 覆盖点：三张表按 ZoneId 查找（含未命中与部分未命中）、开场三行、火山岛/其它分区第四条文案、
-- 航线出发/返程/无关三种、分区名与物品名回退（含成就名缺失、非字符串信物）、
-- 烧烤点有/无、describe 拼接。配置用夹具替换后原样还原，不依赖真实数值表。
local GameCfg = require('common.game_cfg')
local Dialogue = require('common.npc_dialogue')

local RULES = {
    '烤制后的信物只能变现，不能兑换；烤鱼不能抽奖。',
    '抽奖只收未烤的极品鱼获和信物：两同图案返金币，三同图案得大奖。',
    '满格交信物先用本次释放的格位放产物；抽奖时放不下的占格大奖会落地。',
    '满格取不出烤鱼时留在烧烤点，先腾出格位再取。',
}

describe('钓鱼佬对话（slice-34 拆分路径）', function()
    local saved
    before_each(function()
        saved = {
            zones = GameCfg.Zones, fishermen = GameCfg.Interact.Fishermen,
            exchanges = GameCfg.Content.Exchanges, routes = GameCfg.Ferry.Routes,
            items = GameCfg.Items.Definitions, achievements = GameCfg.Achievements,
        }
        GameCfg.Zones = {
            { Id = 'fishPond', Name = '鱼塘', Scene = {} },
            { Id = 'shrimpPond', Name = '虾池', Scene = { grill_name = 'Z2_Grill' } },
            { Id = 'crabLake', Name = '蟹湖', Scene = {} },
            { Id = 'volcanoIsland', Name = '火山岛', Scene = {} },
            { Id = 'orphanZone', Name = '孤岛', Scene = {} },
            { Id = 'noChain', Name = '无链岛', Scene = {} },
            { Id = 'edgeZone', Name = '边角岛', Scene = {} },
        }
        GameCfg.Interact.Fishermen = {
            { ZoneId = 'fishPond', Exchange = { eelHead = 'duck', garHead = 'shrimpTicket' } },
            { ZoneId = 'volcanoIsland',
                Exchange = { item111 = 'item126', ['achievement.final'] = 'achievement.final' } },
            { ZoneId = 'shrimpPond', Exchange = {} },
            { ZoneId = 'noChain', Exchange = {} },
            { ZoneId = 'edgeZone', Exchange = {} },
        }
        GameCfg.Content.Exchanges = {
            { ZoneId = 'fishPond', EliteToken = 'eelHead', BossToken = 'garHead' },
            { ZoneId = 'volcanoIsland', EliteToken = 'item111', BossToken = 'achievement.final' },
            { ZoneId = 'shrimpPond', EliteToken = 'item147', BossToken = 'item147' },
            { ZoneId = 'edgeZone', EliteToken = 123, BossToken = 'achievement.ghost' },
        }
        GameCfg.Ferry.Routes = {
            { FromZoneId = 'fishPond', ToZoneId = 'shrimpPond',
                Outbound = { Ticket = 'shrimpTicket', CountdownSec = 5 }, Return = { Price = 10 } },
            { FromZoneId = 'crabLake', ToZoneId = 'fishPond',
                Outbound = { Ticket = 'item148', CountdownSec = 5 }, Return = { Price = 30 } },
            { FromZoneId = 'beachIsland', ToZoneId = 'ghostZone',
                Outbound = { Ticket = 'item150', CountdownSec = 5 }, Return = { Price = 90 } },
        }
        GameCfg.Items.Definitions = {
            eelHead = { Name = '鳗鱼头' }, garHead = { Name = '鳄雀鳝头' }, duck = { Name = '鸭饵' },
            shrimpTicket = { Name = '虾票' }, item111 = { Name = '火山信物' },
        }
        GameCfg.Achievements = { final = { Name = '通关成就' } }
    end)
    after_each(function()
        GameCfg.Zones = saved.zones
        GameCfg.Interact.Fishermen = saved.fishermen
        GameCfg.Content.Exchanges = saved.exchanges
        GameCfg.Ferry.Routes = saved.routes
        GameCfg.Items.Definitions = saved.items
        GameCfg.Achievements = saved.achievements
    end)

    it('test_missing_zone_or_npc_or_chain_returns_nil', function()
        assert.is_nil(Dialogue.Lines('nowhere')) -- 三张表都没有
        assert.is_nil(Dialogue.Lines('orphanZone')) -- 有分区没有钓鱼佬
        assert.is_nil(Dialogue.Lines('noChain')) -- 有钓鱼佬没有兑换链
        assert.is_nil(Dialogue.describe('nowhere'))
    end)

    it('test_volcano_zone_speaks_of_achievement', function()
        local lines = Dialogue.Lines('volcanoIsland')
        assert.same('火山岛的钓鱼佬：我什么都吃！选中鱼获或鱼饵再喂食，就能换金币。', lines[1])
        assert.same('未烤的火山信物换item126；首领饵在任何水域都能钓出对应首领。', lines[2])
        assert.same('未烤的通关成就换通关成就。', lines[3])
        assert.same('交付通关成就后达成通关成就；成就不占格，已达成后不会再次消耗信物。', lines[4])
        assert.same(9, #lines) -- 3 开场 + 1 分区 + 0 航线 + 1 烧烤 + 4 规则
    end)

    it('test_fish_pond_lines_cover_ferry_outbound_and_return', function()
        local lines = Dialogue.Lines('fishPond')
        assert.same('未烤的鳗鱼头换鸭饵；首领饵在任何水域都能钓出对应首领。', lines[2])
        assert.same('未烤的鳄雀鳝头换虾票。', lines[3])
        assert.same('交船票后倒计时出发，船边其他玩家可搭便船；返程按人支付金币。', lines[4])
        assert.same('交虾票后5秒前往虾池；从那里返程每人10金币。', lines[5])
        assert.same('从本区返回蟹湖，每人支付30金币后立即出发。', lines[6])
        assert.same('本区没有烧烤点，蟹湖起可以烤鱼。', lines[7])
        assert.same(RULES, { lines[8], lines[9], lines[10], lines[11] })
        assert.same(11, #lines)
        assert.same(table.concat(lines, '\n'), Dialogue.describe('fishPond'))
    end)

    it('test_grill_zone_gets_grill_hint_without_ferry_lines', function()
        local lines = Dialogue.Lines('shrimpPond')
        assert.same('从本区返回鱼塘，每人支付10金币后立即出发。', lines[5])
        assert.same('本区有烧烤点。烤制后按取出时的程度变现或恢复；烤糊会损毁并伤人。', lines[6])
        assert.same(10, #lines)
    end)

    it('test_item_and_zone_names_fall_back_to_tostring', function()
        local lines = Dialogue.Lines('edgeZone')
        assert.same('未烤的123换nil；首领饵在任何水域都能钓出对应首领。', lines[2])
        assert.same('未烤的achievement.ghost换nil。', lines[3])
    end)
end)
