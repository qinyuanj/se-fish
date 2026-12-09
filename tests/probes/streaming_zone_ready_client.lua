-- 流式加载实测探针（客户端）：记录 7 区根节点在本客户端出现的时刻，用于标定半径、渡船 5 秒预加载与等待上限。
-- 用法：在开启流式加载的测试副本里试玩就绪后执行
--   editor-cli exec --platform client --file <本文件绝对路径> --json
-- 探针只读不写：每 0.1 秒用 FindFirstChild 查一次区域根，最长 STREAMPROBE_MAX_SEC 秒（默认 30），
-- 每个区第一次出现或消失时打印一行 STREAMPROBE。重复执行会让上一轮探针自行退出。
-- 渡船实测：先执行本探针，再交票上船；服务端日志里的「开船 … 等待=」与本探针的目的区出现时刻对齐即得原始数据。
local GameCfg = require('common.rules.game_cfg')
local world, task = game:GetService('World'), game:GetService('Task')

local MAX_SEC = tonumber(rawget(_G, 'STREAMPROBE_MAX_SEC')) or 30
local STEP = 0.1

_G.StreamProbe = _G.StreamProbe or { token = 0 }
local probe = _G.StreamProbe
probe.token = probe.token + 1
local token = probe.token

local function now()
    local ok, value = pcall(function() return world:GetServerTime() end)
    return ok and value or nil
end

local function present(zone)
    local ok, unit = pcall(function() return world:FindFirstChild(zone.SceneRoot, false) end)
    return ok and unit ~= nil
end

local function read(name)
    local ok, value = pcall(function() return world[name] end)
    return ok and tostring(value) or 'unreadable'
end

local start = now()
print('STREAMPROBE', 'start', 'AOIType=' .. read('AOIType'), 'StreamingMainRadius=' .. read('StreamingMainRadius'),
    'luaHeapKB=' .. string.format('%.0f', collectgarbage('count')))

local state = {}
for _, zone in ipairs(GameCfg.Zones) do
    state[zone.Id] = present(zone)
    print('STREAMPROBE', 'initial', zone.Id, zone.SceneRoot, state[zone.Id] and 'present' or 'absent')
end

task:Spawn(function()
    local elapsed = 0
    while elapsed < MAX_SEC and probe.token == token do
        task:Wait(STEP)
        elapsed = elapsed + STEP
        for _, zone in ipairs(GameCfg.Zones) do
            local is_present = present(zone)
            if is_present ~= state[zone.Id] then
                state[zone.Id] = is_present
                local t = now()
                print('STREAMPROBE', is_present and 'in' or 'out', zone.Id,
                    string.format('t=%.2f', (t and start) and (t - start) or elapsed),
                    'luaHeapKB=' .. string.format('%.0f', collectgarbage('count')))
            end
        end
    end
    print('STREAMPROBE', 'end', string.format('elapsed=%.1f', elapsed))
end)
