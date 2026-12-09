-- 流式加载客户端守卫：开流式后 World 下非常驻单位可能尚未流入客户端，或流出后被卸载。
-- 失败方式先列：
--   1. 客户端写出阻塞或整树遍历查询（WaitForChild / WaitForUnit / FindFromPath / GetChildren / GetDescendants），
--      在未流入区域上会卡住协程或拿到残缺结果；
--   2. 客户端绕过 client/host/scene_presence.lua 直接按名查场景（FindFirstChild 台账外新增），
--      或用 World.Xxx 点号链式索引场景子节点（未流入时直接报错）；
--   3. 场景在场边界在构造期查询或缓存单位引用（流出后引用失效）；
--   4. 区域根名与场景导出扫描器不一致，客户端"目的区已载入"永远为假。
-- 口径：只扫 client/ 下非测试源码，先剥离注释和字符串再匹配。
local seam = require('tools.seam')
local LuaSourceStrip = require('tests.support.lua_source_strip')

local SCENE_BOUNDARY = 'client/host/scene_presence.lua'

-- 台账：相对路径 -> { count = FindFirstChild 调用次数, reason = 查询对象 }
local FIND_LEDGER = {
    [SCENE_BOUNDARY] = { count = 1, reason = '唯一场景按名查询边界（区域根在场、钓鱼佬外观）' },
    ['client/views/root.lua'] = { count = 1, reason = 'EUI 树：隐藏编辑态遗留屏幕' },
    ['client/views/squad.lua'] = { count = 1, reason = 'EUI 树：SquadHud 面板容器' },
    ['client/ui/controls.lua'] = { count = 1, reason = 'EUI 树：按钮文字子节点' },
    ['client/ui/layout.lua'] = { count = 1, reason = 'EUI 树：按钮文字子节点' },
}

local BLOCKING_PATTERNS = {
    { pattern = 'WaitForChild%s*%(', label = 'WaitForChild' },
    { pattern = 'WaitForUnit%s*%(', label = 'WaitForUnit' },
    { pattern = 'wait_for_child%s*%(', label = 'wait_for_child' },
    { pattern = 'FindFromPath%s*%(', label = 'FindFromPath' },
    { pattern = 'GetChildren%s*%(', label = 'GetChildren' },
    { pattern = 'GetDescendants%s*%(', label = 'GetDescendants' },
}

-- World 上的引擎成员（方法、信号、配置）可以点号访问；其余点号名视为按名索引场景子节点。
local WORLD_MEMBERS = {
    CreateUnit = true, GetServerTime = true, ChildAdded = true, ChildRemoved = true,
    DescendantAdded = true, DescendantRemoving = true, AOIType = true, StreamingMainRadius = true,
}

local function read_source(path)
    local handle = assert(io.open(path, 'rb'))
    local text = handle:read('*a')
    handle:close()
    return text
end

local function count(code, pattern)
    local n = 0
    for _ in code:gmatch(pattern) do n = n + 1 end
    return n
end

--- 审查单个客户端文件，返回违规描述列表与 FindFirstChild 次数。
local function inspect(path, source)
    local code = LuaSourceStrip.strip_comments_and_strings(source)
    local violations = {}
    for _, rule in ipairs(BLOCKING_PATTERNS) do
        if code:match(rule.pattern) then
            violations[#violations + 1] = string.format('%s: 禁止阻塞或整树查询 %s', path, rule.label)
        end
    end
    for field in code:gmatch('%f[%w_][Ww]orld%s*%.%s*([%a_][%w_]*)') do
        if not WORLD_MEMBERS[field] then
            violations[#violations + 1] = string.format('%s: 禁止 World.%s 链式索引场景（未流入时报错）', path, field)
        end
    end
    return violations, count(code, 'FindFirstChild%s*%(')
end

local function check_ledger(observed)
    local violations = {}
    for path, calls in pairs(observed) do
        local entry = FIND_LEDGER[path]
        if not entry then
            violations[#violations + 1] = string.format('%s: 未登记的 FindFirstChild（场景查询须走 %s）', path, SCENE_BOUNDARY)
        elseif calls ~= entry.count then
            violations[#violations + 1] = string.format('%s: FindFirstChild 次数与台账不符 (实际=%d, 台账=%d)', path, calls, entry.count)
        end
    end
    for path, entry in pairs(FIND_LEDGER) do
        if not observed[path] then
            violations[#violations + 1] = string.format('%s: 台账中已无 FindFirstChild，请移除条目 (原登记=%d)', path, entry.count)
        end
    end
    table.sort(violations)
    return violations
end

local function scan(sources)
    local violations, observed = {}, {}
    for path, source in pairs(sources) do
        local found, finds = inspect(path, source)
        for _, row in ipairs(found) do violations[#violations + 1] = row end
        if finds > 0 then observed[path] = finds end
    end
    for _, row in ipairs(check_ledger(observed)) do violations[#violations + 1] = row end
    table.sort(violations)
    return violations
end

local function client_sources()
    local sources = {}
    for _, rel_path in ipairs(seam.list_files('client')) do
        local rel = seam.normalize('client/' .. rel_path)
        if rel:match('%.lua$') and not rel:match('^client/test/') then sources[rel] = read_source(rel) end
    end
    return sources
end

describe('streaming_client_guard', function()
    it('test_client_scene_queries_stay_non_blocking_and_behind_the_presence_boundary', function()
        assert.same({}, scan(client_sources()))
    end)

    it('test_guard_reports_each_counterexample', function()
        local sources = client_sources()
        sources['client/views/ferry.lua'] = sources['client/views/ferry.lua']
            .. '\nlocal function bad(World) return World:FindFirstChild("02 虾池") end\n'
        sources['client/views/shop.lua'] = sources['client/views/shop.lua']
            .. '\nlocal function bad2(World, world) return World.Zone, World:WaitForChild("x"), world.Dock, World.ChildAdded end\n'
        sources['client/views/grill.lua'] = sources['client/views/grill.lua']
            .. '\nlocal function bad3(u) return u:GetDescendants() end\n'
        sources[SCENE_BOUNDARY] = sources[SCENE_BOUNDARY] .. '\nlocal function extra(w) return w:FindFirstChild("y") end\n'
        assert.same({
            'client/host/scene_presence.lua: FindFirstChild 次数与台账不符 (实际=2, 台账=1)',
            'client/views/ferry.lua: 未登记的 FindFirstChild（场景查询须走 client/host/scene_presence.lua）',
            'client/views/grill.lua: 禁止阻塞或整树查询 GetDescendants',
            'client/views/shop.lua: 禁止 World.Dock 链式索引场景（未流入时报错）',
            'client/views/shop.lua: 禁止 World.Zone 链式索引场景（未流入时报错）',
            'client/views/shop.lua: 禁止阻塞或整树查询 WaitForChild',
        }, scan(sources))
    end)

    it('test_guard_ignores_comments_and_strings', function()
        local sources = client_sources()
        sources['client/views/ferry.lua'] = sources['client/views/ferry.lua']
            .. '\n-- World:WaitForChild("a") World.Zone\nlocal s = "World:GetDescendants()"\n'
        assert.same({}, scan(sources))
    end)

    it('test_presence_boundary_queries_only_on_call_and_uses_scanner_root_names', function()
        local GameCfg = require('common.rules.game_cfg')
        local ScenePresence = require('client.host.scene_presence')
        local calls, present = {}, { ['02 虾池'] = { Name = '02 虾池' } }
        local world = {
            FindFirstChild = function(_, name, recursive)
                calls[#calls + 1] = { name = name, recursive = recursive }
                return present[name]
            end,
        }
        local presence = ScenePresence.new(world)
        assert.same({}, calls)
        assert.is_true(presence.zone_loaded('shrimpPond'))
        assert.is_false(presence.zone_loaded('crabLake'))
        assert.is_false(presence.zone_loaded('unknownZone'))
        present['03 蟹湖'] = { Name = '03 蟹湖' }
        assert.is_true(presence.zone_loaded('crabLake'))
        assert.same({ { name = '02 虾池', recursive = false }, { name = '03 蟹湖', recursive = false },
            { name = '03 蟹湖', recursive = false } }, calls)

        local broken = ScenePresence.new({ FindFirstChild = function() error('streaming') end })
        assert.is_false(broken.zone_loaded('fishPond'))
        assert.is_nil(broken.find_unit('Z1_FishermanModel'))

        local scanner_names = {}
        local fake_world = {
            GetDescendants = function()
                local rows = {}
                for _, zone in ipairs(GameCfg.Zones) do rows[#rows + 1] = { Name = zone.SceneRoot } end
                return rows
            end,
            FindFirstChild = function(_, name)
                scanner_names[#scanner_names + 1] = name
                return { GetDescendants = function() return {} end }
            end,
        }
        require('server.host.zone_scanner').scan(fake_world)
        local expected = {}
        for index, zone in ipairs(GameCfg.Zones) do expected[index] = string.format('%02d %s', index, zone.Name) end
        assert.same(expected, scanner_names)
    end)

    it('test_sync_silhouettes_toggles_visibility_on_zone_load_transitions', function()
        local ScenePresence = require('client.host.scene_presence')
        local function make_part()
            return { ModelVisible = true }
        end
        local function make_folder(map)
            return {
                FindFirstChild = function(_, name) return map[name] end,
            }
        end
        local z1_parts = { Sil_1_Base = make_part(), Sil_1_Peak = make_part(), Sil_1_Acc = make_part() }
        local z2_parts = { Sil_2_Base = make_part(), Sil_2_Peak = make_part(), Sil_2_Acc = make_part() }
        local sil_root = make_folder({
            ['剪影_01 鱼塘'] = make_folder(z1_parts),
            ['剪影_02 虾池'] = make_folder(z2_parts),
        })
        local present = { ['01 鱼塘'] = { Name = '01 鱼塘' }, ['剪影'] = sil_root }
        local presence = ScenePresence.new(make_folder(present))

        presence.sync_silhouettes()
        assert.is_false(z1_parts.Sil_1_Base.ModelVisible)
        assert.is_false(z1_parts.Sil_1_Peak.ModelVisible)
        assert.is_false(z1_parts.Sil_1_Acc.ModelVisible)
        assert.is_true(z2_parts.Sil_2_Base.ModelVisible)

        -- 卸载 Z1、加载 Z2 后状态同步翻转
        present['01 鱼塘'] = nil
        present['02 虾池'] = { Name = '02 虾池' }
        presence.sync_silhouettes()
        assert.is_true(z1_parts.Sil_1_Base.ModelVisible)
        assert.is_false(z2_parts.Sil_2_Base.ModelVisible)
    end)
end)
