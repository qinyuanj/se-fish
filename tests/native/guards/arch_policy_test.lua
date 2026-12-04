-- 架构分层与源码图共用一份声明；扫描与判定均可脱离引擎运行。
local Arch = require('tools.arch_policy')
local fs = require('tests.support.fs_fixture')

local function fixture_policy()
  return {
    levels = {
      { ids = { 'app.packages' } },
      { ids = { 'app.rules' } },
      { ids = { 'app.entry' } },
    },
    forbidden = {
      { name = 'no_entry_in_shared', from = { '^app%.rules' }, to = { '^app%.entry' } },
    },
  }
end

-- 真实仓库扫描只做一次：Arch.scan 只读仓库、每次返回新表，用例共享同一张图。
local scanned
local function scan_real()
  if not scanned then scanned = assert(Arch.scan('.', Arch.policy)) end
  return scanned
end

local function kinds(result)
  local out = {}
  for _, item in ipairs(result.violations) do out[#out + 1] = item.kind end
  table.sort(out)
  return out
end

describe('架构分层门禁', function()
  it('解码静态字符串转义并排除带空白的成员调用', function()
    assert.same({ 'app.rules.a', 'app.rules.b', 'app.rules.c', 'app.rules.d' }, Arch.requires([=[
      require('app.\x72ules.a')
      require("app.\114ules.b")
      local s = '' .. require('app.rules.c')
      local t = ''..require('app.rules.d')
      obj. require('app.entry.fake')
      obj :
        require('app.entry.fake2')
    ]=]))
  end)

  it('识别换行注释与长字符串参数，忽略字符串内的伪调用', function()
    assert.same({ 'app.rules.a', 'app.rules.b', 'app.rules.c', 'app.rules.d' }, Arch.requires([=[
      require
      -- 参数前允许注释
      ('app.rules.a')
      require [[app.rules.b]]
      require([==[app.rules.c]==])
      local ok, module = pcall(require, 'app.rules.d')
      other(require, 'app.entry.fake')
      local text = [[require('app.entry.fake')]]
    ]=]))
  end)

  it('拒绝模块直接加载自身', function()
    local result = Arch.check(fixture_policy(), {
      modules = { 'app.rules.a' },
      edges = { { from = 'app.rules.a', to = 'app.rules.a' } },
    })
    assert.is_false(result.ok)
    assert.same({ 'dependency_cycle' }, kinds(result))
  end)

  it('允许高层依赖低层并拒绝反向依赖和未分类模块', function()
    local policy = fixture_policy()
    local accepted = Arch.check(policy, {
      modules = { 'app.entry', 'app.rules.fish', 'app.rules.calc', 'app.packages.api' },
      edges = {
        { from = 'app.entry', to = 'app.rules.fish' },
        { from = 'app.rules.fish', to = 'app.packages.api' },
        { from = 'app.rules.calc', to = 'app.packages.api' },
      },
    })
    assert.is_true(accepted.ok, accepted.message)

    local rejected = Arch.check(policy, {
      modules = { 'app.rules.fish', 'app.entry', 'app.unknown' },
      edges = { { from = 'app.rules.fish', to = 'app.entry' } },
    })
    assert.is_false(rejected.ok)
    assert.same({ 'forbidden_dependency', 'layer_violation', 'unclassified_module' }, kinds(rejected))
  end)

  it('拒绝同层循环依赖和显式跨端禁向', function()
    local cyclic = Arch.check(fixture_policy(), {
      modules = { 'app.rules.a', 'app.rules.b' },
      edges = {
        { from = 'app.rules.a', to = 'app.rules.b' },
        { from = 'app.rules.b', to = 'app.rules.a' },
      },
    })
    assert.is_false(cyclic.ok)
    assert.same({ 'dependency_cycle' }, kinds(cyclic))

    local policy = fixture_policy()
    policy.forbidden = {
      { name = 'common_not_client', from = { '^app%.rules' }, to = { '^app%.entry' } },
    }
    local result = Arch.check(policy, {
      modules = { 'app.rules.a', 'app.entry' },
      edges = { { from = 'app.rules.a', to = 'app.entry' } },
    })
    assert.is_false(result.ok)
    assert.same({ 'forbidden_dependency', 'layer_violation' }, kinds(result))
  end)

  it('发现模块无环但命名空间投影成环的反向协作', function()
    local result = Arch.check(fixture_policy(), {
      modules = { 'app.rules.a.one', 'app.rules.a.two', 'app.rules.b.one', 'app.rules.b.two' },
      edges = {
        { from = 'app.rules.a.one', to = 'app.rules.b.one' },
        { from = 'app.rules.b.two', to = 'app.rules.a.two' },
      },
    })
    assert.is_false(result.ok)
    assert.same({ 'dependency_cycle' }, kinds(result))
  end)

  it('扫描真实 require，忽略注释字符串和 _trigger', function()
    local names = Arch.requires([[
      local A = require('common.number')
      local B = require("server.ability_api")
      -- require('client.NotReal')
      local text = "require('server.NotReal')"
      obj.require('client.NotReal')
    ]])
    assert.same({ 'common.number', 'server.ability_api' }, names)

    local graph = scan_real()
    assert.is_true(#graph.modules > 100)
    for _, id in ipairs(graph.modules) do
      assert.is_nil(id:match('^server%._trigger'))
    end
  end)

  it('真实业务模块全部分类且无反向依赖或循环', function()
    local graph = scan_real()
    local result = Arch.check(Arch.policy, graph)
    assert.is_true(result.ok, result.message)
  end)

  it('列出源码中已不存在的分层声明', function()
    local policy = fixture_policy()
    policy.levels[2].modules = { 'app.gone', 'app.kept' }
    assert.same({ 'app.entry', 'app.gone' }, Arch.stale(policy, {
      modules = { 'app.packages', 'app.rules.fish', 'app.kept' },
    }))
  end)

  it('真实分层声明的模块与命名空间都在源码中', function()
    assert.same({}, Arch.stale(Arch.policy, scan_real()))
  end)

  it('三端与 tools 不得 require 测试代码', function()
    local result = Arch.check(Arch.policy, {
      modules = { 'common.rules.number' },
      edges = {
        { from = 'common.rules.number', to = 'tests.support.baseline' },
        { from = 'tools.gen_config_anchor_probe', to = 'tests.support.zone_fixtures' },
        { from = 'tests.support.baseline', to = 'tests.support.zone_fixtures' },
      },
    })
    assert.is_false(result.ok)
    local found = {}
    for _, item in ipairs(result.violations) do found[#found + 1] = item.rule .. ': ' .. item.from end
    assert.same({ 'no_test_imports: common.rules.number', 'no_test_imports: tools.gen_config_anchor_probe' }, found)
  end)

  describe('扫描 tools 对测试代码的依赖', function()
    local root = fs.repo_root() .. '/tmp/arch-policy-test'
    after_each(function() fs.rmrf(root) end)

    it('tools 只贡献依赖边，不进分层名单', function()
      fs.rmrf(root)
      fs.mkdirp(root .. '/client')
      fs.mkdirp(root .. '/server')
      fs.mkdirp(root .. '/common/rules')
      fs.write_file(root .. '/common/rules/number.lua', 'return {}\n')
      fs.write_file(root .. '/tools/probes/gen.lua',
        "local Fixtures = require('tests.support.zone_fixtures')\nlocal Number = require('common.rules.number')\n")
      local result = Arch.check(Arch.policy, assert(Arch.scan(root, Arch.policy)))
      assert.is_false(result.ok)
      assert.equals('forbidden_dependency: tools.probes.gen -> tests.support.zone_fixtures', result.message)
    end)
  end)

  it('三端正式业务与 tools 不得 require 三端 Studio 测试层，测试层允许单向依赖正式层且不跨端', function()
    local allowed = Arch.check(Arch.policy, {
      modules = {
        'common.rules.number', 'common.test.framework', 'server.runtime.server_runtime', 'server.test.e2e_test',
        'client.main', 'client.test.e2e_client',
      },
      edges = {
        { from = 'server.test.e2e_test', to = 'common.test.framework' },
        { from = 'server.test.e2e_test', to = 'server.runtime.server_runtime' },
        { from = 'client.test.e2e_client', to = 'common.test.framework' },
        { from = 'client.test.e2e_client', to = 'client.main' },
      },
    })
    assert.is_true(allowed.ok, allowed.message)

    local rejected = Arch.check(Arch.policy, {
      modules = {
        'common.rules.number', 'common.test.framework', 'server.runtime.server_runtime', 'server.test.e2e_test',
        'client.main', 'client.test.e2e_client',
      },
      edges = {
        { from = 'server.runtime.server_runtime', to = 'server.test.e2e_test' },
        { from = 'client.main', to = 'common.test.framework' },
        { from = 'tools.cli', to = 'common.test.framework' },
        { from = 'server.test.e2e_test', to = 'client.test.e2e_client' },
        { from = 'client.test.e2e_client', to = 'server.test.e2e_test' },
      },
    })
    assert.is_false(rejected.ok)
    local by_rule = {}
    for _, item in ipairs(rejected.violations) do
      if item.kind == 'forbidden_dependency' then
        by_rule[item.rule .. ':' .. item.from] = true
      end
    end
    assert.is_true(by_rule['no_studio_test_imports:server.runtime.server_runtime'])
    assert.is_true(by_rule['no_studio_test_imports:client.main'])
    assert.is_true(by_rule['no_studio_test_imports:tools.cli'])
    assert.is_true(by_rule['server_not_client:server.test.e2e_test'])
    assert.is_true(by_rule['client_not_server:client.test.e2e_client'])
  end)

  it('禁止业务模块 require 四个官方包的非 api 内部模块，仅放行 api 与包内互访', function()
    local allowed = Arch.check(Arch.policy, {
      modules = {
        'server.host.fish_ai',
        'server.host.modifier_leaf',
        'server.host.attr_leaf',
        'server.host.ability_api',
        'client.main',
        'server.packages.official_ai_feature.api',
        'server.packages.official_ai_feature.official_ai_feature',
        'server.packages.official_ai_feature.behavior_runtime',
        'server.packages.modifier_system.api',
        'server.packages.attr_rule.api',
        'server.packages.ability_system.api',
        'client.packages.ability_system.api',
      },
      edges = {
        { from = 'server.host.fish_ai', to = 'server.packages.official_ai_feature.api' },
        { from = 'server.host.modifier_leaf', to = 'server.packages.modifier_system.api' },
        { from = 'server.host.attr_leaf', to = 'server.packages.attr_rule.api' },
        { from = 'server.host.ability_api', to = 'server.packages.ability_system.api' },
        { from = 'client.main', to = 'client.packages.ability_system.api' },
        { from = 'server.packages.official_ai_feature.official_ai_feature',
          to = 'server.packages.official_ai_feature.behavior_runtime' },
      },
    })
    assert.is_true(allowed.ok, allowed.message)

    local rejected = Arch.check(Arch.policy, {
      modules = {
        'server.gameplay.fish.phases.combat',
        'server.gameplay.shared.entity_effects',
        'server.host.fish_ai',
        'server.host.modifier_leaf',
        'server.host.attr_leaf',
        'server.host.ability_api',
        'client.main',
        'server.packages.official_ai_feature.behavior_runtime',
        'server.packages.modifier_system.api',
        'common.packages.modifier_system.config',
        'server.packages.attr_rule.AttrUnit',
        'server.packages.ability_system.sub_ability',
        'server.packages.ability_system.anchor_logic',
        'client.packages.ability_system.ui.UIManager',
      },
      edges = {
        { from = 'server.gameplay.fish.phases.combat', to = 'server.packages.official_ai_feature.behavior_runtime' },
        { from = 'server.host.fish_ai', to = 'server.packages.ability_system.sub_ability' },
        { from = 'server.host.modifier_leaf', to = 'common.packages.modifier_system.config' },
        { from = 'server.host.attr_leaf', to = 'server.packages.attr_rule.AttrUnit' },
        { from = 'server.host.ability_api', to = 'server.packages.ability_system.sub_ability' },
        { from = 'server.host.ability_api', to = 'server.packages.ability_system.anchor_logic' },
        { from = 'client.main', to = 'client.packages.ability_system.ui.UIManager' },
        { from = 'tools.cli', to = 'server.packages.official_ai_feature.behavior_runtime' },
        { from = 'server.gameplay.shared.entity_effects', to = 'server.packages.modifier_system.api' },
      },
    })
    assert.is_false(rejected.ok)
    local by_edge = {}
    local by_gameplay_edge = {}
    for _, item in ipairs(rejected.violations) do
      if item.kind == 'forbidden_dependency' and item.rule == 'no_official_package_internals' then
        by_edge[item.from .. ' -> ' .. item.to] = true
      elseif item.kind == 'forbidden_dependency' and item.rule == 'no_gameplay_direct_official_packages' then
        by_gameplay_edge[item.from .. ' -> ' .. item.to] = true
      end
    end
    assert.is_true(by_edge['server.gameplay.fish.phases.combat -> server.packages.official_ai_feature.behavior_runtime'])
    assert.is_true(by_edge['server.host.fish_ai -> server.packages.ability_system.sub_ability'])
    assert.is_true(by_edge['server.host.modifier_leaf -> common.packages.modifier_system.config'])
    assert.is_true(by_edge['server.host.attr_leaf -> server.packages.attr_rule.AttrUnit'])
    assert.is_true(by_edge['server.host.ability_api -> server.packages.ability_system.sub_ability'])
    assert.is_true(by_edge['server.host.ability_api -> server.packages.ability_system.anchor_logic'])
    assert.is_true(by_edge['client.main -> client.packages.ability_system.ui.UIManager'])
    assert.is_true(by_edge['tools.cli -> server.packages.official_ai_feature.behavior_runtime'])
    assert.is_true(by_gameplay_edge['server.gameplay.shared.entity_effects -> server.packages.modifier_system.api'])
  end)

  it('禁止包外模块深 require spoke 或 spoke_eggy 内部模块，仅放行 api 与包内互访', function()
    local allowed = Arch.check(Arch.policy, {
      modules = {
        'common.rules.spoke_clock',
        'client.views.root_view',
        'server.gameplay.player_tree.player_tree',
        'common.packages.spoke.api',
        'common.packages.spoke.runtime.spoke_runtime',
        'common.packages.spoke_eggy.api',
      },
      edges = {
        { from = 'common.rules.spoke_clock', to = 'common.packages.spoke.api' },
        { from = 'client.views.root_view', to = 'common.packages.spoke.api' },
        { from = 'client.views.root_view', to = 'common.packages.spoke_eggy.api' },
        { from = 'server.gameplay.player_tree.player_tree', to = 'common.packages.spoke.api' },
        { from = 'common.packages.spoke.api', to = 'common.packages.spoke.runtime.spoke_runtime' },
        { from = 'common.packages.spoke_eggy.api', to = 'common.packages.spoke.api' },
      },
    })
    assert.is_true(allowed.ok, allowed.message)

    local rejected = Arch.check(Arch.policy, {
      modules = {
        'common.rules.spoke_clock',
        'client.store.client_store',
        'server.gameplay.player_tree.player_tree',
        'common.packages.spoke.runtime.spoke_runtime',
        'common.packages.spoke.reactive.state',
        'common.packages.spoke_eggy.internal',
      },
      edges = {
        { from = 'common.rules.spoke_clock', to = 'common.packages.spoke.runtime.spoke_runtime' },
        { from = 'client.store.client_store', to = 'common.packages.spoke.reactive.state' },
        { from = 'server.gameplay.player_tree.player_tree', to = 'common.packages.spoke.runtime.spoke_runtime' },
        { from = 'tools.cli', to = 'common.packages.spoke_eggy.internal' },
      },
    })
    assert.is_false(rejected.ok)
    local by_edge = {}
    for _, item in ipairs(rejected.violations) do
      if item.kind == 'forbidden_dependency' and item.rule == 'no_spoke_internals' then
        by_edge[item.from .. ' -> ' .. item.to] = true
      end
    end
    assert.is_true(by_edge['common.rules.spoke_clock -> common.packages.spoke.runtime.spoke_runtime'])
    assert.is_true(by_edge['client.store.client_store -> common.packages.spoke.reactive.state'])
    assert.is_true(by_edge['server.gameplay.player_tree.player_tree -> common.packages.spoke.runtime.spoke_runtime'])
    assert.is_true(by_edge['tools.cli -> common.packages.spoke_eggy.internal'])
  end)

  it('L2 同秩隔离：store 与 views 互不直接依赖，fish.behaviors 不依赖其他 gameplay 模块', function()
    local allowed = Arch.check(Arch.policy, {
      modules = {
        'client.main',
        'client.store.client_store',
        'client.views.root_view',
        'server.gameplay.fish.behaviors.gar',
        'server.gameplay.fish.behaviors.kit',
        'server.gameplay.fish.phases.combat',
        'server.gameplay.fish.behaviors.registry',
      },
      edges = {
        { from = 'client.main', to = 'client.store.client_store' },
        { from = 'client.main', to = 'client.views.root_view' },
        { from = 'server.gameplay.fish.behaviors.gar', to = 'server.gameplay.fish.behaviors.kit' },
        { from = 'server.gameplay.fish.phases.combat', to = 'server.gameplay.fish.behaviors.registry' },
      },
    })
    assert.is_true(allowed.ok, allowed.message)

    local rejected = Arch.check(Arch.policy, {
      modules = {
        'client.store.client_store',
        'client.views.root_view',
        'server.gameplay.fish.behaviors.gar',
        'server.gameplay.fish.phases.combat',
        'server.gameplay.fish.fish_tree',
      },
      edges = {
        { from = 'client.store.client_store', to = 'client.views.root_view' },
        { from = 'client.views.root_view', to = 'client.store.client_store' },
        { from = 'server.gameplay.fish.behaviors.gar', to = 'server.gameplay.fish.phases.combat' },
        { from = 'server.gameplay.fish.behaviors.gar', to = 'server.gameplay.fish.fish_tree' },
      },
    })
    assert.is_false(rejected.ok)
    local by_rule = {}
    for _, item in ipairs(rejected.violations) do
      if item.kind == 'forbidden_dependency' then
        by_rule[item.rule .. ':' .. item.from .. '->' .. item.to] = true
      end
    end
    assert.is_true(by_rule['store_no_views:client.store.client_store->client.views.root_view'])
    assert.is_true(by_rule['views_no_direct_store:client.views.root_view->client.store.client_store'])
    assert.is_true(by_rule['fish_behaviors_no_other_gameplay:server.gameplay.fish.behaviors.gar->server.gameplay.fish.phases.combat'])
    assert.is_true(by_rule['fish_behaviors_no_other_gameplay:server.gameplay.fish.behaviors.gar->server.gameplay.fish.fish_tree'])
  end)

  it('L2 server.gameplay 三子树隔离：fish 与 shared 互不依赖且均不得反向依赖 player_tree', function()
    local allowed = Arch.check(Arch.policy, {
      modules = {
        'server.gameplay.player_tree.player_tree',
        'server.gameplay.player_tree.player_life_combat',
        'server.gameplay.shared.life_facade',
        'server.gameplay.shared.shared_world_tree',
        'server.gameplay.fish.fish_tree',
        'server.gameplay.fish.phases.combat',
      },
      edges = {
        { from = 'server.gameplay.player_tree.player_life_combat', to = 'server.gameplay.shared.life_facade' },
        { from = 'server.gameplay.player_tree.player_tree', to = 'server.gameplay.shared.shared_world_tree' },
        { from = 'server.gameplay.fish.fish_tree', to = 'server.gameplay.fish.phases.combat' },
      },
    })
    assert.is_true(allowed.ok, allowed.message)

    local rejected = Arch.check(Arch.policy, {
      modules = {
        'server.gameplay.fish.fish_tree',
        'server.gameplay.fish.phases.combat',
        'server.gameplay.shared.life_facade',
        'server.gameplay.shared.entity_effects',
        'server.gameplay.player_tree.player_tree',
      },
      edges = {
        { from = 'server.gameplay.fish.phases.combat', to = 'server.gameplay.player_tree.player_tree' },
        { from = 'server.gameplay.shared.life_facade', to = 'server.gameplay.player_tree.player_tree' },
        { from = 'server.gameplay.fish.fish_tree', to = 'server.gameplay.shared.entity_effects' },
        { from = 'server.gameplay.shared.entity_effects', to = 'server.gameplay.fish.fish_tree' },
      },
    })
    assert.is_false(rejected.ok)
    local by_rule = {}
    for _, item in ipairs(rejected.violations) do
      if item.kind == 'forbidden_dependency' then
        by_rule[item.rule .. ':' .. item.from .. '->' .. item.to] = true
      end
    end
    assert.is_true(by_rule['gameplay_subtrees_no_reverse_dep:server.gameplay.fish.phases.combat->server.gameplay.player_tree.player_tree'])
    assert.is_true(by_rule['gameplay_subtrees_no_reverse_dep:server.gameplay.shared.life_facade->server.gameplay.player_tree.player_tree'])
    assert.is_true(by_rule['gameplay_fish_no_shared:server.gameplay.fish.fish_tree->server.gameplay.shared.entity_effects'])
    assert.is_true(by_rule['gameplay_shared_no_fish:server.gameplay.shared.entity_effects->server.gameplay.fish.fish_tree'])
  end)

  it('源码图 levels 与门禁声明一致且 packages 最底', function()
    local handle = assert(io.open('policy.edn', 'rb'))
    local text = handle:read('*a')
    handle:close()
    local expected = Arch.levels_edn(Arch.policy)
    assert.is_true(text:find(expected, 1, true) ~= nil, expected)
    assert.equals(':levels [[:client.packages :server.packages :common.packages]', expected:sub(1, 61))
  end)
end)
