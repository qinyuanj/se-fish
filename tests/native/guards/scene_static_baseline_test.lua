-- #411 / #496 场景静态化与逻辑水域基线守卫：把「编辑态导出几何 + 独立逻辑水域真源 + 运行期只读锚点」锁进自动化检查。
-- 失败方式先列：
--   1. 导出只读几何表的 7 区 / 28 面边界墙 / 62 个区域标记点位漂移（场景写入漏项、误删或重复导出）；
--   2. 逻辑水域几何不变量破坏（空区、越出本区边界、SurfaceY 偏离 -0.25、全图两两重叠、安全落点落水或逃脱方向无效、07 火山岛首领巡航水域非法）；
--   3. 逻辑水域配置表文件头退回为“由导出器自动导出”，与视觉水体职责混淆；
--   4. 交互锚点从导出表缺失，运行期只能拿到 nil，交互静默失效；
--   5. 运行期交互点重新依赖场景单位（静态化后必然查不到，回归静默）；
--   6. 7 个钓鱼佬外观与锚点混用（锚点已静态化，客户端脉冲反馈会失去宿主）。
-- 口径：ZoneMarkers.resolve_baked 为纯函数无全局副作用；逻辑水域几何不变量统一经
-- tests/support/water_zone_invariants.lua 校验，消除跨测试文件的重复实现；
-- 活体场景边界墙与区域标记点位清点由 tools/export_scene_geometry.lua --check 另行守门。
local ZoneMarkers = require('common.rules.zone_markers')
local GameCfg = require('common.rules.game_cfg')
local SceneGeometry = require('common.cfg.scene_geometry')
local SceneWaterGeometry = require('common.cfg.scene_water_geometry')
local WaterZoneInvariants = require('tests.support.water_zone_invariants')
local LuaSourceStrip = require('tests.support.lua_source_strip')

local function read_source(path)
    local handle = assert(io.open(path, 'rb'))
    local text = handle:read('*a')
    handle:close()
    return text
end

local function count_points(zones)
    local counts = {}
    for _, zone in ipairs(zones) do
        for name in pairs(zone.points) do
            local kind = name:match('^Z%d+_([%a]+)%d*$') or 'other'
            counts[kind] = (counts[kind] or 0) + 1
        end
    end
    return counts
end

describe('scene_static_baseline (#411)', function()
    it('test_water_geometry_header_declares_independent_source_of_truth', function()
        local src = read_source('common/cfg/scene_water_geometry.lua')
        local header = src:match('^(.-)\nreturn%s*{') or ''
        assert.is_nil(header:find('tools/export_scene_geometry.lua', 1, true),
            '逻辑水域配置表文件头不得再声明由 export_scene_geometry 导出')
        assert.is_not_nil(header:find('独立', 1, true) and header:find('真源', 1, true),
            '逻辑水域配置表文件头须明确仓库内独立真源定位')
        assert.is_not_nil(header:find('不从编辑器场景导出', 1, true),
            '逻辑水域配置表文件头须明确不从编辑器场景导出')
        assert.is_not_nil(header:find('视觉水体', 1, true),
            '逻辑水域配置表文件头须明确与视觉水体职责分离')
        assert.is_not_nil(header:find('scene_static_baseline_test.lua', 1, true),
            '逻辑水域配置表文件头须注明几何不变量守卫约束')
    end)

    it('test_baked_geometry_keeps_7_zones_28_walls_62_markers_and_non_empty_waters', function()
        assert.same(7, #SceneGeometry.zones)

        local walls = 0
        for _, zone in ipairs(SceneGeometry.zones) do
            for _, side in ipairs({ 'West', 'East', 'South', 'North' }) do
                local wall = zone.boundary[side]
                assert.is_not_nil(wall, '缺少边界墙: ' .. zone.name .. '/' .. side)
                assert.is_true(wall.sx > 0 and wall.sy > 0 and wall.sz > 0)
                walls = walls + 1
            end
        end
        assert.same(28, walls)

        local points = count_points(SceneGeometry.zones)
        assert.same(7, points.Safe)
        assert.same(6, points.FerryOut)
        assert.same(6, points.FerryReturn)
        assert.same(7, points.Lottery)
        assert.same(5, points.Grill)
        assert.same(17, points.Bait)
        assert.same(7, points.Shop)
        assert.same(7, points.Fisherman)
        assert.same(62, points.Safe + points.FerryOut + points.FerryReturn
            + points.Lottery + points.Grill + points.Bait + points.Shop + points.Fisherman)

        assert.same(7, #SceneWaterGeometry.zones)
        for index = 1, #SceneGeometry.zones do
            local rows = SceneWaterGeometry.zones[index]
            assert.is_table(rows, '第 ' .. index .. ' 区逻辑水域缺失')
            assert.is_true(#rows > 0, '第 ' .. index .. ' 区逻辑水域不能为空')
        end
    end)

    it('test_all_water_zones_satisfy_geometry_invariants', function()
        local ok, info_or_err = WaterZoneInvariants.validate_tables(SceneGeometry, SceneWaterGeometry, GameCfg)
        assert.is_true(ok, tostring(info_or_err))
        assert.is_true(info_or_err.total_waters > 0)
        assert.same(info_or_err.total_waters * (info_or_err.total_waters - 1) / 2, info_or_err.checked_pairs)
        assert.is_not_nil(info_or_err.cruise_water)
        assert.near(WaterZoneInvariants.PLAY_SURFACE_Y, info_or_err.cruise_water.SurfaceY, WaterZoneInvariants.SURFACE_TOL)
        assert.is_true(info_or_err.cruise_water.HalfX > 0 and info_or_err.cruise_water.HalfZ > 0)
    end)

    it('test_water_zone_invariants_accept_variable_counts_and_reject_violations', function()
        -- 1. 增删水域块数（非 189 块）只要满足全部几何不变量即应放行
        local trimmed = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        table.remove(trimmed.zones[1])
        local ok_trim, trim_info = WaterZoneInvariants.validate_tables(SceneGeometry, trimmed, GameCfg)
        assert.is_true(ok_trim, tostring(trim_info))
        assert.is_true(trim_info.total_waters > 0)

        -- 2. 任一钓鱼区逻辑水域为空 -> 阻断
        local empty_zone = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        empty_zone.zones[4] = {}
        local ok_empty, err_empty = WaterZoneInvariants.validate_tables(SceneGeometry, empty_zone, GameCfg)
        assert.is_false(ok_empty)
        assert.is_not_nil(tostring(err_empty):find('为空', 1, true))

        -- 3. 逻辑水域中心越出所属钓鱼区边界 -> 阻断
        local oob = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        oob.zones[1][1][2] = 99999
        local ok_oob, err_oob = WaterZoneInvariants.validate_tables(SceneGeometry, oob, GameCfg)
        assert.is_false(ok_oob)
        assert.is_not_nil(tostring(err_oob):find('越出本区边界', 1, true))

        -- 3b. 逻辑水域中心在边界内但半宽/半深越出所属钓鱼区边界 -> 阻断
        local z1_bounds = SceneGeometry.zones[1].boundary
        local oob_half_x = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        local row1 = oob_half_x.zones[1][1]
        oob_half_x.zones[1] = {
            { row1[1], z1_bounds.West.x + 2, row1[3], row1[4], 10, row1[6], row1[7] },
        }
        local ok_hx, err_hx = WaterZoneInvariants.validate_tables(SceneGeometry, oob_half_x, GameCfg)
        assert.is_false(ok_hx)
        assert.is_not_nil(tostring(err_hx):find('越出本区边界', 1, true))

        local oob_half_z = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        local row2 = oob_half_z.zones[1][1]
        oob_half_z.zones[1] = {
            { row2[1], row2[2], row2[3], z1_bounds.North.z - 2, row2[5], row2[6], 10 },
        }
        local ok_hz, err_hz = WaterZoneInvariants.validate_tables(SceneGeometry, oob_half_z, GameCfg)
        assert.is_false(ok_hz)
        assert.is_not_nil(tostring(err_hz):find('越出本区边界', 1, true))

        -- 4. SurfaceY 偏离 -0.25 -> 阻断
        local bad_y = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        bad_y.zones[2][1][3] = -0.5
        local ok_y, err_y = WaterZoneInvariants.validate_tables(SceneGeometry, bad_y, GameCfg)
        assert.is_false(ok_y)
        assert.is_not_nil(tostring(err_y):find('SurfaceY', 1, true))

        -- 5. 逻辑水域重叠 -> 阻断
        local overlap = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        local dup_row = overlap.zones[1][1]
        overlap.zones[1][#overlap.zones[1] + 1] = {
            'Z1_Water999', dup_row[2], dup_row[3], dup_row[4], dup_row[5], dup_row[6], dup_row[7],
        }
        local ok_ov, err_ov = WaterZoneInvariants.validate_tables(SceneGeometry, overlap, GameCfg)
        assert.is_false(ok_ov)
        assert.is_not_nil(tostring(err_ov):find('重叠', 1, true))

        -- 6. 安全落点落入本区逻辑水域 -> 阻断
        local wet_safe = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        local z1_safe = SceneGeometry.zones[1].points.Z1_Safe
        wet_safe.zones[1] = {
            { 'Z1_Water1', z1_safe.x, -1.25, z1_safe.z, 4, 1, 4 },
        }
        local ok_safe, err_safe = WaterZoneInvariants.validate_tables(SceneGeometry, wet_safe, GameCfg)
        assert.is_false(ok_safe)
        assert.is_not_nil(tostring(err_safe):find('安全落点', 1, true))

        -- 6b. 安全落点落入邻区（全图其他区）逻辑水域 -> 阻断
        local cross_zone_snap = ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, SceneWaterGeometry)
        cross_zone_snap.Waters[#cross_zone_snap.Waters + 1] = {
            Id = 'shrimp_water.spill',
            ZoneId = GameCfg.Zones[2].Id,
            entity_name = 'Z2_WaterSpill',
            Center = { x = z1_safe.x, y = -1.25, z = z1_safe.z },
            HalfX = 2,
            HalfZ = 2,
            SurfaceY = WaterZoneInvariants.PLAY_SURFACE_Y,
        }
        local ok_cross_safe, err_cross_safe = WaterZoneInvariants.validate_snapshot(cross_zone_snap, GameCfg)
        assert.is_false(ok_cross_safe)
        assert.is_not_nil(tostring(err_cross_safe):find('安全落点', 1, true))

        -- 7. 07 火山岛首领巡航水域尺寸非法与绑定缺失/错绑 -> 阻断
        local bad_cruise_size = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        bad_cruise_size.zones[7][1][5] = 0
        local ok_cruise_size, err_cruise_size = WaterZoneInvariants.validate_tables(SceneGeometry, bad_cruise_size, GameCfg)
        assert.is_false(ok_cruise_size)
        assert.is_not_nil(tostring(err_cruise_size):find('尺寸', 1, true))

        local missing_cruise_snap = ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, SceneWaterGeometry)
        missing_cruise_snap.Zones[GameCfg.Zones[7].Id].cruise_water = nil
        local ok_no_cruise, err_no_cruise = WaterZoneInvariants.validate_snapshot(missing_cruise_snap, GameCfg)
        assert.is_false(ok_no_cruise)
        assert.is_not_nil(tostring(err_no_cruise):find('07 火山岛首领巡航水域非法', 1, true))

        local wrong_cruise_snap = ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, SceneWaterGeometry)
        wrong_cruise_snap.Zones[GameCfg.Zones[7].Id].cruise_water = wrong_cruise_snap.Zones[GameCfg.Zones[1].Id].Waters[1]
        local ok_wrong_cruise, err_wrong_cruise = WaterZoneInvariants.validate_snapshot(wrong_cruise_snap, GameCfg)
        assert.is_false(ok_wrong_cruise)
        assert.is_not_nil(tostring(err_wrong_cruise):find('07 火山岛首领巡航水域非法', 1, true))

        -- 8. 逻辑水域重名 -> 阻断
        local dup_name = WaterZoneInvariants.clone_water_geometry(SceneWaterGeometry)
        dup_name.zones[1][2][1] = dup_name.zones[1][1][1]
        local ok_dup, err_dup = WaterZoneInvariants.validate_tables(SceneGeometry, dup_name, GameCfg)
        assert.is_false(ok_dup)
        assert.is_not_nil(tostring(err_dup):find('重名', 1, true))
    end)

    it('test_every_contract_anchor_is_present_in_baked_geometry', function()
        for _, entry in ipairs(ZoneMarkers.contract(GameCfg)) do
            if entry.role ~= 'Boundary' then
                local zone = SceneGeometry.zones[entry.zone_index]
                local position = zone and zone.points[entry.Name]
                assert.is_not_nil(position, '导出几何缺少契约标记: ' .. entry.Name)
                assert.is_number(position.x)
                assert.is_number(position.y)
                assert.is_number(position.z)
            end
        end
        for index, route in ipairs(GameCfg.Ferry.Routes) do
            assert.is_not_nil(SceneGeometry.zones[index].points[route.Outbound.AnchorName])
            assert.is_not_nil(SceneGeometry.zones[index + 1].points[route.Return.AnchorName])
        end
    end)

    it('test_interaction_points_resolve_from_anchor_snapshot_only', function()
        local InteractionPoints = require('server.host.interaction_points')
        local saved = InteractionPoints.zone_snapshot
        local ok, err = pcall(function()
            InteractionPoints.zone_snapshot = { AnchorPositions = { Z1_Shop = { x = 12, y = 3, z = 4 } } }
            local anchor = InteractionPoints:find_anchor('Z1_Shop')
            assert.is_not_nil(anchor)
            assert.same('Z1_Shop', anchor.Name)
            assert.same(12, anchor.Position.x)
            assert.same(4, anchor.Position.z)
            assert.is_nil(InteractionPoints:find_anchor('TGUnitShop'))
        end)
        InteractionPoints.zone_snapshot = saved
        assert.is_true(ok, tostring(err))

        -- 7 个钓鱼佬外观与锚点分离：模型名齐全、锚点来自导出表（模型保持非静态，见 #407）。
        assert.same(7, #GameCfg.Interact.Fishermen)
        for _, npc in ipairs(GameCfg.Interact.Fishermen) do
            assert.is_not_nil(npc.ModelName)
            assert.is_true(npc.ModelName ~= npc.AnchorNames[1])
        end
    end)

    it('test_runtime_anchor_consumers_do_not_search_scene_units', function()
        for _, path in ipairs({
            'server/host/interaction_points.lua',
            'server/gameplay/player/grill_rules.lua',
        }) do
            local code = LuaSourceStrip.strip_comments_and_strings(read_source(path))
            assert.is_nil(code:match('FindFirstChild%s*%('),
                '交互判定不得再按名查场景单位（静态化后查不到）: ' .. path)
        end

        -- client/main.lua 白名单：严禁调用阻塞 wait_for_child，也不再直接按名查场景；
        -- 非静态钓鱼佬外观只在喂食成功时经场景在场边界 find_scene_unit 按需查询（流式守卫另锁台账）。
        local client_code = LuaSourceStrip.strip_comments_and_strings(read_source('client/main.lua'))
        assert.is_not_nil(client_code:match('ZoneMarkers%.resolve_baked%s*%('))
        assert.is_not_nil(client_code:match('ZoneMarkers%.anchor_position_of%s*%('))
        assert.is_nil(client_code:match('wait_for_child%s*%('),
            'client/main.lua 不得调用阻塞 wait_for_child（避免 HUD 初始化串行阻塞）')
        assert.is_nil(client_code:match('FindFirstChild%s*%('),
            'client/main.lua 不得直接按名查场景，须经 client/host/scene_presence.lua')
        assert.is_not_nil(client_code:match('find_scene_unit%s*%(%s*npc%.ModelName%s*%)'))

        -- 全部 5 类客户端交互视图均接入跨设施互斥仲裁器（#410）。
        for _, view_path in ipairs({
            'client/views/shop.lua',
            'client/views/fisherman.lua',
            'client/views/grill.lua',
            'client/views/ferry.lua',
            'client/views/lottery/interaction.lua',
        }) do
            local view_code = LuaSourceStrip.strip_comments_and_strings(read_source(view_path))
            assert.is_not_nil(view_code:match('interact_arbiter') and view_code:match(':is_exclusive%s*%('),
                '交互视图缺少跨设施互斥校验: ' .. view_path)
        end
    end)

    it('test_legacy_six_anchor_names_never_reenter_production_code', function()
        local seam = require('tools.seam')
        local roots = { 'client', 'common', 'server' }
        local legacy = {
            'TGUnitShop', 'TGUnitShopShrimp',
            'TGUnitFish', 'TGUnitFishShrimp',
            'FerryBoat',
        }
        local violations = {}
        for _, root in ipairs(roots) do
            for _, rel_path in ipairs(seam.list_files(root)) do
                local full = root .. '/' .. rel_path
                if full:match('%.lua$') and not full:find('/packages/', 1, true) then
                    local src = read_source(full)
                    for _, old_name in ipairs(legacy) do
                        if src:find(old_name, 1, true) then
                            violations[#violations + 1] = full .. ' 包含旧锚点名 ' .. old_name
                        end
                    end
                    for pos in src:gmatch('()FerryReturn') do
                        local prev = pos > 1 and src:sub(pos - 1, pos - 1) or ''
                        local after = src:sub(pos, math.min(#src, pos + 40))
                        -- 排除 Z2_FerryReturn..Z7_FerryReturn 及 zone_markers 契约角色声明 'FerryReturn', route.Return
                        if prev ~= '_' and not (full == 'common/rules/zone_markers.lua' and after:find("FerryReturn', route.Return", 1, true)) then
                            violations[#violations + 1] = full .. ' 包含独立旧锚点名 FerryReturn'
                            break
                        end
                    end
                end
            end
        end
        assert.same({}, violations)
    end)
end)
