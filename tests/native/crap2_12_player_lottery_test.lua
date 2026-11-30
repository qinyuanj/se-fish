-- CRAP 切片 12 第二腿：server/gameplay/player_lottery.lua 拆分后的边界行为测试。
-- 失败方式清单（每条都是拆分前后必须一致的行为契约）：
--   1. 已销毁、非本玩家、非 Draw、序号非法（0 / 负数 / 小数 / 字符串 / NaN / 超上限）仍进结算 →
--      重放请求或错玩家抽奖能扣掉别人的鱼；
--   2. 幂等号不是表（字符串）仍往下走 → resolve_request 拿到非法请求键；
--   3. 序号不比上次大也放行 → 同一请求重复结算、扣两次鱼；
--   4. 玩家不在抽奖范围内仍往下走 → 隔着半张地图也能抽奖；
--   5. 格子越界、空格、数量为 0、非极品食物、已烹饪、定义缺失仍结算 → 抽掉不该抽的东西；
--   6. 摇轴失败（random 返回非法值）仍然扣格子 → 鱼没了但没有结果；
--   7. 三条的武器可选型摇号失败时不还原格子 → 鱼被吞且没有任何奖励；
--   8. 对子 / 三条的发放结果与回执字段（金币、倍率、图案名、奖励）错位；
--   9. 幂等重放（mode = replay）不回放上次结果。

local GameCfg = require("common.game_cfg")
local PlayerLottery = require("server.gameplay.player_lottery")

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar

-- 图案表权重 22 / 20 / 18 / 16 / 14 / 5 / 5，累加上界即摇到该图案的骰值。
local function roll_of(pattern_number)
  local cursor = 0
  for _, pattern in ipairs(GameCfg.Lottery.Patterns) do
    cursor = cursor + pattern.weight
    if pattern.number == pattern_number then return cursor end
  end
  error("配置里没有图案 " .. tostring(pattern_number))
end

-- 按顺序返回给定骰值的 random：roll_axes 连取三次，武器可选型再取一次。
local function rng(values)
  local index = 0
  return function()
    index = index + 1
    return values[index]
  end
end

-- 存档句柄替身：execute 的 transform 返回单值（成功结果）或 nil, 原因，与真实存档层一致。
local function case(opts)
  opts = opts or {}
  local sent = {}
  local remote = {
    get_re = function()
      return {
        FireClient = function(_, player, payload)
          sent[#sent + 1] = { player = player, payload = payload }
        end,
      }
    end,
  }
  local items = opts.items or {}
  local data = {
    data = { containers = { [ITEM_BAR] = items }, FishCoin = opts.coin or 0 },
    weapons = {},
  }
  function data.ItemBarCapacity() return opts.capacity or 24 end
  function data.AddCoin(self, coins) self.data.FishCoin = self.data.FishCoin + coins end
  function data.GrantWeapon(self, item_id, count)
    self.weapons[item_id] = (self.weapons[item_id] or 0) + count
  end

  local syncs = 0
  local tree = {
    player = opts.player or { UserId = 9001 },
    data = data,
    sync_from_data = function() syncs = syncs + 1 end,
  }
  local executed = {}
  local save = {
    resolve_request = function(_, _, _, kind, request_id)
      if opts.resolve == false then return nil, "invalid" end
      return { id = "op-" .. tostring(request_id), kind = kind }, opts.mode or "new"
    end,
    execute = function(_, _, _, operation, transform, done)
      executed[#executed + 1] = operation
      if opts.mode == "replay" then
        done(true, opts.replay_result, operation)
        return true
      end
      local value, reason = transform(opts.draft or data)
      if value then
        done(true, value, operation)
      else
        done(false, reason, operation)
      end
      return true
    end,
  }
  local save_api = save
  if opts.save == "none" then save_api = nil end

  local cleanups = {}
  local scope = { on_cleanup = function(_, fn) cleanups[#cleanups + 1] = fn end }
  local instance = PlayerLottery.mount(scope, tree, {
    save = save_api,
    remote = remote,
    random = opts.random,
    in_range = opts.in_range,
  })
  return {
    instance = instance,
    data = data,
    items = items,
    sent = sent,
    executed = executed,
    syncs = function() return syncs end,
    dispose = function()
      for _, fn in ipairs(cleanups) do fn() end
    end,
    player = tree.player,
  }
end

local function entry(item_id, extra)
  local value = { itemId = item_id, count = 1 }
  for key, item in pairs(extra or {}) do value[key] = item end
  return value
end

local function reasons(ctx)
  local out = {}
  for _, record in ipairs(ctx.sent) do
    out[#out + 1] = record.payload and record.payload.reason or tostring(record.payload)
  end
  return out
end

describe("player_lottery 拆分后的边界行为（切片 12）", function()
  it("前置校验：销毁 / 非本玩家 / 非 Draw / 序号非法 / 幂等号非表 都直接拒绝且不下发回执", function()
    local ctx = case({ items = { [1] = entry("item11") } })
    local other = { UserId = 1 }
    local bad = {
      { payload = nil },
      { payload = "Draw" },
      { payload = { action = "Query", seq = 1, slot = 1 } },
      { payload = { action = "Draw", seq = 0, slot = 1 } },
      { payload = { action = "Draw", seq = -1, slot = 1 } },
      { payload = { action = "Draw", seq = 1.5, slot = 1 } },
      { payload = { action = "Draw", seq = "3", slot = 1 } },
      { payload = { action = "Draw", seq = 0 / 0, slot = 1 } },
      { payload = { action = "Draw", seq = 2147483648, slot = 1 } },
      { payload = { action = "Draw", operation = "op-1", seq = 1, slot = 1 } },
      { payload = { action = "Draw", seq = 1, slot = 1 }, actor = other },
    }
    for i, item in ipairs(bad) do
      assert.is_false(ctx.instance.handle(item.actor or ctx.player, item.payload), "第 " .. i .. " 条非法请求被放行")
    end
    assert.equals(0, #ctx.executed)
    assert.equals(0, #ctx.sent)

    -- 销毁之后同一个实例不再处理任何动作
    ctx.dispose()
    assert.is_false(ctx.instance.handle(ctx.player, { action = "Draw", seq = 1, slot = 1 }))
    assert.equals(0, #ctx.sent)
  end)

  it("缺少存档句柄或幂等请求解析失败时既不结算也不回执", function()
    local no_save = case({ items = { [1] = entry("item11") }, save = "none" })
    assert.is_false(no_save.instance.handle(no_save.player, { action = "Draw", seq = 1, slot = 1 }))
    assert.equals(0, #no_save.executed)
    assert.equals(0, #no_save.sent)

    local invalid = case({ items = { [1] = entry("item11") }, resolve = false })
    assert.is_false(invalid.instance.handle(invalid.player, { action = "Draw", seq = 1, slot = 1 }))
    assert.equals(0, #invalid.executed)
    assert.equals(0, #invalid.sent)
  end)

  it("重复序号不再结算，回执只发一次", function()
    local ctx = case({
      items = { [1] = entry("item11") },
      random = rng({ roll_of(1), roll_of(1), roll_of(2) }),
      in_range = function() return true end,
    })
    local payload = { action = "Draw", seq = 5, slot = 1 }
    assert.is_true(ctx.instance.handle(ctx.player, payload))
    assert.equals(1, #ctx.executed)
    assert.equals(1, #ctx.sent)

    assert.is_false(ctx.instance.handle(ctx.player, payload))
    assert.equals(1, #ctx.executed)
    assert.equals(1, #ctx.sent)

    -- 更小的序号同样被拒
    assert.is_false(ctx.instance.handle(ctx.player, { action = "Draw", seq = 4, slot = 1 }))
    assert.equals(1, #ctx.executed)
  end)

  it("槽位非整数直接拒绝，槽位越界与空格回 slot 原因", function()
    local ctx = case({
      items = { [1] = entry("item11"), [2] = entry("item11", { count = 0 }) },
      capacity = 4,
      random = rng({ roll_of(1), roll_of(1), roll_of(2) }),
      in_range = function() return true end,
    })
    for i, slot in ipairs({ 1.5, "1" }) do
      assert.is_false(ctx.instance.handle(ctx.player, { action = "Draw", seq = i, slot = slot }), "槽位 " .. tostring(slot) .. " 被放行")
    end
    assert.is_false(ctx.instance.handle(ctx.player, { action = "Draw", seq = 3 }))
    assert.equals(0, #ctx.sent)

    -- 目标格校验在存档层之外：越界、空格、数量为 0 都直接回 slot 原因，不进结算
    for i, slot in ipairs({ 0, 2, 9 }) do
      assert.is_false(ctx.instance.handle(ctx.player, { action = "Draw", seq = 10 + i, slot = slot }))
    end
    assert.same({ "slot", "slot", "slot" }, reasons(ctx))
    assert.equals(0, #ctx.executed)
    assert.equals(0, ctx.syncs())
  end)

  it("资格与售价不通过时带回执原因，且不动格子", function()
    local ctx = case({
      items = {
        [1] = entry("item152"),                 -- 武器，不是极品食物
        [2] = entry("item11", { count = 2 }),  -- 数量不是 1
        [3] = entry("noSuchItem"),             -- 定义缺失
        [4] = entry("item11", { cooked = 30 }),-- 已烹饪
      },
      random = rng({ roll_of(1), roll_of(1), roll_of(2) }),
      in_range = function() return true end,
    })
    local expected = { "not-premium", "malformed", "bad-item", "cooked" }
    for i, reason in ipairs(expected) do
      assert.is_false(ctx.instance.handle(ctx.player, { action = "Draw", seq = i, slot = i }))
      assert.equals(reason, ctx.sent[i].payload.reason)
    end
    assert.equals(1, ctx.items[1].count)
    assert.equals(2, ctx.items[2].count)
    assert.equals(30, ctx.items[4].cooked)
    assert.equals(0, #ctx.executed)
    assert.equals(0, ctx.syncs())
  end)

  it("玩家不在范围内时不结算也不扣格子", function()
    local absent = case({ items = { [1] = entry("item11") } })
    assert.is_false(absent.instance.handle(absent.player, { action = "Draw", seq = 1, slot = 1 }))
    assert.equals("range", absent.sent[1].payload.reason)

    local outside = case({ items = { [1] = entry("item11") }, in_range = function() return false end })
    assert.is_false(outside.instance.handle(outside.player, { action = "Draw", seq = 1, slot = 1 }))
    assert.equals("range", outside.sent[1].payload.reason)
    assert.equals(0, #outside.executed)
    assert.equals("item11", outside.items[1].itemId)
  end)

  it("摇轴失败判 roll 失败：鱼留在格子里，回执 ok = false", function()
    local ctx = case({
      items = { [1] = entry("item11") },
      random = rng({ 0 }),
      in_range = function() return true end,
    })
    assert.is_true(ctx.instance.handle(ctx.player, { action = "Draw", seq = 1, slot = 1 }))
    assert.equals("roll", ctx.sent[1].payload.reason)
    assert.is_false(ctx.sent[1].payload.ok)
    assert.equals("item11", ctx.items[1].itemId)
    assert.equals(0, ctx.syncs())
  end)

  it("对子按图案倍率发金币，回执字段与结算一致", function()
    local ctx = case({
      items = { [1] = entry("item11") },
      coin = 50,
      random = rng({ roll_of(1), roll_of(1), roll_of(2) }),
      in_range = function() return true end,
    })
    assert.is_true(ctx.instance.handle(ctx.player, { action = "Draw", seq = 1, slot = 1 }))
    local payload = ctx.sent[1].payload
    assert.is_true(payload.ok)
    assert.equals("Draw", payload.action)
    assert.equals(1, payload.slot)
    assert.equals("item11", payload.itemId)
    assert.equals("极品鲈鱼", payload.itemName)
    assert.equals(7, payload.betValue)
    assert.equals("pair", payload.outcome)
    assert.same({ 1, 1, 2 }, payload.axes)
    assert.equals(50, payload.coinBefore)
    assert.equals(64, payload.coinAfter)
    assert.equals(14, payload.coins)
    assert.equals(2, payload.multiplier)
    assert.equals("鳄雀鳝", payload.patternName)
    assert.is_nil(ctx.items[1])
    assert.equals(64, ctx.data.data.FishCoin)
    assert.is_not_nil(payload.operation)
    assert.equals(1, ctx.syncs())
  end)

  it("三条的武器可选型发武器，摇号失败要还原格子", function()
    local picked = case({
      items = { [1] = entry("item11") },
      random = rng({ roll_of(1), roll_of(1), roll_of(1), 1 }),
      in_range = function() return true end,
    })
    assert.is_true(picked.instance.handle(picked.player, { action = "Draw", seq = 1, slot = 1 }))
    local payload = picked.sent[1].payload
    assert.equals("triple", payload.outcome)
    assert.same({ kind = "weapon", itemId = "item152", name = "淬毒匕首" }, payload.prize)
    assert.equals(1, picked.data.weapons.item152)
    assert.is_nil(picked.items[1])

    local failed = case({
      items = { [1] = entry("item11") },
      random = rng({ roll_of(1), roll_of(1), roll_of(1), 0 }),
      in_range = function() return true end,
    })
    assert.is_true(failed.instance.handle(failed.player, { action = "Draw", seq = 1, slot = 1 }))
    assert.equals("roll", failed.sent[1].payload.reason)
    assert.equals("item11", failed.items[1].itemId)
    assert.is_nil(failed.data.weapons.item152)
    assert.equals(0, failed.syncs())
  end)

  it("三条的物品奖励直接替换格子内容", function()
    local ctx = case({
      items = { [1] = entry("item11") },
      random = rng({ roll_of(4), roll_of(4), roll_of(4) }),
      in_range = function() return true end,
    })
    assert.is_true(ctx.instance.handle(ctx.player, { action = "Draw", seq = 1, slot = 1 }))
    local payload = ctx.sent[1].payload
    assert.equals("triple", payload.outcome)
    assert.same({ kind = "item", itemId = "item167", name = "加速药水" }, payload.prize)
    assert.equals("item167", ctx.items[1].itemId)
    assert.equals(1, ctx.items[1].count)
    assert.equals(ITEM_BAR, ctx.items[1].containerId)
    assert.equals(0, ctx.data.data.FishCoin)
    assert.equals(1, ctx.syncs())
  end)

  it("幂等重放直接把上次结果回放给客户端", function()
    local replayed = { ok = true, action = "Draw", outcome = "pair", slot = 1, coins = 9 }
    local ctx = case({
      items = { [1] = entry("item11") },
      mode = "replay",
      replay_result = replayed,
      in_range = function() return true end,
    })
    assert.is_true(ctx.instance.handle(ctx.player, { action = "Draw", seq = 1, slot = 1 }))
    assert.equals(1, #ctx.sent)
    assert.same(replayed, ctx.sent[1].payload)
    -- 重放走记录里的结果，不会再跑一遍结算
    assert.equals(1, #ctx.executed)
    assert.equals("item11", ctx.items[1].itemId)
  end)
end)
