-- 切片 crap2-01 回归：PlayerEffects 拆分出的读取/派生辅助函数的边界口径。
-- 失败方式先列：
--   1. 存档缺 extra / extra.growth.upgrades / extra.survival 时装配抛错，或把缺省当成非法数据；
--   2. 缺省升级表被当成"无数据"而非空表，武器派生系数漂移；
--   3. weakRemaining 缺失时错误施加 weak，或非表结构被当作数值读取；
--   4. StatusEffects.frost 配置缺失时移速派生崩溃，而非回落 30% 减速。

local GameCfg = require("common.game_cfg")
local SpokeClock = require("common.spoke_clock")
local PlayerTree = require("server.gameplay.player_tree")
local PlayerEffects = require("server.gameplay.player_effects")

local function spawn_effects(data)
  local player = { UserId = 7101, Character = { Name = "EggyCharacter", Controller = { WalkSpeed = 8 } } }
  data.Player = player
  local clock = SpokeClock.new(100)
  local pt = PlayerTree.spawn({
    player = player,
    data = data,
    clock = clock,
    mounts = {
      attributes = function(s2, tree)
        PlayerEffects.mount(s2, tree, {})
      end,
    },
  })
  return pt, clock
end

local function ready_shell(extra)
  return {
    inited = true,
    load_state = "ready",
    data = { FishCoin = 0, Zone = "fishPond" },
    extra = extra,
  }
end

describe("crap2-01 PlayerEffects：读档辅助函数的缺省口径", function()
  it("存档缺 extra 分区时装配成功：升级表为空、武器系数按 0 级、weak 不施加", function()
    local pt = spawn_effects(ready_shell(nil))

    assert.same({}, pt.states.shop_upgrades:now())
    assert.near(GameCfg.Shop.damage_scale("melee", 0), pt.memos.weapon_damage_scales:now().melee, 1e-9)
    assert.equals(0, pt:get_modifier_stacks("weak"))
    assert.equals(0, pt:get_modifier_remaining("weak"))
    assert.is_false(pt.states.is_weak:now())
    assert.near(8, pt.memos.walk_speed:now(), 1e-9)

    pt:dispose()
  end)

  it("extra.growth.upgrades 与 extra.survival 结构异常时按空表与 0 秒处理，装配不抛错", function()
    local pt = spawn_effects(ready_shell({
      growth = { potions = {}, upgrades = "corrupted" },
      survival = "corrupted",
    }))

    assert.same({}, pt.states.shop_upgrades:now())
    assert.near(GameCfg.Shop.damage_scale("explosive", 0), pt.memos.weapon_damage_scales:now().explosive, 1e-9)
    assert.equals(0, pt:get_modifier_remaining("weak"))
    assert.is_false(pt.states.is_weak:now())

    pt:dispose()
  end)

  it("StatusEffects.frost 配置缺失时回落 30% 减速，恢复配置后口径不变", function()
    local abilities = GameCfg.Ability
    local saved = abilities.StatusEffects and abilities.StatusEffects.frost
    local pt = spawn_effects(ready_shell({ growth = { potions = {}, upgrades = {} }, survival = { weakRemaining = 0 } }))

    -- 配置缺失时显式给时长，避开 status_duration 依赖同一份配置。
    abilities.StatusEffects.frost = nil
    local applied = pt:apply_modifier("frost", { duration = 5 })
    local mult_without_cfg = pt.memos.move_multiplier:now()
    abilities.StatusEffects.frost = saved
    assert.is_true(applied)
    assert.near(0.7, mult_without_cfg, 1e-9)
    assert.near(8 * 0.7, pt.memos.walk_speed:now(), 1e-9)
    if saved ~= nil then
      assert.near(0.7, pt.memos.move_multiplier:now(), 1e-9)
    end

    pt:dispose()
  end)
end)
