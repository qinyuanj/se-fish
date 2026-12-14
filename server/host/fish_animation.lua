-- 活体鱼骨骼语义动画宿主（归属 L4 server.host）。
-- 按 FishCustomAssets 的 AnimGroup（A/B/C）映射业务语义态，
-- 统一处理建点后 0.5 秒同步就绪补偿、同态防抖、一次性攻击回落与受击闪红。

local FishCustomAssets = require('common.cfg.fish_custom_assets')
local Number = require('common.rules.number')
local FishProceduralPose = require('server.host.fish_procedural_pose')

local FishAnimation = {}

FishAnimation.STATE = { IDLE = 'idle', LIFTED = 'lifted', MOVE = 'move', ATTACK = 'attack', STUN = 'stun' }
FishAnimation.SYNC_READY_DELAY_SEC = 0.5
FishAnimation.DEFAULT_ATTACK_DURATION_SEC = 0.8
FishAnimation.HIT_DURATION_SEC = 0.25
FishAnimation.HIT_FLASH_SEC = 0.14
FishAnimation.HIT_FLASH_RGBA = { 255, 85, 85, 255 }
FishAnimation.DEFAULT_RESTORE_RGBA = { 255, 255, 255, 255 }
FishAnimation.SPEED = {
    GROUP_A_IDLE = 0.55, GROUP_A_MOVE = 1.0, GROUP_A_STUN = 0.15,
    GROUP_B_IDLE = 0.35, GROUP_B_MOVE = 1.0, GROUP_B_STUN = 0.1,
    ATTACK = 1.0,
}

local NIL_COLOR_SENTINEL = {}
local VALID_SUSTAINED = { idle = true, lifted = true, move = true, stun = true }

---@type table<table, table>
FishAnimation.records = {}

local function lookup_record(carrier)
    if type(carrier) ~= 'table' then return nil end
    return FishAnimation.records[carrier]
end

local function is_skeletal_group(record)
    return record.anim_group == 'A' or record.anim_group == 'B'
end

local function sync_clock(record, now, dt)
    if Number.is_finite_number(now) then
        if record.ready_at == nil then record.ready_at = now + FishAnimation.SYNC_READY_DELAY_SEC end
        record.last_now = now
        return now
    end
    if Number.is_finite_number(dt) and dt >= 0 then
        local current = (record.last_now or 0) + dt
        if record.ready_at == nil then record.ready_at = FishAnimation.SYNC_READY_DELAY_SEC end
        record.last_now = current
        return current
    end
    return record.last_now
end

local function safe_play_animation(body, spec)
    if body == nil or type(spec.clip) ~= 'string' or spec.clip == '' then return false end
    local ok_fn, play_fn = pcall(function() return body.PlayAnimation end) -- SE userdata 缺少 PlayAnimation 时静默降级
    if not ok_fn or type(play_fn) ~= 'function' then return false end
    local ok = pcall(play_fn, body, spec.clip, { -- 动画片段缺失或单位已销毁时返回 false
        looped = spec.looped, speed = spec.speed,
    })
    return ok == true
end

local function resolve_sustained_spec(record, state)
    local entry = record.entry
    if not entry then return nil end
    if entry.AnimGroup == 'A' then
        local anims = entry.Anims or FishCustomAssets.GroupAAnims
        if state == FishAnimation.STATE.MOVE then
            return { clip = anims.move or 'Swim_2', looped = true, speed = FishAnimation.SPEED.GROUP_A_MOVE }
        end
        local speed = state == FishAnimation.STATE.STUN and FishAnimation.SPEED.GROUP_A_STUN or FishAnimation.SPEED.GROUP_A_IDLE
        return { clip = anims.idle or 'Swim_1', looped = true, speed = speed }
    end
    if entry.AnimGroup == 'B' then
        local anims = entry.Anims
        local walk_clip = anims and (anims.walk or anims.move or anims.idle) or nil
        if type(walk_clip) ~= 'string' or walk_clip == '' then return nil end
        local speed = state == FishAnimation.STATE.MOVE and FishAnimation.SPEED.GROUP_B_MOVE
            or (state == FishAnimation.STATE.STUN and FishAnimation.SPEED.GROUP_B_STUN or FishAnimation.SPEED.GROUP_B_IDLE)
        return { clip = walk_clip, looped = true, speed = speed }
    end
    return nil
end

local function resolve_attack_spec(record)
    local entry = record.entry
    if not entry then return nil end
    local anims, clip = entry.Anims, nil
    if entry.AnimGroup == 'A' then
        clip = (anims and anims.attack) or FishCustomAssets.GroupAAnims.attack
    elseif entry.AnimGroup == 'B' and type(anims) == 'table' then
        local attack = anims.attack
        if type(attack) == 'table' and #attack > 0 then
            local idx = (record.attack_index % #attack) + 1
            record.attack_index = record.attack_index + 1
            clip = attack[idx]
        elseif type(attack) == 'string' then
            clip = attack
        end
    end
    if type(clip) ~= 'string' or clip == '' then return nil end
    return {
        clip = clip, looped = false, speed = FishAnimation.SPEED.ATTACK,
        duration = FishAnimation.DEFAULT_ATTACK_DURATION_SEC,
    }
end

local function apply_sustained(carrier, record, force)
    local spec = resolve_sustained_spec(record, record.desired_state)
    if not spec then return false end
    local key = spec.clip .. ':' .. tostring(spec.looped) .. ':' .. tostring(spec.speed)
    if not force and record.active_key == key then return true end
    local ok = safe_play_animation(carrier.body, spec)
    if ok then record.active_key = key end
    return ok
end

local function apply_attack(carrier, record, current_now)
    local spec = resolve_attack_spec(record)
    if not spec or not safe_play_animation(carrier.body, spec) then return false end
    record.active_key = nil
    record.attack_until = (current_now or record.last_now or 0) + (spec.duration or FishAnimation.DEFAULT_ATTACK_DURATION_SEC)
    return true
end

local function make_color(rgba)
    local color_cls = rawget(_G, 'Color')
    if color_cls == nil then return nil end
    local ok_fn, new_fn = pcall(function() return color_cls.New end) -- 离线或测试替身无 Color.New 时跳过闪白
    if not ok_fn or type(new_fn) ~= 'function' then return nil end
    local ok, c = pcall(new_fn, rgba[1], rgba[2], rgba[3], rgba[4]) -- Color.New 构造失败时跳过闪白
    return ok and c or nil
end

local function cache_base_color(body, record)
    if body == nil or record.base_color_cached then return end
    local ok, current = pcall(function() return body.ModelColor1 end) -- SE userdata 缺失或已销毁时跳过基准色缓存
    if ok then
        record.base_color = current ~= nil and current or NIL_COLOR_SENTINEL
        record.base_color_cached = true
    end
end

local function apply_hit_flash(body, record)
    if body == nil then return end
    cache_base_color(body, record)
    local flash = make_color(FishAnimation.HIT_FLASH_RGBA)
    if flash == nil then return end
    local ok = pcall(function() body.ModelColor1 = flash end) -- 无 ModelColor1 或已销毁时静默忽略
    if ok then record.flash_active = true end
end

local function restore_hit_flash(body, record)
    if not record.flash_active then return end
    record.flash_active = false
    if body ~= nil then
        local restore = record.base_color
        if restore == nil or restore == NIL_COLOR_SENTINEL then
            restore = make_color(FishAnimation.DEFAULT_RESTORE_RGBA)
        end
        if restore ~= nil then
            pcall(function() body.ModelColor1 = restore end) -- 已销毁或只读替身静默降级
        end
    end
    record.base_color, record.base_color_cached = nil, false
end

local function arm_hit_window(record, current_now)
    local base = current_now or 0
    record.hit_pending = current_now == nil
    record.hit_started_at = base
    record.hit_until = base + FishAnimation.HIT_DURATION_SEC
    record.flash_until = base + FishAnimation.HIT_FLASH_SEC
end

local function expire_hit_window(record, current_now)
    if record.hit_until ~= nil and current_now >= record.hit_until then
        record.hit_started_at, record.hit_until = nil, nil
    end
end

function FishAnimation.register(carrier, fish_id, now)
    if type(carrier) ~= 'table' then return nil end
    local entry = FishCustomAssets.get_species_asset(fish_id)
    local t = Number.is_finite_number(now) and now or nil
    local record = {
        fish_id = fish_id, entry = entry, anim_group = entry and entry.AnimGroup or nil,
        bound_body = carrier.body, ready_at = t and (t + FishAnimation.SYNC_READY_DELAY_SEC) or nil,
        ready_fired = false, rebind_resync_at = nil, desired_state = FishAnimation.STATE.IDLE,
        pending_attack = false, active_key = nil, attack_until = nil, attack_index = 0, last_now = t,
        c_hook_state = entry and entry.AnimGroup == 'C' and {} or nil,
        hit_pending = false, hit_started_at = nil, hit_until = nil,
        flash_until = nil, flash_active = false, base_color = nil, base_color_cached = false, hit_pose = nil,
    }
    FishAnimation.records[carrier] = record
    cache_base_color(carrier.body, record)
    if record.anim_group == 'C' then FishProceduralPose.on_register(carrier, record, t) end
    return record
end

function FishAnimation.rebind(carrier, now)
    local record = lookup_record(carrier)
    if not record then return false end
    local current_now = sync_clock(record, now, nil)
    local old_body = record.bound_body
    if old_body ~= nil and old_body ~= carrier.body then
        restore_hit_flash(old_body, record)
        FishProceduralPose.reset_hit_shake(old_body, record)
    else
        record.hit_pose = nil
    end
    record.bound_body, record.base_color, record.base_color_cached, record.flash_active = carrier.body, nil, false, false
    cache_base_color(carrier.body, record)

    if record.hit_pending or (record.flash_until ~= nil and (current_now == nil or current_now < record.flash_until)) then
        apply_hit_flash(carrier.body, record)
    end
    if record.anim_group == 'C' then
        FishProceduralPose.on_rebind(carrier, record, current_now)
        return true
    end
    if is_skeletal_group(record) then
        record.active_key, record.rebind_resync_at = nil, nil
        if record.ready_fired then
            local in_attack = record.attack_until ~= nil and (current_now == nil or current_now < record.attack_until)
            if not (in_attack and apply_attack(carrier, record, current_now)) then
                record.attack_until = nil
                apply_sustained(carrier, record, true)
            end
            if current_now ~= nil then record.rebind_resync_at = current_now + FishAnimation.SYNC_READY_DELAY_SEC end
        elseif current_now ~= nil then
            record.ready_at = current_now + FishAnimation.SYNC_READY_DELAY_SEC
        end
    end
    if record.hit_until ~= nil then
        FishProceduralPose.apply_hit_shake(carrier, record, current_now or record.hit_started_at, true)
    end
    return true
end

function FishAnimation.trigger_hit(carrier, now)
    local record = lookup_record(carrier)
    if not record then return false end
    arm_hit_window(record, sync_clock(record, now, nil))
    record.bound_body = carrier.body
    apply_hit_flash(carrier.body, record)
    if record.anim_group == 'C' then
        FishProceduralPose.on_hit(carrier, record, record.hit_started_at)
    else
        FishProceduralPose.apply_hit_shake(carrier, record, record.hit_started_at, true)
    end
    return true
end

function FishAnimation.set_state(carrier, state, now)
    if type(carrier) ~= 'table' then return false end
    if state == FishAnimation.STATE.ATTACK then return FishAnimation.trigger_attack(carrier, now) end
    if not VALID_SUSTAINED[state] then return false end
    local record = FishAnimation.records[carrier]
    if not record then return false end
    local current_now = sync_clock(record, now, nil)
    record.desired_state = state
    if record.anim_group == 'C' then
        FishProceduralPose.on_state(carrier, record, state, current_now)
        return true
    end
    if not is_skeletal_group(record) then return false end
    if not record.ready_fired then
        if state == FishAnimation.STATE.STUN then record.pending_attack = false end
        return true
    end
    if record.attack_until ~= nil then
        if state ~= FishAnimation.STATE.STUN then return true end
        record.attack_until = nil
        return apply_sustained(carrier, record, true)
    end
    return apply_sustained(carrier, record, false)
end

function FishAnimation.trigger_attack(carrier, now)
    local record = lookup_record(carrier)
    if not record then return false end
    local current_now = sync_clock(record, now, nil)
    if record.anim_group == 'C' then
        FishProceduralPose.on_attack(carrier, record, current_now)
        return true
    end
    if not is_skeletal_group(record) then return false end
    if not record.ready_fired then
        record.pending_attack = true
        return true
    end
    return apply_attack(carrier, record, current_now)
end

function FishAnimation.update(carrier, now, dt)
    local record = lookup_record(carrier)
    if not record then return false end
    local current_now = sync_clock(record, now, dt)
    if current_now == nil then return false end
    if record.hit_pending then arm_hit_window(record, current_now) end
    if record.flash_until ~= nil then
        if current_now >= record.flash_until then
            record.flash_until = nil
            restore_hit_flash(carrier.body, record)
        elseif not record.flash_active then
            apply_hit_flash(carrier.body, record)
        end
    end
    if record.anim_group == 'C' then
        FishProceduralPose.on_update(carrier, record, current_now, Number.or_zero(dt))
        expire_hit_window(record, current_now)
        return true
    end
    local hit_updated = FishProceduralPose.apply_hit_shake(carrier, record, current_now, false)
    expire_hit_window(record, current_now)
    if not is_skeletal_group(record) then return hit_updated or record.flash_active end
    if not record.ready_fired then
        if record.ready_at == nil or current_now < record.ready_at then return false end
        record.ready_fired = true
        if record.pending_attack then
            record.pending_attack = false
            if apply_attack(carrier, record, current_now) then return true end
        end
        return apply_sustained(carrier, record, true)
    end
    if record.attack_until ~= nil and current_now >= record.attack_until then
        record.attack_until, record.rebind_resync_at = nil, nil
        return apply_sustained(carrier, record, true)
    end
    if record.rebind_resync_at ~= nil and current_now >= record.rebind_resync_at then
        record.rebind_resync_at = nil
        if record.attack_until == nil then return apply_sustained(carrier, record, true) end
    end
    return true
end

function FishAnimation.cleanup(carrier)
    local record = lookup_record(carrier)
    if not record then return end
    restore_hit_flash(carrier.body, record)
    FishProceduralPose.reset_hit_shake(carrier.body, record)
    FishProceduralPose.on_cleanup(carrier, record)
    FishAnimation.records[carrier] = nil
end

return FishAnimation
