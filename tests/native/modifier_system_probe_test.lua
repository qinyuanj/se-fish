-- #49 专属离线测试：公开特征探针入口；失败方式见仓库外 notes.txt。
-- 迁移自 tests/tooling/modifier_system_probe_test.lua（#92，LuaUnit → 原生 Busted）；
-- 案例顺序沿用旧入口的类名 + 方法名字典序。
-- 需要替换 _G.game / _G.RemoteEvent 与 modifier_system 模块缓存的用例，其环境保存/恢复写在
-- business()/隔离段里、对未完成用例幂等（等价旧入口的逐例 set_up/tear_down）。
local function engine()
    local e = { now = 100, timers = {}, units = {}, logs = {} }
    local function signal()
        local callbacks = {}
        return {
            Connect = function(_, fn)
                local token = { fn = fn, active = true }
                callbacks[#callbacks + 1] = token
                return { Disconnect = function() token.active = false end }
            end,
            Fire = function(_, ...) for _, token in ipairs(callbacks) do
                if token.active then token.fn(...) end
            end end,
        }
    end
    function e.unit(name)
        local u = { Name = name, UnitId = #e.units + 1, attrs = {}, Destroying = signal() }
        e.units[#e.units + 1] = u
        function u:GetAttribute(k) return self.attrs[k] end
        function u:SetAttribute(k, v) self.attrs[k] = v end
        function u:get_component() return nil end
        function u:IsA(kind) return kind == 'BindableEvent' and name == 'BindableEvent' end
        function u:FindFirstChild(childName)
            for _, child in ipairs(e.units) do
                if child.Parent == self and child.Name == childName and not child.destroyed then return child end
            end
        end
        function u:Destroy()
            if self.destroyed then return end
            self.destroyed = true
            self.Destroying:Fire()
            for _, child in ipairs(e.units) do if child.Parent == self then child:Destroy() end end
        end
        local event = signal()
        function u:Connect(fn) return event:Connect(fn) end
        function u:Fire(...) event:Fire(...) end
        return u
    end
    local world = {
        GetServerTime = function() return e.now end,
        CreateAsset = function(_, key) return { e.unit(key) } end,
    }
    local timerService = { CreateTimer = function(_, _, duration, _, callback)
        local timer = { due = e.now + duration, callback = callback }
        function timer:Cancel() self.cancelled = true end
        e.timers[#e.timers + 1] = timer
        return timer
    end }
    e.game = { GetService = function(_, name)
        if name == 'World' then return world end
        if name == 'TimerService' then return timerService end
        if name == 'RunService' then return { IsServer = function() return true end } end
        return {}
    end, CreateUnit = function(_, _, props)
        local u = e.unit('BindableEvent'); u.Name = props.Name; return u
    end }
    e.remote = { New = function() return { OnServerEvent = signal(), FireAllClients = function() end } end }
    function e.wait(seconds)
        local target = e.now + seconds
        while true do
            local nextTimer
            for _, timer in ipairs(e.timers) do
                if not timer.cancelled and timer.due <= target and (not nextTimer or timer.due < nextTimer.due) then
                    nextTimer = timer
                end
            end
            if not nextTimer then break end
            e.now = nextTimer.due; nextTimer.cancelled = true; nextTimer.callback()
        end
        e.now = target
    end
    return e
end

-- #52：业务入口使用真实 Spoke PlayerEffects + ModifierProjection + 真实官方包；替身只提供单位、时钟与伤害边界。
local function business(run)
    local runtime = require('tests.support.modifier_runtime').new(100)
    local modifier = runtime.load_modifier()
    local player = { UserId = 52001, Character = runtime.unit('character') }
    local hits = {}
    modifier.Vitals = {
        new_hit = function(_, source, category) return { source = source, category = category } end,
        apply_hit = function(_, hit, target, amount)
            hits[#hits + 1] = { source = hit.source, target = target, amount = amount, category = hit.category }
        end,
    }
    run(runtime, modifier, player, hits)
end

describe("TestModifierProbe", function()
  -- 失败方式：角色空窗镜像丢 Carry；退出重进扣离线时长；重建双计时。
  it("test_character_gap_mirrors_weak_and_leave_rejoin_preserves_online_remaining", function()
    local host = require('tests.support.life_host').start({ now = 100 })
    local player = host.player and nil
    player = require('tests.support.life_host').player(52001)
    local data = host:add(player)
    local tree = host:tree(player)
    local applied = tree:apply_modifier('weak', { duration = 40 })
    assert.is_true(applied == true)
    host:advance(10)
    player.CharacterRemoving:Fire(player.Character)
    player.Character = nil
    host:advance(0)
    local frozen = tree:get_modifier_remaining('weak')
    assert.is_true(frozen <= 30 and frozen > 29)
    host:advance(20)
    assert.is_true(tree:get_modifier_remaining('weak') <= 30 and tree:get_modifier_remaining('weak') > 29)
    host:remove(player)
    local mark = data.extra.survival
    assert.is_true(mark.weakRemaining >= 30 and mark.weakRemaining <= 31)
    host:advance(100)
    player.Character = { Controller = { Health = 300, MaxHealth = 300, WalkSpeed = 16,
      HealthChanged = require('tests.support.life_host').signal(),
      Died = require('tests.support.life_host').signal() } }
    host:add(player, data)
    local again = host:tree(player)
    local remaining = again:get_modifier_remaining('weak')
    assert.is_true(remaining <= 30 and remaining > 29)
    host:advance(5)
    player.CharacterRemoving:Fire(player.Character)
    player.Character = { Controller = { Health = 300, MaxHealth = 300, WalkSpeed = 16,
      HealthChanged = require('tests.support.life_host').signal(),
      Died = require('tests.support.life_host').signal() } }
    player.CharacterAdded:Fire(player.Character)
    local rebuilt = again:get_modifier_remaining('weak')
    assert.is_true(rebuilt <= 25 and rebuilt > 24)
    host:advance(25)
    assert.equals(0, again:get_modifier_remaining('weak'))
    host:shutdown()
  end)

  it("test_character_removal_snapshots_weak_before_old_owner_destruction", function()
    business(function(e, mgr, player)
      assert.is_true(mgr:apply(nil, player, 'weak', 17))
      assert.is_true(mgr:apply(nil, player, 'burn'))
      e.wait(2)
      mgr:on_character_removing(player)
      player.Character:Destroy()
      player.Character = e.unit('new-character')
      mgr:on_character_added(player)
      assert.are.equal(15, mgr:get_remaining(player, 'weak'))
      assert.are.equal(0, mgr:get_remaining(player, 'burn'))
    end)
  end)

  -- #177 失败方式：新版预设壳的「清除规则」默认击败后清除（RemoveMode=1），
  -- 引擎死亡信号会顺带移除虚弱与控制；本图生死由 MgrSurvival 管理，效果只按业务规则清理。
  it("test_engine_owner_death_signal_does_not_clear_effects", function()
    business(function(e, mgr, player)
      local world = e.game:GetService('World')
      local create = world.CreateAsset
      world.CreateAsset = function(self, key)
        local units = create(self, key)
        units[1]:SetAttribute('RemoveMode', 1)
        return units
      end
      local died = { callbacks = {} }
      function died:Connect(fn) self.callbacks[#self.callbacks + 1] = fn return { Disconnect = function() end } end
      player.Character.Died = died
      assert.is_true(mgr:apply(nil, player, 'weak', 20))
      assert.is_true(mgr:apply(nil, player, 'paralyze', 5))
      e.wait(2)
      for _, fn in ipairs(died.callbacks) do fn() end
      assert.are.equal(18, mgr:get_remaining(player, 'weak'))
      assert.is_true(mgr:is_controlled(player))
    end)
  end)

  it("test_business_death_rebuild_and_source_leave_do_not_keep_old_dot", function()
    business(function(e, mgr, player, hits)
      local source = { UserId = 2, Character = e.unit('source') }
      assert.is_true(mgr:apply_weapon_effect(source, player, { Kind = 'burn' }))
      mgr:on_character_added(player)
      e.wait(4); mgr:update()
      assert.are.equal(0, #hits)
      assert.are.equal(0, #mgr.ModifierAPI.GetUnitModifiers(player.Character))
      assert.is_true(mgr:apply_weapon_effect(source, player, { Kind = 'poison' }))
      mgr:on_player_removing(source)
      e.wait(4); mgr:update()
      assert.are.equal(0, #hits)
    end)
  end)

  it("test_business_dot_uses_real_manager_phase_final_tick_and_latest_source", function()
    local clock, hits = 100, {}
    local runtime = require('tests.support.modifier_runtime').new(clock)
    local target = { UserId = 49001, Character = runtime.unit('target') }
    local mgr = runtime.load_modifier()
    mgr.Vitals = {
      new_hit = function(_, source, category) return { source = source, category = category } end,
      apply_hit = function(_, hit, ref, amount)
        hits[#hits + 1] = { source = hit.source, category = hit.category, target = ref, amount = amount, at = runtime.now }
      end,
    }
    local source, source2 = {}, {}
    local report = require('tools.probes.modifier_system_probe').verify_business_dot({
      cfg = require('common.rules.game_cfg'), source = source, source2 = source2, dotTarget = target,
      now = function() return clock end,
      wait = function(s) runtime.wait(s); clock = runtime.now; mgr:update() end,
      businessDot = {
        apply = function(src, ref, kind) return mgr:apply_weapon_effect(src, ref, { Kind = kind }) end,
        hits = function() return hits end,
        clear = function() mgr:clear_target(target) end,
      },
    })
    assert.are.equal('business', report.owner)
    assert.is_true(report.ok)
    assert.are.equal(3, report.kinds.poison.count)
    assert.are.equal(3, report.kinds.burn.count)
    assert.are.equal(0, mgr:get_remaining(target, 'poison'))
    assert.are.equal(0, mgr:get_remaining(target, 'burn'))
  end)

  it("test_business_modifier_stacks_uses_latest_source_and_retains_dot_phase", function()
    business(function(e, mgr, player, hits)
      local first, latest = { UserId = 1, Character = e.unit('first') }, { UserId = 2, Character = e.unit('latest') }
      assert.is_true(mgr:apply_weapon_effect(first, player, { Kind = 'poison' }))
      e.wait(0.5)
      assert.is_true(mgr:apply_weapon_effect(latest, player, { Kind = 'poison' }))
      e.wait(0.5); mgr:update()
      assert.are.equal(1, #hits)
      assert.same({ source = latest, target = player, amount = 2, category = 'dot' }, hits[1])
      e.wait(3)
      mgr:update()
      assert.are.equal(3, #hits)
      assert.are.equal(0, mgr:get_remaining(player, 'poison'))
      assert.are.equal(0, #mgr.ModifierAPI.GetUnitModifiers(player.Character))
    end)
  end)

  it("test_business_refresh_controls_and_weak_remaining_are_vendor_driven", function()
    business(function(e, mgr, player)
      assert.is_true(mgr:apply(nil, player, 'weak', 17))
      assert.is_true(mgr:apply(nil, player, 'frost'))
      assert.are.equal(0.35, mgr:get_move_multiplier(player))
      e.wait(1)
      assert.is_true(mgr:apply(nil, player, 'frost'))
      local entity = mgr.ModifierAPI.GetUnitModifiers(player.Character, 'test:frost')[1]
      assert.are.equal(1, entity:GetAttribute('CurrCount'))
      assert.are.equal(3, mgr:get_remaining(player, 'frost'))
      assert.is_true(mgr:apply(nil, player, 'paralyze'))
      assert.is_true(mgr:is_controlled(player))
      assert.are.equal(0, mgr:get_move_multiplier(player))
      e.wait(0.5)
      assert.is_false(mgr:is_controlled(player))
      assert.are.equal(0.35, mgr:get_move_multiplier(player))
      e.wait(3)
      assert.are.equal(0.5, mgr:get_move_multiplier(player))
      local remaining = mgr:get_remaining(player, 'weak')
      mgr:on_player_removing(player)
      e.wait(300)
      assert.is_true(mgr:apply(nil, player, 'weak', remaining))
      assert.are.equal(12.5, mgr:get_remaining(player, 'weak'))
    end)
  end)

  it("test_leaving_target_does_not_refresh_destroyed_growth_owner_and_cleanup_is_idempotent", function()
    business(function(e, mgr, player)
      mgr.Ability = { refresh_move_speed = function() error('退出后禁止刷新属性') end }
      mgr.Ability = nil
      assert.is_true(mgr:apply(nil, player, 'weak', 17))
      mgr.Ability = { refresh_move_speed = function() error('退出后禁止刷新属性') end }
      mgr:on_player_removing(player)
      mgr:on_player_removing(player)
      assert.are.equal(0, mgr:get_remaining(player, 'weak'))
    end)
  end)

  it("test_mapping_preserves_refresh_only_and_legacy_remaining", function()
    local probe = require('tools.probes.modifier_system_probe')
    local cfg = require('common.rules.game_cfg')
    local mappings = probe.build_mappings(cfg)
    assert.are.equal(5, mappings.poison.maxStackCount)
    assert.are.equal(mappings.poison.TickSec, cfg.Ability.StatusEffects.poison.TickSec)
    assert.are.equal(mappings.poison.DamagePerStack, cfg.Ability.StatusEffects.poison.DamagePerStack)
    assert.are.equal('业务调度器 → MgrVitals:NewHit/ApplyHit', mappings.poison.DotOwner)
    assert.are.equal('末次命中来源；独立于vendor首来源', mappings.poison.SourcePolicy)
    assert.are.equal(3, mappings.burn.duration)
    assert.are.equal(0, mappings.frost.stackCountMode)
    assert.is_true(mappings.frost.stackable)
    assert.are.equal(0.5, mappings.paralyze.duration)
    assert.are.equal(17, probe.weak_remaining({ extra = { survival = { weakRemaining = 17 } } }, 60))
    assert.are.equal(60, probe.weak_remaining({ extra = { survival = { weakRemaining = 999 } } }, 60))
    assert.are.equal(0, probe.weak_remaining({ extra = { survival = { weakUntil = 999 } } }, 60))
  end)

  it("test_real_vendor_public_api_reruns_and_cleans_isolated_objects", function()
    local savedGame, savedRemote = _G.game, _G.RemoteEvent
    local saved = {}
    for name, value in pairs(package.loaded) do
      if name:find('modifier_system', 1, true) or name == 'server.packages.modifier_system.api' then
        saved[name] = value; package.loaded[name] = nil
      end
    end
    local e = engine()
    _G.game, _G.RemoteEvent = e.game, e.remote
    local ok, err = pcall(function()
      local api = require('server.packages.modifier_system.api')
      for _ = 1, 2 do
        local owner, source, source2 = e.unit('owner'), e.unit('source'), e.unit('source2')
        local report = require('tools.probes.modifier_system_probe').run({
          isolated = true, isIsolated = function(u) return u == owner or u == source or u == source2 end,
          owner = owner, source = source, source2 = source2,
          api = api, cfg = require('common.rules.game_cfg'), evidence = 'offline', wait = e.wait,
          assets = { poison = 'test:poison', burn = 'test:burn', frost = 'test:frost',
            paralyze = 'test:paralyze', weak = 'test:weak' },
          log = function(line) e.logs[#e.logs + 1] = line end,
          dispose = function() owner:Destroy(); source:Destroy(); source2:Destroy() end,
        })
        assert.same({}, report.errors)
        assert.is_true(report.ok)
        assert.is_true(owner.destroyed and source.destroyed and source2.destroyed)
        for _, timer in ipairs(e.timers) do assert.is_true(timer.cancelled) end
      end
    end)
    _G.game, _G.RemoteEvent = savedGame, savedRemote
    for name in pairs(package.loaded) do
      if name:find('modifier_system', 1, true) or name == 'server.packages.modifier_system.api' then package.loaded[name] = nil end
    end
    for name, value in pairs(saved) do package.loaded[name] = value end
    if not ok then error(err) end
  end)

  it("test_run_rejects_unowned_targets_without_api_calls", function()
    local probe = require('tools.probes.modifier_system_probe')
    assert.error_matches(function() return probe.run({}) end, '隔离', nil, true)
  end)
end)
