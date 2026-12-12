local BodyRead = require('server.host.body_read')
local BodyScale = require('common.rules.body_scale')
local EngineRead = require('common.host.engine_read')
local GameCfg = require('common.rules.game_cfg')
local WorldQuery = require('server.host.world_query')

local LiftedPhase = {}
local LiftedBehavior = {}

function LiftedBehavior.request_lift(self, fish)
    local env = self.lifted_env
    local cfg = env.cfg
    local owner = fish.Owner
    if fish.State ~= self.State.await_lift or fish.LiftAttempts >= cfg().LiftAttempts then return false end
    -- 每次请求都推进确认窗：手里有鱼或角色未就绪时也不 disarm 重试，障碍消失后由同一窗口再试
    fish.lift_at = self:now()
    local controller = owner.Character and owner.Character.Controller
    if not controller or self.held[owner.UserId] then return false end
    fish.LiftAttempts = fish.LiftAttempts + 1
    -- SE 实测 Lift 的指定目标支持 WorldUnit；仍由原生 OnLiftedBegin 确认成功。
    local ok, err = WorldQuery.lift_unit(controller, fish.carrier.body)
    if not ok then print('[Fish] Lift 调用失败', owner.UserId, tostring(err)) end
    return ok
end

function LiftedBehavior.resolve_lifter(self, fish, liftunit)
    if liftunit == nil then return fish.lift_at and fish.Owner or nil end
    if fish.Owner.Character == liftunit then return fish.Owner end
    for _, player in ipairs(self:players()) do
        if player.Character == liftunit then return player end
    end
end

---回调是否仍属于这条鱼的等待抓举阶段
local function lift_pending(self, fish)
    return self.Fish[fish.Id] == fish and fish.State == self.State.await_lift
end

local function lift_tier_extra_y(fish)
    local species = fish and GameCfg.Fish and GameCfg.Fish[fish.fish_id] or nil
    local tier = species and species.Tier or nil
    if tier == 'boss' then return 0.65 end
    if tier == 'elite' then return 0.35 end
    return 0
end

local function compute_lift_offset(cfg_tbl, fish, scale_factor)
    local base = cfg_tbl.LiftSocketOffset or { x = 0, y = 1.9, z = 0 }
    local adjusted = { x = base.x or 0, y = (base.y or 1.9) + lift_tier_extra_y(fish), z = base.z or 0 }
    return BodyScale.scale_offset(adjusted, scale_factor)
end

---在当前抓举者身上建举鱼挂点；失败返回 nil 与错误
local function create_mount(self, fish, character, holder_tree)
    local cfg, create_unit = self.lifted_env.cfg, self.lifted_env.createUnit
    local scale_factor = BodyRead.read_memo_or_character(holder_tree and holder_tree.memos, character)
    local offset = compute_lift_offset(cfg(), fish, scale_factor)
    return create_unit(self, 'SkeletalSocketMount', {
        Name = 'FishMount_' .. tostring(fish.Id),
        Parent = character,
        SocketName = cfg().LiftSocket,
        SocketOffset = Vector3.New(offset.x, offset.y, offset.z),
    })
end

---挂点成功后落状态与持有关系，并通知客户端与 cast 状态机
local function attach_lifted(self, fish, holder, mount, holder_tree)
    fish.mount = mount
    fish.holder = holder
    self:set_state(fish, self.State.held)
    fish.holder_tree = holder_tree or (self.get_player_tree and self:get_player_tree(holder) or nil)
    if fish.holder_tree_state then fish.holder_tree_state:set(fish.holder_tree) end
    self.held[holder.UserId] = fish
    if fish.carrier and fish.carrier.body then
        EngineRead.write_field(fish.carrier.body, 'CanCollide', false, 'LiftedPhase.attach_lifted')
        EngineRead.write_field(fish.carrier.body, 'PhysicsActive', false, 'LiftedPhase.attach_lifted')
    end
    WorldQuery.set_unit_parent(fish.carrier.body, mount)
    print('[Fish] 举起', holder.UserId, fish.fish_id, fish.mult, 'fish=' .. tostring(fish.Id))
    if self.cast then self.cast:PushState(holder) end
    if fish.pending_drop then
        fish.pending_drop = nil
        self:release(fish, 'drop')
    end
end

function LiftedBehavior.on_lifted(self, fish, liftunit)
    if not lift_pending(self, fish) then return end
    local holder = self:resolve_lifter(fish, liftunit)
    local character = holder and holder.Character
    if not character or self.held[holder.UserId] then
        print('[Fish] 抓举回调找不到空手的抓举者', fish.Id)
        return
    end
    local holder_tree = self.get_player_tree and self:get_player_tree(holder) or nil
    local mount, err = create_mount(self, fish, character, holder_tree)
    if not mount then
        print('[Fish] 举鱼挂点创建失败', fish.Id, tostring(err))
        return
    end
    attach_lifted(self, fish, holder, mount, holder_tree)
end

local function find_await_lift_fish(self, player)
    if not player then return nil end
    ---@type table<string, any>?
    local candidate = nil
    for _, fish in pairs(self.Fish) do
        if fish.Owner == player and fish.State == self.State.await_lift then
            if not candidate or fish.Id < candidate.Id then
                candidate = fish
            end
        end
    end
    return candidate
end

function LiftedBehavior.get_held(self, player)
    return player and self.held[player.UserId] or nil
end

function LiftedBehavior.held_info(self, player)
    local fish = self:get_held(player) or find_await_lift_fish(self, player)
    return fish and { fishId = fish.fish_id, mult = fish.mult } or nil
end

function LiftedBehavior.can_cast(self, player)
    return self:get_held(player) == nil and find_await_lift_fish(self, player) == nil
end

function LiftedBehavior.drop(self, player)
    local fish = self:get_held(player)
    if fish ~= nil then
        return self:release(fish, 'drop')
    end
    local pending = find_await_lift_fish(self, player)
    if pending ~= nil then
        pending.pending_drop = true
        self:on_lifted(pending, player.Character)
        if pending.State == self.State.await_lift then
            pending.pending_drop = nil
            return self:release_await_lift(pending, 'drop')
        end
        return true
    end
    return false
end

function LiftedBehavior.stabilize(self, fish)
    local env = self.lifted_env
    local readPosition, cfg = env.readPosition, env.cfg
    local body = fish.carrier.body
    local anchor = fish.Anchor
    if not body or not anchor then return end
    local pos = readPosition(body)
    local tol = cfg().AwaitDriftTolerance
    if pos and math.abs(pos.x - anchor.x) <= tol and math.abs(pos.y - anchor.y) <= tol
        and math.abs(pos.z - anchor.z) <= tol then return end
    WorldQuery.set_position(body, anchor)
    local zero = Vector3.New(0, 0, 0)
    WorldQuery.set_velocity(body, zero, zero)
end

--- 把行为表挂到管理器上；方法名与签名沿用拆分前的 Mgr 方法，依赖从 mgr.lifted_env 读取。
function LiftedPhase.install(Mgr, context)
    for _, key in ipairs({ 'readPosition', 'cfg', 'createUnit' }) do
        assert(type(context[key]) == 'function', 'LiftedPhase.install: context.' .. key .. ' 必须是函数')
    end
    Mgr.lifted_env = context
    for name, method in pairs(LiftedBehavior) do
        Mgr[name] = method
    end
end

function LiftedPhase.update(host, fish, now)
    if fish.State ~= host.State.await_lift then return end
    host:stabilize(fish)
    local cfg = GameCfg.FishUnit
    if fish.await_lift_at and now - fish.await_lift_at >= cfg.AwaitLiftTimeoutSec then
        print('[Fish] 上岸抓举超时，鱼自行逃走', fish.Owner.UserId, 'fish=' .. tostring(fish.Id))
        host:release_await_lift(fish, 'timeout')
        return
    end
    if fish.lift_gave_up or not fish.lift_at or now - fish.lift_at < cfg.LiftConfirmSec then return end
    if not host:request_lift(fish) and fish.LiftAttempts >= cfg.LiftAttempts then
        fish.lift_gave_up = true
        -- 原生 Lift 对无碰撞资产的 AnimatedUnit 未回调 OnLiftedBegin 时，直接降级挂载到头顶骨骼挂点，避免苦等 10s 超时逃脱
        if fish.Owner and fish.Owner.Character and not host.held[fish.Owner.UserId] then
            host:on_lifted(fish, fish.Owner.Character)
        else
            print('[Fish] 抓举未确认，放弃重试', fish.Owner.UserId, 'fish=' .. tostring(fish.Id))
        end
    end
end

---抓举者丢失的原因：会话断开算离场，其余按失能
local function abort_reason(session)
    return session:now() == false and 'leave' or 'life'
end

---抓举者存活事实是否已丢失（角色存活或会话任一失效即丢失）
local function lifter_lost(es, alive, session)
    if not alive then return false end
    if not session then return false end
    return not (es:d(alive) and es:d(session))
end

---当前状态还接受抓举者存活通知
local function accepts_holder_alive(host, fish)
    return fish.State == host.State.held or fish.State == host.State.await_lift
end

---HolderAlive 效果体：抓举者丢失时按当前阶段释放
local function on_holder_alive(es, host, fish)
    local holder_tree = es:d(fish.holder_tree_state)
    fish.holder_tree = holder_tree
    if not holder_tree then return end
    if not accepts_holder_alive(host, fish) then return end
    local alive = holder_tree.memos and holder_tree.memos.is_alive
    local session = holder_tree.session_alive
    if not lifter_lost(es, alive, session) then return end
    local reason = abort_reason(session)
    if fish.State == host.State.held then
        host:release(fish, reason)
        return
    end
    host:release_await_lift(fish, reason)
end

---抓举者体型倍率变化时实时同步举鱼挂点偏移（不修改活鱼物理与碰撞尺寸）
local function on_holder_body_scale(es, host, fish)
    if fish.state_signal then es:d(fish.state_signal) end
    local holder_tree = es:d(fish.holder_tree_state)
    if not holder_tree or fish.State ~= host.State.held or not fish.mount then return end
    local sig = holder_tree.memos and holder_tree.memos.body_scale
    if not sig then return end
    local scale_factor = BodyScale.sanitize(es:d(sig))
    local cfg = host.lifted_env and host.lifted_env.cfg and host.lifted_env.cfg() or GameCfg.FishUnit
    local offset = compute_lift_offset(cfg, fish, scale_factor)
    EngineRead.write_field(fish.mount, 'SocketOffset', Vector3.New(offset.x, offset.y, offset.z), 'LiftedPhase.body_scale:' .. tostring(fish.Id))
end

---收尾：先销毁挂点再清字段（沿用拆分前的顺序）
local function destroy_mount(fish)
    local mount = fish.mount
    if mount then WorldQuery.destroy_unit(mount) end
    fish.mount = nil
end

function LiftedPhase.mount(host, fish, ps)
    ps:effect('HolderAlive', function(es) on_holder_alive(es, host, fish) end)
    ps:effect('HolderBodyScale', function(es) on_holder_body_scale(es, host, fish) end)
    ps:subscribe(host:frame_clock().on_frame, function(frame)
        local now = host:begin_phase_frame(fish, frame and frame.now)
        if now then LiftedPhase.update(host, fish, now) end
    end)
    ps:on_cleanup(function() destroy_mount(fish) end)
end

return LiftedPhase
