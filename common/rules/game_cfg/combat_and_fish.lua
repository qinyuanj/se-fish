-- 活鱼实体、战斗参数、官方占位鱼网格与伤害/状态飘字配置（由 common/rules/game_cfg.lua 门面组装）。
local M = {}

---@param content_ability table
function M.build(content_ability)
    return {
        FishUnit = {
            LiftSocket = 'origin',
            LiftSocketOffset = { x = 0, y = 1.9, z = 0 },
            -- 服务端 Lift() 后等 OnLiftedBegin 的确认窗；没确认才重试，最多 LiftAttempts 次
            -- （Lift 是占用语义，确认前连调会把刚抓起的鱼放开）
            LiftConfirmSec = 1,
            LiftAttempts = 3,
            -- 上岸后等待抓举的兜底时长；超时按放下处理让鱼自行逃走，避免永久停在原地
            AwaitLiftTimeoutSec = 10,
            AwaitDriftTolerance = 0.05,
            LinearDamping = 0.5,
            AngularDamping = 0.5,
            DropOffset = 1.5,
            DropHeight = 0.5,
            DropFallSec = 0.35,
            DropGroundHeight = 0,
            EscapeSpeed = 3,
            TurnSec = 3,
            RayHz = 8,
            RayDistance = 1.5,
            RayRetries = 3,
            PerPlayerEscapeCap = 1,
            GlobalEscapePerPlayer = 2,
        },

        FishCombat = {
            eel = content_ability.FishAbilities.eel,
            shrimp = { BiteRange = 2.5, BiteCooldownSec = 2, HeadHalfAngleDeg = 90,
                ActiveSec = 15, StunSec = 5, ClawDamage = 20, TailDamage = 20, KnockHorizontal = 3, KnockUp = 1 },
            dragon = { BiteRange = 2.5, BiteCooldownSec = 1.5, HeadHalfAngleDeg = 90,
                SpecialSec = 30, RainSec = 6, RainRadius = 10, RainDamage = 50, PeckDamage = 50,
                RainEffect = 'official://preset/1850',
                DiveSec = 2, DiveHeight = 6, DiveRadius = 2.5, DiveDamage = 50, StunSec = 5 },
            gar = { BiteRange = 2.5, BiteCooldownSec = 1.5, HeadHalfAngleDeg = 90, ModelYawOffset = 0,
                Warning = { EffectPreset = 'official://preset/7190', EffectLength = 10, GroundOffset = 0.1,
                    -- 官方技能包 CirclePointer 使用7191，基准半径10米；高跃整圆落点共用此预设。
                    CirclePreset = 'official://preset/7191', CircleRadius = 10,
                    EffectYawOffset = 0, GraceSec = 0.5 } },
            kingCrab = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
                JabIntervalSec = 5, JabsPerSide = 3, JabStepSec = 0.2, JabDamage = 15,
                ActiveSec = 30, StunSec = 5 },
            crabBoss = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
                PinchDamage = 20, PinchCooldownSec = 4, PinchStrikes = 2, PinchStepSec = 0.2,
                ChargeSec = 30, ChargeDamage = 20, ChargeWindowSec = 1.2, ChargeRange = 2.5,
                SpinSec = 25, SpinDurationSec = 5, SpinDamage = 30, SpinRadius = 3 },
            swordfish = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
                SwingDamage = 20, SwingCooldownSec = 2,
                JumpIntervalSec = 50, JumpDistance = 10, JumpRadius = 5, JumpDamage = 100,
                JumpSec = 1.5, JumpHeight = 6 },
            shark = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
                SweepDamage = 25, SweepCooldownSec = 3,
                RollDamage = 25,
                JumpIntervalSec = 20, JumpDistance = 15, JumpRadius = 10, JumpDamage = 200,
                JumpSec = 1.5, JumpHeight = 6 },
            walrus = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
                SwingDamage = 25, SwingCooldownSec = 2,
                ChargeSec = 40, ChargeDamage = 120, ChargeDistance = 20,
                ChargeWindupSec = 1, ChargeSpeed = 20, ChargeContactRange = 2.5 },
            orca = { BiteRange = 2.5, HeadHalfAngleDeg = 90,
                ClawDamage = 30, ClawCooldownSec = 2, ClawWindupSec = 1,
                RoarSec = 10, RoarDamage = 30, RoarWindupSec = 1, RoarRange = 15,
                TailSec = 10, TailDamage = 160, TailWindupSec = 0.8, TailRadius = 4,
                JumpIntervalSec = 25, JumpDistance = 15, JumpRadius = 10, JumpDamage = 240,
                JumpSec = 1.5, JumpHeight = 6 },
        },

        -- 官方占位鱼网格注册表（自定义网格见 common/cfg/fish_custom_assets.lua）
        FishCarrier = {
            Models = {
                ["7000544"] = { Name = "大马哈鱼", Mesh = "official://mesh/7000544", Preset = "official://preset/9000092" },
                ["7000545"] = { Name = "旗鱼",    Mesh = "official://mesh/7000545", Preset = "official://preset/9000093" },
                ["7000546"] = { Name = "鲨鱼",    Mesh = "official://mesh/7000546", Preset = "official://preset/9000094" },
                ["7000547"] = { Name = "鳐鱼",    Mesh = "official://mesh/7000547", Preset = "official://preset/9000095" },
                ["7000548"] = { Name = "彩圆儿",  Mesh = "official://mesh/7000548", Preset = "official://preset/9000096" },
                ["7000549"] = { Name = "蝴蝶鱼",  Mesh = "official://mesh/7000549", Preset = "official://preset/9000097" },
                ["7000550"] = { Name = "海龟",    Mesh = "official://mesh/7000550", Preset = "official://preset/9000098" },
                ["7000551"] = { Name = "黑鱼",    Mesh = "official://mesh/7000551", Preset = "official://preset/9000099" },
                ["7000552"] = { Name = "锦鲤",    Mesh = "official://mesh/7000552", Preset = "official://preset/9000110" },
                ["7000553"] = { Name = "鲶鱼",    Mesh = "official://mesh/7000553", Preset = "official://preset/9000111" },
                ["7000554"] = { Name = "螃蟹",    Mesh = "official://mesh/7000554", Preset = "official://preset/9000112" },
                ["7000555"] = { Name = "七彩鱼",  Mesh = "official://mesh/7000555", Preset = "official://preset/9000113" },
                ["7000556"] = { Name = "三文鱼",  Mesh = "official://mesh/7000556", Preset = "official://preset/9000114" },
                ["7000557"] = { Name = "鳊鱼",    Mesh = "official://mesh/7000557", Preset = "official://preset/9000115" },
                ["7000558"] = { Name = "草鱼",    Mesh = "official://mesh/7000558", Preset = "official://preset/9000116" },
                ["7000559"] = { Name = "金鱼",    Mesh = "official://mesh/7000559", Preset = "official://preset/9000117" },
                ["7000560"] = { Name = "鲫鱼",    Mesh = "official://mesh/7000560", Preset = "official://preset/9000118" },
                ["7000561"] = { Name = "兰寿",    Mesh = "official://mesh/7000561", Preset = "official://preset/9000119" },
                ["7000562"] = { Name = "食人鱼",  Mesh = "official://mesh/7000562", Preset = "official://preset/9000120" },
                ["7000563"] = { Name = "小丑鱼",  Mesh = "official://mesh/7000563", Preset = "official://preset/9000121" },
            },
        },

        DamageFloat = {
            DurationSec = 1,
            RisePixels = 90,
            SpreadPixels = 32,
            HeadHeight = 1.6,
            Width = 130,
            Height = 70,
            NormalFontSize = 36,
            CriticalFontSize = 48,
            NormalColor = { 255, 255, 255, 255 },
            CriticalColor = { 255, 185, 45, 255 },
            PoolSize = 24,
        },

        FishCombatLabel = {
            MovingRefreshSec = 0.5,
            HeadHeight = 2.4,
            Width = 640,
            Height = 90,
            FontSize = 30,
            BarCells = 10,
            AttackColor = { 255, 230, 60, 255 },
            SleepColor = { 140, 200, 255, 255 },
            IdleColor = { 255, 255, 255, 255 },
        },
    }
end

return M
