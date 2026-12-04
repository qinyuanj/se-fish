-- 切片 15：boss_phase.update 拆分后新增分支（死亡/丢目标打断、跨档推进、前摇落伤）的行为锁。
local BossPhase = require('common.rules.boss_phase')

local function boss_cfg()
  return {
    Thresholds = {
      { Phase = 'phase2', Percent = 70 },
      { Phase = 'phase3', Percent = 40 },
    },
    Attacks = {
      bite = { IntervalSec = 3, Damage = 10 },
      claw = { IntervalSec = 2, Damage = 20, WindupSec = 0.5, OneShot = true },
      dive = { IntervalSec = 4, Damage = 30, Range = 3 },
    },
    AttackSets = { normal = { 'bite' }, phase2 = { 'claw' }, phase3 = { 'dive' } },
  }
end

local function near(actual, expected)
  assert.is_true(math.abs(actual - expected) < 1e-9)
end

describe('首领阶段推进与攻击调度（切片 15）', function()
  it('死亡打断待发攻击并记一次打断', function()
    local state = BossPhase.new(boss_cfg(), 0)
    state.pending = { Name = 'claw', ready_at = 9, Damage = 20, lethal = true }
    local events = BossPhase.update(state, 5, 0.1, { alive = false, Health = 100, MaxHealth = 100 })
    assert.is_false(state.alive)
    assert.is_true(events.interrupted)
    assert.same('death', events.Reason)
    assert.is_nil(state.pending)
    assert.is_false(BossPhase.winding(state))
    assert.same(1, state.stats.interrupts)
    local last = state.Log[#state.Log]
    assert.same('interrupt', last.Kind)
    assert.same('claw', last.Attack)
    assert.same(5, last.at)
    assert.same(1, state.stats.frames)
  end)

  it('没有待发攻击的死亡只落 alive，不记打断', function()
    local state = BossPhase.new(boss_cfg(), 0)
    local events = BossPhase.update(state, 1, 0.1, { alive = false, Health = 100, MaxHealth = 100 })
    assert.is_false(state.alive)
    assert.is_false(events.interrupted)
    assert.is_nil(events.Reason)
    assert.same(0, state.stats.interrupts)
    assert.same(0, #state.Log)
    assert.same('normal', state.Phase)
  end)

  it('跨档直接跳到目标阶段并记下被跳过的阶段', function()
    local state = BossPhase.new(boss_cfg(), 0)
    local events = BossPhase.update(state, 1, 0.1, { Health = 30, MaxHealth = 100, Target = { x = 0, y = 0, z = 0 } })
    assert.is_true(events.phase_changed)
    assert.same('normal', events.From)
    assert.same('phase3', events.to)
    assert.same({ 'phase2' }, events.skipped)
    assert.same('phase3', state.Phase)
    assert.same(1, state.stats.transitions)
    assert.same(1, state.stats.skipped)
    assert.same('phase', state.Log[#state.Log].Kind)
    near(state.Percent, 30)
    near(state.cooldown.dive, 5)
    local events2 = BossPhase.update(state, 2, 0.1, { Health = 100, MaxHealth = 0, Target = { x = 0, y = 0, z = 0 } })
    assert.is_nil(events2.phase_changed)
    assert.same('phase3', state.Phase)
    near(events2.Percent, 30)
  end)

  it('丢失目标打断待发攻击并推后该招冷却', function()
    local state = BossPhase.new(boss_cfg(), 0)
    state.pending = { Name = 'claw', ready_at = 9, Damage = 20 }
    state.Target = { x = 0, y = 0, z = 0 }
    local events = BossPhase.update(state, 2, 0.1, { Health = 100, MaxHealth = 100 })
    assert.is_true(events.interrupted)
    assert.same('lostTarget', events.Reason)
    assert.is_nil(state.pending)
    assert.same(1, state.stats.interrupts)
    near(state.cooldown.claw, 4)
    assert.same('lostTarget', state.Log[#state.Log].Reason)
  end)

  it('带前摇的招式先挂起，到点才落伤并推后冷却', function()
    local cfg = boss_cfg()
    cfg.AttackSets.normal = { 'claw' }
    local state = BossPhase.new(cfg, 0)
    local input = { Health = 100, MaxHealth = 100, Target = { x = 0, y = 0, z = 0 } }
    local events = BossPhase.update(state, 3, 0.1, input)
    assert.is_nil(events.Attack)
    assert.is_true(BossPhase.winding(state))
    assert.same('claw', state.pending.Name)
    near(state.pending.ready_at, 3.5)
    assert.same(20, state.pending.Damage)
    assert.is_true(state.pending.lethal)
    local early = BossPhase.update(state, 3.2, 0.1, input)
    assert.is_nil(early.Attack)
    assert.is_true(BossPhase.winding(state))
    local landed = BossPhase.update(state, 3.5, 0.1, input)
    assert.same('claw', landed.Attack.Name)
    assert.same(20, landed.Attack.Damage)
    assert.is_true(landed.Attack.lethal)
    assert.is_false(BossPhase.winding(state))
    assert.same(1, #state.attack_log)
    assert.same(1, state.stats.Attacks)
    near(state.cooldown.claw, 5.5)
  end)

  it('无前摇的招式同帧落伤', function()
    local state = BossPhase.new(boss_cfg(), 0)
    local events = BossPhase.update(state, 3, 0.1, { Health = 100, MaxHealth = 100, Target = { x = 0, y = 0, z = 0 } })
    assert.same('bite', events.Attack.Name)
    assert.same(10, events.Attack.Damage)
    assert.is_false(events.Attack.lethal)
    assert.is_false(BossPhase.winding(state))
    near(state.cooldown.bite, 6)
  end)

  it('射程外的招式不挂起也不落伤', function()
    local cfg = boss_cfg()
    cfg.AttackSets.normal = { 'dive' }
    local state = BossPhase.new(cfg, 0)
    local events = BossPhase.update(state, 4, 0.1, { Health = 100, MaxHealth = 100, Target = { x = 100, y = 0, z = 0 } })
    assert.is_nil(events.Attack)
    assert.is_false(BossPhase.winding(state))
    assert.same(0, state.stats.Attacks)
  end)

  it('目标与站位按合法性更新，非法坐标按无目标处理', function()
    local state = BossPhase.new(boss_cfg(), 0)
    BossPhase.update(state, 1, 0.1, {
      Health = 100, MaxHealth = 100, Target = { x = 1, y = 2, z = 3 }, pos = { x = 5, y = 0, z = 7 },
    })
    assert.same({ 1, 2, 3 }, { state.Target.x, state.Target.y, state.Target.z })
    assert.same({ 5, 0, 7 }, { state.pos.x, state.pos.y, state.pos.z })
    BossPhase.update(state, 2, 0.1, {
      Health = 100, MaxHealth = 100, Target = { x = 1 }, pos = { x = 'bad', y = 0, z = 0 },
    })
    assert.is_nil(state.Target)
    assert.same({ 5, 0, 7 }, { state.pos.x, state.pos.y, state.pos.z })
  end)

  it('血量百分比夹在 0 到 100 之间，非法值返回 nil', function()
    near(BossPhase.percent_of(50, 100), 50)
    near(BossPhase.percent_of(-5, 100), 0)
    near(BossPhase.percent_of(150, 100), 100)
    assert.is_nil(BossPhase.percent_of('x', 100))
    assert.is_nil(BossPhase.percent_of(50, 0))
    assert.is_nil(BossPhase.percent_of(50, nil))
  end)
end)
