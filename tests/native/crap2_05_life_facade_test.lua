-- 切片 05：life_facade 的 can_cast / weapon_cast_guard / max_health_of 行为钉（CRAP 清零第 2 轮）。
-- 失败方式先列，每条对应下面的用例：
--   1. can_cast 遇到非玩家单位（角色本体）时直接放行，不按角色归属玩家的可施法相位判定；
--   2. can_cast 在引擎 Players 反查报错时抛错，而不是退回放行；
--   3. weapon_cast_guard 只要任一玩家树的守卫不返回 true 就该整体拒绝，漏判会让被控单位施法；
--   4. max_health_of 对外部回调的非法结果（0、-1、非数、抛错）不退回树内记账与默认血量。
local LifeFacade = require("server.gameplay.life_facade")
local GameCfg = require("common.game_cfg")

--- 最小玩家子树替身：只提供门面读到的 is_disposed / states / memos。
---@param opts table?
---@return table
local function fake_tree(opts)
  opts = opts or {}
  local tree = {
    states = {},
    memos = { can_act = { now = function() return opts.can_act end } },
    disposed = opts.disposed == true,
  }
  if opts.max_health ~= nil then
    tree.memos.max_health = { now = function() return opts.max_health end }
  end
  function tree:is_disposed() return self.disposed end
  return tree
end

--- 只装 can_cast / weapon_cast_guard / max_health_of 需要的依赖。
---@param opts table?
---@return table
local function facade(opts)
  opts = opts or {}
  return LifeFacade.new({
    player_trees = opts.player_trees or {},
    active_players = opts.active_players or {},
    get_max_health_of = opts.get_max_health_of,
    opts = { players_service = opts.players_service },
  })
end

describe("life_facade 的施法判定与血量上限（切片 05）", function()
  local saved_game
  before_each(function()
    saved_game = rawget(_G, "game")
    _G.game = nil
  end)
  after_each(function()
    _G.game = saved_game
  end)

  describe("can_cast", function()
    it("本体就是有效玩家时按本体树判可施法", function()
      local player = { UserId = 11 }
      local tree = fake_tree({ can_act = true })
      local life = facade({ player_trees = { [11] = tree }, active_players = { player } })
      assert.is_true(life:can_cast(player))
      tree.memos.can_act = { now = function() return false end }
      assert.is_false(life:can_cast(player))
    end)

    it("非玩家单位按角色归属活跃玩家后判可施法", function()
      local unit = { Name = "char" }
      local player = { UserId = 12, Character = unit }
      local life = facade({ player_trees = { [12] = fake_tree({ can_act = true }) }, active_players = { player } })
      assert.is_true(life:can_cast(unit))
    end)

    it("活跃表里查不到时用引擎 Players 反查", function()
      local unit = { Name = "char" }
      local looked = {}
      local players = {
        GetPlayerFromCharacter = function(_, character)
          looked[#looked + 1] = character
          return { UserId = 13 }
        end,
      }
      local life = facade({
        player_trees = { [13] = fake_tree({ can_act = true }) },
        players_service = players,
      })
      assert.is_true(life:can_cast(unit))
      assert.same(unit, looked[1], "必须拿角色本体去问引擎")
    end)

    it("引擎 Players 反查报错时不阻断施法", function()
      local life = facade({
        players_service = { GetPlayerFromCharacter = function() error("players-boom") end },
      })
      assert.is_true(life:can_cast({ Name = "char" }))
    end)

    it("查不到任何玩家时放行，空单位也放行", function()
      local life = facade({})
      assert.is_true(life:can_cast({ Name = "char" }))
      assert.is_true(life:can_cast(nil))
    end)
  end)

  describe("weapon_cast_guard", function()
    it("没有玩家子树时放行", function()
      assert.is_true(facade({}):weapon_cast_guard({}, 1))
    end)

    it("树下没有守卫时放行", function()
      assert.is_true(facade({ player_trees = { { } } }):weapon_cast_guard({}, 1))
    end)

    it("守卫返回 true 放行，返回 false 或 nil 都拒绝", function()
      local ok_life = facade({ player_trees = { { weapon_cast_guard = function() return true end } } })
      assert.is_true(ok_life:weapon_cast_guard({}, 1))
      local refused = facade({ player_trees = { { weapon_cast_guard = function() return false end } } })
      assert.is_false(refused:weapon_cast_guard({}, 1))
      local sloppy = facade({ player_trees = { { weapon_cast_guard = function() return nil end } } })
      assert.is_false(sloppy:weapon_cast_guard({}, 1), "只有明确 true 才算放行")
    end)

    it("任一守卫拒绝即整体拒绝，并把单位与序号转交给守卫", function()
      local seen = {}
      local life = facade({
        player_trees = {
          { weapon_cast_guard = function() return true end },
          {
            weapon_cast_guard = function(unit, index)
              seen[#seen + 1] = { unit = unit, index = index }
              return false
            end,
          },
        },
      })
      local unit = { Name = "char" }
      assert.is_false(life:weapon_cast_guard(unit, 3))
      assert.same(unit, seen[1].unit)
      assert.same(3, seen[1].index)
    end)
  end)

  describe("max_health_of", function()
    it("优先用外部回调并向下取整", function()
      local life = facade({ get_max_health_of = function() return function() return 250.9 end end })
      assert.same(250, life:max_health_of({ UserId = 11 }))
    end)

    it("外部回调给出 0 或抛错时退回树内记账", function()
      local player = { UserId = 11 }
      local zero = facade({
        player_trees = { [11] = fake_tree({ max_health = 120 }) },
        get_max_health_of = function() return function() return 0 end end,
      })
      assert.same(120, zero:max_health_of(player))
      local boom = facade({
        player_trees = { [11] = fake_tree({ max_health = 140 }) },
        get_max_health_of = function() return function() error("max-health-boom") end end,
      })
      assert.same(140, boom:max_health_of(player))
    end)

    it("外部给的不是函数时退回树内记账", function()
      local life = facade({
        player_trees = { [11] = fake_tree({ max_health = 160 }) },
        get_max_health_of = function() return 200 end,
      })
      assert.same(160, life:max_health_of({ UserId = 11 }))
    end)

    it("两处都没有或都非法时用配置默认血量", function()
      local life = facade({})
      assert.same(GameCfg.Vitals.MaxHealth, life:max_health_of({ UserId = 11 }))
      local illegal = facade({
        player_trees = { [11] = fake_tree({ max_health = -1 }) },
        get_max_health_of = function() return function() return "300" end end,
      })
      assert.same(GameCfg.Vitals.MaxHealth, illegal:max_health_of({ UserId = 11 }))
    end)
  end)
end)
