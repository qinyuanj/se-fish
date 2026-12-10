-- #411 / #496 场景静态化与逻辑水域基线守卫：把「编辑态导出几何 + 独立逻辑水域真源 + 运行期只读锚点」锁进自动化检查。
-- 失败方式先列：
--   1. 导出只读几何表的 7 区 / 28 面边界墙 / 62 个区域标记点位漂移（场景写入漏项、误删或重复导出）；
--   2. 逻辑水域几何不变量破坏（空区、越出本区边界、SurfaceY 偏离 -0.25、全图两两重叠、安全落点落水或逃脱方向无效、07 火山岛首领巡航水域非法）；
--   3. 逻辑水域配置表文件头退回为“由导出器自动导出”，与视觉水体职责混淆；
--   4. 交互锚点从导出表缺失，运行期只能拿到 nil，交互静默失效；
--   5. 运行期交互点重新依赖场景单位（静态化后必然查不到，回归静默）；
--   6. 7 个钓鱼佬外观与锚点混用（锚点已静态化，客户端脉冲反馈会失去宿主）。
-- 口径：本守卫只读几何配置表做纯计算，不调用 ZoneMarkers.resolve_baked，避免污染其他用例的全局快照；
-- 活体场景边界墙与区域标记点位清点由 tools/export_scene_geometry.lua --check 另行守门。
local ZoneMarkers = require('common.rules.zone_markers')
local GameCfg = require('common.rules.game_cfg')
local SceneGeometry = require('common.cfg.scene_geometry')
local SceneWaterGeometry = require('common.cfg.scene_water_geometry')
local MathWaterJudge = require('common.rules.math_water_judge')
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

local PLAY_SURFACE_Y = -0.25
local SURFACE_TOL = 1e-4
local UNIT_VEC_TOL = 1e-4

local function is_finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

local function water_order(name, prefix)
    if type(name) ~= 'string' or name:sub(1, #prefix) ~= prefix then return nil end
    local suffix = name:sub(#prefix + 1)
    if suffix == '' then return 0 end
    return suffix:match('^%d+$') and tonumber(suffix) or nil
end

local function zone_bounds(zone)
    local b = zone and zone.boundary or nil
    if type(b) ~= 'table' or not (b.West and b.East and b.South and b.North) then
        return nil, '缺少区域边界墙: ' .. tostring(zone and zone.name)
    end
    local min_x, max_x, min_z, max_z = b.West.x, b.East.x, b.South.z, b.North.z
    if not (is_finite(min_x) and is_finite(max_x) and is_finite(min_z) and is_finite(max_z))
        or min_x >= max_x or min_z >= max_z then
        return nil, '区域边界方向非法: ' .. tostring(zone and zone.name)
    end
    return { MinX = min_x, MaxX = max_x, MinZ = min_z, MaxZ = max_z }
end

local function inside_bounds(bounds, x, z)
    return x > bounds.MinX and x < bounds.MaxX and z > bounds.MinZ and z < bounds.MaxZ
end

local function boxes_overlap(a, b)
    return math.abs(a.Center.x - b.Center.x) < (a.HalfX + b.HalfX)
        and math.abs(a.Center.z - b.Center.z) < (a.HalfZ + b.HalfZ)
end

local function clone_water_geometry(src)
    local copy = { schema_version = src.schema_version, zones = {} }
    for index, rows in ipairs(src.zones) do
        local list = {}
        for i, row in ipairs(rows) do
            list[i] = { row[1], row[2], row[3], row[4], row[5], row[6], row[7] }
        end
        copy.zones[index] = list
    end
    return copy
end

local function validate_water_invariants(scene_geom, water_geom)
    if type(scene_geom) ~= 'table' or type(scene_geom.zones) ~= 'table' or #scene_geom.zones ~= 7 then
        return false, '场景几何表钓鱼区数量必须为 7'
    end
    if type(water_geom) ~= 'table' or type(water_geom.zones) ~= 'table' or #water_geom.zones ~= 7 then
        return false, '逻辑水域几何表钓鱼区数量必须为 7'
    end

    local all_boxes = {}
    local seen_names = {}
    local cruise_water = nil

    for index = 1, #scene_geom.zones do
        local zone = scene_geom.zones[index]
        local bounds, bounds_err = zone_bounds(zone)
        if not bounds then return false, bounds_err end

        local rows = water_geom.zones[index]
        if type(rows) ~= 'table' or #rows == 0 then
            return false, '第 ' .. index .. ' 区逻辑水域为空'
        end

        local prefix = 'Z' .. index .. '_Water'
        local zone_waters = {}
        for _, row in ipairs(rows) do
            local name, x, y, z, sx, sy, sz = row[1], row[2], row[3], row[4], row[5], row[6], row[7]
            local order = water_order(name, prefix)
            if order == nil then
                return false, '逻辑水域命名非法: ' .. tostring(name)
            end
            if seen_names[name] then
                return false, '逻辑水域重名: ' .. name
            end
            seen_names[name] = true

            if not (is_finite(x) and is_finite(y) and is_finite(z)
                and is_finite(sx) and is_finite(sy) and is_finite(sz))
                or sx <= 0 or sy <= 0 or sz <= 0 then
                return false, '逻辑水域坐标或尺寸非法: ' .. name
            end

            if not inside_bounds(bounds, x, z) then
                return false, '逻辑水域越出本区边界: ' .. name
            end

            local surface_y = y + sy
            if math.abs(surface_y - PLAY_SURFACE_Y) > SURFACE_TOL then
                return false, '逻辑水域 SurfaceY 偏离玩法水面高度: ' .. name
            end

            local box = {
                Id = name,
                order = order,
                Center = { x = x, y = y, z = z },
                HalfX = sx / 2,
                HalfZ = sz / 2,
                SurfaceY = surface_y,
            }
            zone_waters[#zone_waters + 1] = box
            all_boxes[#all_boxes + 1] = box
        end

        table.sort(zone_waters, function(first, second) return first.order < second.order end)

        for _, box in ipairs(zone_waters) do
            local hit = MathWaterJudge.hit_zone(zone_waters, { x = box.Center.x, y = box.SurfaceY, z = box.Center.z })
            if not hit then
                return false, '逻辑水域中心在水面处无法命中: ' .. box.Id
            end
        end

        local safe_name = 'Z' .. index .. '_Safe'
        local safe_spot = zone.points and zone.points[safe_name] or nil
        if type(safe_spot) ~= 'table'
            or not (is_finite(safe_spot.x) and is_finite(safe_spot.y) and is_finite(safe_spot.z)) then
            return false, '缺少安全落点: ' .. safe_name
        end
        if MathWaterJudge.hit_zone(zone_waters, safe_spot) ~= nil
            or MathWaterJudge.hit_zone(zone_waters, { x = safe_spot.x, y = PLAY_SURFACE_Y, z = safe_spot.z }) ~= nil then
            return false, '安全落点落入逻辑水域: ' .. safe_name
        end
        local dx, dz = MathWaterJudge.toward(zone_waters, safe_spot)
        if not (is_finite(dx) and is_finite(dz)) then
            return false, '安全落点逃脱寻水方向无效: ' .. safe_name
        end
        local norm = math.sqrt(dx * dx + dz * dz)
        if math.abs(norm - 1) > UNIT_VEC_TOL then
            return false, '安全落点逃脱寻水方向非单位向量: ' .. safe_name
        end

        if index == 7 then
            cruise_water = zone_waters[1]
            if not cruise_water
                or math.abs(cruise_water.SurfaceY - PLAY_SURFACE_Y) > SURFACE_TOL
                or not (is_finite(cruise_water.HalfX) and is_finite(cruise_water.HalfZ))
                or cruise_water.HalfX <= 0 or cruise_water.HalfZ <= 0 then
                return false, '07 火山岛首领巡航水域非法'
            end
        end
    end

    local checked = 0
    for i = 1, #all_boxes do
        for j = i + 1, #all_boxes do
            if boxes_overlap(all_boxes[i], all_boxes[j]) then
                return false, '逻辑水域重叠: ' .. all_boxes[i].Id .. ' / ' .. all_boxes[j].Id
            end
            checked = checked + 1
        end
    end

    return true, {
        total_waters = #all_boxes,
        checked_pairs = checked,
        cruise_water = cruise_water,
    }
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
        local ok, info_or_err = validate_water_invariants(SceneGeometry, SceneWaterGeometry)
        assert.is_true(ok, tostring(info_or_err))
        assert.is_true(info_or_err.total_waters > 0)
        assert.same(info_or_err.total_waters * (info_or_err.total_waters - 1) / 2, info_or_err.checked_pairs)
        assert.is_not_nil(info_or_err.cruise_water)
        assert.near(PLAY_SURFACE_Y, info_or_err.cruise_water.SurfaceY, SURFACE_TOL)
        assert.is_true(info_or_err.cruise_water.HalfX > 0 and info_or_err.cruise_water.HalfZ > 0)
    end)

    it('test_water_zone_invariants_accept_variable_counts_and_reject_violations', function()
        -- 1. 增删水域块数（非 189 块）只要满足全部几何不变量即应放行
        local trimmed = clone_water_geometry(SceneWaterGeometry)
        table.remove(trimmed.zones[1])
        local ok_trim, trim_info = validate_water_invariants(SceneGeometry, trimmed)
        assert.is_true(ok_trim, tostring(trim_info))
        assert.is_true(trim_info.total_waters > 0)

        -- 2. 任一钓鱼区逻辑水域为空 -> 阻断
        local empty_zone = clone_water_geometry(SceneWaterGeometry)
        empty_zone.zones[4] = {}
        local ok_empty, err_empty = validate_water_invariants(SceneGeometry, empty_zone)
        assert.is_false(ok_empty)
        assert.is_not_nil(tostring(err_empty):find('为空', 1, true))

        -- 3. 逻辑水域越出所属钓鱼区边界 -> 阻断
        local oob = clone_water_geometry(SceneWaterGeometry)
        oob.zones[1][1][2] = 99999
        local ok_oob, err_oob = validate_water_invariants(SceneGeometry, oob)
        assert.is_false(ok_oob)
        assert.is_not_nil(tostring(err_oob):find('越出本区边界', 1, true))

        -- 4. SurfaceY 偏离 -0.25 -> 阻断
        local bad_y = clone_water_geometry(SceneWaterGeometry)
        bad_y.zones[2][1][3] = -0.5
        local ok_y, err_y = validate_water_invariants(SceneGeometry, bad_y)
        assert.is_false(ok_y)
        assert.is_not_nil(tostring(err_y):find('SurfaceY', 1, true))

        -- 5. 逻辑水域重叠 -> 阻断
        local overlap = clone_water_geometry(SceneWaterGeometry)
        local dup_row = overlap.zones[1][1]
        overlap.zones[1][#overlap.zones[1] + 1] = {
            'Z1_Water999', dup_row[2], dup_row[3], dup_row[4], dup_row[5], dup_row[6], dup_row[7],
        }
        local ok_ov, err_ov = validate_water_invariants(SceneGeometry, overlap)
        assert.is_false(ok_ov)
        assert.is_not_nil(tostring(err_ov):find('重叠', 1, true))

        -- 6. 安全落点落入逻辑水域 -> 阻断
        local wet_safe = clone_water_geometry(SceneWaterGeometry)
        local z1_safe = SceneGeometry.zones[1].points.Z1_Safe
        wet_safe.zones[1] = {
            { 'Z1_Water1', z1_safe.x, -1.25, z1_safe.z, 4, 1, 4 },
        }
        local ok_safe, err_safe = validate_water_invariants(SceneGeometry, wet_safe)
        assert.is_false(ok_safe)
        assert.is_not_nil(tostring(err_safe):find('安全落点', 1, true))

        -- 7. 07 火山岛首领巡航水域尺寸非法 -> 阻断
        local bad_cruise = clone_water_geometry(SceneWaterGeometry)
        bad_cruise.zones[7][1][5] = 0
        local ok_cruise, err_cruise = validate_water_invariants(SceneGeometry, bad_cruise)
        assert.is_false(ok_cruise)
        assert.is_not_nil(tostring(err_cruise):find('尺寸', 1, true))

        -- 8. 逻辑水域重名 -> 阻断
        local dup_name = clone_water_geometry(SceneWaterGeometry)
        dup_name.zones[1][2][1] = dup_name.zones[1][1][1]
        local ok_dup, err_dup = validate_water_invariants(SceneGeometry, dup_name)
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
