-- 验收条款 2-10、2-11：药水达上限后拒绝使用且不消耗并提示已达上限；到上限后的药水可通过地面丢弃与拾取赠送他人，双方库存与成长值同步变化。
-- 失败方式：满上限药水仍被消耗或未返回 potion-capped；真实生命门面拦截属性道具使用；丢弃药水未落地面或他人在共享世界无法拾取使用；使用后血量上限/体型/移速未同步变化；客户端未提示上限或无法从道具栏/背包发起丢弃。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.game_cfg")
local ServerRuntime = require("server.world_host.server_runtime")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons_view")
local MainHudBackpackView = require("client.views.main_hud_backpack_view")
local Eui = require("tests.support.eui_double")

local POTION_SPEED = "item167"
local POTION_BIG = "item168"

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

local function make_player(uid, x, z)
  local controller = {
    Health = GameCfg.Vitals.MaxHealth,
    MaxHealth = GameCfg.Vitals.MaxHealth,
    WalkSpeed = 16,
    HealthChanged = signal(),
    Died = signal(),
    OnReborn = signal(),
  }
  local player = {
    UserId = uid,
    Name = "玩家" .. tostring(uid),
    attrs = {},
    CharacterAdded = signal(),
    CharacterRemoving = signal(),
    Character = {
      Controller = controller,
      Position = { x = x or 0, y = 0, z = z or 0 },
      Size = { y = 2 },
    },
  }
  function player:SetAttribute(k, v)
    self.attrs[k] = v
  end
  function player:GetAttribute(k)
    return self.attrs[k]
  end
  return player
end

describe("玩家属性规则 2-10 与 2-11：药水上限保护与地面丢弃拾取赠送", function()
  describe("服务端共享世界与存档闭环", function()
    local env

    before_each(function()
      env = {
        events = {},
        store_data = {},
        players = {},
        now = 100,
        saved_debug = GameCfg.Debug,
        saved_slot = GameCfg.Save.QaSlot,
        saved_game = rawget(_G, "game"),
        saved_re = rawget(_G, "REUtil"),
        saved_vec3 = rawget(_G, "Vector3"),
        saved_pdh = package.loaded["server.player_data_host"],
        saved_sh = package.loaded["server.save_host"],
      }
      package.loaded["server.player_data_host"] = nil
      package.loaded["server.save_host"] = nil
      GameCfg.Debug = { Enabled = false, InitialGrants = env.saved_debug.InitialGrants }
      GameCfg.Save.QaSlot = ""

      _G.Vector3 = {
        New = function(x, y, z)
          return { x = x, y = y, z = z }
        end,
      }

      local fake_store = {
        GetAsync = function(_, key)
          return env.store_data[key]
        end,
        SetAsync = function(_, key, value)
          env.store_data[key] = value
        end,
        UpdateAsync = function(_, key, transform)
          local next_val = transform(env.store_data[key])
          env.store_data[key] = next_val
          return next_val
        end,
      }

      _G.game = {
        GetService = function(_, name)
          if name == "Task" then
            return {
              Spawn = function(_, fn) fn() end,
              Wait = function() end,
            }
          end
          if name == "World" then
            return { GetServerTime = function() return env.now end }
          end
          if name == "Players" then
            return { GetPlayers = function() return env.players end }
          end
          if name == "DataStoreService" then
            return { GetDataStore = function() return fake_store end }
          end
        end,
        BindToClose = function() end,
      }

      local function get_event(name)
        if not env.events[name] then
          env.events[name] = {
            clients = {},
            OnServerEvent = signal(),
            FireClient = function(self, player, payload)
              self.clients[#self.clients + 1] = { player = player, payload = payload }
            end,
            FireAllClients = function(self, payload)
              self.clients[#self.clients + 1] = { player = "all", payload = payload }
            end,
          }
        end
        return env.events[name]
      end

      _G.REUtil = {
        check_recd = function() return false end,
        get_re = function(_, name) return get_event(name) end,
      }

      env.player_data_host = require("server.player_data_host")
      env.save_host = require("server.save_host")
      env.runtime = ServerRuntime.new({
        initial_now = env.now,
        remote = _G.REUtil,
        player_data = env.player_data_host,
        save = env.save_host,
        bait_spots = { Enabled = false },
        bind_item_bar_action = false,
        create_unit = function(mesh, pos)
          return {
            Mesh = mesh,
            Position = pos,
            Destroyed = false,
            Destroy = function(self) self.Destroyed = true end,
          }
        end,
        on_item_bar_state = function(p, snapshot)
          get_event("ItemBarState"):FireClient(p, snapshot)
        end,
      })
      env.runtime:start()
      env.runtime:mark_started()

      function env:join(player)
        self.players[#self.players + 1] = player
        self.runtime:on_player_added(player)
      end

      function env:fire_item_bar(player, payload)
        get_event("ItemBarAction").OnServerEvent:Fire(player, payload)
      end

      function env:last_item_result(player)
        local found
        for _, row in ipairs(get_event("ItemBarResult").clients) do
          if row.player == player then
            found = row.payload
          end
        end
        return found
      end

      function env:last_loot_result(player)
        local found
        for _, row in ipairs(get_event("LootResult").clients) do
          if row.player == player then
            found = row.payload
          end
        end
        return found
      end

      function env:last_loot_list()
        local list = get_event("LootState").clients
        local last = list[#list]
        return last and last.payload and last.payload.list or {}
      end
    end)

    after_each(function()
      if env.runtime then
        for _, p in ipairs(env.players) do
          env.runtime:on_player_removing(p)
        end
        env.runtime:shutdown()
      end
      GameCfg.Debug = env.saved_debug
      GameCfg.Save.QaSlot = env.saved_slot
      _G.game = env.saved_game
      _G.REUtil = env.saved_re
      _G.Vector3 = env.saved_vec3
      package.loaded["server.player_data_host"] = env.saved_pdh
      package.loaded["server.save_host"] = env.saved_sh
      env = nil
    end)

    it("条款 2-10 与 2-11：已达上限的药水拒绝使用且不消耗，从道具栏或背包丢弃到地面后可由其他玩家拾取并使用生效", function()
      local donor = make_player(201, 0, 0)
      local receiver = make_player(202, GameCfg.Loot.DropOffset, 0)
      env:join(donor)
      env:join(receiver)

      local donor_data = env.player_data_host:get_data_inst(donor)
      local receiver_data = env.player_data_host:get_data_inst(receiver)
      assert.is_not_nil(donor_data)
      assert.is_not_nil(receiver_data)

      -- 预置赠送者：变大药水已达 10 瓶上限、加速药水已达 20 瓶上限；
      -- 道具栏槽位 1 放 1 瓶多余变大药水，槽位 2 占满（模拟满栏），背包槽位 1 放 1 瓶多余加速药水
      donor_data.extra.growth.potions[POTION_BIG] = GameCfg.Items.PotionLimits[POTION_BIG]
      donor_data.extra.growth.potions[POTION_SPEED] = GameCfg.Items.PotionLimits[POTION_SPEED]
      assert.is_true(donor_data:AddItem(POTION_BIG))
      assert.is_true(donor_data:AddItem(GameCfg.Items.Id.Tilapia))
      assert.is_true(donor_data:AddItem(POTION_SPEED))
      assert.equals(1, donor_data:ItemBarItemCount(POTION_BIG))
      assert.equals(1, donor_data:ItemCount(POTION_SPEED) - donor_data:ItemBarItemCount(POTION_SPEED))
      env.player_data_host.Ability:apply_growth(donor)
      env.player_data_host.Vitals:sync_growth(donor)
      env.save_host:Save(donor.UserId, donor_data:Serialize(), "seed-donor")

      assert.equals(900, env.runtime.life:max_health_of(donor))

      -- 1) 条款 2-10：赠送者手持并尝试使用槽位 1 的多余变大药水 -> 拒绝 potion-capped，不消耗且仍留在槽位 1
      env:fire_item_bar(donor, { action = "Operate", op = "eat", slot = 1, seq = 1 })
      assert.same({ ok = true, op = "eat", held = true }, env:last_item_result(donor))

      env:fire_item_bar(donor, { action = "Operate", op = "eat", slot = 1, seq = 2 })
      assert.same({ ok = false, reason = "potion-capped" }, env:last_item_result(donor))
      assert.equals(1, donor_data:ItemBarItemCount(POTION_BIG))
      assert.equals(10, donor_data.extra.growth.potions[POTION_BIG])
      assert.equals(900, env.runtime.life:max_health_of(donor))

      -- 2) 条款 2-11（道具栏丢弃路径）：赠送者确认丢弃槽位 1 的变大药水 -> 落入共享地面，赠送者库存清空
      env:fire_item_bar(donor, { action = "Operate", op = "discard", slot = 1, seq = 3 })
      assert.same({ ok = true, op = "discard", held = false, itemId = POTION_BIG }, env:last_item_result(donor))
      assert.equals(0, donor_data:ItemCount(POTION_BIG))

      local loots = env:last_loot_list()
      assert.equals(1, #loots)
      assert.equals(POTION_BIG, loots[1].itemId)
      local big_loot_id = loots[1].id

      -- 接收者在拾取距离内拾取该变大药水（二次重复拾取被拒，不复制物品）
      env:fire_item_bar(receiver, { action = "Pickup", value = big_loot_id })
      assert.same({ ok = true, action = "Pickup", id = tostring(big_loot_id) }, env:last_loot_result(receiver))
      assert.equals(0, #env:last_loot_list())
      assert.equals(1, receiver_data:ItemBarItemCount(POTION_BIG))

      local loot_result_count = #env.events.LootResult.clients
      env:fire_item_bar(receiver, { action = "Pickup", value = big_loot_id })
      assert.equals(loot_result_count, #env.events.LootResult.clients)
      assert.equals(1, receiver_data:ItemCount(POTION_BIG))

      -- 接收者手持并使用刚拾取的变大药水 -> 库存归零，变大计数 +1，最大血量 300 -> 360，体型 1.0 -> 1.2
      local receiver_tree = env.runtime:get_player_tree(receiver.UserId)
      assert.equals(300, env.runtime.life:max_health_of(receiver))
      assert.equals(1.0, receiver_tree.memos.body_scale:now())

      env:fire_item_bar(receiver, { action = "Operate", op = "eat", slot = 1, seq = 1 })
      assert.same({ ok = true, op = "eat", held = true }, env:last_item_result(receiver))
      env:fire_item_bar(receiver, { action = "Operate", op = "eat", slot = 1, seq = 2 })
      assert.same({ ok = true, op = "eat", held = false, itemId = POTION_BIG, action = "potion" }, env:last_item_result(receiver))

      assert.equals(0, receiver_data:ItemCount(POTION_BIG))
      assert.equals(1, receiver_data.extra.growth.potions[POTION_BIG])
      assert.equals(1, receiver_tree.states.potion_big_count:now())
      assert.equals(360, env.runtime.life:max_health_of(receiver))
      assert.equals(360, receiver.Character.Controller.MaxHealth)
      assert.equals(360, receiver:GetAttribute("MaxHealth"))
      assert.is_near(1.2, receiver_tree.memos.body_scale:now(), 1e-6)

      -- 存档快照已同步记录双方库存与成长值
      local saved_donor = env.store_data[env.save_host:key(donor.UserId)]
      local saved_receiver = env.store_data[env.save_host:key(receiver.UserId)]
      assert.equals(1, #saved_donor.bar)
      assert.equals(1, saved_receiver.extra.growth.potions[POTION_BIG])
      assert.equals(0, #saved_receiver.bar)

      -- 3) 条款 2-11（背包直接丢弃路径）：赠送者直接将背包第 1 格的多余加速药水丢到地面，接收者拾取并使用
      env:fire_item_bar(donor, { action = "Drop", container = GameCfg.Items.ContainerId.Backpack, index = 1 })
      assert.equals(0, donor_data:ItemCount(POTION_SPEED))

      local speed_loots = env:last_loot_list()
      assert.equals(1, #speed_loots)
      assert.equals(POTION_SPEED, speed_loots[1].itemId)

      env:fire_item_bar(receiver, { action = "Pickup", value = speed_loots[1].id })
      assert.equals(1, receiver_data:ItemBarItemCount(POTION_SPEED))

      env:fire_item_bar(receiver, { action = "Operate", op = "eat", slot = 1, seq = 3 })
      env:fire_item_bar(receiver, { action = "Operate", op = "eat", slot = 1, seq = 4 })
      assert.equals(0, receiver_data:ItemCount(POTION_SPEED))
      assert.equals(1, receiver_data.extra.growth.potions[POTION_SPEED])
      assert.equals(1, receiver_tree.states.potion_speed_count:now())
      assert.is_near(16 * 1.1, receiver.Character.Controller.WalkSpeed, 1e-6)
    end)
  end)

  describe("客户端药水使用上限提示与背包直接丢弃入口", function()
    local saved_vec2, saved_color, saved_re

    before_each(function()
      saved_vec2 = rawget(_G, "Vector2")
      saved_color = rawget(_G, "Color")
      saved_re = rawget(_G, "REUtil")
      _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
      _G.Color = { New = function(...) return { ... } end }
    end)

    after_each(function()
      _G.Vector2 = saved_vec2
      _G.Color = saved_color
      _G.REUtil = saved_re
    end)

    it("条款 2-10 与 2-11：主动作键支持属性药水手持/使用与上限提示，背包面板支持满栏时直接丢弃到地面", function()
      local sent = {}
      local notices = {}
      _G.REUtil = {
        get_re = function(_, name)
          return {
            FireServer = function(_, payload)
              sent[#sent + 1] = { name = name, payload = payload }
            end,
          }
        end,
      }

      local store, writer = ClientStore.new({ initial_now = 100 })
      local root_node = Eui.node({ Name = "UIRoot" })
      local nodes = {}
      local backpack_open = Spoke.State.new("Spec211.backpack_open", false)

      local view = RootView.mount(root_node, store, {
        create_node = function(kind, props)
          local node = Eui.node({
            Name = props.Name,
            Kind = kind,
            Parent = props.Parent,
            Visible = props.Visible,
            Text = props.Text,
            TouchEnabled = props.TouchEnabled,
          })
          if kind == "EUIButton" then
            node.OnTouchBegan = Eui.Signal()
            node.OnTouchEnded = Eui.Signal()
          end
          for k, v in pairs(props or {}) do
            if k ~= "Parent" and k ~= "Name" then
              node[k] = v
            end
          end
          nodes[node.Name] = node
          return node
        end,
        services = {
          get_device_resolution = function()
            return { x = 1920, y = 1080 }
          end,
          notify = function(msg)
            notices[#notices + 1] = msg
          end,
        },
        hud = {
          MainHudActionButtonsView.spec({ backpack_open = backpack_open }),
          MainHudBackpackView.spec({ backpack_open = backpack_open }),
        },
      })
      assert.is_nil(view.root.fault)

      -- 选中道具栏槽位 1 的变大药水：主动作键显示「手持变大药水」->「使用变大药水」
      writer:ingest_event("ItemBarState", {
        slotCount = 2,
        selectedSlot = 1,
        slots = {
          [1] = { itemId = POTION_BIG, count = 1 },
          [2] = { itemId = GameCfg.Items.Id.StarterRod, count = 1 },
        },
        backpackCount = 5,
        backpack = {
          [1] = { itemId = POTION_SPEED, count = 1 },
        },
      })
      assert.is_true(nodes.ItemAction2.Visible)
      assert.equals("手持变大药水", nodes.BtnItemActionLabel.Text)

      writer:ingest_event("ItemBarState", {
        slotCount = 2,
        selectedSlot = 1,
        held = { kind = "slot", slot = 1 },
        slots = {
          [1] = { itemId = POTION_BIG, count = 1 },
          [2] = { itemId = GameCfg.Items.Id.StarterRod, count = 1 },
        },
        backpackCount = 5,
        backpack = {
          [1] = { itemId = POTION_SPEED, count = 1 },
        },
      })
      assert.equals("使用变大药水", nodes.BtnItemActionLabel.Text)
      assert.equals("确认丢弃", nodes.BtnDiscardLabel.Text)

      assert.is_true(Eui.click(nodes.ItemAction2))
      assert.equals("ItemBarAction", sent[1].name)
      assert.equals("Operate", sent[1].payload.action)
      assert.equals("eat", sent[1].payload.op)
      assert.equals(1, sent[1].payload.slot)

      -- 收到 potion-capped 回执后弹出上限提示
      writer:ingest_event("ItemBarResult", { ok = false, reason = "potion-capped" })
      assert.same({ "该药水已达使用上限，可丢弃给其他玩家" }, notices)

      -- 展开背包面板：道具栏已满时「转入道具栏」禁用，但「丢弃到地面」按钮可用并上行 Drop
      assert.is_true(Eui.click(nodes.BtnBackpack))
      assert.is_true(Eui.click(nodes.BackpackSlot1))
      assert.is_false(nodes.BtnMoveToItemBar.TouchEnabled)
      assert.equals("道具栏已满", nodes.LabelMoveToItemBar.Text)
      assert.is_true(nodes.BtnBackpackDrop.Visible)
      assert.is_true(nodes.BtnBackpackDrop.TouchEnabled)
      assert.equals("丢弃到地面", nodes.LabelBackpackDrop.Text)

      assert.is_true(Eui.click(nodes.BtnBackpackDrop))
      assert.same({
        name = "ItemBarAction",
        payload = {
          action = "Drop",
          container = GameCfg.Items.ContainerId.Backpack,
          index = 1,
        },
      }, sent[2])

      view:dispose()
    end)
  end)
end)
