-- Z2–Z5 垂直切片审计收口回归测试（PR-3）：
-- 1. SaveStore.restore_landing：跨区合法存档重进 Z1 出生时传送回目标区 safeSpot（含 CharacterAdded 延迟与 Z1 新档保护）
-- 2. WorldQuery.set_velocity：AnimatedUnit 静默跳过且零错误日志输出，普通刚体行为不变
-- 3. 蟹系 AI 与 Z2–Z5 大体型鱼咬距：帝王蟹冷却追击、蟹老板防远距空放与冲锋推进、BiteRange 与 BossMoves 对齐
-- 4. 武器/爆炸物鱼体包络：爆炸物 radial_damage 包络补偿与官方占位鱼（如 fish16Boss）逆缩放/Size 补偿
-- 5. FacilitySignpostView：摆渡交互半径读 route.Outbound/Return.Radius，跨区落地静止等流式加载完成自动刷新
local GameCfg = require("common.rules.game_cfg")
local BossMoves = require("common.cfg.boss_moves")
local ZoneMarkers = require("common.rules.zone_markers")
local SaveStore = require("server.host.save_store")
local PlayerData = require("server.rules.player_data")
local WorldQuery = require("server.host.world_query")
local WeaponShared = require("server.gameplay.player.weapon.shared")
local WeaponCombat = require("server.gameplay.player.weapon.combat")
local FishCombat = require("tests.support.fish_combat")
local ModuleCache = require("tests.support.module_cache")
local ClientStore = require("client.store.client_store")
local FacilitySignpostView = require("client.views.facility_signpost")
local Spoke = require("common.packages.spoke.api")

local function new_signal()
    local handlers = {}
    return {
        Connect = function(_, fn)
            handlers[#handlers + 1] = fn
            return {
                Disconnect = function()
                    for i, h in ipairs(handlers) do
                        if h == fn then table.remove(handlers, i) return end
                    end
                end,
            }
        end,
        Fire = function(_, ...)
            for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
        end,
        count = function() return #handlers end,
    }
end

local function make_vec(x, y, z)
    return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, {
        __add = function(a, b) return make_vec(a.x + b.x, a.y + b.y, a.z + b.z) end,
    })
end

describe("PR-3 任务 1：SaveStore.restore_landing 跨区合法落点恢复", function()
    local saved_vec3, snap

    before_each(function()
        saved_vec3 = rawget(_G, "Vector3")
        _G.Vector3 = { New = make_vec }
        snap = ZoneMarkers.resolve_baked()
    end)

    after_each(function()
        _G.Vector3 = saved_vec3
    end)

    it("存档在 crabLake 且 safeSpot 合法（corrected=false）时，重进在 Z1 出生会传送回 crabLake 的 safeSpot", function()
        local z1_spot = GameCfg.zone_scene("fishPond", snap).SafeSpot
        local z3_spot = GameCfg.zone_scene("crabLake", snap).SafeSpot
        local moved = {}
        local character = {
            Position = make_vec(z1_spot.x, z1_spot.y, z1_spot.z),
            SetPosition = function(self, pos)
                self.Position = pos
                moved[#moved + 1] = pos
            end,
        }
        local player = { UserId = 3101, Character = character, SetAttribute = function() end }
        local data = PlayerData.new(player, nil, { zone_snapshot = snap })
        data:init()
        data.data.Zone = "crabLake"
        data.extra.travel.safeSpot = { x = z3_spot.x + 1, y = z3_spot.y, z = z3_spot.z + 1 }

        local point, corrected = data:resolve_safe_spot(snap)
        assert.is_false(corrected)
        assert.is_not_nil(point)

        local session = {}
        local host = {
            zone_snapshot = snap,
            sessions = { [3101] = session },
            is_current = function() return true end,
        }
        SaveStore.restore_landing(host, 3101, player, data, session)
        assert.equals(1, #moved)
        assert.near(z3_spot.x + 1, character.Position.x, 1e-6)
        assert.near(z3_spot.z + 1, character.Position.z, 1e-6)

        -- 落地到 crabLake 边界内后再次调用应幂等不重复传送
        SaveStore.restore_landing(host, 3101, player, data, session)
        assert.equals(1, #moved)
    end)

    it("角色尚未生成时绑定 CharacterAdded，延迟出生在 Z1 后自动传送回 crabLake 并断开连接", function()
        local z1_spot = GameCfg.zone_scene("fishPond", snap).SafeSpot
        local z3_spot = GameCfg.zone_scene("crabLake", snap).SafeSpot
        local added = new_signal()
        local player = { UserId = 3102, Character = nil, CharacterAdded = added, SetAttribute = function() end }
        local data = PlayerData.new(player, nil, { zone_snapshot = snap })
        data:init()
        data.data.Zone = "crabLake"
        data.extra.travel.safeSpot = { x = z3_spot.x, y = z3_spot.y, z = z3_spot.z }

        local session = {}
        local host = {
            zone_snapshot = snap,
            sessions = { [3102] = session },
            is_current = function() return true end,
        }
        SaveStore.restore_landing(host, 3102, player, data, session)
        assert.equals(1, added.count())

        local moved = {}
        local ch = {
            Position = make_vec(z1_spot.x, z1_spot.y, z1_spot.z),
            SetPosition = function(self, pos) self.Position = pos; moved[#moved + 1] = pos end,
        }
        added:Fire(ch)
        assert.equals(1, #moved)
        assert.near(z3_spot.x, ch.Position.x, 1e-6)
        assert.equals(0, added.count())
    end)

    it("Z1 合法存档且角色已在 Z1 边界内不重复传送，无角色时不挂多余监听", function()
        local z1_spot = GameCfg.zone_scene("fishPond", snap).SafeSpot
        local moved = 0
        local ch = {
            Position = make_vec(z1_spot.x, z1_spot.y, z1_spot.z),
            SetPosition = function() moved = moved + 1 end,
        }
        local added = new_signal()
        local player = { UserId = 3103, Character = ch, CharacterAdded = added, SetAttribute = function() end }
        local data = PlayerData.new(player, nil, { zone_snapshot = snap })
        data:init()
        data.extra.travel.safeSpot = { x = z1_spot.x, y = z1_spot.y, z = z1_spot.z }
        local session = {}
        local host = { zone_snapshot = snap, sessions = { [3103] = session }, is_current = function() return true end }

        SaveStore.restore_landing(host, 3103, player, data, session)
        assert.equals(0, moved)

        player.Character = nil
        SaveStore.restore_landing(host, 3103, player, data, session)
        assert.equals(0, added.count())
    end)
end)

describe("PR-3 任务 2：WorldQuery.set_velocity 对 AnimatedUnit 静默跳过", function()
    it("AnimatedUnit 返回 false/'animated-unit' 且零错误日志，普通刚体正常写入", function()
        local logs = {}
        local saved_print = _G.print
        _G.print = function(...)
            local parts = {}
            for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
            logs[#logs + 1] = table.concat(parts, " ")
        end

        local writes = 0
        local anim_body = setmetatable({
            IsA = function(_, cls) return cls == "AnimatedUnit" end,
        }, {
            __newindex = function(_, key)
                writes = writes + 1
                error("AnimatedUnit 不支持写入 " .. tostring(key))
            end,
        })

        local ok_anim, reason_anim = WorldQuery.set_velocity(anim_body, make_vec(0, 0, 0), make_vec(0, 0, 0))
        _G.print = saved_print

        assert.is_false(ok_anim)
        assert.equals("animated-unit", reason_anim)
        assert.equals(0, writes)
        assert.same({}, logs)

        -- 普通刚体（含无 IsA 的普通测试表）保持原有写入行为
        local rigid_body = {
            IsA = function(_, cls) return cls == "PhysicsUnit" end,
        }
        local lin, ang = make_vec(1, 2, 3), make_vec(0, 1, 0)
        local ok_rigid, reason_rigid = WorldQuery.set_velocity(rigid_body, lin, ang)
        assert.is_true(ok_rigid)
        assert.is_nil(reason_rigid)
        assert.equals(lin, rigid_body.LinearVelocity)
        assert.equals(ang, rigid_body.AngularVelocity)

        local plain_stub = {}
        local ok_plain = WorldQuery.set_velocity(plain_stub, lin)
        assert.is_true(ok_plain)
        assert.equals(lin, plain_stub.LinearVelocity)
    end)
end)

describe("PR-3 任务 3：蟹系 AI 与 Z2–Z5 大体型鱼攻击距离", function()
    local env

    local function drop_combat(fish_id, dz)
        env:prepare()
        local damages = {}
        env.player.Character.Controller.Health = 9000
        env.player.Character.Controller.TakeDamage = function(_, d) damages[#damages + 1] = d end
        env.other.Character.Controller.Health = 0
        local fall_sec = GameCfg.FishUnit.DropFallSec or 0.35
        env.now = -fall_sec - 0.05
        local fish = env:held_fish(env.player, fish_id)
        env.mgr:drop(env.player)
        env.player.Character.Position = make_vec(999, 2, 999)
        env.now = -0.01
        env.mgr:update()
        env.now = 0
        local p = fish.carrier.body.Position
        env.player.Character.Position = make_vec(p.x, p.y, p.z + (dz or 1.5))
        return fish, damages
    end

    before_each(function()
        env = FishCombat.new()
        env:set_up()
    end)

    after_each(function()
        env:tear_down()
    end)

    it("帝王蟹在 JabAt 冷却期间目标拉开到咬距外时持续追击而非原地罚站", function()
        local fish = drop_combat("fish23Elite", 1.5)
        env.now = 0; env.mgr:update() -- 起手第一轮 jab
        assert.equals("jab", fish.Move and fish.Move.Name)
        -- 等第一轮 jab 收招（windup 0.5 + 6*0.2 = 1.7s），此时 JabAt = 5.0 仍在冷却
        env.now = 1.8; env.mgr:update()
        assert.is_nil(fish.Move)
        assert.is_true(fish.JabAt > env.now)

        -- 把玩家拉开到 12m 外，在冷却内推进 0.5s：必须朝玩家追击位移
        local start_z = fish.carrier.body.Position.z
        env.player.Character.Position = make_vec(fish.carrier.body.Position.x, fish.carrier.body.Position.y, start_z + 12)
        env.now = 2.3; env.mgr:update()
        assert.is_true(fish.carrier.body.Position.z > start_z + 2, "帝王蟹在冷却期应持续追击")
        assert.is_nil(fish.Move, "冷却未结束前不应提前起招")
    end)

    it("蟹老板目标在 20m 外时 spin/charge 不原地空放而是先追击，进入射程后 charge 冲锋推进命中", function()
        local fish, damages = drop_combat("fish24Boss", 20)
        fish.PinchAt = math.huge
        local start_z = fish.carrier.body.Position.z

        -- 25s 旋转与 30s 冲锋到期时玩家仍在 20m 外，不得原地空放
        env.now = 0; env.mgr:update()
        env.player.Character.Position = make_vec(fish.carrier.body.Position.x, fish.carrier.body.Position.y, start_z + 20)
        fish.SpecialAt = 0.5
        fish.ChargeAt = 0.5
        env.now = 0.5; env.mgr:update()
        assert.is_nil(fish.Move, "目标在 20m 外时不得原地空放 spin/charge")
        assert.is_true(fish.carrier.body.Position.z > start_z, "应继续追击靠近目标")

        -- 压住 spin，让目标进入 7m 处：应起手 charge，前摇后推进冲锋并命中目标
        fish.SpecialAt = math.huge
        local cur_z = fish.carrier.body.Position.z
        env.player.Character.Position = make_vec(fish.carrier.body.Position.x, fish.carrier.body.Position.y, cur_z + 7)
        env.now = 1.0; env.mgr:update()
        assert.equals("charge", fish.Move and fish.Move.Name)
        assert.same({}, damages, "冲锋前摇期不得扣血")

        -- 推进过 windup(0.5s) 至冲锋中段：蟹老板向前推进并撞击命中一次
        env.now = 2.0; env.mgr:update()
        assert.is_true(fish.carrier.body.Position.z > cur_z + 4, "蟹老板冲锋应实际向前位移")
        assert.same({ 20 }, damages, "冲锋应命中路径上的目标并扣血 20")
    end)

    it("Z2–Z5 大体型精英/首领 BiteRange 已适配体型包络并与 BossMoves 保持一致", function()
        local expected = {
            { key = "dragon", move = "peck", range = 3.2 },
            { key = "crabBoss", move = "pinch", range = 3.4 },
            { key = "swordfish", move = "swing", range = 3.4 },
            { key = "shark", move = "sweep", range = 3.6 },
            { key = "walrus", move = "swing", range = 3.6 },
            { key = "orca", move = "claw", range = 3.8 },
        }
        for _, row in ipairs(expected) do
            assert.equals(row.range, GameCfg.FishCombat[row.key].BiteRange)
            assert.equals(row.range, BossMoves.get(row.key, row.move).Range)
        end
        -- 验证蟹老板在 3.0m 距离（原 2.5m 之外）可稳定起手并命中两段夹击
        local boss, damages = drop_combat("fish24Boss", 3.0)
        boss.SpecialAt, boss.ChargeAt = math.huge, math.huge
        env.now = 0; env.mgr:update()
        assert.equals("pinch", boss.Move and boss.Move.Name)
        env.now = 0.75; env.mgr:update()
        env.now = 1.0; env.mgr:update()
        assert.same({ 20, 20 }, damages)
    end)
end)

describe("PR-3 任务 4：爆炸物与官方占位鱼命中包络补偿", function()
    local saved

    before_each(function()
        saved = {
            game = rawget(_G, "game"),
            Vector3 = rawget(_G, "Vector3"),
            Quaternion = rawget(_G, "Quaternion"),
            swing = package.loaded["server.rules.swing_registry"],
        }
        _G.Vector3 = { New = make_vec }
        _G.Quaternion = { FromEulerAngles = function() return {} end }
    end)

    after_each(function()
        _G.game = saved.game
        _G.Vector3 = saved.Vector3
        _G.Quaternion = saved.Quaternion
        package.loaded["server.rules.swing_registry"] = saved.swing
    end)

    it("radial_damage 对大鱼叠加鱼体包络半径，且不扩大对普通玩家的伤害半径", function()
        local hits = {}
        local big_carrier = {
            fish_id = "fish40Boss",
            body = { Position = make_vec(0, 1, 6.5), Scale = make_vec(3.5, 3.5, 3.5) },
        }
        local far_carrier = {
            fish_id = "fish40Boss",
            body = { Position = make_vec(0, 1, 8.5), Scale = make_vec(3.5, 3.5, 3.5) },
        }
        local dragon_carrier = {
            fish_id = "fish16Boss",
            body = { Position = make_vec(0, 1, 6.8), Scale = make_vec(1.7, 1.7, 1.7), RenderMeshId = "official://mesh/7000552" },
        }
        local far_player = {
            UserId = 88,
            Character = { Position = make_vec(0, 1, 5.5) },
        }
        local opts = {
            players_service = { GetPlayers = function() return { far_player } end },
            fish_unit = {
                Fish = {
                    { carrier = big_carrier },
                    { carrier = far_carrier },
                    { carrier = dragon_carrier },
                },
            },
            apply_hit = function(_, target, amount)
                hits[target] = amount
                return true
            end,
        }

        local count = WeaponShared.radial_damage(opts, { x = 0, y = 1, z = 0 }, 5, 100, { id = 1 })
        assert.equals(2, count)
        assert.equals(100, hits[big_carrier])
        assert.equals(100, hits[dragon_carrier])
        assert.is_nil(hits[far_carrier])
        assert.is_nil(hits[far_player])
    end)

    it("官方占位鱼 fish16Boss 与带 Size 的载体在近战与枪械包络均补偿缩水，不误伤远端小鱼", function()
        -- 1) WeaponShared.carrier_envelope_radius 补偿 OfficialFishScale=0.55 与 body.Size
        local dragon_carrier = {
            fish_id = "fish16Boss",
            body = { UnitId = 401, Position = make_vec(0, 1, 3.8), Scale = make_vec(1.7, 1.7, 1.7) },
            receiver = { UnitId = 402, Position = make_vec(0, 1, 3.8) },
            dead = false,
        }
        local dragon_r = WeaponShared.carrier_envelope_radius(dragon_carrier)
        assert.is_true(dragon_r >= 2.0, "小白龙 OfficialFishScale=0.55 逆缩放补偿后包络应 >= 2.0m")

        local sized_carrier = {
            body = { Size = make_vec(4.4, 2.0, 2.0), Scale = make_vec(1, 1, 1) },
        }
        assert.near(2.2, WeaponShared.carrier_envelope_radius(sized_carrier), 1e-6)

        -- 2) melee_hit 前向兜底扫描可命中 3.8m 处的小白龙（range=2 + dragon_r≈2.01 >= 3.8），不误伤 3.5m 处小鱼
        local small_carrier = {
            body = { UnitId = 403, Position = make_vec(0, 1, 3.5) },
            receiver = { UnitId = 404, Position = make_vec(0, 1, 3.5) },
            dead = false,
        }
        local owner = {
            UnitId = 1,
            Position = make_vec(0, 1, 0),
            Rotation = { GetForward = function() return make_vec(0, 0, 1) end },
        }
        local player = { UserId = 5050, Character = owner }
        local carriers = { [401] = dragon_carrier, [403] = small_carrier }
        local melee_hits = {}
        package.loaded["server.rules.swing_registry"] = {
            take_swing = function() return { damage = 25, range = 2 } end,
        }
        _G.game = {
            GetService = function(_, name)
                if name == "Players" then
                    return { GetPlayerFromCharacter = function(_, u) return u == owner and player or nil end }
                end
                if name == "World" then
                    return {
                        CreateUnit = function(_, kind)
                            if kind == "TriggerUnit" then
                                return { UnitId = 998, OnTriggerEnter = new_signal(), Destroy = function() end }
                            end
                        end,
                    }
                end
                if name == "PhysicsService" then
                    return { GetPartsInPart = function() return {} end }
                end
            end,
        }
        local melee_hit = assert(ModuleCache.loadfile("server/host/ability_behaviors/melee_hit.lua"))()
        local cancel = melee_hit.start(owner, { Duration = 0.2 }, {
            FishCarrier = {
                carriers = carriers,
                resolve_carrier = function(self, u)
                    for _, c in pairs(self.carriers) do
                        if u == c or u == c.body or u == c.receiver then return c end
                    end
                end,
            },
            Vitals = {
                new_hit = function() return { id = 1 } end,
                apply_hit = function(_, _, target, dmg)
                    melee_hits[#melee_hits + 1] = { target = target, dmg = dmg }
                    return true
                end,
            },
            GM = { get_melee_damage = function(_, _, d) return d end },
            Modifier = {},
        })
        if cancel then cancel() end
        assert.equals(1, #melee_hits)
        assert.equals(dragon_carrier.receiver, melee_hits[1].target)

        -- 3) 枪械射线偏移 1.7m 处扫中补偿后的小白龙包络（未补偿时半径仅 1.105m 会打空）
        local gun_hits = {}
        local gun_dragon = {
            fish_id = "fish16Boss",
            body = { Position = make_vec(1.7, 1.5, 10), Scale = make_vec(1.7, 1.7, 1.7) },
            dead = false,
        }
        local tree = {
            data = {},
            states = {
                held = { now = function() return { kind = "weapon", id = "item137" } end },
                weapons = { now = function() return { item137 = 1 } end },
            },
            memos = {
                can_act = { now = function() return true end },
                weapon_damage_scales = { now = function() return { ranged = 1 } end },
            },
        }
        local session = {
            tree = tree,
            now = function() return 100 end,
            melee_at = {},
            fire_at = {},
            mags = {},
            tracks = {},
            remote = nil,
            opts = {
                physics = { Raycast = function() return nil end },
                fish_carrier = { carriers = { [1] = gun_dragon } },
                new_hit = function() return { id = 1 } end,
                apply_hit = function(_, target, dmg)
                    gun_hits[#gun_hits + 1] = { target = target, dmg = dmg }
                    return true
                end,
            },
        }
        WeaponCombat.handle_attack(session, player, { aim = { x = 0, y = 0, z = 1 } })
        assert.equals(1, #gun_hits)
        assert.equals(gun_dragon, gun_hits[1].target)
    end)

    it("小型官方占位网格物种先除后取下限不被虚胖放大，小白龙仍保持大包络", function()
        local small_placeholder = {
            body = {
                UnitId = 411,
                Position = make_vec(0, 1, 3.0),
                Scale = make_vec(0.45, 0.45, 0.45),
                RenderMeshId = "official://mesh/7000552",
            },
            receiver = { UnitId = 412, Position = make_vec(0, 1, 3.0) },
            dead = false,
        }
        local small_near = {
            body = {
                UnitId = 413,
                Position = make_vec(0, 1, 2.75),
                Scale = make_vec(0.45, 0.45, 0.45),
                RenderMeshId = "official://mesh/7000552",
            },
            receiver = { UnitId = 414, Position = make_vec(0, 1, 2.75) },
            dead = false,
        }
        local flying_fish = {
            fish_id = "item83",
            body = {
                UnitId = 415,
                Position = make_vec(0, 1, 3.5),
                Scale = make_vec(0.60, 0.60, 0.60),
            },
            receiver = { UnitId = 416, Position = make_vec(0, 1, 3.5) },
            dead = false,
        }
        local big_dragon = {
            fish_id = "fish16Boss",
            body = {
                UnitId = 417,
                Position = make_vec(0, 1, 4.2),
                Scale = make_vec(1.95, 1.95, 1.95),
            },
            receiver = { UnitId = 418, Position = make_vec(0, 1, 4.2) },
            dead = false,
        }

        assert.near(0.80, WeaponShared.carrier_envelope_radius(small_placeholder), 1e-6)
        assert.near(1.30, WeaponShared.carrier_envelope_radius(flying_fish), 1e-6)
        assert.is_true(WeaponShared.carrier_envelope_radius(big_dragon) > 2.2)

        local owner = {
            UnitId = 1,
            Position = make_vec(0, 1, 0),
            Rotation = { GetForward = function() return make_vec(0, 0, 1) end },
        }
        local player = { UserId = 5051, Character = owner }
        local carriers = {
            [411] = small_placeholder,
            [413] = small_near,
            [415] = flying_fish,
            [417] = big_dragon,
        }
        local melee_hits = {}
        package.loaded["server.rules.swing_registry"] = {
            take_swing = function() return { damage = 25, range = 2.0 } end,
        }
        _G.game = {
            GetService = function(_, name)
                if name == "Players" then
                    return { GetPlayerFromCharacter = function(_, u) return u == owner and player or nil end }
                end
                if name == "World" then
                    return {
                        CreateUnit = function(_, kind)
                            if kind == "TriggerUnit" then
                                return { UnitId = 997, OnTriggerEnter = new_signal(), Destroy = function() end }
                            end
                        end,
                    }
                end
                if name == "PhysicsService" then
                    return { GetPartsInPart = function() return {} end }
                end
            end,
        }
        local melee_hit = assert(ModuleCache.loadfile("server/host/ability_behaviors/melee_hit.lua"))()
        local cancel = melee_hit.start(owner, { Duration = 0.2 }, {
            FishCarrier = {
                carriers = carriers,
                resolve_carrier = function(self, u)
                    for _, c in pairs(self.carriers) do
                        if u == c or u == c.body or u == c.receiver then return c end
                    end
                end,
            },
            Vitals = {
                new_hit = function() return { id = 1 } end,
                apply_hit = function(_, _, target)
                    melee_hits[target] = true
                    return true
                end,
            },
            GM = { get_melee_damage = function(_, _, d) return d end },
            Modifier = {},
        })
        if cancel then cancel() end

        assert.is_nil(melee_hits[small_placeholder.receiver])
        assert.is_true(melee_hits[small_near.receiver])
        assert.is_nil(melee_hits[flying_fish.receiver])
        assert.is_true(melee_hits[big_dragon.receiver])
    end)
end)

describe("PR-3 任务 5：FacilitySignpostView 摆渡半径与流式加载自动刷新", function()
    local snap

    before_each(function()
        snap = ZoneMarkers.resolve_baked()
    end)

    it("摆渡路牌优先读取 route.Outbound.Radius / route.Return.Radius 作为交互让位半径", function()
        local route = GameCfg.Ferry.Routes[1]
        local saved_out_r = route.Outbound.Radius
        local saved_ferry_r = GameCfg.Ferry.Radius
        local ok, err = pcall(function()
            GameCfg.Ferry.Radius = 5
            route.Outbound.Radius = 8
            local spec = FacilitySignpostView.bubble_spec({ zone_snapshot = snap })
            local anchor_pos = ZoneMarkers.anchor_position_of(snap, route.Outbound.AnchorName)
            assert.is_not_nil(anchor_pos)

            local store, writer = ClientStore.new({ initial_now = 10 })
            local ctx = {
                store = store,
                clock = store.clock,
                services = { zone_loaded = function() return true end },
            }
            local latest = {}
            local tree = Spoke.SpokeTree.new("SignpostRadiusTest", Spoke.Effect.new("Watch", function(es)
                latest = spec.items(es, store, ctx)
            end))

            local function has_out()
                for _, item in ipairs(latest) do
                    if item.name == route.Outbound.AnchorName then return true end
                end
                return false
            end

            -- 距离 7.0m：若误用兜底 5m 会显示路牌，正确使用 route.Outbound.Radius=8 (+0.4) 应让位隐藏
            writer:update_spatial({ x = anchor_pos.x + 7.0, y = anchor_pos.y, z = anchor_pos.z }, {})
            assert.is_false(has_out())

            -- 距离 9.0m（> 8 + 0.4）：应展示去程摆渡路牌
            writer:update_spatial({ x = anchor_pos.x + 9.0, y = anchor_pos.y, z = anchor_pos.z }, {})
            assert.is_true(has_out())
            tree:dispose()
        end)
        route.Outbound.Radius = saved_out_r
        GameCfg.Ferry.Radius = saved_ferry_r
        assert.is_true(ok, tostring(err))
    end)

    it("跨区传送落地静止等待流式加载完成时，无需移动一步即可自动刷新显示路牌", function()
        local loaded = { crabLake = false }
        local spec = FacilitySignpostView.bubble_spec({ zone_snapshot = snap })
        local shop_pos = ZoneMarkers.anchor_position_of(snap, "Z3_Shop")
        assert.is_not_nil(shop_pos)

        local store, writer = ClientStore.new({ initial_now = 100 })
        local ctx = {
            store = store,
            clock = store.clock,
            services = {
                zone_loaded = function(zone_id) return loaded[zone_id] == true end,
            },
        }
        local latest = {}
        local tree = Spoke.SpokeTree.new("SignpostStreamTest", Spoke.Effect.new("Watch", function(es)
            latest = spec.items(es, store, ctx)
        end))

        local function has_z3_shop()
            for _, item in ipairs(latest) do
                if item.name == "Z3_Shop" then return true end
            end
            return false
        end

        -- 落地到距 Z3_Shop 20m 处，此时 crabLake 尚未流式载入
        writer:update_spatial({ x = shop_pos.x + 20, y = shop_pos.y, z = shop_pos.z }, {})
        assert.is_false(has_z3_shop())

        -- 玩家完全静止不动，随后 crabLake 流式载入完成，时钟推进 1 秒后路牌自动刷新显示
        loaded.crabLake = true
        writer:advance_clock(1)
        assert.is_true(has_z3_shop())
        tree:dispose()
    end)
end)
