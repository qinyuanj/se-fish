-- swarm2 slice-09：save_host 行为补测（写队列链、重试与取消、写档幂等/冲突、幂等请求回放、
-- GM 读档校验、槽选择收尾、安全落点恢复）。夹具与 tests/native/save_test.lua 同款：
-- 假 DataStore/Task/Player + 真 PlayerData，只从公开入口观察行为，不改被测实现。
local GameCfg = require('common.game_cfg')

-- 假 DataStore：内存表 + 可注入失败次数与 CAS 冲突次数
local function fakeStore(env)
    return {
        data = {},
        GetAsync = function(_, key)
            if env.failGet > 0 then env.failGet = env.failGet - 1 error('GetAsync 限流 301') end
            return env.store.data[key]
        end,
        SetAsync = function(_, key, value)
            if env.failSet > 0 then env.failSet = env.failSet - 1 error('SetAsync 限流 302') end
            env.store.data[key] = value
        end,
        UpdateAsync = function(_, key, transform)
            if env.failUpdate > 0 then env.failUpdate = env.failUpdate - 1 error('UpdateAsync 限流 303') end
            local rounds = 1 + env.casConflicts
            env.casConflicts = 0
            local result
            for _ = 1, rounds do result = transform(env.store.data[key]) end
            env.store.data[key] = result
            return result
        end,
    }
end

describe('TestCrap209SaveHost', function()
    local env, savedDebug, savedSlot, savedGame, savedSaveModule, savedVector3

    before_each(function()
        savedDebug = GameCfg.Debug
        savedSlot = GameCfg.Save.QaSlot
        savedGame = rawget(_G, 'game')
        savedVector3 = rawget(_G, 'Vector3')
        savedSaveModule = package.loaded['server.host.save_host']
        package.loaded['server.host.save_host'] = nil
        GameCfg.Debug = { Enabled = true, InitialGrants = savedDebug.InitialGrants }
        GameCfg.Save.QaSlot = ''
        env = { cfg = GameCfg, ops = {}, waits = {}, players = {}, dataInsts = {}, spawnQueue = {} }
        env.failGet, env.failSet, env.failUpdate, env.casConflicts = 0, 0, 0, 0
        env.store = fakeStore(env)
        env.deferSpawn = false
        env.now = 100
        env.flushSpawns = function()
            while #env.spawnQueue > 0 do
                local fn = table.remove(env.spawnQueue, 1)
                fn()
            end
        end
        env.task = {
            Spawn = function(_, fn)
                if env.deferSpawn then env.spawnQueue[#env.spawnQueue + 1] = fn else fn() end
            end,
            Wait = function(_, d) env.waits[#env.waits + 1] = d end,
        }
        _G.game = {
            GetService = function(_, name)
                if name == 'Task' then return env.task end
                if name == 'World' then return { GetServerTime = function() return env.now end } end
                if name == 'Players' then return { GetPlayers = function() return env.players end } end
                if name == 'DataStoreService' then
                    return { GetDataStore = function() return env.store end }
                end
            end,
            BindToClose = function(_, cb) env.boundClose = cb end,
        }
        _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
        env.save = assert(loadfile('server/host/save_host.lua'))()
        env.syncs = 0
        env.save.player_data = {
            send_item_bar = function() env.syncs = env.syncs + 1 end,
            get_data_inst = function(_, p) return env.dataInsts[p] end,
        }
        local PlayerData = assert(loadfile('server/data/player_data.lua'))()
        env.new_data = function(userId)
            local p = { UserId = userId, SetAttribute = function() end }
            local data = PlayerData.new(p)
            data:Init()
            env.dataInsts[p] = data
            return p, data
        end
        env.me, env.data = env.new_data(1)
        env.save:load_into(env.me, env.data)
        env.ops, env.waits, env.syncs = {}, {}, 0
        env.save.ledger = {}
    end)
    after_each(function()
        GameCfg.Save.QaSlot = savedSlot
        GameCfg.Debug = savedDebug
        package.loaded['server.host.save_host'] = savedSaveModule
        _G.game, _G.Vector3 = savedGame, savedVector3
        savedDebug, savedSlot, savedGame, savedSaveModule, savedVector3 = nil, nil, nil, nil, nil
        env = nil
    end)

    it('append_job_keeps_the_previous_tail_and_writes_jobs_in_order', function()
        env.deferSpawn = true
        local fired = {}
        local function note(tag)
            return function(ok) fired[#fired + 1] = tag .. ':' .. tostring(ok) end
        end
        assert(env.save:enqueue(1, env.data:Serialize(), 'a', note('a')))
        assert(env.save:enqueue(1, env.data:Serialize(), 'b', note('b')))
        local queue = env.save.pending[1]
        assert(queue.Reason == 'a' and queue.after and queue.after.Reason == 'b' and queue.after.after == nil)
        env.flushSpawns()
        assert(table.concat(fired, ',') == 'a:true,b:true')
        assert(env.save.pending[1] == nil)
        -- 队列里只剩一个没写、没回调的 job 时新 job 直接顶掉它（appendJob 的早退分支）
        env.deferSpawn = true
        assert(env.save:enqueue(1, env.data:Serialize(), 'c', nil))
        assert(env.save:enqueue(1, env.data:Serialize(), 'd', nil))
        assert(env.save.pending[1].Reason == 'd' and env.save.pending[1].after == nil)
        env.flushSpawns()
        assert(env.save.pending[1] == nil)
    end)

    it('drain_retries_are_capped_and_a_dead_session_cancels_the_chain', function()
        env.failUpdate = 1000
        -- GM 写不重试：失败一次就把结果交回去，不把会话拖进重试轮
        local gm = {}
        assert(env.save:enqueue(1, env.data:Serialize(), 'gm', function(ok, reason) gm.ok, gm.reason = ok, reason end))
        assert(gm.ok == false and gm.reason == 'retry')
        assert(env.save.pending[1] == nil and env.save.sessions[1].State == 'ready')
        -- 普通写失败 → 重试轮 1，job 留在队列里等下一轮
        local first, second, ghost = {}, {}, {}
        assert(env.save:enqueue(1, env.data:Serialize(), 'w1', function(ok, reason) first.ok, first.reason = ok, reason end))
        assert(env.save.pending[1].retry_rounds == 1)
        assert(env.save:enqueue(1, env.data:Serialize(), 'w2', function(ok, reason) second.ok, second.reason = ok, reason end))
        -- 重试轮 3、4：第 4 轮耗尽 → 关会话，挂在后面的写全部取消
        for _ = 1, 2 do env.save:drain(1) end
        assert(env.save.sessions[1].State == 'failed')
        assert(env.save.sessions[1].Error == '写档重试耗尽')
        assert(first.ok == false and first.reason == 'retry')
        assert(second.ok == false and second.reason == '写档失败')
        assert(ghost.ok == nil)
        assert(env.save.pending[1] == nil)
    end)

    it('write_job_is_idempotent_on_the_same_write_id_and_flags_revision_conflicts', function()
        env.deferSpawn = true
        assert(env.save:enqueue(1, env.data:Serialize(), 'x', nil))
        local job = env.save.pending[1]
        env.save.pending[1] = nil
        local ok, value = env.save:write_job(1, job)
        assert(ok and value.meta.write == job.Id)
        -- 同一个写编号再写一次：视为已成功，直接拿回现值（不覆盖、不推进修订）
        local again, same = env.save:write_job(1, job)
        assert(again and same.meta.revision == value.meta.revision)
        -- 修订基线被别人推走 → 冲突：会话判死并回 conflict
        local s = env.save.sessions[1]
        local stale = { session = s, Key = s.Key, Reason = 'stale', snapshot = env.data:Serialize() }
        stale.base_revision = value.meta.revision + 5
        stale.Id = 'stale-write-id'
        local written, reason = env.save:write_job(1, stale)
        assert(written == false and reason == 'conflict')
        assert(env.save.sessions[1].State == 'failed')
        assert(env.save.sessions[1].Error == '写入会话或修订冲突')
        -- 会话已经不在册：不再写
        env.save.sessions[1] = nil
        local gone, staleReason = env.save:write_job(1, job)
        assert(gone == false and staleReason == 'stale')
    end)

    it('resolve_request_replays_recorded_operations_and_rejects_forged_identity', function()
        local s = env.save.sessions[1]
        local ops = env.data.save_meta.operations
        ops[#ops + 1] = { id = '1:1', sequence = 1, kind = 'shop', request_key = s.token .. ':shop:7', result = { coin = 3 } }
        local op, how = env.save:resolve_request(env.me, env.data, 'shop', 7)
        assert(how == 'replay' and op.id == '1:1' and op.request_key == s.token .. ':shop:7')
        ops[#ops + 1] = { id = '1:2', sequence = 2, kind = 'shop', request_key = 'rk', result = {} }
        local op2, how2 = env.save:resolve_request(env.me, env.data, 'shop',
            { request_key = 'rk', id = '1:2', sequence = 2, kind = 'shop' })
        assert(how2 == 'replay' and op2.id == '1:2')
        -- 同一个键但自带身份对不上记录 → 冒用别人的结果
        assert(select(2, env.save:resolve_request(env.me, env.data, 'shop',
            { request_key = 'rk', id = '1:9', sequence = 9, kind = 'shop' })) == 'identity-conflict')
        -- 服务端没发过的身份 → 当作过期重试
        assert(select(2, env.save:resolve_request(env.me, env.data, 'shop',
            { request_key = 'unknown', id = '1:9', sequence = 9, kind = 'shop' })) == 'expired')
        -- 新身份：数字幂等号按 token:kind:number 拼键
        local fresh, freshHow = env.save:resolve_request(env.me, env.data, 'shop', 8)
        assert(freshHow == 'new' and fresh.request_key == s.token .. ':shop:8' and fresh.sequence == 1)
        for _, bad in ipairs({ 0, 1.5, 'x', true, { request_key = 'rk', id = '1:1', sequence = '1', kind = 'shop' } }) do
            assert(select(2, env.save:resolve_request(env.me, env.data, 'shop', bad)) == 'invalid')
        end
        assert(select(2, env.save:resolve_request(env.me, env.data, '', 1)) == 'invalid')
        assert(select(2, env.save:resolve_request(env.me, env.data, 5, 1)) == 'invalid')
        assert(select(2, env.save:resolve_request(nil, env.data, 'shop', 1)) == 'invalid')
        -- 暂停中发不出新身份
        s.paused = true
        assert(select(2, env.save:resolve_request(env.me, env.data, 'shop', 9)) == 'pending')
        s.paused = false
        -- 会话里登记的不是这个 player：同样发不出身份
        assert(select(2, env.save:resolve_request({ UserId = 1 }, env.data, 'shop', 9)) == 'pending')
    end)

    it('read_explicit_publishes_a_matching_save_and_refuses_broken_ones', function()
        assert(env.save:commit(1, env.data:Serialize(), 'seed'))
        local seen = {}
        assert(env.save:read_explicit(1, env.data, function(ok, reason) seen.ok, seen.reason = ok, reason end))
        assert(seen.ok == true and seen.reason == nil)
        -- 存档坏了：不动内存态，回统一失败原因
        env.store.data[env.save:key(1)] = 'garbage'
        seen = {}
        assert(env.save:read_explicit(1, env.data, function(ok, reason) seen.ok, seen.reason = ok, reason end))
        assert(seen.ok == false and seen.reason == '读取失败、状态已变化或存档无效')
        -- 读不到：同样失败
        env.store.data[env.save:key(1)] = nil
        env.failGet = 1000
        seen = {}
        assert(env.save:read_explicit(1, env.data, function(ok, reason) seen.ok, seen.reason = ok, reason end))
        assert(seen.ok == false)
        env.failGet = 0
        -- 会话在途结算中 → 直接拒绝
        env.save.sessions[1].transition = true
        local ready, why = env.save:read_explicit(1, env.data, function() end)
        assert(ready == false and why == '存档尚未就绪')
    end)

    it('select_next_slot_reports_progress_and_wakes_waiters', function()
        local s = env.save.sessions[1]
        local bad, why = env.save:select_next_slot(1, 'no space', nil)
        assert(bad == false and why == '存档槽须为 1—40 位字母、数字、下划线或连字符')
        local woke, result = 0, {}
        s.slot_waiters = { function() woke = woke + 1 end }
        env.deferSpawn = true
        assert(env.save:select_next_slot(1, 'slot_a', function(ok, reason) result.ok, result.reason = ok, reason end))
        env.flushSpawns()
        assert(s.next == 'slot_a' and s.slot_choosing == false and s.slot_waiters == nil)
        assert(woke == 1 and result.ok == true and result.reason == nil)
        assert(env.store.data[env.save:key(1) .. ':gm-slot'] == 'slot_a')
        -- 落库失败 → 槽位不变，回统一文案
        env.failSet = 1000
        env.deferSpawn = false
        local before = s.next
        local failed = {}
        assert(env.save:select_next_slot(1, 'slot_b', function(ok, reason) failed.ok, failed.reason = ok, reason end))
        assert(failed.ok == false and failed.reason == '存档槽选择未保存')
        assert(s.next == before)
        env.failSet = 0
        -- 已有一次选择在飞 → 拒绝并发
        s.slot_choosing = true
        local busy, busyWhy = env.save:select_next_slot(1, 'slot_c', function() end)
        assert(busy == false and busyWhy == '槽选择进行中或服务不可用')
        -- 会话已换：既不记 next 也不回结果
        s.slot_choosing = false
        env.deferSpawn = true
        local ghosted = false
        assert(env.save:select_next_slot(1, 'slot_d', function() ghosted = true end))
        env.save.sessions[1] = nil
        env.flushSpawns()
        assert(ghosted == false)
    end)

    it('restore_landing_teleports_and_logs_a_failed_teleport', function()
        local s = env.save.sessions[1]
        -- 落点标记失效（在边界外）才会重算并下发
        local function out_of_bounds()
            env.data.extra.travel.safePoint = { x = 1e6, y = 1e6, z = 1e6 }
        end
        local moved = {}
        out_of_bounds()
        env.me.Character = { SetPosition = function(_, pos) moved[#moved + 1] = pos end }
        env.save:restore_landing(1, env.me, env.data, s)
        assert(#moved == 1 and moved[1].x and moved[1].y)
        -- 传送炸了只记日志，不往外抛
        out_of_bounds()
        env.me.Character = { SetPosition = function() error('角色已销毁') end }
        env.save:restore_landing(1, env.me, env.data, s)
        -- 角色还没生成：等 CharacterAdded，回调只认同一个会话
        out_of_bounds()
        env.me.Character = nil
        local connected, later = {}, {}
        local handler
        env.me.CharacterAdded = {
            Connect = function(_, fn)
                handler = fn
                return { Disconnect = function() connected[#connected + 1] = 'disconnect' end }
            end,
        }
        env.save:restore_landing(1, env.me, env.data, s)
        assert(handler)
        local character = { SetPosition = function(_, pos) later[#later + 1] = pos end }
        env.save.sessions[1] = nil
        handler(character)
        assert(#connected == 1 and #later == 0)
        env.save.sessions[1] = s
        handler(character)
        assert(#connected == 2 and #later == 1)
        -- 老玩家对象连 CharacterAdded 都没有：直接返回
        out_of_bounds()
        env.me.CharacterAdded = nil
        env.save:restore_landing(1, env.me, env.data, s)
    end)
end)
