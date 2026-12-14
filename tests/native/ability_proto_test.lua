-- #132 T11 原型（能力 A：三倍体型）单测。纯逻辑在 common/body_scale.lua，数值在 GameCfg.Ability.BodyScale。
-- 失败方式（先列后写）：
--   1. 药水数越界：负数 / 小数 / 非数 / 超过上限仍继续变大；上限那一档没有封顶标记；
--   2. 倍率污染：NaN / inf / ≤0 / 非数的倍率被写进单位，派生量随之变 NaN；
--   3. 派生量不是线性放大：胶囊高 / 相机距离 / 交互距离仍按 1 倍算，三倍角色够不到地面物与抛竿点；
--   4. 挂点位移不随体型放大：三倍角色身上的挂件陷进身体（真机「挂点不穿出」的前置条件）；
--   5. 血量成长与体型成长脱钩：10 个药水不是 900 血 / 3 倍，或超限后血量继续涨。
-- 迁移自 tests/gameplay/ability_proto_test.lua（#83）。旧入口有 4 个 LuaUnit 类（BodyScale / BossPhase /
-- CarryMount / FlightPath），每类 set_up 只做 require 与取值、没有 tear_down；
-- 按「类名字典序 + 类内方法名字典序」展开（等价于旧入口对 ClassName.method 全名的排序），
-- 每类保留逐例 before_each。it 顺序与迁移前逐条对账。
-- 断言口径：旧 assertEquals 两侧同为 table 时深比较 → assert.same，标量 → assert.are.equal；
-- 旧 assertAlmostEquals(number) → assert.near(期望, 实际, 容差)；旧 assertTrue/assertFalse 是
-- assertIsTrue/assertIsFalse 的别名（要求恰为 true/false）→ is_true / is_false，语义一致。

describe("TestBodyScale", function()
  local Cfg, BodyScale

  before_each(function()
    Cfg = require('common.rules.game_cfg')
    BodyScale = require('common.rules.body_scale')
  end)

  it("test_config_matches_spec_linear_growth_and_caps", function()
    local c = Cfg.Ability.BodyScale
    assert.are.equal(1, c.Base)
    assert.are.equal(0.2, c.Step)
    assert.are.equal(3, c.Max)
    assert.are.equal(10, c.MaxPotions)
    assert.are.equal(300, c.HealthBase)
    assert.are.equal(900, c.HealthMax)
    assert.are.equal(20, c.HealthStepPercent)
  end)

  it("test_derive_falls_back_to_one_x_when_factor_is_bad", function()
    local base = { CapsuleHeight = 2, CameraDistance = 6, InteractRange = 2 }
    for _, bad in ipairs({ 0 / 0, math.huge, 0, -1, nil, '3' }) do
      local derived = BodyScale.derive(bad, base)
      assert.are.equal(1, derived.Scale, tostring(bad))
      assert.are.equal(2, derived.CapsuleHeight, tostring(bad))
      assert.is_nil(derived.SocketOffset, tostring(bad))
    end
    -- 基准量本身是坏值时也不能产出 NaN
    local derived = BodyScale.derive(3, { CapsuleHeight = 0 / 0, CameraDistance = 'x' })
    assert.are.equal(0, derived.CapsuleHeight)
    assert.are.equal(0, derived.CameraDistance)
    assert.is_not_nil(derived)
    assert.is_false(derived.CapsuleHeight ~= derived.CapsuleHeight)
  end)

  it("test_derive_scales_capsule_camera_interact_and_socket", function()
    local c = Cfg.Ability.BodyScale
    local base = { CapsuleHeight = c.CapsuleHeight, CameraDistance = c.CameraDistance,
      InteractRange = c.InteractRange, SocketOffset = { x = 0, y = 2.4, z = 0 } }
    local one = BodyScale.derive(1, base)
    assert.same({ Scale = 1, CapsuleHeight = 2, CameraDistance = 13, InteractRange = 2,
      SocketOffset = { x = 0, y = 2.4, z = 0 } }, one)
    local three = BodyScale.derive(3, base)
    assert.are.equal(6, three.CapsuleHeight)
    assert.are.equal(39, three.CameraDistance)
    assert.are.equal(6, three.InteractRange)
    assert.near(0, three.SocketOffset.x, 1e-9)
    assert.near(7.2, three.SocketOffset.y, 1e-9)
    assert.near(0, three.SocketOffset.z, 1e-9)
    -- 挂点位移必须随体型放大，否则三倍角色身上的挂件陷进身体
    assert.is_true(three.SocketOffset.y > one.SocketOffset.y)
  end)

  it("test_plan_grows_linearly_and_caps_at_ten_potions", function()
    local plan = BodyScale.plan(0)
    assert.are.equal(1, plan.Scale)
    assert.are.equal(300, plan.Health)
    assert.is_false(plan.capped)
    plan = BodyScale.plan(5)
    assert.are.equal(2, plan.Scale)
    assert.are.equal(600, plan.Health)
    plan = BodyScale.plan(10)
    assert.are.equal(3, plan.Scale)
    assert.are.equal(900, plan.Health)
    assert.is_true(plan.capped)
    -- 超限不再提升，且仍然给出上限值（业务侧据此拒绝使用，见 GameSpec §2）
    for _, over in ipairs({ 11, 99 }) do
      local capped = BodyScale.plan(over)
      assert.are.equal(3, capped.Scale, tostring(over))
      assert.are.equal(900, capped.Health, tostring(over))
      assert.is_true(capped.capped, tostring(over))
    end
  end)

  it("test_plan_rejects_non_numbers_and_negatives_as_zero", function()
    -- 注意：表构造里的 nil 不占位，旧入口 ipairs 同样只跑到第 3 项（-1 / -0.5 / '3'）。
    -- 这里原样保留，不在迁移中悄悄扩大覆盖范围（要补 0/0 与 inf 请另开单）。
    for _, bad in ipairs({ -1, -0.5, '3', nil, 0 / 0, math.huge }) do
      local plan = BodyScale.plan(bad)
      assert.are.equal(1, plan.Scale, tostring(bad))
      assert.are.equal(300, plan.Health, tostring(bad))
      assert.are.equal(0, plan.potions, tostring(bad))
    end
    -- 小数不是「非法」而是「不足一个」：向下取整，不把玩家的成长一笔抹掉
    local floored = BodyScale.plan(1.5)
    assert.are.equal(1, floored.potions)
    assert.are.equal(1.2, floored.Scale)
    assert.is_false(floored.capped)
  end)

  it("test_sanitize_never_lets_a_bad_factor_through", function()
    local c = Cfg.Ability.BodyScale
    for _, bad in ipairs({ 0 / 0, math.huge, -math.huge, 0, -2, '2', nil }) do
      assert.are.equal(c.Base, BodyScale.sanitize(bad), tostring(bad))
    end
    assert.are.equal(2.4, BodyScale.sanitize(2.4))
    assert.are.equal(c.Max, BodyScale.sanitize(99))
    assert.are.equal(c.Base, BodyScale.sanitize(0.1))
  end)
end)

-- 能力 D：首领分阶段（60%/20% 阈值、一帧跨两阈值、途中失目标、死亡打断）。
-- 失败方式（先列后写）：
--   1. 阈值抖动：血量在 60%/20% 附近反复横跳时阶段来回切、日志刷屏；
--   2. 一帧跨两阈值：一次掉到 5% 时补一遍中间阶段或漏掉最终阶段；
--   3. 招式不确定：同一帧多个招式到期时顺序随机，或血线推进后冷却不重排；
--   4. 失目标不干净：待发吐息不撤销、目标一回来立刻秒杀、冷却被重置成「白赚」；
--   5. 死亡残留：死后仍有攻击落地、待发攻击不清空、打断被重复计数。
describe("TestBossPhase", function()
  local Cfg, Boss, BossCfg, Target

  before_each(function()
    Cfg = require('common.rules.game_cfg')
    Boss = require('common.rules.boss_phase')
    BossCfg = Cfg.Ability.BossPhase
    Target = { x = 1, y = 0, z = 0 }
  end)

  -- 旧类的 self:input / self:run 是不以 test 开头的辅助方法（旧入口不会收集），这里还原为局部函数。
  local function input(health, target)
    return { Health = health, MaxHealth = 10000, alive = true, Target = target }
  end

  -- 从 0 推进到 upto 秒，收集本段内触发过的攻击
  local function run(state, from, upto, inp)
    local fired = {}
    local step = 0
    while from + step * 0.05 <= upto + 1e-9 do
      step = step + 1
      local now = from + step * 0.05
      local events = Boss.update(state, now, 0.05, inp)
      if events.Attack then fired[#fired + 1] = events.Attack end
      if events.interrupted then fired.interrupted = events.Reason end
    end
    return fired
  end

  it("test_attack_cycle_is_deterministic_and_suspends_without_a_target", function()
    local state = Boss.new(BossCfg, 0)
    local inp = input(10000, Target)
    local fired = run(state, 0, 2.1, inp)
    assert.are.equal(1, #fired)
    assert.are.equal('claw', fired[1].Name) -- 2 秒爪击
    assert.are.equal(50, fired[1].Damage)
    assert.are.equal(1, state.stats.Attacks)
    -- 失目标：不再出招，也不残留待发
    inp.Target = nil
    local after = state.stats.Attacks
    run(state, 2.1, 32.1, inp)
    assert.are.equal(after, state.stats.Attacks)
    assert.is_nil(state.pending)
    assert.is_nil(state.Target)
    -- 目标回来后接着打（冷却保留：不是从头再等，也不是立刻白赚）
    inp.Target = Target
    local resumed = run(state, 32.1, 32.4, inp)
    assert.are.equal('claw', resumed[1].Name)
    assert.are.equal(50, resumed[1].Damage)
    local names = {}
    for _, attack in ipairs(resumed) do names[attack.Name] = true end
    assert.is_true(names.tail, '失目标期间冷却保留，目标回来接着出招')
  end)

  it("test_config_matches_spec", function()
    local thresholds = BossCfg.Thresholds
    assert.are.equal(60, thresholds[1].Percent)
    assert.are.equal('water', thresholds[1].Phase)
    assert.are.equal(1000, thresholds[1].BiteDamage)
    assert.are.equal(20, thresholds[2].Percent)
    assert.are.equal('enraged', thresholds[2].Phase)
    assert.are.equal(50, thresholds[2].DamageBonusPercent)
    assert.are.equal(10, thresholds[2].BreathIntervalSec)
    assert.are.equal(2, BossCfg.Attacks.claw.IntervalSec)
    assert.are.equal(50, BossCfg.Attacks.claw.Damage)
    assert.are.equal(6, BossCfg.Attacks.tail.IntervalSec)
    assert.are.equal(30, BossCfg.Attacks.breath.IntervalSec)
    assert.are.equal(10, BossCfg.Attacks.breath.Range)
    assert.is_true(BossCfg.Attacks.breath.OneShot)
  end)

  it("test_death_interrupts_and_leaves_no_residual_attack", function()
    local state = Boss.new(BossCfg, 0)
    local inp = input(10000, Target)
    run(state, 0, 30.2, inp)
    assert.is_not_nil(state.pending)
    local attacks = state.stats.Attacks
    inp.alive = false
    local events = Boss.update(state, 30.25, 0.05, inp)
    assert.is_true(events.interrupted)
    assert.are.equal('death', events.Reason)
    assert.is_nil(events.Attack)
    assert.is_nil(state.pending)
    assert.are.equal(1, state.stats.interrupts)
    -- 死亡后不再有任何攻击落地
    local after = run(state, 30.25, 45.25, inp)
    assert.are.equal(0, #after)
    assert.are.equal(attacks, state.stats.Attacks)
    assert.is_false(Boss.update(state, 45.3, 0.05, inp).interrupted, '打断只算一次')
  end)

  it("test_enraged_buffs_damage_and_shortens_the_breath", function()
    local normal = Boss.new(BossCfg, 0)
    run(normal, 0, 12, input(10000, Target))
    for _, attack in ipairs(normal.attack_log) do
      assert.are_not.equal('breath', attack.Name, '正常阶段 30 秒才吐息')
    end
    local state = Boss.new(BossCfg, 0)
    local fired = run(state, 0, 12, input(1500, Target))
    assert.are.equal('enraged', state.Phase)
    assert.are.equal('claw', fired[1].Name)
    assert.are.equal(75, fired[1].Damage, '爪击 50 × 1.5')
    local breath = false
    for _, attack in ipairs(state.attack_log) do
      if attack.Name == 'breath' then
        breath = true
        assert.is_true(attack.lethal, '原子吐息是正前 10 米秒杀')
      end
    end
    assert.is_true(breath, '狂暴后吐息改为每 10 秒')
  end)

  it("test_one_frame_crossing_two_thresholds_lands_in_one_phase", function()
    local state = Boss.new(BossCfg, 0)
    Boss.update(state, 0.1, 0.1, input(10000, Target))
    local events = Boss.update(state, 0.2, 0.1, input(500, Target))
    assert.are.equal('enraged', events.Phase)
    assert.is_true(events.phase_changed)
    assert.are.equal(1, state.stats.transitions, '一帧只算一次切换')
    assert.are.equal('normal', state.Log[1].From)
    assert.are.equal('enraged', state.Log[1].to)
    assert.same({ 'water' }, state.Log[1].skipped, '被跳过的阶段必须记下来')
    assert.are.equal(1, state.stats.skipped)
    assert.are.equal(5, state.Percent)
  end)

  it("test_thresholds_escalate_only_below_the_line", function()
    local state = Boss.new(BossCfg, 0)
    -- 满血：正常阶段，也没有日志
    assert.are.equal('normal', Boss.update(state, 0.1, 0.1, input(10000, Target)).Phase)
    -- 正好 60% / 20% 不入下一阶段（正文是「低于 60%」「低于 20%」）
    assert.are.equal('normal', Boss.update(state, 0.2, 0.1, input(6000, Target)).Phase)
    assert.are.equal('water', Boss.update(state, 0.3, 0.1, input(5990, Target)).Phase)
    assert.are.equal('water', Boss.update(state, 0.4, 0.1, input(2000, Target)).Phase)
    assert.are.equal('enraged', Boss.update(state, 0.5, 0.1, input(1990, Target)).Phase)
    assert.are.equal(2, state.stats.transitions)
    assert.are.equal(2, #state.Log)
    assert.are.equal('normal', state.Log[1].From)
    assert.are.equal('water', state.Log[1].to)
    assert.same({}, state.Log[1].skipped)
    assert.are.equal('enraged', state.Log[2].to)
    -- 同一档内血量反复变化不产生新日志；回血也不退回上一阶段（只进不退，见模块说明）
    for i = 1, 20 do
      Boss.update(state, 0.6 + i * 0.05, 0.05, input(1900 + i * 10, Target))
    end
    assert.are.equal(2, state.stats.transitions)
    assert.are.equal(2, #state.Log)
    assert.are.equal(21, state.Percent)
    assert.are.equal('enraged', state.Phase, '回血不倒退阶段')
  end)

  it("test_water_phase_bites_with_the_phase_damage", function()
    local state = Boss.new(BossCfg, 0)
    local fired = run(state, 0, 12, input(5000, Target))
    assert.are.equal('water', state.Phase)
    assert.are.equal('bite', fired[1].Name)
    assert.are.equal(1000, fired[1].Damage, '入水后咬中 1000')
    for _, attack in ipairs(state.attack_log) do
      assert.are_not.equal('breath', attack.Name, '入水阶段不吐息')
    end
  end)

  it("test_windup_is_cancelled_when_the_target_is_lost", function()
    local state = Boss.new(BossCfg, 0)
    local inp = input(10000, Target)
    run(state, 0, 30.2, inp) -- 吐息 30 秒起手，起手 1.5 秒
    assert.is_not_nil(state.pending)
    assert.are.equal('breath', state.pending.Name)
    -- 吐息 30 秒到期、起手 1.5 秒；容差按帧粒度（同一帧先落地的爪击会占掉 30 秒那一帧）
    assert.near(30 + BossCfg.Attacks.breath.WindupSec, state.pending.ready_at, 0.15)
    local attacks = state.stats.Attacks
    inp.Target = nil
    local events = Boss.update(state, 30.25, 0.05, inp)
    assert.is_true(events.interrupted)
    assert.are.equal('lostTarget', events.Reason)
    assert.is_nil(events.Attack)
    assert.is_nil(state.pending)
    assert.are.equal(attacks, state.stats.Attacks)
    assert.are.equal(1, state.stats.interrupts)
    -- 目标回来后吐息要重新计时，不能立刻落地
    inp.Target = Target
    local fired = run(state, 30.25, 32.25, inp)
    for _, attack in ipairs(fired) do
      assert.are_not.equal('breath', attack.Name)
    end
  end)

  local function mini_boss_cfg(normal_set)
    return {
      Thresholds = { { Phase = 'phase2', Percent = 70 }, { Phase = 'phase3', Percent = 40 } },
      Attacks = {
        bite = { IntervalSec = 3, Damage = 10 },
        claw = { IntervalSec = 2, Damage = 20, WindupSec = 0.5, OneShot = true },
        dive = { IntervalSec = 4, Damage = 30, Range = 3 },
      },
      AttackSets = { normal = normal_set or { 'bite' }, phase2 = { 'claw' }, phase3 = { 'dive' } },
    }
  end

  it("death_and_lost_target_interrupt_pending_or_stay_quiet_without_pending", function()
    local zero = { x = 0, y = 0, z = 0 }
    -- 死亡打断待发攻击
    local s1 = Boss.new(mini_boss_cfg(), 0)
    s1.pending = { Name = 'claw', ready_at = 9, Damage = 20, lethal = true }
    local e1 = Boss.update(s1, 5, 0.1, { alive = false, Health = 100, MaxHealth = 100 })
    assert.is_false(s1.alive)
    assert.is_true(e1.interrupted)
    assert.same('death', e1.Reason)
    assert.is_nil(s1.pending)
    assert.is_false(Boss.winding(s1))
    assert.same(1, s1.stats.interrupts)
    assert.same({ 'interrupt', 'claw', 5, 1 }, { s1.Log[#s1.Log].Kind, s1.Log[#s1.Log].Attack, s1.Log[#s1.Log].at, s1.stats.frames })

    -- 无待发攻击死亡不记打断
    local s2 = Boss.new(mini_boss_cfg(), 0)
    local e2 = Boss.update(s2, 1, 0.1, { alive = false, Health = 100, MaxHealth = 100 })
    assert.is_false(s2.alive)
    assert.is_false(e2.interrupted)
    assert.is_nil(e2.Reason)
    assert.same({ 0, 0, 'normal' }, { s2.stats.interrupts, #s2.Log, s2.Phase })

    -- 丢失目标打断待发攻击并推后该招冷却
    local s3 = Boss.new(mini_boss_cfg(), 0)
    s3.pending = { Name = 'claw', ready_at = 9, Damage = 20 }
    s3.Target = zero
    local e3 = Boss.update(s3, 2, 0.1, { Health = 100, MaxHealth = 100 })
    assert.is_true(e3.interrupted)
    assert.same('lostTarget', e3.Reason)
    assert.is_nil(s3.pending)
    assert.same(1, s3.stats.interrupts)
    assert.near(4, s3.cooldown.claw, 1e-9)
    assert.same('lostTarget', s3.Log[#s3.Log].Reason)
  end)

  it("phase_skip_windup_instant_range_pose_and_percent_bounds", function()
    local zero = { x = 0, y = 0, z = 0 }
    -- 跨档跳阶段 + MaxHealth=0 保持原阶段
    local s_skip = Boss.new(mini_boss_cfg(), 0)
    local es = Boss.update(s_skip, 1, 0.1, { Health = 30, MaxHealth = 100, Target = zero })
    assert.is_true(es.phase_changed)
    assert.same({ 'normal', 'phase3', { 'phase2' } }, { es.From, es.to, es.skipped })
    assert.same({ 'phase3', 1, 1, 'phase' }, { s_skip.Phase, s_skip.stats.transitions, s_skip.stats.skipped, s_skip.Log[#s_skip.Log].Kind })
    assert.near(30, s_skip.Percent, 1e-9)
    assert.near(5, s_skip.cooldown.dive, 1e-9)
    local es2 = Boss.update(s_skip, 2, 0.1, { Health = 100, MaxHealth = 0, Target = zero })
    assert.is_nil(es2.phase_changed)
    assert.same('phase3', s_skip.Phase)
    assert.near(30, es2.Percent, 1e-9)

    -- 带前摇先挂起，到点落伤并推后冷却
    local s_wind = Boss.new(mini_boss_cfg({ 'claw' }), 0)
    local inp = { Health = 100, MaxHealth = 100, Target = zero }
    local ew = Boss.update(s_wind, 3, 0.1, inp)
    assert.is_nil(ew.Attack)
    assert.is_true(Boss.winding(s_wind))
    assert.same({ 'claw', 20, true }, { s_wind.pending.Name, s_wind.pending.Damage, s_wind.pending.lethal })
    assert.near(3.5, s_wind.pending.ready_at, 1e-9)
    local early = Boss.update(s_wind, 3.2, 0.1, inp)
    assert.is_nil(early.Attack)
    assert.is_true(Boss.winding(s_wind))
    local landed = Boss.update(s_wind, 3.5, 0.1, inp)
    assert.same({ 'claw', 20, true, false, 1, 1 },
      { landed.Attack.Name, landed.Attack.Damage, landed.Attack.lethal, Boss.winding(s_wind), #s_wind.attack_log, s_wind.stats.Attacks })
    assert.near(5.5, s_wind.cooldown.claw, 1e-9)

    -- 无前摇同帧落伤
    local s_inst = Boss.new(mini_boss_cfg(), 0)
    local ei = Boss.update(s_inst, 3, 0.1, inp)
    assert.same({ 'bite', 10, false, false }, { ei.Attack.Name, ei.Attack.Damage, ei.Attack.lethal, Boss.winding(s_inst) })
    assert.near(6, s_inst.cooldown.bite, 1e-9)

    -- 射程外不挂起也不落伤
    local s_far = Boss.new(mini_boss_cfg({ 'dive' }), 0)
    local ef = Boss.update(s_far, 4, 0.1, { Health = 100, MaxHealth = 100, Target = { x = 100, y = 0, z = 0 } })
    assert.is_nil(ef.Attack)
    assert.is_false(Boss.winding(s_far))
    assert.same(0, s_far.stats.Attacks)

    -- 目标与站位按合法性更新，非法坐标按无目标处理
    local s_pos = Boss.new(mini_boss_cfg(), 0)
    Boss.update(s_pos, 1, 0.1, { Health = 100, MaxHealth = 100, Target = { x = 1, y = 2, z = 3 }, pos = { x = 5, y = 0, z = 7 } })
    assert.same({ 1, 2, 3 }, { s_pos.Target.x, s_pos.Target.y, s_pos.Target.z })
    assert.same({ 5, 0, 7 }, { s_pos.pos.x, s_pos.pos.y, s_pos.pos.z })
    Boss.update(s_pos, 2, 0.1, { Health = 100, MaxHealth = 100, Target = { x = 1 }, pos = { x = 'bad', y = 0, z = 0 } })
    assert.is_nil(s_pos.Target)
    assert.same({ 5, 0, 7 }, { s_pos.pos.x, s_pos.pos.y, s_pos.pos.z })

    -- 血量百分比夹在 0..100，非法返回 nil
    for _, c in ipairs({ { 50, 100, 50 }, { -5, 100, 0 }, { 150, 100, 100 } }) do
      assert.near(c[3], Boss.percent_of(c[1], c[2]), 1e-9)
    end
    for _, c in ipairs({ { 'x', 100 }, { 50, 0 }, { 50, nil } }) do
      assert.is_nil(Boss.percent_of(c[1], c[2]))
    end
  end)
end)

-- 能力 C：巡航叼人（挂点附着、携带跟随、释放）。
-- 失败方式（先列后写）：
--   1. 挂点落在宿主体内：携带物与宿主身体重叠（真机「挂点不穿出」的判定前提）；
--   2. 挂点坐标不随宿主位姿/体型变化：三倍体型或转身后挂点仍按 1 倍、按原始朝向算；
--   3. 携带物被甩开/瞬移：偏离挂点后不回收，或每帧都被判定偏离而抖在原地；
--   4. 越界携带：超出抓取距离仍能叼走；无挂点/无目标也能叼；
--   5. 释放不干净：超时或目标出 NaN 后仍处于携带态、能重复释放、落点算不出。
local function newCarry(cfg, host)
  local Carry = require('common.rules.carry_mount')
  return Carry, Carry.new(cfg, host or { x = 0, y = 0, z = 0 }, 0, 100)
end

describe("TestCarryMount", function()
  local Cfg, Carry, CarryCfg

  before_each(function()
    Cfg = require('common.rules.game_cfg')
    Carry = require('common.rules.carry_mount')
    CarryCfg = Cfg.Ability.Carry
  end)

  it("test_attach_needs_a_target_inside_grab_range", function()
    local state
    Carry, state = newCarry(CarryCfg)
    assert.is_false(Carry.attach(state, nil, 100).Ok)
    assert.are.equal('noTarget', Carry.attach(state, nil, 100).Reason)
    local far = { x = 99, y = 0, z = 0 }
    assert.is_false(Carry.attach(state, far, 100).Ok)
    assert.are.equal('outOfRange', Carry.attach(state, far, 100).Reason)
    assert.is_false(Carry.carried(state))
    local near = { x = 1, y = 0, z = 1 }
    local attach = Carry.attach(state, near, 100)
    assert.is_true(attach.Ok)
    assert.are.equal(CarryCfg.GrabDamage, attach.Damage)
    assert.is_true(Carry.carried(state))
    -- 没有挂点的宿主不吃这套（不能凭空抱走）
    local bareCfg = { Socket = nil, GrabRange = 2.5, GrabDamage = 300,
      Offset = { x = 0, y = 0, z = 2 }, FollowTolerance = 3, MaxCarrySec = 20 }
    local Bare, bareState = newCarry(bareCfg)
    assert.is_false(Bare.attach(bareState, near, 100).Ok)
    assert.are.equal('noSocket', Bare.attach(bareState, near, 100).Reason)
  end)

  it("test_carried_body_is_snapped_back_when_it_drifts", function()
    local state
    Carry, state = newCarry(CarryCfg)
    Carry.attach(state, { x = 1, y = 0, z = 1 }, 100)
    local mount = Carry.mount_point(state.host, state.Offset, state.Yaw)
    -- 容差内不动它，避免每帧都被「纠正」而抖动
    local near = { x = mount.x + 0.1, y = mount.y, z = mount.z }
    local kept = Carry.follow(state, near, 100, 0.05)
    assert.is_false(kept.snapped)
    assert.same(near, kept.Position)
    assert.are.equal(0, state.stats.snaps)
    -- 被甩开后整段钳回挂点
    local away = { x = mount.x + 20, y = mount.y, z = mount.z }
    local snapped = Carry.follow(state, away, 100, 0.05)
    assert.is_true(snapped.snapped)
    assert.same(mount, snapped.Position)
    assert.are.equal(1, state.stats.snaps)
    -- NaN 目标直接释放，绝不把 NaN 写回玩家身上
    local nan = Carry.follow(state, { x = 0 / 0, y = 1, z = 2 }, 101, 0.05)
    assert.is_true(nan.released)
    assert.are.equal('nan', nan.Reason)
    assert.is_false(Carry.carried(state))
    assert.is_false(nan.Position.x ~= nan.Position.x)
  end)

  it("test_carry_expires_and_drops_ahead_of_the_host", function()
    local state
    Carry, state = newCarry(CarryCfg)
    Carry.attach(state, { x = 1, y = 0, z = 1 }, 100)
    state.host = { x = 0, y = 3, z = 0 }
    state.ground_y = 2
    local last = nil
    for step = 1, 600 do
      last = Carry.step(state, 100 + step * 0.05, 0.05)
      if last.released then break end
    end
    assert.is_true(last.released)
    assert.are.equal('timeout', last.Reason)
    assert.is_false(Carry.carried(state))
    -- 落点在宿主前方 DropForward 米、离地 DropHeight 米
    local drop = last.drop_point
    assert.near(state.ground_y + CarryCfg.DropHeight, drop.y, 1e-9)
    assert.is_true(math.abs(drop.z - CarryCfg.DropForward) < 1e-9)
    -- 释放后不再重复触发，也不残留挂点
    local again = Carry.step(state, 200, 0.05)
    assert.is_false(again.released)
    assert.are.equal(false, Carry.release(state, 200, 'manual').Ok)
    assert.are.equal('notCarrying', Carry.release(state, 200, 'manual').Reason)
  end)

  it("test_config_matches_spec", function()
    assert.are.equal(300, CarryCfg.GrabDamage) -- GameSpec §12：沧龙咬中 300
    assert.are.equal('LiftSocket', CarryCfg.Socket) -- 与顶鱼挂点同名
    assert.are.equal(20, CarryCfg.MaxCarrySec)
  end)

  it("test_mount_offset_must_clear_both_bodies", function()
    local cfg = CarryCfg
    local need = cfg.HostHalfHeight + cfg.CarriedHalfHeight
    -- 配置里的嘴部挂点本身必须已经在宿主体外
    local offset = { x = cfg.Offset.x, y = cfg.Offset.y, z = cfg.Offset.z }
    local safe = Carry.safe_offset(offset, cfg.HostHalfHeight, cfg.CarriedHalfHeight)
    assert.is_false(safe.corrected, '默认挂点不该需要纠正')
    assert.is_true(Carry.length(safe.Offset) >= need, '默认挂点必须清空宿主与携带物')
    -- 贴脸的挂点必须被推出去，且保留原方向
    local squeezed = Carry.safe_offset({ x = 0, y = 0.3, z = 0.4 }, cfg.HostHalfHeight, cfg.CarriedHalfHeight)
    assert.is_true(squeezed.corrected)
    assert.is_true(Carry.length(squeezed.Offset) >= need)
    assert.is_true(squeezed.Offset.z > 0.4, '必须在原方向上推出去')
    assert.near(0.4 / 0.3, squeezed.Offset.z / squeezed.Offset.y, 1e-9)
    -- 零位移没有方向可用：给一个确定性方向而不是 NaN
    local zero = Carry.safe_offset({ x = 0, y = 0, z = 0 }, 1, 1)
    assert.is_true(Carry.length(zero.Offset) >= 2)
    assert.is_true(zero.Offset.z > 0)
    assert.are.equal(0, zero.Offset.x)
  end)

  it("test_mount_point_uses_host_pose_and_scaled_offset", function()
    local offset = { x = 0, y = 2, z = 2 }
    local host = { x = 10, y = 5, z = -3 }
    local point = Carry.mount_point(host, offset, 0)
    assert.same({ x = 10, y = 7, z = -1 }, point)
    -- 转身 90 度：挂点跟着宿主朝向走
    local turned = Carry.mount_point(host, offset, math.pi / 2)
    assert.near(12, turned.x, 1e-9)
    assert.near(7, turned.y, 1e-9)
    assert.near(-3, turned.z, 1e-9)
    -- 三倍体型：挂点位移随体型放大，挂件才不会陷进放大的身体
    local BodyScale = require('common.rules.body_scale')
    local base = { CapsuleHeight = Cfg.Ability.BodyScale.CapsuleHeight,
      SocketOffset = { x = 0, y = 2, z = 2 } }
    local one = BodyScale.derive(1, base)
    local three = BodyScale.derive(3, base)
    local p1 = Carry.mount_point(host, one.SocketOffset, 0)
    local p3 = Carry.mount_point(host, three.SocketOffset, 0)
    assert.is_true(p3.y > p1.y and p3.z > p1.z)
    assert.are.equal(11, p3.y)
  end)

  it("test_step_without_carry_is_a_noop", function()
    local state
    Carry, state = newCarry(CarryCfg)
    local events = Carry.step(state, 100.05, 0.05)
    assert.is_false(events.released)
    assert.is_nil(events.Position)
    assert.are.equal(1, state.stats.frames)
  end)
end)

-- 能力 B：飞行与俯冲（common/flight_path.lua）。
-- 失败方式（先列后写）：
--   1. 越界：飞过钓鱼区围栏（借飞行跨区）、超过 20 米高度上限、掉到地面以下；
--   2. 一帧过大：dt 补算让单帧位移越过围栏（钳制被跳过）；
--   3. NaN 污染：位置或速度里出现 NaN/inf 后一直传播，单位从此不可见也救不回来；
--   4. 漂移：被外力顶飞后不回归航线，或每帧都被判定漂移而抖在原地；
--   5. 俯冲节奏：不俯冲 / 每帧都俯冲 / 俯冲后不回巡航高度 / 无目标时仍朝空目标俯冲。
local function flightBounds()
  return { MinX = -10, MaxX = 10, MinZ = -10, MaxZ = 10, bottom_y = -5, top_y = 40,
    ground_y = 2, ceiling_y = 22 }
end

local function newFlight(cfg, profile, start)
  local FlightPath = require('common.rules.flight_path')
  local state = FlightPath.new(flightBounds(), cfg, profile or {}, start or { x = 0, y = 14, z = 0 }, 100)
  return FlightPath, state
end

describe("TestFlightPath", function()
  local Cfg, Fly, FlightCfg

  before_each(function()
    Cfg = require('common.rules.game_cfg')
    Fly = require('common.rules.flight_path')
    FlightCfg = Cfg.Ability.Flight
  end)

  it("test_bounds_come_from_zone_scene_and_cap_the_ceiling", function()
    local zone = require('tests.support.zone_fixtures').snapshot(Cfg).Zones[Cfg.Zones[1].Id]
    local bounds = Fly.bounds_of(zone, FlightCfg)
    assert.are.equal(zone.Boundary.MinX, bounds.MinX)
    assert.are.equal(zone.Boundary.MaxZ, bounds.MaxZ)
    assert.are.equal(zone.SafeSpot.y, bounds.ground_y)
    assert.are.equal(zone.SafeSpot.y + FlightCfg.MaxHeight, bounds.ceiling_y)
    -- 场景合同缺 MaxFlightHeight 时用配置兜底，不能没有天花板
    local patched = {}
    for k, v in pairs(zone.Boundary) do patched[k] = v end
    patched.max_flight_height = nil
    assert.are.equal(zone.SafeSpot.y + FlightCfg.MaxHeight,
      Fly.bounds_of({ Boundary = patched, SafeSpot = zone.SafeSpot }, FlightCfg).ceiling_y)
    -- 没有围栏就没有飞行（不能无边界乱飞）
    assert.is_nil(Fly.bounds_of(nil, FlightCfg))
    assert.is_nil(Fly.bounds_of({ SafeSpot = zone.SafeSpot }, FlightCfg))
    assert.is_nil(Fly.bounds_of({ Boundary = { MinX = 0 / 0 } }, FlightCfg))
  end)

  it("test_ceiling_clamp_keeps_the_fish_under_the_flight_ceiling", function()
    -- 票面「20 米飞行」：巡航目标高得离谱时也必须顶在天花板（地面 + MaxHeight）上
    local state
    Fly, state = newFlight(FlightCfg, { CruiseHeight = 999, DiveIntervalSec = 20 })
    local ceiling, yLogged = 0, false
    for step = 1, 60 do
      Fly.step(state, 100 + step * 0.05, 0.05)
      ceiling = math.max(ceiling, state.pos.y)
      assert.is_true(state.pos.y <= 22, 'y ' .. tostring(state.pos.y))
    end
    assert.is_true(ceiling > 21.9 and ceiling <= 22, '必须顶到天花板，实际 ' .. tostring(ceiling))
    for _, entry in ipairs(state.clamp_log) do
      if entry.axis == 'y' then yLogged = true end
    end
    assert.is_true(yLogged, '高度上限越界必须记进 ClampLog')
  end)

  it("test_dive_cadence_and_recovery_without_target", function()
    local state
    Fly, state = newFlight(FlightCfg, { CruiseHeight = 12, DiveIntervalSec = 20, DiveDamage = 30 })
    Fly.set_target(state, { x = 0, y = 2, z = 0 })
    local now, dives, minY = 100, 0, state.pos.y
    for step = 1, 1210 do -- 60.5 秒（第 3 次俯冲在 60 秒整触发，多跑半秒避免边界抖动）
      now = now + 0.05
      local events = Fly.step(state, now, 0.05)
      if events.dive then dives = dives + 1 end
      minY = math.min(minY, state.pos.y)
    end
    assert.are.equal(3, dives) -- 20 秒一次，60 秒三次
    assert.are.equal(3, state.stats.dives)
    assert.is_true(minY < 12, '俯冲必须真的降低高度')
    assert.is_true(minY >= 2, '俯冲不得钻到地面以下')
    -- 第三次俯冲在 60 秒整刚好触发，再跑 4 秒让它落底并爬回
    for step = 1, 80 do
      now = now + 0.05
      Fly.step(state, now, 0.05)
      minY = math.min(minY, state.pos.y)
    end
    assert.is_true(state.pos.y > 12, '俯冲结束必须爬回巡航高度')
    assert.are.equal('cruise', state.Phase)
    assert.are.equal(3, state.stats.dives, '爬回过程不得再触发俯冲')
    -- 无目标时只巡航，不俯冲
    Fly.set_target(state, nil)
    local solo = 0
    for step = 1, 600 do
      now = now + 0.05
      if Fly.step(state, now, 0.05).dive then solo = solo + 1 end
    end
    assert.are.equal(0, solo)
    assert.are.equal(3, state.stats.dives)
  end)

  it("test_external_shove_is_pulled_back_to_the_route", function()
    local state
    Fly, state = newFlight(FlightCfg, { CruiseHeight = 12, DiveIntervalSec = 20 })
    Fly.step(state, 100.1, 0.1)
    local route = { x = state.pos.x, y = state.pos.y, z = state.pos.z }
    state.pos.x = state.pos.x + 30 -- 被顶飞
    local events = Fly.step(state, 100.2, 0.1)
    assert.is_true(events.drift)
    assert.are.equal(1, state.stats.drifts)
    assert.is_true(math.abs(state.pos.x - route.x) < 1e-9)
    assert.is_true(state.last.x < 10, '回退点必须是合法点')
  end)

  it("test_huge_dt_cannot_step_over_the_fence", function()
    local state
    Fly, state = newFlight(FlightCfg, { CruiseHeight = 12, DiveIntervalSec = 20 })
    Fly.set_target(state, { x = 500, y = 12, z = 0 })
    local before = state.pos.x
    Fly.step(state, 101, 5) -- 一帧补算 5 秒
    assert.is_true(state.pos.x - before <= FlightCfg.MaxStepSec * FlightCfg.DiveSpeed + 1e-9)
    assert.is_true(state.pos.x <= 10)
    assert.are.equal(1, state.stats.step_truncations)
  end)

  it("test_nan_position_recovers_to_last_legal_point", function()
    local state
    Fly, state = newFlight(FlightCfg, { CruiseHeight = 12, DiveIntervalSec = 20 })
    Fly.step(state, 100.1, 0.1)
    local safe = { x = state.pos.x, y = state.pos.y, z = state.pos.z }
    state.pos.x = 0 / 0
    local events = Fly.step(state, 100.2, 0.1)
    assert.is_true(events.nan)
    assert.are.equal(1, state.stats.nan_recoveries)
    assert.are.equal(safe.x, state.pos.x)
    assert.are.equal(safe.z, state.pos.z)
    assert.same({ x = 0, y = 0, z = 0 }, state.vel)
    -- inf 与速度里的坏值同理
    state.vel.y = math.huge
    assert.is_true(Fly.step(state, 100.3, 0.1).nan)
    assert.are.equal(2, state.stats.nan_recoveries)
    local ok, finite = pcall(function()
      return state.pos.x == state.pos.x and math.abs(state.pos.x) < math.huge
        and math.abs(state.pos.y) < math.huge and math.abs(state.pos.z) < math.huge
    end)
    assert.is_true(ok and finite)
  end)

  it("test_target_outside_bounds_is_clamped_every_frame", function()
    local state
    Fly, state = newFlight(FlightCfg, { CruiseHeight = 12, DiveIntervalSec = 20 })
    Fly.set_target(state, { x = 999, y = 999, z = -999 })
    local clamps = 0
    for step = 1, 600 do
      local events = Fly.step(state, 100 + step * 0.05, 0.05)
      clamps = clamps + (events.clamped or 0)
      assert.is_true(state.pos.x >= -10 and state.pos.x <= 10, 'x ' .. tostring(state.pos.x))
      assert.is_true(state.pos.z >= -10 and state.pos.z <= 10, 'z ' .. tostring(state.pos.z))
      assert.is_true(state.pos.y <= 22, 'y ' .. tostring(state.pos.y))
      assert.is_true(state.pos.y >= -5, 'y ' .. tostring(state.pos.y))
    end
    assert.is_true(clamps > 0, '越界必须被记录')
    assert.are.equal(clamps, state.stats.clamps)
    assert.is_true(#state.clamp_log > 0)
    assert.are.equal('x', state.clamp_log[1].axis)
  end)

  local function fence(extra)
    local b = { MinX = -10, MaxX = 10, MinZ = -10, MaxZ = 10 }
    for k, v in pairs(extra or {}) do b[k] = v end
    return b
  end

  it("bounds_refuses_broken_fence_and_falls_back_on_missing_numbers", function()
    assert.is_nil(Fly.bounds_of(nil, FlightCfg))
    assert.is_truthy(Fly.bounds_of({ Boundary = fence() }, FlightCfg))
    assert.is_nil(Fly.bounds_of({ SafeSpot = { y = 2 } }, FlightCfg))
    assert.is_nil(Fly.bounds_of({ Boundary = 'x' }, FlightCfg))
    for _, key in ipairs({ 'MinX', 'MaxX', 'MinZ', 'MaxZ' }) do
      for _, bad in ipairs({ 0 / 0, math.huge, -math.huge, 'x', true }) do
        local b = fence()
        b[key] = bad
        assert.is_nil(Fly.bounds_of({ Boundary = b }, FlightCfg), key .. ' 为 ' .. tostring(bad) .. ' 时不得给边界')
      end
      local b = fence()
      b[key] = nil
      assert.is_nil(Fly.bounds_of({ Boundary = b }, FlightCfg), key .. ' 缺失时不得给边界')
    end
    assert.same({ MinX = -10, MaxX = 10, MinZ = -10, MaxZ = 10, bottom_y = -5, top_y = 40,
      ground_y = 2, ceiling_y = 20, MaxHeight = 18 },
      Fly.bounds_of({ Boundary = fence({ bottom_y = -5, top_y = 40, max_flight_height = 18 }),
        SafeSpot = { y = 2 } }, FlightCfg))

    -- 缺失数值回落默认值
    local bare = Fly.bounds_of({ Boundary = fence() }, FlightCfg)
    assert.same({ 0, -30, 60, FlightCfg.MaxHeight, FlightCfg.MaxHeight },
      { bare.ground_y, bare.bottom_y, bare.top_y, bare.MaxHeight, bare.ceiling_y })
    assert.are.equal(0, Fly.bounds_of({ Boundary = fence(), SafeSpot = { y = 0 / 0 } }, FlightCfg).ground_y)
    for _, bad in ipairs({ 0, -3, 0 / 0, 'x' }) do
      local flat = Fly.bounds_of({ Boundary = fence({ max_flight_height = bad, top_y = 5 }) }, FlightCfg)
      assert.are.equal(FlightCfg.MaxHeight, flat.MaxHeight, tostring(bad))
      assert.are.equal(5, flat.ceiling_y, tostring(bad))
    end
    local capped = Fly.bounds_of({ Boundary = fence({ max_flight_height = 5 }), SafeSpot = { y = 3 } }, FlightCfg)
    assert.same({ 5, 3, -27, 8 }, { capped.MaxHeight, capped.ground_y, capped.bottom_y, capped.ceiling_y })
    assert.are.equal(FlightCfg.MaxHeight, Fly.bounds_of({ Boundary = fence() }).MaxHeight)
  end)

  it("step_normalizes_bad_dt_and_clamps_vertical_speed", function()
    local state = Fly.new(flightBounds(), FlightCfg, { CruiseHeight = 12 }, { x = 0, y = 12, z = 0 }, 100)
    local before = { x = state.pos.x, y = state.pos.y, z = state.pos.z }
    for _, dt in ipairs({ 0 / 0, -0.5, math.huge, -math.huge }) do
      local events = Fly.step(state, 100.05, dt)
      assert.is_false(events.nan, tostring(dt))
      assert.same(before, { x = state.pos.x, y = state.pos.y, z = state.pos.z })
    end
    assert.is_false(Fly.step(state, 0 / 0, 0.05).nan)
    assert.are.equal(100.05, state.last_at)

    -- 双向垂直速度夹在 ClimbSpeed
    local down = Fly.new(flightBounds(), FlightCfg, { CruiseHeight = 0 }, { x = 0, y = 12, z = 0 }, 100)
    Fly.step(down, 100.05, 0.05)
    assert.are.equal(-FlightCfg.ClimbSpeed, down.vel.y)
    local up = Fly.new(flightBounds(), FlightCfg, { CruiseHeight = 999 }, { x = 0, y = 2, z = 0 }, 100)
    Fly.step(up, 100.05, 0.05)
    assert.are.equal(FlightCfg.ClimbSpeed, up.vel.y)
  end)

  it("leap_mode_jumps_up_then_returns_to_cruise", function()
    local state = Fly.new(flightBounds(), FlightCfg,
      { Mode = 'leap', CruiseHeight = 0, DiveIntervalSec = 15, DiveDamage = 100, LeapHeight = 8 },
      { x = 0, y = 2, z = 0 }, 100)
    local quiet = Fly.step(state, 100.05, 0.05)
    assert.is_false(quiet.dive)
    assert.are.equal('cruise', state.Phase)

    local jumped = Fly.step(state, 115.05, 0.05)
    assert.same({ true, 100, 'leap', 1 }, { jumped.dive, jumped.diveDamage, state.Phase, state.stats.dives })
    assert.near(116.55, state.phase_ends_at, 1e-9)
    assert.near(130.05, state.next_dive_at, 1e-9)

    local x_mid, z_mid = state.pos.x, state.pos.z
    local mid = Fly.step(state, 115.8, 0.05)
    assert.same({ 'leap', 10, 0, x_mid, z_mid }, { mid.phase, state.pos.y, state.vel.y, state.pos.x, state.pos.z })

    local landed = Fly.step(state, 116.6, 0.05)
    assert.same({ 'cruise', 1, 10 }, { landed.phase, state.stats.dives, state.pos.y })
    assert.near(131.6, state.next_dive_at, 1e-9)
  end)

  it("target_cruise_orbits_target_smoothly_without_overhead_overshoot_jitter", function()
    local wide = { MinX = -60, MaxX = 60, MinZ = -60, MaxZ = 60, bottom_y = -10, top_y = 60, ground_y = 0, ceiling_y = 20 }
    local target = { x = 0, y = 0, z = 0 }
    local state = Fly.new(wide, FlightCfg, { CruiseHeight = 12, DiveIntervalSec = math.huge, Speed = 20 },
      { x = 0, y = 12, z = 0 }, 100)
    Fly.set_target(state, target)

    local dt, now, prev_vx, prev_vz = 1 / 30, 100, nil, nil
    local min_dist, max_dist = math.huge, 0
    for frame = 1, 600 do
      now = now + dt
      Fly.step(state, now, dt)
      if frame >= 60 then
        local dx, dz = state.pos.x - target.x, state.pos.z - target.z
        local dist = math.sqrt(dx * dx + dz * dz)
        min_dist, max_dist = math.min(min_dist, dist), math.max(max_dist, dist)
        assert.is_true(dist >= 5 and dist <= 12, '第 ' .. frame .. ' 帧水平距离越界：' .. tostring(dist))
        local spd = math.sqrt(state.vel.x * state.vel.x + state.vel.z * state.vel.z)
        assert.is_true(spd > 1, '第 ' .. frame .. ' 帧盘旋水平速率异常：' .. tostring(spd))
        if prev_vx ~= nil then
          local prev_spd = math.sqrt(prev_vx * prev_vx + prev_vz * prev_vz)
          local cos_sim = (prev_vx * state.vel.x + prev_vz * state.vel.z) / (prev_spd * spd)
          assert.is_true(cos_sim > 0.9, '第 ' .. frame .. ' 帧出现方向抖动，cos=' .. tostring(cos_sim))
        end
        prev_vx, prev_vz = state.vel.x, state.vel.z
      end
    end
    assert.is_true(min_dist >= 9.5 and max_dist <= 10.5,
      string.format('默认盘旋半径应稳定在 10m 附近，实际 [%.3f, %.3f]', min_dist, max_dist))

    local custom = Fly.new(wide, FlightCfg,
      { CruiseHeight = 12, DiveIntervalSec = math.huge, Speed = 20, TargetOrbitRadius = 7 },
      { x = 58, y = 12, z = 0 }, 100)
    Fly.set_target(custom, { x = 58, y = 0, z = 0 })
    local custom_now = 100
    for _ = 1, 180 do
      custom_now = custom_now + dt
      Fly.step(custom, custom_now, dt)
      assert.is_true(custom.pos.x >= wide.MinX and custom.pos.x <= wide.MaxX)
      assert.is_true(custom.pos.z >= wide.MinZ and custom.pos.z <= wide.MaxZ)
    end
    assert.are.equal(0, custom.stats.clamps)
  end)
end)
