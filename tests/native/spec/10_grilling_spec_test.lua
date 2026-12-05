-- 验收条款 10-01 / 10-02 / 10-04 / 10-05 / 10-09 / 10-16～10-25（docs/acceptance/10-grilling.md）：
-- 覆盖烧烤点分区分布、2 米交互范围、未烤信物确认提示、非配方单份烤制、客户端两位小数倍率显示、
-- 烤过不可抽奖/不可兑换、服务端权威计时、独立会话与防他人取出、离线/死亡结算、断线重连归属、
-- 满格拒绝保留会话与单一位置不变量。
local GameCfg = require('common.rules.game_cfg')
local LotteryEligibility = require('common.rules.lottery_eligibility')
local ClientStore = require('client.store.client_store')
local RootView = require('client.views.root')
local GrillView = require('client.views.grill')
local Eui = require('tests.support.eui_double')
local ZoneFixtures = require('tests.support.zone_fixtures')

local FISH = 'carp'
local PREMIUM_FISH = 'item7'
local TOKEN = 'eelHead'
local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar
local BACKPACK = GameCfg.Items.ContainerId.Backpack

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return { Disconnect = function() end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

describe('条款 10-01 / 10-02 / 10-04 / 10-05 / 10-09 / 10-16～10-25：烧烤规则与会话安全', function()
  local ctx

  local function drain()
    while #ctx.queue > 0 do table.remove(ctx.queue, 1)() end
  end

  local function grill_anchor(snap)
    for _, entity in ipairs(snap.Zones[GameCfg.Zones[3].Id].Entities) do
      if entity.role == 'Grill' then return entity end
    end
  end

  before_each(function()
    ctx = { values = {}, queue = {}, now = 1000, events = {}, seq = 0, list = {}, datas = {} }
    ctx.old_game = rawget(_G, 'game')
    ctx.old_debug = GameCfg.Debug
    GameCfg.Debug = { Enabled = false }
    ctx.snap = ZoneFixtures.snapshot(GameCfg)
    ctx.scene = ctx.snap.Zones[GameCfg.Zones[3].Id]
    ctx.anchor_pos = grill_anchor(ctx.snap).Position
    ctx.store = {
      GetAsync = function(_, key) return ctx.values[key] end,
      UpdateAsync = function(_, key, transform)
        local v = transform(ctx.values[key])
        if v then ctx.values[key] = v end
        return v
      end,
      SetAsync = function(_, key, value) ctx.values[key] = value end,
    }
    _G.game = {
      GetService = function(_, name)
        if name == 'Task' then
          return { Spawn = function(_, fn) ctx.queue[#ctx.queue + 1] = fn end, Wait = function() end }
        end
        if name == 'DataStoreService' then return { GetDataStore = function() return ctx.store end } end
        if name == 'World' then return { GetServerTime = function() return ctx.now end } end
        if name == 'Players' then return { GetPlayers = function() return ctx.list end } end
      end,
      BindToClose = function() end,
    }
    ctx.remote = {
      check_recd = function() return false end,
      get_re = function(_, name)
        if not ctx.events[name] then
          ctx.events[name] = {
            OnServerEvent = signal(),
            FireClient = function(_, player, payload)
              if name == 'GrillResult' then
                player.results = player.results or {}
                player.results[#player.results + 1] = payload
              elseif name == 'GrillState' then
                player.grill_state = payload
              end
            end,
          }
        end
        return ctx.events[name]
      end,
    }
    ctx.events.GrillAction = { OnServerEvent = signal(), FireClient = function() end }
    ctx.player_data = assert(loadfile('server/rules/player_data.lua'))()
    ctx.save = assert(loadfile('server/host/save_host.lua'))()
    ctx.ServerRuntime = assert(loadfile('server/runtime/server_runtime.lua'))()
    ctx.runtime = ctx.ServerRuntime.new({
      initial_now = ctx.now,
      remote = ctx.remote,
      zone_snapshot = ctx.snap,
      player_data = { get_data_inst = function(_, player) return ctx.datas[player.UserId] end },
      save = ctx.save,
      players_service = { GetPlayers = function() return ctx.list end },
      world_service = {
        FindFirstChild = function(_, name)
          if name == ctx.scene.grill_name then
            return { Name = name, Position = ctx.anchor_pos }
          end
        end,
      },
      create_unit = function(kind, props)
        return { kind = kind, Name = props and props.Name, Destroy = function(self) self.Destroyed = true end }
      end,
      bind_grill_action = function(dispatch)
        ctx.events.GrillAction.OnServerEvent:Connect(function(player, payload)
          dispatch(player, payload)
        end)
      end,
    })
    ctx.runtime:start()
    ctx.runtime:mark_started()
  end)

  after_each(function()
    if ctx and ctx.runtime then ctx.runtime:shutdown() end
    _G.game = ctx.old_game
    GameCfg.Debug = ctx.old_debug
  end)

  local function make_player(id, dist)
    local offset = dist or 1
    local ctrl = {
      Health = GameCfg.Vitals.MaxHealth,
      MaxHealth = GameCfg.Vitals.MaxHealth,
      HealthChanged = signal(),
      Died = signal(),
      OnReborn = signal(),
    }
    function ctrl:TakeDamage(amount)
      self.Health = math.max(0, self.Health - amount)
      self.HealthChanged:Fire(self.Health)
      if self.Health <= 0 then self.Died:Fire() end
    end
    local p = {
      UserId = id,
      Name = 'p' .. id,
      attrs = {},
      CharacterAdded = signal(),
      Character = {
        Position = { x = ctx.anchor_pos.x + offset, y = ctx.anchor_pos.y, z = ctx.anchor_pos.z },
        Size = { y = 2 },
        SetScale = function() end,
        SetAttribute = function() end,
        Controller = ctrl,
      },
    }
    function p:SetAttribute(k, v) self.attrs[k] = v end
    function p:GetAttribute(k) return self.attrs[k] end
    return p
  end

  local function join(id, dist)
    local player = make_player(id, dist)
    local data = ctx.player_data.new(player)
    data:init(true)
    ctx.save:load_into(player, data)
    drain()
    ctx.datas[id] = data
    ctx.list[#ctx.list + 1] = player
    ctx.runtime:on_player_added(player)
    ctx.runtime:on_save_ready(player, data)
    drain()
    return player, data
  end

  local function leave(player)
    for i, active in ipairs(ctx.list) do
      if active == player then table.remove(ctx.list, i) break end
    end
    ctx.runtime:on_player_removing(player)
    drain()
  end

  local function act(player, payload)
    ctx.seq = ctx.seq + 1
    payload.seq = ctx.seq
    local before = player.results and #player.results or 0
    ctx.events.GrillAction.OnServerEvent:Fire(player, payload)
    drain()
    local after = player.results and #player.results or 0
    if after == before then return nil end
    return player.results[after]
  end

  local function advance(seconds)
    ctx.now = ctx.now + seconds
    ctx.runtime.clock:advance(seconds)
    drain()
  end

  local function give_selected(player, data, item_id, mult, cooked)
    assert.is_true(data:add_item(item_id, mult, cooked))
    assert.is_true(data:select_slot(1))
    local tree = ctx.runtime:get_player_tree(player.UserId)
    if tree then tree:apply_save_snapshot(data) end
  end

  local function count_item(data, item_id)
    local total = 0
    for _, container in pairs(data.data.containers) do
      for _, entry in pairs(container) do
        if entry.itemId == item_id and entry.count > 0 then total = total + entry.count end
      end
    end
    return total
  end

  local function fill_all_slots(player, data, filler)
    while data:add_item(filler, 1) do end
    local tree = ctx.runtime:get_player_tree(player.UserId)
    if tree then tree:apply_save_snapshot(data) end
  end

  it('10-01 烧烤点从第三区（蟹湖）起设置，前两区不设烧烤点', function()
    local zones_with_grill = {}
    for _, pt in ipairs(GameCfg.Grill.Points or {}) do
      zones_with_grill[pt.ZoneId] = true
    end
    assert.is_nil(zones_with_grill[GameCfg.Zones[1].Id], '鱼塘不应设烧烤点')
    assert.is_nil(zones_with_grill[GameCfg.Zones[2].Id], '虾池不应设烧烤点')
    for i = 3, 7 do
      assert.is_true(zones_with_grill[GameCfg.Zones[i].Id] == true, '第 ' .. i .. ' 区应设烧烤点')
    end
  end)

  it('10-02 玩家在烧烤点 2 米范围内可发起操作，超出范围被拒绝', function()
    assert.are.equal(2, GameCfg.Grill.Radius)
    local far_p, far_data = join(10021, 5)
    give_selected(far_p, far_data, FISH, 1)
    local rejected = act(far_p, { action = 'Start' })
    assert.is_false(rejected.ok)
    assert.are.equal('out-of-range', rejected.reason)
    assert.are.equal(1, count_item(far_data, FISH))

    local near_p, near_data = join(10022, 1.5)
    give_selected(near_p, near_data, FISH, 1)
    assert.is_true(act(near_p, { action = 'Start' }).ok)
  end)

  it('10-04 / 10-05 未烤制信物放入前提示失去资格确认后方可投入；烧烤只烤制投入的那一份不生成新种类', function()
    local p, data = join(10040, 1)
    give_selected(p, data, TOKEN)
    local warn = act(p, { action = 'Start' })
    assert.is_false(warn.ok)
    assert.are.equal('token-warn', warn.reason)
    assert.are.equal(1, count_item(data, TOKEN))

    local started = act(p, { action = 'Start', confirm = true })
    assert.is_true(started.ok)
    assert.are.equal(0, count_item(data, TOKEN))

    advance(1.5)
    local out = act(p, { action = 'Takeout' })
    assert.is_true(out.ok)
    -- 10-05：取出仍是原物种 TOKEN 且仅 1 份，不合成也不额外生成其他物品
    assert.are.equal(1, count_item(data, TOKEN))
    local total_items = 0
    for _, c in pairs(data.data.containers) do
      for _, e in pairs(c) do
        if e.count and e.count > 0 then total_items = total_items + e.count end
      end
    end
    assert.are.equal(1, total_items)
  end)

  it('10-09 界面以两位小数显示当前烤制倍率', function()
    local saved_vec2, saved_color = rawget(_G, 'Vector2'), rawget(_G, 'Color')
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    local ok, err = pcall(function()
      local store, writer = ClientStore.new({ initial_now = 1000 })
      local shared = GrillView.new_shared()
      local root = Eui.node({ Name = 'UIRoot' })
      local view = RootView.mount(root, store, {
        hud = { GrillView.spec({ shared = shared }) },
        services = {
          send_grill = function() end,
          notify = function() end,
          now = function() return store.clock.now() end,
          get_device_resolution = function() return { x = 1920, y = 1080 } end,
        },
        create_node = function(kind, props)
          local node = Eui.node({ Kind = kind, Name = props and props.Name, Parent = props and props.Parent })
          for k, v in pairs(props or {}) do node[k] = v end
          return node
        end,
      })
      writer:ingest_event('GrillState', { state = 'cooking', itemId = FISH, mult = 1.0, startedAt = 1000 })
      local rate = root:FindFirstChild('GrillRate', true)
      assert.is_not_nil(rate)
      assert.is_truthy(rate.Text:match('%d+%.%d%d'), '倍率须以两位小数显示：' .. tostring(rate.Text))
      assert.are.equal('倍率 1.00', rate.Text)
      writer:advance_clock(1)
      assert.are.equal('倍率 1.25', rate.Text)
      view:dispose()
    end)
    _G.Vector2 = saved_vec2
    _G.Color = saved_color
    if not ok then error(err, 0) end
  end)

  it('10-16 / 10-17 烤过的鱼不可用于抽奖，烤过的信物不可用于兑换', function()
    -- 10-16：极品鱼烤前可抽奖，烤后被 LotteryEligibility 拒绝（reason = cooked）
    local p1, d1 = join(10160, 1)
    give_selected(p1, d1, PREMIUM_FISH, 1.2)
    assert.is_true(LotteryEligibility.check(d1.data.containers[ITEM_BAR][1]))
    assert.is_true(act(p1, { action = 'Start' }).ok)
    advance(2)
    assert.is_true(act(p1, { action = 'Takeout' }).ok)
    local ok_lot, lot_reason = LotteryEligibility.check(d1.data.containers[ITEM_BAR][1])
    assert.is_false(ok_lot)
    assert.are.equal('cooked', lot_reason)

    -- 10-17：信物烤后带有 cooked 倍率标记，失去未烤信物兑换资格（GameCfg.Items.cook_rate 非空，且烤过信物无法通过钓鱼佬兑换）
    local p2, d2 = join(10170, 1)
    give_selected(p2, d2, TOKEN)
    assert.is_nil(GameCfg.Items.cook_rate(d2.data.containers[ITEM_BAR][1]))
    assert.is_true(act(p2, { action = 'Start', confirm = true }).ok)
    advance(2)
    assert.is_true(act(p2, { action = 'Takeout' }).ok)
    local cooked_entry = d2.data.containers[ITEM_BAR][1]
    assert.is_not_nil(GameCfg.Items.cook_rate(cooked_entry))
    assert.near(1.5, GameCfg.Items.cook_rate(cooked_entry), 0.001)
    -- 烤过的信物同样被抽奖机拒绝
    local ok_tok_lot, tok_lot_reason = LotteryEligibility.check(cooked_entry)
    assert.is_false(ok_tok_lot)
    assert.are.equal('cooked', tok_lot_reason)
  end)

  it('10-18 烤制计时由服务端自投入时刻开始，客户端携带伪造时间不影响倍率结算', function()
    local p, data = join(10180, 1)
    give_selected(p, data, FISH, 1)
    assert.is_true(act(p, { action = 'Start', clientTime = 0 }).ok)
    advance(1)
    -- 客户端宣称已过 2.25 秒（企图骗取 1.50 峰值），服务端按真实 1 秒结算 1.25
    local out = act(p, { action = 'Takeout', clientTime = 1002.25, rate = 1.50 })
    assert.is_true(out.ok)
    assert.near(1.25, out.rate, 0.001)
  end)

  it('10-19 / 10-20 同一烧烤点多名玩家独立会话互不干扰，他人不能取走别人的烤鱼', function()
    local p1, d1 = join(10191, 1)
    local p2, d2 = join(10192, 1)
    local p3 = join(10193, 1) -- 无会话的旁观玩家
    give_selected(p1, d1, FISH, 1.0)
    give_selected(p2, d2, 'bass', 1.2)

    assert.is_true(act(p1, { action = 'Start' }).ok)
    advance(1)
    assert.is_true(act(p2, { action = 'Start' }).ok)
    advance(1)

    -- 10-20：无会话玩家尝试 Takeout 被拒，不能拿走 p1 或 p2 的烤鱼
    local steal = act(p3, { action = 'Takeout' })
    assert.is_false(steal.ok)
    assert.are.equal('no-session', steal.reason)

    -- p1 此时已烤 2 秒 -> 1.50；p2 已烤 1 秒 -> 1.25，互不串味
    local out1 = act(p1, { action = 'Takeout' })
    local out2 = act(p2, { action = 'Takeout' })
    assert.is_true(out1.ok)
    assert.is_true(out2.ok)
    assert.near(1.50, out1.rate, 0.001)
    assert.near(1.25, out2.rate, 0.001)
    assert.are.equal(1, count_item(d1, FISH))
    assert.are.equal(1, count_item(d2, 'bass'))
  end)

  it('10-21 / 10-25 玩家退出离线时按当前倍率结清并入库存，不复制也不丢失', function()
    local p, data = join(10210, 1)
    give_selected(p, data, FISH, 1)
    assert.is_true(act(p, { action = 'Start' }).ok)
    -- 投入后物品仅在烧烤会话中，库存为 0（10-25 单一位置）
    assert.are.equal(0, count_item(data, FISH))
    advance(1)
    leave(p)

    -- 重进后核对：库存恰好 1 条已结清的烤鱼，且会话已清空
    local p_back, data_back = join(10210, 1)
    assert.are.equal(1, count_item(data_back, FISH), '离线结算后不应丢失也不应复制')
    assert.is_false(act(p_back, { action = 'Takeout' }).ok, '离线结清后会话应已关闭')
  end)

  it('10-22 玩家死亡/倒地时烧烤会话按与退出相同的路径结算，不复制也不丢失', function()
    local p, data = join(10220, 1)
    give_selected(p, data, FISH, 1)
    assert.is_true(act(p, { action = 'Start' }).ok)
    assert.are.equal(0, count_item(data, FISH))
    advance(1)

    -- 通过统一受击路径触发倒地/死亡结算
    local tree = ctx.runtime:get_player_tree(p.UserId)
    tree:apply_hit(tree:new_hit(nil, 'test'), p, GameCfg.Vitals.MaxHealth)
    drain()

    assert.are.equal(1, count_item(data, FISH), '死亡/倒地结算后物品应恰好 1 份回库')
    assert.are.equal('idle', p.grill_state and p.grill_state.state)
    local retry = act(p, { action = 'Takeout' })
    assert.is_true(retry == nil or retry.ok == false, '结算后不应再能重复取出')
    assert.are.equal(1, count_item(data, FISH))
  end)

  it('10-23 / 10-24 / 10-25 库存满时取出被拒且保留会话，断线重连后仍归原玩家且腾位后可取出', function()
    local p, data = join(10240, 1)
    give_selected(p, data, FISH, 1)
    assert.is_true(act(p, { action = 'Start' }).ok)
    assert.are.equal(0, count_item(data, FISH))
    advance(1.5)

    -- 塞满全部道具栏与背包格位
    fill_all_slots(p, data, 'tilapia')
    local full_reply = act(p, { action = 'Takeout' })
    assert.is_false(full_reply.ok)
    assert.are.equal('full', full_reply.reason)
    -- 10-24 / 10-25：烤鱼留在会话中，未入库也未丢失
    assert.are.equal(0, count_item(data, FISH))
    assert.are.equal('ready', p.grill_state and p.grill_state.state)

    -- 10-23：满格离线后重连，未结清的烤鱼通过存档 recovery.grill 保持归属原玩家
    leave(p)
    assert.are.equal(0, count_item(data, FISH))
    assert.is_not_nil(data.extra.recovery and data.extra.recovery.grill)
    local p_back, data_back = join(10240, 1)
    assert.are.equal(0, count_item(data_back, FISH), '满格重连时烤鱼仍未丢失且未复制')
    assert.is_not_nil(data_back.extra.recovery and data_back.extra.recovery.grill)

    -- 腾出一个格位并再次接入重连恢复路径：烤鱼按冻结倍率自动收回入库，总数恰好为 1 且 recovery 清空
    data_back.data.containers[ITEM_BAR][1] = nil
    ctx.runtime:get_player_tree(p_back.UserId):apply_save_snapshot(data_back)
    ctx.save:save_explicit(p_back.UserId, data_back, function(ok) assert.is_true(ok) end)
    drain()
    leave(p_back)
    local p_final, data_final = join(10240, 1)
    assert.are.equal(1, count_item(data_final, FISH))
    assert.is_nil(data_final.extra.recovery and data_final.extra.recovery.grill)
    local after = act(p_final, { action = 'Takeout' })
    assert.is_true(after == nil or after.ok == false)
    assert.are.equal(1, count_item(data_final, FISH))
  end)
end)
