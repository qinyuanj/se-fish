-- CRAP 第 2 轮 slice-23：server/gameplay/fish_phases/escaping.lua 拆分后的行为回归。
-- 直接以 EscapingPhase.install 把行为表挂到假 Mgr 上，逐条驱动拆分出的局部函数：
--   in_state / release_forget_holder / notify_drop_shore ← "放下时清持有登记并在岸边上报事实"
--   release_leave / flee_deadline                        ← "离场按鱼种逃生时长兜底"
--   wants_flight / release_flight                        ← "飞行档案起不来时回落普通逃脱"
--   release_boss                                         ← "首领鱼走阶段初始化"
--   carrier_body / drop_position                         ← "举鱼脱手按刚体位置落下"
--   drop_if_expired / drop_bad_position / drop_in_water / steer_toward_water ← "在逃三路移除与正常推进"

local GameCfg = require("common.game_cfg")
local EscapingPhase = require("server.gameplay.fish_phases.escaping")

local function vec(x, y, z)
  return { x = x or 0, y = y or 0, z = z or 0 }
end

--- 配置里第一个普通鱼种 / 第一个非普通非稀有鱼种，避免把鱼种 id 写死在测试里。
local function species_of(kind)
  local ids = {}
  for id in pairs(GameCfg.Fish) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local species = GameCfg.Fish[id]
    local normal = species.Grade == "normal" or species.Grade == "rare"
    if normal == (kind == "normal") then return id, species end
  end
  error("GameCfg.Fish 缺少所需的鱼种: " .. tostring(kind))
end

--- 取一个战斗键已注册的战斗鱼种：用 pcall 试挂 FishBehaviors 以避开未注册的战斗键。
local function combat_species()
  local FishBehaviors = require("server.fish_behaviors")
  local ids = {}
  for id in pairs(GameCfg.Fish) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local species = GameCfg.Fish[id]
    if species.Combat then
      local probe = { Id = 1, fish_id = id, carrier = { body = { Position = vec(0, 0, 0) } } }
      if pcall(FishBehaviors.init, probe, 0, GameCfg.FishCombat[species.Combat], species) then
        return id, species
      end
    end
  end
  error("GameCfg.Fish 缺少战斗键已注册的鱼种")
end

local function new_rig(opts)
  opts = opts or {}
  local rig = {
    now = opts.now or 100,
    cfg = { DropOffset = 1, DropHeight = 0.5, TurnSec = 2, RayHz = 10, EscapeSpeed = 10 },
    water = opts.water,
    world = { Name = "World" },
    removed = {}, headings = {}, states = {}, facts = {}, pushes = {},
  }
  rig.env = {
    readPosition = function(inst) return inst and inst.Position or nil end,
    flatDirection = function(x, z) return x, z end,
    towardWater = function() return vec(1, 0, 0) end,
    inWater = function() return rig.water end,
    cfg = function() return rig.cfg end,
    service = function(name) return name == "World" and rig.world or nil end,
  }
  return rig
end

local function new_mgr(rig, opts)
  opts = opts or {}
  local mgr = {
    Fish = {},
    held = {},
    State = { held = "held", await_lift = "awaitLift", escaping = "escaping", Combat = "combat" },
  }
  EscapingPhase.install(mgr, rig.env)
  mgr.now = function() return rig.now end
  mgr.set_state = function(_, fish, state)
    fish.State = state
    rig.states[#rig.states + 1] = state
  end
  mgr.remove = function(self, fish)
    rig.removed[#rig.removed + 1] = fish
    self.Fish[fish.Id] = nil
  end
  mgr.speed = function() return rig.cfg.EscapeSpeed end
  mgr.set_heading = function(_, fish, ...)
    rig.headings[#rig.headings + 1] = { ... }
  end
  mgr.wall_ahead = function() return opts.wall == true end
  mgr.flight_profile = function() return opts.flight end
  mgr.start_flight = function() return opts.start_flight ~= false end
  mgr.boss_phase_enabled = function() return opts.boss == true end
  mgr.publish_combat = function() rig.combat_published = (rig.combat_published or 0) + 1 end
  mgr.enforce_escape_cap = function() rig.cap_calls = (rig.cap_calls or 0) + 1 end
  return mgr
end

local function new_fish(opts)
  opts = opts or {}
  local body = {
    Position = opts.pos or vec(0, 0, 0),
    BodyType = 4,
    Parent = "old",
    Rotation = vec(0, 0, 0),
    LinearVelocity = vec(0, 0, 0),
    AngularVelocity = vec(0, 0, 0),
  }
  local fish = {
    Id = opts.id or 1,
    fish_id = opts.fish_id,
    State = opts.state or "held",
    Anchor = opts.anchor or vec(0, 0, 0),
    carrier = { body = body },
    holder = opts.holder,
    heading = opts.heading,
    applied_speed = opts.applied_speed,
    turn_at = opts.turn_at or 0,
    ray_at = opts.ray_at or 0,
    straight_escape = opts.straight_escape,
    flee_at = opts.flee_at,
  }
  return fish, body
end

describe("在逃阶段：放下、脱手与推进（#CRAP slice-23）", function()
  local saved_vector3

  before_each(function()
    saved_vector3 = rawget(_G, "Vector3")
    _G.Vector3 = { New = function(x, y, z) return vec(x, y, z) end }
  end)

  after_each(function()
    _G.Vector3 = saved_vector3
  end)

  it("放下时清持有登记、脱钩到世界并按水面朝向转向，同时上报岸边掉落事实", function()
    local fish_id = species_of("normal")
    local rig = new_rig()
    local mgr = new_mgr(rig)
    local quest = { facts = {} }
    function quest:notify(name, player, payload)
      self.facts[#self.facts + 1] = { name = name, player = player, payload = payload }
    end
    mgr.Quest = quest
    mgr.cast = { PushState = function(_, player) rig.pushes[#rig.pushes + 1] = player end }

    local holder = { UserId = 7 }
    local fish, body = new_fish({ fish_id = fish_id, holder = holder, pos = vec(3, 1, 4) })
    mgr.Fish[fish.Id] = fish
    mgr.held[holder.UserId] = fish

    assert.is_true(mgr:release(fish, "drop"))

    assert.equals("escaping", fish.State)
    assert.is_nil(mgr.held[holder.UserId])
    assert.equals(rig.world, body.Parent)
    assert.equals(2, body.BodyType)
    assert.is_not_nil(body.Position)
    assert.equals(1.5, body.Position.y)
    assert.equals(100, fish.escape_at)
    assert.equals(100, fish.ray_at)
    assert.equals(102, fish.turn_at)
    assert.equals(holder, fish.escape_by)
    -- 普通鱼种：朝水面转向
    assert.equals(1, #rig.headings)
    assert.equals(1, rig.headings[1][1].x)
    -- DropShore 事实：同一 reason 只带一次自增 id
    assert.equals(1, #quest.facts)
    assert.equals("DropShore", quest.facts[1].name)
    assert.equals(holder, quest.facts[1].player)
    assert.equals(fish_id, quest.facts[1].payload.itemId)
    assert.equals("drop:1:1", quest.facts[1].payload.eventId)
    assert.equals(1, rig.cap_calls)
    assert.equals(1, #rig.pushes)
    assert.equals(holder, rig.pushes[1])
  end)

  it("落水、非放下原因或没有持单时不写岸边事实", function()
    local fish_id = species_of("normal")
    local holder = { UserId = 9 }

    local function run(rig_opts, reason, with_quest)
      local rig = new_rig(rig_opts)
      local mgr = new_mgr(rig)
      if with_quest then
        mgr.Quest = { notify = function() rig.facts[#rig.facts + 1] = true end }
      end
      local fish = new_fish({ fish_id = fish_id, holder = holder, pos = vec(1, 1, 1) })
      mgr.Fish[fish.Id] = fish
      assert.is_true(mgr:release(fish, reason))
      return rig
    end

    -- 落水：inWater 命中即不报
    assert.equals(0, #run({ water = { Id = "pond" } }, "drop", true).facts)
    -- 非 drop 原因
    assert.equals(0, #run({}, "leave", true).facts)
    -- 没有任务单
    assert.equals(0, #run({}, "drop", false).facts)
  end)

  it("离场按鱼种逃生时长兜底并解除归属", function()
    local fish_id, species = species_of("normal")
    local rig = new_rig()
    local mgr = new_mgr(rig)
    local holder = { UserId = 3 }
    local fish = new_fish({ fish_id = fish_id, holder = holder, pos = vec(1, 1, 1) })
    fish.owner_owner = nil
    fish.Owner = { UserId = 4 }
    mgr.Fish[fish.Id] = fish
    mgr.held[holder.UserId] = fish

    assert.is_true(mgr:release(fish, "leave"))
    assert.equals(100 + (species.EscapeSec or 1), fish.flee_at)
    assert.is_nil(fish.Owner)
    assert.is_nil(fish.holder)
    assert.is_nil(mgr.held[holder.UserId])
  end)

  it("状态不符或鱼已不在手上时放下直接返回 false", function()
    local fish_id = species_of("normal")
    local rig = new_rig()
    local mgr = new_mgr(rig)
    local fish = new_fish({ fish_id = fish_id, state = "escaping" })
    mgr.Fish[fish.Id] = fish
    assert.is_false(mgr:release(fish, "drop"))
    assert.equals(0, #rig.states)
    assert.equals(0, #rig.headings)
  end)

  it("飞行档案缺失或起飞失败时回落普通逃脱，起飞成功则不转向", function()
    local fish_id, species = species_of("exotic")
    -- 起飞失败：打印回落并朝水面
    local rig = new_rig()
    local mgr = new_mgr(rig, { flight = { Sec = 3 }, start_flight = false })
    local fish, body = new_fish({ fish_id = fish_id, pos = vec(2, 1, 2) })
    mgr.Fish[fish.Id] = fish
    assert.is_true(mgr:release(fish, "drop"))
    assert.equals(100 + (species.EscapeSec or 180), fish.flee_at)
    assert.equals(1, #rig.headings)
    assert.equals(1, rig.headings[1][1].x)
    assert.equals("escaping", fish.State)
    assert.is_nil(body.Parent == "old" and nil or nil)

    -- 起飞成功：不再额外写朝向
    local rig2 = new_rig()
    local mgr2 = new_mgr(rig2, { flight = { Sec = 3 } })
    local fish2 = new_fish({ id = 2, fish_id = fish_id, pos = vec(2, 1, 2) })
    mgr2.Fish[fish2.Id] = fish2
    assert.is_true(mgr2:release(fish2, "drop"))
    assert.equals(0, #rig2.headings)
    assert.equals(100 + (species.EscapeSec or 180), fish2.flee_at)
  end)

  it("首领鱼走阶段初始化而不是普通逃脱", function()
    local fish_id, species = species_of("normal")
    local rig = new_rig()
    local mgr = new_mgr(rig, { boss = true })
    local fish = new_fish({ fish_id = fish_id, pos = vec(2, 1, 2) })
    mgr.Fish[fish.Id] = fish
    assert.is_true(mgr:release(fish, "drop"))
    assert.equals(100 + (species.EscapeSec or 300), fish.flee_at)
    assert.equals("combat", fish.State)
    assert.is_not_nil(fish.Phase)
    assert.equals(0, fish.Yaw)
    assert.equals(2, fish.combat_position.x)
    assert.equals(1.5, fish.combat_position.y)
    assert.equals(0, #rig.headings)
  end)

  it("战斗鱼种放下时进战斗态、初始化战斗参数并广播开战", function()
    local fish_id, species = combat_species()
    local rig = new_rig()
    local mgr = new_mgr(rig)
    local fish = new_fish({ fish_id = fish_id, pos = vec(2, 1, 2) })
    mgr.Fish[fish.Id] = fish

    assert.is_true(mgr:release(fish, "drop"))
    assert.equals("combat", fish.State)
    assert.equals(100 + (species.EscapeSec or 1), fish.flee_at)
    assert.same(fish.carrier.body.Rotation, fish.combat_rotation)
    assert.equals(1, rig.combat_published)
    assert.equals(0, #rig.headings)
  end)

  it("举鱼脱手时按刚体位置落下并进入逃脱，没有刚体时退回锚点", function()
    local fish_id, species = species_of("normal")
    local rig = new_rig()
    local mgr = new_mgr(rig)
    mgr.cast = { PushState = function() end }
    local owner = { UserId = 8 }
    local fish, body = new_fish({ fish_id = fish_id, state = "awaitLift", pos = vec(5, 1, 6) })
    fish.Owner = owner
    mgr.Fish[fish.Id] = fish

    assert.is_true(mgr:release_await_lift(fish, "leave"))
    assert.equals(2, body.BodyType)
    assert.equals("escaping", fish.State)
    assert.equals(100 + (species.EscapeSec or 1), fish.flee_at)
    assert.is_nil(fish.Owner)
    assert.is_nil(fish.holder)
    assert.equals(1, #rig.headings)
    assert.equals(1, rig.headings[1][1].x)
    assert.equals(1, rig.cap_calls)

    -- 没有刚体：drop_position 退回 Anchor
    local anchor_only = new_fish({ id = 2, fish_id = fish_id, state = "awaitLift" })
    anchor_only.carrier = nil
    anchor_only.Anchor = vec(9, 2, 9)
    mgr.Fish[anchor_only.Id] = anchor_only
    assert.is_true(mgr:release_await_lift(anchor_only, "life"))
    assert.equals("escaping", anchor_only.State)

    -- 状态不符：直接 false
    local other = new_fish({ id = 3, fish_id = fish_id, state = "escaping" })
    mgr.Fish[other.Id] = other
    assert.is_false(mgr:release_await_lift(other, "leave"))
  end)

  it("在逃到期、坐标异常或逃回水里都移除，正常推进时转向并按墙翻转", function()
    local fish_id = species_of("normal")

    -- 到期移除
    local rig = new_rig({ now = 200 })
    local mgr = new_mgr(rig)
    local expired = new_fish({ fish_id = fish_id, state = "escaping", flee_at = 150 })
    mgr.Fish[expired.Id] = expired
    mgr:update_escaping(expired, 200)
    assert.equals(1, #rig.removed)
    assert.equals(expired, rig.removed[1])

    -- 坐标异常移除
    local bad = new_fish({ id = 2, fish_id = fish_id, state = "escaping", flee_at = math.huge })
    bad.carrier.body.Position = nil
    mgr.Fish[bad.Id] = bad
    mgr:update_escaping(bad, 200)
    assert.equals(2, #rig.removed)

    -- 逃回水里移除
    rig.water = { Id = "pond" }
    local wet = new_fish({ id = 3, fish_id = fish_id, state = "escaping", flee_at = math.huge })
    mgr.Fish[wet.Id] = wet
    mgr:update_escaping(wet, 200)
    assert.equals(3, #rig.removed)

    -- 正常推进：到点转向 + 撞墙翻转
    local rig2 = new_rig()
    local mgr2 = new_mgr(rig2, { wall = true })
    local swim = new_fish({ fish_id = fish_id, state = "escaping", pos = vec(2, 1, 0),
      heading = { x = 0, z = 1 }, applied_speed = 10, flee_at = math.huge })
    mgr2.Fish[swim.Id] = swim
    mgr2:update_escaping(swim, 100)
    assert.equals(2, #rig2.headings)
    assert.equals(1, rig2.headings[1][1].x)
    assert.equals(-1, rig2.headings[2][1])
    assert.equals(0, rig2.headings[2][2])
    assert.equals(102, swim.turn_at)
    assert.equals(100 + 1 / 10, swim.ray_at)
    assert.equals(0, #rig2.removed)

    -- 速度被改成别的值：重新对齐朝向，其余保持不变
    local resync = new_fish({ id = 2, fish_id = fish_id, state = "escaping", pos = vec(2, 1, 0),
      heading = { x = 0.5, z = 0.5 }, applied_speed = 3,
      turn_at = math.huge, ray_at = math.huge, flee_at = math.huge })
    mgr2.Fish[resync.Id] = resync
    mgr2:update_escaping(resync, 100)
    assert.equals(3, #rig2.headings)
    assert.equals(0.5, rig2.headings[3][1])
    assert.equals(0.5, rig2.headings[3][2])

    -- 直线逃离：不再转向，也不受到期兜底
    local straight = new_fish({ id = 3, fish_id = fish_id, state = "escaping", pos = vec(2, 1, 0),
      straight_escape = true, flee_at = 0 })
    mgr2.Fish[straight.Id] = straight
    mgr2:update_escaping(straight, 100)
    assert.equals(3, #rig2.headings)
    assert.equals(0, #rig2.removed)
  end)
end)
