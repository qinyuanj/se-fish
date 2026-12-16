-- 场景视觉/物理分层契约审计器（tools/audit_scene_polish.lua）离线行为单测（ADR-0049 / ADR-0051）
local Audit = require('tools.audit_scene_polish')
local fs_fixture = require('tests.support.fs_fixture')

-- 合成单测基线夹具（非实景快照）：7 区 ThemePolish 分布 65/26/24/22/62/26/65（合计 290，
-- Tier 1[01/05/07]=192，Tier 2[02/03/04/06]=98），装饰层 total=643 / non_static=79，
-- 局部氛围 15 件（含 4 段 total/bad_col/bad_name/bad_type），满足全部门禁约束。
local BASE_BY_ZONE = { [1] = 65, [2] = 26, [3] = 24, [4] = 22, [5] = 62, [6] = 26, [7] = 65 }
local BASE_SUMMARY = 'proxy=18/0|terrain=16|vp=945/0/0|tp=290/0/0/0|decor=643/0/79|atmos=15/0/0/0|tmp=0'
local REMOVE = {}

local function clone_by_zone(src)
    local out = {}
    for k, v in pairs(src or BASE_BY_ZONE) do
        out[k] = v
    end
    return out
end

local function make_valid_report(mutate)
    local report = {
        proxy = { total = 18, bad = 0 },
        terrain = { total = 16 },
        visual_polish = { total = 945, bad_col = 0, bad_stat = 0 },
        theme_polish = {
            total = 290,
            bad_col = 0,
            bad_stat = 0,
            bad_name = 0,
            by_zone = clone_by_zone(BASE_BY_ZONE),
        },
        decor = { total = 643, bad_col = 0, non_static = 79 },
        atmosphere = { total = 15, bad_col = 0, bad_name = 0, bad_type = 0 },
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
        _props = props,
        _children = children,
        _children_err = spec.children_err,
        _children_raw_set = spec.children_raw_set == true,
        _children_raw = spec.children_raw,
        _vol = spec.vol,
        _vol_err = spec.vol_err,
    }
    function node:GetUnitType()
        return spec.unit_type or 'WorldUnit'
    end
    function node:GetProperty(key)
        if key == 'Name' then return spec.name end
        if self._props[key] ~= nil then return self._props[key] end
        return nil
    end
    function node:GetChildren()
        if self._children_err then error(self._children_err) end
        if self._children_raw_set then return self._children_raw end
        return self._children
    end
    function node:FindFirstChild(target)
        for _, child in ipairs(self._children) do
            if child:GetProperty('Name') == target then return child end
        end
        return nil
    end
    return node
end

local function visual_props(mesh, is_static, overrides)
    local props = {
        RenderMeshId = mesh,
        PhysicsActive = false,
        CanCollide = false,
        CanQuery = false,
        IsStaticOptimization = is_static,
    }
    if overrides then
        for k, v in pairs(overrides) do
            if v == REMOVE then
                props[k] = nil
            else
                props[k] = v
            end
        end
    end
    return props
end

local function make_clean_editor(extra)
    local world_children, zone_nodes = {}, {}
    for i = 1, 16 do
        world_children[#world_children + 1] = make_mock_node({ name = 'Terrain_' .. i, unit_type = 'TerrainUnit' })
    end

    local proxy_budget = { 1, 0, 1, 2, 2, 11, 1 }
    local atmos_budget = { 3, 2, 2, 2, 2, 2, 2 }
    local atmos_types = { 'SimplePointLight', 'EffectUnit', 'PresetLink' }
    for idx, zone_name in ipairs(Audit.ZONE_NAMES) do
        local proxy_children, atmos_children = {}, {}
        for p = 1, proxy_budget[idx] do
            proxy_children[p] = make_mock_node({
                name = string.format('Z%d_Proxy_%d', idx, p),
                expose_name_field = false,
                props = { ModelVisible = false, PhysicsActive = true, CanCollide = true, CanQuery = true },
                vol = 12,
            })
        end
        for a = 1, atmos_budget[idx] do
            local utype = atmos_types[((idx + a - 2) % #atmos_types) + 1]
            -- SimplePointLight / PresetLink 不设碰撞布尔属性（返回 nil），EffectUnit 显式为 false
            local aprops = utype == 'EffectUnit'
                and { PhysicsActive = false, CanCollide = false, CanQuery = false }
                or {}
            atmos_children[a] = make_mock_node({
                name = string.format('AT_Glow_%d_%d', idx, a),
                unit_type = utype,
                props = aprops,
                vol = 0,
            })
        end

        local containers = {
            proxy = make_mock_node({
                name = 'Z' .. idx .. '_PhysicsProxy',
                unit_type = 'Folder',
                children = proxy_children,
            }),
            vp = make_mock_node({
                name = 'Z' .. idx .. '_VisualPolish',
                unit_type = 'Folder',
                children = {
                    make_mock_node({ name = 'VP_Shell_' .. idx, props = visual_props('mesh_vp', true), vol = 0 }),
                },
            }),
            tp = make_mock_node({
                name = 'Z' .. idx .. '_ThemePolish',
                unit_type = 'Folder',
                children = {
                    make_mock_node({ name = 'TP_Prop_' .. idx, props = visual_props('mesh_tp', true), vol = 0 }),
                },
            }),
            decor = make_mock_node({
                name = '装饰',
                unit_type = 'Folder',
                children = {
                    make_mock_node({ name = 'Decor_Tree_' .. idx, props = visual_props('mesh_tree', false), vol = 0 }),
                    make_mock_node({
                        name = '深水',
                        unit_type = 'WaterUnit',
                        props = {
                            RenderMeshId = 'mesh_water',
                            PhysicsActive = true,
                            CanCollide = true,
                            CanQuery = true,
                        },
                        vol = 999,
                    }),
                },
            }),
            atmos = make_mock_node({
                name = 'Z' .. idx .. '_Atmosphere',
                unit_type = 'Folder',
                children = atmos_children,
            }),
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
            visual_props = visual_props,
            REMOVE = REMOVE,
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
                        if unit._vol ~= nil then return unit._vol end
                        return 0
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
        next = next,
        pcall = pcall,
        error = error,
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

local function probe_scene(tag, extra)
    return Audit.parse_audit_lines(run_audit_probe(tag, extra), tag)
end

local function remove_child_by_name(parent, target_name)
    for i = #parent._children, 1, -1 do
        if parent._children[i]:GetProperty('Name') == target_name then
            table.remove(parent._children, i)
            return true
        end
    end
    return false
end

describe('scene_polish_audit (ADR-0049 / ADR-0051)', function()
    it('test_exposes_locked_contract_constants', function()
        assert.same(
            { '01 鱼塘', '02 虾池', '03 蟹湖', '04 树林岛', '05 沙滩岛', '06 礁石岛', '07 火山岛' },
            Audit.ZONE_NAMES
        )
        assert.same(18, Audit.EXPECTED_PROXY_COUNT)
        assert.same(16, Audit.EXPECTED_TERRAIN_COUNT)
        assert.same(400, Audit.MAX_THEME_POLISH_COUNT)
        assert.same(15, Audit.MAX_ATMOSPHERE_NODES)
        assert.same({ ['海雾'] = true }, Audit.ALLOWED_LIGHTING_CHILDREN)
        assert.same(
            { SimplePointLight = true, EffectUnit = true, PresetLink = true },
            Audit.ALLOWED_ATMOSPHERE_TYPES
        )
        assert.same(
            {
                RenderUnit = true,
                SimplePointLight = true,
                EffectUnit = true,
                PresetLink = true,
                ModelUnit = true,
                SkinUnit = true,
            },
            Audit.NON_PHYSICS_UNIT_TYPES
        )
    end)

    it('test_parse_cli_args_handles_valid_flags_and_rejects_invalid_input', function()
        local empty = Audit.parse_cli_args({})
        assert.is_false(empty.help)
        assert.is_nil(empty.editor_instance)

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

    it('test_parse_audit_lines_parses_18_field_summary_and_filters_by_tag', function()
        local tag = '[AUDIT_TEST_100]'
        local lines = {
            '> 1: [info/editor] "[OTHER_TAG] FAIL|噪声失败，应被忽略"',
            '> 2: [info/editor] "[OTHER_TAG] SUMMARY|proxy=1/1|terrain=1|vp=0/1/1|tp=999/1/1/1|decor=1/1/1|atmos=99/1/1/1|tmp=9"',
            '> 3: [info/editor] "' .. tag .. ' FAIL|物理代理异常: Z1_Proxy_1"\r',
            '> 4: [info/editor] "' .. tag .. ' ZONE|1|65"',
            '> 5: [info/editor] "' .. tag .. ' ZONE|2|26"',
            '> 6: [info/editor] "' .. tag .. ' ZONE|3|24"',
            '> 7: [info/editor] "' .. tag .. ' ZONE|4|22"',
            '> 8: [info/editor] "' .. tag .. ' ZONE|5|62"',
            '> 9: [info/editor] "' .. tag .. ' ZONE|6|26"',
            '> 10: [info/editor] "' .. tag .. ' ZONE|7|65"',
            '> 11: [info/editor] "' .. tag .. ' LIGHTING|海雾"',
            '> 12: [info/editor] "' .. tag .. ' SUMMARY|proxy=18/0|terrain=16|vp=945/0/0|tp=290/0/0/0|decor=643/0/79|atmos=15/1/2/3|tmp=0"\r',
            '> 13: [info/editor] "' .. tag .. ' AUDIT_DONE"',
        }
        local report, saw_done = Audit.parse_audit_lines(lines, tag)
        assert.is_true(saw_done)
        assert.same({ total = 18, bad = 0 }, report.proxy)
        assert.same({ total = 16 }, report.terrain)
        assert.same({ total = 945, bad_col = 0, bad_stat = 0 }, report.visual_polish)
        assert.same({
            total = 290, bad_col = 0, bad_stat = 0, bad_name = 0,
            by_zone = clone_by_zone(BASE_BY_ZONE),
        }, report.theme_polish)
        assert.same({ total = 643, bad_col = 0, non_static = 79 }, report.decor)
        assert.is_nil(report.decor.bad_stat)
        assert.same({ total = 15, bad_col = 1, bad_name = 2, bad_type = 3 }, report.atmosphere)
        assert.same({ '海雾' }, report.lighting.children)
        assert.same(0, report.temp_leftover)
        assert.same({ '物理代理异常: Z1_Proxy_1' }, report.fails)

        -- 无 AUDIT_DONE 时返回 saw_done == false
        local _, done_missing = Audit.parse_audit_lines({ tag .. ' SUMMARY|' .. BASE_SUMMARY }, tag)
        assert.is_false(done_missing)

        -- 缺失、畸形或旧版 17 字段（atmos 仅 3 段）SUMMARY 均阻断报错
        assert.has_error(function()
            Audit.parse_audit_lines({ tag .. ' AUDIT_DONE' }, tag)
        end)
        assert.has_error(function()
            Audit.parse_audit_lines({ tag .. ' SUMMARY|proxy=35/0|vp=bad', tag .. ' AUDIT_DONE' }, tag)
        end)
        assert.has_error(function()
            Audit.parse_audit_lines({
                tag .. ' SUMMARY|proxy=35/0|terrain=12|vp=945/0/0|tp=290/0/0/0|decor=643/0/79|atmos=15/0/0|tmp=0',
                tag .. ' AUDIT_DONE',
            }, tag)
        end)
    end)

    it('test_evaluate_passes_on_valid_baseline_and_boundary_values', function()
        local res = Audit.evaluate(make_valid_report())
        assert.is_true(res.ok)
        assert.same({}, res.errors)
        assert.is_string(res.summary_text)
        -- Tier 1 (01/05/07 = 65+62+65 = 192) vs Tier 2 (02/03/04/06 = 26+24+22+26 = 98)
        assert.is_truthy(res.summary_text:find('192', 1, true))
        assert.is_truthy(res.summary_text:find('98', 1, true))

        -- 上限边界值（ThemePolish=400 且 7 区之和匹配，Atmosphere=15，存量装饰全部非静态）允许通过
        local upper = Audit.evaluate(make_valid_report(function(r)
            r.theme_polish.total = 400
            r.theme_polish.by_zone[1] = r.theme_polish.by_zone[1] + 110
            r.atmosphere.total = 15
            r.decor.non_static = 643
        end))
        assert.is_true(upper.ok)
        assert.same({}, upper.errors)

        -- 下限边界值（7 区每区 1 件 ThemePolish 合计 7，Atmosphere=1）允许通过
        local lower = Audit.evaluate(make_valid_report(function(r)
            r.theme_polish.total = 7
            r.theme_polish.by_zone = { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1, [6] = 1, [7] = 1 }
            r.atmosphere.total = 1
        end))
        assert.is_true(lower.ok)
        assert.same({}, lower.errors)
    end)

    it('test_evaluate_rejects_each_violation_independently', function()
        local cases = {
            { 'proxy_total_low', function(r) r.proxy.total = 17 end },
            { 'proxy_total_high', function(r) r.proxy.total = 19 end },
            { 'proxy_bad', function(r) r.proxy.bad = 1 end },
            { 'terrain_total_low', function(r) r.terrain.total = 15 end },
            { 'terrain_total_high', function(r) r.terrain.total = 17 end },
            { 'vp_empty_scan', function(r) r.visual_polish.total = 0 end },
            { 'vp_bad_col', function(r) r.visual_polish.bad_col = 1 end },
            { 'vp_bad_stat', function(r) r.visual_polish.bad_stat = 1 end },
            {
                'tp_empty_scan',
                function(r)
                    r.theme_polish.total = 0
                    r.theme_polish.by_zone = { [1] = 0, [2] = 0, [3] = 0, [4] = 0, [5] = 0, [6] = 0, [7] = 0 }
                end,
            },
            {
                'tp_over_budget',
                function(r)
                    r.theme_polish.total = 401
                    r.theme_polish.by_zone[1] = r.theme_polish.by_zone[1] + 111
                end,
            },
            { 'tp_bad_col', function(r) r.theme_polish.bad_col = 1 end },
            { 'tp_bad_stat', function(r) r.theme_polish.bad_stat = 1 end },
            { 'tp_bad_name', function(r) r.theme_polish.bad_name = 1 end },
            {
                'tp_by_zone_missing_zone',
                function(r)
                    r.theme_polish.total = r.theme_polish.total - r.theme_polish.by_zone[4]
                    r.theme_polish.by_zone[4] = nil
                end,
            },
            {
                'tp_by_zone_zero_zone',
                function(r)
                    r.theme_polish.by_zone[1] = r.theme_polish.by_zone[1] + r.theme_polish.by_zone[4]
                    r.theme_polish.by_zone[4] = 0
                end,
            },
            {
                'tp_by_zone_sum_mismatch',
                function(r)
                    r.theme_polish.by_zone[1] = r.theme_polish.by_zone[1] + 1
                end,
            },
            { 'decor_bad_col', function(r) r.decor.bad_col = 1 end },
            { 'atmos_empty_scan', function(r) r.atmosphere.total = 0 end },
            { 'atmos_over_budget', function(r) r.atmosphere.total = 16 end },
            { 'atmos_bad_col', function(r) r.atmosphere.bad_col = 1 end },
            { 'atmos_bad_name', function(r) r.atmosphere.bad_name = 1 end },
            { 'atmos_bad_type', function(r) r.atmosphere.bad_type = 1 end },
            { 'lighting_missing_fog', function(r) r.lighting.children = {} end },
            { 'lighting_duplicate_fog', function(r) r.lighting.children = { '海雾', '海雾' } end },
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

    it('test_probe_accepts_clean_scene_and_non_physics_unit_types', function()
        local tag = '[PROBE_CLEAN]'
        local clean_report, clean_done = probe_scene(tag)
        assert.is_true(clean_done)
        assert.same({ total = 18, bad = 0 }, clean_report.proxy)
        assert.same(16, clean_report.terrain.total)
        assert.same({ total = 7, bad_col = 0, bad_stat = 0 }, clean_report.visual_polish)
        assert.same({
            total = 7,
            bad_col = 0,
            bad_stat = 0,
            bad_name = 0,
            by_zone = { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1, [6] = 1, [7] = 1 },
        }, clean_report.theme_polish)
        assert.same({ total = 7, bad_col = 0, non_static = 7 }, clean_report.decor)
        assert.same({ total = 15, bad_col = 0, bad_name = 0, bad_type = 0 }, clean_report.atmosphere)
        assert.same({ '海雾' }, clean_report.lighting.children)
        assert.same(0, clean_report.temp_leftover)
        assert.same({}, clean_report.fails)
        assert.is_true(Audit.evaluate(clean_report).ok)

        -- 全部 NON_PHYSICS_UNIT_TYPES 缺少三个碰撞布尔属性（返回 nil）且碰撞体积为 0 时允许通过
        local non_phys_types = {
            'RenderUnit', 'SimplePointLight', 'EffectUnit', 'PresetLink', 'ModelUnit', 'SkinUnit',
        }
        local report, done = probe_scene(tag, function(ctx)
            local vp_ch = ctx.zones[1].containers.vp._children
            for i, utype in ipairs(non_phys_types) do
                vp_ch[#vp_ch + 1] = ctx.make_node({
                    name = 'VP_NonPhys_' .. i,
                    unit_type = utype,
                    props = { IsStaticOptimization = true },
                    vol = 0,
                })
            end
        end)
        assert.is_true(done)
        assert.same(7 + #non_phys_types, report.visual_polish.total)
        assert.same(0, report.visual_polish.bad_col)
        assert.same(0, report.visual_polish.bad_stat)
        assert.is_true(Audit.evaluate(report).ok)
    end)

    it('test_probe_fails_closed_on_collision_and_proxy_visibility_defects', function()
        local tag = '[PROBE_FAIL_CLOSED]'

        -- 1. WorldUnit 缺碰撞布尔（nil）、返回非布尔、负碰撞体积、无 mesh 碰撞均判 bad_col
        local world_bad_cases = {
            { 'missing_physics_active', { PhysicsActive = REMOVE }, 0 },
            { 'missing_can_collide', { CanCollide = REMOVE }, 0 },
            { 'missing_can_query', { CanQuery = REMOVE }, 0 },
            { 'non_bool_physics_active', { PhysicsActive = 'false' }, 0 },
            { 'non_bool_can_collide', { CanCollide = 0 }, 0 },
            { 'non_bool_can_query', { CanQuery = 'false' }, 0 },
            { 'negative_collision_volume', nil, -1 },
            { 'no_mesh_with_collider', { RenderMeshId = '', CanCollide = true }, 0 },
        }
        for _, c in ipairs(world_bad_cases) do
            local r = probe_scene(tag, function(ctx)
                local vp_ch = ctx.zones[1].containers.vp._children
                vp_ch[#vp_ch + 1] = ctx.make_node({
                    name = 'VP_Bad_' .. c[1],
                    unit_type = 'WorldUnit',
                    props = ctx.visual_props('mesh_vp', true, c[2]),
                    vol = c[3],
                })
            end)
            assert.is_true(r.visual_polish.bad_col > 0, 'expected bad_col for WorldUnit case: ' .. c[1])
            assert.is_false(Audit.evaluate(r).ok, 'expected evaluate failure for WorldUnit case: ' .. c[1])
        end

        -- 2. NON_PHYSICS_UNIT_TYPES 若任一碰撞布尔为 true 或体积非 0（含负数）必须判错
        local non_phys_bad_cases = {
            { 'render_can_collide_true', 'RenderUnit', { IsStaticOptimization = true, CanCollide = true }, 0 },
            { 'light_physics_active_true', 'SimplePointLight', { IsStaticOptimization = true, PhysicsActive = true }, 0 },
            { 'effect_can_query_true', 'EffectUnit', { IsStaticOptimization = true, CanQuery = true }, 0 },
            { 'model_positive_vol', 'ModelUnit', { IsStaticOptimization = true }, 1 },
            { 'skin_negative_vol', 'SkinUnit', { IsStaticOptimization = true }, -1 },
        }
        for _, c in ipairs(non_phys_bad_cases) do
            local r = probe_scene(tag, function(ctx)
                local vp_ch = ctx.zones[2].containers.vp._children
                vp_ch[#vp_ch + 1] = ctx.make_node({
                    name = 'VP_BadNP_' .. c[1],
                    unit_type = c[2],
                    props = c[3],
                    vol = c[4],
                })
            end)
            assert.is_true(r.visual_polish.bad_col > 0, 'expected bad_col for non-physics case: ' .. c[1])
            assert.is_false(Audit.evaluate(r).ok, 'expected evaluate failure for non-physics case: ' .. c[1])
        end

        -- 3. PhysicsProxy 的 ModelVisible 返回 nil（非严格 false）必须判 proxy_bad
        local nil_vis = probe_scene(tag, function(ctx)
            ctx.zones[1].containers.proxy._children[1]._props.ModelVisible = nil
        end)
        assert.is_true(nil_vis.proxy.bad > 0)
        assert.is_false(Audit.evaluate(nil_vis).ok)

        -- 4. GetUnitCollisionVolume 抛错在代理与视觉层均 fail-closed 判错
        local vol_err = probe_scene(tag, function(ctx)
            ctx.zones[1].containers.proxy._children[1]._vol_err = 'debug service error'
            ctx.zones[1].containers.vp._children[1]._vol_err = 'debug service error'
        end)
        assert.is_true(vol_err.proxy.bad > 0)
        assert.is_true(vol_err.visual_polish.bad_col > 0)
        assert.is_false(Audit.evaluate(vol_err).ok)
    end)

    it('test_probe_enforces_layer_naming_atmosphere_type_and_water_scope', function()
        local tag = '[PROBE_LAYER_RULES]'

        -- 1. WaterUnit 仅在装饰/豁免；放进 VisualPolish 或 ThemePolish 必须判错
        local water_in_vp = probe_scene(tag, function(ctx)
            local vp_ch = ctx.zones[1].containers.vp._children
            vp_ch[#vp_ch + 1] = ctx.make_node({
                name = 'VP_MisplacedWater',
                unit_type = 'WaterUnit',
                props = {
                    RenderMeshId = 'mesh_water',
                    PhysicsActive = true,
                    CanCollide = true,
                    CanQuery = true,
                },
                vol = 999,
            })
        end)
        assert.is_false(Audit.evaluate(water_in_vp).ok)

        local water_in_tp = probe_scene(tag, function(ctx)
            local tp_ch = ctx.zones[1].containers.tp._children
            tp_ch[#tp_ch + 1] = ctx.make_node({
                name = 'TP_MisplacedWater',
                unit_type = 'WaterUnit',
                props = {
                    RenderMeshId = 'mesh_water',
                    PhysicsActive = true,
                    CanCollide = true,
                    CanQuery = true,
                },
                vol = 999,
            })
        end)
        assert.is_false(Audit.evaluate(water_in_tp).ok)

        -- 2. ThemePolish 命名必须以 TP_ 开头（含非 Z<n>_ 普通错名与无 mesh 的 Z<n>_ 错名）
        for _, bad_name in ipairs({ 'AccidentalDecor', 'Z2_AccidentalMarker' }) do
            local r = probe_scene(tag, function(ctx)
                local tp_ch = ctx.zones[2].containers.tp._children
                tp_ch[#tp_ch + 1] = ctx.make_node({
                    name = bad_name,
                    unit_type = 'WorldUnit',
                    props = ctx.visual_props('', true),
                    vol = 0,
                })
            end)
            assert.same(0, r.theme_polish.bad_col, 'unexpected bad_col for ' .. bad_name)
            assert.same(0, r.theme_polish.bad_stat, 'unexpected bad_stat for ' .. bad_name)
            assert.same(1, r.theme_polish.bad_name, 'expected bad_name for ' .. bad_name)
            assert.is_false(Audit.evaluate(r).ok)
        end

        -- 3. Atmosphere 命名必须以 AT_ 开头（Glow1 / Z3_Glow 均判 bad_name）
        for _, spec in ipairs({
            { name = 'Glow1', utype = 'SimplePointLight' },
            { name = 'Z3_Glow', utype = 'EffectUnit' },
        }) do
            local r = probe_scene(tag, function(ctx)
                ctx.zones[3].containers.atmos._children[1] = ctx.make_node({
                    name = spec.name,
                    unit_type = spec.utype,
                    props = { PhysicsActive = false, CanCollide = false, CanQuery = false },
                    vol = 0,
                })
            end)
            assert.same(15, r.atmosphere.total)
            assert.same(0, r.atmosphere.bad_col)
            assert.same(0, r.atmosphere.bad_type)
            assert.same(1, r.atmosphere.bad_name, 'expected bad_name for ' .. spec.name)
            assert.is_false(Audit.evaluate(r).ok)
        end

        -- 4. Atmosphere 放入非白名单类型（如 WorldUnit）必须判 bad_type
        local bad_atmos_type = probe_scene(tag, function(ctx)
            ctx.zones[1].containers.atmos._children[1] = ctx.make_node({
                name = 'AT_WrongWorldUnit',
                unit_type = 'WorldUnit',
                props = { PhysicsActive = false, CanCollide = false, CanQuery = false },
                vol = 0,
            })
        end)
        assert.same(15, bad_atmos_type.atmosphere.total)
        assert.same(0, bad_atmos_type.atmosphere.bad_col)
        assert.same(0, bad_atmos_type.atmosphere.bad_name)
        assert.same(1, bad_atmos_type.atmosphere.bad_type)
        assert.is_false(Audit.evaluate(bad_atmos_type).ok)

        -- 5. 嵌套子 Folder 中的 Atmosphere 节点被递归计入且校验预算/碰撞/命名
        local nested_atmos = probe_scene(tag, function(ctx)
            local atm_ch = ctx.zones[4].containers.atmos._children
            atm_ch[#atm_ch + 1] = ctx.make_node({
                name = 'SubFolder',
                unit_type = 'Folder',
                children = {
                    ctx.make_node({
                        name = 'Z4_SneakyLight',
                        unit_type = 'SimplePointLight',
                        props = { CanQuery = true },
                        vol = 0,
                    }),
                },
            })
        end)
        assert.same(16, nested_atmos.atmosphere.total)
        assert.is_true(nested_atmos.atmosphere.bad_col > 0)
        assert.is_true(nested_atmos.atmosphere.bad_name > 0)
        assert.is_false(Audit.evaluate(nested_atmos).ok)
    end)

    it('test_probe_rejects_missing_containers_broken_children_lighting_and_temp', function()
        local tag = '[PROBE_STRUCTURE]'

        -- 1. 任一钓鱼区缺失 5 个受管容器中任意一个均触发 fails 且评估失败
        local missing_cases = {
            { zone_idx = 1, name = 'Z1_ThemePolish' },
            { zone_idx = 1, name = 'Z1_Atmosphere' },
            { zone_idx = 2, name = 'Z2_VisualPolish' },
            { zone_idx = 3, name = 'Z3_PhysicsProxy' },
            { zone_idx = 4, name = '装饰' },
        }
        for _, c in ipairs(missing_cases) do
            local r = probe_scene(tag, function(ctx)
                assert.is_true(remove_child_by_name(ctx.zones[c.zone_idx].zone, c.name))
            end)
            assert.is_true(#r.fails > 0, 'expected fail when missing container: ' .. c.name)
            assert.is_false(Audit.evaluate(r).ok, 'expected evaluate failure when missing container: ' .. c.name)
        end

        -- 2. 重复受管容器被检出并阻断
        local dup_container = probe_scene(tag, function(ctx)
            local zch = ctx.zones[1].zone._children
            zch[#zch + 1] = ctx.make_node({ name = 'Z1_ThemePolish', unit_type = 'Folder' })
        end)
        assert.is_true(#dup_container.fails > 0)
        assert.is_false(Audit.evaluate(dup_container).ok)

        -- 3. GetChildren 抛错或返回非 table 时必须触发 fails（不得静默当空表）
        local children_err = probe_scene(tag, function(ctx)
            ctx.zones[1].containers.vp._children_err = 'GetChildren failed'
        end)
        assert.is_true(#children_err.fails > 0)
        assert.is_false(Audit.evaluate(children_err).ok)

        local children_non_table = probe_scene(tag, function(ctx)
            ctx.zones[2].containers.tp._children_raw_set = true
            ctx.zones[2].containers.tp._children_raw = 'not-a-table'
        end)
        assert.is_true(#children_non_table.fails > 0)
        assert.is_false(Audit.evaluate(children_non_table).ok)

        -- 4. Lighting 未授权子节点与嵌套临时残留容器均被阻断
        local bad_lighting = probe_scene(tag, function(ctx)
            ctx.lighting_children[#ctx.lighting_children + 1] = ctx.make_node({
                name = '新日光',
                unit_type = 'LightUnit',
            })
        end)
        assert.is_false(Audit.evaluate(bad_lighting).ok)

        local nested_tmp = probe_scene(tag, function(ctx)
            local dec_ch = ctx.zones[3].containers.decor._children
            dec_ch[#dec_ch + 1] = ctx.make_node({ name = '__TMP_StaleHelper', unit_type = 'Folder' })
        end)
        assert.is_true(nested_tmp.temp_leftover > 0)
        assert.is_false(Audit.evaluate(nested_tmp).ok)
    end)

    describe('CLI 与编辑态探针隔离执行', function()
        local saved, cli_audit
        local capture_calls, ensure_dir_calls, probe_paths, probe_bodies, grep_tags
        local exec_should_fail, grep_responder

        local function build_grep_output(tag, summary, by_zone)
            local lines = {
                'noise: ' .. tag .. ' FAIL|ignored',
                '> 1: [info/editor] "[UNRELATED_TAG] SUMMARY|proxy=1/1|terrain=1|vp=0/1/1|tp=1/1/1/1|decor=1/1/1|atmos=1/1/1/1|tmp=9"',
            }
            local seq = 2
            local zone_map = by_zone or BASE_BY_ZONE
            for z = 1, 7 do
                lines[#lines + 1] = string.format('> %d: [info/editor] "%s ZONE|%d|%d"', seq, tag, z, zone_map[z])
                seq = seq + 1
            end
            lines[#lines + 1] = string.format('> %d: [info/editor] "%s LIGHTING|海雾"', seq, tag)
            lines[#lines + 1] = string.format('> %d: [info/editor] "%s SUMMARY|%s"', seq + 1, tag, summary)
            lines[#lines + 1] = string.format('> %d: [info/editor] "%s AUDIT_DONE"', seq + 2, tag)
            return table.concat(lines, '\n')
        end

        local function find_arg_after(argv, key)
            for i, token in ipairs(argv) do
                if token == key then return argv[i + 1] end
            end
            return nil
        end

        before_each(function()
            saved = {
                seam = package.loaded['tools.seam'],
                audit = package.loaded['tools.audit_scene_polish'],
                print = _G.print,
            }
            capture_calls, ensure_dir_calls, probe_paths, probe_bodies, grep_tags = {}, {}, {}, {}, {}
            exec_should_fail, grep_responder = false, nil
            package.loaded['tools.audit_scene_polish'] = nil
            package.loaded['tools.seam'] = {
                editor_cli = function() return 'C:/stub/editor-cli.exe' end,
                ensure_dir = function(path)
                    ensure_dir_calls[#ensure_dir_calls + 1] = path
                    fs_fixture.mkdirp(path)
                end,
                capture = function(spec)
                    capture_calls[#capture_calls + 1] = spec.argv
                    local probe_file = find_arg_after(spec.argv, '--file')
                    if probe_file then
                        probe_paths[#probe_paths + 1] = probe_file
                        assert.is_true(fs_fixture.exists(probe_file), '探针文件在 exec 期间必须已落盘')
                        local body = fs_fixture.slurp(probe_file)
                        assert.is_truthy(body and body:find('AUDIT_DONE', 1, true), '探针文件内容不完整')
                        probe_bodies[#probe_bodies + 1] = body
                        if exec_should_fail then
                            return 1, 'simulated editor exec failure'
                        end
                        return 0, 'Execution succeeded.'
                    end
                    for i, token in ipairs(spec.argv) do
                        if token == 'log' and spec.argv[i + 1] == 'grep' then
                            local tag_inner = spec.argv[i + 2]
                            grep_tags[#grep_tags + 1] = tag_inner
                            local tag = '[' .. tag_inner .. ']'
                            if grep_responder then
                                return 0, grep_responder(tag, tag_inner, #grep_tags)
                            end
                            return 0, build_grep_output(tag, BASE_SUMMARY)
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

        it('test_cli_run_uses_isolated_tmp_dir_cleans_probe_and_handles_modes', function()
            local root_dir = fs_fixture.temp_dir()
            finally(function()
                fs_fixture.rmrf(root_dir)
            end)
            -- 使用尚未创建的子目录，验证 ensure_dir 实际落盘在隔离目录而非仓库真实 tmp/
            local probe_dir = root_dir .. '/isolated_probes'
            local norm_prefix = fs_fixture.normalize(probe_dir) .. '/'

            -- 1. --help 不触发 CLI 调用也不创建探针文件
            assert.is_true(cli_audit.run({ '--help' }, { tmp_dir = probe_dir }))
            assert.same(0, #capture_calls)
            assert.same(0, #ensure_dir_calls)
            assert.is_false(fs_fixture.exists(probe_dir))

            -- 2. 正常执行：透传 --editor-instance，探针落盘在隔离目录并在执行后清理干净
            assert.is_true(cli_audit.run({ '--editor-instance', '19861' }, { tmp_dir = probe_dir }))
            assert.same(2, #capture_calls)
            assert.same('--editor-instance', capture_calls[1][2])
            assert.same('19861', capture_calls[1][3])
            assert.same(fs_fixture.normalize(probe_dir), fs_fixture.normalize(ensure_dir_calls[1]))
            assert.same(1, #probe_paths)
            assert.same(norm_prefix, fs_fixture.normalize(probe_paths[1]):sub(1, #norm_prefix))
            assert.is_false(fs_fixture.exists(probe_paths[1]))
            assert.same({}, fs_fixture.list_dir(probe_dir))

            -- 3. 报告违规时返回 false 且探针同样清理干净
            grep_responder = function(tag)
                return build_grep_output(
                    tag,
                    'proxy=17/0|terrain=16|vp=945/0/0|tp=290/0/0/0|decor=643/0/79|atmos=15/0/0/0|tmp=0'
                )
            end
            assert.is_false(cli_audit.run({}, { tmp_dir = probe_dir }))
            assert.same(2, #probe_paths)
            assert.same(norm_prefix, fs_fixture.normalize(probe_paths[2]):sub(1, #norm_prefix))
            assert.is_false(fs_fixture.exists(probe_paths[2]))
            assert.same({}, fs_fixture.list_dir(probe_dir))

            -- 4. editor-cli exec 异常退出时仍清理探针，不留临时文件
            exec_should_fail = true
            assert.has_error(function()
                cli_audit.fetch_from_editor('19861', { tmp_dir = probe_dir })
            end)
            assert.same(3, #probe_paths)
            assert.same(norm_prefix, fs_fixture.normalize(probe_paths[3]):sub(1, #norm_prefix))
            assert.is_false(fs_fixture.exists(probe_paths[3]))
            assert.same({}, fs_fixture.list_dir(probe_dir))
        end)

        it('test_fetch_from_editor_isolates_same_second_reentrant_calls', function()
            local root_dir = fs_fixture.temp_dir()
            local orig_time = os.time
            finally(function()
                os.time = orig_time
                fs_fixture.rmrf(root_dir)
            end)
            local probe_dir = root_dir .. '/reentrant_probes'
            local norm_prefix = fs_fixture.normalize(probe_dir) .. '/'

            -- 固定 os.time 模拟同一秒内连续两次调用，验证 tag 与探针路径互不冲突、结果互不污染
            os.time = function() return 1700000000 end
            grep_responder = function(tag, _, call_idx)
                local vp_total = call_idx == 1 and 945 or 946
                local sum = string.format(
                    'proxy=18/0|terrain=16|vp=%d/0/0|tp=290/0/0/0|decor=643/0/79|atmos=15/0/0/0|tmp=0',
                    vp_total
                )
                return build_grep_output(tag, sum)
            end

            local r1 = cli_audit.fetch_from_editor('19861', { tmp_dir = probe_dir })
            local r2 = cli_audit.fetch_from_editor('19861', { tmp_dir = probe_dir })

            assert.same(2, #probe_paths)
            assert.same(2, #grep_tags)
            assert.same(norm_prefix, fs_fixture.normalize(probe_paths[1]):sub(1, #norm_prefix))
            assert.same(norm_prefix, fs_fixture.normalize(probe_paths[2]):sub(1, #norm_prefix))
            assert.are_not.equal(fs_fixture.normalize(probe_paths[1]), fs_fixture.normalize(probe_paths[2]))
            assert.are_not.equal(grep_tags[1], grep_tags[2])
            assert.is_truthy(probe_bodies[1]:find(grep_tags[1], 1, true))
            assert.is_truthy(probe_bodies[2]:find(grep_tags[2], 1, true))
            assert.same(945, r1.visual_polish.total)
            assert.same(946, r2.visual_polish.total)
            assert.is_false(fs_fixture.exists(probe_paths[1]))
            assert.is_false(fs_fixture.exists(probe_paths[2]))
            assert.same({}, fs_fixture.list_dir(probe_dir))
        end)
    end)
end)
