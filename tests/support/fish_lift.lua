-- 举鱼共享夹具：仅提供环境方法，不注册测试案例。
local M = {}
local State = require('common.packages.spoke.api').State

--- 建一个空世界壳；调用方随后 :set_up() 搭世界、:tear_down() 拆除
--- （与 blindbox_world / revive_world 同一构造/拆除入口名）。
function M.new()
    return setmetatable({}, { __index = M })
end

local function signal()
    local slots = {}
    return {
        Connect = function(_, fn)
            slots[#slots + 1] = fn
            return { Disconnect = function()
                for i, f in ipairs(slots) do if f == fn then table.remove(slots, i) break end end
            end }
        end,
        Fire = function(_, ...) for _, fn in ipairs(slots) do fn(...) end end,
        Count = function() return #slots end,
    }
end

local function vec(x, y, z)
    return setmetatable({ x = x, y = y, z = z }, { __add = function(a, b)
        return vec(a.x + b.x, a.y + b.y, a.z + b.z)
    end })
end

function M:set_up()
    local env = self
    self.saved = { game = rawget(_G, 'game'), Vector3 = rawget(_G, 'Vector3'),
        RaycastParams = rawget(_G, 'RaycastParams') }
    self.modules = {}
    for _, name in ipairs({ 'server.host.fish_carrier', 'server.gameplay.fish_tree' }) do
        self.modules[name] = package.loaded[name]
    end
    self.now = 0
    self.created = {}
    self.spawned = {}
    self.despawned = {}
    self.lifts = {}
    _G.Vector3 = { New = vec }
    self.world = {
        GetServerTime = function() return env.now end,
        CreateUnit = function(_, unitType, values)
            local unit = { UnitType = unitType, Destroyed = false }
            for k, v in pairs(values) do unit[k] = v end
            function unit:Destroy() self.Destroyed = true end
            env.created[#env.created + 1] = unit
            return unit
        end,
    }
    self.players = {}
    _G.game = { GetService = function(_, name)
        if name == 'World' then return env.world end
        if name == 'Players' then return { GetPlayers = function() return env.players end } end
    end }
    local nextUnit = 0
    local function body(position)
        nextUnit = nextUnit + 1
        local unit = { UnitId = nextUnit, Position = position, BodyType = 4, Parent = nil, Pairs = {},
            LinearVelocity = vec(0, 0, 0), AngularVelocity = vec(0, 0, 0), Destroyed = false,
            OnLiftedBegin = signal(), OnLiftedEnd = signal() }
        function unit:AddNoCollisionPairWithUnit(other) self.Pairs[other] = true end
        function unit:Destroy() self.Destroyed = true end
        return unit
    end
    local function make_receiver(index, position)
        local receiver = {
            UnitId = 'r' .. tostring(index),
            Position = position,
            Pairs = {},
            Controller = { LiftedEnabled = true },
        }
        function receiver:AddNoCollisionPairWithUnit(other) self.Pairs[other] = true end
        function receiver:SetPosition(pos) self.Position = pos end
        return receiver
    end
    package.loaded['server.host.fish_carrier'] = {
        spawn = function(_, opts)
            local carrier = { Opts = opts, body = body(opts.Position),
                receiver = make_receiver(#env.spawned + 1, opts.Position) }
            env.spawned[#env.spawned + 1] = carrier
            return carrier
        end,
        despawn = function(_, carrier) env.despawned[#env.despawned + 1] = carrier end,
        sync_position = function(_, carrier, targetPosition)
            local pos = targetPosition or (carrier.body and carrier.body.Position)
            if pos and carrier.receiver then
                local offset = carrier.receiver_offset or vec(0, 0, 0)
                carrier.receiver.Position = pos + offset
                carrier.last_position = { x = pos.x, y = pos.y, z = pos.z }
            end
        end,
        replace_body = function(_, carrier, position, overrides)
            if not carrier then return nil end
            local old_body = carrier.body
            local pos = position or (old_body and old_body.Position) or vec(0, 0, 0)
            if type(pos) == 'table' and getmetatable(pos) == nil then
                pos = vec(pos.x, pos.y, pos.z)
            end
            local new_body = body(pos)
            new_body.Parent = env.world
            new_body.BodyType = 2
            new_body.GravityEnabled = false
            new_body.PhysicsActive = true
            new_body.Liftable = false
            if old_body and old_body.Rotation ~= nil then
                new_body.Rotation = old_body.Rotation
            end
            if type(overrides) == 'table' then
                for k, v in pairs(overrides) do new_body[k] = v end
            end
            carrier.body = new_body
            if carrier.receiver then
                new_body:AddNoCollisionPairWithUnit(carrier.receiver)
            end
            if old_body and old_body.Destroy then
                old_body:Destroy()
            end
            carrier.last_position = { x = pos.x, y = pos.y, z = pos.z }
            return new_body
        end,
        sync_ai_position = function(_, carrier)
            if not carrier.ai_owns_movement then return true end
            local p, offset = carrier.receiver.Position, carrier.receiver_offset or vec(0, 0, 0)
            if not p or p.x ~= p.x or p.y ~= p.y or p.z ~= p.z then return false end
            carrier.body.Position = vec(p.x - offset.x, p.y - offset.y, p.z - offset.z)
            return true
        end,
    }
    package.loaded['server.gameplay.fish_tree'] = nil
    local Spoke = require('common.packages.spoke.api')
    local env = self
    self.mgr = assert(loadfile('server/gameplay/fish_tree.lua'))()
    self.mgr.clock = {
        now = function() return env.now end,
        on_frame = Spoke.Trigger.new('TestFishLiftFrame'),
    }
    self.holder_trees = {}
    self.mgr.get_player_tree = function(_, player)
        return player and self.holder_trees[player.UserId] or nil
    end
    local died = self.mgr.on_died
    self.mgr.on_died = function(host, player)
        local tree = player and self.holder_trees[player.UserId]
        if tree then tree.memos.is_alive:set(false) end
        return died(host, player)
    end
    local removing = self.mgr.on_player_removing
    self.mgr.on_player_removing = function(host, player)
        local tree = player and self.holder_trees[player.UserId]
        if tree then tree.session_alive:set(false) end
        return removing(host, player)
    end
    -- 目标裁决适配层由入口注入（生产见 server/main.lua）；夹具照生产接线补上，不走模块内 require。
    self.mgr.AiTarget = require('server.gameplay.fish_ai_target')
    self.pushed = {}
    self.mgr.cast = { PushState = function(_, player) env.pushed[#env.pushed + 1] = player end }
    self.mgr:start()
    self.player = self:new_player(7, vec(10, 2, -20))
    self.other = self:new_player(8, vec(30, 2, -20))
end

function M:new_player(id, position)
    local env = self
    local character
    character = { Position = position, Rotation = { GetForward = function() return vec(0, 0, 1) end },
        Controller = { Died = signal(), Lift = function()
            env.lifts[#env.lifts + 1] = character
        end } }
    local player = { UserId = id, Character = character, CharacterAdded = signal(), CharacterRemoving = signal() }
    local tree = { session_alive = State.new('Fixture.session_alive', true) }
    tree.memos = { is_alive = State.new('Fixture.is_alive', true) }
    self.holder_trees[id] = tree
    character.Controller.Died:Connect(function() tree.memos.is_alive:set(false) end)
    self.players[#self.players + 1] = player
    self.mgr:on_player_added(player)
    return player
end

function M:tear_down()
    if not self.saved then return end
    -- 即使 set_up 只走到一半也恢复已保存的进程状态；Stop 失败最后传播。
    local ok, err = pcall(function() if self.mgr then self.mgr:stop() end end)
    if self.modules then
        for _, name in ipairs({ 'server.host.fish_carrier', 'server.gameplay.fish_tree' }) do
            package.loaded[name] = self.modules[name]
        end
    end
    _G.game = self.saved.game
    _G.Vector3 = self.saved.Vector3
    _G.RaycastParams = self.saved.RaycastParams
    self.saved = nil
    if not ok then error(err, 0) end
end

function M:land(player, fishId, mult)
    local c = player.Character.Position
    return self.mgr:spawn_landed(player, { fishId = fishId or 'bass', mult = mult or 1.37 }, vec(c.x, c.y, c.z + 2))
end

function M:mounts()
    local list = {}
    for _, unit in ipairs(self.created) do
        if unit.UnitType == 'SkeletalSocketMount' then list[#list + 1] = unit end
    end
    return list
end

return M
