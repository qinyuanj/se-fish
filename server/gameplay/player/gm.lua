local GameCfg = require('common.rules.game_cfg')
local GmFramework = require('common.rules.gm_framework')
local Protocol = require('common.rules.protocol')
local GmOps = require('server.gameplay.player.gm.ops')
local RemoteSend = require('server.host.remote_send')
local SignalRouter = require('server.host.world_signal_router')

local Mgr = { attack_bonuses = {} }
local active_trees = {}
local custom_actions = {}
local isValidPlayer = SignalRouter.is_valid_player

-- 物品栏直推：宿主提供 send_item_bar 时优先走它，不再碰玩家树。
local function push_item_bar(player_data, target)
    if not player_data then return false end
    if type(player_data.send_item_bar) ~= 'function' then return false end
    player_data:send_item_bar(target, true)
    return true
end

local function sync_target(self, target, data)
    local tree = isValidPlayer(target) and active_trees[target.UserId] or nil
    if type(tree) == 'table' and tree.player == target
        and not (type(tree.is_disposed) == 'function' and tree:is_disposed())
        and type(tree.apply_save_snapshot) == 'function' then
        return tree:apply_save_snapshot(data, { force_push = true })
    end
    return push_item_bar(self.player_data, target)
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

function Mgr:set_attack(data, payload, target)
    return GmOps.set_attack(self, BaseAttack, data, payload, target)
end

function Mgr:on_player_removing(player)
    if not isValidPlayer(player) then return end
    self.attack_bonuses[player.UserId] = nil
end

local MaxItemCount = GmFramework.MAX_ITEM_COUNT or 99

local function isInt(n)
    return type(n) == 'number' and n == math.floor(n)
end

function Mgr.reply(self, player, payload)
    RemoteSend.fire_client(self and self.remote, Protocol.S2C.GMResult, player, payload, 'PlayerGM.reply')
end

function Mgr.resolve_target(self, player, target)
    if target == nil then return player end
    if not isInt(target) then return nil end
    local players = self and self.players_service
    if not players then return nil end
    local list
    if type(players) == 'function' then
        list = players()
    elseif type(players.GetPlayers) == 'function' then
        list = players:GetPlayers()
    end
    if type(list) ~= 'table' then return nil end
    for _, other in ipairs(list) do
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

function Mgr:set_attr_lock(data, payload, target)
    return GmOps.set_attr_lock(self, active_trees, data, payload, target)
end

function Mgr:reset_attr_locks(data, payload, target)
    return GmOps.reset_attr_locks(self, active_trees, data, payload, target)
end

function Mgr:full_restore(data, payload, target)
    return GmOps.full_restore(self, active_trees, data, payload, target)
end

function Mgr:kill_self(data, payload, target)
    return GmOps.kill_self(self, active_trees, data, payload, target)
end

function Mgr:clear_inventory(data, payload, target)
    return GmOps.clear_inventory(self, active_trees, data, payload, target)
end

function Mgr:apply_save_preset(data, payload, target)
    return GmOps.apply_save_preset(self, active_trees, data, payload, target, sync_target)
end

function Mgr:reset_save(data, payload, target)
    local ok, reason = data:reset_to_initial(true)
    if not ok then return false, reason end
    sync_target(self, target, data)
    GmOps.full_restore(self, active_trees, data, payload, target)
    return true
end

function Mgr:wipe_save(data, payload, target)
    local ok, reason = data:reset_to_initial(true)
    if not ok then return false, reason end
    return GmOps.reset_runtime_for_wipe(self, active_trees, data, payload, target, sync_target)
end

function Mgr.get_attack(_self)
    return true
end

--- 允许外部模块向 GM 框架注册自定义动作，同步登记到 GmFramework 命令表。
---@param action string
---@param handler fun(mgr: table, data: any, payload: table, target: any, tree: table|nil): boolean, string|nil
---@param meta? { domain?: string, label?: string, sync?: boolean }
---@return boolean ok, string|nil reason
function Mgr.register_action(action, handler, meta)
    if type(action) ~= 'string' or action == '' or type(handler) ~= 'function' then
        return false, '自定义 GM 动作参数无效'
    end
    meta = type(meta) == 'table' and meta or {}
    local ok, reason = GmFramework.register_command({
        action = action,
        domain = meta.domain,
        label = meta.label,
    })
    if not ok then return false, reason end
    custom_actions[action] = { handler = handler, sync = meta.sync == true }
    return true, nil
end

local Actions = {
    Coin = 'coin',
    Item = 'item',
    SetHealth = 'set_health',
    SetHunger = 'set_hunger',
    NextFish = 'next_fish',
    AddAttack = 'add_attack',
    SetAttack = 'set_attack',
    GetAttack = 'get_attack',
    SetAttrLock = 'set_attr_lock',
    ResetAttrLocks = 'reset_attr_locks',
    FullRestore = 'full_restore',
    KillSelf = 'kill_self',
    ClearInventory = 'clear_inventory',
    ApplySavePreset = 'apply_save_preset',
    ResetSave = 'reset_save',
    WipeSave = 'wipe_save',
    ApplyState = 'ApplyState',
    SaveState = 'SaveState',
    ReadState = 'ReadState',
    SelectSaveSlot = 'SelectSaveSlot',
    SetAutosavePaused = 'SetAutosavePaused',
}

-- 存档类动作：只有这些走 Save 接口，其余走 Mgr 上的发放 handler；GetState 仅作协议分支返回快照。
local SaveActions = {
    ApplyState = true,
    SaveState = true,
    ReadState = true,
    SelectSaveSlot = true,
    ResetSave = true,
    WipeSave = true,
    SetAutosavePaused = true,
}

-- 调试开关关闭时直接拒绝；返回 true 表示已回包，调用方回 false。
local function reject_disabled(self, player, payload)
    if GameCfg.Debug and GameCfg.Debug.Enabled then return false end
    print('[PlayerGM] 调试开关关闭，拒绝', player and player.UserId)
    self:reply(player, {
        ok = false,
        action = type(payload) == 'table' and payload.action or nil,
        reason = '调试开关已关闭',
    })
    return true
end

local function safe_snapshot(data)
    if type(data) == 'table' and type(data.get_item_bar_snapshot) == 'function' then
        return data:get_item_bar_snapshot()
    end
    return nil
end

-- 存档类动作的公共回包：Apply/Read/Reset 先同步树与生命状态，再回状态、物品栏快照与 GM 元数据。
local function finish_save_action(self, player, payload, target, data, method, ok, reason)
    if ok and (method == 'ApplyState' or method == 'ReadState' or method == 'ResetSave' or method == 'WipeSave') then
        if method == 'WipeSave' then
            GmOps.reset_runtime_for_wipe(self, active_trees, data, payload, target, sync_target)
        else
            sync_target(self, target, data)
            if method == 'ResetSave' then
                GmOps.full_restore(self, active_trees, data, payload, target)
            end
        end
    end
    local reply_payload = {
        ok = ok,
        action = payload.action,
        target = target.UserId,
        reason = reason,
        status = self.Save:status(target.UserId),
        snapshot = safe_snapshot(data),
    }
    GmOps.attach_meta(self, active_trees, target, reply_payload)
    self:reply(player, reply_payload)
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
    if method == 'ResetSave' then
        local ok, reason = self.Save:reset_state(target.UserId, data, payload.persist == true, finish)
        if not ok then finish(false, reason) end
        return ok
    end
    if method == 'WipeSave' then
        local ok, reason = self.Save:wipe_and_restart(target.UserId, data, finish)
        if not ok then finish(false, reason) end
        return ok
    end
    if method == 'SetAutosavePaused' then
        local ok, reason = self.Save:set_autosave_paused(target.UserId, payload.paused)
        finish(ok, reason)
        return ok
    end
    local ok, reason = self.Save:select_next_slot(target.UserId, payload.slot, finish)
    if not ok then finish(false, reason) end
    return ok
end

-- 日志里的业务值：按发放动作取第一个有意义的字段。
local function action_value(payload)
    return payload.amount or payload.itemId or payload.value or payload.key
        or payload.presetId or payload.preset or payload.scope or payload.mode
        or payload.scene or payload.fishId
end

local NO_SYNC_METHODS = {
    next_fish = true,
    add_attack = true,
    set_attack = true,
    get_attack = true,
    set_attr_lock = true,
    reset_attr_locks = true,
    full_restore = true,
    kill_self = true,
    apply_save_preset = true,
    reset_save = true,
    wipe_save = true,
}

-- 只有改玩家数据且未内部同步的动作才需要把数据推回玩家树。
local function should_sync(method)
    return not NO_SYNC_METHODS[method]
end

-- 发放日志：结果、玩家、目标与业务值。
local function log_action(player, payload, target, ok)
    print('[PlayerGM]', ok and '发放' or '拒绝', player and player.UserId, '->', target and target.UserId,
        tostring(payload.action), tostring(action_value(payload)), tostring(payload.count or ''))
end

local DAMAGE_METHODS = {
    add_attack = true,
    set_attack = true,
    get_attack = true,
    reset_attr_locks = true,
}

-- 攻击类动作的回包附带近战伤害数值，其余动作不带。
local function reply_damage(self, method, target, ok)
    if not ok or not DAMAGE_METHODS[method] then return nil end
    return self:get_melee_damage(target, BaseAttack)
end

-- 拒绝时回原因；成功不带 reason。
local function reply_reason(ok, reason)
    if ok then return nil end
    return reason or '请求未通过'
end

-- 发放回包：动作、目标、伤害、拒绝原因、可选存档态与公共元数据。
local function action_reply(self, payload, target, data, method, ok, reason)
    local out = {
        ok = ok,
        action = payload.action,
        target = target and target.UserId,
        damage = reply_damage(self, method, target, ok),
        reason = reply_reason(ok, reason),
    }
    if method == 'apply_save_preset' or method == 'clear_inventory' or method == 'reset_save' or method == 'wipe_save' then
        out.snapshot = safe_snapshot(data)
        if self.Save and target then out.status = self.Save:status(target.UserId) end
    end
    return GmOps.attach_meta(self, active_trees, target, out)
end

-- 发放类动作：调用对应 handler，按动作决定是否同步树，再回包与伤害数值。
local function run_action(self, player, payload, method, target, data)
    local ok, reason = false, '请求或目标无效'
    if data and method and type(self[method]) == 'function' then
        ok, reason = self[method](self, data, payload, target)
    end
    log_action(player, payload, target, ok)
    if ok and should_sync(method) then sync_target(self, target, data) end
    self:reply(player, action_reply(self, payload, target, data, method, ok, reason))
    return ok
end

local function run_custom_action(self, player, payload, custom, target, data)
    local ok, reason = false, '请求或目标无效'
    if data and target then
        local tree = GmOps.resolve_tree(self, active_trees, target)
        ok, reason = custom.handler(self, data, payload, target, tree)
    end
    log_action(player, payload, target, ok)
    if ok and custom.sync and data then sync_target(self, target, data) end
    self:reply(player, action_reply(self, payload, target, data, nil, ok, reason))
    return ok
end

function Mgr:handle(player, payload)
    if reject_disabled(self, player, payload) then return false end
    if type(payload) ~= 'table' then return false end
    local action = payload.action
    local custom = type(action) == 'string' and custom_actions[action] or nil
    if custom then
        local target = self:resolve_target(player, payload.target)
        local data = target and self.player_data and self.player_data:get_data_inst(target)
        return run_custom_action(self, player, payload, custom, target, data)
    end
    local is_get_state = action == 'GetState'
    local method = not is_get_state and Actions[action] or nil
    local target = (is_get_state or method) and self:resolve_target(player, payload.target)
    local data = target and self.player_data and self.player_data:get_data_inst(target)
    local saves = data ~= nil and self.Save ~= nil and (is_get_state or SaveActions[action] == true)
    if saves then return run_save_action(self, player, payload, target, data, action) end
    return run_action(self, player, payload, method, target, data)
end

function Mgr.configure(opts)
    Mgr.player_data = opts.player_data
    Mgr.Save = opts.save
    Mgr.cast = opts.cast
    Mgr.Vitals = opts.vitals
    Mgr.get_tree = opts.get_tree
    Mgr.remote = opts.remote
    Mgr.players_service = opts.players_service
end

function Mgr.mount(scope, player_tree, opts)
    local player = opts.player
    if opts.remote ~= nil then Mgr.remote = opts.remote end
    if opts.players_service ~= nil then Mgr.players_service = opts.players_service end
    local remote = opts.remote or Mgr.remote
    player_tree.gm = Mgr
    active_trees[player.UserId] = player_tree
    SignalRouter.bind_re(scope, Protocol.C2S.GMAction, {
        remote = remote,
        router = opts.router,
        player = player,
        cooldown = GameCfg.Items.ActionCooldownSec,
    }, function(actor, payload)
        Mgr:handle(actor, payload)
    end)
    scope:on_cleanup(function()
        Mgr:on_player_removing(player)
        if active_trees[player.UserId] == player_tree then active_trees[player.UserId] = nil end
        if player_tree.gm == Mgr then player_tree.gm = nil end
    end)
end

return Mgr
