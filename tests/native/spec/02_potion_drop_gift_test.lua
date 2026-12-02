-- 验收条款 2-10、2-11：药水达上限后拒绝使用且不消耗并提示已达上限；到上限后的药水先从背包转入道具栏再丢弃到地面供他人拾取使用，双方库存与成长值同步变化。
-- 失败方式：满上限药水仍被消耗或未返回 potion-capped；多余药水绕开背包转入道具栏边界或丢弃未落共享地面；丢弃或拾取后立即断线重连出现丢件或复制件；接收者食用后血量上限、体型缩放或移速未同步变化；客户端收到 potion-capped 未弹出上限提示。

local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.game_cfg")
local ServerRuntime = require("server.server_runtime")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons_view")
local MainHudBackpackView = require("client.views.main_hud_backpack_view")
local Eui = require("tests.support.eui_double")
local SpecFixture = require("tests.support.spec_player_fixture")

local POTION_SPEED = "item167"
local POTION_BIG = "item168"
local FISH_FOOD = GameCfg.Items.Id.Tilapia

describe("玩家属性规则 2-10 与 2-11：药水上限保护与经道具栏丢弃拾取赠送", function()
  describe("服务端共享世界、黑盒协议与断线重连持久化闭环", function()
    local env

    before_each(function()
      local bus = SpecFixture.make_remote_bus()
      local unit_pool = {}
      local attr_api = SpecFixture.load_real_attr_api(unit_pool)
      env = {
        bus = bus,
        unit_pool = unit_pool,
        store_data = {},
        players = {},
        seq_by_uid = {},
        deferred_tasks = nil,
        now = 100,
        saved_debug = GameCfg.Debug,
        saved_slot = GameCfg.Save.QaSlot,
        saved_game = rawget(_G, "game"),
        saved_re = rawget(_G, "REUtil"),
        saved_vec3 = rawget(_G, "Vector3"),
        saved_pdh = package.loaded["server.host.player_data_host"],
        saved_sh = package.loaded["server.host.save_host"],
      }
      package.loaded["server.host.player_data_host"] = nil
      package.loaded["server.host.save_host"] = nil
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
              Spawn = function(_, fn)
                if env.deferred_tasks then
                  env.deferred_tasks[#env.deferred_tasks + 1] = fn
                else
                  fn()
                end
              end,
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

      _G.REUtil = bus.re_util

      env.player_data_host = require("server.host.player_data_host")
      env.save_host = require("server.host.save_host")
      env.runtime = ServerRuntime.new({
        initial_now = env.now,
        remote = _G.REUtil,
        player_data = env.player_data_host,
        save = env.save_host,
        attr_leaf = { attr_api = attr_api },
        bait_spots = { Enabled = false },
        bind_item_bar_action = false,
        create_unit = function(mesh, props)
          return {
            Mesh = mesh,
            Position = type(props) == "table" and props.Position or props,
            Destroyed = false,
            Destroy = function(self) self.Destroyed = true end,
          }
        end,
        on_item_bar_state = function(p, snapshot)
          bus.get_event("ItemBarState"):FireClient(p, snapshot)
        end,
      })
      env.runtime:start()
      env.runtime:mark_started()

      function env:new_player(uid, x, z)
        return SpecFixture.make_player(uid, x, z, { unit_pool = self.unit_pool })
      end

      function env:join(player)
        self.players[#self.players + 1] = player
        self.runtime:on_player_added(player)
      end

      function env:leave(player)
        for i, active in ipairs(self.players) do
          if active == player then
            table.remove(self.players, i)
            break
          end
        end
        self.runtime:on_player_removing(player)
      end

      function env:reconnect(player, x, z)
        local uid = player.UserId
        self:leave(player)
        self.seq_by_uid[uid] = 0
        local next_player = self:new_player(uid, x, z)
        self:join(next_player)
        return next_player
      end

      function env:next_seq(player)
        local uid = player.UserId
        local seq = (self.seq_by_uid[uid] or 0) + 1
        self.seq_by_uid[uid] = seq
        return seq
      end

      function env:fire_item_bar(player, payload)
        self.bus:fire_server("ItemBarAction", player, payload)
      end

      function env:operate(player, op, slot)
        self:fire_item_bar(player, {
          action = "Operate",
          op = op,
          slot = slot,
          seq = self:next_seq(player),
        })
        return self:last_item_result(player)
      end

      function env:last_item_state(player)
        return self.bus:last_client("ItemBarState", player)
      end

      function env:last_item_result(player)
        return self.bus:last_client("ItemBarResult", player)
      end

      function env:last_loot_result(player)
        return self.bus:last_client("LootResult", player)
      end

      function env:last_loot_list()
        local state = self.bus:last_broadcast("LootState")
        return state and state.list or {}
      end

      function env:spawn_and_pickup(player, item_id)
        local pos = player.Character.Position
        local world = self.runtime:get_world()
        assert.is_true(world:place_ground_item("fishPond", {
          kind = "item",
          itemId = item_id,
          count = 1,
          x = pos.x,
          y = pos.y,
          z = pos.z,
        }))
        local loots = self:last_loot_list()
        local id = loots[#loots].id
        self:fire_item_bar(player, { action = "Pickup", value = id })
        assert.same({ ok = true, action = "Pickup", id = tostring(id) }, self:last_loot_result(player))
      end
    end)

    after_each(function()
      if env.runtime then
        for _, p in ipairs({ table.unpack(env.players) }) do
          env.runtime:on_player_removing(p)
        end
        env.runtime:shutdown()
      end
      GameCfg.Debug = env.saved_debug
      GameCfg.Save.QaSlot = env.saved_slot
      _G.game = env.saved_game
      _G.REUtil = env.saved_re
      _G.Vector3 = env.saved_vec3
      package.loaded["server.host.player_data_host"] = env.saved_pdh
      package.loaded["server.host.save_host"] = env.saved_sh
      env = nil
    end)

    it("条款 2-10 与 2-11：公开吃满药水上限后第 11 瓶拒绝消耗，从背包转入道具栏再丢弃到地面并经断线重连与接收者拾取食用", function()
      local donor = env:new_player(201, 0, 0)
      local receiver = env:new_player(202, GameCfg.Loot.DropOffset, 0)
      env:join(donor)
      env:join(receiver)

      assert.equals(300, donor:GetAttribute("MaxHealth"))
      assert.equals(300, donor.Character.Controller.MaxHealth)
      assert.same({ x = 1, y = 1, z = 1 }, donor.Character:GetScale())

      -- 赠送者完全经公开拾取与公开食用入口真实吃满 10 瓶变大药水上限
      local big_limit = GameCfg.Items.PotionLimits[POTION_BIG]
      assert.equals(10, big_limit)
      for i = 1, big_limit do
        env:spawn_and_pickup(donor, POTION_BIG)
        assert.same({ ok = true, op = "eat", held = true }, env:operate(donor, "eat", 1))
        assert.same(
          { ok = true, op = "eat", held = false, itemId = POTION_BIG, action = "potion" },
          env:operate(donor, "eat", 1)
        )
        assert.equals(300 + 60 * i, donor.Character.Controller.MaxHealth)
        assert.equals(300 + 60 * i, donor:GetAttribute("MaxHealth"))
        assert.is_near(1 + 0.2 * i, donor.Character:GetScale().x, 1e-6)
      end
      assert.equals(900, donor.Character.Controller.MaxHealth)
      assert.is_near(3.0, donor.Character:GetScale().x, 1e-6)

      -- 占满赠送者 2 格道具栏后，再拾取第 11 瓶变大药水与 1 瓶加速药水（自动落入背包第 1、2 格）
      env:spawn_and_pickup(donor, FISH_FOOD)
      env:spawn_and_pickup(donor, FISH_FOOD)
      env:spawn_and_pickup(donor, POTION_BIG)
      env:spawn_and_pickup(donor, POTION_SPEED)

      local donor_bar = env:last_item_state(donor)
      assert.equals(FISH_FOOD, donor_bar.slots[1].itemId)
      assert.equals(FISH_FOOD, donor_bar.slots[2].itemId)
      assert.equals(POTION_BIG, donor_bar.backpack[1].itemId)
      assert.equals(POTION_SPEED, donor_bar.backpack[2].itemId)

      -- 吃掉道具栏槽位 1 的鱼获腾出空位，将背包槽位 1 的第 11 瓶变大药水转入道具栏槽位 1
      assert.same({ ok = true, op = "eat", held = true }, env:operate(donor, "eat", 1))
      assert.is_true(env:operate(donor, "eat", 1).ok)
      env:fire_item_bar(donor, { action = "MoveToItemBar", value = 1 })
      donor_bar = env:last_item_state(donor)
      assert.equals(POTION_BIG, donor_bar.slots[1].itemId)
      assert.is_nil(donor_bar.backpack[1])

      -- 1) 条款 2-10：赠送者手持并尝试使用槽位 1 的第 11 瓶变大药水 -> 拒绝 potion-capped，不消耗且仍留在槽位 1
      assert.same({ ok = true, op = "eat", held = true }, env:operate(donor, "eat", 1))
      assert.same({ ok = false, reason = "potion-capped" }, env:operate(donor, "eat", 1))
      donor_bar = env:last_item_state(donor)
      assert.equals(POTION_BIG, donor_bar.slots[1].itemId)
      assert.equals(900, donor:GetAttribute("MaxHealth"))
      assert.equals(900, donor.Character.Controller.MaxHealth)
      assert.is_near(3.0, donor.Character:GetScale().x, 1e-6)

      -- 2) 条款 2-11（道具栏丢弃）：赠送者确认丢弃已手持的第 11 瓶变大药水 -> 落入地面并立即落盘存档
      local drop_res = env:operate(donor, "discard", 1)
      assert.is_true(drop_res.ok)
      assert.equals("discard", drop_res.op)
      assert.is_false(drop_res.held)
      assert.equals(POTION_BIG, drop_res.itemId)
      assert.is_string(drop_res.drop_id)
      assert.equals("变大药水", drop_res.item_name)
      assert.equals(1, drop_res.count)
      assert.equals("hotbar", drop_res.source)
      assert.equals(1, drop_res.slot)
      donor_bar = env:last_item_state(donor)
      assert.is_nil(donor_bar.slots[1])

      local loots = env:last_loot_list()
      assert.equals(1, #loots)
      assert.equals(POTION_BIG, loots[1].itemId)
      local big_loot_id = loots[1].id

      local donor_key = env.save_host:key(donor.UserId)
      local saved_after_drop = env.store_data[donor_key]
      assert.equals(10, saved_after_drop.extra.growth.potions[POTION_BIG])
      for _, slot_entry in ipairs(saved_after_drop.bar) do
        assert.are_not.equal(POTION_BIG, slot_entry.id)
      end

      -- 赠送者丢弃后立即断线重连：不复制变大药水、不丢失背包加速药水、地面药水仍在、成长值保持 900 / 3.0x
      donor = env:reconnect(donor, 0, 0)
      donor_bar = env:last_item_state(donor)
      assert.is_nil(donor_bar.slots[1])
      assert.equals(FISH_FOOD, donor_bar.slots[2].itemId)
      assert.equals(POTION_SPEED, donor_bar.backpack[2].itemId)
      assert.equals(900, donor:GetAttribute("MaxHealth"))
      assert.is_near(3.0, donor.Character:GetScale().x, 1e-6)
      assert.equals(1, #env:last_loot_list())

      -- 3) 接收者占满 2 格道具栏后拾取地面变大药水入背包，重复拾取不复制，且立即落盘存档
      env:spawn_and_pickup(receiver, FISH_FOOD)
      env:spawn_and_pickup(receiver, FISH_FOOD)

      env:fire_item_bar(receiver, { action = "Pickup", value = big_loot_id })
      assert.same({ ok = true, action = "Pickup", id = tostring(big_loot_id) }, env:last_loot_result(receiver))
      assert.equals(0, #env:last_loot_list())

      local loot_result_count = #env.bus.get_event("LootResult").clients
      env:fire_item_bar(receiver, { action = "Pickup", value = big_loot_id })
      assert.equals(loot_result_count, #env.bus.get_event("LootResult").clients)

      local receiver_key = env.save_host:key(receiver.UserId)
      local saved_after_pickup = env.store_data[receiver_key]
      assert.equals(1, #saved_after_pickup.bp)
      assert.equals(POTION_BIG, saved_after_pickup.bp[1].id)

      -- 接收者拾取后立即断线重连：背包内变大药水不丢失、不复制
      receiver = env:reconnect(receiver, GameCfg.Loot.DropOffset, 0)
      local receiver_bar = env:last_item_state(receiver)
      assert.equals(POTION_BIG, receiver_bar.backpack[1].itemId)
      assert.is_nil(receiver_bar.backpack[2])
      assert.equals(300, receiver:GetAttribute("MaxHealth"))
      assert.same({ x = 1, y = 1, z = 1 }, receiver.Character:GetScale())

      -- 接收者吃掉槽位 1 鱼获腾位，将背包变大药水转入道具栏并公开食用 -> 血量上限 360、体型缩放 1.2x
      assert.same({ ok = true, op = "eat", held = true }, env:operate(receiver, "eat", 1))
      assert.is_true(env:operate(receiver, "eat", 1).ok)
      env:fire_item_bar(receiver, { action = "MoveToItemBar", value = 1 })
      receiver_bar = env:last_item_state(receiver)
      assert.equals(POTION_BIG, receiver_bar.slots[1].itemId)
      assert.is_nil(receiver_bar.backpack[1])

      assert.same({ ok = true, op = "eat", held = true }, env:operate(receiver, "eat", 1))
      assert.same(
        { ok = true, op = "eat", held = false, itemId = POTION_BIG, action = "potion" },
        env:operate(receiver, "eat", 1)
      )
      receiver_bar = env:last_item_state(receiver)
      assert.is_nil(receiver_bar.slots[1])
      assert.equals(360, receiver.Character.Controller.MaxHealth)
      assert.equals(360, receiver:GetAttribute("MaxHealth"))
      assert.is_near(1.2, receiver.Character:GetScale().x, 1e-6)
      assert.is_near(1.2, receiver.Character:GetScale().y, 1e-6)
      assert.is_near(1.2, receiver.Character:GetScale().z, 1e-6)

      local saved_receiver = env.store_data[receiver_key]
      assert.equals(1, saved_receiver.extra.growth.potions[POTION_BIG])
      assert.equals(0, #saved_receiver.bp)

      -- 4) 加速药水同样按「背包转入道具栏 -> 道具栏丢弃 -> 他人拾取食用」完成移速成长闭环
      env:fire_item_bar(donor, { action = "MoveToItemBar", value = 2 })
      donor_bar = env:last_item_state(donor)
      assert.equals(POTION_SPEED, donor_bar.slots[1].itemId)
      assert.is_nil(donor_bar.backpack[2])

      assert.same({ ok = true, op = "discard", held = true }, env:operate(donor, "discard", 1))
      local speed_drop_res = env:operate(donor, "discard", 1)
      assert.is_true(speed_drop_res.ok)
      assert.equals("discard", speed_drop_res.op)
      assert.is_false(speed_drop_res.held)
      assert.equals(POTION_SPEED, speed_drop_res.itemId)
      assert.is_string(speed_drop_res.drop_id)
      assert.equals("加速药水", speed_drop_res.item_name)
      assert.equals(1, speed_drop_res.count)
      assert.equals("hotbar", speed_drop_res.source)
      assert.equals(1, speed_drop_res.slot)
      local speed_loots = env:last_loot_list()
      assert.equals(1, #speed_loots)
      assert.equals(POTION_SPEED, speed_loots[1].itemId)

      env:fire_item_bar(receiver, { action = "Pickup", value = speed_loots[1].id })
      assert.equals(POTION_SPEED, env:last_item_state(receiver).slots[1].itemId)
      assert.same({ ok = true, op = "eat", held = true }, env:operate(receiver, "eat", 1))
      assert.same(
        { ok = true, op = "eat", held = false, itemId = POTION_SPEED, action = "potion" },
        env:operate(receiver, "eat", 1)
      )
      assert.is_near(16 * 1.1, receiver.Character.Controller.WalkSpeed, 1e-6)
      assert.equals(1, env.store_data[receiver_key].extra.growth.potions[POTION_SPEED])
    end)

    it("条款 3-22 与 2-11：discard 在飞写档期间拦截并发 Pickup 防快照覆盖，写档排空后拾取与断连重连零丢件零复制", function()
      local p1 = env:new_player(203, 0, 0)
      env:join(p1)

      env:spawn_and_pickup(p1, POTION_BIG)
      local world = env.runtime:get_world()
      assert.is_true(world:place_ground_item("fishPond", {
        kind = "item",
        itemId = POTION_SPEED,
        count = 1,
        x = 0,
        y = 0,
        z = 0,
      }))
      local speed_loot_id = env:last_loot_list()[1].id

      assert.same({ ok = true, op = "discard", held = true }, env:operate(p1, "discard", 1))

      -- 开启异步延迟写档，模拟确认丢弃的 Save:execute 尚在飞行中
      env.deferred_tasks = {}
      env:fire_item_bar(p1, {
        action = "Operate",
        op = "discard",
        slot = 1,
        seq = env:next_seq(p1),
      })
      assert.equals(1, #env.deferred_tasks)

      -- 在飞写档尚未完成时并发拾取地面加速药水：返回 save-busy，地面加速药水不消失
      env:fire_item_bar(p1, { action = "Pickup", value = speed_loot_id })
      assert.same(
        { ok = false, action = "Pickup", id = tostring(speed_loot_id), reason = "save-busy" },
        env:last_loot_result(p1)
      )
      assert.equals(1, #env:last_loot_list())

      -- 排空在飞写档：确认丢弃的变大药水落到地面，原槽位清空并落盘
      local pending = env.deferred_tasks
      env.deferred_tasks = nil
      for _, fn in ipairs(pending) do
        fn()
      end
      local discard_res = env:last_item_result(p1)
      assert.is_true(discard_res.ok)
      assert.equals("discard", discard_res.op)
      assert.is_false(discard_res.held)
      assert.equals(POTION_BIG, discard_res.itemId)
      assert.is_string(discard_res.drop_id)
      assert.equals("hotbar", discard_res.source)
      assert.equals(1, discard_res.slot)
      assert.equals(2, #env:last_loot_list())
      assert.is_nil(env:last_item_state(p1).slots[1])

      -- 写档空闲后再次拾取地面加速药水成功入栏，立即断连重连仍保有加速药水且变大药水留在地面
      env:fire_item_bar(p1, { action = "Pickup", value = speed_loot_id })
      assert.same({ ok = true, action = "Pickup", id = tostring(speed_loot_id) }, env:last_loot_result(p1))
      assert.equals(1, #env:last_loot_list())
      assert.equals(POTION_BIG, env:last_loot_list()[1].itemId)

      p1 = env:reconnect(p1, 0, 0)
      assert.equals(POTION_SPEED, env:last_item_state(p1).slots[1].itemId)
      assert.is_nil(env:last_item_state(p1).slots[2])
      assert.equals(1, #env:last_loot_list())
      assert.equals(POTION_BIG, env:last_loot_list()[1].itemId)
    end)
  end)

  describe("客户端药水转入道具栏、上限提示与道具栏丢弃入口", function()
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

    it("条款 2-10 与 2-11：背包面板仅提供转入道具栏入口，主动作键提示药水达上限后由丢弃键从道具栏丢出", function()
      local ClientHostAdapter = require("client.host_adapter")
      local sent = {}
      local notices = {}
      local services = ClientHostAdapter.new({
        remote = {
          get_re = function(_, name)
            return {
              FireServer = function(_, payload)
                sent[#sent + 1] = { name = name, payload = payload }
              end,
            }
          end,
        },
      })
      services.get_device_resolution = function()
        return { x = 1920, y = 1080 }
      end
      services.notify = function(msg)
        notices[#notices + 1] = msg
      end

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
        services = services,
        hud = {
          MainHudActionButtonsView.spec({ backpack_open = backpack_open }),
          MainHudBackpackView.spec({ backpack_open = backpack_open }),
        },
      })
      assert.is_nil(view.root.fault)

      -- 初始背包槽位 1 有多余变大药水，道具栏有空位：展开背包先转入道具栏，面板不存在直丢按钮
      writer:ingest_event("ItemBarState", {
        slotCount = 2,
        slots = {
          [2] = { itemId = GameCfg.Items.Id.StarterRod, count = 1 },
        },
        backpackCount = 5,
        backpack = {
          [1] = { itemId = POTION_BIG, count = 1 },
        },
      })

      assert.is_true(Eui.click(nodes.BtnBackpack))
      assert.equals("选择背包物品，再转入道具栏", nodes.BackpackTitle.Text)
      assert.is_nil(nodes.BtnBackpackDrop)
      assert.is_true(Eui.click(nodes.BackpackSlot1))
      assert.is_true(nodes.BtnMoveToItemBar.TouchEnabled)
      assert.is_true(Eui.click(nodes.BtnMoveToItemBar))
      assert.same({
        name = "ItemBarAction",
        payload = { action = "MoveToItemBar", value = 1 },
      }, sent[1])
      assert.is_true(Eui.click(nodes.BtnBackpackClose))

      -- 转入道具栏槽位 1 并选中：主动作键显示「手持变大药水」-> 手持后显示「使用变大药水」与「确认丢弃」
      writer:ingest_event("ItemBarState", {
        slotCount = 2,
        selectedSlot = 1,
        slots = {
          [1] = { itemId = POTION_BIG, count = 1 },
          [2] = { itemId = GameCfg.Items.Id.StarterRod, count = 1 },
        },
        backpackCount = 5,
        backpack = {},
      })
      assert.is_true(nodes.ItemAction2.Visible)
      assert.equals("手持变大药水", nodes.BtnItemActionLabel.Text)
      assert.equals("丢弃选中物", nodes.BtnDiscardLabel.Text)

      writer:ingest_event("ItemBarState", {
        slotCount = 2,
        selectedSlot = 1,
        held = { kind = "slot", slot = 1 },
        slots = {
          [1] = { itemId = POTION_BIG, count = 1 },
          [2] = { itemId = GameCfg.Items.Id.StarterRod, count = 1 },
        },
        backpackCount = 5,
        backpack = {},
      })
      assert.equals("使用变大药水", nodes.BtnItemActionLabel.Text)
      assert.equals("确认丢弃", nodes.BtnDiscardLabel.Text)

      assert.is_true(Eui.click(nodes.ItemAction2))
      assert.equals("ItemBarAction", sent[2].name)
      assert.equals("Operate", sent[2].payload.action)
      assert.equals("eat", sent[2].payload.op)
      assert.equals(1, sent[2].payload.slot)

      -- 收到 potion-capped 回执后弹出上限提示，玩家点击右侧确认丢弃按钮从道具栏丢出药水
      writer:ingest_event("ItemBarResult", { ok = false, reason = "potion-capped" })
      assert.same({ "该药水已达使用上限，可丢弃给其他玩家" }, notices)

      assert.is_true(Eui.click(nodes.ItemDiscard))
      assert.equals("ItemBarAction", sent[3].name)
      assert.equals("Operate", sent[3].payload.action)
      assert.equals("discard", sent[3].payload.op)
      assert.equals(1, sent[3].payload.slot)

      view:dispose()
    end)
  end)
end)
