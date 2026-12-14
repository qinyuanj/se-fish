-- #297-A3 服务端主入口切换、官方包叶子装配与旧壳淘汰收口契约测试（ADR-0032）：
-- 失败方式先列：
--   1. ServerRuntime 未正确透传并装配 BodyProjection / AbilityAdapter / HeldItemProjection / entity_modifiers；
--   2. 玩家角色切换或离场后，CharacterAdded/CharacterRemoving 连接、AttrUnit、Modifier 实体、能力管理器或左手持竿残留；
--   3. 离场玩家对活鱼或其他玩家施加的 DoT 未在离场时清理，导致离线来源继续扣血；
--   4. server/main.lua 未移除旧 MgrAttr / MgrModifier 或未将 MgrPlayerData 同步接线至 Player。

local GameCfg = require("common.rules.game_cfg")
local Spoke = require("common.packages.spoke.api")
local ServerRuntime = require("server.runtime.server_runtime")
local Host = require("tests.support.server_runtime_host")

local function find_rod_item_id()
  for id, def in pairs(GameCfg.Items.Definitions) do
    if def.Type == "鱼竿" and def.Visual and def.Visual.Socket then return id end
  end
  error("GameCfg.Items.Definitions 中未找到带 Visual.Socket 的鱼竿")
end

local function make_ready_data(player, overrides)
  overrides = overrides or {}
  overrides.item_bar = overrides.item_bar or { [1] = { itemId = find_rod_item_id(), count = 1 } }
  return Host.ready_data(player, overrides)
end

local function make_character(name, walk_speed)
  return Host.character({ name = name, walk_speed = walk_speed or 7, max_health = 300, health = 300 })
end

describe("#297-A3 服务端 Spoke 收口：ServerRuntime 叶子装配与活鱼效果存储", function()
  local restore_globals

  before_each(function()
    restore_globals = Host.patch_globals(Host.engine_globals({ "Vector3", "Color" }))
  end)

  after_each(function()
    if restore_globals then restore_globals() end
    restore_globals = nil
  end)

  it("统一装配 BodyProjection / AbilityAdapter / HeldItemProjection 与 entity_modifiers，离场后全量零残留", function()

    local equipped_slots, stopped_abilities, cleared_units, registered_guards = {}, {}, {}, {}
    local ability_api = {
      equip_slot = function(ch, idx, spec)
        equipped_slots[#equipped_slots + 1] = { ch = ch, idx = idx, spec = spec }
        return true
      end,
      stop_ability = function(ch, idx)
        stopped_abilities[#stopped_abilities + 1] = { ch = ch, idx = idx }
        return true
      end,
      clear_unit = function(ch)
        cleared_units[#cleared_units + 1] = ch
      end,
    }

    local created_units, dot_hits = {}, {}
    local rt = ServerRuntime.new({
      bait_spots = { Enabled = false },
      initial_now = 100,
      create_unit = function(kind, props)
        local u = { Kind = kind, Parent = props.Parent, Destroyed = false }
        function u:Destroy() self.Destroyed = true end
        created_units[#created_units + 1] = u
        return u
      end,
      player_effects = {
        on_dot_tick = function(pt, kind, damage, source)
          dot_hits[#dot_hits + 1] = { target = pt.player, kind = kind, damage = damage, source = source }
        end,
      },
      ability_leaf = {
        ability_api = ability_api,
        initial_abilities = { { AnchorBehavior = "melee_hit", Index = 1, CdSec = 0.5, CastSec = 0.2 } },
        register_cast_guard = function(guard)
          registered_guards[guard] = true
          return function() registered_guards[guard] = nil end
        end,
      },
      entity_modifiers = {
        on_dot_tick = function(target, kind, damage, source)
          dot_hits[#dot_hits + 1] = { target = target, kind = kind, damage = damage, source = source }
        end,
      },
    })
    rt:start()
    rt:mark_started()

    local ch1 = make_character("Hero1", 8)
    local p1 = Host.player(9001, { character = ch1 })
    local d1 = make_ready_data(p1, { body_potions = 2, speed_potions = 5, selected_slot = 1 })

    rt:on_player_added(p1)
    local pt1 = rt:on_save_ready(p1, d1)
    assert.is_not_nil(pt1)
    assert.equals(1, p1.CharacterAdded:Count())
    assert.equals(1, p1.CharacterRemoving:Count())

    -- BodyProjection + PlayerLifeController 投影：体型 1.4、血量上限 420、移速 8 * 1.5 = 12
    assert.near(1.4, ch1.scale, 1e-9)
    assert.equals(420, ch1.Controller.MaxHealth)
    assert.near(12, ch1.Controller.WalkSpeed, 1e-9)

    -- HeldItemProjection 投影：选中鱼竿格创建挂点 + 模型
    assert.equals(2, #created_units)
    assert.is_false(created_units[1].Destroyed)
    assert.is_false(created_units[2].Destroyed)

    -- AbilityAdapter 投影：同步装配槽位并注册 can_act 施法守卫
    assert.equals(1, #equipped_slots)
    local guard_fn = next(registered_guards)
    assert.is_not_nil(guard_fn)
    assert.is_true(guard_fn(ch1))

    -- PlayerEffects：施加麻痹阻塞施法与移速，0.5s 后恢复
    assert.is_true(pt1:apply_modifier("paralyze"))
    assert.is_false(guard_fn(ch1))
    assert.equals(0, ch1.Controller.WalkSpeed)
    rt:step(0.5, 100.5)
    assert.is_true(guard_fn(ch1))
    assert.near(12, ch1.Controller.WalkSpeed, 1e-9)

    -- 活鱼 entity_modifiers：挂毒跳伤 + 玩家离场自动清源
    local fish_body = make_character("FishBody", 5)
    local fish = { Id = 77, carrier = { receiver = fish_body, dead = false } }
    local em = rt:get_entity_modifiers()
    assert.is_true(em:apply(p1, fish, "poison"))
    rt:step(1.0, 101.5)
    assert.equals(1, #dot_hits)
    assert.are.equal(fish, dot_hits[1].target)

    -- apply_save_snapshot(d1) 不得触发反向投影覆写替换 d1 内部子表引用
    local ref_item_bar = d1.data.containers.itemBar
    local ref_bait = d1.data.Bait
    local ref_weapons = d1.data.weapons
    local ref_held = d1.extra.inventory.selection.held
    local ref_potions = d1.extra.growth.potions
    local ref_upgrades = d1.extra.growth.upgrades
    local ref_cooldowns = d1.extra.cooldowns
    d1.data.coin = 321
    d1.extra.growth.potions.item168 = 3
    assert.is_true(pt1:apply_save_snapshot(d1))
    assert.equals(321, pt1.states.coin:now())
    assert.equals(480, pt1.memos.max_health:now())
    assert.are.equal(ref_item_bar, d1.data.containers.itemBar)
    assert.are.equal(ref_bait, d1.data.Bait)
    assert.are.equal(ref_weapons, d1.data.weapons)
    assert.are.equal(ref_held, d1.extra.inventory.selection.held)
    assert.are.equal(ref_potions, d1.extra.growth.potions)
    assert.are.equal(ref_upgrades, d1.extra.growth.upgrades)
    assert.are.equal(ref_cooldowns, d1.extra.cooldowns)

    -- 玩家离场：三步协议拆除全部资源、连接、能力守卫，并清理其对活鱼施加的毒
    rt:on_player_removing(p1)
    assert.is_nil(rt:get_player_tree(9001))
    assert.equals(0, p1.CharacterAdded:Count())
    assert.equals(0, p1.CharacterRemoving:Count())
    assert.is_true(created_units[1].Destroyed)
    assert.is_true(created_units[2].Destroyed)
    assert.equals(1, #cleared_units)
    assert.equals(1, #stopped_abilities)
    assert.is_nil(next(registered_guards))
    assert.equals(0, em:get_remaining(fish, "poison"))

    -- 离场后继续推进时间不再产生 DoT
    rt:step(2.0, 103.5)
    assert.equals(1, #dot_hits)

    rt:shutdown()
  end)

  describe("真实加载 server/main.lua 端到端接线验证", function()
    local env

    after_each(function()
      if env then env:restore() end
      env = nil
    end)

    it("真实运行 server/main.lua：ServerRuntime.current 就绪、PlayerDataHost 驱动持竿、AttrBridge/ModifierBridge 含麻痹与活鱼 DoT 端到端生效", function()
      local item_bar_pushes = {}
      env = Host.boot_main({
        now = 200,
        debug = { Enabled = true, InitialGrants = GameCfg.Debug.InitialGrants },
        remote_opts = {
          on_client = function(name, target_player, payload)
            if name == "ItemBarState" then
              item_bar_pushes[#item_bar_pushes + 1] = { player = target_player, payload = payload }
            end
          end,
        },
        sandbox_modules = {
          ["server.host.ability_api"] = true,
          ["server.host.save_host"] = true,
          ["server.host.player_data_host"] = true,
          ["server.host.fish_ability"] = true,
        },
      })
      local runtime = env.runtime
      assert.are.equal(runtime, ServerRuntime.current())
      assert.is_not_nil(runtime:get_entity_modifiers())

      local function drain()
        env:drain()
        assert.same({}, env.errors)
      end

      local ch = make_character("MainHero", 7)
      local c = ch.Controller
      local p = Host.player(9101, { character = ch })
      env.players[1] = p

      env.players_service.PlayerAdded:Fire(p)
      drain()

      local pt = runtime:get_player_tree(9101)
      assert.is_not_nil(pt)
      assert.is_true(p.CharacterAdded:Count() >= 1)
      -- 存档就绪首推经 Player 树底 on_item_bar_state 严格下发 1 次（无双发）
      assert.equals(1, #item_bar_pushes)
      assert.are.equal(p, item_bar_pushes[1].player)
      local created_units = env.created
      local bait_unit_count = #created_units
      assert.equals(#GameCfg.BaitSpots.Spots, bait_unit_count)
      assert.equals(1, env.events.ItemBarAction.OnServerEvent:Count())
      assert.is_function(runtime.platform.shop_action)

      env.remote:fire("ItemBarAction", p, { action = "SelectSlot", value = 1 })
      assert.equals(2, #item_bar_pushes)
      assert.equals(1, item_bar_pushes[2].payload.selectedSlot)
      assert.equals(bait_unit_count + 2, #created_units)
      local rod_mount = created_units[bait_unit_count + 1]
      local rod_model = created_units[bait_unit_count + 2]
      assert.is_false(rod_mount.Destroyed)
      assert.is_false(rod_model.Destroyed)

      -- RequestItemBar 主动拉取经 Player 强制推送 1 次
      env.remote:fire("RequestItemBar", p)
      assert.equals(3, #item_bar_pushes)
      assert.equals(1, item_bar_pushes[3].payload.selectedSlot)

      local before_batch_pushes = #item_bar_pushes
      local data = env.mgrs.player_data_host:get_data_inst(p)
      Spoke.batch(function()
        pt:set_coin(888)
        pt:set_upgrade_level(1)
        data.data.coin = 888
        data.data.upgrade_level = 1
        data.data.selected_slot = nil
        pt:apply_save_snapshot(data)
        data.data.coin = 999
        pt:apply_save_snapshot(data)
      end)
      assert.equals(before_batch_pushes + 1, #item_bar_pushes)
      assert.equals(999, item_bar_pushes[#item_bar_pushes].payload.coin)
      assert.equals(1, item_bar_pushes[#item_bar_pushes].payload.upgrade_level)
      assert.is_nil(item_bar_pushes[#item_bar_pushes].payload.selectedSlot)
      -- 重新选回鱼竿格以维持后续测试预期
      env.remote:fire("ItemBarAction", p, { action = "SelectSlot", value = 1 })

      data.extra.growth.potions.item168 = 2
      data.extra.growth.potions.item167 = 5
      pt:apply_save_snapshot(data)
      assert.is_true(runtime:apply_player_growth(p).Ok)
      assert.equals(420, runtime.life:max_health_of(p))
      assert.near(1.4, ch.scale, 1e-9)
      assert.near(10.5, c.WalkSpeed, 1e-9)

      assert.is_true(runtime.modifier:apply_weapon_effect(p, ch, { Kind = "paralyze" }))
      assert.is_false(runtime.life:can_act(p))
      assert.equals(0, c.WalkSpeed)
      env:tick(0.5)
      assert.is_true(runtime.life:can_act(p))
      assert.near(10.5, c.WalkSpeed, 1e-9)

      -- ModifierBridge：活鱼挂毒经 Heartbeat 推进触发 MgrVitals:apply_hit DoT
      local dot_hits = {}
      local orig_apply_hit = runtime.life.apply_hit
      runtime.life.apply_hit = function(self, hit, target, amount)
        dot_hits[#dot_hits + 1] = { target = target, amount = amount, category = hit.category }
        return true
      end
      local fish_body = make_character("MainFish", 5)
      local fish = { Id = 88, carrier = { receiver = fish_body, dead = false } }
      assert.is_true(runtime:get_entity_modifiers():apply_weapon_effect(p, fish, { Kind = "poison" }))
      env:tick(1.0)
      assert.equals(1, #dot_hits)
      assert.are.equal(fish, dot_hits[1].target)
      assert.equals("dot", dot_hits[1].category)
      runtime.life.apply_hit = orig_apply_hit

      -- 离场后：连接断开、左手持竿销毁、活鱼毒效果按来源清理
      env.players_service.PlayerRemoving:Fire(p)
      drain()
      assert.is_nil(runtime:get_player_tree(9101))
      assert.equals(0, p.CharacterAdded:Count())
      assert.is_true(rod_mount.Destroyed)
      assert.is_true(rod_model.Destroyed)
      assert.equals(0, runtime.modifier:get_remaining(fish, "poison"))
    end)
  end)
end)
