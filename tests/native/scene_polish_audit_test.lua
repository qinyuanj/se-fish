-- 场景视觉/物理分层契约审计器（tools/audit_scene_polish.lua）离线行为单测（ADR-0049 / ADR-0051）
local Audit = require('tools.audit_scene_polish')

local BASE_SUMMARY = 'proxy=35/0|terrain=12|vp=945/0/0|tp=290/0/0/0|decor=564/0/12|atmos=15/0/0|tmp=0'

local function make_valid_report(mutate)
    local report = {
        proxy = { total = 35, bad = 0 },
        terrain = { total = 12 },
        visual_polish = { total = 945, bad_col = 0, bad_stat = 0 },
        theme_polish = {
            total = 290,
            bad_col = 0,
            bad_stat = 0,
            bad_name = 0,
            by_zone = { [1] = 60, [2] = 30, [3] = 30, [4] = 30, [5] = 55, [6] = 25, [7] = 60 },
        },
        decor = { total = 564, bad_col = 0, bad_stat = 12 },
        atmosphere = { total = 15, bad_col = 0, bad_name = 0 },
        lighting = { children = { '海雾' } },
        temp_leftover = 0,
        fails = {},
    }
    if mutate then mutate(report) end
    return report
end

local function make_mock_node(spec)
    local props = spec.props or {}
    local children = spec.children or {}
    local node = {
        Name = spec.expose_name_field == false and nil or spec.name,
        GetUnitType = function()
            return spec.unit_type or 'WorldUnit'
        end,
        GetProperty = function(_, key)
            if key == 'Name' then return spec.name end
            if props[key] ~= nil then return props[key] end
            return nil
        end,
        GetChildren = function()
            return children
        end,
        FindFirstChild = function(_, target)
            for _, child in ipairs(children) do
                if child:GetProperty('Name') == target then return child end
            end
            return nil
        end,
    }
    node._children = children
    node._vol = spec.vol
    node._vol_err = spec.vol_err
    return node
end

local function visual_props(mesh, is_static)
    return {
        RenderMeshId = mesh,
        PhysicsActive = false,
        CanCollide = false,
        CanQuery = false,
        IsStaticOptimization = is_static,
    }
end

local function make_clean_editor(extra)
    local world_children, zone_nodes = {}, {}
    for i = 1, 12 do
        world_children[#world_children + 1] = make_mock_node({ name = 'Terrain_' .. i, unit_type = 'TerrainUnit' })
    end

    local atmos_budget = { 3, 2, 2, 2, 2, 2, 2 }
    for idx, zone_name in ipairs(Audit.ZONE_NAMES) do
        local proxy_children, atmos_children = {}, {}
        for p = 1, 5 do
            proxy_children[p] = make_mock_node({
                name = string.format('Z%d_Proxy_%d', idx, p),
                expose_name_field = false,
                props = { ModelVisible = false, PhysicsActive = true, CanCollide = true, CanQuery = true },
                vol = 12,
            })
        end
        for a = 1, atmos_budget[idx] do
            atmos_children[a] = make_mock_node({
                name = string.format('AT_Glow_%d_%d', idx, a),
                props = { PhysicsActive = false, CanCollide = false, CanQuery = false },
                vol = 0,
            })
        end

        local containers = {
            proxy = make_mock_node({ name = 'Z' .. idx .. '_PhysicsProxy', unit_type = 'Folder', children = proxy_children }),
            vp = make_mock_node({
                name = 'Z' .. idx .. '_VisualPolish',
                unit_type = 'Folder',
                children = { make_mock_node({ name = 'VP_Shell_' .. idx, props = visual_props('mesh_vp', true), vol = 0 }) },
            }),
            tp = make_mock_node({
                name = 'Z' .. idx .. '_ThemePolish',
                unit_type = 'Folder',
                children = { make_mock_node({ name = 'TP_Prop_' .. idx, props = visual_props('mesh_tp', true), vol = 0 }) },
            }),
            decor = make_mock_node({
                name = '装饰',
                unit_type = 'Folder',
                children = {
                    make_mock_node({ name = 'Decor_Tree_' .. idx, props = visual_props('mesh_tree', false), vol = 0 }),
                    make_mock_node({
                        name = '深水',
                        unit_type = 'WaterUnit',
                        props = { RenderMeshId = 'mesh_water', PhysicsActive = true, CanCollide = true, CanQuery = true },
                        vol = 999,
                    }),
                },
            }),
            atmos = make_mock_node({ name = 'Z' .. idx .. '_Atmosphere', unit_type = 'Folder', children = atmos_children }),
        }
        local znode = make_mock_node({
            name = zone_name,
            unit_type = 'Folder',
            children = { containers.proxy, containers.vp, containers.tp, containers.decor, containers.atmos },
        })
        world_children[#world_children + 1] = znode
        zone_nodes[idx] = { zone = znode, containers = containers }
    end

    local lighting_children = {
        make_mock_node({ name = '海雾', unit_type = 'AtmosphereUnit' }),
    }
    local world_node = make_mock_node({ name = 'World', unit_type = 'World', children = world_children })
    local lighting_node = make_mock_node({ name = 'Lighting', unit_type = 'Lighting', children = lighting_children })

    if extra then
        extra({
            world = world_node,
            world_children = world_children,
            zones = zone_nodes,
            lighting_children = lighting_children,
            make_node = make_mock_node,
        })
    end

    return {
        GetService = function(_, service)
            if service == 'World' then return world_node end
            if service == 'Lighting' then return lighting_node end
            if service == 'DebugService' then
                return {
                    GetUnitCollisionVolume = function(_, unit)
                        if unit._vol_err then error(unit._vol_err) end
                        return unit._vol or 0
                    end,
                }
            end
            error('unexpected service: ' .. tostring(service))
        end,
    }
end

local function run_audit_probe(tag, extra)
    local lines = {}
    local src = Audit.build_audit_lua(tag)
    local env = {
        editor = make_clean_editor(extra),
        ipairs = ipairs,
        pairs = pairs,
        pcall = pcall,
        tostring = tostring,
        tonumber = tonumber,
        type = type,
        string = string,
        table = table,
        math = math,
        print = function(line) lines[#lines + 1] = tostring(line) end,
    }
    local chunk = assert(load(src, 'audit_scene_polish_probe', 't', env))
    chunk()
    return lines
end

describe('scene_polish_audit (ADR-0049 / ADR-0051)', function()
    it('test_exposes_locked_contract_constants', function()
        assert.same(
            { '01 鱼塘', '02 虾池', '03 蟹湖', '04 树林岛', '05 沙滩岛', '06 礁石岛', '07 火山岛' },
            Audit.ZONE_NAMES
        )
        assert.same(35, Audit.EXPECTED_PROXY_COUNT)
        assert.same(12, Audit.EXPECTED_TERRAIN_COUNT)
        assert.same(400, Audit.MAX_THEME_POLISH_COUNT)
        assert.same(15, Audit.MAX_ATMOSPHERE_NODES)
        assert.same({ ['海雾'] = true }, Audit.ALLOWED_LIGHTING_CHILDREN)
    end)

    it('test_parse_cli_args_handles_valid_flags_and_rejects_invalid_input', function()
        local empty = Audit.parse_cli_args({})
        assert.is_false(empty.help)
        if os.getenv('EDITOR_INSTANCE') == nil then
            assert.is_nil(empty.editor_instance)
        end

        local with_inst = Audit.parse_cli_args({ '--editor-instance', '19861' })
        assert.same('19861', with_inst.editor_instance)
        assert.is_false(with_inst.help)

        assert.is_true(Audit.parse_cli_args({ '-h' }).help)
        assert.is_true(Audit.parse_cli_args({ '--help' }).help)

        assert.has_error(function()
            Audit.parse_cli_args({ '--editor-instance' })
        end)
        assert.has_error(function()
            Audit.parse_cli_args({ '--unknown-flag' })
        end)
        assert.has_error(function()
            Audit.parse_cli_args({ 'unexpected-positional' })
        end)
    end)

    it('test_parse_audit_lines_parses_structured_report_and_filters_by_tag', function()
        local tag = '[AUDIT_TEST_100]'
        local lines = {
            '> 1: [info/editor] "[OTHER_TAG] FAIL|噪声失败，应被忽略"',
            '> 2: [info/editor] "[OTHER_TAG] SUMMARY|proxy=1/1|terrain=1|vp=0/1/1|tp=999/1/1/1|decor=1/1/1|atmos=99/1/1|tmp=9"',
            '> 3: [info/editor] "' .. tag .. ' FAIL|物理代理异常: Z1_Proxy_1"\r',
            '> 4: [info/editor] "' .. tag .. ' ZONE|1|60"',
            '> 5: [info/editor] "' .. tag .. ' ZONE|5|55"',
            '> 6: [info/editor] "' .. tag .. ' ZONE|7|60"',
            '> 7: [info/editor] "' .. tag .. ' LIGHTING|海雾"',
            '> 8: [info/editor] "' .. tag .. ' SUMMARY|' .. BASE_SUMMARY .. '"\r',
            '> 9: [info/editor] "' .. tag .. ' AUDIT_DONE"',
        }
        local report, saw_done = Audit.parse_audit_lines(lines, tag)
        assert.is_true(saw_done)
        assert.same({ total = 35, bad = 0 }, report.proxy)
        assert.same({ total = 12 }, report.terrain)
        assert.same({ total = 945, bad_col = 0, bad_stat = 0 }, report.visual_polish)
        assert.same({
            total = 290, bad_col = 0, bad_stat = 0, bad_name = 0,
            by_zone = { [1] = 60, [5] = 55, [7] = 60 },
        }, report.theme_polish)
        assert.same({ total = 564, bad_col = 0, bad_stat = 12 }, report.decor)
        assert.same({ total = 15, bad_col = 0, bad_name = 0 }, report.atmosphere)
        assert.same({ '海雾' }, report.lighting.children)
        assert.same(0, report.temp_leftover)
        assert.same({ '物理代理异常: Z1_Proxy_1' }, report.fails)

        -- 无 AUDIT_DONE 时返回 saw_done == false
        local _, done_missing = Audit.parse_audit_lines({ tag .. ' SUMMARY|' .. BASE_SUMMARY }, tag)
        assert.is_false(done_missing)

        -- 缺失或畸形 SUMMARY 均阻断报错
        assert.has_error(function()
            Audit.parse_audit_lines({ tag .. ' AUDIT_DONE' }, tag)
        end)
        assert.has_error(function()
            Audit.parse_audit_lines({ tag .. ' SUMMARY|proxy=35/0|vp=bad', tag .. ' AUDIT_DONE' }, tag)
        end)
    end)

    it('test_evaluate_passes_on_valid_baseline_and_reports_tier_distribution', function()
        local res = Audit.evaluate(make_valid_report())
        assert.is_true(res.ok)
        assert.same({}, res.errors)
        assert.is_string(res.summary_text)
        -- Tier 1 (01/05/07 = 60+55+60 = 175) vs Tier 2 (02/03/04/06 = 30+30+30+25 = 115)
        assert.is_truthy(res.summary_text:find('175', 1, true))
        assert.is_truthy(res.summary_text:find('115', 1, true))

        -- 上限边界值（ThemePolish=400, Atmosphere=15）与存量装饰非静态件允许通过
        local boundary = Audit.evaluate(make_valid_report(function(r)
            r.theme_polish.total = 400
            r.atmosphere.total = 15
            r.decor.bad_stat = 564
        end))
        assert.is_true(boundary.ok)
        assert.same({}, boundary.errors)
    end)

    it('test_evaluate_rejects_each_violation_independently', function()
        local cases = {
            { 'proxy_total_low', function(r) r.proxy.total = 34 end },
            { 'proxy_total_high', function(r) r.proxy.total = 36 end },
            { 'proxy_bad', function(r) r.proxy.bad = 1 end },
            { 'terrain_total_low', function(r) r.terrain.total = 11 end },
            { 'terrain_total_high', function(r) r.terrain.total = 13 end },
            { 'vp_empty_scan', function(r) r.visual_polish.total = 0 end },
            { 'vp_bad_col', function(r) r.visual_polish.bad_col = 1 end },
            { 'vp_bad_stat', function(r) r.visual_polish.bad_stat = 1 end },
            { 'tp_over_budget', function(r) r.theme_polish.total = 401 end },
            { 'tp_bad_col', function(r) r.theme_polish.bad_col = 1 end },
            { 'tp_bad_stat', function(r) r.theme_polish.bad_stat = 1 end },
            { 'tp_bad_name', function(r) r.theme_polish.bad_name = 1 end },
            { 'decor_bad_col', function(r) r.decor.bad_col = 1 end },
            { 'atmos_over_budget', function(r) r.atmosphere.total = 16 end },
            { 'atmos_bad_col', function(r) r.atmosphere.bad_col = 1 end },
            { 'atmos_bad_name', function(r) r.atmosphere.bad_name = 1 end },
            { 'lighting_missing_fog', function(r) r.lighting.children = {} end },
            { 'lighting_unexpected_child', function(r) r.lighting.children = { '海雾', '新日光' } end },
            { 'temp_leftover', function(r) r.temp_leftover = 1 end },
            { 'probe_fail_lines', function(r) r.fails = { '缺失钓鱼区: 01 鱼塘' } end },
        }

        for _, c in ipairs(cases) do
            local res = Audit.evaluate(make_valid_report(c[2]))
            assert.is_false(res.ok, 'expected failure for case: ' .. c[1])
            assert.is_true(#res.errors >= 1, 'expected error message for case: ' .. c[1])
        end
    end)

    it('test_build_audit_lua_enforces_contracts_against_mock_editor', function()
        local tag = '[PROBE_CONTRACT]'
        local src = Audit.build_audit_lua(tag)
        for _, zone_name in ipairs(Audit.ZONE_NAMES) do
            assert.is_truthy(src:find(zone_name, 1, true), 'missing zone name in probe: ' .. zone_name)
        end
        assert.is_truthy(src:find('GetProperty', 1, true))
        assert.is_truthy(src:find('WaterUnit', 1, true))
        assert.is_truthy(src:find('^Z%d+_', 1, true))
        assert.is_truthy(src:find('Lighting', 1, true))

        local function probe(extra)
            return Audit.parse_audit_lines(run_audit_probe(tag, extra), tag)
        end

        -- 1. 干净场景：WaterUnit 豁免、非静态存量装饰放行、GetProperty 读取隐身代理
        local clean_report, clean_done = probe()
        assert.is_true(clean_done)
        assert.same({ total = 35, bad = 0 }, clean_report.proxy)
        assert.same(12, clean_report.terrain.total)
        assert.same(7, clean_report.visual_polish.total)
        assert.same(7, clean_report.theme_polish.total)
        assert.same({ total = 7, bad_col = 0, bad_stat = 7 }, clean_report.decor)
        assert.same(15, clean_report.atmosphere.total)
        assert.same({ '海雾' }, clean_report.lighting.children)
        assert.is_true(Audit.evaluate(clean_report).ok)

        -- 2. 无 mesh 碰撞节点在 VisualPolish 不得绕过零碰撞检查
        local no_mesh_col = probe(function(ctx)
            local vp_ch = ctx.zones[1].containers.vp._children
            vp_ch[#vp_ch + 1] = ctx.make_node({
                name = 'VP_NoMeshCollider',
                props = { RenderMeshId = '', CanCollide = true, IsStaticOptimization = true },
                vol = 0,
            })
        end)
        assert.is_true(no_mesh_col.visual_polish.bad_col > 0)
        assert.is_false(Audit.evaluate(no_mesh_col).ok)

        -- 3. 无 mesh 节点在 ThemePolish 使用 ^Z%d+_ 命名不得绕过命名隔离检查
        local no_mesh_name = probe(function(ctx)
            local tp_ch = ctx.zones[2].containers.tp._children
            tp_ch[#tp_ch + 1] = ctx.make_node({
                name = 'Z2_AccidentalMarker',
                props = { RenderMeshId = '', IsStaticOptimization = true },
                vol = 0,
            })
        end)
        assert.is_true(no_mesh_name.theme_polish.bad_name > 0)
        assert.is_false(Audit.evaluate(no_mesh_name).ok)

        -- 4. 嵌套在区内的临时残留容器被递归检出
        local nested_tmp = probe(function(ctx)
            local dec_ch = ctx.zones[3].containers.decor._children
            dec_ch[#dec_ch + 1] = ctx.make_node({ name = '__TMP_StaleHelper', unit_type = 'Folder' })
        end)
        assert.is_true(nested_tmp.temp_leftover > 0)
        assert.is_false(Audit.evaluate(nested_tmp).ok)

        -- 5. 嵌套在子 Folder 中的 Atmosphere 节点被递归计入且校验预算/碰撞/命名
        local nested_atmos = probe(function(ctx)
            local atm_ch = ctx.zones[4].containers.atmos._children
            atm_ch[#atm_ch + 1] = ctx.make_node({
                name = 'SubFolder',
                unit_type = 'Folder',
                children = { ctx.make_node({ name = 'Z4_SneakyLight', props = { CanQuery = true }, vol = 0 }) },
            })
        end)
        assert.same(16, nested_atmos.atmosphere.total)
        assert.is_true(nested_atmos.atmosphere.bad_col > 0)
        assert.is_true(nested_atmos.atmosphere.bad_name > 0)
        assert.is_false(Audit.evaluate(nested_atmos).ok)

        -- 6. Lighting 出现未授权子节点或重复容器均被阻断
        local bad_lighting = probe(function(ctx)
            ctx.lighting_children[#ctx.lighting_children + 1] = ctx.make_node({ name = '新日光', unit_type = 'LightUnit' })
        end)
        assert.is_false(Audit.evaluate(bad_lighting).ok)

        local dup_container = probe(function(ctx)
            local zch = ctx.zones[1].zone._children
            zch[#zch + 1] = ctx.make_node({ name = 'Z1_ThemePolish', unit_type = 'Folder' })
        end)
        assert.is_true(#dup_container.fails > 0)
        assert.is_false(Audit.evaluate(dup_container).ok)

        -- 7. GetUnitCollisionVolume 抛错（fail-closed）在代理与视觉层均判失败
        local vol_err = probe(function(ctx)
            ctx.zones[1].containers.proxy._children[1]._vol_err = 'debug service error'
            ctx.zones[1].containers.vp._children[1]._vol_err = 'debug service error'
        end)
        assert.is_true(vol_err.proxy.bad > 0)
        assert.is_true(vol_err.visual_polish.bad_col > 0)
        assert.is_false(Audit.evaluate(vol_err).ok)
    end)

    describe('CLI 入口经由 tools.seam 接缝', function()
        local saved, cli_audit, capture_calls, summary_override

        local function grep_output(tag, summary)
            return table.concat({
                'noise: ' .. tag .. ' FAIL|ignored',
                '> 1: [info/editor] "' .. tag .. ' LIGHTING|海雾"',
                '> 2: [info/editor] "' .. tag .. ' SUMMARY|' .. summary .. '"',
                '> 3: [info/editor] "' .. tag .. ' AUDIT_DONE"',
            }, '\n')
        end

        before_each(function()
            saved = {
                seam = package.loaded['tools.seam'],
                audit = package.loaded['tools.audit_scene_polish'],
                print = _G.print,
            }
            capture_calls, summary_override = {}, nil
            package.loaded['tools.audit_scene_polish'] = nil
            package.loaded['tools.seam'] = {
                editor_cli = function() return 'C:/stub/editor-cli.exe' end,
                ensure_dir = function() end,
                capture = function(spec)
                    capture_calls[#capture_calls + 1] = spec.argv
                    for i, token in ipairs(spec.argv) do
                        if token == 'log' and spec.argv[i + 1] == 'grep' then
                            return 0, grep_output('[' .. spec.argv[i + 2] .. ']', summary_override or BASE_SUMMARY)
                        end
                    end
                    return 0, 'Execution succeeded.'
                end,
            }
            _G.print = function() end
            cli_audit = require('tools.audit_scene_polish')
        end)

        after_each(function()
            package.loaded['tools.seam'] = saved.seam
            package.loaded['tools.audit_scene_polish'] = saved.audit
            _G.print = saved.print
        end)

        it('test_cli_run_supports_help_pass_fail_and_instance_forwarding', function()
            assert.is_true(cli_audit.run({ '--help' }))
            assert.same(0, #capture_calls)

            assert.is_true(cli_audit.run({ '--editor-instance', '19861' }))
            assert.same(2, #capture_calls)
            assert.same('--editor-instance', capture_calls[1][2])
            assert.same('19861', capture_calls[1][3])

            summary_override = 'proxy=34/0|terrain=12|vp=945/0/0|tp=290/0/0/0|decor=564/0/12|atmos=15/0/0|tmp=0'
            assert.is_false(cli_audit.run({}))
        end)
    end)
end)
