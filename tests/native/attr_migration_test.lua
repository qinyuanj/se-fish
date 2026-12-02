-- #89 迁移（原 tests/gameplay/attr_migration_test.lua）：
-- 失败方式：永久成长重复累加、默认100污染、重复乘区、写入失败误报、重建/退出残留。
-- 被测入口：属性宿主公开刷新/读取与真实 attr_rule.api；启用点：独立沙盒注入 Unit/World 引擎替身。
-- fixture 用独立 env + 自己的 require 缓存 loadfile 出整套沙盒，不写 _G 也不写 package.loaded，
-- 因此旧套件没有 set_up/tear_down、原生侧同样不需要逐例恢复。
-- describe/it 名沿用旧类名与方法名，案例顺序沿用旧 LuaUnit 的字典序执行序。
local function fixture(logs)
    local all = {}
    local world = {}
    local function unit(kind, parent)
        local u = { Parent = parent, attrs = {}, Controller = kind == 'Character' and { WalkSpeed = 7, MaxHealth = 100, Health = 100, Reborn = function(self) self.Health = self.MaxHealth end } or nil }
        function u:GetAttribute(k) return self.attrs[k] end
        function u:SetAttribute(k, v) self.attrs[k] = v end
        function u:IsA(k) return k == kind end
        function u:GetChildren() local out = {} for _, v in ipairs(all) do if v.Parent == self then out[#out + 1] = v end end return out end
        function u:FindFirstChildOfClass(k) if k == 'PresetLink' and kind == 'Script' then return { GetAttribute = function() return 'AttrUnit' end } end end
        function u:Destroy() self.Parent = nil self.destroyed = true end
        function u:SetScale(v) self.scale = v.x end
        all[#all + 1] = u return u
    end
    local logFn = nil
    if logs then
        logFn = function(...)
            local values = { ... }
            for i, v in ipairs(values) do values[i] = tostring(v) end
            logs[#logs + 1] = table.concat(values, ' ')
        end
    end
    local player = { UserId = 51, Character = unit('Character', world) }
    local data = { body = 2, speed = 3, level = 2 }
    function data:potion_count(id) return id == 'item167' and self.speed or self.body end
    function data:shop_upgrade_level() return self.level end
    local mgr = require('tests.support.attr_runtime').new(
        { get_data_inst = function() return data end },
        function() return 0.35 end,
        { log = logFn }
    )
    return mgr, player, data, all, unit, world
end

describe('TestAttrMigration', function()
    -- 封顶成长与麻痹清零不留残留
    it('test_capped_growth_and_paralysis_clear_without_residue', function()
        local mgr, p, data = fixture()
        data.body, data.speed = 1000, 1000
        mgr.move_multiplier_provider = function() return 0 end
        assert.is_true(mgr:apply_growth(p).Ok)
        assert.same(900, mgr:max_health(p))
        assert.same(3, p.Character.scale)
        assert.same(0, p.Character.Controller.WalkSpeed)
        mgr.move_multiplier_provider = function() return 1 end
        assert.is_true(mgr:refresh_move_speed(p))
        assert.same(21, p.Character.Controller.WalkSpeed)
    end)

    -- 角色重建与离开都释放自己拥有的属性单位
    it('test_character_rebuild_and_leave_release_owned_attr_units', function()
        local mgr, p, _, all, unit, world = fixture()
        assert.is_true(mgr:apply_growth(p).Ok)
        local first = mgr.AttrAPI.Funcs.GetAttrUnit(p.Character)
        p.Character = unit('Character', world)
        p.Character.Controller.WalkSpeed = 8
        assert.is_true(mgr:apply_growth(p).Ok)
        assert.is_true(first.destroyed)
        assert.near(3.64, p.Character.Controller.WalkSpeed, 1e-8)
        local current = mgr.AttrAPI.Funcs.GetAttrUnit(p.Character)
        mgr:on_player_removing(p)
        assert.is_true(current.destroyed)
    end)

    -- 饥饿与武器伤害走 vendor，不新开存档权威
    it('test_hunger_and_weapon_use_vendor_without_new_save_authority', function()
        local mgr, p, data = fixture()
        local ok, hunger = mgr:project_hunger(p, 1000)
        assert.is_true(ok)
        assert.same(300, hunger)
        assert.same(0, select(2, mgr:project_hunger(p, -2)))
        assert.near(1.2, mgr:weapon_damage_scale(p, 'melee'), 1e-8)
        data.level = 3
        assert.near(1.3, mgr:weapon_damage_scale(p, 'melee'), 1e-8)
        assert.near(1.3, mgr:weapon_damage_scale(p, 'melee'), 1e-8)
    end)

    -- 角色迟到时重试捕获真实基准速
    it('test_missing_character_retry_captures_real_base_when_character_arrives', function()
        local mgr, p, _, _, unit, world = fixture()
        p.Character = nil
        mgr:on_player_added(p)
        p.Character = unit('Character', world)
        p.Character.Controller.WalkSpeed = 10
        mgr:update()
        assert.near(4.55, p.Character.Controller.WalkSpeed, 1e-8)
    end)

    -- 真实 vendor 成长幂等，移动只组合一个乘区
    it('test_real_vendor_growth_is_idempotent_and_combines_one_move_multiplier', function()
        local mgr, p = fixture()
        local a = mgr:apply_growth(p)
        assert.message(a.Error).is_true(a.Ok)
        assert.same(420, mgr:max_health(p))
        assert.near(3.185, p.Character.Controller.WalkSpeed, 1e-8)
        assert.same(1.4, p.Character.scale)
        assert.same(require('common.body_scale').derive(1.4).InteractRange, p.Character.attrs.InteractRange)
        assert.is_true(mgr:apply_growth(p).Ok)
        assert.near(3.185, p.Character.Controller.WalkSpeed, 1e-8)
    end)

    -- 重试只报告变化了的 vendor 错误，成功后重新武装
    it('test_retry_reports_changed_vendor_errors_and_rearms_after_success', function()
        local logs = {}
        local mgr, p, _, _, unit, world = fixture(logs)
        p.Character = nil
        mgr:on_player_added(p)
        p.Character = unit('Character', world)
        local broken = true
        local children = p.Character.GetChildren
        function p.Character:GetChildren() if broken then error('vendor-owner-unavailable') end return children(self) end
        local before = #logs
        mgr:update()
        assert.same(before + 1, #logs)
        assert.matches('[AttrLeaf] 属性重试失败 51', logs[#logs], nil, true)
        assert.matches('vendor-owner-unavailable', logs[#logs], nil, true)
        mgr:update()
        assert.same(before + 1, #logs)
        broken = false
        local config = { Min = 0 }
        mgr.AttrAPI.Funcs.GetAttrConfig = function() return config end
        mgr:update()
        assert.same(before + 2, #logs)
        assert.matches('业务属性键不允许地图钳制配置', logs[#logs], nil, true)
        config = nil
        mgr:update()
        assert.near(3.185, p.Character.Controller.WalkSpeed, 1e-8)
        config = { Min = 0 }
        mgr:refresh_after_revive(p)
        local nextBefore = #logs
        mgr:update()
        assert.same(nextBefore + 1, #logs)
        mgr:on_player_removing(p)
        mgr:update()
        assert.same(nextBefore + 1, #logs)
    end)

    -- 生命/进食/复活都用投影后的血量与饥饿
    it('test_vitals_food_and_revive_use_projected_health_and_hunger', function()
        local mgr, p, data = fixture()
        data.body = 10
        local host = require('tests.support.life_host').start({
          now = 100, growth_writer = function(player) mgr:apply_growth(player) end,
          platform = { show_ad = function(_, _, _, _, on_result)
            on_result('success')
            return true
          end },
        })
        host.runtime._max_health_of = function() return mgr:max_health(p) end
        host:add(p)
        local life = host.runtime.life
        assert.is_true(mgr:apply_growth(p).Ok)
        assert.same(900, life:max_health_of(p))
        assert.is_true(life:set_health(p, 300))
        assert.is_true(life:set_hunger(p, 100))
        assert.is_true(life:eat(p, 'goldfish'))
        assert.same(570, p.Character.Controller.Health)
        assert.same(190, p:GetAttribute('Hunger'))
        host:phase(p, 'dead')
        p.Character.scale = 1
        p.Character.Controller.WalkSpeed = 7
        host.events.SurvivalAction.OnServerEvent:Fire(p, { action = 'FullRevive', mode = 'ad', seq = 1 })
        assert.same('alive', life:life_status(p))
        assert.same(3, p.Character.scale)
        assert.near(3.185, p.Character.Controller.WalkSpeed, 1e-8)
        assert.same(900, p.Character.Controller.Health)
        assert.same(190, p:GetAttribute('Hunger'), '满血复活只把饥饿抬到下限，不回满')
        host:shutdown()
    end)

    -- 写入失败要报出来，刷新按当前投影重试
    it('test_write_failure_is_reported_and_refresh_retries_current_projection', function()
        local mgr, p, data = fixture()
        local values = { WalkSpeed = 7, MaxHealth = 100, Health = 100 }
        local deny = true
        p.Character.Controller = setmetatable({}, { __index = values, __newindex = function(_, k, v)
            if deny and k == 'WalkSpeed' then error('write-denied') end values[k] = v
        end })
        local result = mgr:apply_growth(p)
        assert.is_false(result.Ok)
        assert.matches('write-denied', result.Error, nil, true)
        data.speed = 20 deny = false
        mgr.move_multiplier_provider = function() return 1 end
        assert.is_true(mgr:apply_growth(p).Ok)
        assert.same(21, values.WalkSpeed)
    end)
end)

describe('BodyLeaf 与单一 Controller 写入防回归', function()
    local saved_vec3

    before_each(function()
        saved_vec3 = rawget(_G, 'Vector3')
        _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    end)

    after_each(function()
        _G.Vector3 = saved_vec3
        saved_vec3 = nil
    end)

    it('hunger 变化不触发 BodyLeaf 重投影，喝药仅经 PlayerLifeController 写控制器且不重复多轮写入', function()
        local ServerRuntime = require('server.server_runtime')
        local PlayerData = require('server.data.player_data')
        local Spoke = require('common.packages.spoke.api')
        local _ = Spoke

        local body_projections = 0
        local ctrl_writes = { MaxHealth = 0, WalkSpeed = 0 }
        local ctrl_backing = { WalkSpeed = 10, MaxHealth = 300, Health = 300, JumpPower = 12 }
        local controller = setmetatable({}, {
            __index = ctrl_backing,
            __newindex = function(_, k, v)
                if ctrl_writes[k] ~= nil then
                    ctrl_writes[k] = ctrl_writes[k] + 1
                end
                ctrl_backing[k] = v
            end,
        })
        local character = {
            Controller = controller,
            attrs = {},
            SetScale = function(self, v) self.scale = v.x end,
            SetAttribute = function(self, k, v) self.attrs[k] = v end,
            GetAttribute = function(self, k) return self.attrs[k] end,
        }
        local player = {
            UserId = 8081,
            Character = character,
            attrs = {},
            SetAttribute = function(self, k, v) self.attrs[k] = v end,
            GetAttribute = function(self, k) return self.attrs[k] end,
        }
        local data = PlayerData.new(player)
        data:init()

        local rt = ServerRuntime.new({
            initial_now = 100,
            bait_spots = { Enabled = false },
            body_leaf = {
                on_projected = function() body_projections = body_projections + 1 end,
            },
        })
        rt:start()
        rt:mark_started()
        rt:on_player_added(player)
        local pt = rt:on_save_ready(player, data)
        assert.is_not_nil(pt)
        assert.equals(1, body_projections)

        -- 连续变更 hunger 10 次，BodyLeaf 不得重投影，也不得触碰 Controller
        ctrl_writes.MaxHealth, ctrl_writes.WalkSpeed = 0, 0
        for h = 290, 200, -10 do
            pt.states.hunger:set(h)
        end
        assert.equals(1, body_projections)
        assert.equals(0, ctrl_writes.MaxHealth)
        assert.equals(0, ctrl_writes.WalkSpeed)

        -- 喝一瓶变大药水并同步成长：体型投影 +1，MaxHealth 仅写入 1 次（sync_growth 幂等跳过重复写）
        pt.states.potion_big_count:set(1)
        assert.equals(2, body_projections)
        assert.near(1.2, character.scale, 1e-9)

        ctrl_writes.MaxHealth, ctrl_writes.WalkSpeed = 0, 0
        local applied = rt:apply_player_growth(player)
        assert.is_true(applied.Ok)
        assert.is_true(rt.life:sync_growth(player))
        assert.equals(360, ctrl_backing.MaxHealth)
        assert.equals(1, ctrl_writes.MaxHealth)

        rt:on_player_removing(player)
        rt:shutdown()
    end)
end)
