local GameCfg = require("common.rules.game_cfg")
local DeepCopy = require("common.rules.deep_copy")
local Eligibility = require("common.rules.lottery_eligibility")
local Draw = require("common.rules.lottery_draw")
local Protocol = require("common.rules.protocol")
local RemoteSend = require("server.host.remote_send")

local PlayerLottery = {}
local LotteryBehavior = {}
local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar

--- 槽位号必须是道具栏容量内的整数。
local function slot_valid(target, slot)
  if type(slot) ~= "number" or slot ~= math.floor(slot) then return false end
  return slot >= 1 and slot <= target:item_bar_capacity()
end

--- 格子可否抽：必须存在且数量为正。
local function drawable_entry(items, slot)
  local entry = items[slot]
  if not entry or entry.count <= 0 then return nil end
  return entry
end

--- 售价：取不到或低于 1 金币都算不可抽。
local function entry_price(entry)
  local price = GameCfg.Items.sale_price(entry.itemId, entry.mult)
  if not price or price < 1 then return nil end
  return price
end

--- 抽奖前校验：格子、资格、售价、摇轴；失败时带回执原因。
local function settle_inputs(target, slot, random)
  local items = target.data.containers[ITEM_BAR]
  local entry = drawable_entry(items, slot)
  if not entry then return nil, "slot" end
  local eligible, reason = Eligibility.check(entry)
  if not eligible then return nil, reason end
  local price = entry_price(entry)
  if not price then return nil, "bad-item" end
  local axes = Draw.roll_axes(random)
  if not axes then return nil, "roll" end
  return { items = items, slot = slot, entry = entry, price = price, axes = axes, random = random }
end

--- 物品定义名兜底：定义缺失或没有名字时退回 id（对外文案口径不变）。
local function def_name(definition, fallback)
  if type(definition) ~= "table" then return fallback end
  return definition.Name or fallback
end

--- 回执骨架。
local function settle_result(target, context, outcome)
  local entry = context.entry
  return {
    ok = true, action = "Draw", slot = context.slot, itemId = entry.itemId,
    itemName = def_name(GameCfg.Items.Definitions[entry.itemId], entry.itemId),
    betValue = context.price, axes = context.axes, outcome = outcome.outcome,
    coinBefore = target.data.FishCoin,
  }
end

--- 对子：按图案倍率发金币。
local function settle_pair(target, result, outcome, price)
  local pattern = GameCfg.Lottery.Patterns[outcome.pattern]
  local coins = price * pattern.pairMultiplier
  target:add_coin(coins, nil, "lottery:pair")
  result.coins, result.multiplier, result.patternName = coins, pattern.pairMultiplier, pattern.name
end

--- 三条：按图案发奖；武器可选型摇号失败时还原格子并判 roll 失败。
local function settle_triple(target, context, result, outcome)
  local pattern = GameCfg.Lottery.Patterns[outcome.pattern]
  local reward = pattern.tripleReward
  if reward.kind == "weaponChoice" then
    local itemId = Draw.choose_weapon(pattern, context.random)
    if not itemId then
      context.items[context.slot] = context.entry
      return false
    end
    target:grant_weapon(itemId, 1)
    result.prize = {
      kind = "weapon", itemId = itemId,
      name = def_name(GameCfg.Items.Definitions[itemId], itemId),
    }
  else
    context.items[context.slot] = { itemId = reward.itemKey, count = 1, containerId = ITEM_BAR }
    result.prize = { kind = "item", itemId = reward.itemKey, name = reward.itemName }
  end
  result.patternName = pattern.name
  return true
end

local function settle(target, slot, random)
  if not slot_valid(target, slot) then return nil, "slot" end
  local context, reason = settle_inputs(target, slot, random)
  if not context then return nil, reason end
  local outcome = Draw.evaluate(context.axes)
  local result = settle_result(target, context, outcome)
  context.items[slot] = nil
  if outcome.outcome == "pair" then
    settle_pair(target, result, outcome, context.price)
  elseif outcome.outcome == "triple" then
    if not settle_triple(target, context, result, outcome) then return nil, "roll" end
  end
  result.coinAfter = target.data.FishCoin
  return result
end

-- ===== 抽奖动作：拆分前 PlayerLottery.mount 体内的闭包 =====
-- LotteryBehavior 是抽奖实例的方法表，方法名、参数顺序与返回值与拆分前的闭包一致；
-- 拆分前从 mount 的 upvalue 读取的依赖统一放进 lottery.lottery_env。

--- 结果下发（拆分前 mount 体内的 reply）。
--- 结果下发：已销毁直接拒绝，失败打印并返回 ok, reason（生成器见 RemoteSend.client_reply）。
--- 抽奖环境的销毁态直接挂在 env.disposed 上（与盲盒/平台商店的 lifecycle 不同）。
LotteryBehavior.reply = RemoteSend.client_reply("lottery_env", {
  tag = "PlayerLottery", channel = Protocol.S2C.LotteryResult, context = "PlayerLottery.reply", field = "action",
  returns = "status", disposed_on = "env",
})

--- 事务回写（拆分前 mount 体内的 sync_tree）。
function LotteryBehavior.sync_tree(self)
  local env = self.lottery_env
  if not env.disposed then env.tree:apply_save_snapshot(env.data) end
end

--- 幂等执行包裹（拆分前 mount 体内的 execute）。
function LotteryBehavior.execute(self, operation, transform, done)
  local env = self.lottery_env
  local save = env.save
  if not operation or not save then return false end
  if env.tree and type(env.tree.execute_tx) == "function" then
    return env.tree:execute_tx(save, operation, transform, function(written, result)
      if written then
        result.operation = operation
      end
      done(written, result, operation)
    end)
  end
  return save:execute(env.player, env.data, operation, transform, function(written, result)
    if written then
      result.operation = operation
      self:sync_tree()
    end
    done(written, result, operation)
  end)
end

--- 解析幂等请求（拆分前 mount 体内的 resolve）。
function LotteryBehavior.resolve(self, payload)
  local env = self.lottery_env
  local requestId = payload.operation
  if requestId ~= nil and type(requestId) ~= "table" then return nil, false end
  if requestId == nil then requestId = payload.seq end
  local operation, mode = env.save:resolve_request(env.player, env.data, "lottery", requestId)
  if not operation then return nil, false end
  if mode ~= "replay" then return operation end
  local accepted = self:execute(operation, function() return nil, "expired" end, function(ok, result)
    if ok then self:reply(result) end
  end)
  return nil, accepted
end

--- 恢复上一局已落账的抽奖结果（拆分前 mount 体内的 push_recovered）。
function LotteryBehavior.push_recovered(self)
  local env = self.lottery_env
  local data = env.data
  local meta = data and data.save_meta
  local operations = meta and meta.operations
  local last = operations and operations[#operations]
  if not last or last.kind ~= "lottery" or last.sequence ~= meta.sequence
    or type(last.result) ~= "table" or not last.result.ok then
    return
  end
  local result = DeepCopy.copy(last.result)
  result.recovered = true
  result.operation = { id = last.id, sequence = last.sequence, kind = last.kind, request_key = last.request_key }
  self:reply(result)
end

--- 动作处理（拆分前 mount 体内的 on_action）。
--- 序号必须是 1..2^31-1 的整数。
local function valid_seq(seq)
  if type(seq) ~= "number" or seq ~= math.floor(seq) then return false end
  return seq >= 1 and seq <= 2147483647
end

--- 槽位号必须是整数。
local function valid_slot(slot)
  if type(slot) ~= "number" then return false end
  return slot == math.floor(slot)
end

--- 动作前置校验：销毁、非本玩家、非 Draw、序号非法都直接拒。
local function actor_ready(env, actor, payload)
  if env.disposed or actor ~= env.player then return false end
  if type(payload) ~= "table" or payload.action ~= "Draw" then return false end
  return payload.operation ~= nil or valid_seq(payload.seq)
end

--- 去重与槽位：序号过期或槽位非法都直接拒。
local function draw_request_ok(env, payload)
  local seq = payload.seq
  if env.last_seq ~= nil and seq ~= nil and seq <= env.last_seq then return false end
  return valid_slot(payload.slot)
end

--- 玩家是否在抽奖范围内。
local function player_in_range(env)
  local in_range = env.opts.in_range
  if type(in_range) ~= "function" then return false end
  if in_range(env.player) then return true end
  return false
end

--- 抽奖目标格：有货且通过资格校验；失败时带回执原因。
local function lottery_target(env, slot)
  local items = env.data.data.containers[ITEM_BAR]
  local entry = items[slot]
  if not entry or entry.count <= 0 then return nil, "slot" end
  local eligible, reason = Eligibility.check(entry)
  if not eligible then return nil, reason end
  return entry
end

function LotteryBehavior.on_action(self, actor, payload)
  local env = self.lottery_env
  if not actor_ready(env, actor, payload) then return false end
  if not env.save then return false end
  local operation, replayed = self:resolve(payload)
  if not operation then return replayed end
  if not draw_request_ok(env, payload) then return false end
  env.last_seq = payload.seq

  if not player_in_range(env) then
    self:reply({ ok = false, reason = "range" })
    return false
  end
  local entry, reason = lottery_target(env, payload.slot)
  if not entry then
    self:reply({ ok = false, reason = reason })
    return false
  end
  return self:execute(operation, function(draft)
    return settle(draft, payload.slot, env.random)
  end, function(written, result)
    if not written then self:reply({ ok = false, reason = result }) return end
    self:reply(result)
  end)
end

--- 装配抽奖实例：状态与依赖集中在 lottery_env，方法由 LotteryBehavior 提供。
--- 对外仍是 handle(actor, payload) 与 push_state()（点调用）：订阅、首推与导出共用同一入口函数。
function PlayerLottery.mount(scope, tree, opts)
  opts = type(opts) == "table" and opts or {}
  ---@type table<string, any>
  local lottery = {
    lottery_env = {
      player = tree.player,
      data = tree.data,
      save = opts.save,
      remote = opts.remote,
      random = opts.random or math.random,
      tree = tree,
      opts = opts,
      disposed = false,
      last_seq = nil,
    },
  }
  for name, method in pairs(LotteryBehavior) do
    lottery[name] = method
  end
  local function handle_action(actor, payload)
    return lottery:on_action(actor, payload)
  end
  local function push_state()
    return lottery:push_recovered()
  end
  if tree.actions and tree.actions.lottery then
    scope:subscribe(tree.actions.lottery, function(event)
      event.result = handle_action(tree.player, event.payload)
    end)
    scope:subscribe(tree.actions.lottery_state, function(event)
      push_state()
      event.result = true
    end)
  end
  scope:on_cleanup(function() lottery.lottery_env.disposed = true end)
  push_state()
  return { handle = handle_action, push_state = push_state }
end

return PlayerLottery
