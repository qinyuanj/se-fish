local AiAPI = require('server.packages.official_ai_feature.api')

---@class FishAiHost
---@field ai_api table
---@field AbilityAPI any
---@field FishUnit any
local Mgr = { ai_api = AiAPI }

local function leaf(fish)
    if not fish.ai_leaf then fish.ai_leaf = {} end
    return fish.ai_leaf
end

-- 接收单位偏移的某一轴：载体没有偏移或该轴缺省时按 0 处理。
local function offset_component(offset, key)
    if not offset then return 0 end
    return offset[key] or 0
end

function Mgr:custom(fish)
    local state = leaf(fish)
    local carrier = fish.carrier
    if state.Mode or not state.initialized then
        local ok, err = pcall(function()
            self.ai_api.Funcs.StopAI(carrier.receiver)
            self.ai_api.Funcs.StopMove(carrier.receiver, 0)
            local p, offset = carrier.body.Position, carrier.receiver_offset
            carrier.receiver.Position = Vector3.New(p.x + offset_component(offset, 'x'),
                p.y + offset_component(offset, 'y'), p.z + offset_component(offset, 'z'))
        end)
        state.Mode, state.Target, state.Direction = nil, nil, nil
        carrier.ai_owns_movement = false
        if not ok then
            state.initialized = false
            print('[FishAi] operation=Custom', 'fish=' .. tostring(fish.Id), tostring(err))
            return false
        end
        state.initialized = true
    end
    carrier.ai_owns_movement = false
    return true
end

function Mgr:pause(fish, paused)
    local state = leaf(fish)
    if paused then
        self:custom(fish)
        local record = fish.ability_record
        if record and record.ready and not state.paused then
            local api = self.AbilityAPI or require('server.packages.ability_system.api')
            local ok, err = pcall(api.StopAbility, record.receiver, record.entry.Index)
            if not ok then print('[FishAi] operation=PauseAbility', 'fish=' .. tostring(fish.Id), tostring(err)) end
        end
    end
    state.paused = paused == true
end

-- 追鱼时的水平距离；不是 chase 或拿不到位置时返回 nil。
local function horizontal_distance(mode, target, unit)
    if mode ~= 'chase' or not target or not target.Position or not unit.Position then return nil end
    local dx, dz = target.Position.x - unit.Position.x, target.Position.z - unit.Position.z
    return math.sqrt(dx * dx + dz * dz)
end

-- 同一条指令是否已经在执行：模式、目标、朝向、速度、距离、范围全一致。
local function same_command(state, carrier, mode, target, direction, speed, distance, range)
    if not carrier.ai_owns_movement then return false end
    local same = state.Mode == mode and state.Target == target and state.Direction == direction
    return same and state.Speed == speed and state.Distance == distance and state.Range == range
end

-- 正在追、已贴进射程又被拉开时才算「需要重发」。
local function needs_resume(mode, state, distance, current_distance)
    return mode == 'chase' and state.last_distance ~= nil and distance ~= nil
        and state.last_distance <= distance and current_distance ~= nil and current_distance > distance
end

-- 重设站位并下发 AI 指令；引擎调用一律 pcall 包住，返回 ok, err。
local function apply_command(self, carrier, unit, mode, target, direction, speed, distance, range)
    return pcall(function() -- 失败由外层 Mgr:command 打日志并回退 custom
        local p, offset = carrier.body.Position, carrier.receiver_offset
        unit.Position = Vector3.New(p.x + offset_component(offset, 'x'),
            p.y + offset_component(offset, 'y'), p.z + offset_component(offset, 'z'))
        unit.Controller.WalkSpeed = speed
        self.ai_api.Funcs.StartAI(unit)
        self.ai_api.Funcs.StopMove(unit, 0)
        if mode == 'direction' then
            self.ai_api.Funcs.MoveDirection(unit, direction, 0, 0)
        else
            self.ai_api.Funcs.ChaseTarget(unit, target, range or 0, distance or 0.1, 0, nil, 0, 1)
        end
    end)
end

-- 取载体上的 AI 接收单位；缺载体、缺接收单位或接收单位没有 Controller 时返回 nil。
local function command_unit(carrier)
    local unit = carrier and carrier.receiver
    if not unit or not unit.Controller then return nil end
    return unit
end

-- 上一条指令能否原样复用：完全一致且不需要按新距离重发。
local function can_reuse_command(state, carrier, mode, target, direction, speed, distance, range, current_distance)
    if not same_command(state, carrier, mode, target, direction, speed, distance, range) then return false end
    return not needs_resume(mode, state, distance, current_distance)
end

function Mgr:command(fish, mode, target, direction, speed, distance, range)
    local state = leaf(fish)
    if self.Stopped or state.paused then return false end
    local carrier = fish.carrier
    local unit = command_unit(carrier)
    if not unit then
        print('[FishAi] operation=Command', 'fish=' .. tostring(fish.Id), 'missing-controller')
        return false
    end
    local current_distance = horizontal_distance(mode, target, unit)
    if can_reuse_command(state, carrier, mode, target, direction, speed, distance, range, current_distance) then
        state.last_distance = current_distance
        return true
    end
    if not self:custom(fish) then return false end
    local ok, err = apply_command(self, carrier, unit, mode, target, direction, speed, distance, range)
    if not ok then
        print('[FishAi] operation=Command', 'fish=' .. tostring(fish.Id), mode, tostring(err))
        state.Mode = nil
        self:custom(fish)
        return false
    end
    state.Mode, state.Target, state.Direction, state.Speed = mode, target, direction, speed
    state.Distance, state.Range = distance, range
    state.last_distance = current_distance
    carrier.ai_owns_movement = true
    return true
end

function Mgr:move_direction(fish, direction, speed)
    return self:command(fish, 'direction', nil, direction, speed)
end

function Mgr:chase(fish, target, speed, distance, range)
    return self:command(fish, 'chase', target, nil, speed, distance, range)
end

function Mgr.attach(_self, fish)
    local carrier = fish and fish.carrier
    if not carrier or not carrier.receiver or not carrier.receiver.Controller then
        print('[FishAi] operation=Attach', 'fish=' .. tostring(fish and fish.Id), 'missing-receiver')
        return false
    end
    leaf(fish).attached = true
    return true
end

function Mgr:remove(fish)
    if not fish then return true end
    local ok = self:custom(fish)
    fish.ai_leaf = nil
    if fish.carrier then fish.carrier.ai_owns_movement = false end
    return ok
end

function Mgr:can_cast(fish)
    if self.Stopped then return false end
    local state = fish and fish.ai_leaf
    return not (state and state.paused)
end

function Mgr:start()
    self.Stopped = false
end

function Mgr:stop()
    self.Stopped = true
end

return Mgr
