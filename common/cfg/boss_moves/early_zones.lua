-- 鱼塘、虾池、蟹湖、树林岛的精英与首领招式表（由 common/cfg/boss_moves.lua 门面组装）。
local function mv(fish, name, move, move_name, clause, range, dmg, sched, warn, dodge, extra)
  warn = warn or { Kind = 'none', WindupSec = 0 }
  local row = {
    Fish = fish, Name = name, Move = move, MoveName = move_name, Clause = clause, Range = range,
    Damage = type(dmg[1]) == 'string' and { Kind = dmg[1], Value = dmg[2], From = dmg[3] }
      or { Kind = 'flat', Value = dmg[1], From = dmg[2] },
    Schedule = sched, Warning = warn,
    Dodge = type(dodge) == 'string' and { Kind = dodge, Sec = warn.WindupSec or 0, Range = range } or dodge,
  }
  if extra then for k, v in pairs(extra) do row[k] = v end end
  return row
end

return {
  mv('eel', '电鳗', 'discharge', '放电', '12-07', 5,
    { 10, '§12 表：5 米内每秒 10' }, { Kind = 'interval', Sec = 1, DurationSec = 5, RestSec = 10 },
    { Kind = 'circle', WindupSec = 0.5, Notice = 'bossDischarge' }, 'telegraph'),
  mv('gar', '鳄雀鳝', 'bite', '头部追咬', '12-08', 2.5,
    { 30, '§12 表：追咬 30' }, { Kind = 'cooldown', Sec = 1.5 },
    { Kind = 'cone', WindupSec = 1.5 }, 'telegraph'),
  mv('shrimp', '虾霸', 'claw', '蟹钳双击', '12-10', 2.5,
    { 20, '§12 表：基础攻击 20' }, { Kind = 'interval', Sec = 2, ActivitySec = 15, StunSec = 5 },
    { Kind = 'cone', WindupSec = 2 }, 'telegraph'),
  mv('shrimp', '虾霸', 'tail', '尾刺击飞', '12-10', 2.5,
    { 20, '§12 定案：尾刺独立取基础攻击 20' }, { Kind = 'combo', Count = 2, StepSec = 2 },
    { Kind = 'circle', WindupSec = 2 }, 'telegraph'),
  mv('dragon', '小白龙', 'peck', '啄击', '12-12', 3.2,
    { 50, '§12 表：啄击 50' }, { Kind = 'interval', Sec = 1.5 }, nil, 'distance'),
  mv('dragon', '小白龙', 'rain', '雨云', '12-13', 10,
    { 50, '§12 正文：每秒 50' }, { Kind = 'period', Sec = 30, DurationSec = 6 },
    { Kind = 'circle', WindupSec = 1 }, 'telegraph', { Delivery = 'projectile', Landing = 'self' }),
  mv('dragon', '小白龙', 'dive', '飞起俯冲', '12-14', 2.5,
    { 50, '§12 定案：飞起俯冲 50' }, { Kind = 'period', Sec = 30, StunSec = 5 },
    { Kind = 'circle', WindupSec = 1 }, 'telegraph', { Delivery = 'diveLine', Landing = 'target' }),
  mv('kingCrab', '帝王蟹', 'jab', '前方乱刺', '12-15', 2.5,
    { 15, '§12 正文：每下 15' }, { Kind = 'interval', Sec = 5, Count = 6, StepSec = 0.2, ActivitySec = 30, StunSec = 5 },
    { Kind = 'cone', WindupSec = 0.5 }, 'telegraph'),
  mv('crabBoss', '蟹老板', 'pinch', '正面双击', '12-17', 3.4,
    { 20, '§12 表：基础攻击 20' }, { Kind = 'cooldown', Sec = 4, Count = 2, StepSec = 0.2 },
    { Kind = 'cone', WindupSec = 0.5 }, 'telegraph'),
  mv('crabBoss', '蟹老板', 'charge', '冲撞', '12-18', 3.4,
    { 20, '§12 定案：冲撞伤害 20' }, { Kind = 'period', Sec = 30, DurationSec = 1.2 },
    { Kind = 'line', WindupSec = 0.5, Width = 3.4 }, 'telegraph'),
  mv('crabBoss', '蟹老板', 'spin', '旋转', '12-19', 3,
    { 30, '§12 正文：碰触伤害 30' }, { Kind = 'period', Sec = 25, DurationSec = 5 },
    { Kind = 'circle', WindupSec = 1 }, 'telegraph'),
  mv('swordfish', '剑鱼', 'swing', '左右挥头', '12-20', 3.4,
    { 20, '§12 表：基础攻击 20' }, { Kind = 'cooldown', Sec = 2 }, nil, 'distance'),
  mv('swordfish', '剑鱼', 'jump', '高跃', '12-21', 5,
    { 100, '§12 正文：落地 5 米范围 100' }, { Kind = 'period', Sec = 50, Distance = 10 },
    { Kind = 'circle', WindupSec = 1 }, 'outrun', { Delivery = 'diveArea', Landing = 'random' }),
  mv('shark', '三头鲨', 'sweep', '扫头', '12-22', 3.6,
    { 25, '§12 表：基础攻击 25' }, { Kind = 'cooldown', Sec = 3 }, nil, 'distance'),
  mv('shark', '三头鲨', 'roll', '翻滚接触', '12-23', 3.6,
    { 'contact', 25, '§12 定案：翻滚接触每秒 25' }, { Kind = 'contact', Sec = 1 }, nil, 'distance'),
  mv('shark', '三头鲨', 'jump', '高跃', '12-24', 10,
    { 200, '§12 正文：10 米范围 200' }, { Kind = 'period', Sec = 20, Distance = 15 },
    { Kind = 'circle', WindupSec = 1 }, 'outrun', { Delivery = 'diveArea', Landing = 'random' }),
}
