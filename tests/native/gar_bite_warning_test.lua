-- 迁移自 tests/gameplay/gar_bite_warning_test.lua（#85）；行为契约原文见 #134、#141。
-- 失败方式：

local Eui = require('tests.support.eui_double')
local ClientStore = require('client.store.client_store')
local RootView = require('client.views.root')
local FishCombatView = require('client.views.fish_combat')
local SpokeClock = require('common.rules.spoke_clock')
local GarBiteNotice = require('common.rules.gar_bite_notice')
local GameCfg = require('common.rules.game_cfg')

describe('鳄雀鳝上钩预警表现（GarBiteWarning -> FishCombatView）', function()
  local env

  local function mountView()
    local clock = SpokeClock.new(100)
    local store, writer = ClientStore.new({ clock = clock })
    local root = Eui.node({ Name = 'UIRoot' })
    local created = {}
    local view = RootView.mount(root, store, {
      services = {
        create_scene_node_at = function(pos, name)
          local node = Eui.node({ Name = name, Kind = 'EUISceneNode', Position = pos })
          node.IsSceneNode = true
          created[#created + 1] = node
          return node
        end,
      },
      create_node = function(kind, props)
        local node = Eui.node(props or {})
        node.UnitType = kind
        created[#created + 1] = node
        return node
      end,
      docks = {
        fish_warning = FishCombatView.warning_spec(),
      },
    })
    return { clock = clock, store = store, writer = writer, root = root, view = view, created = created }
  end

  local function aliveWarnings()
    local out = {}
    for _, node in ipairs(env.created) do
      if not node.Destroyed and type(node.Name) == 'string' and node.Name:find('FishWarn_', 1, true) == 1 then
        out[#out + 1] = node
      end
    end
    return out
  end

  local function findWarning(id)
    local target = 'FishWarn_' .. tostring(id)
    for _, node in ipairs(env.created) do
      if not node.Destroyed and node.Name == target then return node end
    end
  end

  before_each(function()
    env = mountView()
    env.cfg = GameCfg.FishCombat.gar
  end)

  after_each(function()
    if env and env.view then env.view:dispose() end
    env = nil
  end)

  local function lockNotice(fishId, fx, fz)
    return GarBiteNotice.lock(fishId, { x = 1, y = 2, z = 3 }, fx, fz, env.cfg.BiteRange,
      env.cfg.HeadHalfAngleDeg, env.cfg.BiteCooldownSec)
  end

  it('test_invalid_payload_ignored_and_asset_failure_does_not_block_next_round', function()
    assert.is_false(GarBiteNotice.valid(nil))
    assert.is_false(GarBiteNotice.valid(GarBiteNotice.lock(5, { x = 0 / 0, y = 0, z = 0 }, 1, 0, 2.5, 90, 1.5)))
    assert.is_false(GarBiteNotice.valid(GarBiteNotice.lock(5, { x = 0, y = 0, z = 0 }, 1, 0, 0, 90, 1.5)))
    assert.is_false(GarBiteNotice.valid(GarBiteNotice.lock(5, { x = 0, y = 0, z = 0 }, 1, 0, 2.5, 90, -1)))

    assert.is_false(env.writer:ingest_event('FishCombatState', nil))
    assert.is_true(env.writer:ingest_event('FishCombatState', {
      warnings = { 'bad', { fishId = 5, kind = 'lock' } },
    }))
    assert.same(0, #aliveWarnings())

    local valid = lockNotice(5, 1, 0)
    assert.is_true(GarBiteNotice.valid(valid))
    assert.is_true(env.writer:ingest_event('FishCombatState', {
      warnings = { { id = 5, fishId = 5, kind = valid.kind, range = valid.range, position = valid.position } },
    }))
    assert.same(1, #aliveWarnings())
    assert.is_not_nil(findWarning(5))
  end)

  it('test_jump_circle_consumer_places_full_landing_warning_and_clears', function()
    local warnCfg = env.cfg.Warning
    assert.same('official://preset/7191', warnCfg.CirclePreset)
    assert.same(10, warnCfg.CircleRadius)
    for _, radius in ipairs({ 5, 10 }) do
      local payload = GarBiteNotice.lock(141, { x = 15, y = 2, z = 30 }, 0, 1, radius, 180, 1.5)
      payload.move, payload.shape = 'jump', 'circle'
      assert.is_true(GarBiteNotice.valid(payload))
      assert.same(radius == 5 and 0.5 or 1, payload.range / warnCfg.CircleRadius)

      assert.is_true(env.writer:ingest_event('FishCombatState', {
        warnings = { { id = 141, fishId = 141, move = 'jump', shape = 'circle', range = radius, position = payload.position } },
      }))
      local node = findWarning(141)
      assert.is_not_nil(node)
      assert.is_true(node.Visible)

      assert.is_true(GarBiteNotice.valid(GarBiteNotice.clear(141, 'cancel')))
      assert.is_true(env.writer:ingest_event('FishCombatState', { warnings = {} }))
      assert.is_true(node.Destroyed)
      assert.is_nil(findWarning(141))
    end
  end)

  it('test_rain_effect_is_distinct_and_cleared_with_warning', function()
    assert.is_string(GameCfg.FishCombat.dragon.RainEffect)
    assert.is_not.same(env.cfg.Warning.EffectPreset, GameCfg.FishCombat.dragon.RainEffect)
    local payload = lockNotice(8, 0, 1)
    payload.move = 'rain'
    assert.is_true(GarBiteNotice.valid(payload))

    assert.is_true(env.writer:ingest_event('FishCombatState', {
      warnings = { { id = 8, fishId = 8, move = 'rain', kind = 'lock', position = payload.position } },
    }))
    local node = findWarning(8)
    assert.is_not_nil(node)
    assert.is_true(env.writer:ingest_event('FishCombatState', { warnings = {} }))
    assert.is_true(node.Destroyed)
    assert.same(0, #aliveWarnings())
  end)

  it('test_relock_replaces_and_clear_hides', function()
    local pos = { x = 1, y = 2, z = 3 }
    assert.is_true(env.writer:ingest_event('FishCombatState', {
      warnings = { { id = 5, fishId = 5, kind = 'lock', yaw = 0, position = pos } },
    }))
    assert.same(1, #aliveWarnings())
    local first = findWarning(5)

    assert.is_true(env.writer:ingest_event('FishCombatState', {
      warnings = { { id = 5, fishId = 5, kind = 'lock', yaw = math.pi, position = pos } },
    }))
    assert.same(1, #aliveWarnings())
    assert.same(first, findWarning(5))

    assert.is_true(env.writer:ingest_event('FishCombatState', { warnings = {} }))
    assert.is_true(first.Destroyed)
    assert.same(0, #aliveWarnings())
  end)

  it('test_timeout_fallback_only_hides_its_own_round', function()
    local pos = { x = 1, y = 2, z = 3 }
    assert.is_true(env.writer:ingest_event('FishCombatState', {
      warnings = { { id = '5:1', fishId = 5, kind = 'lock', position = pos } },
    }))
    local round1 = findWarning('5:1')
    assert.is_not_nil(round1)

    assert.is_true(env.writer:ingest_event('FishCombatState', {
      warnings = {
        { id = '5:1', fishId = 5, kind = 'lock', position = pos },
        { id = '5:2', fishId = 5, kind = 'lock', position = pos },
      },
    }))
    local round2 = findWarning('5:2')
    assert.is_not_nil(round2)

    assert.is_true(env.writer:ingest_event('FishCombatState', {
      warnings = { { id = '5:2', fishId = 5, kind = 'lock', position = pos } },
    }))
    assert.is_true(round1.Destroyed)
    assert.is_nil(round2.Destroyed)
    assert.is_not_nil(findWarning('5:2'))

    assert.is_true(env.writer:ingest_event('FishCombatState', { warnings = {} }))
    assert.is_true(round2.Destroyed)
    assert.same(0, #aliveWarnings())
  end)
end)

describe('fish_warning_geometry.warn（预警几何边界）', function()
  local Geometry = require('client.views.fish_warning_geometry')
  local zero = { x = 0, y = 0, z = 0 }

  local function approx(actual, expected)
    assert.near(expected, actual, 1e-9)
  end

  it('缺少合法坐标时返回 nil', function()
    for _, case in ipairs({
      { nil, 'circle' },
      { 'not-a-table', 'cone' },
      { { position = { x = 1, y = 2 } }, 'line' },
      { { position = { x = 0 / 0, y = 1, z = 1 } }, 'circle' },
    }) do
      assert.is_nil(Geometry.warn(case[1], case[2]))
    end
  end)

  it('圆形按射程铺 8 个等角边界点，射程非法回落到 3', function()
    local geom = Geometry.warn({ position = { x = 1, y = 2, z = 3 }, range = 10 }, 'circle')
    assert.are.equal('circle', geom.shape)
    assert.are.equal(8, #geom.edges)
    approx(geom.center.x, 1)
    approx(geom.center.y, 2.1)
    approx(geom.center.z, 3)
    for _, p in ipairs(geom.edges) do
      approx(math.sqrt((p.x - 1) ^ 2 + (p.z - 3) ^ 2), 10)
      approx(p.y, 2.1)
    end
    for _, bad_range in ipairs({ -5, 0 / 0 }) do
      local fallback = Geometry.warn({ position = zero, range = bad_range }, 'circle')
      approx(math.sqrt(fallback.edges[1].x ^ 2 + fallback.edges[1].z ^ 2), 3)
    end
  end)

  it('线段按无落点/有落点/过近落点与宽度定向定长', function()
    local plain = Geometry.warn({ position = zero, range = 10, yaw = 0 }, 'line')
    assert.are.equal('line', plain.shape)
    assert.are.equal(8, #plain.edges)
    approx(plain.center.z, 5)
    approx(plain.center.y, 0.1)
    for _, p in ipairs(plain.edges) do
      assert.is_true(p.x == p.x and p.z == p.z and math.abs(p.x) < math.huge and math.abs(p.z) < math.huge)
    end

    local landed = Geometry.warn({ position = zero, range = 4, yaw = 0, landingPoint = { x = 0, y = 0, z = 20 } }, 'line')
    assert.are.equal(12, #landed.edges)
    approx(landed.center.z, 10)

    local too_near = Geometry.warn({ position = zero, range = 10, yaw = 0, landingPoint = { x = 0, y = 0, z = 0.00001 } }, 'line')
    approx(too_near.center.z, 5)
    assert.are.equal(8, #too_near.edges)

    local wide = Geometry.warn({ position = zero, range = 10, yaw = 0, width = 4 }, 'line')
    approx(wide.edges[1].x, -4)
    approx(wide.edges[2].x, 4)

    -- 落点与 yaw 不一致时左右边界仍垂直于真实方向且半宽精确等于 width
    for _, c in ipairs({
      { yaw = 0, landing = { x = 10, y = 0, z = 0 }, width = 3 },
      { yaw = 0, landing = { x = 6, y = 0, z = 8 }, width = 2.5 },
      { yaw = math.pi / 2, landing = { x = -3, y = 0, z = 4 }, width = 4 },
    }) do
      local geom = Geometry.warn({ position = zero, range = 5, yaw = c.yaw, landingPoint = c.landing, width = c.width }, 'line')
      local len = math.sqrt(c.landing.x ^ 2 + c.landing.z ^ 2)
      local hx, hz = c.landing.x / len, c.landing.z / len
      for _, pair in ipairs({
        { geom.edges[1], geom.edges[2] },
        { geom.edges[#geom.edges - 2], geom.edges[#geom.edges - 1] },
      }) do
        local dx, dz = pair[2].x - pair[1].x, pair[2].z - pair[1].z
        approx(math.sqrt(dx * dx + dz * dz), c.width * 2)
        approx(dx * hx + dz * hz, 0)
      end
    end
  end)

  it('扇形默认半角 60 度、随朝向旋转，非法半角与朝向走默认值', function()
    local geom = Geometry.warn({ position = zero, range = 10 }, 'cone')
    assert.are.equal('cone', geom.shape)
    assert.are.equal(7, #geom.edges)
    approx(geom.center.z, 5.5)
    approx(geom.edges[1].x, math.sin(math.rad(-60)) * 5)
    approx(geom.edges[1].z, math.cos(math.rad(-60)) * 5)

    local rotated = Geometry.warn({ position = zero, range = 10, yaw = math.pi / 2 }, 'cone')
    approx(rotated.center.x, 5.5)
    local fallback = Geometry.warn({ position = zero, range = 10, yaw = 0 / 0, halfAngleDeg = -1 }, 'cone')
    assert.are.equal(7, #fallback.edges)
    approx(fallback.center.z, 5.5)
  end)
end)
