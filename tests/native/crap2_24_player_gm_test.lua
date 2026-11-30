-- 切片 24 行为测试：player_gm.lua 的 run_action / sync_target 拆出的 helper
-- （push_item_bar / action_value / should_sync / log_action / reply_damage / reply_reason / action_reply）。
-- 走业务入口 Mgr:handle，只断言回包与推送：物品栏直推优先于玩家树、外来树/已销毁树/无接口树都不写、
-- 攻击类回包带伤害、拒绝回包带原因。
local GameCfg = require('common.game_cfg')
local PlayerGM = require('server.gameplay.player_gm')

local function withHarness(player_data, body)
    local replies = {}
    local saved = {
        REUtil = _G.REUtil, player_data = PlayerGM.player_data, Save = PlayerGM.Save,
        enabled = GameCfg.Debug.Enabled,
    }
    _G.REUtil = {
        get_re = function(_, _)
            return {
                FireClient = function(_, player, payload)
                    replies[#replies + 1] = { player = player, payload = payload }
                end,
            }
        end,
    }
    GameCfg.Debug.Enabled = true
    PlayerGM.player_data = player_data
    PlayerGM.Save = nil
    local ok, err = xpcall(body, debug.traceback, replies)
    _G.REUtil = saved.REUtil
    PlayerGM.player_data, PlayerGM.Save = saved.player_data, saved.Save
    GameCfg.Debug.Enabled = saved.enabled
    assert.is_true(ok, tostring(err))
    return replies
end

local function mountTree(player, tree)
    local scope = { on_cleanup = function() end }
    PlayerGM.mount(scope, tree, { player = player })
    return scope
end

describe('TestCrap224PlayerGM', function()
    it('test_send_item_bar_host_bypasses_tree', function()
        -- push_item_bar 的直推分支：宿主有 send_item_bar 时不再碰玩家树
        local target = { UserId = 91001, Parent = true }
        local pushed, bars = {}, {}
        local tree = {
            player = target,
            is_disposed = function() return false end,
            sync_from_data = function(_, opts) pushed[#pushed + 1] = opts return true end,
        }
        local data = { AddCoin = function(_, amount) return amount == 7 end }
        withHarness({
            get_data_inst = function() return data end,
            send_item_bar = function(_, who, force) bars[#bars + 1] = { who = who, force = force } end,
        }, function()
            mountTree(target, tree)
            assert.is_true(PlayerGM:handle(target, { action = 'Coin', amount = 7 }))
            assert.are.equal(1, #bars, '宿主直推必须被调用')
            assert.same(target, bars[1].who)
            assert.is_true(bars[1].force, '直推同样强制下发')
            assert.are.equal(0, #pushed, '直推之后不得再写球员树')
        end)
    end)

    it('test_foreign_and_disposed_tree_never_written', function()
        -- sync_target 的树校验：外来树（player 不符）、已销毁树、没有 sync_from_data 的树都不写
        local target = { UserId = 91002, Parent = true }
        local pushed = {}
        local data = { AddCoin = function(_, amount) return amount == 7 end }
        withHarness({ get_data_inst = function() return data end }, function()
            local tree = { player = { UserId = 91002 }, sync_from_data = function() pushed[#pushed + 1] = 1 return true end }
            mountTree(target, tree)
            assert.is_true(PlayerGM:handle(target, { action = 'Coin', amount = 7 }))
            assert.are.equal(0, #pushed, 'player 不符的树不得写')

            tree.player = target
            tree.is_disposed = function() return true end
            assert.is_true(PlayerGM:handle(target, { action = 'Coin', amount = 7 }))
            assert.are.equal(0, #pushed, '已销毁的树不得写')

            tree.is_disposed = nil
            tree.sync_from_data = nil
            assert.is_true(PlayerGM:handle(target, { action = 'Coin', amount = 7 }))
            assert.are.equal(0, #pushed, '没有 sync_from_data 的树不得写')
        end)
    end)

    it('test_tree_receives_force_push', function()
        -- sync_target 的正常分支：登记过的活树收到 force_push 同步
        local target = { UserId = 91006, Parent = true }
        local pushed = {}
        local data = { AddCoin = function(_, amount) return amount == 7 end }
        withHarness({ get_data_inst = function() return data end }, function()
            local tree = {
                player = target,
                is_disposed = function() return false end,
                sync_from_data = function(_, patch, opts) pushed[#pushed + 1] = { patch = patch, opts = opts } return true end,
            }
            mountTree(target, tree)
            assert.is_true(PlayerGM:handle(target, { action = 'Coin', amount = 7 }))
            assert.are.equal(1, #pushed, '活树必须收到一次推送')
            assert.same(data, pushed[1].patch)
            assert.is_true(pushed[1].opts.force_push)
        end)
    end)

    it('test_add_attack_reply_carries_damage_and_skips_sync', function()
        -- reply_damage 的攻击分支 + should_sync 的排除：攻击加成只回伤害，不推树
        local target = { UserId = 91003, Parent = true }
        local pushed = {}
        local data = { AddCoin = function() return true end }
        withHarness({ get_data_inst = function() return data end }, function(replies)
            mountTree(target, { player = target, sync_from_data = function() pushed[#pushed + 1] = 1 return true end })
            assert.is_true(PlayerGM:handle(target, { action = 'AddAttack' }))
            assert.are.equal(0, #pushed, '攻击加成不推树')
            local reply = replies[#replies].payload
            assert.is_not.is_nil(reply.damage, '攻击类回包带伤害')
            assert.are.equal('number', type(reply.damage), '伤害是数值')
            assert.is_true(reply.damage >= 0)
            assert.is_nil(reply.reason, '成功不带原因')
        end)
    end)

    it('test_denied_action_replies_default_reason', function()
        -- reply_reason 的兜底：handler 没给原因时回默认文案
        local target = { UserId = 91004, Parent = true }
        withHarness({ get_data_inst = function() return {} end }, function(replies)
            assert.is_false(PlayerGM:handle(target, { action = 'Coin', amount = 0 }))
            assert.are.equal('请求未通过', replies[#replies].payload.reason)
            assert.is_false(replies[#replies].payload.ok)
        end)
    end)

    it('test_unknown_action_replies_invalid_request', function()
        -- run_action 的 data 为空分支：未知动作仍然回包并给出「请求或目标无效」
        local target = { UserId = 91005, Parent = true }
        withHarness({ get_data_inst = function() return nil end }, function(replies)
            assert.is_false(PlayerGM:handle(target, { action = 'Nope' }))
            assert.are.equal('Nope', replies[#replies].payload.action)
            assert.are.equal('请求或目标无效', replies[#replies].payload.reason)
        end)
    end)
end)
