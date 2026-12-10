-- 区域标记契约（common/zone_markers.lua 的 ZoneMarkers.contract）：编辑器里按这份清单摆锚点，
-- 解析期按同一批名字取位置，两边只靠它对齐，所以它必须跟着 GameCfg 的三张真源表走。
-- 失败方式：区域增减后契约漏掉某区的渔夫或商店锚点、产出 nil 名字；同一区域两个角色共用名字，
-- 场景寻址不确定；渡轮返程锚点挂错区号（返程锚点挂到出发岛）；契约不再读真源表而写死名字。
local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")
local SceneGeometry = require("common.cfg.scene_geometry")
local SceneWaterGeometry = require("common.cfg.scene_water_geometry")
local WaterZoneInvariants = require("tests.support.water_zone_invariants")

local function index_by_zone(entries)
    local by_zone = {}
    for _, entry in ipairs(entries) do
        local zone = by_zone[entry.zone_index] or {}
        by_zone[entry.zone_index] = zone
        zone[entry.role] = zone[entry.role] or {}
        table.insert(zone[entry.role], entry.Name)
    end
    return by_zone
end

describe("ZoneMarkers.contract 区域标记契约", function()
    it("每个区域的锚点跟着渔夫/商店/渡轮真源表走，且同区域名字不重复", function()
        local by_zone = index_by_zone(ZoneMarkers.contract(GameCfg))
        for index = 1, #GameCfg.Zones do
            local zone = assert(by_zone[index], "区域 " .. index .. " 没有契约条目")
            assert.same({ GameCfg.Interact.Fishermen[index].AnchorNames[1] }, zone.Fisherman)
            assert.same({ GameCfg.Shop.Stands[index].AnchorName }, zone.Shop)
            assert.same({ "Z" .. index .. "_Safe" }, zone.Safe)
            assert.same({ "Z" .. index .. "_Lottery" }, zone.Lottery)
            local sides = {}
            for _, side in ipairs({ "West", "East", "South", "North" }) do
                sides[#sides + 1] = "Z" .. index .. "_Boundary" .. side
            end
            assert.same(sides, zone.Boundary)
            local seen = {}
            for role, names in pairs(zone) do
                for _, name in ipairs(names) do
                    assert.is_nil(seen[name], "区域 " .. index .. " 的两个角色共用名字 " .. name)
                    seen[name] = role
                end
            end
        end
        for route_index, route in ipairs(GameCfg.Ferry.Routes) do
            assert.same({ route.Outbound.AnchorName }, by_zone[route_index].FerryOut)
            assert.same({ route.Return.AnchorName }, by_zone[route_index + 1].FerryReturn,
                "返程锚点必须挂在目的地岛（区号 " .. (route_index + 1) .. "）")
        end
    end)

    it("配置真源缺行时直接报错，不产出空名字", function()
        assert.has_error(function()
            ZoneMarkers.contract({
                Zones = GameCfg.Zones,
                Interact = { Fishermen = { GameCfg.Interact.Fishermen[1] } },
                Shop = GameCfg.Shop,
                Ferry = GameCfg.Ferry,
            })
        end)
        assert.has_error(function()
            ZoneMarkers.contract({
                Zones = GameCfg.Zones,
                Interact = GameCfg.Interact,
                Shop = { Stands = { GameCfg.Shop.Stands[1] } },
                Ferry = GameCfg.Ferry,
            })
        end)
    end)
end)

describe("ZoneMarkers.resolve_baked 逻辑水域几何不变量 (#496)", function()
    it("真实烘焙快照不依赖精确块数硬编码，满足全部逻辑水域几何不变量", function()
        local snapshot = ZoneMarkers.resolve_baked(GameCfg)
        local ok, info_or_err = WaterZoneInvariants.validate_snapshot(snapshot, GameCfg)
        assert.is_true(ok, tostring(info_or_err))
    end)

    it("自定义非 189 块合法逻辑水域表同样可通过 resolve_baked 解析", function()
        local minimal_waters = { schema_version = 1, zones = {} }
        for index = 1, #SceneWaterGeometry.zones do
            local row = SceneWaterGeometry.zones[index][1]
            minimal_waters.zones[index] = {
                { row[1], row[2], row[3], row[4], row[5], row[6], row[7] },
            }
        end
        local snapshot = ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, minimal_waters)
        assert.same(7, #snapshot.Waters)
        local ok, info_or_err = WaterZoneInvariants.validate_snapshot(snapshot, GameCfg)
        assert.is_true(ok, tostring(info_or_err))
    end)

    it("逻辑水域中心在边界内但半宽或半深越出本区边界时 resolve_baked 报错阻断", function()
        local b1 = SceneGeometry.zones[1].boundary
        local base_row = SceneWaterGeometry.zones[1][1]
        -- 半宽越出西边界（中心仍在界内）
        local wide_waters = { schema_version = 1, zones = {} }
        for index = 1, #SceneWaterGeometry.zones do
            local r = SceneWaterGeometry.zones[index][1]
            wide_waters.zones[index] = { { r[1], r[2], r[3], r[4], r[5], r[6], r[7] } }
        end
        wide_waters.zones[1][1] = {
            base_row[1], b1.West.x + 2, base_row[3], base_row[4], 10, base_row[6], base_row[7],
        }
        assert.error_matches(function()
            ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, wide_waters)
        end, "区域水域越出本区边界", nil, true)

        -- 半深越出北边界（中心仍在界内）
        local deep_waters = { schema_version = 1, zones = {} }
        for index = 1, #SceneWaterGeometry.zones do
            local r = SceneWaterGeometry.zones[index][1]
            deep_waters.zones[index] = { { r[1], r[2], r[3], r[4], r[5], r[6], r[7] } }
        end
        deep_waters.zones[1][1] = {
            base_row[1], base_row[2], base_row[3], b1.North.z - 2, base_row[5], base_row[6], 10,
        }
        assert.error_matches(function()
            ZoneMarkers.resolve_baked(GameCfg, SceneGeometry, deep_waters)
        end, "区域水域越出本区边界", nil, true)
    end)
end)
