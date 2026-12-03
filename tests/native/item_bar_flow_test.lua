-- #86 迁移（原 tests/gameplay/item_bar_flow_test.lua）：道具栏动作的服务端请求流。
-- 被测入口：ItemBarAction / RequestItemBar 请求处理与 ItemBarState 回包；启用点：注入 RemoteEvent 替身。
local GameCfg = require('common.game_cfg')
local Mgr = require('server.host.player_data_host')
local ServerRuntime = require('server.server_runtime')

local function signal()
    local callbacks = {}
    return {
        Connect = function(_, fn)
            callbacks[#callbacks + 1] = fn
            return { Disconnect = function() end }
        end,
        Fire = function(_, ...) for _, fn in ipairs(callbacks) do fn(...) end end,
    }
end

describe("道具栏的请求流", function()
    local ctx

    -- 与旧 LuaUnit 的每例 set_up/tear_down 同级成对。
    -- #49：进图白送只在调试开关下发放，这些用例沿用它的起始库存（鱼竿在第 1 格、蚯蚓若干）。
    before_each(function()
        ctx = { events = {}, cooldowns = {}, enableCooldown = false, now = 0 }
        ctx.savedGrantDebug = GameCfg.Debug
        GameCfg.Debug = { Enabled = true, InitialGrants = ctx.savedGrantDebug.InitialGrants }
        ctx.previousRemote = Mgr.remote
        ctx.previousRuntime = Mgr.runtime
        ctx.previousVitals = Mgr.Vitals
        ctx.previousQuest = Mgr.Quest
        ctx.previousSave = Mgr.Save
        ctx.previousAbility = Mgr.Ability
        ctx.remote = { check_recd = function(_, player, name, duration)
            if not ctx.enableCooldown then return false end
            assert.same('ItemBarAction', name)
            assert.same(GameCfg.Items.ActionCooldownSec, duration)
            local expiry = ctx.cooldowns[player.UserId]
            if expiry and ctx.now <= expiry then return true end
            ctx.cooldowns[player.UserId] = ctx.now + duration
            return false
        end, get_re = function(_, name)
            if not ctx.events[name] then
                ctx.events[name] = {
                    OnServerEvent = signal(),
                    FireClient = function(_, player, state)
                        player.lastState = state
                        player.stateCount = (player.stateCount or 0) + 1
                    end,
                }
            end
            return ctx.events[name]
        end }
        Mgr.remote = ctx.remote
        ctx.runtime = ServerRuntime.new({
            remote = ctx.remote,
            player_data = Mgr,
            bait_spots = { Enabled = false },
            on_item_bar_state = function(p, snapshot)
                ctx.remote:get_re('ItemBarState'):FireClient(p, snapshot)
            end,
        })
        ctx.runtime:start()
        ctx.runtime:mark_started()
        ctx.join = function(p)
            ctx.runtime:on_player_added(p)
            local data = Mgr:get_data_inst(p)
            if data then ctx.runtime:on_save_ready(p, data) end
        end
        ctx.leave = function(p)
            ctx.runtime:on_player_removing(p)
        end
        ctx.player = { UserId = 341, attrs = {}, CharacterAdded = signal(), CharacterRemoving = signal() }
        function ctx.player:SetAttribute(key, value) self.attrs[key] = value end
        ctx.join(ctx.player)
    end)

    -- 配置、全局与玩家实例逐例回收；set_up 中途失败也照样清理。
    after_each(function()
        GameCfg.Debug = ctx.savedGrantDebug
        if ctx.runtime then ctx.runtime:shutdown() end
        if ctx.player then Mgr:on_player_removing(ctx.player) end
        Mgr.runtime = ctx.previousRuntime
        Mgr.Vitals = ctx.previousVitals
        Mgr.Quest = ctx.previousQuest
        Mgr.Save = ctx.previousSave
        Mgr.Ability = ctx.previousAbility
        Mgr.remote = ctx.previousRemote
    end)

    it("test_action_rate_limit_and_recovery", function()
        ctx.enableCooldown = true
        local action = ctx.events.ItemBarAction.OnServerEvent
        action:Fire(ctx.player, { action = 'Invalid', value = 'worm' })
        action:Fire(ctx.player, { action = 'EatBait', value = 'bogus' })
        action:Fire(ctx.player, { action = 'SelectSlot', value = '1' })
        assert.is_nil(ctx.cooldowns[ctx.player.UserId])
        local impostor = { UserId = ctx.player.UserId }
        action:Fire(impostor, { action = 'EatBait', value = 'worm' })
        assert.is_nil(ctx.cooldowns[ctx.player.UserId])
        action:Fire(ctx.player, { action = 'EatBait', value = 'worm' })
        assert.same(9, ctx.player.lastState.bait.worm)
        local sent = ctx.player.stateCount
        action:Fire(ctx.player, { action = 'EatBait', value = 'worm' })
        action:Fire(ctx.player, { action = 'SelectSlot', value = 1 })
        assert.same(9, ctx.player.lastState.bait.worm)
        assert.is_nil(ctx.player.lastState.selectedSlot)
        assert.same(sent, ctx.player.stateCount)
        ctx.now = GameCfg.Items.ActionCooldownSec + 0.001
        action:Fire(ctx.player, { action = 'SelectSlot', value = 1 })
        assert.same(1, ctx.player.lastState.selectedSlot)
        ctx.now = ctx.now + GameCfg.Items.ActionCooldownSec + 0.001
        action:Fire(ctx.player, { action = 'EatBait', value = 'worm' })
        assert.same(8, ctx.player.lastState.bait.worm)
    end)

    it("test_action_rate_limit_is_per_player", function()
        ctx.enableCooldown = true
        local other = { UserId = 342, CharacterAdded = signal(), CharacterRemoving = signal() }
        function other:SetAttribute() end
        ctx.join(other)
        local action = ctx.events.ItemBarAction.OnServerEvent
        action:Fire(ctx.player, { action = 'EatBait', value = 'worm' })
        action:Fire(other, { action = 'EatBait', value = 'worm' })
        assert.same(9, ctx.player.lastState.bait.worm)
        assert.same(9, other.lastState.bait.worm)
        ctx.leave(other)
    end)

    -- 请求通道的回包面：每个有效动作（含数据层直接消耗与客户端主动拉取）都推一次新的
    -- ItemBarState，客户端靠它刷新选中与鱼饵。选中 / 消耗 / 清选中的数据层规则由 item_bar_test 覆盖，
    -- 这里只守住回包与广播这个增量断言面。
    it("test_actions_reply_and_broadcast_state", function()
        local action = ctx.events.ItemBarAction.OnServerEvent
        local data = Mgr:get_data_inst(ctx.player)
        data:update_data(function(state) state.Bait.worm = 1 end, true)
        action:Fire(ctx.player, { action = 'SelectSlot', value = 1 })
        assert.same(1, ctx.player.lastState.selectedSlot)
        action:Fire(ctx.player, { action = 'SelectBait', value = 'worm' })
        assert.same('worm', ctx.player.lastState.selectedBait)
        assert.same(1, ctx.player.lastState.bait.worm)
        local previous = ctx.player.lastState
        action:Fire(ctx.player, { action = 'EatBait', value = 'worm' })
        assert.is_not.equal(ctx.player.lastState, previous) -- 吃完推新状态
        assert.same(0, ctx.player.lastState.bait.worm)
        assert.is_nil(ctx.player.lastState.selectedBait)
        -- 数据层直接消耗（抛竿）同样广播，不必等下一次动作
        data:update_data(function(state) state.Bait.worm = 1 end, true)
        action:Fire(ctx.player, { action = 'SelectBait', value = 'worm' })
        previous = ctx.player.lastState
        assert.is_true((data:consume_selected_bait()))
        Mgr:sync_player_tree(ctx.player)
        assert.is_not.equal(ctx.player.lastState, previous)
        assert.same(0, ctx.player.lastState.bait.worm)
        assert.is_nil(ctx.player.lastState.selectedBait)
        -- 客户端主动拉取：回包带上当前选中
        data:update_data(function(state) state.Bait.worm = 1 end, true)
        action:Fire(ctx.player, { action = 'SelectBait', value = 'worm' })
        previous = ctx.player.lastState
        ctx.events.RequestItemBar.OnServerEvent:Fire(ctx.player)
        assert.is_not.equal(ctx.player.lastState, previous)
        assert.same('worm', ctx.player.lastState.selectedBait)
    end)

    it("test_discard_and_depletion_update_reply", function()
        local action = ctx.events.ItemBarAction.OnServerEvent
        action:Fire(ctx.player, { action = 'SelectSlot', value = 1 })
        action:Fire(ctx.player, { action = 'DiscardSlot', value = 1 })
        assert.is_nil(ctx.player.lastState.selectedSlot)
        assert.is_nil(ctx.player.lastState.slots[1])
        Mgr:get_data_inst(ctx.player).data.Bait.worm = 1
        action:Fire(ctx.player, { action = 'EatBait', value = 'worm' })
        assert.same(0, ctx.player.lastState.bait.worm)
    end)

    -- “丢弃选中物”走 operate/discard：存档判定该格被丢弃后，再要世界把物件真的落到地面（commit_drop）。
    -- 失败方式：地面接口接不住时仍回 ok（客户端以为丢掉了，地上什么都没有）；
    -- 落地失败把已落账的存档回滚（重进物品复活）；落地调用传错容器或格位（丢错东西）。
    it("test_operate_discard_commits_to_world_and_reports_rejection", function()
        local data = Mgr:get_data_inst(ctx.player)
        local bar = GameCfg.Items.ContainerId.ItemBar
        local function putFish()
            data:update_data(function(state)
                state.containers[bar][1] = { itemId = 'carp', count = 1, containerId = bar, mult = 1.37 }
            end, true)
        end
        -- HoldSlot 是切换语义：已经选中该格时再调一次反而会取消选中。
        local function holdSlot()
            local held = data.extra.inventory.selection.held
            if held.kind == 'slot' and held.slot == 1 then return end
            assert.is_true(data:hold_slot(1))
        end
        local world = assert(ctx.runtime:get_world())
        local savedDrop = world.try_drop
        local calls, outcome = {}, true
        ctx.events.ItemBarResult = {
            OnServerEvent = signal(),
            FireClient = function(_, _, payload) ctx.results[#ctx.results + 1] = payload end,
        }
        ctx.results = {}
        world.try_drop = function(_, player, container, index)
            calls[#calls + 1] = { player = player, container = container, index = index }
            return outcome
        end
        local ok, err = pcall(function()
            local action = ctx.events.ItemBarAction.OnServerEvent
            putFish()
            holdSlot()
            action:Fire(ctx.player, { action = 'Operate', op = 'discard', slot = 1 })
            assert.same(1, #calls, '丢弃选中物必须交给世界落地')
            assert.same(ctx.player, calls[1].player)
            assert.same(bar, calls[1].container)
            assert.same(1, calls[1].index)
            assert.is_true(ctx.results[1].ok)
            assert.same('discard', ctx.results[1].op)
            assert.same('carp', ctx.results[1].itemId)

            putFish()
            holdSlot()
            outcome = false
            action:Fire(ctx.player, { action = 'Operate', op = 'discard', slot = 1 })
            assert.same(2, #calls, '落地失败也必须真的问过世界')
            assert.same(1, calls[2].index)
            assert.is_false(ctx.results[2].ok, '地面接不住时不得谎报成功')
            assert.same('discard', ctx.results[2].op)
            assert.same('drop-rejected', ctx.results[2].reason)
            assert.is_nil(ctx.results[2].itemId)
        end)
        world.try_drop = savedDrop
        if not ok then error(err, 0) end
    end)

    -- EatSlot 动作通道（#53 吃鱼获；#85 验收「转入道具栏后可吃」依赖它）。失败方式（先列后写）：
    --   1. EatSlot 不在 actions 表里，动作在 method 查找处被静默丢弃，选中鱼获点「吃」没反应
    --      （#53 的特例分支排在 method 判空之后，从来没接通；ba6a78c 重构时按死代码删掉了）；
    --   2. 吃的不是选中格（value 与 SelectedSlot 不符也生效），或鱼竿等没配 EatPercent 的物品也能吃；
    --   3. Vitals 拒绝（死亡期间）仍扣格，或只扣格不走 Vitals:eat 恢复血量饥饿；
    --   4. 吃完不推送 ItemBarState，客户端残留旧格子与选中态。
    it("test_eat_slot_action_consumes_selected_food_and_heals", function()
        local data = Mgr:get_data_inst(ctx.player)
        local bar = GameCfg.Items.ContainerId.ItemBar
        local function putFish()
            data:update_data(function(state)
                state.containers[bar][2] = { itemId = 'carp', count = 1, containerId = bar }
            end, true)
        end
        local healed = {}
        local canEat = true
        Mgr.Vitals = {
            can_eat = function() return canEat end,
            eat = function(_, _, itemId) healed[#healed + 1] = itemId end,
        }
        -- pcall 包住主体：Vitals 挂上后即使断言失败也要摘掉，再抛错让本例失败。
        local ok, err = pcall(function()
            local action = ctx.events.ItemBarAction.OnServerEvent
            putFish()
            action:Fire(ctx.player, { action = 'EatSlot', value = 2 }) -- 未选中任何格：不吃
            assert.is_not_nil(data.data.containers[bar][2])
            action:Fire(ctx.player, { action = 'SelectSlot', value = 2 })
            action:Fire(ctx.player, { action = 'EatSlot', value = 1 }) -- 与选中格不符：不吃
            assert.is_not_nil(data.data.containers[bar][2])
            canEat = false -- Vitals 拒绝（如死亡期间）：不扣格、不恢复
            action:Fire(ctx.player, { action = 'EatSlot', value = 2 })
            assert.is_not_nil(data.data.containers[bar][2])
            assert.same({}, healed)
            canEat = true
            local sent = ctx.player.stateCount
            action:Fire(ctx.player, { action = 'EatSlot', value = 2 })
            assert.is_nil(data.data.containers[bar][2])
            assert.same({ 'carp' }, healed)
            assert.is_true(ctx.player.stateCount > sent) -- 吃完推送了新状态
            assert.is_nil(ctx.player.lastState.slots[2])
            assert.is_nil(ctx.player.lastState.selectedSlot)
            action:Fire(ctx.player, { action = 'SelectSlot', value = 1 }) -- 鱼竿没配 EatPercent：不能吃
            action:Fire(ctx.player, { action = 'EatSlot', value = 1 })
            assert.is_not_nil(data.data.containers[bar][1])
            assert.same({ 'carp' }, healed)
        end)
        Mgr.Vitals = nil
        if not ok then error(err, 0) end
    end)

    it("test_external_item_depletion_broadcasts_state", function()
        ctx.events.ItemBarAction.OnServerEvent:Fire(ctx.player, { action = 'SelectSlot', value = 1 })
        Mgr:get_data_inst(ctx.player):update_data(function(data)
            data.containers[GameCfg.Items.ContainerId.ItemBar][1].count = 0
        end, true)
        Mgr:sync_player_tree(ctx.player)
        assert.is_nil(ctx.player.lastState.selectedSlot)
        assert.is_nil(ctx.player.lastState.slots[1])
    end)

    it("test_reject_invalid_commands_and_other_player", function()
        local action = ctx.events.ItemBarAction.OnServerEvent
        local previous = ctx.player.lastState
        action:Fire(ctx.player, { action = 'Invalid' })
        action:Fire(ctx.player, { action = 'DiscardSlot', value = '1' })
        action:Fire(ctx.player, { action = 'SelectBait', value = 'other' })
        action:Fire(ctx.player, { action = 'ConsumeSelectedBait' })
        action:Fire(ctx.player, 'SelectSlot')
        assert.equal(ctx.player.lastState, previous)
        local stranger = { UserId = ctx.player.UserId }
        action:Fire(stranger, { action = 'DiscardSlot', value = 1 })
        assert.same('starterRod', Mgr:get_data_inst(ctx.player):get_item_bar_snapshot().slots[1].itemId)
    end)

    -- #52 新手任务「挂饵」事实（失败方式：取消挂饵 / 挂不存在或已用完的饵也报挂饵；
    --   每次挂饵不带唯一 eventId；别的动作也报挂饵）
    it("test_select_bait_success_notifies_equip_with_distinct_ids", function()
        local facts = {}
        Mgr.Quest = { notify = function(_, kind, player, payload)
            facts[#facts + 1] = { kind = kind, player = player, itemId = payload.itemId, eventId = payload.eventId }
            return true
        end }
        -- pcall 包住主体：Quest 挂上后即使断言失败也要摘掉，再抛错让本例失败。
        local ok, err = pcall(function()
            local action = ctx.events.ItemBarAction.OnServerEvent
            action:Fire(ctx.player, { action = 'SelectSlot', value = 1 })
            action:Fire(ctx.player, { action = 'SelectBait', value = 'other' })
            action:Fire(ctx.player, { action = 'SelectBait' })
            action:Fire(ctx.player, { action = 'EatBait', value = 'worm' })
            assert.same(0, #facts)
            action:Fire(ctx.player, { action = 'SelectBait', value = 'worm' })
            action:Fire(ctx.player, { action = 'SelectBait', value = 'worm' })
            assert.same(2, #facts)
            assert.same('EquipBait', facts[1].kind)
            assert.same('worm', facts[1].itemId)
            assert.same(ctx.player, facts[1].player)
            assert.is_not_nil(facts[1].eventId)
            assert.is_not.equal(facts[1].eventId, facts[2].eventId)
            Mgr:get_data_inst(ctx.player):update_data(function(state) state.Bait.worm = 0 end, true)
            action:Fire(ctx.player, { action = 'SelectBait', value = 'worm' })
            assert.same(2, #facts)
        end)
        Mgr.Quest = nil
        if not ok then error(err, 0) end
    end)

    it("test_send_item_bar_without_player_tree_logs_and_skips_direct_fire", function()
        local isolated = assert(loadfile('server/host/player_data_host.lua'))()
        local lone = { UserId = 349, attrs = {}, CharacterAdded = signal(), CharacterRemoving = signal() }
        function lone:SetAttribute(key, value) self.attrs[key] = value end
        local logs = {}
        local saved_print = _G.print
        _G.print = function(...)
            local parts = {}
            for i = 1, select('#', ...) do parts[i] = tostring(select(i, ...)) end
            logs[#logs + 1] = table.concat(parts, '\t')
        end
        local result
        local ok, err = pcall(function()
            isolated:on_player_added(lone)
            result = isolated:send_item_bar(lone, true)
            isolated:on_player_removing(lone)
        end)
        _G.print = saved_print
        assert.is_true(ok, tostring(err))
        assert.is_false(result)
        assert.is_nil(lone.lastState)
        assert.is_nil(lone.stateCount)
        local joined = table.concat(logs, '\n')
        assert.is_truthy(joined:find('[PlayerDataHost]', 1, true))
        assert.is_truthy(joined:find('PlayerTree', 1, true))
    end)
end)
