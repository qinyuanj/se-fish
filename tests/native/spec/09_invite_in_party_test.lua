-- 验收条款 9-19：单人只能同时属于一个小队，禁止直接邀请已在其他小队中的玩家（reason = target-in-party），换队须先主动离队。
-- 失败方式：邀请已在其他队伍中的玩家未拒绝或冲散原队伍；未主动离队即可跨队接受邀请；客户端收到 target-in-party 未弹出对应提示文案。

local GameCfg = require("common.game_cfg")
local ServerRuntime = require("server.world_host.server_runtime")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local SquadView = require("client.views.squad_view")
local Eui = require("tests.support.eui_double")

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function()
          for i, h in ipairs(handlers) do
            if h == fn then
              table.remove(handlers, i)
              return
            end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do
        fn(...)
      end
    end,
  }
end

local function make_player(id, x, z)
  local controller = {
    Health = GameCfg.Vitals.MaxHealth,
    MaxHealth = GameCfg.Vitals.MaxHealth,
    WalkSpeed = 16,
    HealthChanged = signal(),
    Died = signal(),
    OnReborn = signal(),
  }
  local player = {
    UserId = id,
    Name = "玩家" .. tostring(id),
    attrs = {},
    CharacterAdded = signal(),
    Character = {
      Controller = controller,
      Position = { x = x or 100, y = 0, z = z or 0 },
      Size = { y = 2 },
    },
  }
  function player:SetAttribute(key, value)
    self.attrs[key] = value
  end
  function player:GetAttribute(key)
    return self.attrs[key]
  end
  return player
end

local function make_data(player)
  return {
    Player = player,
    inited = true,
    load_state = "ready",
    data = { FishCoin = 0, Zone = "shrimpPond", containers = {} },
    extra = {
      growth = { potions = {}, upgrades = {} },
      survival = { health = GameCfg.Vitals.MaxHealth, hunger = GameCfg.Vitals.MaxHunger },
    },
  }
end

local function boot_party_env(ids)
  local ctx = { players = {}, data = {}, events = {} }
  local function event(name)
    ctx.events[name] = ctx.events[name] or {
      clients = {},
      OnServerEvent = signal(),
      FireClient = function(self, player, payload)
        self.clients[#self.clients + 1] = { player = player, value = payload }
      end,
      FireAllClients = function(self, payload)
        self.clients[#self.clients + 1] = { player = "all", value = payload }
      end,
    }
    return ctx.events[name]
  end
  local re = {
    get_re = function(_, name)
      return event(name)
    end,
    check_recd = function()
      return false
    end,
  }
  for _, id in ipairs(ids) do
    -- 全部站在 1 米间距内，满足 2 米面对面组队距离
    local player = make_player(id, 100 + (id - 1) * 0.4, 0)
    ctx.players[id] = player
    ctx.data[id] = make_data(player)
  end
  ctx.runtime = ServerRuntime.new({
    initial_now = 100,
    remote = re,
    player_data = {
      get_data_inst = function(_, player)
        return ctx.data[player.UserId]
      end,
    },
    bait_spots = { Enabled = false },
    session_epoch = "spec-9-19",
    bind_party_action = function(dispatch)
      event("PartyAction").OnServerEvent:Connect(function(player, payload)
        dispatch(player, payload)
      end)
    end,
    bind_party_state_request = function(dispatch)
      event("PartyStateRequest").OnServerEvent:Connect(function(player)
        dispatch(player)
      end)
    end,
  })
  ctx.runtime:start()
  ctx.runtime:mark_started()
  for _, id in ipairs(ids) do
    local p = ctx.players[id]
    ctx.runtime:on_player_added(p)
    ctx.runtime:on_save_ready(p, ctx.data[id])
  end

  function ctx:action(id, action, fields)
    local payload = { action = action }
    for k, v in pairs(fields or {}) do
      payload[k] = v
    end
    self.events.PartyAction.OnServerEvent:Fire(self.players[id], payload)
  end

  function ctx:state(id)
    local found
    for _, row in ipairs(self.events.PartyState and self.events.PartyState.clients or {}) do
      if row.player == self.players[id] then
        found = row.value
      end
    end
    return found
  end

  function ctx:result(id)
    local found
    for _, row in ipairs(self.events.PartyResult and self.events.PartyResult.clients or {}) do
      if row.player == self.players[id] then
        found = row.value
      end
    end
    return found
  end

  function ctx:close()
    if self.runtime then
      self.runtime:shutdown()
      self.runtime = nil
    end
  end

  return ctx
end

describe("多人小队规则 9-19：拒绝邀请已在队伍中的玩家，换队须先主动离队", function()
  local ctx

  after_each(function()
    if ctx then
      ctx:close()
      ctx = nil
    end
  end)

  it("条款 9-19：邀请已在其他小队中的玩家返回 target-in-party 且不拆散原队，主动离队后方可换队", function()
    ctx = boot_party_env({ 1, 2, 3, 4, 5 })

    -- 1、2 组成小队 A；3、4 组成小队 B
    ctx:action(1, "Invite", { targetUserId = 2 })
    ctx:action(2, "Accept", { fromUserId = 1 })
    ctx:action(3, "Invite", { targetUserId = 4 })
    ctx:action(4, "Accept", { fromUserId = 3 })

    local party_a = ctx:state(1).partyId
    local party_b = ctx:state(3).partyId
    assert.is_not_nil(party_a)
    assert.is_not_nil(party_b)
    assert.are_not.equal(party_a, party_b)

    -- 已有小队 A 的玩家 1 邀请小队 B 中的玩家 3：拒绝 target-in-party
    ctx:action(1, "Invite", { targetUserId = 3 })
    assert.same({ action = "Invite", ok = false, reason = "target-in-party" }, ctx:result(1))
    assert.is_nil(ctx:state(3).invite)
    assert.equals(party_a, ctx:state(1).partyId)
    assert.equals(party_b, ctx:state(3).partyId)
    assert.equals(2, #ctx:state(3).members)

    -- 单人未入队的玩家 5 邀请已在小队 B 中的玩家 3：同样拒绝 target-in-party
    ctx:action(5, "Invite", { targetUserId = 3 })
    assert.same({ action = "Invite", ok = false, reason = "target-in-party" }, ctx:result(5))
    assert.is_nil(ctx:state(3).invite)
    assert.equals(party_b, ctx:state(3).partyId)

    -- 玩家 3 即使伪造 Accept 玩家 1 的邀请也被拒绝（无待处理邀请且已在小队中）
    ctx:action(3, "Accept", { fromUserId = 1 })
    assert.equals(false, ctx:result(3).ok)
    assert.equals(party_b, ctx:state(3).partyId)

    -- 玩家 3 先主动离队（小队 B 剩 1 人自动解散），随后可正常被玩家 1 邀请并加入小队 A
    ctx:action(3, "Leave")
    assert.same({ action = "Leave", ok = true }, ctx:result(3))
    assert.is_nil(ctx:state(3).partyId)
    assert.is_nil(ctx:state(4).partyId)

    ctx:action(1, "Invite", { targetUserId = 3 })
    assert.same({ action = "Invite", ok = true }, ctx:result(1))
    assert.is_not_nil(ctx:state(3).invite)
    assert.equals(1, ctx:state(3).invite.fromUserId)

    ctx:action(3, "Accept", { fromUserId = 1 })
    assert.same({ action = "Accept", ok = true }, ctx:result(3))
    assert.equals(party_a, ctx:state(3).partyId)
    assert.equals(3, #ctx:state(1).members)
  end)

  it("条款 9-19：客户端收到 target-in-party 结果时展示「对方已在小队中」提示", function()
    local saved_vec2 = rawget(_G, "Vector2")
    local saved_color = rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }

    local ok, err = pcall(function()
      local store, writer = ClientStore.new({ initial_now = 100 })
      local notices = {}
      local root_node = Eui.node({ Name = "UIRoot" })
      local view = RootView.mount(root_node, store, {
        create_node = function(kind, props)
          local node = Eui.node({ Kind = kind, Name = props.Name, Parent = props.Parent })
          for k, v in pairs(props or {}) do
            if k ~= "Parent" and k ~= "Name" then
              node[k] = v
            end
          end
          return node
        end,
        services = {
          get_device_resolution = function()
            return { x = 1920, y = 1080 }
          end,
          notify = function(msg)
            notices[#notices + 1] = msg
          end,
          send_party = function() end,
          send_interact = function() end,
        },
        hud = { SquadView.hud_spec() },
      })
      assert.is_nil(view.root.fault)
      writer:ingest_event("PartyResult", { action = "Invite", ok = false, reason = "target-in-party" })
      assert.same({ GameCfg.Party.HUD.TargetInPartyText }, notices)
      view:dispose()
    end)

    _G.Vector2 = saved_vec2
    _G.Color = saved_color
    if not ok then
      error(err, 0)
    end
  end)
end)
