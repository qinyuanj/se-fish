-- #86 持有操作的服务端分发（L2 PlayerTree/PlayerInventoryActions）。
local GameCfg = require('common.rules.game_cfg')
local SpokeClock = require('common.rules.spoke_clock')
local PlayerTree = require('server.gameplay.player_tree.player_tree')
local Mgr = require('server.host.player_data_host')

local function signal()
    local callbacks = {}
    return {
        Connect = function(_, fn)
            callbacks[#callbacks + 1] = fn
            return { Disconnect = function() for i, cb in ipairs(callbacks) do
                if cb == fn then callbacks[i] = nil end
            end end }
        end,
        Fire = function(_, ...) for _, cb in ipairs(callbacks) do cb(...) end end,
    }
end

describe("持有操作的服务端分发", function()
    local ctx

    -- 与旧 LuaUnit 的每例 set_up/tear_down 同级成对：分发夹具逐例建立、逐例清理。
    before_each(function()
        ctx = { events = {}, eaten = {} }
        ctx.debug = GameCfg.Debug
        GameCfg.Debug = { Enabled = false }
        ctx.remote = { check_recd = function() return false end, get_re = function(_, name)
            if not ctx.events[name] then
                ctx.events[name] = {
                    OnServerEvent = signal(),
                    FireClient = function(_, player, payload) player.last_result = payload end,
                }
            end
            return ctx.events[name]
        end }
        Mgr.remote = ctx.remote
        ctx.player = { UserId = 34010, Character = { Name = 'Eggy' },
            CharacterAdded = signal(), CharacterRemoving = signal() }
        function ctx.player:SetAttribute() end
        Mgr.Vitals = { can_eat = function() return true end,
            eat = function(_, player, itemId)
                ctx.eaten[#ctx.eaten + 1] = { player = player, itemId = itemId }
            end }
        Mgr.Save = nil
        Mgr:on_player_added(ctx.player)
        ctx.data = Mgr:get_data_inst(ctx.player)
        local save_proxy = setmetatable({}, { __index = function(_, k) return Mgr.Save and Mgr.Save[k] end })
        ctx.tree = PlayerTree.spawn({ player = ctx.player, data = ctx.data, clock = SpokeClock.new(0),
            remote = ctx.remote, save = save_proxy, vitals = Mgr.Vitals })
        ctx.remote:get_re('ItemBarAction').OnServerEvent:Connect(function(p, payload)
            if p == ctx.player then
                ctx.tree:apply_save_snapshot(ctx.data)
                ctx.tree:dispatch_action('item_bar', payload)
            end
        end)
    end)

    after_each(function()
        Mgr.Save = nil
        if ctx.tree then ctx.tree:dispose() end
        if ctx.player then Mgr:on_player_removing(ctx.player) end
        Mgr.Vitals = nil
        Mgr.Save = nil
        Mgr.Loot = nil
        Mgr.remote = nil
        GameCfg.Debug = ctx.debug
    end)

    local function operate(payload)
        ctx.events.ItemBarAction.OnServerEvent:Fire(ctx.player, payload)
        return ctx.player.last_result
    end

    -- 攻击占位：首次切武器手持，再次明确未接战斗系统（#128），不结算伤害。
    it("test_attack_hold_first_combat_pending_second", function()
        assert.is_true(ctx.data:grant_weapon('item134', 1))
        local first = operate({ action = 'Operate', op = 'attack', weapon = 'item134' })
        assert.same({ ok = true, op = 'attack', held = true }, first)
        assert.same({ kind = 'weapon', id = 'item134', slot = nil }, ctx.data:get_item_bar_snapshot().held)
        local second = operate({ action = 'Operate', op = 'attack', weapon = 'item134' })
        assert.same({ ok = false, op = 'attack', reason = 'combat-pending' }, second)
        assert.same(1, ctx.data:weapon_count('item134'))
    end)

    -- 丢弃未接 PrepareDrop/CommitDrop：服务端拒绝、不扣物、回明确错误。
    it("test_discard_rejected_without_ground_item_api", function()
        assert.is_true(ctx.data:add_item('carp', 1.37))
        operate({ action = 'Operate', op = 'discard', slot = 1 })
        local result = operate({ action = 'Operate', op = 'discard', slot = 1 })
        assert.same({ ok = false, op = 'discard', reason = 'drop-unavailable' }, result)
        local snapshot = ctx.data:get_item_bar_snapshot()
        assert.same('carp', snapshot.slots[1].itemId)
        assert.same(1, snapshot.slots[1].count)
    end)

    it("test_discard_uses_ground_item_api_when_available", function()
        assert.is_true(ctx.data:add_item('bass', 1.99))
        operate({ action = 'Operate', op = 'discard', slot = 1 })
        local dropped = operate({ action = 'Operate', op = 'discard', slot = 1 })
        assert.same({ ok = false, op = 'discard', reason = 'drop-unavailable' }, dropped)
        assert.same('bass', ctx.data:get_item_bar_snapshot().slots[1].itemId)
    end)

    -- 双向拖拽动作：MoveSlot 经 ItemBarAction 通道，换格/越界/非法容器都服务端复验。
    it("test_move_slot_action_dispatches_with_server_validation", function()
        for _ = 1, 6 do assert.is_true(ctx.data:add_item('carp', 1.37)) end
        assert.is_true(ctx.data:grant_item('duck', 1))
        local snapshot = ctx.data:get_item_bar_snapshot()
        assert.same('duck', snapshot.backpack[5].itemId)
        ctx.events.ItemBarAction.OnServerEvent:Fire(ctx.player,
            { action = 'MoveSlot', from = 'backpack', index = 5, target = 'itemBar', slot = 1 })
        snapshot = ctx.data:get_item_bar_snapshot()
        assert.same('duck', snapshot.slots[1].itemId)
        -- 非法容器名：拒绝且无副作用
        local before = ctx.data:get_item_bar_snapshot()
        ctx.events.ItemBarAction.OnServerEvent:Fire(ctx.player,
            { action = 'MoveSlot', from = 'bogus', index = 1, target = 'itemBar', slot = 2 })
        assert.same(before, ctx.data:get_item_bar_snapshot())
        -- 越界槽位：拒绝且无副作用
        ctx.events.ItemBarAction.OnServerEvent:Fire(ctx.player,
            { action = 'MoveSlot', from = 'itemBar', index = 1, target = 'backpack', slot = 99 })
        assert.same(before, ctx.data:get_item_bar_snapshot())
    end)

    -- 首次切手持不消费，再次经 Vitals 吃掉（直改 vs 持久草稿）
    it("test_operate_eat_first_hold_then_eat", function()
        local entries = {
            { name = 'direct', persistent = false },
            { name = 'persistent', persistent = true },
        }
        for _, entry in ipairs(entries) do
            local resolvedKinds = {}
            if entry.persistent then
                Mgr.Save = {
                    resolve_request = function(_, player, data, kind, requestId)
                        resolvedKinds[#resolvedKinds + 1] = kind
                        return { id = '34010:' .. tostring(#resolvedKinds), sequence = #resolvedKinds,
                            kind = kind, request_key = 'k' .. tostring(#resolvedKinds) }, 'new'
                    end,
                    execute = function(_, player, data, operation, transform, done)
                        local result, reason = transform(data)
                        if result == nil then done(false, reason) return false end
                        done(true, result)
                        return true
                    end,
                }
            end
            local eatenBefore = #ctx.eaten
            assert.is_true(ctx.data:add_item('carp', 1.37))
            local first = operate({ action = 'Operate', op = 'eat', slot = 1, seq = 1 })
            if entry.persistent then assert.same({ 'operate:eat' }, resolvedKinds) end
            assert.same({ ok = true, op = 'eat', held = true }, first)
            assert.same(eatenBefore, #ctx.eaten)
            assert.same({ kind = 'slot', id = 'carp', slot = 1 }, ctx.data:get_item_bar_snapshot().held)
            local second = operate({ action = 'Operate', op = 'eat', slot = 1, seq = 2 })
            assert.same({ ok = true, op = 'eat', held = false, itemId = 'carp' }, second)
            assert.same(eatenBefore + 1, #ctx.eaten)
            assert.same('carp', ctx.eaten[#ctx.eaten].itemId)
            assert.is_nil(ctx.data:get_item_bar_snapshot().held.kind)
            assert.is_nil(ctx.data:get_item_bar_snapshot().slots[1])
            -- 吃完再点：格已空，明确拒绝
            local third = operate({ action = 'Operate', op = 'eat', slot = 1, seq = 3 })
            assert.same({ ok = false, reason = 'empty' }, third)
            assert.same(eatenBefore + 1, #ctx.eaten)
            Mgr.Save = nil
        end
    end)

    -- 同 seq 重放只回原结果，不重复扣食
    it("test_operate_persistent_replay_returns_recorded_result", function()
        local recorded = {}
        Mgr.Save = {
            resolve_request = function(_, player, data, kind, requestId)
                if recorded[requestId] then return recorded[requestId], 'replay' end
                local operation = { id = '34010:' .. tostring(requestId), sequence = requestId,
                    kind = kind, request_key = 'k' .. tostring(requestId) }
                recorded[requestId] = operation
                return operation, 'new'
            end,
            execute = function(_, player, data, operation, transform, done)
                for _, rec in pairs(recorded) do
                    if rec == operation and rec.result then
                        done(true, rec.result)
                        return true
                    end
                end
                local result, reason = transform(data)
                if result == nil then done(false, reason) return false end
                operation.result = result
                done(true, result)
                return true
            end,
        }
        assert.is_true(ctx.data:add_item('carp', 1.37))
        operate({ action = 'Operate', op = 'eat', slot = 1, seq = 1 })
        assert.is_true(operate({ action = 'Operate', op = 'eat', slot = 1, seq = 2 }).ok)
        assert.same(1, #ctx.eaten)
        -- 同 seq 重放：原结果回包，不再吃
        local replayed = operate({ action = 'Operate', op = 'eat', slot = 1, seq = 2 })
        assert.same({ ok = true, op = 'eat', held = false, itemId = 'carp' }, replayed)
        assert.same(1, #ctx.eaten)
        Mgr.Save = nil
    end)

    -- 药水按 PotionLimits 累计，超限拒绝且不扣格
    it("test_operate_potion_counts_and_caps", function()
        assert.is_true(ctx.data:add_item('item167', 1.5))
        local first = operate({ action = 'Operate', op = 'eat', slot = 1 })
        assert.same({ ok = true, op = 'eat', held = true }, first)
        local second = operate({ action = 'Operate', op = 'eat', slot = 1 })
        assert.same({ ok = true, op = 'eat', held = false, itemId = 'item167', action = 'potion' }, second)
        assert.same(1, ctx.data:potion_count('item167'))
        assert.is_nil(ctx.data:get_item_bar_snapshot().slots[1])
        -- 到上限后拒绝且不扣格（再造一格药水）
        assert.is_true(ctx.data:add_item('item167', 1.5))
        ctx.data.extra.growth.potions.item167 = GameCfg.Items.PotionLimits.item167
        operate({ action = 'Operate', op = 'eat', slot = 1 })
        local capped = operate({ action = 'Operate', op = 'eat', slot = 1 })
        assert.same({ ok = false, op = 'eat', reason = 'potion-capped' }, capped)
        assert.same('item167', ctx.data:get_item_bar_snapshot().slots[1].itemId)
        assert.same(GameCfg.Items.PotionLimits.item167, ctx.data:potion_count('item167'))
    end)

    -- 选中即手持：先 SelectSlot 再 Operate 一步使用
    it("test_operate_eat_succeeds_after_selecting_slot_first", function()
        local entries = {
            { name = 'direct', persistent = false },
            { name = 'persistent', persistent = true },
        }
        for _, entry in ipairs(entries) do
            if entry.persistent then
                local seq = 0
                Mgr.Save = {
                    resolve_request = function(_, _, _, kind)
                        seq = seq + 1
                        return { id = '34010:' .. tostring(seq), sequence = seq, kind = kind, request_key = 'sel' .. tostring(seq) }, 'new'
                    end,
                    execute = function(_, _, data, _, transform, done)
                        local result, reason = transform(data)
                        if result == nil then done(false, reason) return false end
                        done(true, result)
                        return true
                    end,
                }
            end
            local eaten_before = #ctx.eaten
            assert.is_true(ctx.data:add_item('carp', 1.2))
            ctx.events.ItemBarAction.OnServerEvent:Fire(ctx.player, { action = 'SelectSlot', value = 1 })
            assert.same(1, ctx.data:get_item_bar_snapshot().selectedSlot)
            assert.same({ kind = 'slot', id = 'carp', slot = 1 }, ctx.data:get_item_bar_snapshot().held)

            local eaten = operate({ action = 'Operate', op = 'eat', slot = 1 })
            assert.same({ ok = true, op = 'eat', held = false, itemId = 'carp' }, eaten)
            assert.same(eaten_before + 1, #ctx.eaten)
            assert.same('carp', ctx.eaten[#ctx.eaten].itemId)
            local after = ctx.data:get_item_bar_snapshot()
            assert.is_nil(after.slots[1])
            assert.is_nil(after.selectedSlot)
            assert.is_nil(after.held.kind)
            Mgr.Save = nil
        end

        -- 药水经同样「选中即手持 → 一步使用」路径后，槽位、选中态与手持态应一并清干净
        assert.is_true(ctx.data:add_item('item167'))
        ctx.events.ItemBarAction.OnServerEvent:Fire(ctx.player, { action = 'SelectSlot', value = 1 })
        assert.same(1, ctx.data:get_item_bar_snapshot().selectedSlot)
        assert.same({ kind = 'slot', id = 'item167', slot = 1 }, ctx.data:get_item_bar_snapshot().held)
        assert.same({ ok = true, op = 'eat', held = false, itemId = 'item167', action = 'potion' },
            operate({ action = 'Operate', op = 'eat', slot = 1 }))
        local after_potion = ctx.data:get_item_bar_snapshot()
        assert.is_nil(after_potion.slots[1])
        assert.is_nil(after_potion.selectedSlot)
        assert.is_nil(after_potion.held.kind)
    end)

    -- 换一个槽目标是先切手持：旧手持取消，新槽手持，仍不消费。
    it("test_operate_switch_target_resets_hold", function()
        assert.is_true(ctx.data:add_item('carp', 1.37))
        assert.is_true(ctx.data:add_item('bass', 1.99))
        operate({ action = 'Operate', op = 'eat', slot = 1 })
        local switched = operate({ action = 'Operate', op = 'eat', slot = 2 })
        assert.same({ ok = true, op = 'eat', held = true }, switched)
        assert.same({ kind = 'slot', id = 'bass', slot = 2 }, ctx.data:get_item_bar_snapshot().held)
        assert.same(0, #ctx.eaten)
    end)
end)
