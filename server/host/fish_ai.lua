-- 鱼类 AI 帧驱动宿主控制器：直接由每帧 tick 驱动 carrier.receiver.Controller:Move，
-- 零协程、零事件连接，不依赖官方 AI 包。
local Number = require('common.rules.number')

---@class FishAiHost
---@field AbilityAPI any
---@field FishUnit any
---@field Stopped boolean
local Mgr = { Stopped = false }

local function leaf(fish)
    if not fish.ai_leaf then fish.ai_leaf = {} end
    return fish.ai_leaf
end

local function is_finite_vec(v)
    return v ~= nil
        and Number.is_finite_number(v.x)
        and Number.is_finite_number(v.y)
        and Number.is_finite_number(v.z)
end

local function is_valid_unit(unit)
    return unit ~= nil and unit.Parent ~= nil
end

-- 接收单位偏移的某一轴：载体没有偏移或该轴缺省/非有限数时按 0 处理。
local function offset_component(offset, key)
    if not offset then return 0 end
    local v = offset[key]
    return Number.is_finite_number(v) and v or 0
end

local function sync_receiver_to_body(carrier)
    local p = carrier.body and carrier.body.Position
    if not is_finite_vec(p) then return end
    local offset = carrier.receiver_offset
    carrier.receiver.Position = Vector3.New(
        p.x + offset_component(offset, 'x'),
        p.y + offset_component(offset, 'y'),
        p.z + offset_component(offset, 'z')
    )
end

-- 取载体上的 AI 接收单位；缺载体、缺接收单位或接收单位没有 Controller 时返回 nil。
local function command_unit(carrier)
    local unit = carrier and carrier.receiver
    if not unit or not unit.Controller then return nil end
    return unit
end

local function write_stop(unit)
    unit.Controller:Move(Vector3.New(0, 0, 0))
end

local function normalize_flat(x, z)
    if not Number.is_finite_number(x) or not Number.is_finite_number(z) then return nil end
    local len = math.sqrt(x * x + z * z)
    if len <= 0.01 then return nil end
    return Vector3.New(x / len, 0, z / len)
end

-- 单帧计算并驱动一次 Controller:Move；返回是否继续保持移动所有权。
local function drive_step(state, carrier, unit)
    if not is_valid_unit(unit) then
        state.Mode, state.Target, state.Direction = nil, nil, nil
        carrier.ai_owns_movement = false
        return false
    end

    if state.Mode == 'direction' then
        local dir = state.Direction
        if not is_finite_vec(dir) then
            write_stop(unit)
            state.Mode, state.Direction = nil, nil
            carrier.ai_owns_movement = false
            return false
        end
        unit.Controller:Move(dir)
        state.moving = true
        return true
    end

    if state.Mode == 'chase' then
        local target = state.Target
        if not is_valid_unit(target) then
            write_stop(unit)
            state.Mode, state.Target = nil, nil
            state.moving = false
            return true
        end
        local up, tp = unit.Position, target.Position
        if not is_finite_vec(up) or not is_finite_vec(tp) then
            write_stop(unit)
            state.moving = false
            return true
        end
        local dx, dy, dz = tp.x - up.x, tp.y - up.y, tp.z - up.z
        local dist3 = math.sqrt(dx * dx + dy * dy + dz * dz)
        local range = state.Range or 0
        local stop_dist = state.Distance or 0.1
        if (range > 0 and dist3 > range) or dist3 <= stop_dist then
            if state.moving ~= false then
                write_stop(unit)
                state.moving = false
            end
            return true
        end
        local dir = normalize_flat(dx, dz)
        if dir then
            unit.Controller:Move(dir)
            state.moving = true
        elseif state.moving ~= false then
            write_stop(unit)
            state.moving = false
        end
        return true
    end

    return false
end

function Mgr.custom(_, fish)
    local state = leaf(fish)
    local carrier = fish.carrier
    if state.Mode or not state.initialized then
        local ok, err = pcall(function()
            local unit = command_unit(carrier)
            if unit then write_stop(unit) end
            if carrier and carrier.receiver and carrier.body then
                sync_receiver_to_body(carrier)
            end
        end)
        state.Mode, state.Target, state.Direction, state.moving = nil, nil, nil, nil
        if carrier then carrier.ai_owns_movement = false end
        if not ok then
            state.initialized = false
            print('[FishAi] operation=Custom', 'fish=' .. tostring(fish.Id), tostring(err))
            return false
        end
        state.initialized = true
    end
    if carrier then carrier.ai_owns_movement = false end
    return true
end

function Mgr:pause(fish, paused)
    local state = leaf(fish)
    if paused then
        self:custom(fish)
        local record = fish.ability_record
        if record and record.ready and not state.paused then
            local api = self.AbilityAPI or require('server.host.ability_api')
            local stop_fn = api.stop_ability
            if type(stop_fn) == 'function' then
                local ok, err = pcall(stop_fn, record.receiver, record.entry.Index)
                if not ok then print('[FishAi] operation=PauseAbility', 'fish=' .. tostring(fish.Id), tostring(err)) end
            end
        end
    end
    state.paused = paused == true
end

-- 同一条指令是否已经在执行：模式、目标、朝向、速度、距离、范围全一致。
local function same_command(state, carrier, mode, target, direction, speed, distance, range)
    if not carrier.ai_owns_movement then return false end
    local same_dir = state.Direction == direction
    if not same_dir and state.Direction and direction then
        same_dir = state.Direction.x == direction.x
            and state.Direction.y == direction.y
            and state.Direction.z == direction.z
    end
    return state.Mode == mode
        and state.Target == target
        and same_dir
        and state.Speed == speed
        and state.Distance == distance
        and state.Range == range
end

function Mgr:command(fish, mode, target, direction, speed, distance, range)
    local state = leaf(fish)
    if self.Stopped or state.paused then return false end
    if not Number.is_finite_number(speed) or speed < 0 then return false end
    if mode == 'direction' and not is_finite_vec(direction) then return false end
    if mode == 'chase' and (not is_valid_unit(target) or not is_finite_vec(target.Position)) then
        return false
    end
    if distance ~= nil and not Number.is_finite_number(distance) then return false end
    if range ~= nil and not Number.is_finite_number(range) then return false end

    local carrier = fish.carrier
    local unit = command_unit(carrier)
    if not unit then
        print('[FishAi] operation=Command', 'fish=' .. tostring(fish.Id), 'missing-controller')
        return false
    end

    if same_command(state, carrier, mode, target, direction, speed, distance, range) then
        return true
    end
    if not self:custom(fish) then return false end

    local ok, err = pcall(function()
        sync_receiver_to_body(carrier)
        unit.Controller.WalkSpeed = speed
        write_stop(unit)
        state.Mode, state.Target, state.Direction = mode, target, direction
        state.Speed, state.Distance, state.Range = speed, distance, range
        state.moving = nil
        carrier.ai_owns_movement = true
        drive_step(state, carrier, unit)
    end)
    if not ok then
        print('[FishAi] operation=Command', 'fish=' .. tostring(fish.Id), mode, tostring(err))
        state.Mode = nil
        self:custom(fish)
        return false
    end
    return true
end

function Mgr:tick(fish)
    if self.Stopped or not fish then return false end
    local state = fish.ai_leaf
    if not state or state.paused or not state.Mode then return false end
    local carrier = fish.carrier
    if not carrier or not carrier.ai_owns_movement then return false end
    local unit = command_unit(carrier)
    if not unit then
        carrier.ai_owns_movement = false
        state.Mode = nil
        return false
    end
    local ok, err = pcall(drive_step, state, carrier, unit)
    if not ok then
        print('[FishAi] operation=Tick', 'fish=' .. tostring(fish.Id), tostring(err))
        self:custom(fish)
        return false
    end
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
