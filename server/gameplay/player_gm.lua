local GameCfg = require('common.game_cfg')
local SignalRouter = require('server.host.world_signal_router')

local Mgr = { attack_bonuses = {} }
local active_trees = {}
local isValidPlayer = SignalRouter.is_valid_player

-- 物品栏直推：宿主提供 send_item_bar 时优先走它，不再碰玩家树。
local function push_item_bar(player_data, target)
    if not player_data then return false end
    if type(player_data.send_item_bar) ~= 'function' then return false end
    player_data:send_item_bar(target, true)
    return true
end

local function sync_target(self, target, data)
    if push_item_bar(self.player_data, target) then return true end
    local tree = isValidPlayer(target) and active_trees[target.UserId] or nil
    if type(tree) ~= 'table' or tree.player ~= target then return false end
    if type(tree.is_disposed) == 'function' and tree:is_disposed() then return false end
    if type(tree.sync_from_data) == 'function' then
        return tree:sync_from_data(data, { force_push = true })
    end
    return false
end


local AttackStep = 25
local BaseAttack = 0.0
for _, entry in ipairs(GameCfg.Ability.InitialAbilities) do
    if entry.AnchorBehavior == 'melee_hit' then
        BaseAttack = entry.AnchorAttributes.ABILITY_ANOSTATE_BULLET_DAMAGE
        break
    end
end

function Mgr:get_melee_damage(player, base)
    return base + (player and self.attack_bonuses[player.UserId] or 0)
end

function Mgr:add_attack(_, _, target)
    local previous = self.attack_bonuses[target.UserId] or 0
    if previous > math.maxinteger - AttackStep - BaseAttack then return false, '伤害数值已达到可表示范围' end
    self.attack_bonuses[target.UserId] = previous + AttackStep
    return true
end

function Mgr:on_player_removing(player)
    if not isValidPlayer(player) then return end
    self.attack_bonuses[player.UserId] = nil
end

local MaxItemCount = 99

local function isInt(n)
    return type(n) == 'number' and n == math.floor(n)
end

local function players_service()
    local host = rawget(_G, 'game')
    return host and host:GetService('Players') or nil
end

function Mgr.reply(_self, player, payload)
    _G.REUtil:get_re('GMResult'):FireClient(player, payload)
end

function Mgr.resolve_target(_self, player, target)
    if target == nil then return player end
    if not isInt(target) then return nil end
    local players = players_service()
    if not players then return nil end
    for _, other in ipairs(players:GetPlayers()) do
        if other.UserId == target then return other end
    end
end

function Mgr.coin(_self, data, payload)
    local amount = payload.amount
    if not isInt(amount) or amount == 0 then return false end
    if amount > 0 then return data:add_coin(amount, nil, 'gm') end
    return data:spend_coin(-amount, nil, 'gm')
end

function Mgr.item(_self, data, payload)
    local count = payload.count
    if type(payload.itemId) ~= 'string' or not GameCfg.Items.Definitions[payload.itemId] then
        return false, '物品 ID 不在白名单中'
    end
    if not isInt(count) or count < 1 or count > MaxItemCount then
        return false, '数量须为 1—99 的整数'
    end
    local ok, reason = data:grant_item(payload.itemId, count)
    if not ok then return false, reason == 'full' and '空格不足，整批未发放' or '物品状态无效' end
    return true
end

function Mgr:set_health(_, payload, target)
    return self.Vitals ~= nil and self.Vitals:set_health(target, payload.value)
end

function Mgr:set_hunger(_, payload, target)
    return self.Vitals ~= nil and self.Vitals:set_hunger(target, payload.value)
end

function Mgr:next_fish(_, payload, target)
    local fishId = payload.fishId
    if type(fishId) ~= 'string' or not GameCfg.Fish[fishId] then
        return false, '鱼种 ID 不在白名单中'
    end
    if not self.cast then return false, '钓鱼管理器未就绪' end
    self.cast:set_next_fish(target, fishId)
    return true
end

local Actions = { Coin = 'coin', Item = 'item', SetHealth = 'set_health', SetHunger = 'set_hunger',
    NextFish = 'next_fish', AddAttack = 'add_attack', GetAttack = 'get_attack',
    ApplyState = 'ApplyState', SaveState = 'SaveState', ReadState = 'ReadState',
    SelectSaveSlot = 'SelectSaveSlot' }

function Mgr.get_attack(_self)
    return true
end

-- 存档类动作：只有这些走 Save 接口，其余走 Mgr 上的发放 handler；GetState 仅作协议分支返回快照。
local SaveActions = { ApplyState = true, SaveState = true, ReadState = true, SelectSaveSlot = true }

-- 调试开关关闭时直接拒绝；返回 true 表示已回包，调用方回 false。
local function reject_disabled(self, player, payload)
    if GameCfg.Debug and GameCfg.Debug.Enabled then return false end
    print('[PlayerGM] 调试开关关闭，拒绝', player and player.UserId)
    self:reply(player, { ok = false, action = type(payload) == 'table' and payload.action or nil,
        reason = '调试开关已关闭' })
    return true
end

-- 存档类动作的公共回包：Apply/Read 先同步树，再回状态与物品栏快照。
local function finish_save_action(self, player, payload, target, data, method, ok, reason)
    if ok and (method == 'ApplyState' or method == 'ReadState') then
        sync_target(self, target, data)
    end
    self:reply(player, { ok = ok, action = payload.action, target = target.UserId,
        reason = reason, status = self.Save:status(target.UserId),
        snapshot = data:get_item_bar_snapshot() })
end

-- 存档类动作分发：GetState 直接回包，其余调对应 Save 接口并由 finish 收尾。
local function run_save_action(self, player, payload, target, data, method)
    local function finish(ok, reason)
        finish_save_action(self, player, payload, target, data, method, ok, reason)
    end
    if payload.action == 'GetState' then finish(true) return true end
    if method == 'ApplyState' then
        return self.Save:apply_temporary(target.UserId, data, payload, finish)
    end
    if method == 'SaveState' then
        local ok, reason = self.Save:save_explicit(target.UserId, data, finish)
        if not ok then finish(false, reason) end
        return ok
    end
    if method == 'ReadState' then
        local ok, reason = self.Save:read_explicit(target.UserId, data, finish)
        if not ok then finish(false, reason) end
        return ok
    end
    local ok, reason = self.Save:select_next_slot(target.UserId, payload.slot, finish)
    if not ok then finish(false, reason) end
    return ok
end

-- 日志里的业务值：按发放动作取第一个有意义的字段。
local function action_value(payload)
    return payload.amount or payload.itemId or payload.value or payload.scene or payload.fishId
end

-- 只有改玩家数据的动作才需要把数据推回玩家树。
local function should_sync(method)
    return method ~= 'next_fish' and method ~= 'add_attack' and method ~= 'get_attack'
end

-- 发放日志：结果、玩家、目标与业务值。
local function log_action(player, payload, target, ok)
    print('[PlayerGM]', ok and '发放' or '拒绝', player and player.UserId, '->', target and target.UserId,
        tostring(payload.action), tostring(action_value(payload)), tostring(payload.count or ''))
end

-- 攻击类动作的回包附带近战伤害数值，其余动作不带。
local function reply_damage(self, method, target, ok)
    if not ok then return nil end
    if method ~= 'add_attack' and method ~= 'get_attack' then return nil end
    return self:get_melee_damage(target, BaseAttack)
end

-- 拒绝时回原因；成功不带 reason。
local function reply_reason(ok, reason)
    if ok then return nil end
    return reason or '请求未通过'
end

-- 发放回包：动作、目标、伤害与拒绝原因。
local function action_reply(self, payload, target, method, ok, reason)
    return { ok = ok, action = payload.action, target = target and target.UserId,
        damage = reply_damage(self, method, target, ok), reason = reply_reason(ok, reason) }
end

-- 发放类动作：调用对应 handler，按动作决定是否同步树，再回包与伤害数值。
local function run_action(self, player, payload, method, target, data)
    local ok, reason = false, '请求或目标无效'
    if data and method then ok, reason = self[method](self, data, payload, target) end
    log_action(player, payload, target, ok)
    if ok and should_sync(method) then sync_target(self, target, data) end
    self:reply(player, action_reply(self, payload, target, method, ok, reason))
    return ok
end

function Mgr:handle(player, payload)
    if reject_disabled(self, player, payload) then return false end
    if type(payload) ~= 'table' then return false end
    local is_get_state = payload.action == 'GetState'
    local method = not is_get_state and Actions[payload.action] or nil
    local target = (is_get_state or method) and self:resolve_target(player, payload.target)
    local data = target and self.player_data and self.player_data:get_data_inst(target)
    local saves = data ~= nil and self.Save ~= nil and (is_get_state or SaveActions[method] == true)
    if saves then return run_save_action(self, player, payload, target, data, method) end
    return run_action(self, player, payload, method, target, data)
end

function Mgr.configure(opts)
    Mgr.player_data, Mgr.Save, Mgr.cast, Mgr.Vitals = opts.player_data, opts.save, opts.cast, opts.vitals
end

function Mgr.mount(scope, player_tree, opts)
    local player = opts.player
    player_tree.gm = Mgr
    active_trees[player.UserId] = player_tree
    SignalRouter.bind_player(scope, _G.REUtil:get_re('GMAction').OnServerEvent, player, function(actor, payload)
        if _G.REUtil:check_recd(actor, 'GMAction', GameCfg.Items.ActionCooldownSec) then return end
        Mgr:handle(actor, payload)
    end)
    scope:on_cleanup(function()
        Mgr:on_player_removing(player)
        if active_trees[player.UserId] == player_tree then active_trees[player.UserId] = nil end
        if player_tree.gm == Mgr then player_tree.gm = nil end
    end)
end

return Mgr
