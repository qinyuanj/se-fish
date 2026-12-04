-- 烧烤跨系统行为回归（曲线、会话生命周期与烤糊结算已由 spec/10_grill_curve_test 与 server_grill_310_test 接手）。
-- 保留独有跨系统契约：倍率来源兼容、存档往返、吃通道与恢复量、回收售卖、抽奖资格。
local GameCfg = require('common.rules.game_cfg')
local PlayerData = require('server.rules.player_data')
local LotteryEligibility = require('common.rules.lottery_eligibility')
local ShopFeedHost = require('tests.support.shop_feed_host')

local function signal()
    local handlers = {}
    return {
        Connect = function(_, fn)
            handlers[#handlers + 1] = fn
            return { Disconnect = function() for i, cb in ipairs(handlers) do
                if cb == fn then handlers[i] = nil end
            end end }
        end,
        Fire = function(_, ...) for _, cb in ipairs(handlers) do cb(...) end end,
    }
end

-- 烤制倍率表示统一（取出倍率可以是 (0, 1.5] 的任意值）
describe("烤制倍率的来源", function()
    -- cook_rate 统一读取三种来源：顶层数值（内存格位/快照）、saved.k（读档还原）、
    -- 旧布尔 saved.cooked（#127 之前的手工标记，等价烤熟价倍率）；非法值一律 nil
    it("test_sources", function()
        assert.same(0.75, GameCfg.Items.cook_rate({ cooked = 0.75 }))
        assert.same(1.2, GameCfg.Items.cook_rate({ saved = { k = 1.2 } }))
        assert.same(GameCfg.Items.CookedPriceScale, GameCfg.Items.cook_rate({ saved = { cooked = true } }))
        assert.is_nil(GameCfg.Items.cook_rate({}))
        assert.is_nil(GameCfg.Items.cook_rate({ cooked = 0 }))
        assert.is_nil(GameCfg.Items.cook_rate({ cooked = -1 }))
        assert.is_nil(GameCfg.Items.cook_rate({ cooked = 'x' }))
        assert.is_nil(GameCfg.Items.cook_rate(nil))
    end)
end)

describe("烤制值的存档字段", function()
    local ctx

    before_each(function()
        ctx = {}
        ctx.oldDebug = GameCfg.Debug
        GameCfg.Debug = { Enabled = false }
        ctx.player = { UserId = 73001, SetAttribute = function() end }
        ctx.data = PlayerData.new(ctx.player)
        ctx.data:init()
    end)

    after_each(function()
        GameCfg.Debug = ctx.oldDebug
    end)

    -- PlayerData 存档往返契约：曲线下降段取出的倍率 <1，序列化往返不丢、不被 Migrate 拒收
    it("test_sub_one_rate_survives_save_roundtrip", function()
        assert.is_true(ctx.data:add_item('bass', 1.5, 0.75))
        local snapshot = ctx.data:serialize()
        local restored = PlayerData.new(ctx.player)
        restored:init()
        assert.is_true(restored:apply_save(snapshot))
        local entry = restored.data.containers[GameCfg.Items.ContainerId.ItemBar][1]
        assert.same(0.75, entry.cooked)
        assert.same(0.75, entry.saved.k)
    end)

    -- 倍率 0（烤糊）与负数永远是坏档：烤糊物品根本不进入库存
    it("test_zero_or_negative_rate_is_rejected", function()
        assert.is_true(ctx.data:add_item('bass', 1.5, 0.75))
        local snapshot = ctx.data:serialize()
        snapshot.bar[1].k = 0
        assert.is_false(ctx.data:apply_save(snapshot))
        local snapshot2 = ctx.data:serialize()
        snapshot2.bar[1].k = -0.5
        assert.is_false(ctx.data:apply_save(snapshot2))
    end)
end)

-- 吃通道接线（operate 两步吃烤鱼时把格位倍率带给 Vitals）
describe("吃通道传递烤制倍率", function()
    local ctx

    before_each(function()
        ctx = { events = {}, eaten = {} }
        ctx.oldDebug = GameCfg.Debug
        GameCfg.Debug = { Enabled = false }
        ctx.remote = { check_recd = function() return false end, get_re = function(_, name)
            if not ctx.events[name] then
                ctx.events[name] = { OnServerEvent = signal(),
                    FireClient = function(_, player, payload) player.last_result = payload end }
            end
            return ctx.events[name]
        end }
        ctx.player = { UserId = 9102, Character = { Name = 'Eggy' },
            CharacterAdded = signal(), CharacterRemoving = signal(), SetAttribute = function() end }
        ctx.mgr = assert(loadfile('server/host/player_data_host.lua'))()
        ctx.mgr.remote = ctx.remote
        ctx.mgr.Vitals = { can_eat = function() return true end,
            eat = function(_, _, itemId, rate)
                ctx.eaten[#ctx.eaten + 1] = { itemId = itemId, rate = rate }
                return true
            end }
        ctx.mgr:on_player_added(ctx.player)
        ctx.data = ctx.mgr:get_data_inst(ctx.player)
        local SpokeClock = require('common.rules.spoke_clock')
        local PlayerTree = require('server.gameplay.player_tree.player_tree')
        ctx.tree = PlayerTree.spawn({ player = ctx.player, data = ctx.data, clock = SpokeClock.new(0),
            remote = ctx.remote, vitals = ctx.mgr.Vitals })
        ctx.events.ItemBarAction = ctx.remote:get_re('ItemBarAction')
        ctx.events.ItemBarAction.OnServerEvent:Connect(function(p, payload)
            if p == ctx.player then
                ctx.tree:apply_save_snapshot(ctx.data)
                ctx.tree:dispatch_action('item_bar', payload)
            end
        end)
    end)

    after_each(function()
        if ctx.tree then ctx.tree:dispose() end
        if ctx.mgr then
            if ctx.player then ctx.mgr:on_player_removing(ctx.player) end
            ctx.mgr.Vitals = nil
        end
        GameCfg.Debug = ctx.oldDebug
    end)

    local function operate(payload)
        ctx.events.ItemBarAction.OnServerEvent:Fire(ctx.player, payload)
        return ctx.player.last_result
    end

    -- #137 审查修复：吃通道走 cook_rate 统一口径，#127 之前的旧布尔档 saved.cooked==true 按烤熟价倍率恢复
    it("test_operate_eat_legacy_boolean_archive_passes_scale", function()
        assert.is_true(ctx.data:add_item('carp', 1.5))
        local entry = ctx.data.data.containers[GameCfg.Items.ContainerId.ItemBar][1]
        entry.saved = { [GameCfg.Items.CookedFlag] = true }
        operate({ action = 'Operate', op = 'eat', slot = 1 })
        operate({ action = 'Operate', op = 'eat', slot = 1 })
        assert.same(1, #ctx.eaten)
        assert.same(GameCfg.Items.CookedPriceScale, ctx.eaten[1].rate, '旧布尔档按烤熟价倍率恢复')
    end)

    it("test_operate_eat_passes_cook_rate", function()
        assert.is_true(ctx.data:add_item('carp', 1.5, 1.5))
        operate({ action = 'Operate', op = 'eat', slot = 1 })
        local second = operate({ action = 'Operate', op = 'eat', slot = 1 })
        assert.same(true, second.ok)
        assert.same(1, #ctx.eaten)
        assert.same('carp', ctx.eaten[1].itemId)
        assert.same(1.5, ctx.eaten[1].rate, '烤鱼按倍率恢复')
    end)

    it("test_operate_eat_plain_fish_passes_no_rate", function()
        assert.is_true(ctx.data:add_item('carp', 1.5))
        operate({ action = 'Operate', op = 'eat', slot = 1 })
        operate({ action = 'Operate', op = 'eat', slot = 1 })
        assert.same(1, #ctx.eaten)
        assert.is_nil(ctx.eaten[1].rate)
    end)
end)

describe("吃烤鱼的恢复量", function()
    local ctx

    before_each(function()
        ctx = {}
        ctx.oldGame = _G.game
        ctx.now = 500
        _G.game = { GetService = function(_, name)
            if name == 'World' then return { GetServerTime = function() return ctx.now end } end
        end }
        local Host = require('tests.support.life_host')
        ctx.host = Host.start({ now = 500 })
        ctx.vitals = ctx.host.runtime.life
        ctx.player = Host.player(9101)
        ctx.player.Character.Controller.Health = 100
        ctx.controller = ctx.player.Character.Controller
        ctx.host:add(ctx.player)
        ctx.vitals:set_hunger(ctx.player, 0)
    end)

    -- 玩家与引擎全局逐例恢复；set_up 中途失败也照样清理。
    after_each(function()
        if ctx.host then ctx.host:shutdown() end
        _G.game = ctx.oldGame
    end)

    -- 恢复量同倍率（验收：价格、恢复量同乘当时倍率）：电鳗头 EatPercent=50，
    -- 烤熟 1.5 倍 → 恢复 75%（225 饥饿）；未烤 → 50%（150）；下降段 0.5 倍 → 25%（75）
    it("test_eat_restores_scaled_by_cook_rate", function()
        assert.is_true(ctx.vitals:eat(ctx.player, 'eelHead', 1.5))
        assert.same(225, ctx.host:tree(ctx.player).states.hunger:now())
        assert.same(300, ctx.controller.Health, '100 + 225 封顶 300')

        local tree = ctx.host:tree(ctx.player)
        ctx.vitals:set_hunger(ctx.player, 0)
        ctx.controller.Health = 100
        assert.is_true(ctx.vitals:eat(ctx.player, 'eelHead'))
        assert.same(150, tree.states.hunger:now(), '未烤按原恢复量')
        assert.same(250, ctx.controller.Health)

        ctx.vitals:set_hunger(ctx.player, 0)
        ctx.controller.Health = 100
        assert.is_true(ctx.vitals:eat(ctx.player, 'eelHead', 0.5))
        assert.same(75, tree.states.hunger:now(), '下降段取出恢复量打折')
        assert.same(175, ctx.controller.Health)
    end)

    -- 非法倍率按未烤处理，不能吃时（死亡）照旧拒绝
    it("test_eat_with_bad_rate_falls_back_to_plain", function()
        assert.is_true(ctx.vitals:eat(ctx.player, 'eelHead', -1))
        assert.same(150, ctx.host:tree(ctx.player).states.hunger:now())
    end)
end)

describe("回收烤鱼的金币结算", function()
    local ctx

    before_each(function()
        ctx = { seq = 0 }
        ctx.cfg = GameCfg
        ctx.host = ShopFeedHost.start()
        ctx.player, ctx.data = ctx.host:join(1, GameCfg.Interact.Fishermen[1].AnchorNames[1])
        ctx.replies = ctx.host.results[1].InteractResult
    end)

    -- 配置模块缓存与全局逐例恢复；set_up 中途失败也照样清理。
    after_each(function()
        ctx.host:shutdown()
    end)

    local function feed()
        ctx.seq = ctx.seq + 1
        local reply = ctx.host:send(ctx.player, 'InteractAction', { target = 'fisherman', action = 'Feed', seq = ctx.seq })
        return reply and reply.ok or false
    end

    local function last_reply()
        return ctx.replies[#ctx.replies]
    end

    -- 数值烤制倍率的鱼获按当时倍率结金币（不再只看布尔标记）
    it("test_numeric_cooked_fish_sells_at_rate", function()
        assert.is_true(ctx.data:add_item('bass', 2, 0.75))
        assert.is_true(ctx.data:select_slot(1))
        assert.is_true(feed())
        assert.same(9, ctx.data.data.FishCoin) -- floor(6 × 2 × 0.75)
    end)

    -- 数值标记的烤过信物不能走兑换链，只按倍率售卖
    it("test_numeric_cooked_token_never_exchanges", function()
        assert.is_true(ctx.data:add_item('eelHead', nil, 1.2))
        assert.is_true(ctx.data:select_slot(1))
        assert.is_true(feed())
        assert.same(0, ctx.data:item_count('eelHead'))
        assert.same(0, ctx.data:item_count('duck'), '烤过的精英信物不能再换首领饵')
        assert.same(12, ctx.data.data.FishCoin) -- floor(10 × 1 × 1.2)
        assert.is_nil(last_reply().exchange)
    end)
end)

describe("烤过物品的抽奖资格", function()
    -- #138 抽奖机守卫（本单先留接口）：烤过信物/极品鱼获哪怕倍率 <1 也算烤过，拒绝投入
    it("test_cooked_rate_below_one_is_still_cooked", function()
        local ok, reason = LotteryEligibility.check({ itemId = 'item47', count = 1, mult = 1.2, cooked = 0.75 })
        assert.is_false(ok)
        assert.same('cooked', reason)
    end)

    it("test_uncooked_premium_still_eligible", function()
        assert.is_true(LotteryEligibility.check({ itemId = 'item47', count = 1, mult = 1.2 }))
    end)
end)

describe("烤鱼的售价", function()
    -- 旧布尔标记仍是烤熟价 ×1.5
    it("test_legacy_boolean_keeps_cooked_scale", function()
        assert.same(30, GameCfg.Items.sale_price('garHead', nil, true))  -- floor(20 × 1 × 1.5)
        assert.same(18, GameCfg.Items.sale_price('bass', 2, true))
        assert.same(12, GameCfg.Items.sale_price('bass', 2))             -- 未烤原价
    end)

    -- 取出倍率直接定价：价格 = 基础价 × 个体倍率 × 烤制倍率（#137）
    it("test_numeric_rate_prices", function()
        assert.same(25, GameCfg.Items.sale_price('garHead', nil, 1.25))  -- floor(20 × 1 × 1.25)
        assert.same(10, GameCfg.Items.sale_price('garHead', nil, 0.5))   -- 下降段取出也值钱
        assert.same(9, GameCfg.Items.sale_price('bass', 2, 0.75))        -- floor(6 × 2 × 0.75)
        assert.same(18, GameCfg.Items.sale_price('bass', 2, 1.5))        -- floor(6 × 2 × 1.5)
    end)
end)
