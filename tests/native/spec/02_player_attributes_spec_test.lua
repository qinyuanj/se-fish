-- 验收条款 2-01～2-09 / 2-12～2-17（docs/acceptance/02-player-attributes.md）：
-- 覆盖血量上限/体型/移速基础值与药水线性成长上限、饥饿衰减与饥饿致死、药水存档重连持久化、
-- 虚弱在药水加成后乘 0.5、物品正/负恢复规则（含濒死锁血）、道具栏与背包持有核废料桶持续伤害与濒死锁血。
local GameCfg = require('common.rules.game_cfg')
local AttrModel = require('common.rules.attr_model')
local LifeHost = require('tests.support.life_host')
local SpecFixture = require('tests.support.spec_player_fixture')
local ServerRuntime = require('server.runtime.server_runtime')

local POTION_SPEED = 'item167'
local POTION_BIG = 'item168'
local NUCLEAR_BARREL = 'item126'
local TECH_BAIT = 'item119' -- 科技假饵：EatPercent = -20

describe('条款 2-01～2-09 / 2-12～2-17：玩家属性规则', function()
  local host, saved_vec3

  before_each(function()
    saved_vec3 = rawget(_G, 'Vector3')
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    host = LifeHost.start({ now = 100 })
  end)

  after_each(function()
    if host then host:shutdown() end
    host = nil
    _G.Vector3 = saved_vec3
  end)

  local function join_player(uid)
    local p = SpecFixture.make_player(uid, 0, 0)
    local ctrl = p.Character.Controller
    function ctrl:TakeDamage(amount)
      self.Health = math.max(0, self.Health - amount)
      self.HealthChanged:Fire(self.Health)
      if self.Health <= 0 then
        self.Died:Fire()
      end
    end
    function ctrl:Reborn()
      self.Health = self.MaxHealth
      self.OnReborn:Fire()
    end
    local data = host:add(p)
    return p, data
  end

  local function set_potions(player, _data, item_id, count)
    local tree = host.runtime:get_player_tree(player.UserId)
    tree:set_potion_count(item_id, count)
    host.runtime:apply_player_growth(player)
    tree:sync_controller_max_health()
  end

  it('2-01 / 2-02 / 2-03 / 2-04 / 2-17 血量上限基础 300、体型基础 1 倍，变大药水线性累加 +60/+0.2 并于 10 瓶封顶 900/3 倍', function()
    local p, data = join_player(2001)
    assert.are.equal(300, p.Character.Controller.MaxHealth)
    assert.are.equal(300, p:GetAttribute('MaxHealth'))
    assert.is_near(1.0, p.Character:GetScale().x, 1e-6)

    -- 逐瓶检验线性累加（不是复利 300 * 1.2^n）
    for n = 1, 10 do
      set_potions(p, data, POTION_BIG, n)
      local expected_hp = 300 + 60 * n
      local expected_scale = 1.0 + 0.2 * n
      assert.are.equal(expected_hp, p.Character.Controller.MaxHealth)
      assert.are.equal(expected_hp, host.runtime:get_player_tree(p.UserId).memos.max_health:now())
      assert.is_near(expected_scale, p.Character:GetScale().x, 1e-6)
      if n >= 2 then
        local compound_hp = math.floor(300 * (1.2 ^ n) + 0.5)
        assert.are_not.equal(compound_hp, p.Character.Controller.MaxHealth)
      end
    end

    -- 超过 10 瓶仍严格封顶 900 / 3.0 倍
    local capped = AttrModel.plan({ bodyPotions = 15 })
    assert.are.equal(900, capped.body.Health)
    assert.is_near(3.0, capped.body.Scale, 1e-6)
    set_potions(p, data, POTION_BIG, 15)
    assert.are.equal(900, p.Character.Controller.MaxHealth)
    assert.is_near(3.0, p.Character:GetScale().x, 1e-6)
  end)

  it('2-05 / 2-06 / 2-17 加速药水按基础移速线性累加 +10%，20 瓶封顶为基础值 3 倍', function()
    local p, data = join_player(2002)
    local base_speed = p.Character.Controller.WalkSpeed
    assert.is_true(base_speed > 0)

    for _, n in ipairs({ 1, 2, 5, 10, 20 }) do
      set_potions(p, data, POTION_SPEED, n)
      local expected = base_speed * (1 + 0.1 * n)
      assert.is_near(expected, p.Character.Controller.WalkSpeed, 1e-5)
      if n == 2 then
        -- 排除复利：base * 1.1^2 = 1.21 * base != 1.20 * base
        assert.is_true(math.abs(p.Character.Controller.WalkSpeed - base_speed * 1.21) > 1e-3)
      end
    end
    assert.is_near(base_speed * 3, p.Character.Controller.WalkSpeed, 1e-5)

    -- 超过 20 瓶封顶 3 倍
    set_potions(p, data, POTION_SPEED, 25)
    assert.is_near(base_speed * 3, p.Character.Controller.WalkSpeed, 1e-5)
  end)

  it('2-07 / 2-08 饥饿度上限 300 每秒下降 1 点；归 0 后每秒扣 5 血且致命时生命归 0 直接进入死亡', function()
    local p = join_player(2003)
    local life = host.runtime.life
    local st = life:get_state(p)
    assert.are.equal(300, st.tree.states.hunger:now())

    -- 活动 10 秒：饥饿降 10 点，不扣血
    for _ = 1, 10 do host:advance(1) end
    assert.are.equal(290, st.tree.states.hunger:now())
    assert.are.equal(300, p.Character.Controller.Health)

    -- 饥饿降至 0 后持续 3 秒：每秒扣 5 血（共扣 15 血）
    life:set_hunger(p, 0)
    local hp_before = p.Character.Controller.Health
    for _ = 1, 3 do host:advance(1) end
    assert.are.equal(hp_before - 15, p.Character.Controller.Health)

    -- 饥饿扣血致命：将血量调至 5 后再过 1 秒 -> 血量归 0 且直接进入 dead（不进濒死 downed）
    p.Character.Controller.Health = 5
    host:advance(1)
    assert.are.equal(0, p.Character.Controller.Health)
    assert.are.equal('dead', st.tree.states.life_phase:now())
  end)

  it('2-12 虚弱在药水成长后的移速上乘 0.5，乘算发生在药水加成之后', function()
    local p, data = join_player(2004)
    local base_speed = p.Character.Controller.WalkSpeed
    -- 吃满 10 瓶加速药水 -> 成长后移速 = 2.0 * base_speed
    set_potions(p, data, POTION_SPEED, 10)
    assert.is_near(base_speed * 2.0, p.Character.Controller.WalkSpeed, 1e-5)

    -- AttrModel 规则验证：先算药水线性成长，再乘虚弱 0.5
    local plan_weak = AttrModel.plan({ speedPotions = 10, baseSpeed = base_speed, moveMultiplier = 0.5 })
    local weak_speed = plan_weak.attributes.PlayerWalkSpeed.Base * (1 + plan_weak.attributes.PlayerWalkSpeed.Ratio)
    assert.is_near(base_speed * 2.0 * 0.5, weak_speed, 1e-5)

    local plan_max_weak = AttrModel.plan({ speedPotions = 20, baseSpeed = base_speed, moveMultiplier = 0.5 })
    local max_weak_speed = plan_max_weak.attributes.PlayerWalkSpeed.Base
      * (1 + plan_max_weak.attributes.PlayerWalkSpeed.Ratio)
    assert.is_near(base_speed * 1.5, max_weak_speed, 1e-5)

    -- 运行时进入虚弱态（is_weak = true）：实际 WalkSpeed 同步为成长后移速的 0.5 倍
    local tree = host.runtime:get_player_tree(p.UserId)
    tree.states.is_weak:set(true)
    tree:apply_walk()
    assert.is_near(base_speed * 2.0 * 0.5, p.Character.Controller.WalkSpeed, 1e-5)
  end)

  it('2-13 / 2-14 血量与饥饿恢复量按物品百分比乘当前上限并截断在 [0, 上限]；负恢复走伤害与濒死锁血', function()
    local p, data = join_player(2005)
    local life = host.runtime.life
    -- 先给 5 瓶变大药水：血量上限变为 600，饥饿上限保持 300
    set_potions(p, data, POTION_BIG, 5)
    assert.are.equal(600, p.Character.Controller.MaxHealth)

    -- 鲤鱼 carp：EatPercent = 20 -> 血量恢复 600*20%=120，饥饿恢复 300*20%=60
    p.Character.Controller.Health = 200
    life:set_hunger(p, 100)
    assert.is_true(life:eat(p, 'carp'))
    assert.are.equal(320, p.Character.Controller.Health)
    assert.are.equal(160, life:get_state(p).tree.states.hunger:now())

    -- 超上限截断：在 550 血、280 饥饿时吃 50% 恢复的电鳗肉 eelMeat -> 截断至 600 / 300
    p.Character.Controller.Health = 550
    life:set_hunger(p, 280)
    assert.is_true(life:eat(p, 'eelMeat'))
    assert.are.equal(600, p.Character.Controller.Health)
    assert.are.equal(300, life:get_state(p).tree.states.hunger:now())

    -- 2-14：负恢复量（科技假饵 -20%）走统一伤害规则，在低血量下触发濒死锁血而不是直接死亡
    p.Character.Controller.Health = 10
    life:set_hunger(p, 200)
    assert.is_true(life:eat(p, TECH_BAIT))
    assert.are.equal('downed', life:get_state(p).tree.states.life_phase:now())
    assert.is_true(p.Character.Controller.Health >= 1, '负恢复致残应被濒死锁血保护，不得直接归 0 死亡')
  end)

  it('2-15 / 2-16 道具栏与背包持有核废料桶均每秒扣 1 血，且持续伤害受濒死锁血约束不直接打死', function()
    -- 1) 道具栏持有核废料桶
    local p1, data1 = join_player(2006)
    data1.data.containers[GameCfg.Items.ContainerId.ItemBar][1] = { itemId = NUCLEAR_BARREL, count = 1 }
    host.runtime:get_player_tree(p1.UserId):apply_save_snapshot(data1)
    local hp1_before = p1.Character.Controller.Health
    for _ = 1, 3 do host:advance(1) end
    assert.are.equal(hp1_before - 3, p1.Character.Controller.Health, '道具栏持有核废料桶应每秒扣 1 血')

    -- 2) 背包持有核废料桶同样每秒扣 1 血
    local p2, data2 = join_player(2007)
    data2.data.containers[GameCfg.Items.ContainerId.Backpack][1] = { itemId = NUCLEAR_BARREL, count = 1 }
    host.runtime:get_player_tree(p2.UserId):apply_save_snapshot(data2)
    local hp2_before = p2.Character.Controller.Health
    for _ = 1, 4 do host:advance(1) end
    assert.are.equal(hp2_before - 4, p2.Character.Controller.Health, '背包持有核废料桶同样每秒扣 1 血')

    -- 3) 2-16 核废料桶持续伤害受濒死锁血约束：血量打到濒死后继续扣血不把人从濒死直接打死
    p2.Character.Controller.Health = 2
    for _ = 1, 5 do host:advance(1) end
    local st2 = host.runtime.life:get_state(p2)
    assert.are.equal('downed', st2.tree.states.life_phase:now(), '核废料桶应触发濒死而不是直接致死')
    assert.is_true(p2.Character.Controller.Health >= 1, '濒死锁血期间核废料桶不应将生命扣至 0')
  end)

  it('2-09 药水效果永久生效并写入存档，离场重连后成长值保持不变', function()
    local bus = SpecFixture.make_remote_bus()
    local store_data = {}
    local players = {}
    local saved_game = rawget(_G, 'game')
    local saved_re = rawget(_G, 'REUtil')
    local saved_vec3 = rawget(_G, 'Vector3')
    local saved_debug = GameCfg.Debug
    local saved_slot = GameCfg.Save.QaSlot
    local saved_pdh = package.loaded['server.host.player_data_host']
    local saved_sh = package.loaded['server.host.save_host']

    local ok, err = pcall(function()
      package.loaded['server.host.player_data_host'] = nil
      package.loaded['server.host.save_host'] = nil
      GameCfg.Debug = { Enabled = false, InitialGrants = saved_debug.InitialGrants }
      GameCfg.Save.QaSlot = ''
      _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
      local fake_store = {
        GetAsync = function(_, key) return store_data[key] end,
        SetAsync = function(_, key, value) store_data[key] = value end,
        UpdateAsync = function(_, key, transform)
          local v = transform(store_data[key])
          store_data[key] = v
          return v
        end,
      }
      _G.game = {
        GetService = function(_, name)
          if name == 'Task' then return { Spawn = function(_, fn) fn() end, Wait = function() end } end
          if name == 'World' then return { GetServerTime = function() return 200 end } end
          if name == 'Players' then return { GetPlayers = function() return players end } end
          if name == 'DataStoreService' then return { GetDataStore = function() return fake_store end } end
        end,
        BindToClose = function() end,
      }
      _G.REUtil = bus.re_util

      local pdh = require('server.host.player_data_host')
      local sh = require('server.host.save_host')
      local rt = ServerRuntime.new({
        initial_now = 200,
        remote = _G.REUtil,
        player_data = pdh,
        save = sh,
        bait_spots = { Enabled = false },
        create_unit = function() return { Destroy = function() end } end,
      })
      rt:start()
      rt:mark_started()

      local p = SpecFixture.make_player(2009, 0, 0)
      players[1] = p
      rt:on_player_added(p)

      -- 放入并食用 2 瓶变大药水 + 3 瓶加速药水
      local world = rt:get_world()
      local seq = 0
      local function pickup_and_drink(item_id)
        assert.is_true(world:place_ground_item('fishPond', { kind = 'item', itemId = item_id, count = 1, x = 0, y = 0, z = 0 }))
        local loots = bus:last_broadcast('LootState').list
        local lid = loots[#loots].id
        bus:fire_server('ItemBarAction', p, { action = 'Pickup', value = lid })
        seq = seq + 1
        bus:fire_server('ItemBarAction', p, { action = 'Operate', op = 'eat', slot = 1, seq = seq })
        seq = seq + 1
        bus:fire_server('ItemBarAction', p, { action = 'Operate', op = 'eat', slot = 1, seq = seq })
      end

      pickup_and_drink(POTION_BIG)
      pickup_and_drink(POTION_BIG)
      pickup_and_drink(POTION_SPEED)
      pickup_and_drink(POTION_SPEED)
      pickup_and_drink(POTION_SPEED)

      assert.are.equal(420, p.Character.Controller.MaxHealth)
      assert.is_near(1.4, p.Character:GetScale().x, 1e-6)
      assert.is_near(16 * 1.3, p.Character.Controller.WalkSpeed, 1e-5)

      -- 离场并重新进入世界：成长值从存档完整恢复
      rt:on_player_removing(p)
      players[1] = nil
      local p_back = SpecFixture.make_player(2009, 0, 0)
      players[1] = p_back
      rt:on_player_added(p_back)

      assert.are.equal(420, p_back.Character.Controller.MaxHealth)
      assert.are.equal(420, p_back:GetAttribute('MaxHealth'))
      assert.is_near(1.4, p_back.Character:GetScale().x, 1e-6)
      assert.is_near(16 * 1.3, p_back.Character.Controller.WalkSpeed, 1e-5)

      rt:on_player_removing(p_back)
      rt:shutdown()
    end)

    GameCfg.Debug = saved_debug
    GameCfg.Save.QaSlot = saved_slot
    _G.game = saved_game
    _G.REUtil = saved_re
    _G.Vector3 = saved_vec3
    package.loaded['server.host.player_data_host'] = saved_pdh
    package.loaded['server.host.save_host'] = saved_sh
    if not ok then error(err, 0) end
  end)
end)
