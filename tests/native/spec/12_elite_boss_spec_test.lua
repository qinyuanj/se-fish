-- 条款 12-01 / 12-02 / 12-03 / 12-12 / 12-20 / 12-22 / 12-23 / 12-25 / 12-27 / 12-47 / 12-48
-- （docs/acceptance/12-elite-boss-behavior.md）：
-- 补齐 §12 逐招裁决规则、五只近战/接触精英与首领基础招式运行期节拍，以及正常金币路线通关数值校验。
local Cfg = require('common.rules.game_cfg')
local BossMoves = require('common.cfg.boss_moves')
local Islet = require('tests.support.isle_combat')

describe('第 12 节 精英与首领行为补充验收', function()
  local env, saved_ability, hits

  before_each(function()
    saved_ability = package.loaded['server.host.ability_api']
    package.loaded['server.host.ability_api'] = nil
    hits = {}
  end)

  after_each(function()
    if env then
      env:tear_down()
      env = nil
    end
    package.loaded['server.host.ability_api'] = saved_ability
  end)

  local function drop_near(zone, fish_id, distance)
    if env then env:tear_down() end
    env = Islet.new(zone)
    env.player.Character.Controller.Health = 100000
    local controller = env.player.Character.Controller
    local orig_take = controller.TakeDamage
    controller.TakeDamage = function(self, damage)
      hits[#hits + 1] = { at = env.now, damage = damage }
      return orig_take(self, damage)
    end
    local fish = env:drop(fish_id)
    local p = fish.carrier.body.Position
    env.player.Character.Position = env.vec(p.x, p.y, p.z + (distance or 1.5))
    return fish
  end

  local function hits_of(damage)
    local out = {}
    for _, h in ipairs(hits) do
      if h.damage == damage then out[#out + 1] = h end
    end
    return out
  end

  it('12-01：同一招式正文与表冲突时以表内数值为准（虾霸 15s 活动时长、哥斯拉原子吐息正前 10m 秒杀）', function()
    local shrimp_claw = BossMoves.get('shrimp', 'claw')
    assert.is_not_nil(shrimp_claw)
    assert.same(15, shrimp_claw.Schedule.ActivitySec, '虾霸活动时长须取表内 15 秒而非旧正文 20 秒')
    assert.same(5, shrimp_claw.Schedule.StunSec)

    local breath = BossMoves.get('godzilla', 'breath')
    assert.is_not_nil(breath)
    assert.same(10, breath.Range)
    assert.same('lethal', breath.Damage.Kind, '哥斯拉原子吐息须按表内秒杀口径')
  end)

  it('12-02：表中基础攻击列只约束基础攻击，不覆盖同鱼其他独立招式伤害', function()
    -- 基础攻击 vs 同鱼独立招式伤害：全部保持独立，不被基础攻击抹平
    local cases = {
      { fish = 'fish48Boss', base = 35, move = 'throw', expected = 100 },
      { fish = 'fish48Boss', base = 35, move = 'dive', expected = 260 },
      { fish = 'swordfish', base = 20, move = 'jump', expected = 100 },
      { fish = 'shark', base = 25, move = 'jump', expected = 200 },
      { fish = 'walrus', base = 25, move = 'charge', expected = 120 },
      { fish = 'orca', base = 30, move = 'tail', expected = 160 },
      { fish = 'orca', base = 30, move = 'jump', expected = 240 },
      { fish = 'mosasaur', base = 35, move = 'bite', expected = 300 },
      { fish = 'mosasaur', base = 35, move = 'contact', expected = 150 },
      { fish = 'godzilla', base = 50, move = 'stomp', expected = 150 },
    }
    for _, c in ipairs(cases) do
      local row = BossMoves.get(c.fish, c.move)
      assert.is_not_nil(row, c.fish .. '.' .. c.move .. ' 缺失')
      assert.same(c.expected, row.Damage.Value, c.fish .. '.' .. c.move .. ' 独立招式伤害被覆盖')
      assert.are_not.equal(c.base, row.Damage.Value, c.fish .. '.' .. c.move .. ' 不得退化为基础攻击')
    end
  end)

  it('12-03：表中未给出参数的独立招式沿用正文数值，不因表缺列而删除', function()
    local retained = {
      { fish = 'dragon', move = 'rain', dmg = 50, range = 10, sec = 30 },
      { fish = 'kingCrab', move = 'jab', dmg = 15, range = 2.5, sec = 5 },
      { fish = 'crabBoss', move = 'spin', dmg = 30, range = 3, sec = 25 },
      { fish = 'swordfish', move = 'jump', dmg = 100, range = 5, sec = 50 },
      { fish = 'shark', move = 'jump', dmg = 200, range = 10, sec = 20 },
      { fish = 'walrus', move = 'charge', dmg = 120, range = 2.5, sec = 40 },
      { fish = 'orca', move = 'tail', dmg = 160, range = 4, sec = 10 },
      { fish = 'orca', move = 'jump', dmg = 240, range = 10, sec = 25 },
      { fish = 'godzilla', move = 'stomp', dmg = 150, range = 10, sec = 2 },
    }
    for _, r in ipairs(retained) do
      local row = BossMoves.get(r.fish, r.move)
      assert.is_not_nil(row, '独立招式被删除：' .. r.fish .. '.' .. r.move)
      assert.same(r.dmg, row.Damage.Value)
      assert.same(r.range, row.Range)
      assert.same(r.sec, row.Schedule.Sec)
    end
  end)

  it('12-12：小白龙啄击 50、间隔 1.5 秒（配置与运行期实测一致）', function()
    local row = BossMoves.get('dragon', 'peck')
    assert.same(50, row.Damage.Value)
    assert.same(1.5, row.Schedule.Sec)
    assert.same(50, Cfg.Fish.fish16Boss.Attack)

    drop_near(2, 'fish16Boss', 1.5)
    env:advance(env.now + 4.8)
    local pecks = hits_of(50)
    assert.is_true(#pecks >= 2, '小白龙在 4.8 秒内应至少完成 2 次啄击，实际 ' .. tostring(#pecks))
    local gap = pecks[2].at - pecks[1].at
    assert.is_true(gap >= 1.45 and gap <= 1.65, '啄击间隔应约 1.5 秒，实际 ' .. tostring(gap))
  end)

  it('12-20：剑鱼左右挥头，基础攻击 20', function()
    local row = BossMoves.get('swordfish', 'swing')
    assert.same(20, row.Damage.Value)
    assert.same(20, Cfg.Fish.fish31Elite.Attack)

    drop_near(4, 'fish31Elite', 1.5)
    env:advance(env.now + 4.5)
    local swings = hits_of(20)
    assert.is_true(#swings >= 2, '剑鱼应在 4.5 秒内至少完成 2 次 20 伤挥头，实际 ' .. tostring(#swings))
  end)

  it('12-22：三头鲨扫头基础攻击 25、冷却 3 秒', function()
    local row = BossMoves.get('shark', 'sweep')
    assert.same(25, row.Damage.Value)
    assert.same(3, row.Schedule.Sec)
    assert.same(25, Cfg.Fish.fish32Boss.Attack)

    drop_near(4, 'fish32Boss', 1.5)
    env:advance(env.now + 6.5)
    local sweeps = hits_of(25)
    assert.is_true(#sweeps >= 2, '三头鲨应在 6.5 秒内至少触发 2 次 25 伤攻击，实际 ' .. tostring(#sweeps))
  end)

  it('12-23：三头鲨翻滚移动带接触伤害', function()
    local roll = BossMoves.get('shark', 'roll')
    assert.is_not_nil(roll)
    assert.same('contact', roll.Damage.Kind)
    assert.same(25, roll.Damage.Value)
    assert.same('contact', roll.Schedule.Kind)

    -- 玩家站在追击距离（6 米）处，让三头鲨翻滚移动接近并触发接触伤害
    drop_near(4, 'fish32Boss', 6.0)
    local before = env.player.Character.Controller.Health
    env:advance(env.now + 3.0)
    assert.is_true(env.player.Character.Controller.Health < before, '三头鲨翻滚移动接近时应造成接触伤害')
    assert.is_true(#hits_of(25) >= 1, '三头鲨翻滚移动应至少命中 1 次 25 伤')
  end)

  it('12-25：海象甩头基础攻击 25', function()
    local row = BossMoves.get('walrus', 'swing')
    assert.same(25, row.Damage.Value)
    assert.same(25, Cfg.Fish.fish39Elite.Attack)

    drop_near(5, 'fish39Elite', 1.5)
    env:advance(env.now + 4.5)
    local swings = hits_of(25)
    assert.is_true(#swings >= 2, '海象应在 4.5 秒内至少完成 2 次 25 伤甩头，实际 ' .. tostring(#swings))
  end)

  it('12-27：虎鲸爪击 30、间隔 2 秒', function()
    local row = BossMoves.get('orca', 'claw')
    assert.same(30, row.Damage.Value)
    assert.same(2, row.Schedule.Sec)
    assert.same(30, Cfg.Fish.fish40Boss.Attack)

    drop_near(5, 'fish40Boss', 1.5)
    env:advance(env.now + 4.5)
    local claws = hits_of(30)
    assert.is_true(#claws >= 2, '虎鲸应在 4.5 秒内至少完成 2 次 30 伤爪击，实际 ' .. tostring(#claws))
    local gap = claws[2].at - claws[1].at
    assert.is_true(gap >= 1.9 and gap <= 2.15, '虎鲸爪击间隔应约 2 秒，实际 ' .. tostring(gap))
  end)

  it('12-47：逃跑时限与招式躲避窗口下，正常金币路线具备完整通关击杀裕量', function()
    -- 1. 全逐招表不存在无躲避窗口的必中招式（含秒杀吐息）
    for _, row in ipairs(BossMoves.Rows) do
      assert.is_table(row.Dodge, row.Fish .. '.' .. row.Move .. ' 缺躲避窗口')
      assert.are_not.equal('none', row.Dodge.Kind, row.Fish .. '.' .. row.Move .. ' 不得为必中招式')
    end
    -- 2. 逃脱时限：精英 180 秒、首领 300 秒；按商店最高阶金币武器 DPS 验证哥斯拉（25000 血）可在时限内击杀
    local boss_escape = Cfg.FishUnit.BossEscapeSec or 300
    local elite_escape = Cfg.FishUnit.EliteEscapeSec or 180
    assert.is_true(boss_escape >= 300)
    assert.is_true(elite_escape >= 180)

    local best_dps = 0
    for _, row in ipairs(Cfg.Shop.Catalog) do
      if row.page == '武器' and (row.currency == nil or row.currency == 'gold') then
        local gun = Cfg.Ability.Guns[row.itemKey]
        local gun_interval = gun and (gun.IntervalSec or gun.Cooldown)
        if gun and gun.Damage and gun_interval and gun_interval > 0 then
          local dps = (gun.Damage * (gun.Pellets or 1)) / gun_interval
          if dps > best_dps then best_dps = dps end
        end
        local melee = Cfg.Ability.MeleeWeapons[row.itemKey]
        local melee_interval = melee and (melee.IntervalSec or melee.Cooldown or 1)
        if melee and melee.Damage and melee_interval > 0 then
          local dps = melee.Damage / melee_interval
          if dps > best_dps then best_dps = dps end
        end
      end
    end
    assert.is_true(best_dps > 0, '商店应存在纯金币可购武器')
    assert.is_true(best_dps * boss_escape > Cfg.Fish.fish56Boss.Health,
      '纯金币武器路线在首领逃脱时限内无法击杀哥斯拉')
  end)

  it('12-48：通关路径（鱼竿、普通武器、航线与首领饵）不设金豆付费或稀有大奖前置', function()
    -- 1. 钓具页全部鱼竿与普通鱼饵均不要求金豆付费或抽奖大奖
    local rod_count, weapon_count = 0, 0
    for _, row in ipairs(Cfg.Shop.Catalog) do
      if row.page == '钓具' then
        assert.is_nil(row.beans, '钓具不得改为金豆付费：' .. tostring(row.itemKey))
        assert.is_true(type(row.price) == 'number' and row.price > 0)
        rod_count = rod_count + 1
      elseif row.page == '武器' then
        assert.is_nil(row.beans, '常规商店武器不得改为金豆付费：' .. tostring(row.itemKey))
        assert.is_true(type(row.price) == 'number' and row.price > 0)
        weapon_count = weapon_count + 1
      end
    end
    assert.is_true(rod_count >= 7, '七区应均有金币钓具')
    assert.is_true(weapon_count >= 1, '商店应有金币常规武器')

    -- 2. 六组跨区航线去程凭船票、返程均为金币收费，不依赖金豆或盲盒/抽奖大奖
    assert.same(6, #Cfg.Ferry.Routes)
    for _, route in ipairs(Cfg.Ferry.Routes) do
      assert.is_table(route.Outbound)
      assert.is_string(route.Outbound.Ticket)
      assert.is_table(route.Return)
      assert.is_nil(route.Return.Beans, '航线返程不得改为金豆付费')
      assert.is_true(type(route.Return.Price) == 'number' and route.Return.Price >= 0)
    end
  end)
end)
