-- 道具栏操作前置与副作用结算（CRAP 切片 21）：
-- 未知操作、坏武器、越界格位被拒；吃属性道具时成长失败只记日志、仍同步成长镜像；
-- 普通食物结算饥饿并带熟度；道具栏事件按动作分派（世界动作无数据实例时直接返回）。
local GameCfg = require("common.game_cfg")
local PDH = require("server.host.player_data_host")

describe("道具栏操作前置与副作用结算（CRAP 21）", function()
  local ctx

  local function fake_items()
    return {
      ContainerId = { ItemBar = "bar", Backpack = "bp" },
      PotionLimits = { potionA = 3 },
      is_potion = function(id) return id == "potionA" end,
      cook_rate = function() return 60 end,
    }
  end

  local function fake_data(entry, held)
    local data = {
      data = { containers = { bar = { [1] = entry } } },
      extra = {
        inventory = { selection = { held = held or { kind = "slot", slot = 1 } } },
        growth = { potions = {} },
      },
    }
    function data:ItemBarCapacity() return 8 end
    function data:WeaponCount() return ctx.weapon_count end
    function data:HoldSlot() return true end
    function data:SelectSlot(slot) ctx.selected = slot end
    function data:EatSlot() return entry and entry.itemId end
    function data:UpdateData(fn) fn(self.data) end
    return data
  end

  before_each(function()
    ctx = {
      replies = {}, eaten = {}, synced = 0, growth_synced = 0, weapon_count = 1,
      player = { UserId = 341 },
      saved = {
        items = GameCfg.Items, vitals = PDH.Vitals, runtime = PDH.runtime, save = PDH.Save,
        sync = PDH.sync_player_tree, operate = PDH.operate, data_inst = PDH.get_data_inst,
        re = _G.REUtil,
      },
    }
    GameCfg.Items = fake_items()
    PDH.Save, PDH.Vitals, PDH.runtime = nil, nil, nil
    PDH.sync_player_tree = function() ctx.synced = ctx.synced + 1 end
    _G.REUtil = {
      get_re = function(_, name)
        return {
          FireClient = function(_, player, result)
            ctx.replies[#ctx.replies + 1] = { name = name, player = player, result = result }
          end,
        }
      end,
    }
  end)

  after_each(function()
    GameCfg.Items = ctx.saved.items
    PDH.Vitals, PDH.runtime, PDH.Save = ctx.saved.vitals, ctx.saved.runtime, ctx.saved.save
    PDH.sync_player_tree = ctx.saved.sync
    PDH.operate = ctx.saved.operate
    PDH.get_data_inst = ctx.saved.data_inst
    _G.REUtil = ctx.saved.re
  end)

  it("未知操作被拒，不动数据也不同步", function()
    PDH:operate(ctx.player, fake_data({ itemId = "fishA", count = 1 }), { op = "brew" })
    assert.equals(1, #ctx.replies)
    assert.same({ ok = false, reason = "unknown-op" }, ctx.replies[1].result)
    assert.equals("ItemBarResult", ctx.replies[1].name)
    assert.equals(0, ctx.synced)
  end)

  it("攻击要求武器在手", function()
    local data = fake_data(nil)
    ctx.weapon_count = 0
    PDH:operate(ctx.player, data, { op = "attack", weapon = "rod-1" })
    PDH:operate(ctx.player, data, { op = "attack", weapon = 123 })
    PDH:operate(ctx.player, data, { op = "attack" })
    assert.equals(3, #ctx.replies)
    for index = 1, 3 do
      assert.same({ ok = false, reason = "bad-weapon" }, ctx.replies[index].result)
    end
  end)

  it("吃要求格位在道具栏范围内", function()
    local data = fake_data({ itemId = "fishA", count = 1 })
    PDH:operate(ctx.player, data, { op = "eat", slot = 0 })
    PDH:operate(ctx.player, data, { op = "eat", slot = 9 })
    assert.equals(2, #ctx.replies)
    assert.same({ ok = false, reason = "bad-slot" }, ctx.replies[1].result)
    assert.same({ ok = false, reason = "bad-slot" }, ctx.replies[2].result)
  end)

  it("属性道具成长失败仍同步成长镜像", function()
    PDH.Vitals = {
      can_eat = function() return true end,
      sync_growth = function() ctx.growth_synced = ctx.growth_synced + 1 end,
    }
    PDH.runtime = { apply_player_growth = function() error("boom") end }
    local data = fake_data({ itemId = "potionA", count = 1 })
    PDH:operate(ctx.player, data, { op = "eat", slot = 1 })
    assert.equals(1, #ctx.replies)
    assert.is_true(ctx.replies[1].result.ok)
    assert.equals("potion", ctx.replies[1].result.action)
    assert.equals(1, ctx.synced)
    assert.equals(1, ctx.growth_synced)
    assert.equals(1, data.extra.growth.potions.potionA)
    assert.is_nil(data.data.containers.bar[1])
    assert.equals(0, #ctx.eaten)
  end)

  it("普通食物结算饥饿并带熟度", function()
    PDH.Vitals = {
      can_eat = function() return true end,
      eat = function(_, player, item_id, cooked)
        ctx.eaten[#ctx.eaten + 1] = { player = player, itemId = item_id, cooked = cooked }
      end,
    }
    PDH:operate(ctx.player, fake_data({ itemId = "fishA", count = 2 }), { op = "eat", slot = 1 })
    assert.equals(1, #ctx.eaten)
    assert.equals("fishA", ctx.eaten[1].itemId)
    assert.equals(60, ctx.eaten[1].cooked)
    assert.equals(1, ctx.synced)
  end)

  it("道具栏事件按动作分派，非表负载与世界动作安全返回", function()
    local callbacks, operated = {}, {}
    _G.REUtil = {
      get_re = function(_, name)
        return {
          OnServerEvent = { Connect = function(_, fn) callbacks[name] = fn end },
          FireClient = function() end,
        }
      end,
      check_recd = function() return false end,
    }
    PDH.operate = function(_, player, data, payload)
      operated[#operated + 1] = { player = player, data = data, payload = payload }
    end
    local data = fake_data({ itemId = "fishA", count = 1 })
    PDH.get_data_inst = function() return data end
    PDH:start()
    local on_action = callbacks.ItemBarAction
    assert.is_not_nil(on_action)
    assert.is_not_nil(callbacks.RequestItemBar)
    on_action(ctx.player, "not-a-table")
    assert.equals(0, #operated)
    on_action(ctx.player, { action = "Operate", op = "eat", slot = 1 })
    assert.equals(1, #operated)
    assert.same({ action = "Operate", op = "eat", slot = 1 }, operated[1].payload)
    on_action(ctx.player, { action = "Pickup", slot = 1 })
    on_action(nil, { action = "Drop", slot = 1 })
    assert.equals(1, #operated)
  end)
end)
