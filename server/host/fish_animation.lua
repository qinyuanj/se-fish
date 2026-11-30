-- 活体鱼骨骼语义动画宿主（归属 L4 server.host）。
-- 屏蔽底层动作片段名，按 FishCustomAssets 的 AnimGroup（A/B/C）映射业务语义态，
-- 并统一处理建点后 0.5 秒同步就绪补偿、同态防抖、一次性攻击回落与安全降级。

local FishCustomAssets = require('common.cfg.fish_custom_assets')
local Number = require('common.number')
local FishProceduralPose = require('server.host.fish_procedural_pose')

---@alias FishAnimState 'idle'|'lifted'|'move'|'attack'|'stun'

---@class FishAnimSpec
---@field clip string
---@field looped boolean
---@field speed number
---@field duration? number

---@class FishAnimRecord
---@field fish_id string?
---@field entry FishCustomAssetEntry?
---@field anim_group ('A'|'B'|'C')?
---@field ready_at number?
---@field ready_fired boolean
---@field desired_state 'idle'|'lifted'|'move'|'stun'
---@field pending_attack boolean
---@field active_key string?
---@field attack_until number?
---@field attack_index integer
---@field last_now number?
---@field c_hook_state table?

---@class FishGroupCHandler
---@field on_register? fun(carrier: table, record: FishAnimRecord, now?: number)
---@field on_state? fun(carrier: table, record: FishAnimRecord, state: string, now?: number)
---@field on_attack? fun(carrier: table, record: FishAnimRecord, now?: number)
---@field on_update? fun(carrier: table, record: FishAnimRecord, now: number, dt: number)
---@field on_cleanup? fun(carrier: table, record: FishAnimRecord)

local FishAnimation = {}

FishAnimation.STATE = {
    IDLE = 'idle',
    LIFTED = 'lifted',
    MOVE = 'move',
    ATTACK = 'attack',
    STUN = 'stun',
}

FishAnimation.SYNC_READY_DELAY_SEC = 0.5
FishAnimation.DEFAULT_ATTACK_DURATION_SEC = 0.8

FishAnimation.SPEED = {
    GROUP_A_IDLE = 0.55,
    GROUP_A_MOVE = 1.0,
    GROUP_A_STUN = 0.15,
    GROUP_B_IDLE = 0.35,
    GROUP_B_MOVE = 1.0,
    GROUP_B_STUN = 0.1,
    ATTACK = 1.0,
}

---@type table<table, FishAnimRecord>
FishAnimation.records = {}

---@type FishGroupCHandler
FishAnimation.DEFAULT_GROUP_C_HANDLER = FishProceduralPose

---@type FishGroupCHandler?
FishAnimation.group_c_handler = FishProceduralPose

local VALID_SUSTAINED = {
    idle = true,
    lifted = true,
    move = true,
    stun = true,
}

--- 注册 C 组无骨骼动画扩展挂钩（默认绑定 FishProceduralPose）。
---@param handler FishGroupCHandler?
function FishAnimation.register_group_c_handler(handler)
    FishAnimation.group_c_handler = type(handler) == 'table' and handler or nil
end

---@param handler FishGroupCHandler?
---@param method string
local function invoke_group_c(handler, method, ...)
    if type(handler) ~= 'table' then return end
    local fn = handler[method]
    if type(fn) ~= 'function' then return end
    pcall(fn, ...) -- 扩展挂钩异常不得中断主玩法
end

---@param value any
---@return number?
local function finite_time(value)
    return Number.is_finite_number(value) and value or nil
end

--- 同步记录的时钟锚点与当前时刻：支持外部注入 now 或增量 dt。
---@param record FishAnimRecord
---@param now number?
---@param dt number?
---@return number?
local function sync_clock(record, now, dt)
    local t = finite_time(now)
    if t ~= nil then
        if record.ready_at == nil then
            record.ready_at = t + FishAnimation.SYNC_READY_DELAY_SEC
        end
        record.last_now = t
        return t
    end
    local delta = finite_time(dt)
    if delta ~= nil and delta >= 0 then
        local current = (record.last_now or 0) + delta
        if record.ready_at == nil then
            record.ready_at = FishAnimation.SYNC_READY_DELAY_SEC
        end
        record.last_now = current
        return current
    end
    return record.last_now
end

---@param body any
---@param spec FishAnimSpec
---@return boolean
local function safe_play_animation(body, spec)
    if body == nil or type(spec.clip) ~= 'string' or spec.clip == '' then
        return false
    end
    -- SE userdata 读取未知属性或缺少 PlayAnimation 时可能抛错，统一 pcall 保护并静默降级
    local ok_fn, play_fn = pcall(function() return body.PlayAnimation end)
    if not ok_fn or type(play_fn) ~= 'function' then
        return false
    end
    local ok = pcall(play_fn, body, spec.clip, {
        looped = spec.looped,
        speed = spec.speed,
    })
    return ok == true
end

---@param record FishAnimRecord
---@param state 'idle'|'lifted'|'move'|'stun'
---@return FishAnimSpec?
local function resolve_sustained_spec(record, state)
    local entry = record.entry
    if not entry then return nil end
    if entry.AnimGroup == 'A' then
        local anims = entry.Anims or FishCustomAssets.GroupAAnims
        if state == FishAnimation.STATE.MOVE then
            return { clip = anims.move or 'Swim_2', looped = true, speed = FishAnimation.SPEED.GROUP_A_MOVE }
        end
        if state == FishAnimation.STATE.STUN then
            return { clip = anims.idle or 'Swim_1', looped = true, speed = FishAnimation.SPEED.GROUP_A_STUN }
        end
        return { clip = anims.idle or 'Swim_1', looped = true, speed = FishAnimation.SPEED.GROUP_A_IDLE }
    end
    if entry.AnimGroup == 'B' then
        local anims = entry.Anims
        local walk_clip = anims and (anims.walk or anims.move or anims.idle) or nil
        if type(walk_clip) ~= 'string' or walk_clip == '' then return nil end
        local speed = FishAnimation.SPEED.GROUP_B_IDLE
        if state == FishAnimation.STATE.MOVE then
            speed = FishAnimation.SPEED.GROUP_B_MOVE
        elseif state == FishAnimation.STATE.STUN then
            speed = FishAnimation.SPEED.GROUP_B_STUN
        end
        return { clip = walk_clip, looped = true, speed = speed }
    end
    return nil
end

---@param record FishAnimRecord
---@return FishAnimSpec?
local function resolve_attack_spec(record)
    local entry = record.entry
    if not entry then return nil end
    local anims = entry.Anims
    if entry.AnimGroup == 'A' then
        local clip = (anims and anims.attack) or FishCustomAssets.GroupAAnims.attack
        if type(clip) ~= 'string' or clip == '' then return nil end
        return {
            clip = clip,
            looped = false,
            speed = FishAnimation.SPEED.ATTACK,
            duration = FishAnimation.DEFAULT_ATTACK_DURATION_SEC,
        }
    end
    if entry.AnimGroup == 'B' and type(anims) == 'table' then
        local attack = anims.attack
        if type(attack) == 'table' and #attack > 0 then
            local idx = (record.attack_index % #attack) + 1
            record.attack_index = record.attack_index + 1
            local clip = attack[idx]
            if type(clip) == 'string' and clip ~= '' then
                return {
                    clip = clip,
                    looped = false,
                    speed = FishAnimation.SPEED.ATTACK,
                    duration = FishAnimation.DEFAULT_ATTACK_DURATION_SEC,
                }
            end
        elseif type(attack) == 'string' and attack ~= '' then
            return {
                clip = attack,
                looped = false,
                speed = FishAnimation.SPEED.ATTACK,
                duration = FishAnimation.DEFAULT_ATTACK_DURATION_SEC,
            }
        end
    end
    return nil
end

---@param spec FishAnimSpec
---@return string
local function debounce_key(spec)
    return spec.clip .. ':' .. tostring(spec.looped) .. ':' .. tostring(spec.speed)
end

---@param carrier table
---@param record FishAnimRecord
---@param force boolean?
---@return boolean
local function apply_sustained(carrier, record, force)
    local spec = resolve_sustained_spec(record, record.desired_state)
    if not spec then return false end
    local key = debounce_key(spec)
    if not force and record.active_key == key then
        return true
    end
    local ok = safe_play_animation(carrier.body, spec)
    if ok then
        record.active_key = key
    end
    return ok
end

---@param carrier table
---@param record FishAnimRecord
---@param current_now number?
---@return boolean
local function apply_attack(carrier, record, current_now)
    local spec = resolve_attack_spec(record)
    if not spec then return false end
    local ok = safe_play_animation(carrier.body, spec)
    if not ok then return false end
    record.active_key = nil
    local base_now = current_now or record.last_now or 0
    record.attack_until = base_now + (spec.duration or FishAnimation.DEFAULT_ATTACK_DURATION_SEC)
    return true
end

---@param record FishAnimRecord
---@return boolean
local function is_skeletal_group(record)
    return record.anim_group == 'A' or record.anim_group == 'B'
end

--- 登记活体鱼载体动画状态；在建点后设置 0.5 秒同步就绪窗口。
---@param carrier table?
---@param fish_id string?
---@param now number?
---@return FishAnimRecord?
function FishAnimation.register(carrier, fish_id, now)
    if type(carrier) ~= 'table' then return nil end
    local entry = FishCustomAssets.get_species_asset(fish_id)
    local t = finite_time(now)
    ---@type FishAnimRecord
    local record = {
        fish_id = fish_id,
        entry = entry,
        anim_group = entry and entry.AnimGroup or nil,
        ready_at = t and (t + FishAnimation.SYNC_READY_DELAY_SEC) or nil,
        ready_fired = false,
        desired_state = FishAnimation.STATE.IDLE,
        pending_attack = false,
        active_key = nil,
        attack_until = nil,
        attack_index = 0,
        last_now = t,
        c_hook_state = entry and entry.AnimGroup == 'C' and {} or nil,
    }
    FishAnimation.records[carrier] = record
    if record.anim_group == 'C' then
        invoke_group_c(FishAnimation.group_c_handler, 'on_register', carrier, record, t)
    end
    return record
end

--- 上报业务持续语义态（idle / move / stun）；传入 attack 时转 trigger_attack。
---@param carrier table?
---@param state FishAnimState
---@param now number?
---@return boolean
function FishAnimation.set_state(carrier, state, now)
    if type(carrier) ~= 'table' then return false end
    if state == FishAnimation.STATE.ATTACK then
        return FishAnimation.trigger_attack(carrier, now)
    end
    if not VALID_SUSTAINED[state] then return false end
    local record = FishAnimation.records[carrier]
    if not record then return false end
    local current_now = sync_clock(record, now, nil)
    record.desired_state = state
    if record.anim_group == 'C' then
        invoke_group_c(FishAnimation.group_c_handler, 'on_state', carrier, record, state, current_now)
        return true
    end
    if not is_skeletal_group(record) then return false end
    if not record.ready_fired then
        if state == FishAnimation.STATE.STUN then
            record.pending_attack = false
        end
        return true
    end
    if record.attack_until ~= nil then
        if state ~= FishAnimation.STATE.STUN then
            return true
        end
        record.attack_until = nil
        return apply_sustained(carrier, record, true)
    end
    return apply_sustained(carrier, record, false)
end

--- 触发一次性攻击语义动作；播完后在 update 中自动回落当前持续态。
---@param carrier table?
---@param now number?
---@return boolean
function FishAnimation.trigger_attack(carrier, now)
    if type(carrier) ~= 'table' then return false end
    local record = FishAnimation.records[carrier]
    if not record then return false end
    local current_now = sync_clock(record, now, nil)
    if record.anim_group == 'C' then
        invoke_group_c(FishAnimation.group_c_handler, 'on_attack', carrier, record, current_now)
        return true
    end
    if not is_skeletal_group(record) then return false end
    if not record.ready_fired then
        record.pending_attack = true
        return true
    end
    return apply_attack(carrier, record, current_now)
end

--- 帧更新：推进 0.5 秒同步就绪补播与一次性攻击回落。
---@param carrier table?
---@param now number?
---@param dt number?
---@return boolean
function FishAnimation.update(carrier, now, dt)
    if type(carrier) ~= 'table' then return false end
    local record = FishAnimation.records[carrier]
    if not record then return false end
    local current_now = sync_clock(record, now, dt)
    if current_now == nil then return false end
    if record.anim_group == 'C' then
        invoke_group_c(FishAnimation.group_c_handler, 'on_update', carrier, record, current_now, finite_time(dt) or 0)
        return true
    end
    if not is_skeletal_group(record) then return false end
    if not record.ready_fired then
        if record.ready_at == nil or current_now < record.ready_at then
            return false
        end
        record.ready_fired = true
        if record.pending_attack then
            record.pending_attack = false
            if apply_attack(carrier, record, current_now) then
                return true
            end
        end
        return apply_sustained(carrier, record, true)
    end
    if record.attack_until ~= nil and current_now >= record.attack_until then
        record.attack_until = nil
        return apply_sustained(carrier, record, true)
    end
    return true
end

--- 载体销毁时彻底清除动画记录。
---@param carrier table?
function FishAnimation.cleanup(carrier)
    if type(carrier) ~= 'table' then return end
    local record = FishAnimation.records[carrier]
    if not record then return end
    if record.anim_group == 'C' then
        invoke_group_c(FishAnimation.group_c_handler, 'on_cleanup', carrier, record)
    end
    FishAnimation.records[carrier] = nil
end

return FishAnimation
