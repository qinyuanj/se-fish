-- #88 迁移：存档地基（原 tests/gameplay/save_foundation_test.lua，9 例）。
-- #123 失败方式先列：pending/failed 可变操作与空档写；v1 财产/实例丢失；坏档或未知版本被洗白；
-- 写成功回包丢失、重试重复扣费；旧会话回调覆盖新会话；操作日志清理后重放；离场/关服漏写。
-- 被测入口：真实 PlayerData 迁移与 SaveHost 公共接口；启用点：_G.game 注入 Task/DataStore Fake。
-- it 按旧 LuaUnit 的方法名字典序注册，保持与旧套件一致的案例顺序。
-- 引擎边界替身必须写真实全局（_G.game）：MgrSave 由 loadfile 得到独立 chunk，
-- 其 _ENV 是真实 _G，Busted 的逐文件沙箱里裸赋值只改沙箱、模块读不到。
local PlayerData = require('server.rules.player_data')
local ModuleCache = require('tests.support.module_cache')

describe('TestSaveFoundation', function()
    local env, savedGame

    -- 逐例夹具：旧 LuaUnit 每例都跑 set_up/tear_down，这里同样用 before_each/after_each。
    -- before_each 第一步保存 _G.game 原值，因此夹具中途抛错时 after_each 仍能恢复全局。
    before_each(function()
        savedGame = rawget(_G, 'game')
        env = { values = {}, queue = {} }
        env.store = {
            GetAsync = function(_, key)
                if env.readFailure then error('读档失败') end
                return env.values[key]
            end,
            UpdateAsync = function(_, key, transform)
                if env.writeFailure then error('写档失败') end
                local value = transform(env.values[key])
                if value then env.values[key] = value end
                if env.loseReply then env.loseReply = false error('写成功但回包丢失') end
                return value
            end,
            SetAsync = function(_, key, value) env.values[key] = value end,
        }
        _G.game = { GetService = function(_, name)
            if name == 'Task' then return { Spawn = function(_, fn) env.queue[#env.queue + 1] = fn end,
                Wait = function() end } end
            if name == 'DataStoreService' then return { GetDataStore = function() return env.store end } end
            if name == 'World' then return { GetServerTime = function() return 100 end } end
            if name == 'Players' then return { GetPlayers = function() return {} end } end
        end }
        env.save = assert(ModuleCache.loadfile('server/host/save_host.lua'))()
        env.save.clock = { now = function() return 100 end }
        env.save.get_players = function() return {} end
    end)
    after_each(function()
        _G.game = savedGame
        savedGame = nil
        env = nil
    end)

    local function drain()
        while #env.queue > 0 do table.remove(env.queue, 1)() end
    end

    local function join(id)
        local player = { UserId = id, SetAttribute = function() end }
        local data = PlayerData.new(player)
        data:init(true)
        env.save:load_into(player, data)
        return player, data
    end

    it('test_callback_failure_does_not_block_following_write', function()
        local player, data = join(61)
        drain()
        local op = env.save:next_operation(player, 'bonus')
        assert.is_true(env.save:execute(player, data, op, function(draft)
            draft:add_coin(1)
            return { paid = 1 }
        end, function() error('回包失败') end))
        drain()
        assert.is_true(data:add_coin(1))
        assert.is_true(env.save:save(61, data:serialize(), 'next'))
        drain()
        assert.same(2, env.values.u61.coin)
    end)

    it('test_corrupt_selection_and_oversized_save_never_claim_ready', function()
        local player, data = join(70)
        drain()
        local save = data:serialize()
        save.extra.inventory.selection = nil
        assert.is_false(data:apply_save(save))
        assert.same('ready', data.load_state)
        data.extra.story.read.huge = string.rep('中', 90000)
        assert.is_false(env.save:save(70, data:serialize(), 'oversized'))
        assert.is_nil(env.values.u70.extra.story.read.huge)
    end)

    it('test_failed_load_never_becomes_new_save_and_old_callback_cannot_publish', function()
        env.readFailure = true
        local player, data = join(20)
        drain()
        assert.same('failed', data.load_state)
        assert.is_false(env.save:save(20, { v = 1, coin = 0 }, 'leave'))
        assert.is_nil(env.values.u20)
        env.readFailure = false
        local _, stale = join(21)
        local _, current = join(21)
        drain()
        assert.is_false(stale.inited)
        assert.same('ready', current.load_state)
        assert.is_not_nil(current:serialize().meta.session)
    end)

    it('test_log_is_bounded_and_cleaned_identity_cannot_replay', function()
        local player, data = join(41)
        drain()
        local first
        for i = 1, 65 do
            local op = env.save:next_operation(player, 'reward')
            first = first or op
            assert.is_true(env.save:execute(player, data, op, function(draft)
                draft:add_coin(1)
                return { coin = i }
            end, function() end))
            drain()
        end
        assert.same(65, data.data.coin)
        assert.same(64, #data:serialize().meta.operations)
        local ok, reason = env.save:execute(player, data, first, function() error('不能重新执行') end, function() end)
        assert.is_false(ok)
        assert.same('expired', reason)
    end)

    it('test_operation_lost_reply_retry_rejoin_and_expired_identity_never_double_charge', function()
        local player, data = join(30)
        drain()
        data:add_coin(100)
        local op = env.save:next_operation(player, 'buy-rod')
        local result
        env.loseReply = true
        local function buy(draft)
            if not draft:spend_coin(5, nil, 'buy-rod') then return nil, 'coin' end
            draft:grant_item('starterRod', 1)
            return { paid = 5, item = 'starterRod' }
        end
        assert.is_true(env.save:execute(player, data, op, buy, function(ok, value) result = { ok, value } end))
        assert.is_false(data:add_coin(999))
        drain()
        assert.is_true(result[1])
        assert.same(95, data.data.coin)
        local count = data:item_count('starterRod')
        local _, rejoined = join(30)
        drain()
        assert.is_true(env.save:execute(rejoined.Player, rejoined, op, buy, function(ok, value) result = { ok, value } end))
        drain()
        assert.same(95, rejoined.data.coin)
        assert.same(count, rejoined:item_count('starterRod'))
        assert.same(5, result[2].paid)
        assert.same(1, #rejoined:serialize().meta.operations)
    end)

    it('test_pending_rejects_mutation_and_snapshot_until_explicit_new_save', function()
        local data = PlayerData.new({ UserId = 123, SetAttribute = function() end })
        data:init(true)
        assert.same('pending', data.load_state)
        assert.is_false(data:add_coin(10))
        assert.is_false(data:add_bait('worm', 1))
        assert.is_nil(data:serialize())
        assert.is_true(data:complete_load(nil))
        assert.same('ready', data.load_state)
        assert.is_true(data:add_coin(10))
        assert.same(10, data:serialize().coin)
    end)

    it('test_resolve_request_replays_only_exact_identity_after_rejoin', function()
        local player, data = join(60)
        drain()
        local op, mode = env.save:resolve_request(player, data, 'shop', 7)
        assert.same('new', mode)
        local result
        assert.is_true(env.save:execute(player, data, op, function(draft)
            draft:add_coin(9)
            return { awarded = 9 }
        end, function(ok, value) result = value end))
        drain()
        assert.same(9, result.awarded)
        local nextPlayer, nextData = join(60)
        drain()
        local replay, replayMode = env.save:resolve_request(nextPlayer, nextData, 'shop', op)
        assert.same('replay', replayMode)
        assert.same(op.request_key, replay.request_key)
        op.id = '60:999'
        assert.is_nil(env.save:resolve_request(nextPlayer, nextData, 'shop', op))
    end)

    it('test_retry_queue_preserves_operation_and_rejects_old_session_write', function()
        local player, data = join(40)
        drain()
        data:add_coin(20)
        local op = env.save:next_operation(player, 'ticket')
        env.writeFailure = true
        local replies = 0
        assert.is_true(env.save:execute(player, data, op, function(draft)
            draft:spend_coin(7)
            draft.extra.recovery.ticket = { operation = op.id, destination = 'shrimpPond', state = 'pending' }
            return { paid = 7 }
        end, function() replies = replies + 1 end))
        drain()
        assert.same(0, replies)
        assert.is_false(data.inited)
        env.writeFailure = false
        env.save:update()
        drain()
        assert.same(1, replies)
        assert.same(13, data.data.coin)
        assert.same('40:1', data:serialize().extra.recovery.ticket.operation)
        local stale = data:serialize()
        local _, current = join(40)
        drain()
        assert.is_false(env.save:save(40, stale, 'old-session'))
        assert.is_false(data:add_coin(1))
        assert.same(13, current.data.coin)
    end)

    it('test_v2_loads_every_instance_and_rejects_v1_and_bad_save_atomically', function()
        local Migration = require('server.rules.player_data_migration')
        local data = PlayerData.new({ UserId = 124, SetAttribute = function() end })
        data:init(true)
        local v1 = { v = 1, coin = 730, up = 1, zone = 'shrimpPond', bait = { worm = 9 },
            bar = { { i = 2, id = 'eelHead', n = 1, m = 1.75 } },
            bp = { { i = 8, id = 'riverShrimp', n = 1, m = 1.14 } } }
        assert.is_false(data:complete_load(v1))
        data:init(true)
        local valid = { v = 2, coin = 730, up = 1, zone = 'shrimpPond', bait = { worm = 9 },
            bar = { { i = 2, id = 'eelHead', n = 1, m = 1.75 } },
            bp = { { i = 8, id = 'riverShrimp', n = 1, m = 1.14 } },
            extra = Migration.defaults('shrimpPond'),
            meta = { epoch = 0, revision = 0, sequence = 0, floor = 0, operations = {} } }
        assert.is_true(data:complete_load(valid))
        local saved = data:serialize()
        assert.same(2, saved.v)
        assert.same(730, saved.coin)
        assert.same(1.75, saved.bar[1].m)
        assert.same(8, saved.bp[1].i)
        assert.same(1.14, saved.bp[1].m)
        assert.same('shrimpPond', saved.zone)
        assert.same(300, saved.extra.survival.health)
        assert.same({}, saved.extra.inventory.weapons)
        saved.v = 500
        assert.is_false(data:apply_save(saved))
        assert.same(730, data.data.coin)
        valid.bar[1].m = 0 / 0
        assert.is_false(data:apply_save(valid))
        assert.same(1, data:item_count('eelHead'))
    end)
end)
