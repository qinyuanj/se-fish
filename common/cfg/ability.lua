local BossMoves = require('common.cfg.boss_moves')

-- 电鳗战斗与技能共用同一配置表（CastSec 须小于放电间隔，否则下一次会被 InCast 拒绝）。
local EelAbilityCfg = {
    Index = 0, AnchorBehavior = "eel_discharge", Radius = 5, Damage = 10,
    DischargeCount = 5, DischargeIntervalSec = 1, CastSec = 0.5, SleepSec = 10,
    SleepRollRadians = math.pi / 2, FlailRadians = 0.45, FlailHz = 8,
}

-- 运行时动画 ID（勿从 data/OfficialAsset.lua motion 段取；Throw 取 26646，目录投掷类 25860/26649-26651 运行时长度为 0）
local AttackAnim = {
    Fist = 'official://animation/24318', Knuckle = 'official://animation/24315',
    Dagger = 'official://animation/24287', Axe = 'official://animation/24358',
    Pistol = 'official://animation/24322', Rifle = 'official://animation/24323',
    Auto = 'official://animation/24324', Rocket = 'official://animation/24325',
    Throw = 'official://animation/26646',
}

local function melee(dmg, interval, range, anim, effect_kind)
    return { Damage = dmg, IntervalSec = interval, Range = range, Anim = anim, Effect = effect_kind and { Kind = effect_kind } or nil }
end
local function dagger(dmg, effect_kind) return melee(dmg, 0.5, 3, AttackAnim.Dagger, effect_kind) end
local function axe(dmg, effect_kind) return melee(dmg, 1.0, 4, AttackAnim.Axe, effect_kind) end
---@return table<string, any>
local function gun(dmg, interval, mag, anim, extra)
    ---@type table<string, any>
    local row = { Damage = dmg, IntervalSec = interval, Magazine = mag, Anim = anim }
    if extra then for k, v in pairs(extra) do row[k] = v end end
    return row
end

local ROCKET_SPLASH = { Damage = 100, Radius = 5 }
local m_leap, m_head = BossMoves.get('mosasaur', 'leap'), BossMoves.get('mosasaur', 'head')
local m_bite, m_contact = BossMoves.get('mosasaur', 'bite'), BossMoves.get('mosasaur', 'contact')

local Ability = {
    FishAbilities = { eel = EelAbilityCfg },
    InitialAbilities = {
        {
            Index = 0, AnchorBehavior = "melee_hit", CdSec = 0, CastSec = 0.3,
            AnchorAttributes = {
                Duration = 0.3,
                ABILITY_ANOSTATE_HITBOX_OFFSET = { x = 0, y = 1, z = 2 },
                ABILITY_ANOSTATE_HITBOX_SCALE = { x = 3, y = 2, z = 3 },
                ABILITY_ANOSTATE_BULLET_DAMAGE = 25.0,
                ABILITY_ANOSTATE_HITPOWER = 0.0,
            },
        },
    },
    Unarmed = melee(5, 0.5, 2, AttackAnim.Fist),
    MeleeWeapons = {
        item134 = melee(10, 0.5, 2, AttackAnim.Knuckle),
        item135 = dagger(15), item152 = dagger(15, 'poison'),
        item153 = dagger(18), item154 = dagger(18), item155 = dagger(18), item156 = dagger(18),
        item136 = axe(40), item157 = axe(52), item158 = axe(52), item159 = axe(40, 'burn'),
        item160 = axe(60), item161 = axe(68),
    },
    GunShared = { ReloadSec = 2, Range = 30, ActionCooldownSec = 0.1 },
    Guns = {
        item137 = gun(10, 1.0, 10, AttackAnim.Pistol),
        item138 = gun(20, 1.5, 2, AttackAnim.Rifle, { Pellets = 5, SpreadDeg = 12 }),
        item139 = gun(13, 0.15, 30, AttackAnim.Auto, { Auto = true }),
        item140 = gun(20, 0.2, 30, AttackAnim.Auto, { Auto = true }),
        item141 = gun(200, 1.5, 5, AttackAnim.Rifle),
        item142 = gun(500, 2.0, 1, AttackAnim.Rocket, { Splash = ROCKET_SPLASH }),
        item162 = gun(15, 1.0, 15, AttackAnim.Pistol),
        item163 = gun(10, 1.0, 10, AttackAnim.Pistol, { Effect = { Kind = 'frost' } }),
        item164 = gun(10, 1.0, 10, AttackAnim.Pistol, { Effect = { Kind = 'paralyze' } }),
        item165 = gun(30, 0.2, 30, AttackAnim.Auto, { Auto = true }),
        item166 = gun(500, 1.0, 10, AttackAnim.Rocket, { Auto = true, Splash = ROCKET_SPLASH }),
    },
    StatusEffects = {
        poison = { MaxStacks = 5, TickSec = 1, DamagePerStack = 1, DurationSec = 3 },
        burn = { MaxStacks = 5, TickSec = 1, DamagePerStack = 4, DurationSec = 3 },
        frost = { SlowPercent = 30, DurationSec = 3, Stackable = false },
        paralyze = { DurationSec = 0.5, Stackable = false },
    },
    SpeedPotion = { Item = 'item167', StepPercent = 10, MaxPotions = 20, MaxFactor = 3 },
    -- BaseController 默认 WalkSpeed 7.0；运行时以入图捕获速度为准，此值为兜底。
    MoveSpeed = { Base = 7 },
    Explosives = { item143 = { Damage = 50 }, item144 = { Damage = 100 }, item145 = { Damage = 150 } },
    Throw = {
        Range = 20, ExplosionRadius = 5, FishMin = 3, FishMax = 5, FishRodLevel = 1,
        FishTtlSec = 60, FlightSec = 0.8, ArcHeight = 3, LongPressSec = 0.35, Anim = AttackAnim.Throw,
    },
    BodyScale = {
        Base = 1, Step = 0.2, Max = 3, MaxPotions = 10,
        HealthBase = 300, HealthStepPercent = 20, HealthMax = 900,
        CapsuleHeight = 2, CameraDistance = 13, InteractRange = 2, PotionItem = 'item168',
    },
    Flight = {
        MaxHeight = 20, MaxStepSec = 0.25, DriftTolerance = 4, Speed = 20, CruiseHeight = 12,
        DiveSpeed = 30, ClimbSpeed = 8, DiveSec = 3, DiveIntervalSec = 20, DiveDamage = 30,
        LeapHeight = 8, LeapSec = 1.5, AggroRange = 60, DiveRadius = 5,
        ReefDiveWarnSec = 1, ReefDiveSec = 0.8, ThrowFlightSec = 1.2, ThrowMesh = 'official://mesh/9000228',
        Species = {
            fish47Elite = { CruiseHeight = 12, DiveIntervalSec = 20, DiveDamage = 30 },
            fish48Boss = { CruiseHeight = 15, DiveIntervalSec = 20, DiveDamage = 260,
                ThrowIntervalSec = 4, ThrowRadius = 5, ThrowDamage = 100 },
            fish55Elite = { Mode = 'leap', CruiseHeight = 0, DiveIntervalSec = 15, DiveDamage = 100 },
        },
        FallbackBounds = nil,
    },
    Carry = {
        Socket = 'LiftSocket', Offset = { x = 0, y = 1.6, z = 2.0 },
        HostHalfHeight = 1.2, CarriedHalfHeight = 1.0, GrabRange = 2.5, GrabDamage = 300,
        FollowTolerance = 3, DropHeight = 1.5, DropForward = 2, MaxCarrySec = 20,
        ContactIntervalSec = 1, ContactDamage = 150, FallDamage = 0,
    },
    Aquatic = {
        LeapIntervalSec = m_leap.Schedule.Sec, LeapWindupSec = 1, LeapSec = 1.5, LeapHeight = 8,
        LeapRadius = m_leap.Range, LeapDamage = m_leap.Damage.Value,
        HeadRadius = m_head.Range, HeadWindupSec = m_head.Warning.WindupSec, HeadDamage = m_head.Damage.Value,
        GrabDamage = m_bite.Damage.Value, ContactDamage = m_contact.Damage.Value, ContactRange = m_contact.Range,
    },
    BossPhase = {
        Thresholds = BossMoves.Phases.godzilla.Thresholds,
        AttackSets = BossMoves.Phases.godzilla.AttackSets,
        Attacks = BossMoves.attack_table('godzilla'),
        Species = { fish56Boss = true },
        Chase = { BiteRange = 4, BiteCooldownSec = 2 },
    },
    SpecialItem = {
        Items = { item169 = 'wings', item170 = 'godzilla' }, ReLimitSec = 0.1,
        Wings = {
            ClimbSpeed = 8, DescendSpeed = 3, MaxStepSec = 0.25, LandEpsilon = 0.05,
            AppearanceAssetId = nil, Socket = 'Spine', Offset = { x = 0, y = 0, z = 0 },
        },
        Godzilla = {
            AppearanceAssetId = nil,
            Breath = { DurationSec = 3, Range = 30, TotalDamage = 1000, TickSec = 0.25, Width = 3, CooldownSec = 20 },
        },
    },
}

return Ability
