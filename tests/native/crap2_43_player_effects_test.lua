-- 切片 crap2-43 回归：PlayerTree 未预置升级状态时，PlayerEffects 从存档回退读取升级表。
-- 失败方式先列：
--   1. 树里没有 states.shop_upgrades 时装配抛错，而不是回退读存档；
--   2. 存档分区缺失（extra / extra.growth / extra.growth.upgrades）时回退返回 nil，
--      把"空表"口径打破，后续武器派生崩；
--   3. 回退读到的升级表没进入武器派生，升级等级被静默丢掉。

local GameCfg = require("common.game_cfg")
local SpokeClock = require("common.spoke_clock")
local PlayerTree = require("server.gameplay.player_tree")
local PlayerEffects = require("server.gameplay.player_effects")

-- PlayerTree.spawn 正常会先建好 states.shop_upgrades，回退读取只在树未预置该状态时生效；
-- 这里在 Stage 2 挂载前清掉它，复现"旧存档 / 外部装配的树"这一入口，不改生产代码。
local function spawn_without_upgrade_state(save)
  local player = { UserId = 4301, Character = { Name = "EggyCharacter", Controller = { WalkSpeed = 8 } } }
  save.Player = player
  return PlayerTree.spawn({
    player = player,
    data = save,
    clock = SpokeClock.new(100),
    mounts = {
      attributes = function(s2, tree)
        tree.states.shop_upgrades = nil
        PlayerEffects.mount(s2, tree, {})
      end,
    },
  })
end

local function ready_shell(extra)
  return {
    inited = true,
    load_state = "ready",
    data = { FishCoin = 0, Zone = "fishPond" },
    extra = extra,
  }
end

describe("crap2-43 PlayerEffects：树未预置升级状态时回退读存档", function()
  it("存档有 extra.growth.upgrades 时按存档初始化升级表，并进入武器派生", function()
    local pt = spawn_without_upgrade_state(ready_shell({
      growth = { potions = {}, upgrades = { melee = 3, ranged = 1 } },
      survival = { weakRemaining = 0 },
    }))

    assert.same({ melee = 3, ranged = 1 }, pt.states.shop_upgrades:now())
    assert.near(GameCfg.Shop.damage_scale("melee", 3), pt.memos.weapon_damage_scales:now().melee, 1e-9)

    pt:dispose()
  end)

  it("存档缺 extra 分区时回退成空表，武器系数按 0 级", function()
    local pt = spawn_without_upgrade_state(ready_shell(nil))

    assert.same({}, pt.states.shop_upgrades:now())
    assert.near(GameCfg.Shop.damage_scale("melee", 0), pt.memos.weapon_damage_scales:now().melee, 1e-9)

    pt:dispose()
  end)

  it("extra 是表但缺 growth 分区时回退成空表", function()
    local pt = spawn_without_upgrade_state(ready_shell({ potions = {} }))

    assert.same({}, pt.states.shop_upgrades:now())
    assert.near(GameCfg.Shop.damage_scale("ranged", 0), pt.memos.weapon_damage_scales:now().ranged, 1e-9)

    pt:dispose()
  end)

  it("extra.growth 不是表时回退成空表", function()
    local pt = spawn_without_upgrade_state(ready_shell({ growth = "corrupted", survival = { weakRemaining = 0 } }))

    assert.same({}, pt.states.shop_upgrades:now())
    assert.near(GameCfg.Shop.damage_scale("explosive", 0), pt.memos.weapon_damage_scales:now().explosive, 1e-9)

    pt:dispose()
  end)

  it("extra.growth.upgrades 不是表时回退成空表", function()
    local pt = spawn_without_upgrade_state(ready_shell({
      growth = { potions = {}, upgrades = "corrupted" },
      survival = { weakRemaining = 0 },
    }))

    assert.same({}, pt.states.shop_upgrades:now())
    assert.near(GameCfg.Shop.damage_scale("melee", 0), pt.memos.weapon_damage_scales:now().melee, 1e-9)

    pt:dispose()
  end)
end)
