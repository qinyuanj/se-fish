-- #406 / #498 只读几何导出器契约与 ZoneMarkers.resolve_baked 单测
local Exporter = require('tools.export_scene_geometry')
local ZoneMarkers = require('common.rules.zone_markers')
local GameCfg = require('common.rules.game_cfg')
local SceneGeometry = require('common.cfg.scene_geometry')
local MathWaterJudge = require('common.rules.math_water_judge')

local function read_file(path)
    local f = assert(io.open(path, 'rb'))
    local text = f:read('*a')
    f:close()
    return text
end

local function clone_raw_from_baked()
    local raw = { zone_counts = {}, items = {} }
    for index, z in ipairs(SceneGeometry.zones) do
        raw.zone_counts[z.name] = 1
        local prefix = 'Z' .. index .. '_'
        for side, w in pairs(z.boundary) do
            raw.items[#raw.items + 1] = {
                zone = z.name,
                name = prefix .. 'Boundary' .. side,
                pos = { x = w.x, y = w.y, z = w.z },
                size = { x = w.sx, y = w.sy, z = w.sz },
            }
        end
        for pname, p in pairs(z.points) do
            raw.items[#raw.items + 1] = {
                zone = z.name,
                name = pname,
                pos = { x = p.x, y = p.y, z = p.z },
                size = { x = 1, y = 1, z = 1 },
            }
        end
    end
    return raw
end

describe('scene_geometry_export (#406 / #498)', function()
    it('test_baked_geometry_resolves_all_7_zones_waters_17_baits_and_anchors', function()
        local snapshot = ZoneMarkers.resolve_baked(GameCfg)
        assert.is_true(snapshot.ready)
        assert.is_true(#snapshot.Waters > 0)
        for _, zone in ipairs(GameCfg.Zones) do
            local scene = snapshot.Zones[zone.Id]
            assert.is_not_nil(scene)
            assert.is_true(#scene.Waters > 0)
        end
        assert.same(17, #snapshot.BaitSpots)
        assert.same(6, #snapshot.ferry_routes)
        assert.is_not_nil(ZoneMarkers.anchor_position_of(snapshot, 'Z1_Shop'))
        assert.is_not_nil(ZoneMarkers.anchor_position_of(snapshot, 'Z2_Fisherman'))
        assert.is_not_nil(ZoneMarkers.anchor_position_of(snapshot, 'Z1_FerryOut'))
        assert.is_not_nil(ZoneMarkers.anchor_position_of(snapshot, 'Z2_FerryReturn'))
        assert.is_nil(ZoneMarkers.anchor_position_of(snapshot, 'TGUnitShop'))
        assert.is_nil(ZoneMarkers.anchor_position_of(snapshot, 'FerryBoat'))
    end)

    it('test_exporter_rejects_missing_duplicate_oob_illegal_size_and_boundary_orientation', function()
        -- 1. 缺标记阻断
        local missing = clone_raw_from_baked()
        for i, item in ipairs(missing.items) do
            if item.name == 'Z1_Shop' then table.remove(missing.items, i) break end
        end
        assert.error_matches(function() Exporter.validate_and_build(missing, GameCfg) end, '区域标记缺失: Z1_Shop', nil, true)

        -- 2. 重名阻断
        local dup = clone_raw_from_baked()
        dup.items[#dup.items + 1] = {
            zone = '01 鱼塘', name = 'Z1_Safe',
            pos = { x = -616, y = 1, z = 68 }, size = { x = 1, y = 1, z = 1 },
        }
        assert.error_matches(function() Exporter.validate_and_build(dup, GameCfg) end, '区域标记重名: Z1_Safe', nil, true)

        -- 3. 越出本区边界阻断
        local oob = clone_raw_from_baked()
        for _, item in ipairs(oob.items) do
            if item.name == 'Z1_Lottery' then item.pos.x = 9999 break end
        end
        assert.error_matches(function() Exporter.validate_and_build(oob, GameCfg) end, '区域标记越出本区边界', nil, true)

        -- 4. 非法尺寸阻断
        local bad_size = clone_raw_from_baked()
        for _, item in ipairs(bad_size.items) do
            if item.name == 'Z1_BoundaryWest' then item.size.x = 0 break end
        end
        assert.error_matches(function() Exporter.validate_and_build(bad_size, GameCfg) end, '区域标记尺寸非法', nil, true)

        -- 5. 边界方向非法阻断（西墙 x >= 东墙 x）
        local bad_dir = clone_raw_from_baked()
        for _, item in ipairs(bad_dir.items) do
            if item.name == 'Z1_BoundaryWest' then item.pos.x = -500 break end
        end
        assert.error_matches(function() Exporter.validate_and_build(bad_dir, GameCfg) end, '区域边界方向非法: 01 鱼塘', nil, true)

        -- 6. 边界墙朝向非法阻断（西/东墙须 sz > sx，南/北墙须 sx > sz）
        local bad_orient_west = clone_raw_from_baked()
        for _, item in ipairs(bad_orient_west.items) do
            if item.name == 'Z1_BoundaryWest' then
                item.size.x, item.size.z = item.size.z, item.size.x
                break
            end
        end
        assert.error_matches(function() Exporter.validate_and_build(bad_orient_west, GameCfg) end, '区域边界墙朝向非法: 01 鱼塘', nil, true)

        local bad_orient_south = clone_raw_from_baked()
        for _, item in ipairs(bad_orient_south.items) do
            if item.name == 'Z2_BoundarySouth' then
                item.size.x, item.size.z = item.size.z, item.size.x
                break
            end
        end
        assert.error_matches(function() Exporter.validate_and_build(bad_orient_south, GameCfg) end, '区域边界墙朝向非法: 02 虾池', nil, true)
    end)

    it('test_exporter_rejects_retired_water_and_trigger_unit_regression', function()
        -- 1. 带编号后缀的 Z*_Water* 阻断
        local with_water_num = clone_raw_from_baked()
        with_water_num.items[#with_water_num.items + 1] = {
            zone = '01 鱼塘', name = 'Z1_Water1',
            pos = { x = -616, y = -1.25, z = 68 }, size = { x = 10, y = 1, z = 10 },
        }
        assert.error_matches(function() Exporter.validate_and_build(with_water_num, GameCfg) end,
            '发现已退役的Z*_Water*回流: 01 鱼塘/Z1_Water1', nil, true)

        -- 2. 无编号后缀的 Z<n>_Water 阻断
        local with_water_bare = clone_raw_from_baked()
        with_water_bare.items[#with_water_bare.items + 1] = {
            zone = '03 蟹湖', name = 'Z3_Water',
            pos = { x = 96, y = -1.25, z = 90 }, size = { x = 10, y = 1, z = 10 },
        }
        assert.error_matches(function() Exporter.validate_and_build(with_water_bare, GameCfg) end,
            '发现已退役的Z*_Water*回流: 03 蟹湖/Z3_Water', nil, true)

        -- 3. 落在钓鱼区外的残留 Z*_Water* 同样阻断
        local with_water_outside = clone_raw_from_baked()
        with_water_outside.items[#with_water_outside.items + 1] = {
            zone = '-', name = 'Z5_Water22',
            pos = { x = -124, y = -1.25, z = 500 }, size = { x = 10, y = 1, z = 10 },
        }
        assert.error_matches(function() Exporter.validate_and_build(with_water_outside, GameCfg) end,
            '发现已退役的Z*_Water*回流: -/Z5_Water22', nil, true)

        -- 4. 已退役 TriggerUnit 回流阻断（与编辑态同口径）
        local with_trigger = clone_raw_from_baked()
        with_trigger.items[#with_trigger.items + 1] = {
            zone = '01 鱼塘', name = 'Z1_OldTrigger', unit_kind = 'TriggerUnit',
            pos = { x = -616, y = 1, z = 68 }, size = { x = 1, y = 1, z = 1 },
        }
        assert.error_matches(function() Exporter.validate_and_build(with_trigger, GameCfg) end,
            '发现已退役的TriggerUnit回流: 01 鱼塘/Z1_OldTrigger', nil, true)

        -- 5. 非 Z<n>_Water<m?> 命名的无关节点（如瀑布装饰）不误报
        local with_decor = clone_raw_from_baked()
        with_decor.items[#with_decor.items + 1] = {
            zone = '01 鱼塘', name = 'Z1_Waterfall',
            pos = { x = -616, y = 1, z = 68 }, size = { x = 1, y = 1, z = 1 },
        }
        local baked = Exporter.validate_and_build(with_decor, GameCfg)
        assert.same(7, #baked.zones)
    end)

    it('test_baked_waters_support_math_judge_toward_water_and_z7_cruise_water (#409)', function()
        local snapshot = ZoneMarkers.resolve_baked(GameCfg)
        -- 全图逻辑水域中心全命中，SurfaceY 均对齐 -0.25
        assert.is_true(#snapshot.Waters > 0)
        for _, w in ipairs(snapshot.Waters) do
            assert.near(-0.25, w.SurfaceY, 1e-4)
            local hit = MathWaterJudge.hit_zone(snapshot.Waters, { x = w.Center.x, y = w.SurfaceY, z = w.Center.z })
            assert.same(w.Id, hit and hit.Id)
        end
        -- 7 个钓鱼区 SafeSpot 均在岸上，towardWater 均返回合法单位方向向量
        for _, zone in ipairs(GameCfg.Zones) do
            local scene = snapshot.Zones[zone.Id]
            local sp = scene.SafeSpot
            assert.is_nil(MathWaterJudge.hit_zone(scene.Waters, { x = sp.x, y = sp.y, z = sp.z }))
            local dx, dz = MathWaterJudge.toward(scene.Waters, sp)
            assert.is_not_nil(dx)
            assert.is_not_nil(dz)
            assert.near(1, math.sqrt(dx * dx + dz * dz), 1e-4)
        end
        -- 07 火山岛 cruise_water 就绪且合法
        local z7 = snapshot.Zones[GameCfg.Zones[7].Id]
        assert.is_not_nil(z7.cruise_water)
        assert.near(-0.25, z7.cruise_water.SurfaceY, 1e-4)
        assert.is_true(z7.cruise_water.HalfX > 0 and z7.cruise_water.HalfZ > 0)
    end)

    it('test_exporter_validates_and_renders_geometry_without_water_markers', function()
        assert.is_nil(Exporter.WATER_OUT)
        assert.is_nil(Exporter.render_water_lua)

        local baked = Exporter.validate_and_build(clone_raw_from_baked(), GameCfg)
        assert.same(7, #baked.zones)
        assert.is_nil(baked.waters)

        local g1 = Exporter.render_geometry_lua(baked)
        local g2 = Exporter.render_geometry_lua(baked)
        assert.same(g1, g2)
        assert.same(read_file(Exporter.GEOMETRY_OUT), g1)
    end)

    it('test_editor_probe_collects_clean_scene_and_blocks_retired_entities', function()
        local function make_unit(name, parent, pos, size)
            return {
                Name = name,
                Parent = parent,
                GetParent = function() return parent end,
                GetProperty = function(_, key)
                    if key == 'Name' then return name end
                    if key == 'Position' then return pos and { X = pos.x, Y = pos.y, Z = pos.z } or nil end
                    if key == 'Size' then return size and { X = size.x, Y = size.y, Z = size.z } or nil end
                    return nil
                end,
            }
        end

        local function build_mock_world(extra)
            local world_root = make_unit('World', nil)
            local folders = {}
            local world_units = {}
            local trigger_units = {}
            local water_units = {
                make_unit('全局大洋_东南', make_unit('区间海面', world_root)),
            }
            local zone_folders = {}
            for index, z in ipairs(SceneGeometry.zones) do
                local zf = make_unit(z.name, world_root)
                folders[#folders + 1] = zf
                zone_folders[z.name] = zf
                local decor = make_unit('装饰', zf)
                water_units[#water_units + 1] = make_unit('深水', decor)
                local prefix = 'Z' .. index .. '_'
                for side, w in pairs(z.boundary) do
                    world_units[#world_units + 1] = make_unit(
                        prefix .. 'Boundary' .. side, zf,
                        { x = w.x, y = w.y, z = w.z },
                        { x = w.sx, y = w.sy, z = w.sz }
                    )
                end
                for pname, p in pairs(z.points) do
                    world_units[#world_units + 1] = make_unit(
                        pname, zf,
                        { x = p.x, y = p.y, z = p.z },
                        { x = 1, y = 1, z = 1 }
                    )
                end
            end
            if extra then
                extra(zone_folders, world_units, trigger_units, water_units, make_unit)
            end
            local by_kind = {
                Folder = folders,
                ModelUnit = {},
                WorldUnit = world_units,
                TriggerUnit = trigger_units,
                WaterUnit = water_units,
            }
            return {
                GetService = function(_, service)
                    assert.same('World', service)
                    return {
                        GetUnitsByUnitType = function(_, kind)
                            return by_kind[kind] or {}
                        end,
                    }
                end,
            }
        end

        local function run_probe(extra)
            local lines = {}
            local src = Exporter.build_editor_probe_lua('[TEST_PROBE]')
            local env = {
                editor = build_mock_world(extra),
                ipairs = ipairs,
                pairs = pairs,
                pcall = pcall,
                tostring = tostring,
                type = type,
                string = string,
                print = function(line) lines[#lines + 1] = line end,
            }
            local chunk = assert(load(src, 'editor_probe', 't', env))
            chunk()
            return lines
        end

        -- 1. 干净场景（含原生视觉水体 WaterUnit，不含 Z*_Water*）可完整采集并还原 scene_geometry.lua
        local clean_lines = run_probe()
        local raw = Exporter.parse_editor_lines(clean_lines)
        local baked = Exporter.validate_and_build(raw, GameCfg)
        assert.same(read_file(Exporter.GEOMETRY_OUT), Exporter.render_geometry_lua(baked))

        -- 2. 编辑态出现 WorldUnit 形式的 Z*_Water*（含无数字与有数字后缀）立即报错阻断
        local water_bare_lines = run_probe(function(zf, wu, _, _, mk)
            wu[#wu + 1] = mk('Z5_Water', zf['05 沙滩岛'], { x = -124, y = -1.25, z = 500 }, { x = 10, y = 1, z = 10 })
        end)
        assert.error_matches(function() Exporter.parse_editor_lines(water_bare_lines) end,
            '发现已退役的Z*_Water*回流: Z5_Water', nil, true)

        local water_num_lines = run_probe(function(zf, wu, _, _, mk)
            wu[#wu + 1] = mk('Z1_Water1', zf['01 鱼塘'], { x = -616, y = -1.25, z = 68 }, { x = 10, y = 1, z = 10 })
        end)
        assert.error_matches(function() Exporter.parse_editor_lines(water_num_lines) end,
            '发现已退役的Z*_Water*回流: Z1_Water1', nil, true)

        -- 3. 编辑态出现已退役 TriggerUnit 回流立即报错阻断
        local trigger_lines = run_probe(function(zf, _, tu, _, mk)
            tu[#tu + 1] = mk('Z1_Shop', zf['01 鱼塘'], { x = -604, y = 1, z = 52 }, { x = 1, y = 1, z = 1 })
        end)
        assert.error_matches(function() Exporter.parse_editor_lines(trigger_lines) end,
            '发现已退役的TriggerUnit回流: Z1_Shop', nil, true)

        -- 4. WaterUnit 意外被命名为 Z*_Water* 同样报错阻断
        local water_unit_lines = run_probe(function(zf, _, _, water_units, mk)
            water_units[#water_units + 1] = mk('Z2_Water3', zf['02 虾池'])
        end)
        assert.error_matches(function() Exporter.parse_editor_lines(water_unit_lines) end,
            '发现已退役的Z*_Water*回流: Z2_Water3', nil, true)
    end)

    it('test_cli_check_and_write_only_touch_scene_geometry_file', function()
        local current_geom = read_file(Exporter.GEOMETRY_OUT)

        -- 1. --check 同步通过：只读 scene_geometry.lua，不读不写 scene_water_geometry.lua
        local reads, writes, prints, exit_code = {}, {}, {}, nil
        local ok = Exporter.run({ '--check', '--editor-instance', '19861' }, {
            fetch_from_editor = function(inst)
                assert.same('19861', inst)
                return clone_raw_from_baked()
            end,
            read_file = function(path)
                reads[#reads + 1] = path
                return current_geom
            end,
            write_file = function(path, text)
                writes[#writes + 1] = { path = path, text = text }
            end,
            print = function(msg) prints[#prints + 1] = msg end,
            exit = function(code) exit_code = code end,
        })
        assert.is_true(ok)
        assert.same({ Exporter.GEOMETRY_OUT }, reads)
        assert.same({}, writes)
        assert.is_nil(exit_code)
        assert.is_truthy(prints[1] and prints[1]:find('7 区、28 面边界墙、62 个区域标记点位', 1, true))

        -- 2. --check 不同步：只读 scene_geometry.lua 并以退出码 1 退出，不写任何文件
        reads, writes, prints, exit_code = {}, {}, {}, nil
        ok = Exporter.run({ '--check' }, {
            fetch_from_editor = function() return clone_raw_from_baked() end,
            read_file = function(path)
                reads[#reads + 1] = path
                return '-- stale'
            end,
            write_file = function(path, text)
                writes[#writes + 1] = { path = path, text = text }
            end,
            print = function(msg) prints[#prints + 1] = msg end,
            exit = function(code) exit_code = code end,
        })
        assert.is_false(ok)
        assert.same({ Exporter.GEOMETRY_OUT }, reads)
        assert.same({}, writes)
        assert.same(1, exit_code)

        -- 3. 默认导出模式：只写 scene_geometry.lua，不触碰 scene_water_geometry.lua
        reads, writes, prints, exit_code = {}, {}, {}, nil
        ok = Exporter.run({}, {
            fetch_from_editor = function() return clone_raw_from_baked() end,
            read_file = function(path)
                reads[#reads + 1] = path
                return nil
            end,
            write_file = function(path, text)
                writes[#writes + 1] = { path = path, text = text }
            end,
            print = function(msg) prints[#prints + 1] = msg end,
            exit = function(code) exit_code = code end,
        })
        assert.is_true(ok)
        assert.same({}, reads)
        assert.same(1, #writes)
        assert.same(Exporter.GEOMETRY_OUT, writes[1].path)
        assert.same(current_geom, writes[1].text)
        assert.is_nil(exit_code)
        assert.is_truthy(prints[1] and prints[1]:find('7 区、28 面边界墙、62 个区域标记点位', 1, true))
        assert.is_nil(prints[1]:find('scene_water_geometry', 1, true))
    end)
end)
