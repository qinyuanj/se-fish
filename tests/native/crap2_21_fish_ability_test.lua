-- 电鳗技能装配（CRAP 切片 21）：锚点属性覆盖、就绪、回收与释放分支。
-- 失败方式清单：SetAttribute 抛错 / 锚点资源建不出来 / 载体死亡先回收 /
-- 就绪后释放（AI 分支、AbilityAPI 分支、未就绪与已取消不开火）/ 伤害缺省取鱼种攻击。
local GameCfg = require("common.game_cfg")

local saved

describe("电鳗技能装配：锚点属性、就绪与释放（CRAP 21）", function()
  local ctx

  local function anchor_stub()
    return {
      SetAttribute = function(_, key, value)
        if ctx.fail_attribute == key then error("attr-failed") end
        ctx.attributes[key] = value
      end,
      Destroy = function() ctx.anchor_destroyed = ctx.anchor_destroyed + 1 end,
    }
  end

  local function equip_ready()
    assert.is_true(ctx.mgr:equip_fish(ctx.fish))
    ctx.mgr:update(0.1)
    assert.is_true(ctx.fish.ability_record.ready)
  end

  before_each(function()
    saved = {
      game = rawget(_G, "game"),
      vector3 = rawget(_G, "Vector3"),
      api = package.loaded["server.ability_api"],
      vendor = package.loaded["server.packages.ability_system.api"],
      species = GameCfg.Fish.crapFish,
      entry = GameCfg.Ability.FishAbilities.CrapCombat,
    }
    ctx = { attributes = {}, casts = {}, destroyed = 0, anchor_destroyed = 0, stopped = {} }
    ctx.manager = { Destroy = function() ctx.destroyed = ctx.destroyed + 1 end }
    ctx.anchor = anchor_stub()
    ctx.anchor_key = "crap-anchor"
    ctx.world = {
      CreateAsset = function(_, key)
        if key == GameCfg.Ability.ManagerPreset then return { ctx.manager } end
        if key == ctx.anchor_key then return { ctx.anchor } end
        return nil
      end,
    }
    _G.game = {
      GetService = function(_, name)
        if name == "World" then return ctx.world end
        return {}
      end,
    }
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    ctx.api = {
      attach_anchor = function(anchor, behavior)
        ctx.attached = { anchor = anchor, behavior = behavior }
        return true
      end,
      cast_ability = function(receiver, index)
        ctx.casts[#ctx.casts + 1] = { receiver = receiver, index = index }
        return true
      end,
    }
    ctx.vendor = {
      AddAbility = function(receiver, asset_id, index)
        local ability = { attributes = {}, parent = nil }
        ability.SetAttribute = function(_, key, value) ability.attributes[key] = value end
        ctx.added = { receiver = receiver, asset_id = asset_id, index = index, ability = ability }
        return ability
      end,
      StopAbility = function(receiver, index) ctx.stopped[#ctx.stopped + 1] = { receiver, index } end,
    }
    package.loaded["server.ability_api"] = ctx.api
    package.loaded["server.packages.ability_system.api"] = ctx.vendor
    GameCfg.Fish.crapFish = { Id = "crapFish", Combat = "CrapCombat", Attack = 30 }
    GameCfg.Ability.FishAbilities.CrapCombat = {
      Index = 3,
      AssetId = "ability-crap",
      CastSec = 2.5,
      Anchor = ctx.anchor_key,
      AnchorBehavior = "anchor-behavior",
      Radius = 7,
      Damage = 12,
    }
    ctx.mgr = assert(loadfile("server/fish_ability.lua"))()
    ctx.fish = { Id = 42, fish_id = "crapFish", carrier = { receiver = { Name = "receiver" } } }
  end)

  after_each(function()
    _G.game = saved.game
    _G.Vector3 = saved.vector3
    package.loaded["server.ability_api"] = saved.api
    package.loaded["server.packages.ability_system.api"] = saved.vendor
    GameCfg.Fish.crapFish = saved.species
    GameCfg.Ability.FishAbilities.CrapCombat = saved.entry
  end)

  it("装配就绪：技能挂到管理器下，锚点吃放电参数后挂接", function()
    equip_ready()
    assert.same(ctx.fish.carrier.receiver, ctx.manager.Parent)
    assert.same(ctx.fish.carrier.receiver, ctx.added.receiver)
    assert.equals("ability-crap", ctx.added.asset_id)
    assert.equals(3, ctx.added.index)
    assert.equals(2.5, ctx.added.ability.attributes.CastTime)
    assert.equals(0, ctx.added.ability.attributes.CdTime)
    assert.same(ctx.added.ability, ctx.anchor.Parent)
    -- 锚点属性是装配时拼出的放电参数（条目不提供 AnchorAttributes）
    assert.equals(0, ctx.attributes.Duration)
    assert.equals(0, ctx.attributes.start_time)
    assert.equals(7, ctx.attributes.DischargeRadius)
    assert.equals(12, ctx.attributes.DischargeDamage)
    assert.same(ctx.anchor, ctx.attached.anchor)
    assert.same("anchor-behavior", ctx.attached.behavior)
    assert.is_nil(next(ctx.mgr.pending_fish_equip))
  end)

  it("伤害缺省：条目没写 Damage 时放电伤害取鱼种攻击", function()
    GameCfg.Ability.FishAbilities.CrapCombat.Damage = nil
    equip_ready()
    assert.equals(7, ctx.attributes.DischargeRadius)
    assert.equals(30, ctx.attributes.DischargeDamage)
  end)

  it("锚点属性写失败：装配中断，锚点与半初始化管理器依次回收", function()
    ctx.fail_attribute = "Duration"
    assert.is_true(ctx.mgr:equip_fish(ctx.fish))
    ctx.mgr:update(0.1)
    assert.is_nil(ctx.fish.ability_record)
    assert.equals(1, ctx.anchor_destroyed)
    assert.equals(1, ctx.destroyed)
    assert.is_nil(next(ctx.mgr.pending_fish_equip))
  end)

  it("锚点资源建不出来：回收半初始化管理器，鱼身上不留记录", function()
    ctx.anchor_key = "never-built"
    assert.is_true(ctx.mgr:equip_fish(ctx.fish))
    ctx.mgr:update(0.1)
    assert.is_nil(ctx.fish.ability_record)
    assert.equals(1, ctx.destroyed)
    assert.is_nil(next(ctx.mgr.pending_fish_equip))
  end)

  it("载体在装配前死亡：先摘队再整条回收，不再尝试装配", function()
    assert.is_true(ctx.mgr:equip_fish(ctx.fish))
    ctx.fish.carrier.dead = true
    ctx.mgr:update(0.1)
    assert.is_nil(ctx.fish.ability_record)
    assert.is_nil(ctx.added)
    assert.equals(1, ctx.destroyed)
    assert.is_nil(next(ctx.mgr.pending_fish_equip))
  end)

  it("就绪后回收：停技能并销毁管理器，管理器只销毁一次", function()
    equip_ready()
    ctx.mgr:remove_fish(ctx.fish)
    assert.is_nil(ctx.fish.ability_record)
    assert.same({ { ctx.fish.carrier.receiver, 3 } }, ctx.stopped)
    assert.equals(1, ctx.destroyed)
  end)

  it("释放：未就绪或已取消不开火，AI 分支交给 ai，其余走 AbilityAPI", function()
    assert.is_false(ctx.mgr:cast_fish(ctx.fish))
    equip_ready()
    local record = ctx.fish.ability_record
    record.cancelled = true
    assert.is_false(ctx.mgr:cast_fish(ctx.fish))
    record.cancelled = false
    ctx.fish.carrier.dead = true
    assert.is_false(ctx.mgr:cast_fish(ctx.fish))
    ctx.fish.carrier.dead = nil
    ctx.mgr.ai = {
      cast_fish = function(_, fish)
        ctx.ai_cast = fish
        return "ai-cast"
      end,
    }
    assert.equals("ai-cast", ctx.mgr:cast_fish(ctx.fish))
    assert.same(ctx.fish, ctx.ai_cast)
    ctx.mgr.ai = nil
    assert.is_true(ctx.mgr:cast_fish(ctx.fish))
    assert.equals(3, ctx.casts[1].index)
    assert.same(ctx.fish.carrier.receiver, ctx.casts[1].receiver)
  end)
end)
