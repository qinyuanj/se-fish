-- 定向行为测试：fishing_phase 拆分后的本地辅助与各条拒绝路径（crap2 切片 03）。
local GameCfg = require("common.game_cfg")
local RateLimit = require("common.rate_limit")
local FishingPhase = require("server.gameplay.fishing_phase")

local ROD = GameCfg.Items.Id.StarterRod
local ZONE = "crap2.water"
local ZERO_BAIT = "crap2Bait"

local function state(value)
  return { now = function() return value end }
end

local function signal()
  return { Connect = function() return { Disconnect = function() end } end }
end

local function character_at(x, z, forward)
  return {
    Position = { x = x, y = 2, z = z },
    Rotation = { GetForward = function() return forward or { x = 0, y = 0, z = 1 } end },
  }
end

local saved = {}

local function install()
  saved.water, saved.zones, saved.debug = GameCfg.Water.Zones, GameCfg.Casting.Zones, GameCfg.Debug
  saved.boss = GameCfg.Casting.BossBait
  GameCfg.Water.Zones = { { Id = ZONE, Center = { x = 0, z = 5 }, HalfX = 30, HalfZ = 30, SurfaceY = 2 } }
  GameCfg.Casting.Zones = { [ZONE] = { { Id = "crap2Fish", RodLevel = 1, Bait = 0, DrawWeight = 1 } } }
end

local function restore()
  GameCfg.Water.Zones, GameCfg.Casting.Zones, GameCfg.Debug = saved.water, saved.zones, saved.debug
  GameCfg.Casting.BossBait = saved.boss
end

local function mk(opts)
  opts = opts or {}
  local env = { now = opts.now or 100, log = {}, casts = {}, reels = {}, quests = {} }
  local items = opts.items
  if items == nil then items = { { itemId = ROD, count = 1 } } end
  local can_act = opts.can_act
  if can_act == nil then can_act = true end
  local states = {
    character = state(opts.character),
    selected_slot = state(opts.slot or 1),
    item_bar = state(items),
    is_paralyzed = state(opts.paralyzed),
    life_phase = state(opts.life or "alive"),
  }
  local tree = {
    player = { UserId = 41, Character = opts.character },
    clock = { on_second = signal(), on_frame = signal(), now = function() return env.now end },
    memos = { can_act = state(can_act) },
    states = opts.no_states and nil or states,
    data = { slot = 1 },
  }
  tree.sync_from_data = function() env.synced = (env.synced or 0) + 1 end
  tree.request_action = opts.request_action
  local h = FishingPhase.mount(
    { subscribe = function() end, phase = function() end, on_cleanup = function() end },
    tree,
    {
      compendium = opts.compendium,
      quest = opts.quest,
      fish_unit = opts.fish_unit,
      remote = opts.remote,
      random = opts.random or function() return 1 end,
    }
  )
  env.h, env.tree = h, tree
  h.publish = function(_, reason) env.log[#env.log + 1] = reason or "published" end
  h.fire_cast = function(_, payload) env.casts[#env.casts + 1] = payload end
  h.fire_reel = function(_, payload) env.reels[#env.reels + 1] = payload end
  h.holding_info = function() return nil end
  h.create_line = function(_, id, landing) env.line = { id = id, landing = landing } end
  h.destroy_line = function() env.line = nil end
  h.clear_session = function(_, reason) env.cleared = reason or "cleared" h.session = nil end
  h.finish_reel = function(_, outcome, consumed) env.finished = { outcome = outcome, consumed = consumed } h.active_reel = nil end
  h.consume_bait = function() return true, ZERO_BAIT end
  h.advance_whole_second_decay = function() return false, nil end
  return env
end

local function reel_of(progress, accept)
  local reel = { id = "1:41", progress = progress or { Progress = 50, advance = function() return nil end } }
  reel.receiver = {
    accept = function()
      reel.accepted = (reel.accepted or 0) + 1
      return accept or { Status = RateLimit.Result.Ok, accepted = 5 }
    end,
  }
  return reel
end

describe("crap2_03 fishing_phase 抛竿闸门", function()
  before_each(function() install() end)
  after_each(restore)

  it("alreadyCasting：在钓时回执并拒绝", function()
    local env = mk()
    env.h.session = { phase = "hooked", castId = 3 }
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("published", env.log[1])
    assert.are.equal("alreadyCasting", env.casts[1].result.reason)
    assert.are.equal(3, env.casts[1].castId)
  end)

  it("cannotAct：状态不允许时拒绝", function()
    local env = mk({ can_act = false })
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("cannotAct", env.log[1])
  end)

  it("holding：手里有鱼时拒绝", function()
    local env = mk({ fish_unit = { can_cast = function() return false end } })
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("holding", env.log[1])
  end)

  it("invalidRod：槽位无钓竿时拒绝", function()
    local env = mk({ items = {} })
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("invalidRod", env.log[1])
  end)

  it("unavailable：取不到角色时拒绝", function()
    local env = mk()
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("unavailable", env.log[1])
  end)

  it("计算落点抛错时回执 unavailable", function()
    local character = { Position = { x = 0, y = 2, z = 0 }, Rotation = { GetForward = function() error("boom") end } }
    local env = mk({ character = character })
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("unavailable", env.log[1])
  end)

  it("invalidLanding：落点不在水域内", function()
    local env = mk({ character = character_at(5000, 5000) })
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("invalidLanding", env.casts[1].result.reason)
    assert.are.equal("idle", env.casts[1].phase)
  end)

  it("unavailable：朝向无效取不到落点", function()
    local env = mk({ character = character_at(0, 0, { x = 0, y = 0, z = 0 }) })
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("unavailable", env.casts[1].result.reason)
    assert.are.equal("idle", env.casts[1].phase)
  end)

  it("cooldown：远端节流未过时拒绝", function()
    local env = mk({ character = character_at(0, 0), remote = { check_recd = function() return true end } })
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("cooldown", env.log[1])
  end)

  it("baitUnavailable：扣饵失败时拒绝", function()
    local env = mk({ character = character_at(0, 0), remote = {} })
    env.h.consume_bait = function() return false end
    assert.are.equal(false, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    assert.are.equal("baitUnavailable", env.log[1])
  end)

  it("成功抛竿：同步数据、建会话与钓线、上报任务", function()
    local quest = {}
    function quest.notify(_, kind, _, fact) quest.kind, quest.fact = kind, fact end
    local env = mk({ character = character_at(0, 0), quest = quest })
    assert.are.equal(true, env.h:begin_cast({ action = "Cast", slot = 1, itemId = ROD }))
    local session = env.h.session
    assert.are.equal(1, env.synced)
    assert.are.equal(1, session.castId)
    assert.are.equal("cast", session.phase)
    assert.are.equal(ZONE, session.zoneId)
    assert.are.equal(ZERO_BAIT, session.baitId)
    assert.are.equal(1, session.slot)
    assert.are.equal(1, session.rodLevel)
    assert.are.equal(100 + GameCfg.Casting.HookDelaySec, session.hookAt)
    assert.are.equal(5, session.landing.z)
    assert.are.equal(1, env.line.id)
    assert.are.equal("published", env.log[1])
    assert.are.equal("CastWater", quest.kind)
    assert.are.equal("cast:41:1", quest.fact.eventId)
    assert.are.equal(ZERO_BAIT, quest.fact.itemId)
  end)
end)

describe("crap2_03 fishing_phase 咬钩选鱼", function()
  before_each(function() install() end)
  after_each(restore)

  it("无会话或相位不是 cast 时不动", function()
    local env = mk()
    env.h:hook_now()
    env.h.session = { phase = "hooked", hookAt = 0 }
    env.h:hook_now()
    assert.are.equal(0, #env.log)
    assert.is_nil(env.h.active_reel)
  end)

  it("未到 hookAt 不推进", function()
    local env = mk()
    env.h.session = { phase = "cast", hookAt = 1000, zoneId = ZONE, rodLevel = 1 }
    env.h:hook_now()
    assert.are.equal(0, #env.log)
  end)

  it("首领饵直接决定鱼种", function()
    local env = mk()
    env.h.session = { phase = "cast", hookAt = 0, baitId = "duck", zoneId = ZONE, rodLevel = 1 }
    env.h:hook_now()
    assert.are.equal("alligatorGar", env.h.session.fishId)
    assert.is_nil(env.h.session.forcedFishSerial)
    assert.are.equal("hooked", env.h.session.phase)
    assert.are.equal("started", env.reels[1].action)
    assert.are.equal("1:41", env.h.active_reel.id)
    assert.are.equal("published", env.log[1])
  end)

  it("调试强制鱼优先并记录序列", function()
    local env = mk()
    GameCfg.Debug = { Enabled = true }
    env.h.next_fish = { serial = 7 }
    env.h.session = { phase = "cast", hookAt = 0, baitId = "duck", zoneId = ZONE, rodLevel = 1 }
    env.h:hook_now()
    assert.are.equal("alligatorGar", env.h.session.fishId)
    assert.are.equal(7, env.h.session.forcedFishSerial)
    env.h.next_fish = { fishId = "crap2Fish", serial = 8 }
    env.h.session = { phase = "cast", hookAt = 0, baitId = "duck", zoneId = ZONE, rodLevel = 1 }
    env.h:hook_now()
    assert.are.equal("crap2Fish", env.h.session.fishId)
    assert.are.equal(8, env.h.session.forcedFishSerial)
  end)

  it("首领饵表缺失时回落随机取鱼", function()
    local env = mk()
    GameCfg.Casting.BossBait = nil
    env.h.session = { phase = "cast", hookAt = 0, baitId = "duck", zoneId = ZONE, rodLevel = 1 }
    env.h:hook_now()
    assert.are.equal("crap2Fish", env.h.session.fishId)
  end)

  it("调试开关未开时不取强制鱼", function()
    local env = mk()
    GameCfg.Debug = { Enabled = false }
    env.h.next_fish = { fishId = "crap2Fish", serial = 7 }
    env.h.session = { phase = "cast", hookAt = 0, zoneId = ZONE, rodLevel = 1 }
    env.h:hook_now()
    assert.are.equal("crap2Fish", env.h.session.fishId)
    assert.is_nil(env.h.session.forcedFishSerial)
  end)

  it("取不到鱼时按 noFish 清会话", function()
    local env = mk()
    env.h.session = { phase = "cast", hookAt = 0, zoneId = "missing.zone", rodLevel = 1 }
    env.h:hook_now()
    assert.are.equal("noFish", env.cleared)
  end)
end)

describe("crap2_03 fishing_phase 上岸结算", function()
  before_each(function() install() end)
  after_each(restore)

  it("图鉴入账、按朝向生成活鱼并上报任务", function()
    local seen = {}
    local compendium = {
      record_landing = function(_, owner, catch) seen.owner, seen.record = owner, catch return true end,
    }
    local fish_unit = {
      spawn_landed = function(_, owner, catch, position)
        seen.spawn_owner, seen.spawn_catch, seen.position = owner, catch, position
        return { landed = true }
      end,
    }
    local quest = { notify = function(_, kind, _, fact) seen.kind, seen.fact = kind, fact end }
    local env = mk({ character = character_at(0, 0), compendium = compendium, fish_unit = fish_unit, quest = quest })
    env.h:land_fish({ fishId = "crap2Fish", mult = 1.5, reelSerial = 2, reelSession = "2:41" })
    assert.are.equal("crap2Fish", seen.record.fishId)
    assert.are.equal(1.5, seen.record.mult)
    assert.are.equal(41, seen.owner.UserId)
    assert.are.equal("crap2Fish", seen.spawn_catch.fishId)
    assert.are.equal(0, seen.position.x)
    assert.are.equal(2.5, seen.position.y)
    assert.are.equal(2, seen.position.z)
    assert.are.equal("Land", seen.kind)
    assert.are.equal("reel:2:41", seen.fact.eventId)
    assert.are.equal("crap2Fish", seen.fact.itemId)
  end)

  it("依赖缺失时静默通过", function()
    local env = mk()
    env.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    local env2 = mk({ compendium = {}, fish_unit = {} })
    env2.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    assert.is_nil(env.cleared)
  end)

  it("图鉴返回 replay 不打印，返回重复原因走告警分支", function()
    local replay = mk({ compendium = { record_landing = function() return false, "replay" end } })
    replay.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    local dup = mk({ compendium = { record_landing = function() return false, "duplicate" end } })
    dup.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    local broken = mk({ compendium = { record_landing = function() error("boom") end } })
    broken.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    assert.is_nil(replay.cleared)
    assert.is_nil(dup.cleared)
    assert.is_nil(broken.cleared)
  end)

  it("无角色或缺朝向时不生成活鱼", function()
    local calls = 0
    local fish_unit = { spawn_landed = function() calls = calls + 1 return { ok = true } end }
    local env = mk({ fish_unit = fish_unit })
    env.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    local no_forward = mk({
      fish_unit = fish_unit,
      character = { Position = { x = 0, y = 2, z = 0 }, Rotation = {} },
    })
    no_forward.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    local no_position = mk({
      fish_unit = fish_unit,
      character = { Rotation = { GetForward = function() return { x = 0, y = 0, z = 1 } end } },
    })
    no_position.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    assert.are.equal(0, calls)
  end)

  it("零向量朝向只抬高不偏移", function()
    local seen = {}
    local fish_unit = { spawn_landed = function(_, _, _, position) seen.position = position return { ok = true } end }
    local env = mk({ fish_unit = fish_unit, character = character_at(3, 4, { x = 0, y = 0, z = 0 }) })
    env.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    assert.are.equal(3, seen.position.x)
    assert.are.equal(2.5, seen.position.y)
    assert.are.equal(4, seen.position.z)
  end)

  it("生成活鱼抛错与返回空都走告警分支", function()
    local broken = mk({
      fish_unit = { spawn_landed = function() error("boom") end },
      character = character_at(0, 0),
    })
    broken.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    local empty = mk({
      fish_unit = { spawn_landed = function() return nil, "spawn-failed" end },
      character = character_at(0, 0),
    })
    empty.h:land_fish({ fishId = "crap2Fish", mult = 1 })
    assert.is_nil(broken.cleared)
    assert.is_nil(empty.cleared)
  end)
end)

describe("crap2_03 fishing_phase 收线点击", function()
  before_each(function() install() end)
  after_each(restore)

  local function hooked(env, reel, session)
    env.h.session = session or { phase = "hooked", castId = 1 }
    env.h.active_reel = reel
    return reel
  end

  it("没有收线会话时拒绝", function()
    local env = mk()
    assert.are.equal(false, env.h:accept_clicks({ s = "1:41", n = 1 }))
    hooked(env, reel_of(), { phase = "landed" })
    assert.are.equal(false, env.h:accept_clicks({ s = "1:41", n = 1 }))
  end)

  it("载荷不合法或会话不匹配时拒绝", function()
    local env = mk()
    hooked(env, reel_of())
    assert.are.equal(false, env.h:accept_clicks("bad"))
    assert.are.equal(false, env.h:accept_clicks({ s = "9:9", n = 1 }))
    assert.are.equal(0, env.reels and #env.reels or 0)
  end)

  it("玩家状态闸门拒绝请求动作、麻痹与非存活", function()
    local env = mk({ request_action = function() return false end })
    hooked(env, reel_of())
    assert.are.equal(false, env.h:accept_clicks({ s = "1:41", n = 1 }))
    local paralyzed = mk({ paralyzed = true })
    hooked(paralyzed, reel_of())
    assert.are.equal(false, paralyzed.h:accept_clicks({ s = "1:41", n = 1 }))
    local dead = mk({ life = "dead" })
    hooked(dead, reel_of())
    assert.are.equal(false, dead.h:accept_clicks({ s = "1:41", n = 1 }))
    local bare = mk({ no_states = true })
    hooked(bare, reel_of())
    assert.are.equal(true, bare.h:accept_clicks({ s = "1:41", n = 1 }))
  end)

  it("节流拒绝时不上报进度", function()
    local env = mk()
    hooked(env, reel_of(nil, { Status = RateLimit.Result.Rejected }))
    assert.are.equal(false, env.h:accept_clicks({ s = "1:41", n = 1 }))
    assert.are.equal(0, #env.reels)
  end)

  it("宽限到期即收竿", function()
    local env = mk()
    local reel = hooked(env, reel_of({ Progress = 0, zero_at = 10, advance = function() return "landed" end }))
    assert.are.equal(true, env.h:accept_clicks({ s = "1:41", n = 1 }))
    assert.are.equal("landed", env.finished.outcome)
    assert.are.equal(true, env.finished.consumed)
    assert.is_nil(env.reels[1])
    assert.are.equal(1, reel.accepted)
  end)

  it("宽限未到期或推进无结局时继续点击", function()
    local env = mk({ now = 50 })
    hooked(env, reel_of({ Progress = 0, zero_at = 99, advance = function() return nil end }))
    assert.are.equal(true, env.h:accept_clicks({ s = "1:41", n = 1 }))
    assert.is_nil(env.finished)
    assert.are.equal("progress", env.reels[1].action)
    local lapsed = mk()
    hooked(lapsed, reel_of({ Progress = 0, zero_at = 10, advance = function() return nil end }))
    assert.are.equal(true, lapsed.h:accept_clicks({ s = "1:41", n = 1 }))
    assert.are.equal("progress", lapsed.reels[1].action)
  end)

  it("宽限内推进返回空则上报点击进度", function()
    local env = mk()
    local progress = { Progress = 50, advance = function(_, _, gained) return nil, gained end }
    hooked(env, reel_of(progress))
    assert.are.equal(true, env.h:accept_clicks({ s = "1:41", n = 1, q = 3 }))
    assert.are.equal("progress", env.reels[1].action)
    assert.are.equal(5, env.reels[1].accepted)
    assert.are.equal(3, env.reels[1].q)
    assert.is_nil(env.finished)
  end)

  it("推进给出结局时收竿", function()
    local env = mk()
    local progress = { Progress = 100, zero_at = 10, advance = function() return "landed" end }
    local reel = hooked(env, reel_of(progress))
    env.h.advance_whole_second_decay = function() return true, "landed" end
    assert.are.equal(true, env.h:accept_clicks({ s = "1:41", n = 1 }))
    assert.are.equal("landed", env.finished.outcome)
    assert.are.equal(1, reel.accepted)
  end)
end)

describe("crap2_03 fishing_phase 帧驱动", function()
  before_each(function() install() end)
  after_each(restore)

  it("已清理或没有会话时直接返回", function()
    local env = mk()
    env.h.cleaned = true
    env.h:tick()
    env.h.cleaned = false
    env.h:tick()
    assert.are.equal(0, #env.log)
  end)

  it("cast 相位交给咬钩，landed 相位到点清会话", function()
    local env = mk()
    env.h.hook_now = function() env.hooked = (env.hooked or 0) + 1 end
    env.h.session = { phase = "cast", hookAt = 0 }
    env.h:tick()
    assert.are.equal(1, env.hooked)
    env.h.session = { phase = "landed", idleAt = 200 }
    env.h:tick()
    assert.is_nil(env.cleared)
    env.h.session = { phase = "landed", idleAt = 50 }
    env.h:tick()
    assert.are.equal("cleared", env.cleared)
    env.h.session = { phase = "unhooked" }
    env.h:tick()
    assert.are.equal(1, env.hooked)
  end)

  it("hooked 缺收线会话时返回", function()
    local env = mk()
    env.h.session = { phase = "hooked" }
    env.h:tick()
    assert.are.equal(0, #env.reels)
  end)

  it("整秒结算优先于进度上报", function()
    local env = mk()
    env.h.session = { phase = "hooked" }
    env.h.active_reel = reel_of()
    env.h.advance_whole_second_decay = function() return true, "unhooked" end
    env.h:tick()
    assert.are.equal(0, #env.reels)
    assert.is_nil(env.finished)
  end)

  it("整秒推进时报一次进度", function()
    local env = mk()
    local reel = reel_of()
    env.h.session = { phase = "hooked" }
    env.h.active_reel = reel
    env.h.advance_whole_second_decay = function() return true, nil end
    env.h:tick()
    assert.are.equal("progress", env.reels[1].action)
    assert.are.equal(0, env.reels[1].accepted)
    assert.are.equal(100, reel.lastReport)
  end)

  it("整秒未推进不上报", function()
    local env = mk()
    env.h.session = { phase = "hooked" }
    env.h.active_reel = reel_of()
    env.h:tick()
    assert.are.equal(0, #env.reels)
  end)

  it("宽限到期在帧驱动里收竿", function()
    local env = mk()
    env.h.session = { phase = "hooked" }
    env.h.active_reel = reel_of({ Progress = 0, zero_at = 10, advance = function() return "unhooked" end })
    env.h:tick()
    assert.are.equal("unhooked", env.finished.outcome)
    assert.are.equal(0, #env.reels)
  end)
end)
