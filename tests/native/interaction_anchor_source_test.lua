-- #410 交互锚点单一来源、BodyScale 动态半径与跨设施互斥集成测试（ADR-0013）。
local ZoneMarkers = require('common.rules.zone_markers')
local BodyScale = require('common.rules.body_scale')
local GameCfg = require('common.rules.game_cfg')
local FerryVehicleRules = require('common.rules.ferry_vehicle_rules')
local GrillRules = require('server.gameplay.player.grill_rules')
local InteractPromptArbiter = require('client.views.interact_prompt_arbiter')
local ClientStore = require('client.store.client_store')
local RootView = require('client.views.root')
local ShopView = require('client.views.shop')
local GrillView = require('client.views.grill')
local GroundLootView = require('client.views.ground_loot')
local SquadView = require('client.views.squad')
local LotteryView = require('client.views.lottery')
local Eui = require('tests.support.eui_double')

describe('interaction_anchor_source (#410)', function()
    local arbiter, saved_vec3, snap
    local baked_zones = ZoneMarkers.resolve_baked(GameCfg).Zones

    before_each(function()
        saved_vec3 = rawget(_G, 'Vector3')
        _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
        snap = {
            ready = true,
            Zones = baked_zones,
            AnchorPositions = { Z3_Grill = { x = 100, y = 2, z = 50 } },
        }
        arbiter = InteractPromptArbiter.new(nil, { snapshot = snap })
    end)

    after_each(function()
        arbiter:reset_dynamic()
        arbiter = nil
        _G.Vector3 = saved_vec3
    end)

    it('test_grill_anchor_uses_baked_position_and_body_scale_radius', function()
        local function player(x, z, interact_range)
            return { Character = { Position = { x = x, y = 2, z = z },
                GetAttribute = function(_, key) return key == 'InteractRange' and interact_range or nil end } }
        end
        local name, anchor = GrillRules.anchor_in_range(player(100, 52.4), {}, snap)
        assert.same('Z3_Grill', name)
        assert.same(100, anchor.Position.x)
        assert.same(50, anchor.Position.z)

        assert.is_nil(GrillRules.anchor_in_range(player(100, 52.6), {}, snap))
        local scaled = BodyScale.derive(3).InteractRange
        assert.same('Z3_Grill', (GrillRules.anchor_in_range(player(100, 56, scaled), {}, snap)))
    end)

    it('test_missing_baked_anchor_rejects_instead_of_falling_back_to_scene_units', function()
        snap.AnchorPositions = {}
        local player = { Character = { Position = { x = 0, y = 1, z = 0 },
            GetAttribute = function() return nil end } }
        assert.is_nil(GrillRules.anchor_in_range(player, {}, snap))
    end)

    it('test_arbiter_rejects_unready_or_unknown_anchor_without_silent_bypass', function()
        snap.AnchorPositions = { Z1_Shop = { x = 0, y = 1, z = 0 } }
        local char = { GetAttribute = function() return nil end }
        assert.is_false(arbiter:is_exclusive({ x = 0, y = 1, z = 0 }, char, nil))
        assert.is_false(arbiter:is_exclusive({ x = 0, y = 1, z = 0 }, char, ''))
        assert.is_false(arbiter:is_exclusive({ x = 0, y = 1, z = 0 }, char, 'UnknownAnchor'))
        snap.ready = false
        assert.is_false(arbiter:is_exclusive({ x = 0, y = 1, z = 0 }, char, 'Z1_Shop'))
    end)

    it('test_adjacent_facilities_show_single_nearest_prompt_and_respect_body_scale', function()
        snap.AnchorPositions.Z1_Shop = { x = 0, y = 1, z = 0 }
        snap.AnchorPositions.Z1_Fisherman = { x = 4, y = 1, z = 0 }
        local normal_char = { GetAttribute = function() return nil end }

        assert.same('Z1_Shop', arbiter:nearest_anchor({ x = 1, y = 1, z = 0 }, normal_char))
        assert.is_true(arbiter:is_exclusive({ x = 1, y = 1, z = 0 }, normal_char, 'Z1_Shop'))
        assert.is_false(arbiter:is_exclusive({ x = 1, y = 1, z = 0 }, normal_char, 'Z1_Fisherman'))

        assert.same('Z1_Fisherman', arbiter:nearest_anchor({ x = 3, y = 1, z = 0 }, normal_char))
        assert.is_false(arbiter:is_exclusive({ x = 3, y = 1, z = 0 }, normal_char, 'Z1_Shop'))
        assert.is_true(arbiter:is_exclusive({ x = 3, y = 1, z = 0 }, normal_char, 'Z1_Fisherman'))

        assert.is_nil(arbiter:nearest_anchor({ x = -7, y = 1, z = 0 }, normal_char))
        local big_range = BodyScale.derive(3).InteractRange
        local big_char = { GetAttribute = function() return big_range end }
        assert.same('Z1_Shop', arbiter:nearest_anchor({ x = -7, y = 1, z = 0 }, big_char))
        assert.is_false(arbiter:is_exclusive({ x = -7, y = 1, z = 0 }, big_char, 'Z1_Fisherman'))
    end)

    it('test_lottery_view_and_shop_view_stay_mutually_exclusive_under_body_scale_overlap', function()
        snap.AnchorPositions = { Z1_Shop = { x = 0, y = 1, z = 0 }, Z1_Lottery = { x = 10, y = 1, z = 0 } }
        local store, writer = ClientStore.new({ initial_now = 1000 })
        local root = Eui.node({ Name = 'UIRoot' })
        local lottery_nodes = {}
        local big_range = BodyScale.derive(3).InteractRange
        local big_char = {
            Position = { x = 2, y = 1, z = 0 },
            GetAttribute = function(_, key) return key == 'InteractRange' and big_range or nil end,
        }
        local view = RootView.mount(root, store, {
            ui_coord = { interact_arbiter = arbiter },
            docks = {
                shop = ShopView.bubble_spec({
                    anchors = { { stand = GameCfg.Shop.Stands[1], name = 'Z1_Shop', position = { x = 0, y = 1, z = 0 } } },
                }),
            },
            hud = { LotteryView.interaction_spec() },
            services = {
                zone_snapshot = snap,
                local_character = function() return big_char end,
                find_lottery_anchor = function(name)
                    local pos = ZoneMarkers.anchor_position_of(snap, name)
                    return pos and { Name = name, Position = pos } or nil
                end,
                create_lottery_scene_node = function(_, anchor)
                    local node = Eui.node({ Name = 'LotteryBubble_' .. anchor.Name, Visible = false })
                    lottery_nodes[anchor.Name] = node
                    return node
                end,
            },
            create_node = function(kind, props)
                return Eui.node({
                    Kind = kind, Name = props and props.Name, Parent = props and props.Parent,
                    Text = props and (props.Text or props.ButtonText) or '',
                    TouchEnabled = kind == 'EUIButton',
                })
            end,
        })

        writer:update_spatial({ x = 2, y = 1, z = 0 }, big_char)
        assert.is_not_nil(root:FindFirstChild('BtnShopEnter_Z1_Shop', true))
        assert.is_false(lottery_nodes.Z1_Lottery.Visible)

        big_char.Position = { x = 8, y = 1, z = 0 }
        writer:update_spatial({ x = 8, y = 1, z = 0 }, big_char)
        assert.is_nil(root:FindFirstChild('BtnShopEnter_Z1_Shop', true))
        assert.is_true(lottery_nodes.Z1_Lottery.Visible)

        view.dispose()
    end)

    it('test_format_prompt_and_facility_prompt_helpers', function()
        assert.same('钓鱼佬 · 交谈', InteractPromptArbiter.facility_prompt('fisherman'))
        assert.same('商店 · 看看', InteractPromptArbiter.facility_prompt('shop'))
        assert.same('烧烤架 · 烧烤', InteractPromptArbiter.facility_prompt('grill'))
        assert.same('渡船 · 乘船', InteractPromptArbiter.facility_prompt('ferry'))
        assert.same('渡船 · 返程', InteractPromptArbiter.facility_prompt('ferry_return'))
        assert.same('摆渡车 · 乘车', InteractPromptArbiter.facility_prompt('ferry_cart'))
        assert.same('摆渡车 · 搭车', InteractPromptArbiter.facility_prompt('ferry_cart_hitch'))
        assert.same('摆渡车 · 返程', InteractPromptArbiter.facility_prompt('ferry_cart_return'))
        assert.same('摆渡船 · 乘船', InteractPromptArbiter.facility_prompt('ferry_boat'))
        assert.same('摆渡船 · 搭船', InteractPromptArbiter.facility_prompt('ferry_boat_hitch'))
        assert.same('摆渡船 · 返程', InteractPromptArbiter.facility_prompt('ferry_boat_return'))
        assert.same('抽奖机 · 抽奖', InteractPromptArbiter.facility_prompt('lottery'))
        assert.same('拾取 · 罗非鱼', InteractPromptArbiter.format_prompt('拾取', '罗非鱼'))
        assert.same('拾取', InteractPromptArbiter.format_prompt('拾取', ''))
        assert.same('查看', InteractPromptArbiter.format_prompt(nil, '查看'))
    end)

    it('test_dynamic_world_prompts_arbitrate_with_facilities_by_distance_and_priority', function()
        snap.AnchorPositions = { Z1_Shop = { x = 1.0, y = 0, z = 0 } }
        local char = { GetAttribute = function() return nil end }
        local player_pos = { x = 0, y = 0, z = 0 }

        -- 同距（1.0m）下，squad_rescue > shop > ground_loot > squad_invite
        arbiter:set_source('ground_loot', {
            { id = 'loot:cluster', position = { x = 1.0, y = 0, z = 0 }, radius = 2, kind = 'ground_loot', use_xyz = true },
        })
        arbiter:set_source('squad_invite', {
            { id = '2', position = { x = 1.0, y = 0, z = 0 }, radius = 2, kind = 'squad_invite' },
        })
        assert.is_true(arbiter:is_exclusive(player_pos, char, 'Z1_Shop'))
        assert.is_false(arbiter:is_winner('ground_loot', 'loot:cluster', player_pos, char))
        assert.is_false(arbiter:is_winner('squad_invite', '2', player_pos, char))

        -- 掉落物比商店更近（0.5m < 1.0m）时，掉落物胜出且商店退让
        arbiter:set_source('ground_loot', {
            { id = 'loot:cluster', position = { x = 0.5, y = 0, z = 0 }, radius = 2, kind = 'ground_loot', use_xyz = true },
        })
        assert.is_true(arbiter:is_winner('ground_loot', 'loot:cluster', player_pos, char))
        assert.is_false(arbiter:is_exclusive(player_pos, char, 'Z1_Shop'))

        -- 同距（0.5m）出现队友抢救，抢救优先级最高，胜出并让掉落物退让
        arbiter:set_source('rescue:squad', {
            { id = '3', position = { x = 0.5, y = 0, z = 0 }, radius = 2, kind = 'squad_rescue' },
        })
        assert.is_true(arbiter:is_winner('rescue:squad', '3', player_pos, char))
        assert.is_false(arbiter:is_winner('ground_loot', 'loot:cluster', player_pos, char))

        -- 清理抢救与掉落物后，商店恢复独占
        arbiter:clear_source('rescue:squad')
        arbiter:clear_source('ground_loot')
        assert.is_true(arbiter:is_exclusive(player_pos, char, 'Z1_Shop'))
    end)

    it('test_root_view_shows_single_world_bubble_across_grill_loot_rescue_and_invite', function()
        local saved_vec2 = rawget(_G, 'Vector2')
        local saved_color = rawget(_G, 'Color')
        _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
        _G.Color = { New = function(...) return { ... } end }
        local ok, err = pcall(function()
            local grill_name = GameCfg.Grill.Points[1].AnchorName
            snap.AnchorPositions = { [grill_name] = { x = 1.5, y = 0, z = 0 } }
            local store, writer = ClientStore.new({ initial_now = 1000 })
            local root = Eui.node({ Name = 'UIRoot' })
            local me = { UserId = 1, Character = { Position = { x = 0, y = 0, z = 0 } }, GetAttribute = function() return 'alive' end }
            local downed = { UserId = 2, Character = { Position = { x = 0.6, y = 0, z = 0 } }, GetAttribute = function() return 'downed' end }
            local stranger = { UserId = 3, Character = { Position = { x = 1.2, y = 0, z = 0 } }, GetAttribute = function() return 'alive' end }
            local players = { me, downed, stranger }
            local rescue_state = SquadView.rescue_state({
                get_players = function() return players end,
                get_local_player = function() return me end,
            })
            local invite_state = SquadView.invite_state({
                get_players = function() return players end,
                get_local_player = function() return me end,
            })
            local grill_shared = GrillView.new_shared()
            local view = RootView.mount(root, store, {
                ui_coord = { interact_arbiter = arbiter },
                hud = {
                    SquadView.rescue_driver_spec(rescue_state),
                    SquadView.invite_driver_spec(invite_state),
                },
                docks = {
                    grill = GrillView.bubble_spec({
                        shared = grill_shared,
                        anchors = { { index = 1, name = grill_name, position = { x = 1.5, y = 0, z = 0 } } },
                    }),
                    ground_loot = GroundLootView.bubble_spec({ send = function() end, radius = 2 }),
                    squad_rescue = SquadView.rescue_bubble_spec(rescue_state),
                    squad_invite = SquadView.invite_bubble_spec(invite_state),
                },
                create_node = function(kind, props)
                    return Eui.node({
                        Kind = kind, Name = props and props.Name, Parent = props and props.Parent,
                        Visible = props and props.Visible ~= false,
                        Text = props and (props.Text or props.ButtonText) or '',
                        TouchEnabled = kind == 'EUIButton',
                    })
                end,
            })
            local function active_count()
                local n = 0
                for _, name in ipairs({ 'BtnGrill1', 'BtnPickupCluster', 'BtnSquadRescue2', 'BtnSquadInvite3' }) do
                    if root:FindFirstChild(name, true) ~= nil then n = n + 1 end
                end
                return n
            end

            writer:ingest_event('SquadState', {
                state = 'squad', squadId = 1,
                members = {
                    { userId = 1, name = '自己', health = 300, max_health = 300, phase = 'alive', self = true },
                    { userId = 2, name = '队友', health = 1, max_health = 300, phase = 'downed', self = false },
                },
            })
            writer:ingest_event('LootState', { list = { { id = 'l1', itemId = 'tilapia', x = 0.9, y = 0, z = 0 } } })
            writer:update_spatial({ x = 0, y = 0, z = 0 }, me.Character)
            writer:advance_clock(0.05)

            -- 倒地队友最近（0.6m）：仅显示抢救气泡
            assert.equals(1, active_count())
            assert.is_not_nil(root:FindFirstChild('BtnSquadRescue2', true))

            -- 队友恢复后，掉落物最近（0.9m）：仅显示拾取主气泡
            writer:ingest_event('SquadState', {
                state = 'squad', squadId = 1,
                members = {
                    { userId = 1, name = '自己', health = 300, max_health = 300, phase = 'alive', self = true },
                    { userId = 2, name = '队友', health = 100, max_health = 300, phase = 'alive', self = false },
                },
            })
            writer:advance_clock(0.05)
            assert.equals(1, active_count())
            assert.is_not_nil(root:FindFirstChild('BtnPickupCluster', true))

            -- 拾光掉落物后，陌生人最近（1.2m）：仅显示邀请气泡
            writer:ingest_event('LootState', { list = {} })
            assert.equals(1, active_count())
            assert.is_not_nil(root:FindFirstChild('BtnSquadInvite3', true))

            -- 陌生人走远后，仅剩烧烤架（1.5m）：仅显示烧烤气泡
            stranger.Character.Position.x = 10
            writer:advance_clock(0.05)
            assert.equals(1, active_count())
            assert.is_not_nil(root:FindFirstChild('BtnGrill1', true))

            view:dispose()
        end)
        _G.Vector2 = saved_vec2
        _G.Color = saved_color
        if not ok then error(err, 0) end
    end)

    it('test_ferry_outbound_arbiter_covers_water_berth_deck_and_yields_when_hidden', function()
        local full_snap = ZoneMarkers.resolve_baked(GameCfg)
        local water_route = GameCfg.Ferry.Routes[3] -- crabLake>forestIsland (外推入海泊位)
        local plan, plan_err = FerryVehicleRules.build_route_plan(water_route, full_snap)
        assert.is_nil(plan_err)
        assert.is_not_nil(plan)

        local anchor_name = water_route.Outbound.AnchorName
        local shore_pos = full_snap.AnchorPositions[anchor_name]
        local deck_pos = FerryVehicleRules.compute_embark_pos(plan.dock_start, plan.vehicle_spec)
        local char = { GetAttribute = function() return nil end }
        local ferry_arbiter = InteractPromptArbiter.new(nil, { snapshot = full_snap })

        -- 未开班（docked）：岸边锚点与外推入海泊位甲板均参与仲裁并胜出
        assert.is_true(ferry_arbiter:is_exclusive(shore_pos, char, anchor_name))
        assert.is_true(ferry_arbiter:is_exclusive(deck_pos, char, anchor_name))

        -- 未开班甲板上出现同位更高优先级动态交互（抢救）时，去程摆渡让位
        ferry_arbiter:set_source('rescue', {
            { id = 'downed-deck', kind = 'rescue', position = deck_pos, radius = 3 },
        })
        assert.is_false(ferry_arbiter:is_exclusive(deck_pos, char, anchor_name))
        assert.is_true(ferry_arbiter:is_winner('rescue', 'downed-deck', deck_pos, char))
        ferry_arbiter:clear_source('rescue')
        assert.is_true(ferry_arbiter:is_exclusive(deck_pos, char, anchor_name))

        -- 倒计时/等待期：甲板上的玩家去程气泡退让隐藏，不阻挡同位低优先级掉落物；岸边未登乘玩家仍可搭船
        ferry_arbiter:set_source('ground_loot', {
            { id = 'deck-loot', kind = 'ground_loot', position = deck_pos, radius = 2, use_xyz = true },
        })
        ferry_arbiter:set_ferry_phase(water_route.Id, 'countdown')
        assert.is_false(ferry_arbiter:is_exclusive(deck_pos, char, anchor_name))
        assert.is_true(ferry_arbiter:is_winner('ground_loot', 'deck-loot', deck_pos, char))
        assert.is_true(ferry_arbiter:is_exclusive(shore_pos, char, anchor_name))

        ferry_arbiter:set_ferry_phase(water_route.Id, 'waiting')
        assert.is_false(ferry_arbiter:is_exclusive(deck_pos, char, anchor_name))
        assert.is_true(ferry_arbiter:is_exclusive(shore_pos, char, anchor_name))
        ferry_arbiter:clear_source('ground_loot')

        -- 航行、卸客与空载返航期间：岸边与甲板均退出仲裁
        for _, busy_phase in ipairs({ 'sailing', 'unloading', 'returning_empty' }) do
            ferry_arbiter:set_ferry_phase(water_route.Id, busy_phase)
            assert.is_false(ferry_arbiter:is_exclusive(shore_pos, char, anchor_name))
            assert.is_false(ferry_arbiter:is_exclusive(deck_pos, char, anchor_name))
        end

        -- 返航归位（docked）后恢复仲裁权
        ferry_arbiter:set_ferry_phase(water_route.Id, 'docked')
        assert.is_true(ferry_arbiter:is_exclusive(shore_pos, char, anchor_name))
        assert.is_true(ferry_arbiter:is_exclusive(deck_pos, char, anchor_name))

        -- 全 6 条真实烘焙航线：岸边下车站位（非甲板）与停泊甲板均稳定获得仲裁权
        for _, route in ipairs(GameCfg.Ferry.Routes) do
            local p = assert(FerryVehicleRules.build_route_plan(route, full_snap))
            local r_deck = FerryVehicleRules.compute_embark_pos(p.dock_start, p.vehicle_spec)
            assert.is_true(ferry_arbiter:is_exclusive(p.outbound_shore_spot, char, route.Outbound.AnchorName))
            assert.is_true(ferry_arbiter:is_exclusive(r_deck, char, route.Outbound.AnchorName))
            ferry_arbiter:set_ferry_phase(route.Id, 'countdown')
            assert.is_false(ferry_arbiter:is_exclusive(r_deck, char, route.Outbound.AnchorName))
            assert.is_true(ferry_arbiter:is_exclusive(p.outbound_shore_spot, char, route.Outbound.AnchorName))
            ferry_arbiter:set_ferry_phase(route.Id, 'docked')
        end
    end)
end)
