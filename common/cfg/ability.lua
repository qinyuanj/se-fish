local BossMoves = require('common.cfg.boss_moves')

-- 电鳗战斗与技能共用同一配置表，保证 FishCombat 与 FishAbilities 单一真源。
-- 每次放电 = 一次技能施法（复用挥砍预设，CastSec 是单次施法窗口，须小于放电间隔，否则下一次会被 InCast 拒绝）。
local EelAbilityCfg = {
    AssetId = "map://preset/ucc31d1999a543a7ab329eff1fd3c00d",
    Index = 0,
    Anchor = "map://preset/u471a1004c1f43f1ae6ebe4ee2bcd080",
    AnchorBehavior = "eel_discharge",
    Radius = 5,
    Damage = 10,
    DischargeCount = 5,
    DischargeIntervalSec = 1,
    CastSec = 0.5,
    SleepSec = 10,
    SleepRollRadians = math.pi / 2,
    FlailRadians = 0.45,
    FlailHz = 8,
}

-- 编辑器不认包内 ---@export_prefab_type 自定义预设类型；锚点壳会在 Parent=World 时提前执行。
-- change-asset-value 不覆盖壳内已声明属性；AnchorAttributes 须在挂接前 SetAttribute（含 melee_hit 的 Duration > 0）。
-- data/OfficialAsset.lua 的 motion 段 ID 不是运行时 ID（同名「钓鱼」那里是 20880，运行时是 24450），不要从那里取。
local AttackAnim = {
    Fist = 'official://animation/24318',
    Knuckle = 'official://animation/24315',
    Dagger = 'official://animation/24287',
    Axe = 'official://animation/24358',
    Pistol = 'official://animation/24322',
    Rifle = 'official://animation/24323',
    Auto = 'official://animation/24324',
    Rocket = 'official://animation/24325',
    Throw = 'official://animation/26646',    -- 攻击（目录里的投掷类 25860、26649–26651 运行时加载长度为 0，试玩实测不播）
}

local Ability = {
    ManagerPreset = "map://preset/ubdb4a7e737d4eddb87729e9055ba375",
    -- 每次放电 = 一次技能施法（复用挥砍预设，CastSec 是单次施法窗口，须小于放电间隔，否则下一次会被 InCast 拒绝）；
    FishAbilities = {
        eel = EelAbilityCfg,
    },
    InitialAbilities = {
        {
            AssetId = "map://preset/ucc31d1999a543a7ab329eff1fd3c00d",
            Index = 0,
            Anchor = "map://preset/u471a1004c1f43f1ae6ebe4ee2bcd080",
            AnchorBehavior = "melee_hit",
            CdSec = 0,
            CastSec = 0.3,
            AnchorAttributes = {
                Duration = 0.3,
                ABILITY_ANOSTATE_HITBOX_OFFSET = { x = 0, y = 1, z = 2 },
                ABILITY_ANOSTATE_HITBOX_SCALE = { x = 3, y = 2, z = 3 },
                ABILITY_ANOSTATE_BULLET_DAMAGE = 25.0,
                ABILITY_ANOSTATE_HITPOWER = 0.0,
            },
        },
    },
    Unarmed = { Damage = 5, IntervalSec = 0.5, Range = 2, Anim = AttackAnim.Fist },
    MeleeWeapons = {
        item134 = { Damage = 10, IntervalSec = 0.5, Range = 2, Anim = AttackAnim.Knuckle },
        item135 = { Damage = 15, IntervalSec = 0.5, Range = 3, Anim = AttackAnim.Dagger },
        item136 = { Damage = 40, IntervalSec = 1.0, Range = 4, Anim = AttackAnim.Axe },
        item152 = { Damage = 15, IntervalSec = 0.5, Range = 3, Anim = AttackAnim.Dagger,
                    Effect = { Kind = 'poison' } },
        item153 = { Damage = 18, IntervalSec = 0.5, Range = 3, Anim = AttackAnim.Dagger },
        item154 = { Damage = 18, IntervalSec = 0.5, Range = 3, Anim = AttackAnim.Dagger },
        item155 = { Damage = 18, IntervalSec = 0.5, Range = 3, Anim = AttackAnim.Dagger },
        item156 = { Damage = 18, IntervalSec = 0.5, Range = 3, Anim = AttackAnim.Dagger },
        item157 = { Damage = 52, IntervalSec = 1.0, Range = 4, Anim = AttackAnim.Axe },
        item158 = { Damage = 52, IntervalSec = 1.0, Range = 4, Anim = AttackAnim.Axe },
        item159 = { Damage = 40, IntervalSec = 1.0, Range = 4, Anim = AttackAnim.Axe,
                    Effect = { Kind = 'burn' } },
        item160 = { Damage = 60, IntervalSec = 1.0, Range = 4, Anim = AttackAnim.Axe },
        item161 = { Damage = 68, IntervalSec = 1.0, Range = 4, Anim = AttackAnim.Axe },
    },
    GunShared = { ReloadSec = 2, Range = 30, ActionCooldownSec = 0.1 },
    Guns = {
        item137 = { Damage = 10, IntervalSec = 1.0, Magazine = 10, Anim = AttackAnim.Pistol },
        item138 = { Damage = 20, Pellets = 5, SpreadDeg = 12, IntervalSec = 1.5, Magazine = 2, Anim = AttackAnim.Rifle },
        item139 = { Damage = 13, IntervalSec = 0.15, Magazine = 30, Auto = true, Anim = AttackAnim.Auto },
        item140 = { Damage = 20, IntervalSec = 0.2, Magazine = 30, Auto = true, Anim = AttackAnim.Auto },
        item141 = { Damage = 200, IntervalSec = 1.5, Magazine = 5, Anim = AttackAnim.Rifle },
        item142 = { Damage = 500, IntervalSec = 2.0, Magazine = 1, Anim = AttackAnim.Rocket,
                    Splash = { Damage = 100, Radius = 5 } },
        item162 = { Damage = 15, IntervalSec = 1.0, Magazine = 15, Anim = AttackAnim.Pistol },
        item163 = { Damage = 10, IntervalSec = 1.0, Magazine = 10, Anim = AttackAnim.Pistol,
                    Effect = { Kind = 'frost' } },
        item164 = { Damage = 10, IntervalSec = 1.0, Magazine = 10, Anim = AttackAnim.Pistol,
                    Effect = { Kind = 'paralyze' } },
        item165 = { Damage = 30, IntervalSec = 0.2, Magazine = 30, Auto = true, Anim = AttackAnim.Auto },
        item166 = { Damage = 500, IntervalSec = 1.0, Magazine = 10, Auto = true, Anim = AttackAnim.Rocket,
                    Splash = { Damage = 100, Radius = 5 } },
    },
    ModifierPresets = {
        poison = 'map://preset/u9e43507fb284064a1e74f5f803eb121',
        burn = 'map://preset/u48318ffad0d437b91ce40317261af23',
        frost = 'map://preset/u082e5229ff6481484d21b70d55d3088',
        paralyze = 'map://preset/ud998c96a7da4f148825cc0b76ee525b',
        weak = 'map://preset/uc03ba59d2344d85985be11d0a7af2d6',
    },
    StatusEffects = {
        poison = { MaxStacks = 5, TickSec = 1, DamagePerStack = 1, DurationSec = 3 },
        burn = { MaxStacks = 5, TickSec = 1, DamagePerStack = 4, DurationSec = 3 },
        frost = { SlowPercent = 30, DurationSec = 3, Stackable = false },
        paralyze = { DurationSec = 0.5, Stackable = false },
    },
    SpeedPotion = { Item = 'item167', StepPercent = 10, MaxPotions = 20, MaxFactor = 3 },
    -- 角色基础移速：BaseController 默认 WalkSpeed 7.0（editor-cli manual BaseController.mdx 已核实）；
    -- 运行时以角色入图时捕获的控制器速度为准（MgrAbility:capture_base_speed），此值仅为兜底。
    MoveSpeed = { Base = 7 },
    Explosives = {
        item143 = { Damage = 50 },
        item144 = { Damage = 100 },
        item145 = { Damage = 150 },
    },
    Throw = {
        Range = 20,
        ExplosionRadius = 5,
        FishMin = 3, FishMax = 5,
        FishRodLevel = 1,
        FishTtlSec = 60,
        FlightSec = 0.8,
        ArcHeight = 3,
        LongPressSec = 0.35,
        Anim = AttackAnim.Throw,
    },
    BodyScale = {
        Base = 1, Step = 0.2, Max = 3, MaxPotions = 10,
        HealthBase = 300, HealthStepPercent = 20, HealthMax = 900,
        CapsuleHeight = 2, CameraDistance = 13, InteractRange = 2,
        PotionItem = 'item168',
    },
    Flight = {
        MaxHeight = 20, MaxStepSec = 0.25, DriftTolerance = 4,
        Speed = 20,
        CruiseHeight = 12,
        DiveSpeed = 30,
        ClimbSpeed = 8,
        DiveSec = 3,
        DiveIntervalSec = 20,
        DiveDamage = 30,
        LeapHeight = 8,
        LeapSec = 1.5,
        AggroRange = 60,
        DiveRadius = 5,
        ReefDiveWarnSec = 1, ReefDiveSec = 0.8,
        ThrowFlightSec = 1.2,
        ThrowMesh = 'official://mesh/9000228',
        Species = {
            fish47Elite = { CruiseHeight = 12, DiveIntervalSec = 20, DiveDamage = 30 },
            fish48Boss = { CruiseHeight = 15, DiveIntervalSec = 20, DiveDamage = 260,
                ThrowIntervalSec = 4, ThrowRadius = 5, ThrowDamage = 100 },
            fish55Elite = { Mode = 'leap', CruiseHeight = 0, DiveIntervalSec = 15, DiveDamage = 100 },
        },
        FallbackBounds = nil,
    },
    Carry = {
        Socket = 'LiftSocket',
        Offset = { x = 0, y = 1.6, z = 2.0 },
        HostHalfHeight = 1.2,
        CarriedHalfHeight = 1.0,
        GrabRange = 2.5,
        GrabDamage = 300,
        FollowTolerance = 3,
        DropHeight = 1.5, DropForward = 2,
        MaxCarrySec = 20,
        ContactIntervalSec = 1, ContactDamage = 150,
        FallDamage = 0,
    },
    Aquatic = (function()
        local leap = BossMoves.get('mosasaur', 'leap')
        local head = BossMoves.get('mosasaur', 'head')
        local bite = BossMoves.get('mosasaur', 'bite')
        local contact = BossMoves.get('mosasaur', 'contact')
        return {
            LeapIntervalSec = leap.Schedule.Sec,
            LeapWindupSec = 1, LeapSec = 1.5, LeapHeight = 8,
            LeapRadius = leap.Range,
            LeapDamage = leap.Damage.Value,
            HeadRadius = head.Range,
            HeadWindupSec = head.Warning.WindupSec,
            HeadDamage = head.Damage.Value,
            GrabDamage = bite.Damage.Value,
            ContactDamage = contact.Damage.Value,
            ContactRange = contact.Range,
        }
    end)(),
    BossPhase = {
        Thresholds = BossMoves.Phases.godzilla.Thresholds,
        AttackSets = BossMoves.Phases.godzilla.AttackSets,
        Attacks = BossMoves.attack_table('godzilla'),
        Species = { fish56Boss = true },
        Chase = { BiteRange = 4, BiteCooldownSec = 2 },
    },
    SpecialItem = {
        Items = { item169 = 'wings', item170 = 'godzilla' },
        ReLimitSec = 0.1,
        Wings = {
            ClimbSpeed = 8,
            DescendSpeed = 3,
            MaxStepSec = 0.25,
            LandEpsilon = 0.05,
            AppearanceAssetId = nil,
            Socket = 'Spine',
            Offset = { x = 0, y = 0, z = 0 },
        },
        Godzilla = {
            AppearanceAssetId = nil,
            Breath = {
                DurationSec = 3, Range = 30, TotalDamage = 1000,
                TickSec = 0.25,
                Width = 3,
                CooldownSec = 20,
            },
        },
    },
}

return Ability
