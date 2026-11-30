local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local InteractionPoints = require("server.host.interaction_points")
local PlayerBehaviorKit = require("server.gameplay.player_behavior_kit")

local PlayerFisherman = {}
local FishermanBehavior = {}
local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar

local function selected_entry(data)
  local items = data.data.containers[ITEM_BAR]
  local slot = data.data.selected_slot
  local entry = slot and items[slot]
  if entry and entry.count > 0 then return slot, entry end
  return nil
end

local function fisherman_point(shared, npc)
  local point = {}
  for key, value in pairs(shared) do point[key] = value end
  point.ZoneId, point.AnchorNames = npc.ZoneId, npc.AnchorNames
  point.ModelName = npc.ModelName
  point.Exchange, point.Chain = npc.Exchange, npc.Chain
  return point
end

local function resolve_fisherman(player)
  local shared = GameCfg.Interact.Fisherman
  for _, npc in ipairs(GameCfg.Interact.Fishermen) do
    local anchor = InteractionPoints:in_range(player, {
      AnchorNames = npc.AnchorNames,
      Radius = shared.Radius,
      Slack = shared.Slack,
    })
    if anchor then return fisherman_point(shared, npc), anchor end
  end
  return nil, nil
end

--- 卖出条目归类：鱼表里登记过的算鱼，其余算道具。
local function entry_category(item_id)
  if GameCfg.Fish[item_id] then return "fish" end
  return "item"
end

local function saleable(data, point)
  local slot, entry = selected_entry(data)
  if entry then
    local rate = GameCfg.Items.cook_rate(entry)
    local price = GameCfg.Items.sale_price(entry.itemId, entry.mult, rate)
    if price then
      return price, function(d) d.containers[ITEM_BAR][slot] = nil end,
          entry.itemId, entry_category(entry.itemId)
    end
  end
  local bait_id = data.data.selected_bait
  local price = bait_id and point.BaitPrice[bait_id]
  local count = bait_id and data.data.Bait[bait_id]
  if price and type(count) == "number" and count >= 1 then
    return price, function(d) d.Bait[bait_id] = d.Bait[bait_id] - 1 end, bait_id, "bait"
  end
  return nil
end

local function item_count(data, item_id)
  return data.data.Bait[item_id] or data:item_count(item_id)
end

local function exchangeable(data, point)
  local slot, entry = selected_entry(data)
  local product = entry and GameCfg.Items.cook_rate(entry) == nil
      and point.Exchange and point.Exchange[entry.itemId]
  if not product then return nil end
  return { slot = slot, tokenId = entry.itemId, product = product }
end

local function product_of(product)
  if type(product) ~= "string" then return nil end
  local achievement = product:match("^achievement%.(.+)$")
  if achievement then return { achievement = achievement } end
  return { itemId = product }
end

--- 槽位里还留着那枚信物吗：数量与物品 id 都要对上。
local function token_kept(items, exchange)
  local kept = items[exchange.slot]
  if not kept or kept.count <= 0 or kept.itemId ~= exchange.tokenId then return nil end
  return kept
end

--- 成就产物是否已经领过。
local function achievement_owned(target, product)
  if product.achievement == nil then return false end
  local owned = target.extra.achievements
  if owned == nil then return false end
  if owned[product.achievement] then return true end
  return false
end

--- 发放产物：成就制只记成就；物品制要背包放得下，放不下就把信物放回去。
local function grant_product(target, items, exchange, kept, product)
  items[exchange.slot] = nil
  if product.achievement then
    target.extra.achievements = target.extra.achievements or {}
    target.extra.achievements[product.achievement] = true
    return true
  end
  if target:can_grant(product.itemId, 1) and target:grant_item(product.itemId, 1) then return true end
  items[exchange.slot] = kept
  return false, "full"
end

local function deliver(target, exchange, product)
  local items = target.data.containers[ITEM_BAR]
  local kept = token_kept(items, exchange)
  if kept == nil then return false, "nothing" end
  if achievement_owned(target, product) then return false, "already-completed" end
  local granted, failure = grant_product(target, items, exchange, kept, product)
  if not granted then return false, failure end
  if target.data.selected_slot == exchange.slot then target.data.selected_slot = nil end
  return true
end

local cached_fisherman_world = nil
local cached_fisherman_models = {}

--- 查找并按当前 World 缓存非静态钓鱼佬外观单位，避免每次喂食全树遍历。
local function resolve_fisherman_model(world, model_name)
  if cached_fisherman_world ~= world then
    cached_fisherman_world = world
    cached_fisherman_models = {}
  end
  local cached = cached_fisherman_models[model_name] ---@cast cached any
  if cached ~= nil then
    local ok_d, destroyed = pcall(function() return cached.Destroyed end)
    if ok_d and not destroyed then return cached end
    cached_fisherman_models[model_name] = nil
  end
  local ok_find, unit = pcall(world.FindFirstChild, world, model_name, true)
  if not ok_find then
    print("[PlayerFisherman] 查找钓鱼佬模型失败", model_name, tostring(unit))
    return nil
  end
  if unit ~= nil then cached_fisherman_models[model_name] = unit end
  return unit
end

--- 吃动作播放：只在非静态的钓鱼佬外观上播放（#407 / #410）。
--- 锚点标记已开启静态优化，游戏内不再创建完整 Unit，不能拿锚点当动画宿主；
--- 仅日志兜底，不读 mount 的 upvalue（拆分前 mount 体内的 play_eat）。
--- 取 World 服务；拿不到或形状不对时返回 nil（已在里面打过日志）。
local function eat_world(point)
  local ok_world, world = pcall(function() return game and game:GetService("World") or nil end)
  if not ok_world then
    print("[PlayerFisherman] 获取 World 服务失败", point.ModelName, tostring(world))
    return nil
  end
  if not world or type(world.FindFirstChild) ~= "function" then return nil end
  return world
end

--- 在世界里找到钓鱼佬外观单位并播吃动作；读不到 PlayAnimation 只打日志。
local function play_eat_unit(world, point)
  local unit = resolve_fisherman_model(world, point.ModelName)
  if not unit then return end
  local ok_read, play = pcall(function() return unit.PlayAnimation end)
  if not ok_read then
    print("[PlayerFisherman] 读取 PlayAnimation 失败", point.ModelName, tostring(play))
    return
  end
  if type(play) ~= "function" then return end
  local ok, err = pcall(play, unit, point.EatAnimation)
  if not ok then print("[PlayerFisherman] 吃动作播放失败", point.ModelName, tostring(err)) end
end

local function play_eat(point)
  if not point.EatAnimation or not point.ModelName then return end
  local world = eat_world(point)
  if world == nil then return end
  play_eat_unit(world, point)
end

-- ===== 渔夫交互：拆分前 PlayerFisherman.mount 体内的闭包 =====
-- FishermanBehavior 是交互实例的方法表，方法名、参数顺序与返回值与拆分前的闭包一致；
-- 拆分前从 mount 的 upvalue 读取的依赖统一放进 fisherman.fisherman_env。

--- 结果下发（拆分前 mount 体内的 reply）：失败打印带模块标签，逻辑见 EngineRead.client_sender。
FishermanBehavior.reply = EngineRead.client_reply("fisherman_env", {
  tag = "PlayerFisherman", channel = "InteractResult", context = "PlayerFisherman.reply", field = "action",
})

--- 解析幂等请求（拆分前 mount 体内的 resolve）：重放命中时回放结果，逻辑见 PlayerBehaviorKit.resolve_fn。
FishermanBehavior.resolve = PlayerBehaviorKit.resolve_fn(FishermanBehavior, {
  env_field = "fisherman_env", kind = "interact:fisherman",
})

--- 信物兑换（拆分前 mount 体内的 exchange）。
--- 兑换草稿：槽位里还是那枚信物才继续，扣掉信物再发产物。
local function exchange_draft(draft, request, product)
  local entry = draft.data.containers[ITEM_BAR][request.slot]
  if not entry or entry.itemId ~= request.tokenId then return nil, "nothing" end
  local before_token = item_count(draft, request.tokenId)
  local before_product = item_count(draft, request.product)
  local changed, failure = deliver(draft, request, product)
  if not changed then return nil, failure end
  local result = {
    ok = true, action = "Feed", exchange = { from = request.tokenId, to = request.product },
    coinBefore = draft.data.FishCoin, coinAfter = draft.data.FishCoin,
    tokenBefore = before_token, tokenAfter = item_count(draft, request.tokenId),
    itemBefore = before_product, itemAfter = item_count(draft, request.product),
  }
  if product.achievement then result.achievement = product.achievement end
  return result
end

--- 兑换提交回调：暂停与回滚在 execute 之前就处理完了，这里只下发、同步与播动作。
local function exchange_committed(self, env, data, operation, point, written, result)
  if env.cleaned then return end
  if not written then self:reply({ ok = false, reason = result }) return end
  result.operation = operation
  SpokeRuntime.batch(function() env.tree:sync_from_data(data) end)
  self:reply(result)
  play_eat(point)
end

function FishermanBehavior.exchange(self, operation, point, request)
  local env = self.fisherman_env
  local player, data, save = env.player, env.data, env.save
  local product = product_of(request.product)
  if not product then return false end
  if save:is_paused(player.UserId) then
    self:reply({ ok = false, reason = "临时本局暂停信物兑换，请先保存到存档" })
    return false
  end
  local accepted = save:execute(player, data, operation, function(draft)
    return exchange_draft(draft, request, product)
  end, function(written, result)
    exchange_committed(self, env, data, operation, point, written, result)
  end)
  if accepted ~= true then return false end
  return true
end

--- 卖鱼与吃鱼（拆分前 mount 体内的 feed）。
--- 喂食草稿：卖掉选中的鱼或饵料加币，需要时顺手记一条任务事实。
local function feed_draft(draft, point, operation, opts)
  local earned, consume, item_id, category = saleable(draft, point)
  if not earned then return nil, "nothing" end
  local before_coin, before_item = draft.data.FishCoin, item_count(draft, item_id)
  if not draft:add_coin(earned, consume, "feed") then return nil, "nothing" end
  if opts.quest and opts.quest.record_fact then
    opts.quest:record_fact(draft, "Feed", {
      itemId = item_id, category = category, eventId = operation.id,
    })
  end
  return {
    ok = true, action = "Feed", coins = earned, itemId = item_id, category = category,
    coinBefore = before_coin, coinAfter = draft.data.FishCoin,
    itemBefore = before_item, itemAfter = item_count(draft, item_id),
  }
end

--- 喂食后的任务钩子：老接口在提交后刷新，新接口收通知。
local function feed_quest_after(opts, player, data, operation, result)
  local quest = opts.quest
  if quest == nil then return end
  if quest.record_fact then
    if quest.refresh_committed then quest:refresh_committed(player, data) end
    return
  end
  if quest.notify then
    quest:notify("Feed", player, {
      itemId = result.itemId, category = result.category, eventId = operation.id,
    })
  end
end

--- 喂食提交回调：下发结果、同步快照、播吃动作，最后补任务钩子。
local function feed_committed(self, env, data, opts, operation, point, written, result)
  if env.cleaned then return end
  if not written then self:reply({ ok = false, reason = result }) return end
  result.operation = operation
  SpokeRuntime.batch(function() env.tree:sync_from_data(data) end)
  self:reply(result)
  play_eat(point)
  feed_quest_after(opts, env.player, data, operation, result)
end

function FishermanBehavior.feed(self, operation, point)
  local env = self.fisherman_env
  local player, data, save, opts = env.player, env.data, env.save, env.opts
  local selected_slot, selected_bait = data.data.selected_slot, data.data.selected_bait
  local accepted = save:execute(player, data, operation, function(draft)
    draft.data.selected_slot, draft.data.selected_bait = selected_slot, selected_bait
    return feed_draft(draft, point, operation, opts)
  end, function(written, result)
    feed_committed(self, env, data, opts, operation, point, written, result)
  end)
  if accepted ~= true then return false end
  return true
end

--- 动作处理（拆分前 mount 体内的 handle）。
--- 载荷形状：已清理、非本人、非渔夫喂食交互一律不动手。
local function handle_payload_ok(env, actor, payload)
  if env.cleaned or actor ~= env.player or type(payload) ~= "table" then return false end
  if payload.target ~= "fisherman" or payload.action ~= "Feed" then return false end
  return true
end

--- 序号形状：点调用必须是 1..2^31-1 的整数；operation 请求不校验序号。
local function handle_seq_ok(payload)
  if payload.operation ~= nil then return true end
  local seq = payload.seq
  if type(seq) ~= "number" or seq ~= math.floor(seq) or seq < 1 or seq > 2147483647 then return false end
  return true
end

--- 幂等号登记：operation 请求不占号，重放与倒序的序号直接丢。
local function claim_seq(env, payload)
  if payload.operation ~= nil then return true end
  if payload.seq <= env.last_seq then return false end
  env.last_seq = payload.seq
  return true
end

function FishermanBehavior.handle(self, actor, payload)
  local env = self.fisherman_env
  local player, data = env.player, env.data
  if not handle_payload_ok(env, actor, payload) then return false end
  if not handle_seq_ok(payload) then return false end
  local operation, replayed = self:resolve(payload)
  if not operation then return replayed == true end
  if not claim_seq(env, payload) then return false end
  local point = resolve_fisherman(player)
  if not point then return false end
  local request = exchangeable(data, point)
  if request then return self:exchange(operation, point, request) end
  return self:feed(operation, point)
end

--- 装配渔夫交互实例：状态与依赖集中在 fisherman_env，方法由 FishermanBehavior 提供。
--- 对外仍是 handle(actor, payload)（点调用）：订阅与导出共用同一个入口函数。
PlayerFisherman.mount = PlayerBehaviorKit.mounter({
  env_field = "fisherman_env", behavior = FishermanBehavior, action_key = "interact",
})

return PlayerFisherman
