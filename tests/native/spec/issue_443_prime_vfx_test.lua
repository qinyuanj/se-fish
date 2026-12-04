-- Issue #443：活体极品鱼与地面极品整鱼统一接入轻量化金色特效行为测试。
local GameCfg = require('common.rules.game_cfg')
local FishCustomAssets = require('common.cfg.fish_custom_assets')
local ServerRuntime = require('server.runtime.server_runtime')
local SpokeClock = require('common.rules.spoke_clock')
local Spoke = require('common.packages.spoke.api')
local Eui = require('tests.support.eui_double')
local ClientStore = require('client.store.client_store')
local RootView = require('client.views.root_view')
local CastSourceView = require('client.views.cast_source_view')

local function signal()
  local slots = {}
  return {
    Connect = function(_, fn)
      slots[#slots + 1] = fn
      return {
        Disconnect = function()
          for i = #slots, 1, -1 do
            if slots[i] == fn then table.remove(slots, i) end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(slots) }) do fn(...) end
    end,
  }
end

local function vec(x, y, z)
  return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, {
    __add = function(a, b) return vec(a.x + b.x, a.y + b.y, a.z + b.z) end,
  })
end

local function new_unit_factory(opts)
  opts = opts or {}
  local created = {}
  local next_id = 0
  local function create_unit(kind, props)
    if opts.fail_effect and kind == 'EffectUnit' then
      error('mock effect create failure')
    end
    next_id = next_id + 1
    local unit = {
      Id = next_id,
      UnitId = next_id,
      UnitType = kind,
      Destroyed = false,
      destroy_count = 0,
    }
    for k, v in pairs(props or {}) do unit[k] = v end
    unit.OnLiftedBegin, unit.OnLiftedEnd = signal(), signal()
    function unit:Destroy()
      self.destroy_count = self.destroy_count + 1
      if opts.throw_on_destroy_kind == self.UnitType then
        error('mock destroy failure: ' .. tostring(self.UnitType))
      end
      self.Destroyed = true
    end
    function unit:SetPosition(pos)
      self.Position = pos
    end
    if props and props.EnableController then
      local hc, died = signal(), signal()
      unit.Controller = {
        Health = 100, MaxHealth = 100, LiftedEnabled = true,
        HealthChanged = hc, Died = died,
        TakeDamage = function(self, amount)
          self.Health = math.max(0, self.Health - amount)
          hc:Fire(self.Health)
          if self.Health <= 0 then died:Fire() end
        end,
      }
    end
    created[#created + 1] = unit
    return unit
  end
  return create_unit, created
end

local function find_by_type(units, unit_type)
  local list = {}
  for _, u in ipairs(units) do
    if u.UnitType == unit_type then list[#list + 1] = u end
  end
  return list
end

describe('Issue #443 极品自定义鱼金色特效配置与判定', function()
  it('共享配置锁定 official://effect/432 且准确区分 37 种已导入极品与其余物种', function()
    assert.are.equal('official://effect/432', FishCustomAssets.PrimeVfx.EffectId)
    assert.are.equal('金光点点', FishCustomAssets.PrimeVfx.Name)
    assert.are.equal(-1, FishCustomAssets.PrimeVfx.Duration)
    assert.is_true(FishCustomAssets.PrimeVfx.ForceLoop)

    local prime_custom_count = 0
    local prime_unimported_count = 0
    for id, species in pairs(GameCfg.Fish) do
      local expected = species.Grade == 'rare' and FishCustomAssets.get_species_asset(id) ~= nil
      assert.are.equal(expected, FishCustomAssets.should_attach_prime_vfx(species), id .. ' 传 species 判定不一致')
      assert.are.equal(expected, FishCustomAssets.should_attach_prime_vfx(id, GameCfg.Fish), id .. ' 传 id 判定不一致')
      if species.Grade == 'rare' then
        if expected then
          prime_custom_count = prime_custom_count + 1
        else
          prime_unimported_count = prime_unimported_count + 1
        end
      end
    end
    assert.are.equal(37, prime_custom_count, '已导入 47 种中应包含 37 种极品鱼')
    assert.are.equal(5, prime_unimported_count, '未导入 9 种中应包含 5 种礁石空中极品鱼')
    assert.is_false(FishCustomAssets.should_attach_prime_vfx('eelMeat', GameCfg.Fish))
    assert.is_false(FishCustomAssets.should_attach_prime_vfx('garHead', GameCfg.Fish))
    assert.is_false(FishCustomAssets.should_attach_prime_vfx('worm', GameCfg.Fish))
  end)
end)

describe('Issue #443 活体极品自定义鱼金色特效生命周期', function()
  local saved, Carrier, FishTree

  before_each(function()
    saved = {
      game = rawget(_G, 'game'),
      Vector3 = rawget(_G, 'Vector3'),
      Color = rawget(_G, 'Color'),
      Quaternion = rawget(_G, 'Quaternion'),
    }
    _G.Vector3 = { New = vec }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    _G.Quaternion = { FromEulerAngles = function() return { x = 0, y = 0, z = 0 } end }
    Carrier = assert(loadfile('server/host/fish_carrier.lua'))()
    package.loaded['server.host.fish_carrier'] = Carrier
    FishTree = assert(loadfile('server/gameplay/fish/fish_tree.lua'))()
  end)

  after_each(function()
    _G.game, _G.Vector3 = saved.game, saved.Vector3
    _G.Color, _G.Quaternion = saved.Color, saved.Quaternion
    package.loaded['server.host.fish_carrier'] = nil
    package.loaded['server.gameplay.fish.fish_tree'] = nil
    Carrier.carriers = {}
  end)

  it('活体极品自定义鱼创建 EffectUnit，移动/举鱼/逃脱/AI 同步坐标，销毁显式释放且幂等', function()
    local create_unit, created = new_unit_factory()
    local now = 100
    FishTree.clock = {
      now = function() return now end,
      on_frame = Spoke.Trigger.new('TestPrimeLiveFrame'),
    }
    FishTree.World = { GetServerTime = function() return now end, CreateUnit = function(_, k, p) return create_unit(k, p) end }
    FishTree.CreateUnit = create_unit
    FishTree.cast = { PushState = function() end }

    local character = {
      Position = vec(10, 2, 20),
      Rotation = { GetForward = function() return vec(0, 0, 1) end },
      Controller = { Lift = function() end, LiftedEnabled = true },
    }
    local player = { UserId = 443, Character = character, CharacterAdded = signal(), CharacterRemoving = signal() }
    _G.game = {
      GetService = function(_, name)
        if name == 'World' then return FishTree.World end
        if name == 'Players' then return { GetPlayers = function() return { player } end } end
      end,
    }

    local fish = assert(FishTree:spawn_landed(player, { fishId = 'item7', mult = 1.2 }, vec(10, 2, 18)))
    local carrier = fish.carrier
    local vfx = carrier.prime_vfx
    assert.is_not_nil(vfx, '活体极品罗非鱼应创建 prime_vfx')
    assert.are.equal('EffectUnit', vfx.UnitType)
    assert.are.equal('official://effect/432', vfx.EffectId)
    assert.are.equal(-1, vfx.Duration)
    assert.is_true(vfx.ForceLoop)
    assert.is_nil(vfx.Parent, '不设 Parent 以免进入 SE 父跟随模式屏蔽 Position 同步')
    assert.are.equal(10, vfx.Position.x)

    -- 举鱼阶段移动鱼体位置，Carrier:update 应同步 prime_vfx
    carrier.body.OnLiftedBegin:Fire(character)
    assert.are.equal(FishTree.State.held, fish.State)
    carrier.body.Position = vec(14, 4, 22)
    Carrier:update(0.033)
    assert.are.equal(14, vfx.Position.x)
    assert.are.equal(4, vfx.Position.y)
    assert.are.equal(22, vfx.Position.z)

    -- 放下进入逃脱阶段，逃脱移动后 Carrier:update 继续同步
    assert.is_true(FishTree:drop(player))
    assert.are.equal(FishTree.State.escaping, fish.State)
    carrier.body.Position = vec(18, 2, 25)
    Carrier:update(0.033)
    assert.are.equal(18, vfx.Position.x)
    assert.are.equal(25, vfx.Position.z)

    -- sync_position 显式同步与 AI 托管 sync_ai_position 也同步 prime_vfx
    Carrier:sync_position(carrier, vec(21, 3, 27))
    assert.are.equal(21, vfx.Position.x)
    carrier.ai_owns_movement = true
    carrier.receiver.Position = vec(30, 5, 35)
    assert.is_true(Carrier:sync_ai_position(carrier))
    assert.are.equal(30, vfx.Position.x)
    assert.are.equal(5, vfx.Position.y)
    carrier.ai_owns_movement = false

    -- 移除/销毁鱼时显式销毁 EffectUnit，二次 despawn 安全无报错
    FishTree:remove(fish)
    assert.is_true(vfx.Destroyed)
    assert.are.equal(1, vfx.destroy_count)
    assert.is_nil(carrier.prime_vfx)
    Carrier:despawn(carrier)
    assert.are.equal(1, vfx.destroy_count)
    assert.are.equal(1, #find_by_type(created, 'EffectUnit'))
  end)

  it('活体非极品自定义鱼与未导入极品占位鱼不创建 EffectUnit，且未导入维持 ModelColor1', function()
    local create_unit, created = new_unit_factory()
    -- 普通自定义鱼
    local normal = assert(Carrier:spawn({ CreateUnit = create_unit, Position = vec(0, 2, 0), fish_id = 'tilapia', GravityEnabled = false }))
    assert.is_nil(normal.prime_vfx)
    assert.is_nil(normal.body.ModelColor1)
    -- 精英/首领自定义鱼
    local boss = assert(Carrier:spawn({ CreateUnit = create_unit, Position = vec(2, 2, 0), fish_id = 'fish56Boss', GravityEnabled = false }))
    assert.is_nil(boss.prime_vfx)
    -- 未导入官方占位极品鱼（极品巨脉蜻蜓）
    local unimported_prime = assert(Carrier:spawn({ CreateUnit = create_unit, Position = vec(4, 2, 0), fish_id = 'item87', GravityEnabled = false }))
    assert.is_nil(unimported_prime.prime_vfx)
    assert.is_not_nil(unimported_prime.body.ModelColor1)
    assert.are.equal(0, #find_by_type(created, 'EffectUnit'))

    Carrier:despawn(normal)
    Carrier:despawn(boss)
    Carrier:despawn(unimported_prime)
  end)

  it('EffectUnit 创建失败时静默降级不阻断活体极品鱼刷出', function()
    local create_unit = new_unit_factory({ fail_effect = true })
    local carrier = assert(Carrier:spawn({
      CreateUnit = create_unit, Position = vec(1, 2, 3), fish_id = 'item7', GravityEnabled = false,
    }))
    assert.is_not_nil(carrier.body)
    assert.is_nil(carrier.prime_vfx)
    Carrier:despawn(carrier)
  end)
end)

describe('Issue #443 地面极品整鱼特效与清理及边界隔离', function()
  local saved

  before_each(function()
    saved = {
      game = rawget(_G, 'game'),
      Vector3 = rawget(_G, 'Vector3'),
      Color = rawget(_G, 'Color'),
    }
    _G.Vector3 = { New = vec }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
  end)

  after_each(function()
    _G.game, _G.Vector3, _G.Color = saved.game, saved.Vector3, saved.Color
  end)

  local function start_ground_host(factory_opts)
    local create_unit, created = new_unit_factory(factory_opts)
    local clock = SpokeClock.new(1000)
    local players, data_of, events = {}, {}, {}
    local function get_re(_, name)
      events[name] = events[name] or {
        OnServerEvent = signal(),
        FireClient = function() end,
        FireAllClients = function() end,
      }
      return events[name]
    end
    local PlayerData = require('server.rules.player_data')
    local runtime = ServerRuntime.new({
      clock = clock,
      initial_now = 1000,
      remote = { get_re = get_re, check_recd = function() return false end },
      player_data = { get_data_inst = function(_, p) return data_of[p.UserId] end },
      players = function() return players end,
      create_unit = create_unit,
      bait_spots = { Enabled = false, Spots = {} },
    })
    runtime:start()
    runtime:mark_started()
    local function add_player(id, x, z)
      local p = {
        UserId = id, Name = 'p' .. id, attrs = {},
        Character = { Position = vec(x or 0, 0, z or 0), Size = { y = 2 } },
      }
      function p:SetAttribute(k, v) self.attrs[k] = v end
      function p:GetAttribute(k) return self.attrs[k] end
      local d = PlayerData.new(p)
      d:init()
      d.load_state = 'ready'
      d.Player = p
      data_of[id] = d
      players[#players + 1] = p
      runtime:on_player_added(p)
      runtime:on_save_ready(p, d)
      return p, d
    end
    return { runtime = runtime, clock = clock, created = created, add_player = add_player }
  end

  it('地面极品自定义整鱼挂载金色特效，拾取/超时回收/区域清理时显式销毁，非目标不挂载', function()
    local h = start_ground_host()
    local world = h.runtime:get_world()
    local p = h.add_player(4431, 10, 10)

    -- 1. 极品自定义整鱼 -> 创建 EffectUnit，拾取后显式销毁
    assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'item7', x = 10, y = 1, z = 10 }))
    local vfx_list = find_by_type(h.created, 'EffectUnit')
    assert.are.equal(1, #vfx_list)
    local vfx1 = vfx_list[1]
    assert.are.equal('official://effect/432', vfx1.EffectId)
    assert.are.equal(-1, vfx1.Duration)
    assert.is_true(vfx1.ForceLoop)
    assert.are.equal(10, vfx1.Position.x)
    assert.are.equal(1 + GameCfg.Loot.Height, vfx1.Position.y)

    local snap1 = world:ground_snapshot().list[1]
    assert.is_true(world:handle_item_bar_action(p, { action = 'Pickup', value = snap1.id }, true))
    assert.is_true(vfx1.Destroyed, '拾取地面极品整鱼后必须显式销毁特效')
    assert.is_true(snap1.unit.Destroyed)

    -- 2. 非极品整鱼、未导入极品占位鱼、部件/信物、鱼饵点均不创建 EffectUnit
    assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'tilapia', x = 12, y = 1, z = 10 }))
    assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'fish32Boss', x = 13, y = 1, z = 10 }))
    assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'item87', x = 14, y = 1, z = 10 }))
    assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'eelMeat', x = 15, y = 1, z = 10 }))
    assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'garHead', x = 16, y = 1, z = 10 }))
    assert.is_true(world:place_ground_item('fishPond', { kind = 'bait', itemId = 'worm', x = 17, y = 1, z = 10 }))
    assert.are.equal(1, #find_by_type(h.created, 'EffectUnit'), '非目标物品不得创建 EffectUnit')

    -- 核对未导入极品占位鱼 item87 仍保留 ModelColor1 染色
    local found_unimported_color = false
    for _, row in ipairs(world:ground_snapshot().list) do
      if row.itemId == 'item87' then
        found_unimported_color = row.unit and row.unit.ModelColor1 ~= nil
      end
    end
    assert.is_true(found_unimported_color, '未导入极品占位鱼地面整鱼应维持 ModelColor1 染色')

    -- 3. 区域清理（shutdown）时显式销毁残留的极品整鱼特效
    assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'item103', x = 18, y = 1, z = 10 }))
    local vfx_all = find_by_type(h.created, 'EffectUnit')
    assert.are.equal(2, #vfx_all)
    local vfx2 = vfx_all[2]
    assert.is_false(vfx2.Destroyed)
    h.runtime:shutdown()
    assert.is_true(vfx2.Destroyed, '区域清理后必须显式销毁地面极品特效')
  end)

  it('地面极品整鱼清理时特效销毁抛错不阻断整鱼销毁，且超时回收正常销毁特效', function()
    local h = start_ground_host({ throw_on_destroy_kind = 'EffectUnit' })
    local world = h.runtime:get_world()
    -- 放一条极品鱼再放满上限触发最早一条超时回收
    assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'item88', x = 1, y = 0, z = 1 }))
    local first_row = world:ground_snapshot().list[1]
    local cap = GameCfg.Loot.PerZoneCap
    for i = 1, cap do
      assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = 'tilapia', x = i + 2, y = 0, z = 1 }))
    end
    h.clock:advance(GameCfg.Loot.FlashBeforeRecycleSec + 1)
    assert.is_true(first_row.unit.Destroyed, '即使 EffectUnit:Destroy 抛错，整鱼单位也必须被独立销毁')
    assert.are.equal(1, first_row.prime_vfx.destroy_count)
    h.runtime:shutdown()
  end)

  it('边界隔离：烧烤点烤制极品鱼与礁石上钩预览极品企鹅均不叠挂 EffectUnit', function()
    -- 礁石上钩预览：item88（极品企鹅）只建 WorldUnit + LinkEffectUnit，不建 EffectUnit
    local clock = SpokeClock.new(0)
    local store, writer = ClientStore.new({ clock = clock })
    local root = Eui.node({ Name = 'UIRoot' })
    local cast_units = {}
    local view = RootView.mount(root, store, {
      services = {
        create_unit = function(kind, props)
          local unit = Eui.node({ Name = props.Name, UnitType = kind, Position = props.Position })
          cast_units[#cast_units + 1] = unit
          return unit
        end,
        reel = { active = function() return true end, progress = function() return 50 end },
      },
      hud = { CastSourceView.spec() },
      create_node = function(kind, props) return Eui.node({ Kind = kind, Name = props.Name, Parent = props.Parent }) end,
    })
    writer:ingest_event('CastState', {
      phase = 'hooked', castId = 443, fishId = 'item88', reelSession = 's443',
      hookPosition = { x = 880, y = 15, z = 144 },
    })
    assert.are.equal(2, #cast_units)
    assert.are.equal(0, #find_by_type(cast_units, 'EffectUnit'))
    view:dispose()

    -- 烧烤点烤鱼：使用 GrillRules.visual_props 校验极品鱼（item7）生成静态 WorldUnit 属性且不附带特效字段
    local GrillRules = require('server.gameplay.player_tree.grill_rules')
    local grill_props = GrillRules.visual_props(443, 'item7', 1.0, vec(0, 1, 0))
    assert.are.equal(FishCustomAssets.get_species_asset('item7').Mesh, grill_props.RenderMeshId)
    assert.is_nil(grill_props.ModelColor1)
    assert.is_nil(grill_props.EffectId)
  end)
end)
