local GarBiteNotice = { event_name = 'GarBiteNotice' }

local function finite(v)
    return type(v) == 'number' and v == v and math.abs(v) < math.huge
end

---起咬预警：fishId 为 MgrFishUnit 的鱼编号，(fx,fz) 为锁定的头部朝向（单位向量）
function GarBiteNotice.lock(fishId, pos, fx, fz, range, halfAngleDeg, duration)
    return {
        kind = 'lock', fishId = fishId,
        position = { x = pos.x, y = pos.y, z = pos.z },
        yaw = math.atan(fx, fz), range = range, halfAngleDeg = halfAngleDeg, duration = duration,
    }
end

---reason：bite（咬中）/ miss（绕后咬空）/ cancel（目标出咬距或失效）/ gone（鱼逃脱或被移除）
function GarBiteNotice.clear(fishId, reason)
    return { kind = 'clear', fishId = fishId, reason = reason }
end

---鱼编号：有限、非 0 的整数
local function valid_fish_id(id)
    return finite(id) and id ~= 0 and id == math.floor(id)
end

---kind 归一：'clear' / 'lock'，其余一律 nil
local function notice_kind(kind)
    if kind == 'clear' then return 'clear' end
    if kind == 'lock' then return 'lock' end
end

---坐标三元组都是有限数（兼容纯 Lua table 与引擎 FVector3）
local function valid_xyz(p)
    local t = type(p)
    if t ~= 'table' and t ~= 'userdata' and t ~= 'FVector3' then return false end
    return finite(p.x) and finite(p.y) and finite(p.z)
end

---可选宽度：缺省视为合法，给了就必须是正有限数
local function valid_width(width)
    if width == nil then return true end
    return finite(width) and width > 0
end

---正有限数
local function positive(v)
    return finite(v) and v > 0
end

---lock 的几何与时长字段（求值顺序沿用拆分前）
local function valid_lock(payload)
    return valid_xyz(payload.position) and finite(payload.yaw)
        and positive(payload.range) and positive(payload.duration)
end

function GarBiteNotice.valid(payload)
    if type(payload) ~= 'table' then return false end
    if not valid_fish_id(payload.fishId) then return false end
    local kind = notice_kind(payload.kind)
    if kind == 'clear' then return true end
    if kind ~= 'lock' then return false end
    if not valid_width(payload.width) then return false end
    return valid_lock(payload)
end

function GarBiteNotice.publish(payload)
    require('common.re_util'):get_re(GarBiteNotice.event_name):FireAllClients(payload)
end

return GarBiteNotice
