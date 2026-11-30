-- CRAP 2-14：server_runtime 的鱼快照、帧泵、修饰器清理、施法中止与特殊道具通道。
-- 目标函数都是文件私有（local function / RuntimeBehavior / RuntimeInternal），统一经
-- ServerRuntime.new(...) 装配出的 runtime 与注入回调触达，不给生产代码加测试专用分支。
local GameCfg = require("common.game_cfg")
local FishTree = require("server.gameplay.fish_tree")
local ServerRuntime = require("server.server_runtime")

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function()
        for i, h in ipairs(handlers) do
          if h == fn then table.remove(handlers, i) return end
        end
      end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

local function make_player(id, x, z)
  local controller = {
    Health = GameCfg.Vitals.MaxHealth, MaxHealth = GameCfg.Vitals.MaxHealth, WalkSpeed = 16,
    HealthChanged = signal(), Died = signal(), OnReborn = signal(),
  }
  function controller:TakeDamage(amount)
    self.Health = math.max(0, self.Health - amount)
    self.HealthChanged:Fire(self.Health)
    if self.Health <= 0 then self.Died:Fire() end
  end
  function controller:Reborn() self.Health = self.MaxHealth self.OnReborn:Fire() end
  local player = {
    UserId = id, Name = "玩家" .. tostring(id), attrs = {}, CharacterAdded = signal(),
    Character = { Controller = controller, Position = { x = x or 100, y = 0, z = z or 0 }, Size = { y = 2 } },
  }
  function player:SetAttribute(key, value) self.attrs[key] = value end
  function player:GetAttribute(key) return self.attrs[key] end
  return player
end

local function make_save(calls)
  local seq = 0
  return {
    update = function() calls.save_update = (calls.save_update or 0) + 1 end,
    resolve_request = function(_, player, _, kind, request_id)
      if type(request_id) ~= "number" then return nil end
      seq = seq + 1
      return { id = tostring(player.UserId) .. ":" .. seq, sequence = seq, kind = kind,
        request_key = kind .. ":" .. tostring(request_id) }, "new"
    end,
    execute = function(_, _, _, _, transform, done)
      local ok, result, reason = pcall(transform)
      if not ok or type(result) ~= "table" then done(false, ok and reason or tostring(result))
      else done(true, result) end
      return true
    end,
  }
end

local function boot(options)
  options = options or {}
  local ctx = { players = {}, data = {}, printed = {}, events = {}, calls = {} }
  local function event(name)
    ctx.events[name] = ctx.events[name] or {
      clients = {},
      FireClient = function(self, player, payload)
        self.clients[#self.clients + 1] = { player = player, value = payload }
      end,
      FireAllClients = function(self, payload)
        self.clients[#self.clients + 1] = { player = "all", value = payload }
      end,
    }
    return ctx.events[name]
  end
  ctx.event = event
  local re = {
    get_re = function(_, name)
      if ctx.fail_channel == name then return nil, "no-channel" end
      return event(name)
    end,
    check_recd = function() return false end,
  }
  local player = make_player(options.id or 1, 100, 0)
  ctx.player = player
  ctx.players[player.UserId] = player
  ctx.data[player.UserId] = {
    Player = player, inited = true, load_state = "ready",
    data = { FishCoin = 0, Zone = "shrimpPond", containers = {} },
    extra = {
      growth = { potions = {}, upgrades = {} },
      survival = { health = GameCfg.Vitals.MaxHealth, hunger = GameCfg.Vitals.MaxHunger },
    },
  }
  local special_bind = options.bind_special_item_action
  ctx.runtime = ServerRuntime.new({
    initial_now = options.initial_now or 100,
    remote = re,
    player_data = { get_data_inst = function(_, target) return ctx.data[target.UserId] end },
    save = make_save(ctx.calls),
    bait_spots = { Enabled = false },
    session_epoch = "session-crap214",
    logger = { error = function(_, message) ctx.printed[#ctx.printed + 1] = tostring(message) end },
    bind_special_item_action = special_bind and function(on_action, on_query)
      ctx.special_action, ctx.special_query = on_action, on_query
    end or nil,
  })
  ctx.runtime:start()
  ctx.runtime:mark_started()
  ctx.runtime:on_player_added(player)
  ctx.tree = ctx.runtime:on_save_ready(player, ctx.data[player.UserId])

  function ctx:env() return self.runtime.runtime_env end
  function ctx:fish_host() return self:env().fish_host end
  function ctx:put(fish) self:fish_host().Fish[fish.Id] = fish end
  function ctx:publish() return self.runtime:_publish_fish() end
  function ctx:last_payload()
    local clients = self.events.FishCombatState and self.events.FishCombatState.clients or {}
    local last = clients[#clients]
    return last and last.value or nil
  end
  function ctx:close()
    if self.runtime then self.runtime:shutdown() end
    self.runtime = nil
  end
  return ctx
end

local function fish(id, fish_id, state, extra)
  local value = { Id = id, fish_id = fish_id, State = state, mult = 1 }
  for key, item in pairs(extra or {}) do value[key] = item end
  return value
end

local function row_of(ctx, index)
  local payload = ctx:last_payload()
  assert.is_not_nil(payload, "未收到 FishCombatState 快照")
  local row = payload.list[index or 1]
  assert.is_not_nil(row, "快照缺少第 " .. tostring(index or 1) .. " 行")
  return row
end

-- 临时登记一只虚构鱼种，断言失败也能还原共享配置。
local function with_species(id, cfg, body)
  GameCfg.Fish[id] = cfg
  local ok, err = pcall(body)
  GameCfg.Fish[id] = nil
  if not ok then error(err, 0) end
end

describe("鱼快照：状态到相位的映射（CRAP 2-14）", function()
  local ctx
  before_each(function() ctx = boot() end)
  after_each(function() ctx:close() end)

  it("睡眠鱼下发 combat 相位、睡眠标签与唤醒时间", function()
    ctx:put(fish(1, "eel", FishTree.State.sleeping, { wake_at = 155 }))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    assert.equals("combat", row.phase)
    assert.equals("睡眠", row.label)
    assert.equals(155, row.wake_at)
    assert.is_true(row.grounded)
  end)

  it("野生鱼下发 wild 相位与默认标签", function()
    ctx:put(fish(1, "eel", FishTree.State.wild, { wake_at = 155 }))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    assert.equals("wild", row.phase)
    assert.equals("举鱼", row.label)
    assert.is_nil(row.wake_at, "非睡眠状态不下发唤醒时间")
  end)

  it("逃脱鱼下发 escape 相位与逃脱标签，且不再倒计时", function()
    ctx:put(fish(1, "alligatorGar", FishTree.State.escaping, { flee_at = 400 }))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    assert.equals("escape", row.phase)
    assert.equals("逃脱", row.label)
    assert.is_nil(row.flee_at)
  end)

  it("举鱼与待举鱼都下发 lifted 相位且不落地", function()
    ctx:put(fish(1, "eel", FishTree.State.held))
    ctx:put(fish(2, "eel", FishTree.State.await_lift))
    assert.is_true(ctx:publish())
    for index = 1, 2 do
      local row = row_of(ctx, index)
      assert.equals("lifted", row.phase)
      assert.equals("举鱼", row.label)
      assert.is_false(row.grounded)
    end
  end)

  it("招法名优先于状态默认标签", function()
    ctx:put(fish(1, "eel", FishTree.State.sleeping, { MoveName = "甩尾" }))
    assert.is_true(ctx:publish())
    assert.equals("甩尾", row_of(ctx).label)
  end)
end)

describe("鱼快照：血量、boss 阶段与逃跑倒计时（CRAP 2-14）", function()
  local ctx
  before_each(function() ctx = boot() end)
  after_each(function() ctx:close() end)

  it("56 号 boss 按血量比例切陆战/水战/狂暴", function()
    ctx:put(fish(1, "fish56Boss", FishTree.State.combat, { carrier = { Health = 25000 } }))
    assert.is_true(ctx:publish())
    assert.equals("land", row_of(ctx, 1).bossPhase)
    ctx:put(fish(1, "fish56Boss", FishTree.State.combat, { carrier = { Health = 12500 } }))
    assert.is_true(ctx:publish())
    assert.equals("water", row_of(ctx, 1).bossPhase)
    ctx:put(fish(1, "fish56Boss", FishTree.State.combat, { carrier = { Health = 2500 } }))
    assert.is_true(ctx:publish())
    assert.equals("enraged", row_of(ctx, 1).bossPhase)
  end)

  it("非 56 号 boss 不下发 boss 阶段", function()
    ctx:put(fish(1, "alligatorGar", FishTree.State.combat, { carrier = { Health = 600 } }))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    assert.is_nil(row.bossPhase)
    assert.equals(600, row.health)
    assert.equals(600, row.max_health)
  end)

  it("血量缺失时退回配置基准值", function()
    ctx:put(fish(1, "eel", FishTree.State.combat))
    assert.is_true(ctx:publish())
    assert.equals(GameCfg.Fish.eel.Health, row_of(ctx).health)
  end)

  it("精英鱼在战斗相位下发逃跑时间戳与倒计时秒数", function()
    ctx:put(fish(1, "eel", FishTree.State.combat, { flee_at = 300 }))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    assert.equals(300, row.flee_at)
    assert.equals(GameCfg.Fish.eel.EscapeSec, row.flee_sec)
  end)

  it("举鱼时不倒计时", function()
    ctx:put(fish(1, "eel", FishTree.State.held, { flee_at = 300 }))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    assert.is_nil(row.flee_at)
    assert.is_nil(row.flee_sec)
  end)

  it("普通等级的鱼不逃跑", function()
    with_species("crap214Normal", { Name = "杂鱼", Health = 40, Grade = "normal", EscapeSec = 30 }, function()
      ctx:put(fish(1, "crap214Normal", FishTree.State.combat, { flee_at = 300 }))
      assert.is_true(ctx:publish())
      local row = row_of(ctx)
      assert.is_nil(row.flee_at)
      assert.is_nil(row.flee_sec)
    end)
  end)

  it("逃跑配置非法时不倒计时，血量上限为 0 时比例归零", function()
    with_species("crap214Broken", { Name = "坏配置", Health = 0, Grade = "elite", EscapeSec = 0 }, function()
      ctx:put(fish(1, "crap214Broken", FishTree.State.combat, { flee_at = 300 }))
      assert.is_true(ctx:publish())
      local row = row_of(ctx)
      assert.equals(300, row.flee_at)
      assert.is_nil(row.flee_sec)
      assert.equals(0, row.max_health)
    end)
  end)
end)

describe("鱼快照：位置、持有者与弱区（CRAP 2-14）", function()
  local ctx
  before_each(function() ctx = boot() end)
  after_each(function() ctx:close() end)

  it("承载体的位置与朝向落到快照上", function()
    ctx:put(fish(1, "eel", FishTree.State.combat, {
      carrier = { Health = 300, body = { Position = { x = 12.5, y = 1.5, z = -3.5 } } },
      facing = { x = 0, z = 1 },
    }))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    assert.equals(12.5, row.position.x)
    assert.equals(1.5, row.position.y)
    assert.equals(-3.5, row.position.z)
    assert.equals(0, row.yaw)
  end)

  it("没有位置来源时不下发位置", function()
    ctx:put(fish(1, "eel", FishTree.State.combat))
    assert.is_true(ctx:publish())
    assert.is_nil(row_of(ctx).position)
  end)

  it("持有者与所有者账号下发为 holderId / ownerId", function()
    ctx:put(fish(1, "eel", FishTree.State.held, { holder = { UserId = 7 }, Owner = { UserId = 9 } }))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    assert.equals(7, row.holderId)
    assert.equals(9, row.ownerId)
  end)

  it("配置了战斗预警的鱼种带出弱区", function()
    local combat_cfg = GameCfg.Fish.eel.Combat and GameCfg.FishCombat and GameCfg.FishCombat[GameCfg.Fish.eel.Combat]
    ctx:put(fish(1, "eel", FishTree.State.combat))
    assert.is_true(ctx:publish())
    local row = row_of(ctx)
    if type(combat_cfg) == "table" and type(combat_cfg.Warning) == "table" then
      assert.is_table(row.weak_zone)
      assert.equals(combat_cfg.BiteRange, row.weak_zone.range)
      assert.equals(combat_cfg.HeadHalfAngleDeg, row.weak_zone.half_angle_deg)
    else
      assert.is_nil(row.weak_zone)
    end
  end)

  it("告警表单独汇总到 warnings", function()
    ctx:put(fish(1, "eel", FishTree.State.combat, { Warning = { kind = "escape" } }))
    assert.is_true(ctx:publish())
    local payload = ctx:last_payload()
    assert.equals(1, #payload.warnings)
    assert.equals("escape", payload.warnings[1].kind)
  end)
end)

describe("鱼快照：发布节流与失败上报（CRAP 2-14）", function()
  local ctx
  before_each(function() ctx = boot() end)
  after_each(function() ctx:close() end)

  it("签名不变时不再广播但仍然算成功", function()
    ctx:put(fish(1, "eel", FishTree.State.combat))
    assert.is_true(ctx:publish())
    local sent = #ctx.events.FishCombatState.clients
    assert.is_true(ctx:publish())
    assert.equals(sent, #ctx.events.FishCombatState.clients, "无变化时不应重复广播")
    assert.is_false(ctx:env().fish_dirty)
  end)

  it("取不到通道时置脏并回报失败", function()
    ctx.fail_channel = "FishCombatState"
    ctx:put(fish(1, "eel", FishTree.State.combat))
    assert.is_false(ctx:publish())
    assert.is_true(ctx:env().fish_dirty)
    assert.equals(1, #ctx.printed)
    assert.is_truthy(ctx.printed[1]:find("获取通道失败", 1, true))
  end)

  it("发送失败时置脏并回报失败", function()
    ctx:put(fish(1, "eel", FishTree.State.combat))
    ctx.event("FishCombatState").FireAllClients = "broken"
    assert.is_false(ctx:publish())
    assert.is_true(ctx:env().fish_dirty)
    assert.equals(1, #ctx.printed)
    assert.is_truthy(ctx.printed[1]:find("发送失败", 1, true))
  end)
end)

describe("帧泵：时钟推进与宿主更新（CRAP 2-14）", function()
  local ctx
  before_each(function() ctx = boot() end)
  after_each(function() ctx:close() end)

  it("非有限或负的 dt 不推进时钟也不推快照", function()
    local before = ctx.runtime.clock.now()
    ctx.runtime:step(0 / 0)
    ctx.runtime:step(-1)
    assert.equals(before, ctx.runtime.clock.now())
    assert.is_nil(ctx:last_payload())
    assert.is_nil(ctx.calls.save_update)
  end)

  it("正常 dt 推进时钟、叫宿主 update 并广播快照", function()
    local before = ctx.runtime.clock.now()
    ctx:put(fish(1, "eel", FishTree.State.combat))
    ctx.runtime:step(0.5, before + 0.5)
    assert.equals(before + 0.5, ctx.runtime.clock.now())
    assert.equals(1, ctx.calls.save_update)
    assert.equals(1, row_of(ctx).id)
  end)

  it("没有 update 的宿主被静默跳过", function()
    ctx.runtime:step(0.25)
    assert.equals(1, ctx.calls.save_update)
  end)
end)

describe("修饰器清理：玩家树与无实体存储回退（CRAP 2-14）", function()
  local ctx
  before_each(function() ctx = boot() end)
  after_each(function() ctx:close() end)

  it("无活跃效果时按种类清理返回 false", function()
    assert.is_false(ctx.runtime.modifier:clear(ctx.player, "weak"))
    assert.is_false(ctx.runtime.modifier:clear(ctx.player, "not-a-kind"))
  end)

  it("按角色体也能定位到玩家树", function()
    assert.is_false(ctx.runtime.modifier:clear(ctx.player.Character, "weak"))
  end)

  it("清空全部修饰器保留弱效果", function()
    assert.is_nil(ctx.runtime.modifier:clear_target(ctx.player, true))
  end)

  it("非玩家目标在没有实体存储时回退为拒绝", function()
    local unit = { Position = { x = 0, y = 0, z = 0 } }
    assert.is_false(ctx.runtime.modifier:clear(unit, "weak"))
    assert.is_nil(ctx.runtime.modifier:clear_target(unit, false))
  end)
end)

describe("施法中止与特殊道具通道（CRAP 2-14）", function()
  local ctx
  before_each(function() ctx = boot({ bind_special_item_action = true }) end)
  after_each(function() ctx:close() end)

  it("没有玩家树时中止施法返回 false", function()
    assert.is_false(ctx.runtime:abort_cast(ctx.player))
    assert.is_false(ctx.runtime:abort_cast(nil))
  end)

  it("树上有钓鱼相位时转发中止返回值", function()
    ctx.tree.fishing = { abort = function() return true end }
    assert.is_true(ctx.runtime:abort_cast(ctx.player))
    ctx.tree.fishing = { abort = function() return false end }
    assert.is_false(ctx.runtime:abort_cast(ctx.player))
    ctx.tree.fishing = { abort = function() return 1 end }
    assert.is_false(ctx.runtime:abort_cast(ctx.player), "只有严格的 true 才算中止成功")
    ctx.tree.fishing = {}
    assert.is_false(ctx.runtime:abort_cast(ctx.player))
  end)

  it("特殊道具通道拒绝无效玩家与无树玩家", function()
    assert.is_function(ctx.special_action)
    assert.is_function(ctx.special_query)
    assert.is_false(ctx.special_action(nil, {}))
    assert.is_false(ctx.special_action({ UserId = 404 }, {}))
    ctx.tree.handle_special_item_action = 42
    assert.is_false(ctx.special_action(ctx.player, {}), "玩家树上该方法不是函数时拒绝")
  end)

  it("特殊道具通道转发给玩家树上的同名方法", function()
    local seen
    ctx.tree.handle_special_item_action = function(tree, payload)
      seen = { tree = tree, payload = payload }
      return "handled"
    end
    assert.equals("handled", ctx.special_action(ctx.player, { itemId = 110 }))
    assert.equals(ctx.tree, seen.tree)
    assert.equals(110, seen.payload.itemId)
  end)
end)
